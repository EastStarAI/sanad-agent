/// Task 1384: the voice list and choice commands behind the read-aloud sheet:
/// options, voices and select, with their refusals and stored-choice rules.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/infrastructure/stt/cloud_provider_directory.dart';
import 'package:sanad_agent/infrastructure/tts/cloud_tts_bindings.dart';
import 'package:sanad_agent/infrastructure/tts/read_aloud_source.dart';
import 'package:sanad_agent/infrastructure/tts/read_aloud_state.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/read_aloud_command_handler.dart';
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
          providerId == 'conn-eleven'
      ? key
      : null;

  @override
  bool signInInvalid(String providerId) =>
      providerId == _geminiId && invalidSignIn;
}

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

  void rebuild([_Directory? selected]) {
    handler = ReadAloudCommandHandler(
      sessions: ReadAloudSessionOwner(engine: FakeTtsEngine.new),
      available: () => installed,
      source: source,
      localInstalled: () => installed,
      instances: () => instances,
      providers: selected ?? directory,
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
    emitted = [];
    cursor = 0;
    rebuild();
  });

  group('read_aloud.options', () {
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
}
