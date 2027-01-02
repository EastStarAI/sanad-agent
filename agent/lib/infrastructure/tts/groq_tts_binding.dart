part of 'cloud_tts_bindings.dart';

/// Groq Orpheus, official pages read 2027-01-01:
/// <https://console.groq.com/docs/text-to-speech>,
/// <https://console.groq.com/docs/text-to-speech/orpheus>,
/// <https://console.groq.com/docs/model/canopylabs/orpheus-v1-english> and
/// <https://console.groq.com/docs/model/canopylabs/orpheus-arabic-saudi>.
/// `POST https://api.groq.com/openai/v1/audio/speech` with
/// `Authorization: Bearer`, body `model`, `input`, `voice` and
/// `response_format: "wav"` — the only format the page lists — and input at
/// most 200 characters. The two models are `canopylabs/orpheus-v1-english`
/// (six voices: autumn, diana, hannah, austin, daniel, troy) and
/// `canopylabs/orpheus-arabic-saudi` (six voices: abdullah, fahad, sultan,
/// lulwa, noura, aisha); no voice crosses models. Only WAV is proven, so the
/// answer is read strictly as RIFF/WAVE PCM, mono, 16-bit, 24 kHz, and its
/// data chunk is streamed without a resampler. The offline fixture is
/// `agent/test/tts/fixtures/groq_orpheus.wav`; no live or paid request was
/// made.

/// The pinned Groq speech origin; the key travels only in its header.
const String kGroqTtsOrigin = 'https://api.groq.com';
const String kGroqTtsPath = '/openai/v1/audio/speech';
const String kGroqTtsKeyCheckPath = '/openai/v1/models';
const String kGroqTtsApiKeyHeader = 'Authorization';
const String kGroqEnglishTtsModel = 'canopylabs/orpheus-v1-english';
const String kGroqArabicSaudiTtsModel = 'canopylabs/orpheus-arabic-saudi';
const String kGroqDefaultVoice = 'autumn';

/// Largest input one request may carry, from the official page.
const int kGroqTtsMaxCharacters = 200;

/// Fit a normal Client sentence in at most two Groq requests without cutting
/// a word. Other bindings still get one request per sentence.
List<String> cloudTtsRequestParts(CloudTtsBinding binding, String text) {
  final limit = binding.maxCharacters;
  if (text.length <= limit) return [text];
  if (binding is _GroqTtsBinding && text.length <= 250) {
    final space = text.lastIndexOf(_groqWordSpace, limit);
    if (space > 0) {
      final left = text.substring(0, space).trimRight();
      final right = text.substring(space + 1).trimLeft();
      if (left.isNotEmpty && right.isNotEmpty && right.length <= limit) {
        return [left, right];
      }
    }
  }
  throw TtsException(
    'failed',
    'sentence longer than the voice limit of $limit characters',
  );
}

final _groqWordSpace = RegExp(r'[ \t\n\r\u00A0]');

class _GroqTtsBinding implements CloudTtsBinding {
  static const List<CloudTtsModel> _models = [
    (id: kGroqEnglishTtsModel, name: 'Orpheus V1 English'),
    (id: kGroqArabicSaudiTtsModel, name: 'Orpheus Arabic Saudi'),
  ];

  static const List<({String id, String name, String gender})> _english = [
    (id: 'autumn', name: 'Autumn', gender: 'female'),
    (id: 'diana', name: 'Diana', gender: 'female'),
    (id: 'hannah', name: 'Hannah', gender: 'female'),
    (id: 'austin', name: 'Austin', gender: 'male'),
    (id: 'daniel', name: 'Daniel', gender: 'male'),
    (id: 'troy', name: 'Troy', gender: 'male'),
  ];

  static const List<({String id, String name, String gender})> _arabic = [
    (id: 'abdullah', name: 'Abdullah', gender: 'male'),
    (id: 'fahad', name: 'Fahad', gender: 'male'),
    (id: 'sultan', name: 'Sultan', gender: 'male'),
    (id: 'lulwa', name: 'Lulwa', gender: 'female'),
    (id: 'noura', name: 'Noura', gender: 'female'),
    (id: 'aisha', name: 'Aisha', gender: 'female'),
  ];

  static final List<CloudTtsVoice> _voices = [
    for (final voice in _english)
      (
        id: voice.id,
        name: voice.name,
        languages: const ['en'],
        gender: voice.gender,
      ),
    for (final voice in _arabic)
      (
        id: voice.id,
        name: voice.name,
        languages: const ['ar-SA', 'ar'],
        gender: voice.gender,
      ),
  ];

  @override
  String get templateId => kGroqTemplateId;

  @override
  String get origin => kGroqTtsOrigin;

  @override
  int get maxCharacters => kGroqTtsMaxCharacters;

  @override
  String get defaultModel => kGroqEnglishTtsModel;

  @override
  String get defaultVoice => kGroqDefaultVoice;

  @override
  List<CloudTtsModel> get models => _models;

  @override
  bool get listsAccountVoices => false;

  @override
  bool get requiresCompleteHttpFrame => true;

  @override
  bool acceptsLanguage({required String voice, required String text}) =>
      _acceptsVoiceScript(
        _arabic.any((row) => row.id == voice) ? 'ar' : 'en',
        text,
      );

  @override
  bool offers({required String model, String? voice}) {
    final rows = _rowsFor(model);
    if (rows == null) return false;
    return voice == null || rows.any((row) => row.id == voice);
  }

  static List<({String id, String name, String gender})>? _rowsFor(
    String model,
  ) => switch (model) {
    kGroqEnglishTtsModel => _english,
    kGroqArabicSaudiTtsModel => _arabic,
    _ => null,
  };

  @override
  Future<List<CloudTtsVoice>> voices({
    String? apiKey,
    String? providerId,
    String? model,
    CloudTtsGet? get,
    DateTime Function()? now,
  }) async => model == null
      ? _voices
      : [
          for (final voice in _voices)
            if (offers(model: model, voice: voice.id)) voice,
        ];

  @override
  CloudTtsGetSpec keyCheckRequest({required String apiKey}) => CloudTtsGetSpec(
    path: kGroqTtsKeyCheckPath,
    headers: {kGroqTtsApiKeyHeader: 'Bearer $apiKey'},
  );

  @override
  CloudTtsRequestSpec request({
    required String apiKey,
    required String model,
    required String voice,
    required String text,
  }) {
    if (!offers(model: model, voice: voice)) {
      throw const TtsException('failed', 'voice is not offered by this model');
    }
    return CloudTtsRequestSpec(
      path: kGroqTtsPath,
      headers: {
        'content-type': 'application/json',
        kGroqTtsApiKeyHeader: 'Bearer $apiKey',
      },
      body: {
        'model': model,
        'input': text,
        'voice': voice,
        'response_format': 'wav',
      },
    );
  }

  @override
  CloudTtsDecoder decoder() => _GroqWavDecoder();
}

enum _WavPhase { riff, chunkHeader, fmt, skip, data, done }

/// Reads the Groq WAV answer strictly: RIFF/WAVE, a `fmt ` chunk of PCM mono
/// 16-bit 24 kHz, then the `data` chunk streamed. Any other container, header
/// or sample rate is a clear failure.
///
/// Groq streams its WAV (live-proven, task 1482): the RIFF size and/or the
/// `data` size is 0xFFFFFFFF, meaning "until the answer ends". PCM is then
/// emitted as it arrives and [close] succeeds when data was seen, at least
/// one whole sample came, and the byte count is even; completeness is the
/// caller's complete HTTP frame (`requiresCompleteHttpFrame`), never this
/// decoder alone. Finite sizes keep the strict declared-length checks, and
/// any other chunk with the 0xFFFFFFFF size stays refused.
class _GroqWavDecoder implements CloudTtsDecoder {
  static const int _riffBytes = 12;
  static const int _chunkHeaderBytes = 8;
  static const int _maxFmtBytes = 1024;
  static const int _unboundedSize = 0xFFFFFFFF;

  final List<int> _pending = <int>[];
  _WavPhase _phase = _WavPhase.riff;
  int _fmtBytes = 0;
  int _skipBytes = 0;
  int _dataRemaining = 0;
  int _dataBytes = 0;
  int _riffRemaining = 0;
  bool _fmtSeen = false;
  bool _dataSeen = false;
  bool _riffUnbounded = false;
  bool _dataUnbounded = false;

  @override
  List<Uint8List> add(List<int> bytes) {
    final sound = <Uint8List>[];
    var index = 0;
    while (index < bytes.length) {
      switch (_phase) {
        case _WavPhase.riff:
          _pending.add(bytes[index++]);
          if (_pending.length == _riffBytes) {
            _parseRiff();
            _pending.clear();
          }
          break;
        case _WavPhase.chunkHeader:
          _pending.add(bytes[index++]);
          if (_pending.length == _chunkHeaderBytes) {
            _parseChunkHeader();
            _pending.clear();
          }
          break;
        case _WavPhase.fmt:
          final take = min(_fmtBytes - _pending.length, bytes.length - index);
          _pending.addAll(bytes.sublist(index, index + take));
          index += take;
          if (_pending.length == _fmtBytes) {
            _parseFmt();
            _pending.clear();
          }
          break;
        case _WavPhase.skip:
          final take = min(_skipBytes, bytes.length - index);
          index += take;
          _skipBytes -= take;
          if (_skipBytes == 0) _nextChunk();
          break;
        case _WavPhase.data:
          // An unbounded data chunk owns every remaining byte; pieces keep
          // arrival order, so a sample split across network pieces stays
          // aligned when the caller concatenates them.
          final take = _dataUnbounded
              ? bytes.length - index
              : min(_dataRemaining, bytes.length - index);
          if (take > 0) {
            sound.add(Uint8List.fromList(bytes.sublist(index, index + take)));
            index += take;
            _dataRemaining -= take;
            _dataBytes += take;
          }
          if (!_dataUnbounded && _dataRemaining == 0) _nextChunk();
          break;
        case _WavPhase.done:
          throw const TtsException('failed', 'bytes after RIFF WAVE end');
      }
    }
    return sound;
  }

  void _parseRiff() {
    if (String.fromCharCodes(_pending.sublist(0, 4)) != 'RIFF' ||
        String.fromCharCodes(_pending.sublist(8, 12)) != 'WAVE') {
      throw const TtsException(
        'failed',
        'voice answer is not a RIFF WAVE file',
      );
    }
    final riffSize = _uint32(_pending, 4);
    _riffUnbounded = riffSize == _unboundedSize;
    _riffRemaining = riffSize - 4; // WAVE tag already read.
    _nextChunk();
  }

  void _nextChunk() {
    if (_riffUnbounded) {
      _phase = _WavPhase.chunkHeader;
    } else if (_riffRemaining == 0) {
      _phase = _WavPhase.done;
    } else if (_riffRemaining < _chunkHeaderBytes) {
      throw const TtsException('failed', 'invalid RIFF WAVE size');
    } else {
      _phase = _WavPhase.chunkHeader;
    }
  }

  void _parseChunkHeader() {
    final id = String.fromCharCodes(_pending.sublist(0, 4));
    final size = _uint32(_pending, 4);
    final unboundedData = id == 'data' && size == _unboundedSize;
    if (size == _unboundedSize && !unboundedData) {
      // Only the data chunk may run to the answer end.
      throw const TtsException('failed', 'unsupported voice answer format');
    }
    final paddedSize = size + (size & 1);
    if (!unboundedData && !_riffUnbounded) {
      _riffRemaining -= _chunkHeaderBytes + paddedSize;
      if (_riffRemaining < 0) {
        throw const TtsException('failed', 'WAV chunk extends past RIFF end');
      }
    }
    if (id == 'fmt ') {
      if (_fmtSeen || size < 16 || size > _maxFmtBytes) {
        throw const TtsException('failed', 'unsupported voice answer format');
      }
      _fmtBytes = size;
      _phase = _WavPhase.fmt;
      return;
    }
    if (id == 'data') {
      // 16-bit mono PCM needs whole samples, and a data chunk before the fmt
      // cannot be decoded. An unbounded size runs to the answer end and is
      // judged whole/even on close instead.
      if (!_fmtSeen ||
          _dataSeen ||
          (!unboundedData && (size <= 0 || size.isOdd))) {
        throw const TtsException('failed', 'unsupported voice answer format');
      }
      _dataSeen = true;
      _dataUnbounded = unboundedData;
      if (unboundedData) _riffUnbounded = true;
      _dataRemaining = size;
      _phase = _WavPhase.data;
      return;
    }
    if (paddedSize == 0) {
      _nextChunk();
    } else {
      _skipBytes = paddedSize;
      _phase = _WavPhase.skip;
    }
  }

  void _parseFmt() {
    final format = _uint16(_pending, 0);
    final channels = _uint16(_pending, 2);
    final sampleRate = _uint32(_pending, 4);
    final bits = _uint16(_pending, 14);
    if (format != 1) {
      throw const TtsException('failed', 'voice answer is not PCM');
    }
    if (channels != 1) {
      throw const TtsException('failed', 'voice answer is not mono');
    }
    if (bits != 16) {
      throw const TtsException('failed', 'voice answer is not 16-bit');
    }
    if (sampleRate != kTtsSampleRate) {
      throw TtsException(
        'failed',
        'voice answer sample rate is not $kTtsSampleRate Hz',
      );
    }
    if (_uint32(_pending, 8) != sampleRate * 2 || _uint16(_pending, 12) != 2) {
      throw const TtsException('failed', 'invalid WAV PCM sample layout');
    }
    _fmtSeen = true;
    if (_fmtBytes.isOdd) {
      _skipBytes = 1;
      _phase = _WavPhase.skip;
    } else {
      _nextChunk();
    }
  }

  @override
  void close() {
    if (_riffUnbounded) {
      // The answer end is the data end: at least one whole sample, even
      // byte count. A still-open finite data chunk in an unbounded RIFF
      // also lands here and fails the same way.
      if (!_dataSeen ||
          _dataBytes < 2 ||
          _dataBytes.isOdd ||
          (!_dataUnbounded && _dataRemaining > 0)) {
        throw const TtsException(
          'failed',
          'voice answer ended before the WAV data completed',
        );
      }
      return;
    }
    if (_phase != _WavPhase.done || !_dataSeen) {
      throw const TtsException(
        'failed',
        'voice answer ended before the WAV data completed',
      );
    }
  }

  static int _uint16(List<int> bytes, int at) =>
      bytes[at] | (bytes[at + 1] << 8);

  static int _uint32(List<int> bytes, int at) =>
      (bytes[at] |
          (bytes[at + 1] << 8) |
          (bytes[at + 2] << 16) |
          (bytes[at + 3] << 24)) &
      0xFFFFFFFF;
}
