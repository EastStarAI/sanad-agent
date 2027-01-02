/// Task 1384: the voice list and choice commands behind the read-aloud sheet:
/// options, voices and select, with their refusals and stored-choice rules.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/infrastructure/stt/cloud_provider_directory.dart';
import 'package:sanad_agent/infrastructure/stt/cloud_transcription_bindings.dart'
    show kGroqTemplateId;
import 'package:sanad_agent/infrastructure/tts/cloud_tts_bindings.dart';
import 'package:sanad_agent/infrastructure/tts/cloud_tts_engine.dart';
import 'package:sanad_agent/infrastructure/tts/read_aloud_sample_cache.dart';
import 'package:sanad_agent/infrastructure/tts/tts_engine.dart';
import 'package:sanad_agent/infrastructure/tts/read_aloud_source.dart';
import 'package:sanad_agent/infrastructure/stt/stt_types.dart';
import 'package:sanad_agent/infrastructure/tts/read_aloud_state.dart';
import 'package:sanad_agent/infrastructure/tts/tts_voice_catalog.dart';
import 'package:sanad_agent/infrastructure/tts/tts_voice_store.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/read_aloud_command_handler.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/read_aloud_session_owner.dart';
import 'package:test/test.dart';

import '../../../../support/isolated_sanad_test_home.dart';
import '../../../../support/memory_agent_secret_store.dart';
import '../../../../tts/support/fake_tts_engine.dart';

const _geminiId = 'conn-gemini';
const _groqId = 'conn-groq';
const _openRouterId = 'conn-openrouter';
const _routerMaiModel = 'microsoft/mai-voice-2.1';
const _routerMaiFlashModel = 'microsoft/mai-voice-2.1-flash';
const _key = 'gemini-test-key';

class _TestAuthManager extends AuthManager {
  _TestAuthManager() : super(secretStore: MemoryAgentSecretStore());

  @override
  String? get hardwareId => 'read-aloud-voice-device';
}

class _Directory implements CloudProviderDirectory, CloudProviderSignInState {
  _Directory({this.key = _key, this.invalidSignIn = false});

  String? key;
  bool invalidSignIn;
  bool elevenRemoved = false;

  @override
  CloudProviderRecord? find(String providerId) => switch (providerId) {
    _geminiId => const CloudProviderRecord(
      id: _geminiId,
      templateId: kGeminiTemplateId,
      displayName: 'Gemini',
    ),
    _groqId => const CloudProviderRecord(
      id: _groqId,
      templateId: kGroqTemplateId,
      displayName: 'Groq',
    ),
    _openRouterId => const CloudProviderRecord(
      id: _openRouterId,
      templateId: kOpenRouterTemplateId,
      displayName: 'OpenRouter',
    ),
    'conn-openai' => const CloudProviderRecord(
      id: 'conn-openai',
      templateId: 'openai',
      displayName: 'OpenAI',
    ),
    'conn-eleven' when !elevenRemoved => const CloudProviderRecord(
      id: 'conn-eleven',
      templateId: kElevenLabsTemplateId,
      displayName: 'ElevenLabs',
    ),
    _ => null,
  };

  @override
  String? apiKey(String providerId) =>
      providerId == _geminiId ||
          providerId == 'conn-openai' ||
          providerId == 'conn-eleven' ||
          providerId == _groqId ||
          providerId == _openRouterId
      ? key
      : null;

  @override
  bool signInInvalid(String providerId) =>
      providerId == _geminiId && invalidSignIn;
}

class _FakeStream implements CloudTtsStream {
  final StreamController<List<int>> controller = StreamController<List<int>>();

  @override
  Stream<List<int>> get bytes => controller.stream;

  @override
  void abort() {}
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

List<int> _sse(Map<String, dynamic> event) =>
    utf8.encode('data: ${jsonEncode(event)}\n\n');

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

void main() {
  useIsolatedSanadTestHome();

  late String home;
  late ReadAloudSourceStore source;
  late bool installed;
  late List<ProviderInstance> instances;
  late _Directory directory;
  late ReadAloudCommandHandler handler;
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

  late FakeTtsEngine localEngine;
  late _FakeTransport transport;
  late ReadAloudSampleCache sampleCache;

  void rebuild([_Directory? selected]) {
    handler = ReadAloudCommandHandler(
      sessions: ReadAloudSessionOwner(engine: FakeTtsEngine.new),
      available: () => installed,
      source: source,
      localInstalled: () => installed,
      instances: () => instances,
      providers: selected ?? directory,
      localEngine: () => localEngine,
      cloudTransport: transport,
      sampleCache: sampleCache,
    );
  }

  setUp(() async {
    home = getSanadHome();
    getIt.registerSingleton<AuthManager>(_TestAuthManager());
    source = ReadAloudSourceStore(sanadHome: home);
    installed = true;
    instances = [
      _instance(_geminiId, kGeminiTemplateId, 'Gemini'),
      _instance('conn-openai', 'openai', 'OpenAI'),
    ];
    directory = _Directory();
    localEngine = FakeTtsEngine();
    transport = _FakeTransport();
    sampleCache = ReadAloudSampleCache(sanadHome: home);
    emitted = [];
    cursor = 0;
    rebuild();
  });

  group('read_aloud.options', () {
    test(
      'lists OpenRouter, Groq and Gemini together with distinct counts',
      () async {
        instances = [
          _instance(_openRouterId, kOpenRouterTemplateId, 'OpenRouter'),
          _instance(_groqId, kGroqTemplateId, 'Groq'),
          _instance(_geminiId, kGeminiTemplateId, 'Gemini'),
        ];
        send(CanonicalEventTypes.readAloudOptions, {'request_id': 'o-models'});
        final answer = await next(requestId: 'o-models');
        expect(answer.event, CanonicalEventTypes.readAloudOptionsResult);
        final providers = (answer.payload['providers'] as List).cast<Map>();
        expect(
          {for (final row in providers) row['provider_id']: row['voice_count']},
          {_openRouterId: 224, _groqId: 12, _geminiId: 30},
        );
        final router = providers.singleWhere(
          (row) => row['provider_id'] == _openRouterId,
        );
        expect(
          (router['models'] as List).cast<Map>().map((m) => m['id']),
          containsAll([
            kOpenRouterDefaultModel,
            _routerMaiModel,
            _routerMaiFlashModel,
          ]),
        );
        final modelCounts = {
          for (final m in (router['models'] as List).cast<Map>())
            m['id'] as String: m['voice_count'] as int?,
        };
        expect(modelCounts[kOpenRouterDefaultModel], 30);
        expect(modelCounts[_routerMaiModel], 97);
        expect(modelCounts[_routerMaiFlashModel], 97);
        expect(
          modelCounts.entries
              .where((entry) => entry.key.startsWith('google/'))
              .map((entry) => entry.value),
          everyElement(30),
        );
      },
    );
    test('lists the local model and only usable voice providers', () async {
      send(CanonicalEventTypes.readAloudOptions, {'request_id': 'o1'});
      final answer = await next(requestId: 'o1');
      expect(answer.event, CanonicalEventTypes.readAloudOptionsResult);
      final localModel = (answer.payload['local_models'] as List)
          .cast<Map>()
          .single;
      expect(localModel['id'], 'eghelper');
      expect(localModel['name'], 'Egyptian Arabic');
      expect(localModel['installed'], isTrue);
      expect(localModel['download_bytes'], isA<int>());
      expect(localModel.containsKey('version'), isFalse);
      expect(localModel.containsKey('target'), isFalse);
      expect(localModel.containsKey('hosted'), isFalse);
      expect(localModel.containsKey('installed_bytes'), isFalse);
      final voices = (localModel['voices'] as List).cast<Map>();
      expect(voices.map((v) => v['id']), ['male', 'female']);
      expect(voices.map((v) => v['gender']), ['male', 'female']);
      expect(voices.first.containsKey('language'), isFalse);

      final providers = (answer.payload['providers'] as List).cast<Map>();
      expect(providers, hasLength(1));
      final gemini = providers.single;
      expect(gemini['provider_id'], _geminiId);
      expect(gemini['name'], 'Gemini');
      expect(gemini['voice_count'], 30);
      expect(gemini['default_model'], kGeminiFlashLiteTtsModel);
      expect(gemini['default_voice'], 'Kore');
      expect(localModel['default_voice'], 'male');
      expect(gemini.containsKey('template_id'), isFalse);
      expect(gemini.containsKey('ready'), isFalse);
      expect((gemini['models'] as List).map((m) => m['id']), [
        kGeminiFlashLiteTtsModel,
        kGeminiFlashTtsModel,
      ]);
    });

    test(
      'reports an unknown voice count for account voices without a request',
      () async {
        instances.add(
          _instance('conn-eleven', kElevenLabsTemplateId, 'ElevenLabs'),
        );
        rebuild();
        send(CanonicalEventTypes.readAloudOptions, {'request_id': 'o-account'});
        final answer = await next(requestId: 'o-account');
        final providers = (answer.payload['providers'] as List).cast<Map>();
        final eleven = providers.singleWhere(
          (p) => p['provider_id'] == 'conn-eleven',
        );
        expect(eleven['voice_count'], isNull);
        expect(eleven['models'], isNotEmpty);
        expect(
          (eleven['models'] as List).cast<Map>().map((m) => m['voice_count']),
          everyElement(isNull),
        );
      },
    );

    test('omits a provider without a key or with an invalid sign-in', () async {
      directory = _Directory(key: null);
      rebuild();
      send(CanonicalEventTypes.readAloudOptions, {'request_id': 'o2'});
      final missing = await next(requestId: 'o2');
      expect((missing.payload['providers'] as List), isEmpty);

      directory = _Directory(invalidSignIn: true);
      rebuild();
      send(CanonicalEventTypes.readAloudOptions, {'request_id': 'o3'});
      final invalid = await next(requestId: 'o3');
      expect((invalid.payload['providers'] as List), isEmpty);
    });
  });

  group('read_aloud.voices', () {
    for (final (provider, model, expected) in [
      (
        _openRouterId,
        kOpenRouterDefaultModel,
        allOf(
          hasLength(30),
          contains('Kore'),
          everyElement(isNot(contains(':'))),
        ),
      ),
      (
        _openRouterId,
        _routerMaiModel,
        everyElement(endsWith(':MAI-Voice-2.1')),
      ),
      (
        _openRouterId,
        _routerMaiFlashModel,
        everyElement(endsWith(':MAI-Voice-2.1-Flash')),
      ),
      (
        _groqId,
        kGroqEnglishTtsModel,
        unorderedEquals([
          'autumn',
          'diana',
          'hannah',
          'austin',
          'daniel',
          'troy',
        ]),
      ),
      (
        _groqId,
        kGroqArabicSaudiTtsModel,
        unorderedEquals([
          'abdullah',
          'fahad',
          'sultan',
          'lulwa',
          'noura',
          'aisha',
        ]),
      ),
    ]) {
      test('lists only the selected model voices for $model', () async {
        send(CanonicalEventTypes.readAloudVoices, {
          'request_id': 'v-model',
          'provider_id': provider,
          'model': model,
        });
        final answer = await next(requestId: 'v-model');
        expect(answer.event, CanonicalEventTypes.readAloudVoicesResult);
        final ids = (answer.payload['voices'] as List).cast<Map>().map(
          (v) => v['id'],
        );
        expect(ids, isNotEmpty);
        expect(ids, expected);
      });
    }
    test(
      'answers the local and cloud voices with name and gender only',
      () async {
        send(CanonicalEventTypes.readAloudVoices, {
          'request_id': 'v1',
          'provider_id': 'local',
          'model': 'eghelper',
        });
        final local = await next(requestId: 'v1');
        expect(local.event, CanonicalEventTypes.readAloudVoicesResult);
        final localVoices = (local.payload['voices'] as List).cast<Map>();
        expect(localVoices.map((v) => v['id']), ['male', 'female']);
        expect(localVoices.first['name'], 'Egyptian Male');
        expect(localVoices.first['gender'], 'male');
        expect(localVoices.first.containsKey('languages'), isFalse);

        send(CanonicalEventTypes.readAloudVoices, {
          'request_id': 'v2',
          'provider_id': _geminiId,
          'model': kGeminiFlashLiteTtsModel,
        });
        final cloud = await next(requestId: 'v2');
        final voices = (cloud.payload['voices'] as List).cast<Map>();
        expect(voices, hasLength(30));
        expect(voices.first['id'], 'Zephyr');
        expect(voices.first['name'], 'Zephyr');
        expect(voices.first.containsKey('language'), isFalse);
        expect(voices.first['languages'], ['ar-EG', 'ar', 'en']);
        expect(voices.first['gender'], 'female');
        expect(voices.singleWhere((v) => v['id'] == 'Puck')['gender'], 'male');
        expect(
          voices.every((v) => v['gender'] == 'male' || v['gender'] == 'female'),
          isTrue,
        );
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
    test('stores a usable cloud choice and answers its ready state', () async {
      send(CanonicalEventTypes.readAloudSelect, {
        'request_id': 's1',
        'provider_id': _geminiId,
        'model': kGeminiFlashTtsModel,
        'voice': 'Puck',
      });
      final answer = await next(requestId: 's1');
      expect(answer.event, CanonicalEventTypes.readAloudSelectResult);
      expect(answer.payload['provider_id'], _geminiId);
      expect(answer.payload['provider_name'], 'Gemini');
      expect(answer.payload['model'], kGeminiFlashTtsModel);
      expect(answer.payload['model_name'], 'Gemini 3.8 Flash TTS');
      expect(answer.payload['voice'], 'Puck');
      expect(answer.payload['voice_name'], 'Puck');
      expect(answer.payload['ready'], isTrue);
      expect(answer.payload.containsKey('source'), isFalse);
      expect(answer.payload.containsKey('template_id'), isFalse);
      expect(answer.payload.containsKey('place'), isFalse);
      expect(answer.payload.containsKey('provider_kind'), isFalse);
      final stored = source.readState().choice!;
      expect(stored.isCloud, isTrue);
      expect(stored.providerId, _geminiId);
      expect(stored.voice, 'Puck');
    });

    test('refuses a cloud choice whose key is gone and keeps female', () async {
      await source.write(const ReadAloudChoice.local(voice: 'female'));
      directory = _Directory(key: null);
      rebuild();
      send(CanonicalEventTypes.readAloudSelect, {
        'request_id': 's2',
        'provider_id': _geminiId,
        'model': kGeminiFlashLiteTtsModel,
        'voice': 'Kore',
      });
      final answer = await next(requestId: 's2');
      expect(answer.event, 'error');
      expect(answer.payload['code'], 'missing_key');
      final stored = source.readState().choice!;
      expect(stored.isCloud, isFalse);
      expect(stored.voice, 'female');
    });

    test('refuses an invalid sign-in and keeps female', () async {
      await source.write(const ReadAloudChoice.local(voice: 'female'));
      directory = _Directory(invalidSignIn: true);
      rebuild();
      send(CanonicalEventTypes.readAloudSelect, {
        'request_id': 's3',
        'provider_id': _geminiId,
        'model': kGeminiFlashLiteTtsModel,
        'voice': 'Kore',
      });
      final answer = await next(requestId: 's3');
      expect(answer.event, 'error');
      expect(answer.payload['code'], 'sign_in_invalid');
      expect(source.readState().choice!.voice, 'female');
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
        installed = false;
        send(CanonicalEventTypes.readAloudSelect, {
          'request_id': 's4',
          'provider_id': 'local',
          'model': 'eghelper',
          'voice': 'female',
        });
        final answer = await next(requestId: 's4');
        expect(answer.event, CanonicalEventTypes.readAloudSelectResult);
        expect(answer.payload['provider_id'], 'local');
        expect(answer.payload['model'], 'eghelper');
        expect(answer.payload['model_name'], 'Egyptian Arabic');
        expect(answer.payload['voice'], 'female');
        expect(answer.payload['voice_name'], 'Egyptian Female');
        expect(answer.payload['ready'], isFalse);
        expect(answer.payload['reason'], 'not_installed');
        final stored = source.readState().choice!;
        expect(stored.isCloud, isFalse);
        expect(stored.voice, 'female');
      },
    );

    test(
      'refuses unknown model, voice, connection and unsupported template',
      () async {
        send(CanonicalEventTypes.readAloudSelect, {
          'request_id': 'r1',
          'provider_id': 'gone',
          'model': kGeminiFlashLiteTtsModel,
          'voice': 'Kore',
        });
        expect(
          (await next(requestId: 'r1')).payload['code'],
          'provider_not_found',
        );

        send(CanonicalEventTypes.readAloudSelect, {
          'request_id': 'r2',
          'provider_id': 'conn-openai',
          'model': 'gpt-4o-mini-tts',
          'voice': 'alloy',
        });
        expect(
          (await next(requestId: 'r2')).payload['code'],
          'unsupported_provider',
        );

        send(CanonicalEventTypes.readAloudSelect, {
          'request_id': 'r3',
          'provider_id': _geminiId,
          'model': 'no-such-model',
          'voice': 'Kore',
        });
        expect((await next(requestId: 'r3')).payload['code'], 'unknown_model');

        send(CanonicalEventTypes.readAloudSelect, {
          'request_id': 'r4',
          'provider_id': _geminiId,
          'model': kGeminiFlashLiteTtsModel,
          'voice': 'no-such-voice',
        });
        expect((await next(requestId: 'r4')).payload['code'], 'unknown_voice');

        send(CanonicalEventTypes.readAloudSelect, {
          'request_id': 'r5',
          'provider_id': _geminiId,
          'model': kGeminiFlashLiteTtsModel,
        });
        expect(
          (await next(requestId: 'r5')).payload['code'],
          'invalid_request',
        );
      },
    );

    test(
      'overlapping writes run one after another, each answers its own',
      () async {
        send(CanonicalEventTypes.readAloudSelect, {
          'request_id': 'w1',
          'provider_id': 'local',
          'model': 'eghelper',
          'voice': 'female',
        });
        send(CanonicalEventTypes.readAloudSelect, {
          'request_id': 'w2',
          'provider_id': _geminiId,
          'model': kGeminiFlashLiteTtsModel,
          'voice': 'Kore',
        });
        final first = await next(requestId: 'w1');
        final second = await next(requestId: 'w2');
        expect(first.event, CanonicalEventTypes.readAloudSelectResult);
        expect(first.payload['provider_id'], 'local');
        expect(first.payload['voice'], 'female');
        expect(second.event, CanonicalEventTypes.readAloudSelectResult);
        expect(second.payload['provider_id'], _geminiId);
        expect(second.payload['voice'], 'Kore');
        final stored = source.readState().choice!;
        expect(stored.isCloud, isTrue);
        expect(stored.providerId, _geminiId);
        final leftovers = Directory('$home/models/tts')
            .listSync()
            .whereType<File>()
            .where((file) => file.path.contains('.tmp.'))
            .toList();
        expect(leftovers, isEmpty);
      },
    );
  });

  for (final command in [
    CanonicalEventTypes.readAloudVoices,
    CanonicalEventTypes.readAloudSelect,
  ]) {
    for (final removed in [false, true]) {
      test(
        'discards stale $command when the provider ${removed ? 'is removed' : 'changes key'}',
        () async {
          await source.write(const ReadAloudChoice.local(voice: 'female'));
          directory.key = 'old-$command-$removed';
          final started = Completer<void>();
          final answer = Completer<CloudTtsGetAnswer>();
          handler = ReadAloudCommandHandler(
            sessions: ReadAloudSessionOwner(engine: FakeTtsEngine.new),
            available: () => true,
            source: source,
            providers: directory,
            getVoices: (_, _) {
              started.complete();
              return answer.future;
            },
          );
          send(command, {
            'request_id': 'stale',
            'provider_id': 'conn-eleven',
            'model': 'eleven_v4',
            if (command == CanonicalEventTypes.readAloudSelect)
              'voice': 'fixtureVoice',
          });
          await started.future;
          if (removed) {
            directory.elevenRemoved = true;
          } else {
            directory.key = 'replacement-key';
          }
          answer.complete(
            CloudTtsGetAnswer(
              200,
              utf8.encode(
                '{"voices":[{"voice_id":"fixtureVoice","name":"Fixture"}]}',
              ),
            ),
          );
          final reply = await next(requestId: 'stale');
          expect(reply.event, 'error');
          expect(
            reply.payload['code'],
            removed ? 'provider_not_found' : 'provider_changed',
          );
          expect(source.readState().choice!.voice, 'female');
        },
      );
    }
  }

  group('state of a stored choice that becomes unusable', () {
    test('keeps the choice with the true reason', () async {
      final choice = const ReadAloudChoice.cloud(
        providerId: _geminiId,
        model: kGeminiFlashLiteTtsModel,
        voice: 'Kore',
      );
      await source.write(choice);
      final missing = readAloudStatePayload(
        state: source.readState(),
        localInstalled: true,
        providers: _Directory(key: null),
      );
      expect(missing['provider_id'], _geminiId);
      expect(missing['ready'], isFalse);
      expect(missing['reason'], 'missing_key');
      final invalid = readAloudStatePayload(
        state: source.readState(),
        localInstalled: true,
        providers: _Directory(invalidSignIn: true),
      );
      expect(invalid['reason'], 'sign_in_invalid');
      expect(source.readState().choice!.voice, 'Kore');
    });
  });

  group('read_aloud.package', () {
    const sentinel = '/SENTINEL_SECRET_HOME/';
    late _FakeVoiceStore store;
    late ReadAloudCommandHandler pkgHandler;
    late TtsVoicePackage? pkg;
    late Map<Object, List<({String event, Map<String, dynamic> payload})>> taps;
    late Set<Object> failingSends;
    late List<({Object? envelope, Object? origin})> replyRoutes;

    List<({String event, Map<String, dynamic> payload})> tapOf(Object client) =>
        taps.putIfAbsent(client, () => []);

    void sendPkg(Object client, Map<String, dynamic> payload) =>
        pkgHandler.handle(
          command: CanonicalEventTypes.readAloudPackage,
          payload: payload,
          client: client,
          emitEnvelope: (envelope) async {
            if (failingSends.contains(client)) {
              throw StateError('${sentinel}send failed');
            }
            final answer = Map<String, dynamic>.from(
              envelope['payload'] as Map,
            );
            replyRoutes.add((
              envelope: envelope['request_id'],
              origin: (envelope['delivery'] as Map)['request_id'],
            ));
            tapOf(client)
                .add((event: envelope['event'] as String, payload: answer));
          },
        );

    List<Map<String, dynamic>> eventsOf(Object client, String event) => [
      for (final entry in tapOf(client))
        if (entry.event == event) entry.payload,
    ];

    Future<void> waitFor(
      bool Function() condition, {
      String why = 'condition',
    }) async {
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (DateTime.now().isBefore(deadline)) {
        if (condition()) return;
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      fail('timed out waiting for $why');
    }

    String wire(Object client) =>
        tapOf(client)
            .map((e) => '${e.event} ${jsonEncode(e.payload)}')
            .join('\n');

    setUp(() {
      store = _FakeVoiceStore(home);
      taps = {};
      failingSends = {};
      replyRoutes = [];
      pkg = const TtsVoicePackage(
        target: 'macos-arm64',
        version: '1.0.0',
        packedBytes: 4,
        unpackedBytes: 9,
        executables: ['eghelper'],
        url:
            'https://github.com/SanadAgent/sanad-agent/releases/download/'
            'v1/eghelper.tar.gz',
        sha256: 'abc',
      );
      pkgHandler = ReadAloudCommandHandler(
        sessions: ReadAloudSessionOwner(engine: FakeTtsEngine.new),
        available: () => false,
        voiceStore: store,
        package: () => pkg,
      );
    });

    test('install answers progress then exactly one terminal status', () async {
      store.gate = Completer<void>();
      sendPkg('local-1', {'request_id': 'p1', 'action': 'install'});
      await waitFor(
        () => eventsOf(
          'local-1',
          CanonicalEventTypes.readAloudPackageProgress,
        ).isNotEmpty,
        why: 'first progress',
      );
      expect(eventsOf('local-1', 'error'), isEmpty);
      store.gate!.complete();
      await waitFor(
        () =>
            eventsOf(
              'local-1',
              CanonicalEventTypes.readAloudPackageStatus,
            ).length ==
            1,
        why: 'terminal status',
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final status = eventsOf(
        'local-1',
        CanonicalEventTypes.readAloudPackageStatus,
      ).single;
      expect(status['request_id'], 'p1');
      expect(replyRoutes, everyElement((envelope: 'p1', origin: 'p1')));
      expect(status['package_id'], 'eghelper');
      expect(status['installed'], isTrue);
      expect(status['installing'], isFalse);
      expect(status.containsKey('install'), isFalse);
      expect(eventsOf('local-1', 'error'), isEmpty);
      expect(wire('local-1'), isNot(contains(sentinel)));
    });

    test('a not-hosted package is its own single refusal', () async {
      pkg = const TtsVoicePackage(
        target: 'macos-arm64',
        version: '1.0.0',
        packedBytes: 4,
        unpackedBytes: 9,
        executables: ['eghelper'],
      );
      sendPkg('local-1', {'request_id': 'p2', 'action': 'install'});
      await waitFor(() => eventsOf('local-1', 'error').isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(eventsOf('local-1', 'error'), hasLength(1));
      expect(eventsOf('local-1', 'error').single['code'], 'not_hosted');
      expect(
        eventsOf('local-1', CanonicalEventTypes.readAloudPackageStatus),
        isEmpty,
      );
      expect(store.installCalls, 0);
    });

    test('refuses unknown action and unsupported platform once', () async {
      sendPkg('local-1', {'request_id': 'p3', 'action': 'bogus'});
      await waitFor(() => eventsOf('local-1', 'error').isNotEmpty);
      expect(eventsOf('local-1', 'error').single['code'], 'invalid_request');
      pkg = null;
      sendPkg('local-1', {'request_id': 'p4', 'action': 'delete'});
      await waitFor(() => eventsOf('local-1', 'error').length == 2);
      expect(eventsOf('local-1', 'error').last['code'], 'unsupported_platform');
      expect(store.deleteCalls, 0);
    });

    test('install failure is one sanitized error, never a path', () async {
      store.gate = Completer<void>();
      store.installError = SttException(
        'extract_failed',
        'could not install into ${sentinel}models/tts/eghelper',
      );
      sendPkg('local-1', {'request_id': 'p5', 'action': 'install'});
      await waitFor(
        () => eventsOf(
          'local-1',
          CanonicalEventTypes.readAloudPackageProgress,
        ).isNotEmpty,
      );
      store.gate!.complete();
      await waitFor(() => eventsOf('local-1', 'error').isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(eventsOf('local-1', 'error'), hasLength(1));
      final error = eventsOf('local-1', 'error').single;
      expect(error['code'], 'extract_failed');
      expect(error['message'], isNot(contains(sentinel)));
      expect(
        eventsOf('local-1', CanonicalEventTypes.readAloudPackageStatus),
        isEmpty,
      );
      expect(wire('local-1'), isNot(contains(sentinel)));
    });

    test('an unexpected install error maps to the safe failed code', () async {
      store.installError = FileSystemException('rename failed', sentinel);
      sendPkg('local-1', {'request_id': 'p6', 'action': 'install'});
      await waitFor(() => eventsOf('local-1', 'error').isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(eventsOf('local-1', 'error'), hasLength(1));
      // The shared control maps an unexpected throw to its closed
      // download_failed code; the handler never forwards its message.
      expect(eventsOf('local-1', 'error').single['code'], 'download_failed');
      expect(wire('local-1'), isNot(contains(sentinel)));
    });

    test('delete succeeds once and refuses once, never both', () async {
      store.installedFlag = true;
      sendPkg('local-1', {'request_id': 'p7', 'action': 'delete'});
      await waitFor(
        () => eventsOf(
          'local-1',
          CanonicalEventTypes.readAloudPackageStatus,
        ).isNotEmpty,
      );
      final deleted = eventsOf(
        'local-1',
        CanonicalEventTypes.readAloudPackageStatus,
      ).single;
      expect(deleted['installed'], isFalse);
      store.deleteError = SttException(
        'busy',
        'locked under ${sentinel}models',
      );
      sendPkg('local-1', {'request_id': 'p8', 'action': 'delete'});
      await waitFor(() => eventsOf('local-1', 'error').isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(eventsOf('local-1', 'error'), hasLength(1));
      expect(eventsOf('local-1', 'error').single['code'], 'busy');
      expect(
        eventsOf('local-1', CanonicalEventTypes.readAloudPackageStatus),
        hasLength(1),
      );
      expect(wire('local-1'), isNot(contains(sentinel)));
    });

    test(
      'a filesystem delete failure still ends with one safe error',
      () async {
        store.deleteError = FileSystemException('remove failed', sentinel);
        sendPkg('local-1', {'request_id': 'p9', 'action': 'delete'});
        await waitFor(() => eventsOf('local-1', 'error').isNotEmpty);
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(eventsOf('local-1', 'error'), hasLength(1));
        expect(eventsOf('local-1', 'error').single['code'], 'failed');
        expect(
          eventsOf('local-1', CanonicalEventTypes.readAloudPackageStatus),
          isEmpty,
        );
        expect(wire('local-1'), isNot(contains(sentinel)));
      },
    );

    test('delete during install and install during delete are busy', () async {
      store.gate = Completer<void>();
      sendPkg('local-1', {'request_id': 'p10', 'action': 'install'});
      await waitFor(
        () => eventsOf(
          'local-1',
          CanonicalEventTypes.readAloudPackageProgress,
        ).isNotEmpty,
      );
      sendPkg('local-1', {'request_id': 'p11', 'action': 'delete'});
      await waitFor(() => eventsOf('local-1', 'error').isNotEmpty);
      expect(eventsOf('local-1', 'error').single['code'], 'busy');
      expect(store.deleteCalls, 0);
      store.gate!.complete();
      await waitFor(
        () => eventsOf(
          'local-1',
          CanonicalEventTypes.readAloudPackageStatus,
        ).isNotEmpty,
      );

      store.deleteGate = Completer<void>();
      sendPkg('local-1', {'request_id': 'p12', 'action': 'delete'});
      await waitFor(() => store.deleteCalls == 1);
      sendPkg('local-1', {'request_id': 'p13', 'action': 'install'});
      await waitFor(() => eventsOf('local-1', 'error').length == 2);
      expect(eventsOf('local-1', 'error').last['code'], 'busy');
      expect(store.installCalls, 1);
      store.deleteGate!.complete();
      await waitFor(
        () =>
            eventsOf(
              'local-1',
              CanonicalEventTypes.readAloudPackageStatus,
            ).length ==
            2,
      );
    });

    test('cancel ends the install with a status, not an error', () async {
      store.gate = Completer<void>();
      sendPkg('local-1', {'request_id': 'p14', 'action': 'install'});
      await waitFor(
        () => eventsOf(
          'local-1',
          CanonicalEventTypes.readAloudPackageProgress,
        ).isNotEmpty,
      );
      sendPkg('local-1', {'request_id': 'p15', 'action': 'cancel'});
      await waitFor(
        () => eventsOf(
          'local-1',
          CanonicalEventTypes.readAloudPackageStatus,
        ).isNotEmpty,
      );
      store.gate!.complete();
      await waitFor(
        () =>
            eventsOf(
              'local-1',
              CanonicalEventTypes.readAloudPackageStatus,
            ).length ==
            2,
        why: 'settled status after cancel',
      );
      expect(
        eventsOf(
          'local-1',
          CanonicalEventTypes.readAloudPackageStatus,
        ).map((answer) => answer['request_id']),
        ['p15', 'p14'],
      );
      expect(eventsOf('local-1', 'error'), isEmpty);
      expect(store.installedFlag, isFalse);
    });

    test('leaving stops its messages; returning sees the live state', () async {
      store.gate = Completer<void>();
      sendPkg('local-1', {'request_id': 'p16', 'action': 'install'});
      await waitFor(() => tapOf('local-1').isNotEmpty);
      final seenAtLeave = tapOf('local-1').length;
      pkgHandler.localClientLeft('local-1');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(tapOf('local-1'), hasLength(seenAtLeave));

      // The same client returns and asks options: it sees the install in
      // flight and follows it to its one terminal status.
      var optionsInstalls = 0;
      pkgHandler.handle(
        command: CanonicalEventTypes.readAloudOptions,
        payload: {'request_id': 'p17'},
        client: 'local-1',
        emitEnvelope: (envelope) async {
          tapOf('local-1').add((
            event: envelope['event'] as String,
            payload: Map<String, dynamic>.from(envelope['payload'] as Map),
          ));
          if (envelope['event'] == CanonicalEventTypes.readAloudOptionsResult) {
            final models =
                ((envelope['payload'] as Map)['local_models'] as List)
                    .cast<Map>();
            if (models.single['install'] != null) optionsInstalls++;
          }
        },
      );
      await waitFor(
        () => optionsInstalls == 1,
        why: 'options install snapshot',
      );
      store.gate!.complete();
      await waitFor(
        () => eventsOf(
          'local-1',
          CanonicalEventTypes.readAloudPackageStatus,
        ).isNotEmpty,
        why: 'terminal after return',
      );
      expect(store.installedFlag, isTrue);
    });

    test(
      'joined installs retain their own hosted and local request IDs',
      () async {
        store.gate = Completer<void>();
        const phone = (instanceId: 'phone-1');
        sendPkg(phone, {'request_id': 'phone-a', 'action': 'install'});
        sendPkg(phone, {'request_id': 'phone-b', 'action': 'install'});
        sendPkg('local-1', {'request_id': 'desktop', 'action': 'install'});
        expect(store.installCalls, 1);
        final progress = CanonicalEventTypes.readAloudPackageProgress;
        expect(eventsOf(phone, progress).first['request_id'], 'phone-a');
        store.gate!.complete();
        final status = CanonicalEventTypes.readAloudPackageStatus;
        await waitFor(() => eventsOf('local-1', status).isNotEmpty);
        expect(
          eventsOf(phone, status).map((e) => e['request_id']),
          unorderedEquals(['phone-a', 'phone-b']),
        );
        expect(eventsOf('local-1', status).single['request_id'], 'desktop');
      },
    );

    test(
      'relay loss with options in flight cannot revive the old route',
      () async {
        store.gate = Completer<void>();
        sendPkg('local-1', {'request_id': 'download', 'action': 'install'});
        final flushed = Completer<void>();
        final staleEvents = <Object?>[];
        const phone = (instanceId: 'phone-1');
        pkgHandler.handle(
          command: CanonicalEventTypes.readAloudOptions,
          payload: {'request_id': 'old-options'},
          client: phone,
          emitEnvelope: (envelope) async {
            staleEvents.add(envelope['event']);
            await flushed.future;
          },
        );
        pkgHandler.relayLost();
        flushed.complete();
        await Future<void>.delayed(Duration.zero);
        sendPkg(phone, {'request_id': 'new-install', 'action': 'install'});
        store.gate!.complete();
        final status = CanonicalEventTypes.readAloudPackageStatus;
        await waitFor(() => eventsOf(phone, status).isNotEmpty);
        expect(staleEvents, [CanonicalEventTypes.readAloudOptionsResult]);
        expect(eventsOf(phone, status).single['request_id'], 'new-install');
      },
    );

    test('a delete completing after phone departure sends nothing', () async {
      store.deleteGate = Completer<void>();
      const phone = (instanceId: 'phone-1');
      sendPkg(phone, {'request_id': 'delete', 'action': 'delete'});
      expect(store.deleteCalls, 1);
      pkgHandler.hostedClientsLeft({'phone-1'});
      store.deleteGate!.complete();
      await Future<void>.delayed(Duration.zero);
      expect(tapOf(phone), isEmpty);
    });

    test('hosted departure and relay loss detach only theirs', () async {
      store.gate = Completer<void>();
      const phone = (instanceId: 'phone-1');
      sendPkg(phone, {'request_id': 'p18', 'action': 'install'});
      await waitFor(() => tapOf(phone).isNotEmpty);
      pkgHandler.hostedClientsLeft({'phone-1'});
      final seen = tapOf(phone).length;
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(tapOf(phone), hasLength(seen));
      store.gate!.complete();
      await waitFor(() => store.installedFlag, why: 'install kept running');
      expect(tapOf(phone), hasLength(seen));

      store.installedFlag = false;
      store.gate = Completer<void>();
      sendPkg(phone, {'request_id': 'p19', 'action': 'install'});
      await waitFor(() => tapOf(phone).length > seen);
      pkgHandler.relayLost();
      final seen2 = tapOf(phone).length;
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(tapOf(phone), hasLength(seen2));
      store.gate!.complete();
      await waitFor(
        () => store.installedFlag,
        why: 'install survives relay loss',
      );
      expect(tapOf(phone), hasLength(seen2));
    });

    test('a failing send is contained and detaches that channel', () async {
      store.gate = Completer<void>();
      failingSends.add('local-1');
      sendPkg('local-1', {'request_id': 'p20', 'action': 'install'});
      await Future<void>.delayed(const Duration(milliseconds: 300));
      store.gate!.complete();
      await waitFor(() => store.installedFlag, why: 'install completes');
      // No unhandled async error reached the zone: reaching here is the
      // assertion, and the departed channel recorded nothing.
      expect(tapOf('local-1'), isEmpty);
    });
  });

  group('read_aloud.sample (task 1398)', () {
    void sample(String requestId, Map<String, dynamic> fields) => send(
      CanonicalEventTypes.readAloudSample,
      {'request_id': requestId, ...fields},
    );

    Future<void> waited(bool Function() test) async {
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (!test()) {
        if (DateTime.now().isAfter(deadline)) fail('condition never held');
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }

    test(
      'the local sample speaks the fixed sentence in the given voice',
      () async {
        await source.write(const ReadAloudChoice.local(voice: 'male'));
        sample('s1', {
          'provider_id': kLocalReadAloudProviderId,
          'model': kLocalReadAloudModelId,
          'voice': 'female',
          'language': 'en',
          'reading_id': 'r',
          'seq': 1,
        });
        await waited(() => localEngine.spoken.isNotEmpty);
        final utterance = localEngine.spoken.single;
        expect(
          utterance.text,
          'Hello, this is a short sample of the reading voice.',
        );
        expect(utterance.voice, TtsVoice.female);
        utterance.sound.add(Uint8List.fromList([1, 2]));
        await utterance.sound.close();
        final audio = await next(event: 'read_aloud.audio', requestId: 's1');
        expect(base64Decode(audio.payload['pcm'] as String), [1, 2]);
        final done = await next(event: 'read_aloud.done', requestId: 's1');
        expect(done.payload['cancelled'], isFalse);
        expect(
          source.readState().choice?.voice,
          'male',
          reason: 'a sample never changes the stored choice',
        );
      },
    );

    test('a cloud sample is paid once and heard again for free', () async {
      void press(String requestId, int seq) => sample(requestId, {
        'provider_id': _geminiId,
        'model': kGeminiFlashLiteTtsModel,
        'voice': 'Puck',
        'language': 'ar',
        'reading_id': 'r',
        'seq': seq,
      });
      press('s1', 1);
      await waited(() => transport.streams.isNotEmpty);
      final call = transport.calls.single;
      expect(
        utf8.decode(call.body),
        contains('قصيرة من صوت القراءة'),
        reason: 'the fixed arabic sentence is what was asked for',
      );
      press('s2', 2);
      transport.streams.single.controller
        ..add(
          _sse({
            'event_type': 'step.delta',
            'delta': {
              'type': 'audio',
              'mime_type': 'audio/l16',
              'data': base64Encode([1, 2]),
            },
          }),
        )
        ..add(
          _sse({
            'event_type': 'interaction.completed',
            'interaction': {'id': 'i1', 'status': 'completed'},
          }),
        );
      await transport.streams.single.controller.close();
      await next(event: 'read_aloud.done', requestId: 's1');

      final audio = await next(event: 'read_aloud.audio', requestId: 's2');
      expect(base64Decode(audio.payload['pcm'] as String), [1, 2]);
      await next(event: 'read_aloud.done', requestId: 's2');
      press('s3', 3);
      await next(event: 'read_aloud.done', requestId: 's3');
      expect(
        transport.calls,
        hasLength(1),
        reason: 'the second hearing is free',
      );
    });

    test('an overlapping press never retries a cut paid answer', () async {
      void press(String id, int seq) => sample(id, {
        'provider_id': _geminiId,
        'model': kGeminiFlashLiteTtsModel,
        'voice': 'Puck',
        'language': 'en',
        'reading_id': 'r',
        'seq': seq,
      });
      press('s1', 1);
      await waited(() => transport.calls.isNotEmpty);
      press('s2', 2);
      await transport.streams.first.controller.close();
      await next(event: 'read_aloud.error', requestId: 's1');
      await waited(
        () =>
            transport.calls.length > 1 ||
            emitted.any((row) => row.payload['request_id'] == 's2'),
      );
      expect(transport.calls, hasLength(1));
      final reply = await next(requestId: 's2');
      expect(reply.event, CanonicalEventTypes.readAloudError);
      expect(reply.payload['code'], 'sample_not_cached');
    });

    test('stop ends a sample while its voice list is still pending', () async {
      final started = Completer<void>();
      final voices = Completer<CloudTtsGetAnswer>();
      handler = ReadAloudCommandHandler(
        sessions: ReadAloudSessionOwner(engine: FakeTtsEngine.new),
        available: () => true,
        providers: directory,
        cloudTransport: transport,
        getVoices: (_, _) {
          started.complete();
          return voices.future;
        },
      );
      sample('s1', {
        'provider_id': 'conn-eleven',
        'model': 'eleven_v4',
        'voice': 'fixtureVoice',
        'language': 'en',
        'reading_id': 'r',
        'seq': 1,
      });
      await started.future;
      send(CanonicalEventTypes.readAloudCancel, {
        'request_id': 's1',
        'reading_id': 'r',
        'seq': 2,
      });
      await Future<void>.delayed(Duration.zero);
      try {
        expect(emitted.single.event, CanonicalEventTypes.readAloudDone);
        expect(emitted.single.payload['cancelled'], isTrue);
      } finally {
        voices.complete(
          CloudTtsGetAnswer(
            200,
            utf8.encode(
              '{"voices":[{"voice_id":"fixtureVoice","name":"Fixture"}]}',
            ),
          ),
        );
      }
      await Future<void>.delayed(Duration.zero);
      expect(transport.calls, isEmpty);
      expect(emitted, hasLength(1));
    });

    test('sign-in can become invalid during the cache lookup', () async {
      final gatedCache = _GatedSampleCache(home);
      sampleCache = gatedCache;
      rebuild();
      sample('s1', {
        'provider_id': _geminiId,
        'model': kGeminiFlashLiteTtsModel,
        'voice': 'Puck',
        'language': 'en',
        'reading_id': 'r',
        'seq': 1,
      });
      await gatedCache.started.future;
      directory.invalidSignIn = true;
      gatedCache.miss.complete(null);
      final reply = await next(
        event: CanonicalEventTypes.readAloudError,
        requestId: 's1',
      );
      expect(reply.payload['code'], 'sign_in_invalid');
      expect(transport.calls, isEmpty);
    });

    test('an unknown voice is refused before any request', () async {
      sample('s1', {
        'provider_id': _geminiId,
        'model': kGeminiFlashLiteTtsModel,
        'voice': 'Nobody',
        'language': 'en',
      });
      final answer = await next(requestId: 's1');
      expect(answer.event, CanonicalEventTypes.readAloudError);
      expect(answer.payload['code'], 'unknown_voice');
      expect(transport.calls, isEmpty);
    });

    test('a provider without a key is refused before any request', () async {
      directory.key = null;
      sample('s1', {
        'provider_id': _geminiId,
        'model': kGeminiFlashLiteTtsModel,
        'voice': 'Puck',
        'language': 'en',
      });
      final answer = await next(requestId: 's1');
      expect(answer.payload['code'], 'missing_key');
      expect(transport.calls, isEmpty);
    });

    test('an unsupported language is refused before any request', () async {
      sample('s1', {
        'provider_id': kLocalReadAloudProviderId,
        'model': kLocalReadAloudModelId,
        'voice': 'male',
        'language': 'fr',
      });
      final answer = await next(requestId: 's1');
      expect(answer.payload['code'], 'unsupported_language');
      expect(localEngine.spoken, isEmpty);
      expect(transport.calls, isEmpty);
    });
  });
}

class _GatedSampleCache extends ReadAloudSampleCache {
  _GatedSampleCache(String home) : super(sanadHome: home);

  final started = Completer<void>();
  final miss = Completer<Uint8List?>();

  @override
  Future<Uint8List?> read(String key) {
    started.complete();
    return miss.future;
  }
}

class _FakeVoiceStore extends TtsVoiceStore {
  _FakeVoiceStore(String home) : super(sanadHome: home);

  bool installedFlag = false;
  Completer<void>? gate;
  Completer<void>? deleteGate;
  Object? installError;
  Object? deleteError;
  var installCalls = 0;
  var deleteCalls = 0;

  @override
  bool isInstalled(TtsVoicePackage package) => installedFlag;

  @override
  String partialPath(TtsVoicePackage package) => '$sanadHome/absent.tar.gz';

  @override
  Future<void> install(
    TtsVoicePackage package, {
    TtsVoiceProgress? onProgress,
    void Function(TtsVoiceInstallPhase phase)? onPhase,
    bool Function()? isCancelled,
  }) async {
    installCalls++;
    onPhase?.call(TtsVoiceInstallPhase.downloading);
    onProgress?.call(package.target, 1, package.packedBytes);
    if (gate != null) await gate!.future;
    if (isCancelled?.call() ?? false) {
      throw const SttException('cancelled', 'install cancelled');
    }
    if (installError != null) throw installError!;
    installedFlag = true;
  }

  @override
  Future<void> delete(TtsVoicePackage package) async {
    deleteCalls++;
    if (deleteGate != null) await deleteGate!.future;
    if (deleteError != null) throw deleteError!;
    installedFlag = false;
  }
}
