/// Task 1384: the voice list commands behind the read-aloud sheet: options,
/// voices, select, sample and the voice package, with their refusals.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/infrastructure/stt/cloud_provider_directory.dart';
import 'package:sanad_agent/infrastructure/tts/cloud_tts_bindings.dart';
import 'package:sanad_agent/infrastructure/tts/cloud_tts_engine.dart';
import 'package:sanad_agent/infrastructure/tts/read_aloud_sample_cache.dart';
import 'package:sanad_agent/infrastructure/tts/read_aloud_source.dart';
import 'package:sanad_agent/infrastructure/tts/tts_engine.dart';
import 'package:sanad_agent/infrastructure/tts/tts_voice_catalog.dart';
import 'package:sanad_agent/infrastructure/tts/tts_voice_store.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/read_aloud_voice_command_handler.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/read_aloud_session_owner.dart';
import 'package:test/test.dart';

import '../../../../support/isolated_sanad_test_home.dart';
import '../../../../support/memory_agent_secret_store.dart';
import '../../../../tts/support/fake_tts_engine.dart';

const _geminiId = 'conn-gemini';
const _key = 'gemini-test-key';

class _TestAuthManager extends AuthManager {
  _TestAuthManager() : super(secretStore: MemoryAgentSecretStore());

  @override
  String? get hardwareId => 'read-aloud-voice-device';
}

class _Directory implements CloudProviderDirectory {
  _Directory({this.key = _key});

  final String? key;

  @override
  CloudProviderRecord? find(String providerId) => switch (providerId) {
    _geminiId => const CloudProviderRecord(
      id: _geminiId,
      templateId: kGeminiTemplateId,
      displayName: 'Gemini',
    ),
    'conn-openai' => const CloudProviderRecord(
      id: 'conn-openai',
      templateId: 'openai',
      displayName: 'OpenAI',
    ),
    _ => null,
  };

  @override
  String? apiKey(String providerId) =>
      providerId == _geminiId || providerId == 'conn-openai' ? key : null;
}

class _FakeStream implements CloudTtsStream {
  final StreamController<List<int>> controller = StreamController<List<int>>();
  bool aborted = false;

  @override
  Stream<List<int>> get bytes => controller.stream;

  @override
  void abort() => aborted = true;
}

class _FakeTransport implements CloudTtsTransport {
  final List<CloudTtsCall> calls = <CloudTtsCall>[];
  final List<_FakeStream> streams = <_FakeStream>[];

  @override
  CloudTtsStream open(CloudTtsCall call) {
    calls.add(call);
    final stream = _FakeStream();
    streams.add(stream);
    return stream;
  }
}

List<int> _geminiAnswer() => utf8.encode(
  'data: ${jsonEncode({
    'event_type': 'step.delta',
    'delta': {
      'type': 'audio',
      'mime_type': 'audio/l16',
      'data': base64Encode([3, 1, 4, 1]),
    },
  })}\n\n'
  'data: ${jsonEncode({
    'event_type': 'interaction.completed',
    'interaction': {'id': 'int_1', 'status': 'completed'},
  })}\n\n',
);

ProviderInstance _instance(String id, String templateId, String name) =>
    ProviderInstance(
      id: id,
      templateId: templateId,
      displayName: name,
      protocol: ProviderProtocol.openaiCompatible,
      authMethod: ProviderAuthMethod.apiKey,
      status: InstanceStatus.ready,
      createdAt: DateTime.utc(2027, 1, 1),
      updatedAt: DateTime.utc(2027, 1, 1),
    );

/// Serves one archive on loopback, optionally paced for a cancel mid-flight.
class _ArchiveServer {
  _ArchiveServer(
    this.bytes, {
    this.chunkBytes = 0,
    this.chunkPause = Duration.zero,
  });

  final Uint8List bytes;
  final int chunkBytes;
  final Duration chunkPause;
  int requests = 0;
  late HttpServer server;

  String get url =>
      'http://${server.address.address}:${server.port}/pkg.tar.gz';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      requests++;
      final response = request.response;
      response.statusCode = HttpStatus.ok;
      response.contentLength = bytes.length;
      if (chunkBytes <= 0) {
        response.add(bytes);
      } else {
        for (var start = 0; start < bytes.length; start += chunkBytes) {
          final end = min(start + chunkBytes, bytes.length);
          response.add(bytes.sublist(start, end));
          await response.flush();
          if (chunkPause > Duration.zero) {
            await Future<void>.delayed(chunkPause);
          }
        }
      }
      await response.close();
    });
  }

  Future<void> stop() => server.close(force: true);
}

Future<({Uint8List archive, TtsVoicePackage package})> _makeArchive(
  Directory work, {
  int padding = 0,
}) async {
  final folder = Directory('${work.path}/pkg')..createSync(recursive: true);
  final helper = File('${folder.path}/eghelper')
    ..writeAsStringSync('#!/bin/sh\nexit 0\n');
  await Process.run('chmod', ['755', helper.path]);
  var unpacked = helper.lengthSync();
  if (padding > 0) {
    final random = Random(7);
    final pad = File('${folder.path}/padding.bin')
      ..writeAsBytesSync(
        Uint8List.fromList(
          List<int>.generate(padding, (_) => random.nextInt(256)),
        ),
      );
    unpacked += pad.lengthSync();
  }
  final archive = File('${work.path}/eghelper-1.0.0-test.tar.gz');
  final tar = await Process.run('tar', [
    '-czf',
    archive.path,
    '-C',
    folder.path,
    'eghelper',
    if (padding > 0) 'padding.bin',
  ]);
  expect(tar.exitCode, 0, reason: '${tar.stderr}');
  final bytes = archive.readAsBytesSync();
  final package = TtsVoicePackage(
    target: 'macos-arm64',
    version: '1.0.0',
    sha256: sha256.convert(bytes).toString(),
    packedBytes: bytes.length,
    unpackedBytes: unpacked,
    executables: const ['eghelper'],
  );
  return (archive: bytes, package: package);
}

TtsVoicePackage _withUrl(TtsVoicePackage package, String url) =>
    TtsVoicePackage(
      target: package.target,
      version: package.version,
      url: url,
      sha256: package.sha256,
      packedBytes: package.packedBytes,
      unpackedBytes: package.unpackedBytes,
      executables: package.executables,
    );

void main() {
  useIsolatedSanadTestHome();

  late String home;
  late ReadAloudSourceStore source;
  late FakeTtsEngine local;
  late _FakeTransport transport;
  late ReadAloudSampleCache cache;
  late bool installed;
  late List<ProviderInstance> instances;
  late _Directory directory;
  late TtsVoicePackage? package;
  late TtsVoiceStore voiceStore;
  late ReadAloudVoiceCommandHandler handler;
  late List<({String event, Map<String, dynamic> payload})> emitted;
  var cursor = 0;

  void emit(Map<String, dynamic> envelope) {
    emitted.add((
      event: envelope['event'] as String,
      payload: Map<String, dynamic>.from(envelope['payload'] as Map),
    ));
  }

  Future<({String event, Map<String, dynamic> payload})> next({
    String? event,
    String? requestId,
  }) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (DateTime.now().isBefore(deadline)) {
      for (var i = cursor; i < emitted.length; i++) {
        final entry = emitted[i];
        if (event != null && entry.event != event) continue;
        if (requestId != null && entry.payload['request_id'] != requestId) {
          continue;
        }
        cursor = i + 1;
        return entry;
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    fail(
      'no "$event" for $requestId; saw '
      '${emitted.map((e) => '${e.event}:${e.payload['code'] ?? ''}').toList()}',
    );
  }

  void send(String command, Map<String, dynamic> payload) => handler.handle(
    command: command,
    payload: payload,
    client: 'socket-1',
    emitEnvelope: (envelope) async => emit(envelope),
  );

  Future<List<Map<String, dynamic>>> sampleResult(String requestId) async {
    final events = <Map<String, dynamic>>[];
    while (true) {
      final entry = await next(requestId: requestId);
      events.add({'event': entry.event, ...entry.payload});
      if (entry.event == CanonicalEventTypes.readAloudDone ||
          entry.event == CanonicalEventTypes.readAloudError) {
        return events;
      }
    }
  }

  Future<void> waitFor(bool Function() check, String what) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (DateTime.now().isBefore(deadline)) {
      if (check()) return;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('timed out waiting for $what');
  }

  setUp(() async {
    home = getSanadHome();
    getIt.registerSingleton<AuthManager>(_TestAuthManager());
    source = ReadAloudSourceStore(sanadHome: home);
    local = FakeTtsEngine();
    transport = _FakeTransport();
    cache = ReadAloudSampleCache(sanadHome: home);
    installed = false;
    instances = [
      _instance(_geminiId, kGeminiTemplateId, 'Gemini'),
      _instance('conn-openai', 'openai', 'OpenAI'),
    ];
    directory = _Directory();
    package = const TtsVoicePackage(
      target: 'macos-arm64',
      version: '1.0.0',
      packedBytes: 0,
      unpackedBytes: 0,
      executables: ['eghelper'],
    );
    voiceStore = TtsVoiceStore(sanadHome: home, httpClient: HttpClient.new);
    emitted = [];
    cursor = 0;
    handler = ReadAloudVoiceCommandHandler(
      source: source,
      sessions: ReadAloudSessionOwner(engine: () => local),
      localInstalled: () => installed,
      localEngine: () => local,
      instances: () => instances,
      providers: directory,
      voiceStore: voiceStore,
      package: () => package,
      cloudTransport: transport,
      sampleCache: cache,
    );
  });

  group('read_aloud.options', () {
    test('lists the local model and the connected voice providers', () async {
      installed = true;
      send(CanonicalEventTypes.readAloudOptions, {'request_id': 'o1'});
      final answer = await next(requestId: 'o1');
      expect(answer.event, CanonicalEventTypes.readAloudOptionsResult);
      final localModels = (answer.payload['local_models'] as List).cast<Map>();
      expect(localModels, hasLength(1));
      final localModel = localModels.single;
      expect(localModel['id'], 'eghelper');
      expect(localModel['installed'], isTrue);
      expect(localModel['hosted'], isFalse);
      expect(localModel['download_bytes'], 0);
      expect((localModel['voices'] as List).cast<Map>().map((v) => v['id']), [
        'male',
        'female',
      ]);
      final providers = (answer.payload['providers'] as List).cast<Map>();
      expect(
        providers,
        hasLength(1),
        reason: 'only providers with a voice binding',
      );
      final gemini = providers.single;
      expect(gemini['provider_id'], _geminiId);
      expect(gemini['name'], 'Gemini');
      expect(gemini['ready'], isTrue);
      expect(gemini['voice_count'], 30);
      expect((gemini['models'] as List).map((m) => m['id']), [
        kGeminiFlashLiteTtsModel,
        kGeminiFlashTtsModel,
      ]);
      expect(transport.calls, isEmpty);
    });

    test('a provider without a key is listed with its reason', () async {
      directory = _Directory(key: null);
      handler = ReadAloudVoiceCommandHandler(
        source: source,
        sessions: ReadAloudSessionOwner(engine: () => local),
        localInstalled: () => installed,
        instances: () => instances,
        providers: directory,
        voiceStore: voiceStore,
        package: () => package,
        cloudTransport: transport,
        sampleCache: cache,
      );
      send(CanonicalEventTypes.readAloudOptions, {'request_id': 'o2'});
      final answer = await next(requestId: 'o2');
      final gemini = (answer.payload['providers'] as List).cast<Map>().single;
      expect(gemini['ready'], isFalse);
      expect(gemini['reason'], 'missing_key');
    });
  });

  group('read_aloud.voices', () {
    test(
      'answers the local and the cloud voices, with gender only when stated',
      () async {
        send(CanonicalEventTypes.readAloudVoices, {
          'request_id': 'v1',
          'provider_id': 'local',
          'model': 'eghelper',
        });
        final localAnswer = await next(requestId: 'v1');
        expect(localAnswer.event, CanonicalEventTypes.readAloudVoicesResult);
        final localVoices = (localAnswer.payload['voices'] as List).cast<Map>();
        expect(localVoices.map((v) => v['id']), ['male', 'female']);
        expect(localVoices.first['language'], 'ar-EG');
        expect(localVoices.first['gender'], 'male');

        send(CanonicalEventTypes.readAloudVoices, {
          'request_id': 'v2',
          'provider_id': _geminiId,
          'model': kGeminiFlashLiteTtsModel,
        });
        final cloudAnswer = await next(requestId: 'v2');
        final voices = (cloudAnswer.payload['voices'] as List).cast<Map>();
        expect(voices, hasLength(30));
        expect(voices.first['id'], 'Zephyr');
        expect(voices.first['language'], 'ar-EG');
        expect(voices.first.containsKey('gender'), isFalse);
      },
    );

    test(
      'refuses an unknown provider, unsupported template and unknown model',
      () async {
        send(CanonicalEventTypes.readAloudVoices, {
          'request_id': 'v3',
          'provider_id': 'gone',
          'model': kGeminiFlashLiteTtsModel,
        });
        expect(
          (await next(requestId: 'v3')).payload['code'],
          'provider_not_found',
        );

        send(CanonicalEventTypes.readAloudVoices, {
          'request_id': 'v4',
          'provider_id': 'conn-openai',
          'model': 'gpt-4o-mini-tts',
        });
        expect(
          (await next(requestId: 'v4')).payload['code'],
          'unsupported_provider',
        );

        send(CanonicalEventTypes.readAloudVoices, {
          'request_id': 'v5',
          'provider_id': _geminiId,
          'model': 'no-such-model',
        });
        expect((await next(requestId: 'v5')).payload['code'], 'unknown_model');

        send(CanonicalEventTypes.readAloudVoices, {
          'request_id': 'v6',
          'provider_id': _geminiId,
        });
        expect(
          (await next(requestId: 'v6')).payload['code'],
          'invalid_request',
        );
      },
    );
  });

  group('read_aloud.select', () {
    test('stores a cloud choice and answers its ready state', () async {
      send(CanonicalEventTypes.readAloudSelect, {
        'request_id': 's1',
        'provider_id': _geminiId,
        'model': kGeminiFlashTtsModel,
        'voice': 'Puck',
      });
      final answer = await next(requestId: 's1');
      expect(answer.event, CanonicalEventTypes.readAloudState);
      expect(answer.payload['source'], 'cloud');
      expect(answer.payload['provider_id'], _geminiId);
      expect(answer.payload['provider_name'], 'Gemini');
      expect(answer.payload['model'], kGeminiFlashTtsModel);
      expect(answer.payload['voice'], 'Puck');
      expect(answer.payload['ready'], isTrue);
      final stored = source.readState().choice!;
      expect(stored.isCloud, isTrue);
      expect(stored.providerId, _geminiId);
      expect(stored.model, kGeminiFlashTtsModel);
      expect(stored.voice, 'Puck');
    });

    test(
      'choosing local again stores the voice and reports not_installed',
      () async {
        await source.write(
          const ReadAloudChoice.cloud(
            providerId: _geminiId,
            model: kGeminiFlashLiteTtsModel,
            voice: 'Kore',
          ),
        );
        send(CanonicalEventTypes.readAloudSelect, {
          'request_id': 's2',
          'provider_id': 'local',
          'model': 'eghelper',
          'voice': 'female',
        });
        final answer = await next(requestId: 's2');
        expect(answer.event, CanonicalEventTypes.readAloudState);
        expect(answer.payload['source'], 'local');
        expect(answer.payload['voice'], 'female');
        expect(answer.payload['ready'], isFalse);
        expect(answer.payload['reason'], 'not_installed');
        expect(source.readState().choice!.isCloud, isFalse);
      },
    );

    test(
      'refuses unknown voice, unknown model, removed provider and bad shape',
      () async {
        send(CanonicalEventTypes.readAloudSelect, {
          'request_id': 's3',
          'provider_id': _geminiId,
          'model': kGeminiFlashLiteTtsModel,
          'voice': 'Nobody',
        });
        expect((await next(requestId: 's3')).payload['code'], 'unknown_voice');

        send(CanonicalEventTypes.readAloudSelect, {
          'request_id': 's4',
          'provider_id': _geminiId,
          'model': 'no-such-model',
          'voice': 'Kore',
        });
        expect((await next(requestId: 's4')).payload['code'], 'unknown_model');

        send(CanonicalEventTypes.readAloudSelect, {
          'request_id': 's5',
          'provider_id': 'gone',
          'model': kGeminiFlashLiteTtsModel,
          'voice': 'Kore',
        });
        expect(
          (await next(requestId: 's5')).payload['code'],
          'provider_not_found',
        );

        send(CanonicalEventTypes.readAloudSelect, {
          'request_id': 's6',
          'provider_id': 'local',
          'model': 'eghelper',
          'voice': 'robot',
        });
        expect((await next(requestId: 's6')).payload['code'], 'unknown_voice');

        send(CanonicalEventTypes.readAloudSelect, {'request_id': 's7'});
        expect(
          (await next(requestId: 's7')).payload['code'],
          'invalid_request',
        );
        expect(source.readState().choice, isNull);
      },
    );
  });

  group('read_aloud.sample', () {
    test(
      'sample leaves the stored choice alone and speaks the interface language',
      () async {
        await source.write(
          const ReadAloudChoice.cloud(
            providerId: _geminiId,
            model: kGeminiFlashLiteTtsModel,
            voice: 'Kore',
          ),
        );
        send(CanonicalEventTypes.readAloudSample, {
          'request_id': 'p1',
          'provider_id': 'local',
          'model': 'eghelper',
          'voice': 'female',
          'language': 'ar',
        });
        await waitFor(() => local.spoken.isNotEmpty, 'local sample');
        expect(local.spoken.single.voice, TtsVoice.female);
        expect(local.spoken.single.text, kReadAloudSampleSentences['ar']);
        local.spoken.single.sound.add(Uint8List.fromList([2, 4]));
        await local.spoken.single.sound.close();
        final events = await sampleResult('p1');
        expect(events.map((e) => e['event']), [
          CanonicalEventTypes.readAloudAudio,
          CanonicalEventTypes.readAloudDone,
        ]);
        expect(source.readState().choice!.providerId, _geminiId);
      },
    );

    test(
      'a cloud sample is cached: the second hearing makes no request',
      () async {
        send(CanonicalEventTypes.readAloudSample, {
          'request_id': 'p2',
          'provider_id': _geminiId,
          'model': kGeminiFlashLiteTtsModel,
          'voice': 'Puck',
          'language': 'en',
        });
        await waitFor(
          () => transport.calls.isNotEmpty,
          'first cloud sample request',
        );
        for (final byte in _geminiAnswer()) {
          transport.streams.single.controller.add([byte]);
        }
        await transport.streams.single.controller.close();
        final first = await sampleResult('p2');
        expect(first.last['event'], CanonicalEventTypes.readAloudDone);
        expect(transport.calls, hasLength(1));
        expect(source.readState().choice, isNull);
        final key = ReadAloudSampleCache.keyFor(
          templateId: kGeminiTemplateId,
          model: kGeminiFlashLiteTtsModel,
          voiceId: 'Puck',
          language: 'en',
        );
        expect(File(cache.pathFor(key)).existsSync(), isTrue);

        send(CanonicalEventTypes.readAloudSample, {
          'request_id': 'p3',
          'provider_id': _geminiId,
          'model': kGeminiFlashLiteTtsModel,
          'voice': 'Puck',
          'language': 'en',
        });
        final second = await sampleResult('p3');
        expect(second.last['event'], CanonicalEventTypes.readAloudDone);
        expect(transport.calls, hasLength(1));
        final pcm = [
          for (final event in second)
            if (event['event'] == CanonicalEventTypes.readAloudAudio)
              ...base64Decode(event['pcm'] as String),
        ];
        expect(pcm, [3, 1, 4, 1]);
      },
    );

    test(
      'refuses unknown voice, removed provider and an unsupported language',
      () async {
        send(CanonicalEventTypes.readAloudSample, {
          'request_id': 'p4',
          'provider_id': _geminiId,
          'model': kGeminiFlashLiteTtsModel,
          'voice': 'Nobody',
          'language': 'en',
        });
        expect((await next(requestId: 'p4')).payload['code'], 'unknown_voice');

        send(CanonicalEventTypes.readAloudSample, {
          'request_id': 'p5',
          'provider_id': 'gone',
          'model': kGeminiFlashLiteTtsModel,
          'voice': 'Kore',
          'language': 'en',
        });
        expect(
          (await next(requestId: 'p5')).payload['code'],
          'provider_not_found',
        );

        send(CanonicalEventTypes.readAloudSample, {
          'request_id': 'p6',
          'provider_id': 'local',
          'model': 'eghelper',
          'voice': 'male',
          'language': 'fr',
        });
        expect(
          (await next(requestId: 'p6')).payload['code'],
          'unsupported_language',
        );
        expect(local.spoken, isEmpty);
        expect(transport.calls, isEmpty);
      },
    );
  });

  group('read_aloud.package', () {
    test('not hosted is its own clear answer', () async {
      send(CanonicalEventTypes.readAloudPackage, {
        'request_id': 'k1',
        'action': 'install',
      });
      final error = await next(event: 'error', requestId: 'k1');
      expect(error.payload['code'], 'not_hosted');
      final status = await next(
        event: CanonicalEventTypes.readAloudPackageStatus,
        requestId: 'k1',
      );
      expect(status.payload['installed'], isFalse);
      expect(status.payload['installing'], isFalse);
    });

    test('an unsupported platform refuses package commands', () async {
      package = null;
      send(CanonicalEventTypes.readAloudPackage, {
        'request_id': 'k2',
        'action': 'delete',
      });
      expect(
        (await next(requestId: 'k2')).payload['code'],
        'unsupported_platform',
      );
      send(CanonicalEventTypes.readAloudPackage, {
        'request_id': 'k3',
        'action': 'explode',
      });
      expect((await next(requestId: 'k3')).payload['code'], 'invalid_request');
    });

    test(
      'install reports progress and lands installed; delete removes it',
      () async {
        final work = Directory('$home/fixture')..createSync(recursive: true);
        final fixture = await _makeArchive(work);
        final server = _ArchiveServer(fixture.archive);
        await server.start();
        addTearDown(server.stop);
        package = _withUrl(fixture.package, server.url);

        send(CanonicalEventTypes.readAloudPackage, {
          'request_id': 'k4',
          'action': 'install',
        });
        final started = await next(
          event: CanonicalEventTypes.readAloudPackageStatus,
          requestId: 'k4',
        );
        expect(started.payload['installing'], isTrue);
        final progress = await next(
          event: CanonicalEventTypes.readAloudPackageProgress,
          requestId: 'k4',
        );
        expect(progress.payload['target'], package!.target);
        expect(progress.payload['total_bytes'], fixture.package.packedBytes);
        expect(progress.payload['phase'], isA<String>());
        final done = await next(
          event: CanonicalEventTypes.readAloudPackageStatus,
          requestId: 'k4',
        );
        expect(done.payload['installed'], isTrue);
        expect(done.payload['installing'], isFalse);
        expect(voiceStore.isInstalled(package!), isTrue);

        send(CanonicalEventTypes.readAloudPackage, {
          'request_id': 'k5',
          'action': 'delete',
        });
        final deleted = await next(
          event: CanonicalEventTypes.readAloudPackageStatus,
          requestId: 'k5',
        );
        expect(deleted.payload['installed'], isFalse);
        expect(voiceStore.isInstalled(package!), isFalse);
      },
    );

    test('cancel stops a running install and answers its status', () async {
      final work = Directory('$home/fixture-cancel')
        ..createSync(recursive: true);
      final fixture = await _makeArchive(work, padding: 400 * 1024);
      final server = _ArchiveServer(
        fixture.archive,
        chunkBytes: 8 * 1024,
        chunkPause: const Duration(milliseconds: 40),
      );
      await server.start();
      addTearDown(server.stop);
      package = _withUrl(fixture.package, server.url);

      send(CanonicalEventTypes.readAloudPackage, {
        'request_id': 'k6',
        'action': 'install',
      });
      await next(
        event: CanonicalEventTypes.readAloudPackageProgress,
        requestId: 'k6',
      );
      send(CanonicalEventTypes.readAloudPackage, {
        'request_id': 'k7',
        'action': 'cancel',
      });
      final cancelAnswer = await next(
        event: CanonicalEventTypes.readAloudPackageStatus,
        requestId: 'k7',
      );
      expect(cancelAnswer.payload.containsKey('installed'), isTrue);
      final terminal = await next(
        event: CanonicalEventTypes.readAloudPackageStatus,
        requestId: 'k6',
      );
      expect(terminal.payload['installing'], isFalse);
      expect(terminal.payload['installed'], isFalse);
      expect(
        emitted.where(
          (e) => e.event == 'error' && e.payload['request_id'] == 'k6',
        ),
        isEmpty,
      );
    });
  });
}
