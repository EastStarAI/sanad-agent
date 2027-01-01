# SPDX-License-Identifier: GPL-3.0-only
"""Sanad Egyptian voice helper: text -> 24 kHz PCM over stdin/stdout JSON lines.

This program is a modified work distributed under GPL-3.0 (see LICENSE and
NOTICE beside this file). It bundles the upstream components listed in NOTICE
and drives them by path; none of their code lives in the MIT part of the
repository.

Protocol (one JSON object per line, UTF-8):

  helper -> {"type":"ready","protocol":1,"sample_rate":24000,
             "voices":{"male":0,"female":1},"chunk_samples":2048}
  -> {"cmd":"speak","id":...,"text":"...","voice":0|1,"speed":1.0}
       <- {"type":"sound","id":...,"seq":n,"pcm":"<base64 PCM16 LE>"}
       <- {"type":"done","id":...,"cancelled":false,"audio_s":...}
       <- {"type":"error","id":...,"code":"...","message":"..."}
  -> {"cmd":"cancel","id":...}   (ack: {"type":"cancelled","id":...})
  -> {"cmd":"quit"}              (exits 0, no answer)

The helper writes nothing to disk and opens no network. The prebuilt lexicon
cache is required; when it is missing the helper answers lexicon_missing and
never tries to build it.

Lifecycle: a request is registered with its cancellation event as soon as the
line is read, cancellation is checked before the front end and before every
sound line, and closing stdin (or `quit`) stops all work at once. If a native
call is stuck, a grace timer hard-exits the process shortly after the stop.
"""

import base64
import json
import os
import queue
import re
import sys
import threading
import time
import types
from pathlib import Path

# ONNX Runtime's 1DS telemetry persists a device ID under HOME unless this is
# set before the runtime loads; _Model also calls the runtime API before the
# first session, and the helper must never write to disk.
os.environ["ORT_DISABLE_TELEMETRY"] = "1"

PROTOCOL_VERSION = 1
SAMPLE_RATE = 24000
VOICES = {"male": 0, "female": 1}
MAX_TOKENS = 512
SPLIT_MARGIN = 12
MAX_PHONEMES = MAX_TOKENS - SPLIT_MARGIN
CHUNK_SAMPLES = 2048
SPEED_MIN = 0.5
SPEED_MAX = 2.0
PEAK = 0.99
MODEL_FILE = "tiny-voca-neural-egyptian-fp32.onnx"
# A stuck native call cannot be interrupted from Python; the process ends on
# its own shortly after stdin closes or `quit` even then.
HARD_EXIT_GRACE_S = 1.0

BASE = Path(getattr(sys, "_MEIPASS", Path(__file__).resolve().parent))


def bundle(*parts):
    return str(BASE.joinpath(*parts))


def espeak_root():
    """The bundled espeak folder as its native binary can open it.

    espeak-ng reads ESPEAK_DATA_PATH through the Windows ANSI code page, so a
    helper folder outside that code page (an Arabic or otherwise non-ASCII user
    profile) makes it fall back to its compiled-in path and fail; the 8.3 short
    name addresses the same folder in ASCII.
    """
    root = bundle("espeak")
    if os.name != "nt" or root.isascii():
        return root
    import ctypes

    buffer = ctypes.create_unicode_buffer(32768)
    length = ctypes.windll.kernel32.GetShortPathNameW(root, buffer, len(buffer))
    short = buffer.value if 0 < length < len(buffer) else ""
    if short and short.isascii():
        return short
    try:
        if root.encode("mbcs").decode("mbcs") == root:
            return root
    except UnicodeError:
        pass
    raise HelperError("lexicon_missing", "espeak data path needs a Windows 8.3 alias")


def valid_id(value):
    return isinstance(value, (str, int)) and not isinstance(value, bool)


class HelperError(Exception):
    """An answer the protocol can send with a stable code."""

    def __init__(self, code, message=""):
        super().__init__(message or code)
        self.code = code
        self.message = message or code


class _Writer:
    def __init__(self):
        self._lock = threading.Lock()

    def emit(self, message):
        line = json.dumps(message, ensure_ascii=False)
        with self._lock:
            try:
                sys.stdout.write(line + "\n")
                sys.stdout.flush()
            except OSError:
                pass


class _FrontEnd:
    """The upstream phonemizer, loaded only against the bundled data."""

    def __init__(self):
        if not BASE.joinpath("cache", "arz_frontend").is_dir():
            raise HelperError("lexicon_missing", "the prebuilt lexicon cache is missing")
        os.environ["ARZ_ESPEAK_ROOT"] = espeak_root()
        os.environ["DIZIONE_DATA"] = bundle("phonemizer")
        os.environ["XDG_CACHE_HOME"] = bundle("cache")
        os.environ["HF_HUB_OFFLINE"] = "1"
        sys.dont_write_bytecode = True
        sys.path.insert(0, bundle("code"))

        import arz_frontend.lexicon as lexicon_module

        tools = lexicon_module._tree_of(bundle("espeak"))
        if not tools:
            raise HelperError("lexicon_missing", "the tools-arz lexicon data is missing")
        probe = object.__new__(lexicon_module.Lexicon)
        probe.tools = tools
        expected = os.path.join(
            lexicon_module._cache_dir(),
            f"{lexicon_module._TAGS_VERSION}-{probe._dump_key()}.tsv.gz",
        )
        if not os.path.exists(expected):
            raise HelperError("lexicon_missing", "the prebuilt lexicon cache is missing")

        def _refuse_build(self, path):
            raise HelperError("lexicon_missing", "the prebuilt lexicon cache is missing")

        # The frozen helper cannot build the cache (upstream spawns itself for
        # that) and must never try: a mismatch reports lexicon_missing instead.
        lexicon_module.Lexicon._make_dump = _refuse_build

        package = types.ModuleType("tiny_voca")
        package.__path__ = [bundle("code", "tiny_voca")]
        sys.modules["tiny_voca"] = package
        from tiny_voca import text as tiny_text

        self.phonemize = tiny_text.phonemize
        self.nothing_to_pronounce = tiny_text.NothingToPronounce
        try:
            tiny_text._get_g2p()
        except HelperError:
            raise
        except Exception as error:  # an unreadable cache or lexicon is still missing data
            raise HelperError("lexicon_missing", f"front end failed to load: {type(error).__name__}")


class _Model:
    """ONNX Runtime session with telemetry switched off before it starts."""

    def __init__(self):
        import numpy as np
        import onnxruntime as ort

        # Without this the default runtime telemetry tries to persist a device
        # identifier under the user's home: a disk write, which this helper
        # forbids. Disable it before the first session initializes the runtime.
        if hasattr(ort, "disable_telemetry_events"):
            ort.disable_telemetry_events()
        else:  # pragma: no cover - pinned 1.32 provides the call
            raise HelperError("model_missing", "ONNX Runtime cannot disable telemetry")

        self.np = np
        model_path = BASE / MODEL_FILE
        if not model_path.is_file():
            raise HelperError("model_missing", "the acoustic model is missing")
        options = ort.SessionOptions()
        options.intra_op_num_threads = 2
        options.inter_op_num_threads = 1
        self.session = ort.InferenceSession(
            str(model_path), options, providers=["CPUExecutionProvider"]
        )

    def run(self, ids, stress, voice, speed):
        np = self.np
        audio, _ = self.session.run(
            None,
            {
                "tokens": np.array([ids], dtype=np.int64),
                "stress": np.array([stress], dtype=np.int64),
                "voice": np.array([voice], dtype=np.int64),
                "speed": np.array([speed], dtype=np.float32),
            },
        )
        return np.asarray(audio[0], dtype=np.float32)


_SPACE = re.compile("[\\s\ufeff]+")
_SENTENCE_END = re.compile(r"(?:(?<=[.!?؟…])|(?<=[.!?؟…][\"')\]»]))\s+(?=\S)")
_NOT_AN_END = re.compile(
    r"(?:\b(?:mr|mrs|ms|dr|prof|sr|jr|st|vs|etc|no|inc|ltd|co|e\.g|i\.e|a\.m|p\.m)|"
    r"\b[A-Z])\.$",
    re.IGNORECASE | re.ASCII,
)
_NOT_AN_END_ARABIC = re.compile(r"(?:^|[\s(])(?:[\u0621-\u064A]\.)+$")
_CLAUSE_END = re.compile(r"(?<=[,;:—،؛])\s+")
_TEXT_END = re.compile("[\\s" + chr(0xFEFF) + "]+$")
_CLOSING = "\"'”’)]»"


def sentences(text):
    parts, current = [], ""
    for piece in _SENTENCE_END.split(_SPACE.sub(" ", text).strip()):
        current = f"{current} {piece}" if current else piece
        if not _NOT_AN_END.search(current) and not _NOT_AN_END_ARABIC.search(current):
            parts.append(current)
            current = ""
    if current:
        parts.append(current)
    return [part for part in parts if any(char.isalnum() for char in part)]


def finished(text):
    body = _TEXT_END.sub("", text)
    if not body:
        return text
    last = _SPACE.split(body)[-1]
    if any(char.isalnum() for char in last):
        marked = last.rstrip(_CLOSING)[-1:] in tuple(".!?…,;:")
    else:
        marked = any(char in ".!?…" for char in last) or last in (",", ";", ":")
    return text if marked else body + "."


def shorter(text):
    pieces = _CLAUSE_END.split(text)
    if len(pieces) > 1:
        return pieces
    words = text.split(" ")
    if len(words) < 2:
        return []
    half = (len(words) + 1) // 2
    return [" ".join(words[:half]), " ".join(words[half:])]


def utterances(frontend, text):
    """The text split so every utterance fits the model, cut at clause borders."""
    limit = MAX_PHONEMES
    out = []

    def read(piece):
        try:
            phones = frontend.phonemize(piece)
        except frontend.nothing_to_pronounce:
            return
        if len(phones) <= limit:
            out.append(phones)
            return
        pieces = shorter(piece)
        if not pieces:
            raise HelperError("too_long", "one word is too long for the model")
        for part in pieces:
            read(part)

    for sentence in sentences(finished(text)):
        read(sentence)
    if not out:
        raise HelperError("nothing_to_pronounce", "nothing in the text could be read")
    return out


class _Helper:
    def __init__(self, writer):
        self._writer = writer
        self._queue = queue.Queue()
        self._events = {}  # request id -> threading.Event, registered on read
        self._lock = threading.Lock()
        self._stop = threading.Event()
        self._frontend = None
        self._model = None

    # ── lifecycle ──────────────────────────────────────────────────────────
    def run(self):
        threading.Thread(target=self._read_stdin, daemon=True).start()
        self._frontend = _FrontEnd()
        if self._stop.is_set():
            return
        self._model = _Model()
        if self._stop.is_set():
            return
        self._writer.emit(
            {
                "type": "ready",
                "protocol": PROTOCOL_VERSION,
                "sample_rate": SAMPLE_RATE,
                "voices": dict(VOICES),
                "chunk_samples": CHUNK_SAMPLES,
                "max_phonemes": MAX_TOKENS,
            }
        )
        self._loop()

    def _stop_work(self):
        if self._stop.is_set():
            return
        self._stop.set()
        threading.Thread(target=self._hard_exit, daemon=True).start()

    def _hard_exit(self):
        time.sleep(HARD_EXIT_GRACE_S)
        os._exit(0)

    # ── stdin reader: validates, registers requests and cancels at once ────
    def _read_stdin(self):
        try:
            for raw in sys.stdin:
                line = raw.strip()
                if not line:
                    continue
                message = self._parse(line)
                if message is None:
                    continue
                command = message.get("cmd")
                if not isinstance(command, str):
                    self._bad("command must be a string")
                    continue
                if command == "quit":
                    self._stop_work()
                    return
                if command == "cancel":
                    message_id = message.get("id")
                    if not valid_id(message_id):
                        self._bad("cancel needs a string or integer id")
                        continue
                    self._writer.emit({"type": "cancelled", "id": message_id})
                    with self._lock:
                        event = self._events.get(message_id)
                    if event is not None:
                        event.set()
                    continue
                if command == "speak":
                    message_id = message.get("id")
                    if valid_id(message_id):
                        with self._lock:
                            self._events[message_id] = threading.Event()
                self._queue.put(("speak", message))
        except Exception:
            pass
        finally:
            # stdin closed: stop work at once instead of draining the queue.
            self._stop_work()
            self._queue.put(("quit", None))

    def _parse(self, line):
        try:
            message = json.loads(line)
        except ValueError:
            self._bad("not JSON")
            return None
        if not isinstance(message, dict):
            self._bad("not an object")
            return None
        return message

    def _bad(self, text):
        self._writer.emit({"type": "error", "id": None, "code": "bad_message", "message": text})

    def _loop(self):
        while not self._stop.is_set():
            command, message = self._queue.get()
            if command == "quit" or self._stop.is_set():
                return
            try:
                if command == "speak":
                    self._speak(message)
                else:
                    raise HelperError("unknown_command", f"unknown command {command!r}")
            except HelperError as error:
                self._emit_error(message.get("id"), error.code, error.message)
            except Exception as error:
                self._emit_error(message.get("id"), "synthesis_failed", type(error).__name__)

    # ── protocol ───────────────────────────────────────────────────────────
    def _emit_error(self, message_id, code, text):
        if self._stop.is_set():
            return
        self._writer.emit({"type": "error", "id": message_id, "code": code, "message": text})

    def _speak(self, message):
        message_id = message.get("id")
        if not valid_id(message_id):
            raise HelperError("bad_message", "speak needs a string or integer id")
        with self._lock:
            event = self._events.get(message_id)
            if event is None:
                event = self._events[message_id] = threading.Event()
        sequence = 0
        samples = 0
        cancelled = False
        try:
            text = message.get("text")
            if not isinstance(text, str) or not text.strip():
                raise HelperError("empty_text", "speak needs non-empty text")
            voice = message.get("voice", VOICES["male"])
            if isinstance(voice, str):
                if voice not in VOICES:
                    raise HelperError("unsupported_voice", "voice must be 0 (male) or 1 (female)")
                voice = VOICES[voice]
            if isinstance(voice, bool) or voice not in (0, 1):
                raise HelperError("unsupported_voice", "voice must be 0 (male) or 1 (female)")
            speed = message.get("speed", 1.0)
            if isinstance(speed, bool) or not isinstance(speed, (int, float)):
                raise HelperError("invalid_speed", "speed must be a number")
            speed = float(speed)
            if not (SPEED_MIN <= speed <= SPEED_MAX):
                raise HelperError("invalid_speed", "speed must be between 0.5 and 2.0")

            np = self._model.np
            # A cancelled request never reaches the front end.
            if event.is_set() or self._stop.is_set():
                cancelled = True
            else:
                pieces = utterances(self._frontend, text)
                for phones in pieces:
                    if event.is_set() or self._stop.is_set():
                        cancelled = True
                        break
                    audio = self._model.run(phones.ids, phones.stress, int(voice), speed)
                    audio = np.clip(audio, -PEAK, PEAK)
                    pcm = (audio * 32767.0).astype("<i2")
                    samples += len(pcm)
                    for offset in range(0, len(pcm), CHUNK_SAMPLES):
                        if event.is_set() or self._stop.is_set():
                            cancelled = True
                            break
                        chunk = pcm[offset : offset + CHUNK_SAMPLES]
                        self._writer.emit(
                            {
                                "type": "sound",
                                "id": message_id,
                                "seq": sequence,
                                "pcm": base64.b64encode(chunk.tobytes()).decode("ascii"),
                            }
                        )
                        sequence += 1
                    if cancelled:
                        break
        finally:
            with self._lock:
                if self._events.get(message_id) is event:
                    self._events.pop(message_id, None)
        if self._stop.is_set():
            return
        self._writer.emit(
            {
                "type": "done",
                "id": message_id,
                "cancelled": cancelled,
                "audio_s": round(samples / SAMPLE_RATE, 3),
            }
        )


def main():
    # A text pipe uses the ANSI code page on Windows; the protocol is UTF-8.
    if hasattr(sys.stdin, "reconfigure"):
        sys.stdin.reconfigure(encoding="utf-8", errors="replace")
        sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    writer = _Writer()
    helper = _Helper(writer)
    try:
        helper.run()
    except HelperError as error:
        if not helper._stop.is_set():
            writer.emit(
                {"type": "error", "id": None, "code": error.code, "message": error.message}
            )
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
