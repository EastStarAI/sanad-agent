// Plan 746a G3: the provider ability wire contract.

import 'package:sanad_agent/core/provider_runtime/provider_abilities.dart';
import 'package:sanad_agent/core/provider_runtime/provider_capability_settings_repository.dart';
import 'package:sanad_agent/engine/adapters/missing_provider_adapter.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:test/test.dart';

import 'support/provider_handler_harness.dart';

void main() {
  final harness = installProviderHandlerHarness();

  Future<String> createGo({String name = 'Go', bool isDefault = false}) async {
    final envelope = await harness.instanceCreate({
      'request_id': 'req-create',
      'template_id': 'opencode-go',
      'display_name': name,
      'auth_method': 'api_key',
      'default_model': 'kimi-k2.7-code',
      'is_default': isDefault,
    });
    return (harness.payloadOf(envelope)['instance'] as Map)['id'] as String;
  }

  test('templates list carries declared abilities additively', () async {
    final payload = harness.payloadOf(await harness.templates());
    final templates = (payload['templates'] as List).cast<Map>();
    final go = templates.firstWhere((t) => (t['id'] ?? t['name']) == 'opencode-go');
    expect(go['abilities'], [
      {'ability': 'chat', 'wire': 'chat_completions', 'executable': true},
      {'ability': 'decisions', 'executable': false},
    ]);
    final custom = templates.firstWhere((t) => (t['name']) == 'custom');
    expect((custom['abilities'] as List).map((a) => a['ability']), ['chat']);
    expect(custom['place'], isNull);
    expect(go['place'], 'cloud');
    final local = templates.firstWhere((t) => t['name'] == 'ollama');
    expect(local['place'], 'local');
  });

  test('create accepts a declared executable ability state', () async {
    final envelope = await harness.instanceCreate({
      'request_id': 'req-create-abilities',
      'template_id': 'groq',
      'display_name': 'Groq Off',
      'auth_method': 'api_key',
      'is_default': false,
      'abilities': [
        {'ability': 'chat', 'enabled': false},
      ],
    });
    final payload = harness.payloadOf(envelope);
    expect(payload['error'], isNull);
    final instance = payload['instance'] as Map;
    final abilities = (instance['abilities'] as List).cast<Map>();
    expect(
      abilities.firstWhere((a) => a['ability'] == 'chat')['enabled'],
      isFalse,
    );
    expect(harness.repo.findDefault(), isNull);
    expect(
      ProviderCapabilitySettingsRepository(harness.repo.db)
          .readFor(instance['id'] as String)[ProviderAbility.chat]
          ?.enabled,
      isFalse,
    );
  });

  test('create refusal for unknown, undeclared or unexecutable abilities writes nothing', () async {
    final bodies = [
      (
        'unknown_ability',
        {
          'template_id': 'groq',
          'abilities': [
            {'ability': 'telepathy', 'enabled': true},
          ],
        },
      ),
      (
        'ability_not_declared',
        {
          'template_id': 'openai',
          'abilities': [
            {'ability': 'transcription', 'enabled': true},
          ],
        },
      ),
      (
        'ability_not_executable',
        {
          'template_id': 'groq',
          'abilities': [
            {'ability': 'transcription', 'enabled': true},
          ],
        },
      ),
      (
        'invalid_enabled',
        {
          'template_id': 'groq',
          'abilities': [
            {'ability': 'chat', 'enabled': 'true'},
          ],
        },
      ),
    ];
    for (final (code, partial) in bodies) {
      final payload = harness.payloadOf(
        await harness.instanceCreate({
          'request_id': 'req-create-refused-$code',
          'display_name': 'Refused',
          'auth_method': 'api_key',
          'is_default': true,
          ...partial,
        }),
      );
      expect(payload['error_code'], code, reason: partial.toString());
      expect(payload['instance'], isNull);
      expect(harness.repo.findAll(), isEmpty, reason: code);
      expect(harness.repo.findDefault(), isNull, reason: code);
      expect(
        ProviderCapabilitySettingsRepository(harness.repo.db).readAll(),
        isEmpty,
        reason: code,
      );
    }
  });

  test('update validates abilities before any write and keeps prior values', () async {
    final id = await createGo(name: 'Keep');
    final refused = harness.payloadOf(
      await harness.instanceUpdate({
        'request_id': 'req-update-refused',
        'provider_instance_id': id,
        'display_name': 'Should Not Change',
        'abilities': [
          {'ability': 'decisions', 'enabled': true},
        ],
      }),
    );
    expect(refused['error_code'], 'ability_not_executable');
    expect(harness.repo.findById(id)!.displayName, 'Keep');
    expect(
      ProviderCapabilitySettingsRepository(harness.repo.db).readFor(id),
      isEmpty,
    );

    final accepted = harness.payloadOf(
      await harness.instanceUpdate({
        'request_id': 'req-update-accepted',
        'provider_instance_id': id,
        'display_name': 'Kept',
        'abilities': [
          {'ability': 'chat', 'enabled': false},
        ],
      }),
    );
    expect(accepted['error'], isNull);
    final instance = accepted['instance'] as Map;
    expect(instance['display_name'], 'Kept');
    final abilities = (instance['abilities'] as List).cast<Map>();
    expect(
      abilities.firstWhere((a) => a['ability'] == 'chat')['enabled'],
      isFalse,
    );
    expect(
      ProviderCapabilitySettingsRepository(harness.repo.db)
          .readFor(id)[ProviderAbility.chat]
          ?.enabled,
      isFalse,
    );
  });

  test('instance projection carries per-ability state', () async {
    final id = await createGo(isDefault: true);
    final payload = harness.payloadOf(await harness.instancesList());
    final instance = (payload['instances'] as List).cast<Map>().single;
    expect(instance['abilities'], [
      {
        'ability': 'chat',
        'enabled': true,
        'default_model': null,
        'is_default': false,
        'executable': true,
        'wire': 'chat_completions',
      },
      {
        'ability': 'decisions',
        'enabled': true,
        'default_model': null,
        'is_default': false,
        'executable': false,
      },
    ]);
    expect(instance['is_default'], isTrue, reason: id);
  });

  test('model snapshot carries the state and a chat-aware default', () async {
    final created = await createGo();
    harness.seedVerifiedCache(created);
    final id = await harness.instanceSetDefault({'provider_instance_id': created});
    expect(harness.payloadOf(id)['is_default'], isTrue);

    var snapshot = harness.payloadOf(await harness.snapshot());
    expect(snapshot['default_instance_id'], isNotNull);
    final row = (snapshot['instances'] as List).cast<Map>().single;
    expect((row['abilities'] as List).first['enabled'], isTrue);

    await harness.abilitySet({
      'provider_instance_id': snapshot['default_instance_id'],
      'ability': 'chat',
      'enabled': false,
    });

    snapshot = harness.payloadOf(await harness.snapshot());
    expect(snapshot['default_instance_id'], isNull);
    final offRow = (snapshot['instances'] as List).cast<Map>().single;
    expect((offRow['abilities'] as List).first['enabled'], isFalse);
  });

  test('provider.ability.set turns chat off and leaves chat unassigned', () async {
    final id = await createGo(isDefault: true);
    final envelope = await harness.abilitySet({
      'request_id': 'req-ability',
      'provider_instance_id': id,
      'ability': 'chat',
      'enabled': false,
    });
    expect(envelope['event'], CanonicalEventTypes.providerAbilityResult);
    final payload = harness.payloadOf(envelope);
    expect(payload['request_id'], 'req-ability');
    expect(payload['ability'], 'chat');
    expect(payload['enabled'], isFalse);
    expect(payload['chat_unassigned'], isTrue);
    expect(payload['error'], isNull);
    expect(harness.repo.findDefault(), isNull);
    expect(harness.runtime.invalidations, greaterThan(0));
  });

  test('an unknown ability is a typed refusal with no partial write', () async {
    final id = await createGo(isDefault: true);
    final envelope = await harness.abilitySet({
      'request_id': 'req-unknown',
      'provider_instance_id': id,
      'ability': 'telepathy',
      'enabled': false,
      'replacement_instance_id': id,
    });
    final payload = harness.payloadOf(envelope);
    expect(payload['error_code'], 'unknown_ability');
    expect(payload['error'], contains('telepathy'));
    expect(payload['enabled'], isNull);
    expect(
      ProviderCapabilitySettingsRepository(harness.repo.db).readAll(),
      isEmpty,
    );
    expect(harness.repo.findDefault()?.id, id);
  });

  test('a command without an ability is served as chat', () async {
    final id = await createGo(isDefault: true);
    final payload = harness.payloadOf(
      await harness.abilitySet({
        'provider_instance_id': id,
        'enabled': false,
      }),
    );
    expect(payload['ability'], 'chat');
    expect(payload['enabled'], isFalse);
    expect(harness.repo.findDefault(), isNull);
  });

  test('a refusal carries a readable sentence without the internal id', () async {
    final id = await createGo(name: 'Go', isDefault: true);
    await harness.abilitySet({
      'provider_instance_id': id,
      'ability': 'chat',
      'enabled': false,
    });
    Object? thrown;
    try {
      harness.runtime.resolveSignature(providerId: id);
    } catch (error) {
      thrown = error;
    }
    expect(thrown, isA<ProviderAbilityException>());
    final adapter =
        harness.runtime.missingProviderAdapter(thrown) as MissingProviderAdapter;
    final message = adapter.message;
    expect(message, contains('Chat is turned off for provider instance "Go"'));
    expect(message, isNot(contains('ProviderAbilityException')));
    expect(message, isNot(contains(id)));
  });

  test('a missing or non-boolean enabled is a typed refusal with no write', () async {
    final id = await createGo(isDefault: true);
    for (final body in [
      {'request_id': 'req-missing', 'provider_instance_id': id, 'ability': 'chat'},
      {'request_id': 'req-string', 'provider_instance_id': id, 'ability': 'chat', 'enabled': 'false'},
    ]) {
      final payload = harness.payloadOf(await harness.abilitySet(body));
      expect(payload['error_code'], 'invalid_enabled', reason: '$body');
      expect(payload['enabled'], isNull);
      expect(payload['error'], isA<String>());
    }
    expect(harness.repo.findDefault()?.id, id);
    expect(
      ProviderCapabilitySettingsRepository(harness.repo.db).readAll(),
      isEmpty,
    );
  });

  test('a refused ability write broadcasts no instance change', () async {
    final id = await createGo(isDefault: true);
    final refused = await harness.abilitySetSequence({
      'request_id': 'req-bad',
      'provider_instance_id': id,
      'ability': 'chat',
      'enabled': 'nope',
    });
    expect(refused, hasLength(1));
    expect(harness.payloadOf(refused.single)['error_code'], 'invalid_enabled');

    final accepted = await harness.abilitySetSequence({
      'request_id': 'req-ok',
      'provider_instance_id': id,
      'ability': 'chat',
      'enabled': false,
    });
    expect(accepted, hasLength(2));
    expect(accepted.last['event'], 'provider_instances_changed');
    expect(harness.payloadOf(accepted.first)['enabled'], isFalse);
  });

  test('an older Client chat-only update leaves newer ability state intact', () async {
    final id = await createGo(isDefault: true);
    await harness.abilitySet({
      'provider_instance_id': id,
      'ability': 'chat',
      'enabled': false,
    });
    final before = ProviderCapabilitySettingsRepository(harness.repo.db).readFor(id);

    // The pre-746a Client payload: metadata only, no ability key at all.
    await harness.instanceUpdate({
      'request_id': 'req-old',
      'provider_instance_id': id,
      'display_name': 'Go Renamed',
      'default_model': 'glm-5.2',
      'allow_auto_failover': false,
    });

    final after = ProviderCapabilitySettingsRepository(harness.repo.db).readFor(id);
    expect(after[ProviderAbility.chat]?.enabled, isFalse);
    expect(after.keys, before.keys);
    expect(harness.repo.findById(id)!.displayName, 'Go Renamed');
  });

  test('set_default refuses a chat-off instance and changes nothing', () async {
    final first = await createGo(name: 'First', isDefault: true);
    final second = await createGo(name: 'Second');
    await harness.abilitySet({
      'provider_instance_id': second,
      'ability': 'chat',
      'enabled': false,
    });

    final payload = harness.payloadOf(
      await harness.instanceSetDefault({'provider_instance_id': second}),
    );
    expect(payload['error_code'], 'chat_disabled');
    expect(payload['is_default'], isFalse);
    expect(harness.repo.findDefault()?.id, first);
  });

  test('model snapshot keeps decision and embedding entries out of the chat list', () async {
    final id = await createGo(isDefault: true);
    harness.repo.upsertModelCache(
      instanceId: id,
      cacheKey: 'models',
      models: const [
        {'value': 'kimi-k2.7-code'},
        {'value': 'zen-decision', 'type': 'decision'},
        {'value': 'embed-1', 'type': 'embedding'},
        {'value': 'plain-model'},
      ],
      fetchedAt: DateTime.utc(2026, 12, 1),
      source: 'live',
      configRevision: 1,
      credentialRevision: 1,
    );

    final payload = harness.payloadOf(await harness.snapshot());
    final row = (payload['instances'] as List).cast<Map>().single;
    final ids = (row['models'] as List)
        .map((m) => (m as Map)['value'] ?? m['id'])
        .toList();
    expect(ids, ['kimi-k2.7-code', 'plain-model']);

    // A saved route on a decision model is never offered as a new chat
    // choice, yet nothing erases or refuses it: the default stays reported and
    // the route still resolves and runs as before.
    // CreateGo first (no cache yet), then save the decision default, then the
    // catalog is refreshed with that entry tagged decision.
    final legacy = await createGo(name: 'Legacy Saved');
    harness.instances.updateMetadata(legacy, defaultModel: 'zen-decision');
    harness.repo.upsertModelCache(
      instanceId: legacy,
      cacheKey: 'models',
      models: const [
        {'value': 'opencode-go/zen-decision', 'type': 'decision'},
        {'value': 'other-chat'},
      ],
      fetchedAt: DateTime.utc(2026, 12, 1),
      source: 'live',
      configRevision: 1,
      credentialRevision: 1,
    );
    final second = harness.payloadOf(await harness.snapshot());
    final legacyRow = (second['instances'] as List)
        .cast<Map>()
        .firstWhere((r) => r['id'] == legacy);
    expect(legacyRow['default_model'], 'zen-decision');
    expect(
      (legacyRow['models'] as List).map((m) => (m as Map)['value'] ?? m['id']),
      ['other-chat'],
    );
    final signature = harness.runtime.resolveSignature(
      providerId: legacy,
      modelId: 'zen-decision',
    );
    expect(signature.modelId, 'zen-decision');
    // Unrelated metadata edits on the saved route are not refused.
    final edited = harness.instances.updateMetadata(
      legacy,
      allowAutoFailover: true,
    );
    expect(edited.defaultModel, 'zen-decision');
  });

  test('setting a decision model as a new default is refused', () async {
    final id = await createGo(name: 'Guard');
    harness.repo.upsertModelCache(
      instanceId: id,
      cacheKey: 'models',
      models: const [
        {'value': 'zen-decision', 'type': 'decision'},
        {'value': 'kimi-k2.7-code'},
      ],
      fetchedAt: DateTime.utc(2026, 12, 1),
      source: 'live',
      configRevision: 1,
      credentialRevision: 1,
    );
    expect(
      () => harness.instances.updateMetadata(id, defaultModel: 'zen-decision'),
      throwsA(
        isA<ProviderAbilityException>().having(
          (e) => e.code,
          'code',
          'model_not_chat',
        ),
      ),
    );
    expect(harness.repo.findById(id)!.defaultModel, 'kimi-k2.7-code');
    final updated = harness.instances.updateMetadata(id, defaultModel: 'other-chat');
    expect(updated.defaultModel, 'other-chat');

    // Normalized comparison on both sides: a legacy prefixed cache entry is
    // refused by its normalized id too.
    final prefixed = await createGo(name: 'Prefixed');
    harness.repo.upsertModelCache(
      instanceId: prefixed,
      cacheKey: 'models',
      models: const [
        {'value': 'opencode-go/zen-decision', 'type': 'decision'},
        {'value': 'kimi-k2.7-code'},
      ],
      fetchedAt: DateTime.utc(2026, 12, 1),
      source: 'live',
      configRevision: 1,
      credentialRevision: 1,
    );
    expect(
      () => harness.instances.updateMetadata(
        prefixed,
        defaultModel: 'zen-decision',
      ),
      throwsA(
        isA<ProviderAbilityException>().having(
          (e) => e.code,
          'code',
          'model_not_chat',
        ),
      ),
    );
  });
}
