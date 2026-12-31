// Upgrade/backfill policy for the optional whisper.cpp Silero VAD.
//
// An older Home already has the recognizer checkpoint. On daemon start the
// service must fetch the small shared VAD once in the background without
// blocking a take, and a later take must load a fresh warm recognizer with it.
// If that background download fails, batch dictation stays usable and there is
// no retry loop.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:logging/logging.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_service.dart';
import 'package:sanad_agent/infrastructure/stt/stt_catalog.dart';
import 'package:sanad_agent/infrastructure/stt/stt_engine.dart';
import 'package:sanad_agent/infrastructure/stt/stt_model_store.dart';
import 'package:sanad_agent/infrastructure/stt/stt_settings.dart';
import 'package:sanad_agent/infrastructure/stt/stt_types.dart';
import 'package:test/test.dart';

class _FakeEngine implements SttEngine {
  _FakeEngine(this.sourceFiles);

  final SttModelFiles sourceFiles;
  bool started = false;
  bool disposed = false;
  bool resetCalled = false;

  @override
  bool get warmReusable => true;

  @override
  void invalidateWarmReuse() {}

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

void main() {
  late Directory home;
  late HttpServer server;
  late String baseUrl;
  late List<_FakeEngine> built;
  final requests = <String>[];

  setUp(() async {
    home = Directory.systemTemp.createTempSync('whisper-vad-backfill-');
    built = <_FakeEngine>[];
    requests.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://${server.address.address}:${server.port}';
  });

  tearDown(() async {
    await server.close(force: true);
    if (home.existsSync()) home.deleteSync(recursive: true);
  });

  SttCatalogEntry oldHomeEntry() {
    final entry = defaultSttEntry;
    expect(entry.engine, SttEngineKind.whisperCpp);
    Directory('${home.path}/models/stt/${entry.id}').createSync(recursive: true);
    final checkpoint = File(
      '${home.path}/models/stt/${entry.id}/${entry.files.single.name}',
    );
    final handle = checkpoint.openSync(mode: FileMode.write);
    handle.truncateSync(entry.files.single.sizeBytes);
    handle.closeSync();
    return entry;
  }

  SttModelStore storeWithVad(Uint8List vadPayload) {
    return SttModelStore(
      sanadHome: home.path,
      sharedWhisperVadAsset: SttModelFile(
        name: kSileroWhisperVadFile.name,
        url: '$baseUrl/vad.bin',
        sizeBytes: vadPayload.length,
        sha256: sha256.convert(vadPayload).toString(),
      ),
    );
  }

  DictationService serviceFor(SttModelStore store) {
    return DictationService(
      sanadHome: home.path,
      platformSupported: true,
      whisperRuntimeAvailable: () => true,
      store: store,
      engineFor: (files) {
        final engine = _FakeEngine(files);
        built.add(engine);
        return engine;
      },
    );
  }

  test('old Home with a failing VAD download still takes without blocking', () async {
    final entry = oldHomeEntry();
    final requested = Completer<void>();
    final release = Completer<void>();
    server.listen((request) async {
      requests.add(request.uri.path);
      if (!requested.isCompleted) requested.complete();
      await release.future;
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
    });
    final store = storeWithVad(utf8.encode('fake vad'));
    final warning = _expectLog(
      'dictation whisper VAD unavailable: download_failed',
    );
    final service = serviceFor(store);
    await requested.future.timeout(const Duration(seconds: 5));

    final files = service.store.resolve(
      const SttSettings(),
      selectedModelId: entry.id,
    );
    expect(files, isNotNull);
    expect(files!.vad, isEmpty);
    final engine = await service.acquireEngine(files).timeout(
      const Duration(seconds: 1),
    ) as _FakeEngine;
    expect(engine.started, isTrue, reason: 'the take does not await VAD');
    await service.releaseEngine(engine, entry.id);

    release.complete();
    await warning.future.timeout(const Duration(seconds: 10));
    expect(requests, ['/vad.bin']);
    expect(File(service.store.whisperVadPath).existsSync(), isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(requests, hasLength(1), reason: 'failed backfill is one-shot');
  });

  test('old Home backfills VAD once and the next take uses it', () async {
    final entry = oldHomeEntry();
    final vadPayload = Uint8List.fromList(utf8.encode('pinned silero vad'));
    final requested = Completer<void>();
    final release = Completer<void>();
    server.listen((request) async {
      requests.add(request.uri.path);
      if (!requested.isCompleted) requested.complete();
      await release.future;
      request.response.add(vadPayload);
      await request.response.close();
    });
    final store = storeWithVad(vadPayload);
    final ready = _expectLog('dictation whisper VAD ready: ${entry.id}');
    final service = serviceFor(store);
    await requested.future.timeout(const Duration(seconds: 5));

    final before = service.store.resolve(
      const SttSettings(),
      selectedModelId: entry.id,
    );
    expect(before, isNotNull);
    expect(before!.vad, isEmpty);
    final first = await service.acquireEngine(before).timeout(
      const Duration(seconds: 1),
    ) as _FakeEngine;
    await service.releaseEngine(first, entry.id);
    expect(service.hasWarmEngine, isTrue);

    release.complete();
    await ready.future.timeout(const Duration(seconds: 10));
    expect(requests, ['/vad.bin']);
    expect(
      File(service.store.whisperVadPath).readAsBytesSync(),
      vadPayload,
    );
    final after = service.store.resolve(
      const SttSettings(),
      selectedModelId: entry.id,
    );
    expect(after, isNotNull);
    expect(after!.vad, service.store.whisperVadPath);

    final second = await service.acquireEngine(after) as _FakeEngine;
    expect(
      identical(first, second),
      isFalse,
      reason: 'a warm recognizer without the new VAD is not reused',
    );
    expect(first.disposed, isTrue);
    expect(second.started, isTrue);
    expect(built, hasLength(2));
    expect(second.sourceFiles.vad, isNotEmpty);
    await service.releaseEngine(second, entry.id);
  });

  test('a warm recognizer is not reused when VAD availability changes', () async {
    server.listen((request) async {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
    });
    final store = SttModelStore(sanadHome: home.path);
    final service = DictationService(
      sanadHome: home.path,
      platformSupported: true,
      store: store,
      engineFor: (files) {
        final engine = _FakeEngine(files);
        built.add(engine);
        return engine;
      },
    );
    final filesWithoutVad = const SttModelFiles(
      modelId: 'entry',
      encoder: '',
      decoder: '',
      tokens: '',
      vad: '',
      language: 'ar',
      engine: SttEngineKind.whisperCpp,
      model: '/tmp/model.bin',
    );
    final first = await service.acquireEngine(filesWithoutVad) as _FakeEngine;
    await service.releaseEngine(first, 'entry');
    final filesWithVad = SttModelFiles(
      modelId: filesWithoutVad.modelId,
      encoder: filesWithoutVad.encoder,
      decoder: filesWithoutVad.decoder,
      tokens: filesWithoutVad.tokens,
      vad: '/home/models/stt/_shared/${kSileroWhisperVadFile.name}',
      language: 'ar',
      engine: SttEngineKind.whisperCpp,
      model: filesWithoutVad.model,
    );
    final second = await service.acquireEngine(filesWithVad) as _FakeEngine;

    expect(identical(first, second), isFalse);
    expect(first.disposed, isTrue);
    expect(first.resetCalled, isFalse);
    expect(second.started, isTrue);
    await service.releaseEngine(second, 'entry');
  });
}

Completer<void> _expectLog(String message) {
  Logger.root.level = Level.ALL;
  final completer = Completer<void>();
  late final StreamSubscription<LogRecord> sub;
  sub = Logger.root.onRecord.listen((record) {
    if (record.message == message) {
      if (!completer.isCompleted) completer.complete();
      unawaited(sub.cancel());
    }
  });
  return completer;
}
