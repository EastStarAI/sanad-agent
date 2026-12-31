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

Future<_TakeResult> _runTake({
  required String model,
  required String vad,
  required Uint8List audio,
  Duration? pauseBeforeFinish,
  Future<void> Function(List<SttEvent> events)? whileFeeding,
}) async {
  final engine = WhisperCppSttEngine();
  final events = <SttEvent>[];
  final logs = <String>[];
  final subscription = engine.events.listen(events.add);
  final logSub = Logger.root.onRecord.listen((record) {
    if (record.loggerName == 'SttEngine') logs.add(record.message);
  });
  addTearDown(() async {
    await subscription.cancel();
    await logSub.cancel();
    await engine.dispose();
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
  for (var offset = 0; offset < audio.length; offset += _chunkBytes) {
    final end = offset + _chunkBytes > audio.length
        ? audio.length
        : offset + _chunkBytes;
    engine.acceptAudio(Uint8List.sublistView(audio, offset, end));
    // Pace the synthetic feed so the worker can acknowledge between chunks and
    // the 200-chunk queue never overflows; real capture arrives at 10/s.
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
  if (whileFeeding != null) await whileFeeding(events);
  if (pauseBeforeFinish != null) {
    await Future<void>.delayed(pauseBeforeFinish);
  }
  final done = engine.events
      .firstWhere((event) => event is SttDoneEvent)
      .timeout(const Duration(seconds: 60));
  await engine.finish();
  await done;
  return _TakeResult(events, logs);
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
        greaterThanOrEqualTo(1),
        reason: 'a pause flush must publish a final while the user speaks',
      );
      final finals = result.finals;
      expect(finals.length, greaterThanOrEqualTo(2));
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
    'a 24 s live group decodes while later audio keeps arriving, no frame lost',
    () async {
      if (!canRun) {
        markTestSkipped(
          'needs Test Home 3 q8 model, pinned Silero VAD and a built runtime',
        );
        return;
      }
      final fixture = fixtureFile.readAsBytesSync();
      final audio = Uint8List(fixture.length * 6);
      for (var i = 0; i < 6; i++) {
        audio.setRange(i * fixture.length, (i + 1) * fixture.length, fixture);
      }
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
        greaterThanOrEqualTo(1),
        reason: 'the 24 s group must decode while the remaining audio waits',
      );
      final finals = result.finals;
      expect(finals.length, greaterThanOrEqualTo(2));
      for (var i = 0; i < finals.length; i++) {
        expect(finals[i].seq, i);
        expect(finals[i].text.trim(), isNotEmpty);
      }
      final done = result.events.whereType<SttDoneEvent>().single;
      expect(done.droppedChunks, 0);
      expect(result.events.whereType<SttErrorEvent>(), isEmpty);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
