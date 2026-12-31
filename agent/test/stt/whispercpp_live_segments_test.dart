import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:sanad_agent/infrastructure/stt/stt_engine.dart';
import 'package:sanad_agent/infrastructure/stt/stt_model_store.dart';
import 'package:sanad_agent/infrastructure/stt/stt_settings.dart';
import 'package:sanad_agent/infrastructure/stt/stt_types.dart';
import 'package:sanad_agent/infrastructure/stt/whispercpp_bindings.dart';
import 'package:test/test.dart';

const _fixturePath =
    '../client/test/fixtures/dictation/ar_batch_dictation_check.pcm';
const _chunkBytes = 3200; // 100 ms of 16 kHz mono PCM16LE.

String? _modelPath() {
  final env = Platform.environment['SANAD_STT_Q8_MODEL']?.trim();
  if (env != null && env.isNotEmpty && File(env).existsSync()) return env;
  final home = Platform.environment['HOME'];
  if (home == null || home.isEmpty) return null;
  final path =
      '$home/.sanad-test-3/models/stt/egy-whisper-turbo-ggml-q8/'
      'ggml-egy-turbo-q8_0.bin';
  return File(path).existsSync() ? path : null;
}

String? _vadPath() {
  final env = Platform.environment['SANAD_STT_WHISPER_VAD_MODEL']?.trim();
  if (env != null && env.isNotEmpty && File(env).existsSync()) return env;
  final home = Platform.environment['HOME'];
  if (home == null || home.isEmpty) return null;
  final path =
      '$home/.sanad-test-3/models/stt/_shared/ggml-silero-v6.2.0.bin';
  return File(path).existsSync() ? path : null;
}

Uint8List _silence(Duration duration) =>
    Uint8List(duration.inMilliseconds * 32); // 16000 Hz * 2 bytes / 1000.

/// Events and worker log lines of one engine take.
class _TakeResult {
  _TakeResult(this.events, this.logs);

  final List<SttEvent> events;
  final List<String> logs;

  List<SttFinalEvent> get finals => events.whereType<SttFinalEvent>().toList();
}

class _TakeSession {
  _TakeSession(this.engine, this.events, this.logs, this._subscription, this._logSub);

  final WhisperCppSttEngine engine;
  final List<SttEvent> events;
  final List<String> logs;
  final StreamSubscription<SttEvent> _subscription;
  final StreamSubscription<LogRecord> _logSub;

  bool _disposed = false;

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _subscription.cancel();
    await _logSub.cancel();
    await engine.dispose();
  }
}

Future<_TakeSession> _openTake({required String model, required String vad}) async {
  final engine = WhisperCppSttEngine();
  final events = <SttEvent>[];
  final logs = <String>[];
  final subscription = engine.events.listen(events.add);
  final logSub = Logger.root.onRecord.listen((record) {
    if (record.loggerName == 'SttEngine') logs.add(record.message);
  });
  Logger.root.level = Level.ALL;
  await engine.start(
    SttModelFiles(
      modelId: 'egy-whisper-turbo-ggml-q8',
      encoder: '',
      decoder: '',
      tokens: '',
      vad: vad,
      language: 'ar',
      engine: SttEngineKind.whisperCpp,
      model: model,
    ),
    modelId: 'egy-whisper-turbo-ggml-q8',
    threads: defaultSttThreads,
    useGpu: defaultSttUseGpu(),
  );
  final session = _TakeSession(engine, events, logs, subscription, logSub);
  addTearDown(session.dispose);
  return session;
}

Future<void> _feedAudio(
  WhisperCppSttEngine engine,
  Uint8List audio, {
  int chunkDelayMs = 2,
}) async {
  for (var offset = 0; offset < audio.length; offset += _chunkBytes) {
    final end = offset + _chunkBytes > audio.length
        ? audio.length
        : offset + _chunkBytes;
    engine.acceptAudio(Uint8List.sublistView(audio, offset, end));
    // Pace the synthetic feed so the worker can acknowledge between chunks and
    // the 200-chunk queue never overflows; real capture arrives at 10/s.
    await Future<void>.delayed(Duration(milliseconds: chunkDelayMs));
  }
}

Future<void> _finishTake(_TakeSession session, {Duration? pause}) async {
  if (pause != null) await Future<void>.delayed(pause);
  final done = session.engine.events
      .firstWhere((event) => event is SttDoneEvent)
      .timeout(const Duration(seconds: 60));
  await session.engine.finish();
  await done;
}

Future<void> _waitForLog(List<String> logs, String prefix) async {
  final deadline = DateTime.now().add(const Duration(seconds: 30));
  while (DateTime.now().isBefore(deadline)) {
    if (logs.any((line) => line.startsWith(prefix))) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

Future<String> _takeText({
  required String model,
  required String vad,
  required Uint8List audio,
}) async {
  final session = await _openTake(model: model, vad: vad);
  await _feedAudio(session.engine, audio, chunkDelayMs: 4);
  await _finishTake(session);
  final text = session.events
      .whereType<SttFinalEvent>()
      .map((event) => event.text)
      .join(' ');
  await session.dispose();
  return text;
}

String _wordsOnly(String text) => text
    .replaceAll(RegExp(r'[.!?؟,،;؛]'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

List<String> _canonicalWords(String text) => _wordsOnly(text)
    .replaceAll(RegExp(r'[إأآ]'), 'ا')
    .replaceAll('ـ', '')
    .split(' ')
    .where((word) => word.isNotEmpty)
    .toList();

int _sentenceEnds(String text) =>
    RegExp(r'[.!?؟]').allMatches(text).length;

Uint8List _eightySecondAudio(Uint8List fixture, Uint8List unique) {
  const totalBytes = 80 * 32000; // 80 s at 16 kHz mono PCM16LE
  final audio = Uint8List(totalBytes);
  var offset = 0;
  var useFixture = true;
  while (offset < totalBytes) {
    final source = useFixture ? fixture : unique;
    useFixture = !useFixture;
    final end = offset + source.length > totalBytes
        ? totalBytes
        : offset + source.length;
    audio.setRange(
      offset,
      end,
      Uint8List.sublistView(source, 0, end - offset),
    );
    offset = end;
  }
  return audio;
}

Future<_TakeResult> _runTake({
  required String model,
  required String vad,
  required Uint8List audio,
  int chunkDelayMs = 2,
  Duration? pauseBeforeFinish,
  Future<void> Function(List<SttEvent> events)? whileFeeding,
}) async {
  final session = await _openTake(model: model, vad: vad);
  await _feedAudio(session.engine, audio, chunkDelayMs: chunkDelayMs);
  if (whileFeeding != null) await whileFeeding(session.events);
  await _finishTake(session, pause: pauseBeforeFinish);
  return _TakeResult(session.events, session.logs);
}

Future<void> _waitForFinal(List<SttEvent> events) async {
  final deadline = DateTime.now().add(const Duration(seconds: 30));
  while (DateTime.now().isBefore(deadline)) {
    if (events.any((event) => event is SttFinalEvent)) return;
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
}

void main() {
  final model = _modelPath();
  final vad = _vadPath();
  final fixtureFile = File(_fixturePath);
  final canRun =
      model != null &&
      vad != null &&
      fixtureFile.existsSync() &&
      WhisperCppLibrary.isAvailable;

  test(
    'live VAD segments flush before stop with increasing seq and no text in logs',
    () async {
      if (!canRun) {
        markTestSkipped(
          'needs Test Home 3 q8 model, pinned Silero VAD and a built runtime',
        );
        return;
      }
      final fixture = fixtureFile.readAsBytesSync();
      final audio = Uint8List.fromList([
        ...fixture,
        ..._silence(const Duration(milliseconds: 500)),
        ...fixture,
        ..._silence(const Duration(seconds: 3)),
        ...fixture,
      ]);
      var finalsBeforeFinish = 0;
      final result = await _runTake(
        model: model,
        vad: vad,
        audio: audio,
        whileFeeding: (events) async {
          await _waitForFinal(events);
          finalsBeforeFinish = events.whereType<SttFinalEvent>().length;
        },
      );
      expect(
        finalsBeforeFinish,
        1,
        reason: 'the real pause must publish exactly the first part while speaking',
      );
      final finals = result.finals;
      expect(finals.length, 2);
      for (var i = 0; i < finals.length; i++) {
        expect(finals[i].seq, i, reason: 'seq must increase by one per final');
        expect(finals[i].text.trim(), isNotEmpty);
      }
      expect(result.events.whereType<SttErrorEvent>(), isEmpty);
      final arabic = RegExp(r'[\u0600-\u06FF]');
      for (final line in result.logs) {
        expect(arabic.hasMatch(line), isFalse, reason: 'log leaked text: $line');
      }
      expect(
        result.logs,
        contains('dictation vad enabled'),
      );
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'without the VAD model the take behaves as today: one final at stop',
    () async {
      if (model == null ||
          !fixtureFile.existsSync() ||
          !WhisperCppLibrary.isAvailable) {
        markTestSkipped('needs Test Home 3 q8 model and a built runtime');
        return;
      }
      final fixture = fixtureFile.readAsBytesSync();
      final audio = Uint8List.fromList([...fixture, ...fixture]);
      final result = await _runTake(
        model: model,
        vad: '',
        audio: audio,
        pauseBeforeFinish: const Duration(milliseconds: 300),
      );
      final finals = result.finals;
      expect(finals, hasLength(1));
      expect(finals.single.text.trim(), isNotEmpty);
      expect(
        result.logs,
        contains('dictation vad unavailable: model_missing'),
      );
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'cancel in the middle of a phrase leaves no old word in the next take',
    () async {
      if (!canRun) {
        markTestSkipped(
          'needs Test Home 3 q8 model, pinned Silero VAD and a built runtime',
        );
        return;
      }
      final session = await _openTake(model: model, vad: vad);
      final fixture = fixtureFile.readAsBytesSync();
      // A full fixture is 4.87 s of speech: below the encoder floor, so the
      // phrase is still open in the segmenter when the take is cancelled.
      await _feedAudio(session.engine, fixture, chunkDelayMs: 5);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(session.events.whereType<SttFinalEvent>(), isEmpty);

      await session.engine.cancel();
      // A fresh take with silence must not flush the cancelled phrase.
      await _feedAudio(
        session.engine,
        _silence(const Duration(milliseconds: 500)),
        chunkDelayMs: 5,
      );
      await _finishTake(session);

      expect(session.events.whereType<SttFinalEvent>(), isEmpty);
      expect(session.events.whereType<SttErrorEvent>(), isEmpty);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'cancel while a live segment decodes ignores its late final',
    () async {
      if (!canRun) {
        markTestSkipped(
          'needs Test Home 3 q8 model, pinned Silero VAD and a built runtime',
        );
        return;
      }
      final session = await _openTake(model: model, vad: vad);
      final fixture = fixtureFile.readAsBytesSync();
      // Four phrases before the pause make the decode long enough that the
      // cancel reliably lands while it runs, not after its final.
      final audio = Uint8List.fromList([
        ...fixture,
        ...fixture,
        ...fixture,
        ...fixture,
        ..._silence(const Duration(seconds: 3)),
        ...fixture,
      ]);
      await _feedAudio(session.engine, audio, chunkDelayMs: 4);
      await _waitForLog(session.logs, 'dictation decode: ');
      expect(
        session.logs.any((line) => line.startsWith('dictation decode: ')),
        isTrue,
        reason: 'the pause-closed segment must have started decoding',
      );
      expect(session.events.whereType<SttFinalEvent>(), isEmpty);

      await session.engine.cancel();
      // The old segment's decode finishes after the cancel and sends its late
      // final with the abandoned take; the engine must drop it.
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      expect(session.events.whereType<SttFinalEvent>(), isEmpty);

      await _feedAudio(
        session.engine,
        _silence(const Duration(milliseconds: 500)),
        chunkDelayMs: 5,
      );
      await _finishTake(session);
      expect(session.events.whereType<SttFinalEvent>(), isEmpty);
      expect(session.events.whereType<SttErrorEvent>(), isEmpty);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    '24.100 s distinct-words take gives every spoken word exactly once',
    () async {
      if (!canRun) {
        markTestSkipped(
          'needs Test Home 3 q8 model, pinned Silero VAD and a built runtime',
        );
        return;
      }
      final fixture = fixtureFile.readAsBytesSync();
      final unique = File(
        'test/fixtures/stt/ar_cut_tail_distinct_words.pcm',
      ).readAsBytesSync();
      // 24.1 s with alternating distinct phrases. There is no duration cut:
      // the whole take is one open segment.
      const totalBytes = 771200; // 24.1 s at 16 kHz mono PCM16LE
      final audio = Uint8List(totalBytes);
      var offset = 0;
      var useFixture = true;
      while (offset < totalBytes) {
        final source = useFixture ? fixture : unique;
        useFixture = !useFixture;
        final end = offset + source.length > totalBytes
            ? totalBytes
            : offset + source.length;
        audio.setRange(
          offset,
          end,
          Uint8List.sublistView(source, 0, end - offset),
        );
        offset = end;
      }
      final session = await _openTake(model: model, vad: vad);
      await _feedAudio(session.engine, audio, chunkDelayMs: 4);
      expect(
        session.logs.any((line) => line.startsWith('dictation decode: ')),
        isFalse,
        reason: 'continuous speech must stay open until Stop',
      );
      await _finishTake(session);

      final finals = session.events.whereType<SttFinalEvent>().toList();
      expect(finals, hasLength(1));
      // Oracle is the known speech, not the batch transcript (whose trailing
      // attribution is unrelated extra text): every word, in order, once.
      const checkedPhrase = 'اختبار الاملاء المحلي على هذا الجهاز';
      const distinctPhrase =
          'الطيور المهاجرة تعبر السماء الزرقاء بينما الطالب يكتب الدرس الجديد';
      final expected = <String>[
        ...checkedPhrase.split(' '),
        ...distinctPhrase.split(' '),
        ...checkedPhrase.split(' '),
        ...distinctPhrase.split(' '),
        ...checkedPhrase.split(' '),
      ];
      expect(_canonicalWords(finals.single.text), expected);
      final done = session.events.whereType<SttDoneEvent>().single;
      expect(done.droppedChunks, 0);
      expect(session.events.whereType<SttErrorEvent>(), isEmpty);
      await session.dispose();

      // Replay the original cut repro too. Whisper can collapse the repeated
      // prefix and append an attribution; neither belongs to the boundary oracle.
      final originalRepro = Uint8List.sublistView(
        Uint8List.fromList([
          for (var i = 0; i < 4; i++) ...fixture,
          ...unique,
        ]),
        0,
        totalBytes,
      );
      final replay = _canonicalWords(
        await _takeText(model: model, vad: vad, audio: originalRepro),
      ).join(' ');
      expect(distinctPhrase.allMatches(replay), hasLength(1));
      expect('الطيور المهاجرة'.allMatches(replay), hasLength(1));
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'an 80 s take without a pause ends complete at Stop with nothing dropped',
    () async {
      if (!canRun) {
        markTestSkipped(
          'needs Test Home 3 q8 model, pinned Silero VAD and a built runtime',
        );
        return;
      }
      final fixture = fixtureFile.readAsBytesSync();
      final unique = File(
        'test/fixtures/stt/ar_cut_tail_distinct_words.pcm',
      ).readAsBytesSync();
      final session = await _openTake(model: model, vad: vad);
      await _feedAudio(
        session.engine,
        _eightySecondAudio(fixture, unique),
        chunkDelayMs: 2,
      );
      expect(
        session.logs.any((line) => line.startsWith('dictation decode: ')),
        isFalse,
        reason: 'no pause and no Stop means no decode yet',
      );
      await _finishTake(session);
      final finals = session.events.whereType<SttFinalEvent>().toList();
      expect(finals, hasLength(1));
      final words = _canonicalWords(finals.single.text);
      // The whole 80 s reached the decoder as one segment at Stop.
      expect(finals.single.audioMs, 80000);
      const checkedPhrase = 'اختبار الاملاء المحلي على هذا الجهاز';
      const distinctPhrase =
          'الطيور المهاجرة تعبر السماء الزرقاء بينما الطالب يكتب الدرس الجديد';
      final expectedPrefix = <String>[
        for (var i = 0; i < 7; i++) ...<String>[
          ...checkedPhrase.split(' '),
          ...distinctPhrase.split(' '),
        ],
      ];
      expect(words.sublist(0, expectedPrefix.length), expectedPrefix);
      expect(words.length, greaterThan(expectedPrefix.length));
      final done = session.events.whereType<SttDoneEvent>().single;
      expect(done.droppedChunks, 0);
      expect(session.events.whereType<SttErrorEvent>(), isEmpty);
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'cancel frees an 80 s open group with nothing decoded or dropped',
    () async {
      if (!canRun) {
        markTestSkipped(
          'needs Test Home 3 q8 model, pinned Silero VAD and a built runtime',
        );
        return;
      }
      final fixture = fixtureFile.readAsBytesSync();
      final unique = File(
        'test/fixtures/stt/ar_cut_tail_distinct_words.pcm',
      ).readAsBytesSync();
      final session = await _openTake(model: model, vad: vad);
      await _feedAudio(
        session.engine,
        _eightySecondAudio(fixture, unique),
        chunkDelayMs: 2,
      );
      await session.engine.cancel();
      await _feedAudio(
        session.engine,
        _silence(const Duration(milliseconds: 500)),
        chunkDelayMs: 5,
      );
      await _finishTake(session);
      expect(session.events.whereType<SttFinalEvent>(), isEmpty);
      expect(session.events.whereType<SttErrorEvent>(), isEmpty);
      final done = session.events.whereType<SttDoneEvent>().single;
      expect(done.droppedChunks, 0);
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'hesitations keep the batch words without extra sentence ends',
    () async {
      if (!canRun) {
        markTestSkipped(
          'needs Test Home 3 q8 model, pinned Silero VAD and a built runtime',
        );
        return;
      }
      final fixture = fixtureFile.readAsBytesSync();
      final unique = File(
        'test/fixtures/stt/ar_cut_tail_distinct_words.pcm',
      ).readAsBytesSync();
      final cases = <(String, Uint8List)>[
        (
          'short hesitation',
          Uint8List.fromList([
            ...fixture,
            ..._silence(const Duration(milliseconds: 500)),
            ...unique,
          ]),
        ),
        (
          'long hesitation',
          Uint8List.fromList([
            ...fixture,
            ...unique,
            ..._silence(const Duration(milliseconds: 1500)),
            ...fixture,
          ]),
        ),
      ];
      for (final (name, audio) in cases) {
        // One recognizer at a time: the batch run disposes before live starts.
        final batch = await _takeText(model: model, vad: '', audio: audio);
        final live = await _takeText(model: model, vad: vad, audio: audio);
        expect(
          _wordsOnly(live),
          _wordsOnly(batch),
          reason: '$name must preserve every word the batch path heard',
        );
        expect(
          _sentenceEnds(live),
          lessThanOrEqualTo(_sentenceEnds(batch)),
          reason: '$name must not invent a sentence end the batch path lacks',
        );
      }
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'Stop delivers every live segment in order',
    () async {
      if (!canRun) {
        markTestSkipped(
          'needs Test Home 3 q8 model, pinned Silero VAD and a built runtime',
        );
        return;
      }
      final fixture = fixtureFile.readAsBytesSync();
      final audio = Uint8List.fromList([
        ...fixture,
        ...fixture,
        ..._silence(const Duration(seconds: 4)),
        ...fixture,
        ...fixture,
        ..._silence(const Duration(seconds: 4)),
        ...fixture,
      ]);
      final result = await _runTake(
        model: model,
        vad: vad,
        audio: audio,
        chunkDelayMs: 4,
      );
      final finals = result.finals;
      expect(finals, hasLength(3));
      for (var i = 0; i < finals.length; i++) {
        expect(finals[i].seq, i, reason: 'every live segment stays in order');
        expect(finals[i].text.trim(), isNotEmpty);
      }
      final done = result.events.whereType<SttDoneEvent>().single;
      expect(done.droppedChunks, 0);
      expect(result.events.whereType<SttErrorEvent>(), isEmpty);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
