import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:sanad_agent/infrastructure/stt/dictation_service.dart';
import 'package:sanad_agent/infrastructure/stt/stt_engine.dart';
import 'package:sanad_agent/infrastructure/stt/stt_model_store.dart';
import 'package:sanad_agent/infrastructure/stt/stt_settings.dart';
import 'package:sanad_agent/infrastructure/stt/stt_types.dart';
import 'package:test/test.dart';

/// A recogniser whose only job is to record what the service asked of it.
class _FakeEngine implements SttEngine {
  _FakeEngine(this.modelId);

  final String modelId;

  bool started = false;
  bool disposed = false;
  bool resetCalled = false;
  bool invalidated = false;

  @override
  bool get warmReusable => !invalidated;

  @override
  void invalidateWarmReuse() => invalidated = true;

  @override
  SttReadyEvent? get ready => null;

  @override
  Stream<SttEvent> get events => const Stream.empty();

  @override
  Future<void> start(
    SttModelFiles files, {
    required String modelId,
    int threads = 2,
    bool useGpu = true,
    String? sherpaNativeDir,
  }) async {
    started = true;
  }

  @override
  void acceptAudio(Uint8List pcm16) {}

  @override
  Future<void> finish() async {}

  @override
  Future<void> reset() async => resetCalled = true;

  @override
  Future<void> cancel() async {}

  @override
  Future<void> dispose() async => disposed = true;
}

void _unusedWorker(dynamic port) {}

/// A real engine handle whose last finish ended unsuccessfully, so the
/// service must retire it instead of parking it warm.
class _RetiredEngine extends SherpaSttEngine {
  _RetiredEngine({this.warmReusable = false}) : super(entryPoint: _unusedWorker);

  bool started = false;
  bool disposed = false;
  bool disposeStarted = false;

  /// Held by a test to keep this retiree's worker alive during disposal.
  Completer<void>? disposeGate;

  @override
  final bool warmReusable;

  @override
  Future<void> start(
    SttModelFiles files, {
    required String modelId,
    int threads = 2,
    bool useGpu = true,
    String? sherpaNativeDir,
  }) async {
    started = true;
  }

  @override
  Future<void> reset() async {}

  @override
  void invalidateWarmReuse() {}

  @override
  Future<void> dispose() async {
    disposeStarted = true;
    final gate = disposeGate;
    if (gate != null) await gate.future;
    disposed = true;
  }
}

void main() {
  late Directory home;
  late List<_FakeEngine> built;

  setUp(() {
    home = Directory.systemTemp.createTempSync('warm-engine-');
    built = <_FakeEngine>[];
  });

  tearDown(() {
    if (home.existsSync()) home.deleteSync(recursive: true);
  });

  void writeConfig(String contents) {
    File('${home.path}/config.yaml').writeAsStringSync(contents);
  }

  DictationService service() => DictationService(
    sanadHome: home.path,
    platformSupported: true,
    engineFactory: () {
      final engine = _FakeEngine('model-${built.length}');
      built.add(engine);
      return engine;
    },
  );

  SttModelFiles files(String id) => SttModelFiles(
    modelId: id,
    encoder: 'encoder.onnx',
    decoder: 'decoder.onnx',
    tokens: 'tokens.txt',
    vad: 'vad.onnx',
    language: 'ar',
  );

  group('warm recogniser', () {
    test('the default config keeps the model for five minutes', () {
      final stt = service();
      expect(stt.settings.keepsModelWarm, isTrue);
      expect(stt.settings.modelIdleMinutes, 5);
      expect(stt.settings.useGpu, defaultSttUseGpu());
    });

    test('an immediate unload frees the engine at the end of a session', () async {
      writeConfig('stt:\n  model_idle_minutes: 0\n');
      final stt = service();
      final engine = await stt.acquireEngine(files('m1')) as _FakeEngine;

      await stt.releaseEngine(engine, 'm1');

      expect(engine.disposed, isTrue);
      expect(stt.hasWarmEngine, isFalse);
    });

    test('a warm engine is reused and reset for the next session', () async {
      final stt = service();
      final first = await stt.acquireEngine(files('m1')) as _FakeEngine;
      await stt.releaseEngine(first, 'm1');
      expect(stt.hasWarmEngine, isTrue);
      expect(first.disposed, isFalse);

      final second = await stt.acquireEngine(files('m1')) as _FakeEngine;

      expect(identical(first, second), isTrue);
      expect(first.resetCalled, isTrue);
      // No second model load: the factory built exactly one engine.
      expect(built, hasLength(1));
      expect(stt.hasWarmEngine, isFalse);
    });

    test('a retired engine is disposed with a limit and never parked warm',
        () async {
      final retired = _RetiredEngine();
      var builds = 0;
      final stt = DictationService(
        sanadHome: home.path,
        platformSupported: true,
        engineFactory: () {
          builds++;
          if (builds == 1) return retired;
          final engine = _FakeEngine('model-${built.length}');
          built.add(engine);
          return engine;
        },
      );
      final first = await stt.acquireEngine(files('m1'));
      expect(identical(first, retired), isTrue);

      await stt.releaseEngine(first, 'm1');
      await Future<void>.delayed(Duration.zero);

      expect(retired.disposed, isTrue);
      expect(stt.hasWarmEngine, isFalse);

      // The next press constructs a healthy replacement instead of reusing
      // the retired worker.
      final second = await stt.acquireEngine(files('m1')) as _FakeEngine;
      expect(identical(second, retired), isFalse);
      expect(second.started, isTrue);
    });

    test('retired and no-warm releases share admission before a third load',
        () async {
      final retired1 = _RetiredEngine()..disposeGate = Completer<void>();
      final retired2 = _RetiredEngine(warmReusable: true);
      writeConfig('stt:\n  model_idle_minutes: 0\n');
      final engines = <SttEngine>[retired1, retired2];
      var builds = 0;
      final stt = DictationService(
        sanadHome: home.path,
        platformSupported: true,
        engineFactory: () {
          builds++;
          if (engines.isNotEmpty) return engines.removeAt(0);
          final engine = _FakeEngine('model-${built.length}');
          built.add(engine);
          return engine;
        },
      );

      final first = await stt.acquireEngine(files('m1'));
      await stt.releaseEngine(first, 'm1');
      await Future<void>.delayed(Duration.zero);
      expect(retired1.disposeStarted, isTrue);
      expect(retired1.disposed, isFalse);
      expect(stt.hasWarmEngine, isFalse);

      // The replacement press loads a second model without waiting for the
      // first retiree's worker to finish freeing.
      final second = await stt.acquireEngine(files('m1'))
          .timeout(const Duration(seconds: 2));
      expect(identical(second, retired2), isTrue);

      await stt.releaseEngine(second, 'm1');
      await Future<void>.delayed(Duration.zero);
      // At most one retiree is disposing at a time: the second waits behind
      // the first, still-alive worker.
      expect(retired2.disposeStarted, isFalse);

      // A further press must not load a third model while retirees live.
      var thirdDone = false;
      final third = stt.acquireEngine(files('m1')).then((engine) {
        thirdDone = true;
        return engine;
      });
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(thirdDone, isFalse);
      expect(builds, 2);

      retired1.disposeGate!.complete();
      final thirdEngine = await third.timeout(const Duration(seconds: 2));
      expect(thirdEngine, isA<_FakeEngine>());
      expect((thirdEngine as _FakeEngine).started, isTrue);
      expect(retired2.disposed, isTrue);
      expect(builds, 3);
    });

    test('switching models drops the warm one instead of stacking', () async {
      final stt = service();
      final first = await stt.acquireEngine(files('m1')) as _FakeEngine;
      await stt.releaseEngine(first, 'm1');

      final second = await stt.acquireEngine(files('m2')) as _FakeEngine;

      expect(identical(first, second), isFalse);
      expect(first.disposed, isTrue);
      expect(second.started, isTrue);
    });

    test('an explicit unload frees the warm model', () async {
      final stt = service();
      final engine = await stt.acquireEngine(files('m1')) as _FakeEngine;
      await stt.releaseEngine(engine, 'm1');

      await stt.unloadWarmEngine();

      expect(engine.disposed, isTrue);
      expect(stt.hasWarmEngine, isFalse);
    });

    test('never unload keeps the engine past the release', () async {
      writeConfig('stt:\n  model_idle_minutes: -1\n');
      final stt = service();
      final engine = await stt.acquireEngine(files('m1')) as _FakeEngine;
      await stt.releaseEngine(engine, 'm1');

      expect(engine.disposed, isFalse);
      expect(stt.hasWarmEngine, isTrue);
    });

    test('a config reload that disables warming frees the engine', () async {
      final stt = service();
      final engine = await stt.acquireEngine(files('m1')) as _FakeEngine;
      await stt.releaseEngine(engine, 'm1');

      writeConfig('stt:\n  model_idle_minutes: 0\n');
      stt.reloadSettings();
      // The unload is scheduled, not awaited by reloadSettings.
      await Future<void>.delayed(Duration.zero);

      expect(engine.disposed, isTrue);
    });
  });
}
