// Plan 746a G3: the provider ability wire contract.

import 'package:sanad_agent/core/provider_runtime/provider_abilities.dart';
import 'package:sanad_agent/core/provider_runtime/provider_capability_settings_repository.dart';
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
}
