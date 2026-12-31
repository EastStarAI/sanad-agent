// Characterization coverage for `ProviderCommandHandler` (plan 138-06 / A5).
//
// The handler had no direct suite: it was only reached through
// `sanad_bridge_provider*_test.dart`. These tests pin command-to-envelope
// routing, validation errors, readiness projection, instance/credential
// lifecycle, and the auth flows so the deferred split can prove parity.
//
// This is a snapshot of current behavior, not a specification of desired
// behavior. The model snapshot, refresh, and capability projections live in
// `provider_command_handler_projection_test.dart`.

import 'package:get_it/get_it.dart';
import 'package:sanad_agent/core/provider_runtime/provider_abilities.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/secret_record.dart';
import 'package:sanad_agent/core/provider_runtime/serper_search_key.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_service.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/provider_instance_update_command.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:test/test.dart';

import 'support/provider_handler_harness.dart';

class _CountingDictation implements DictationService {
  int snapshotReads = 0;

  @override
  Map<String, dynamic> settingsSnapshot() {
    snapshotReads++;
    return const {
      'enabled': true,
      'supported': true,
      'ready': true,
      'selected_model_id': null,
      'models': <Map<String, dynamic>>[],
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FailingMetadataService extends ProviderInstanceService {
  _FailingMetadataService(super.repo);

  @override
  ProviderInstance updateMetadata(
    String id, {
    String? baseUrl,
    String? defaultModel,
    String? protocol,
    int? requestsPerMinute,
    bool? allowAutoFailover,
    DateTime? now,
  }) => throw StateError('metadata storage failed');
}

void main() {
  final h = installProviderHandlerHarness();

  group('envelope spine and command routing', () {
    test('provider.setup_status maps to provider_readiness_result', () async {
      final envelope = await h.setupStatus(body: {'request_id': 'req-setup'});

      expect(envelope['type'], 'event');
      expect(envelope['event'], CanonicalEventTypes.providerReadinessResult);
      expect(envelope['request_id'], 'req-setup');
      expect(envelope['device_id'], harnessHardwareId);
      expect(envelope['hardware_id'], harnessHardwareId);
      expect(envelope['event_id'], isNotNull);
      expect(envelope.containsKey('session_id'), isFalse);
      expect(envelope.containsKey('run_id'), isFalse);
      expect(h.payloadOf(envelope)['request_id'], 'req-setup');
    });

    test('provider.runtime_check maps to the same readiness result', () async {
      final envelope = await h.runtimeCheck(body: {'request_id': 'req-rt'});

      expect(envelope['event'], CanonicalEventTypes.providerReadinessResult);
      expect(h.payloadOf(envelope)['request_id'], 'req-rt');
    });

    test('an uncorrelated command carries no top-level request_id', () async {
      final envelope = await h.recommendedDefault({'provider_id': 'openai'});

      expect(
        envelope['event'],
        CanonicalEventTypes.modelRecommendedDefaultResult,
      );
      expect(envelope.containsKey('request_id'), isFalse);
      // The payload always carries the key, even when it is null.
      expect(h.payloadOf(envelope).containsKey('request_id'), isTrue);
      expect(h.payloadOf(envelope)['request_id'], isNull);
    });

    test('every envelope gets its own opaque event id', () async {
      final first = await h.authCancel({'session_id': 's-1'});
      final second = await h.authCancel({'session_id': 's-1'});

      expect(first['event_id'], isNotNull);
      expect(first['event_id'], isNot(equals(second['event_id'])));
    });

    test('provider.templates.list maps to provider_templates.result', () async {
      final envelope = await h.templates(body: {'request_id': 'req-tpl'});

      expect(envelope['event'], CanonicalEventTypes.providerTemplatesResult);
      expect(h.payloadOf(envelope)['templates'], isNotEmpty);
    });

    test(
      'provider.instances.list is newest first with a credential summary',
      () async {
        h.createInstance(displayName: 'Older', now: DateTime.utc(2026, 1, 1));
        h.createInstance(displayName: 'Newer', now: DateTime.utc(2026, 2, 1));

        final envelope = await h.instancesList(body: {'request_id': 'req-l'});
        final list = h.payloadOf(envelope)['instances'] as List;

        expect(envelope['event'], CanonicalEventTypes.providerInstancesResult);
        expect(list, hasLength(2));
        expect((list.first as Map)['display_name'], 'Newer');
        expect((list.last as Map)['display_name'], 'Older');
        // Unlike the bounded `model.snapshot` projection, this one keeps the
        // full stored instance shape.
        expect((list.first as Map)['template_id'], 'openai');
        final credential = Map<String, dynamic>.from(
          (list.first as Map)['credential'] as Map,
        );
        expect(credential['configured'], isFalse);
        expect(credential['status'], 'missing');
      },
    );

    test(
      'provider.instances.list projects runtime readiness per instance',
      () async {
        final runnable = h.createInstance(displayName: 'Runnable');
        h.instances.markReady(runnable.id);
        await h.secrets.write(
          runnable.id,
          SecretRecord(
            instanceId: runnable.id,
            accessToken: 'sk-test',
            authMethod: ProviderAuthMethod.apiKey,
          ),
        );
        final stale = h.createInstance(displayName: 'Stale Key');
        h.instances.markReady(stale.id);

        final envelope = await h.instancesList(
          body: {'request_id': 'req-rr'},
        );
        final list = h.payloadOf(envelope)['instances'] as List;
        final byName = {
          for (final row in list)
            (row as Map)['display_name'] as String: row,
        };

        expect(byName['Runnable']?['status'], 'ready');
        expect(byName['Runnable']?['runtime_ready'], isTrue);
        expect(byName['Stale Key']?['status'], 'ready');
        expect(byName['Stale Key']?['runtime_ready'], isFalse);
      },
    );

    test('chat replacement needing sign-in is hidden by readiness and refused', () async {
      final primary = h.createInstance(makeDefault: true);
      final replacement = h.createInstance(
        templateId: 'openai-codex',
        displayName: 'Signed-out account',
        defaultModel: 'gpt-5.4',
      );
      h.instances.markReady(replacement.id);
      await h.secrets.write(
        replacement.id,
        SecretRecord(
          instanceId: replacement.id,
          authMethod: ProviderAuthMethod.deviceCode,
          status: 'relogin_required',
        ),
      );
      final list = h.payloadOf(await h.instancesList())['instances'] as List;
      final row = list.cast<Map>().singleWhere((row) => row['id'] == replacement.id);
      expect(row['status'], InstanceStatus.ready);
      expect(row['runtime_ready'], isFalse);

      final response = await h.abilitySetSequence({
        'request_id': 'req-signed-out',
        'provider_instance_id': primary.id,
        'ability': 'chat',
        'enabled': false,
        'replacement_instance_id': replacement.id,
      });
      expect(h.payloadOf(response.single)['error_code'], 'replacement_not_ready');
      expect(h.repo.findDefault()?.id, primary.id);
      final current = h.payloadOf(await h.instancesList())['instances'] as List;
      final primaryAbilities = current.cast<Map>().singleWhere(
        (row) => row['id'] == primary.id,
      )['abilities'] as List;
      expect(primaryAbilities.cast<Map>().singleWhere(
        (ability) => ability['ability'] == 'chat',
      )['enabled'], isTrue);
    });

    test(
      'provider.instances.list adds page only on opt-in and legacy reads no dictation',
      () async {
        final dictation = _CountingDictation();
        GetIt.instance.registerSingleton<DictationService>(dictation);
        final created = h.createInstance(
          displayName: 'Account Row',
          defaultModel: 'gpt-5.4',
          makeDefault: true,
        );
        await h.secrets.write(
          created.id,
          SecretRecord(
            instanceId: created.id,
            accessToken: 'oauth-token',
            authMethod: ProviderAuthMethod.deviceCode,
            accountLabel: 'work@example.com',
            accountName: 'Work User',
          ),
        );

        final legacy = await h.instancesList(body: {'request_id': 'legacy'});
        final legacyPayload = h.payloadOf(legacy);
        expect(legacyPayload.keys.toSet(), {'request_id', 'instances'});
        expect(legacyPayload.containsKey('page'), isFalse);
        expect(dictation.snapshotReads, 0);

        final off = await h.instancesList(
          body: {'request_id': 'off', 'include_page': false},
        );
        expect(h.payloadOf(off).keys.toSet(), {'request_id', 'instances'});
        expect(dictation.snapshotReads, 0);

        final optedIn = await h.instancesList(
          body: {'request_id': 'page', 'include_page': true},
        );
        final pagePayload = h.payloadOf(optedIn);
        expect(pagePayload.keys.toSet(), {'request_id', 'instances', 'page'});
        expect(pagePayload['page'], isA<Map>());
        expect(pagePayload['instances'], legacyPayload['instances']);
        expect(dictation.snapshotReads, 1);

        final page = pagePayload['page'] as Map;
        final rows = (page['providers'] as List).cast<Map>();
        final createdRow = rows.singleWhere((row) => row['id'] == created.id);
        expect(createdRow['account_label'], 'work@example.com');
        expect(createdRow['account_name'], 'Work User');
        expect(createdRow['default_model'], 'gpt-5.4');
        expect(createdRow['is_default'], isTrue);
      },
    );

    test('provider.configured_options maps to its result event', () async {
      final envelope = await h.configuredOptions(
        body: {'request_id': 'req-cfg'},
      );

      expect(
        envelope['event'],
        CanonicalEventTypes.providerConfiguredOptionsResult,
      );
      expect(h.payloadOf(envelope)['groups'], isNotEmpty);
    });

    test('provider.usage commands answer without a usage service', () async {
      final get = await h.usageGet({
        'request_id': 'req-usage',
        'provider_instance_id': 'instance-x',
      });
      final getPayload = h.payloadOf(get);
      expect(get['event'], CanonicalEventTypes.providerUsageResult);
      expect(getPayload['status'], 'unsupported');
      expect(getPayload['provider_instance_id'], 'instance-x');
      expect(getPayload['request_id'], 'req-usage');
      expect(getPayload.containsKey('message'), isFalse);

      final reset = await h.usageReset({
        'request_id': 'req-reset',
        'provider_instance_id': 'instance-x',
      });
      final resetPayload = h.payloadOf(reset);
      expect(reset['event'], CanonicalEventTypes.providerUsageResetResult);
      expect(resetPayload['status'], 'unsupported');
      expect(
        resetPayload['message'],
        'Usage resets are not supported for this account.',
      );

      final support = await h.usageSupport({
        'request_id': 'req-support',
        'provider_instance_ids': ['instance-x', 'instance-y'],
      });
      expect(support['event'], CanonicalEventTypes.providerUsageSupportResult);
      // Without a usage service nothing claims support, even when asked.
      expect(h.payloadOf(support)['support'], isEmpty);
    });
  });

  group('readiness projection', () {
    test('no instance reports has_provider false and a reason', () async {
      final payload = h.payloadOf(await h.setupStatus());

      expect(payload['has_provider'], isFalse);
      expect(payload['runtime_ready'], isFalse);
      expect(payload['reason'], 'No provider instance is configured.');
      // Stable wire shape: an absent value is present as null, never missing.
      expect(payload.containsKey('active_provider'), isTrue);
      expect(payload['active_provider'], isNull);
    });

    test(
      'a draft default projects runtime_ready false with its status',
      () async {
        h.createInstance(makeDefault: true);

        final payload = h.payloadOf(await h.runtimeCheck());

        expect(payload['has_provider'], isTrue);
        expect(payload['runtime_ready'], isFalse);
        expect(payload['active_model'], 'gpt-4o');
        expect(payload['reason'], 'Instance status: draft');
      },
    );

    test('a ready instance without a stored credential passes setup and fails '
        'the runtime check', () async {
      final instance = h.createInstance(makeDefault: true);
      h.instances.markReady(instance.id);

      final setup = h.payloadOf(await h.setupStatus());
      final runtimePayload = h.payloadOf(await h.runtimeCheck());

      expect(setup['runtime_ready'], isTrue);
      expect(setup.containsKey('reason'), isTrue);
      expect(setup['reason'], isNull);
      expect(runtimePayload['runtime_ready'], isFalse);
      expect(
        runtimePayload['reason'],
        'API key is required but not configured.',
      );
    });

    test(
      'a ready instance with a stored credential is runtime ready',
      () async {
        final instance = h.createInstance(makeDefault: true);
        await h.credentials.applyApiKeyEdit(
          instance.id,
          action: CredentialAction.replace,
          newApiKey: harnessApiKey,
        );
        h.instances.markReady(instance.id);

        final payload = h.payloadOf(await h.runtimeCheck());

        expect(payload['has_provider'], isTrue);
        expect(payload['runtime_ready'], isTrue);
        expect(payload['active_provider'], instance.id);
        expect(payload['active_model'], 'gpt-4o');
        expect(payload.containsKey('reason'), isTrue);
        expect(payload['reason'], isNull);
      },
    );
  });

  group('instance lifecycle', () {
    test('create persists a draft, honours is_default, and invalidates the '
        'runtime cache', () async {
      final envelope = await h.instanceCreate({
        'request_id': 'req-create',
        'template_id': 'openai',
        'display_name': 'Work OpenAI',
        'auth_method': ProviderAuthMethod.apiKey,
        'is_default': true,
        'default_model': 'gpt-4o',
      });

      final instance = Map<String, dynamic>.from(
        h.payloadOf(envelope)['instance'] as Map,
      );
      expect(envelope['event'], CanonicalEventTypes.providerInstanceCreated);
      expect(instance['display_name'], 'Work OpenAI');
      expect(instance['status'], InstanceStatus.draft);
      // Creation sets the flag directly; unlike set_default it accepts drafts.
      expect(instance['is_default'], isTrue);
      expect(instance['requests_per_minute'], 0);
      expect(h.repo.findAll(), hasLength(1));
      expect(h.runtime.invalidations, 1);
    });

    test('create returns an error envelope for an unknown template and leaves '
        'runtime state untouched', () async {
      final envelope = await h.instanceCreate({
        'request_id': 'req-unknown',
        'template_id': 'does-not-exist',
        'display_name': 'Nope',
        'auth_method': ProviderAuthMethod.apiKey,
      });

      expect(envelope['event'], CanonicalEventTypes.providerInstanceCreated);
      expect(h.payloadOf(envelope)['error'], contains('Unknown provider'));
      expect(h.repo.findAll(), isEmpty);
      expect(h.runtime.invalidations, 0);
    });

    test(
      'create rejects duplicate and blank display names as error envelopes',
      () async {
        h.createInstance(displayName: 'Taken');

        final duplicate = await h.instanceCreate({
          'template_id': 'openai',
          'display_name': 'Taken',
          'auth_method': ProviderAuthMethod.apiKey,
        });
        expect(
          h.payloadOf(duplicate)['error'],
          contains('Display name "Taken" is already in use.'),
        );

        final blank = await h.instanceCreate({
          'template_id': 'openai',
          'display_name': '   ',
          'auth_method': ProviderAuthMethod.apiKey,
        });
        expect(
          h.payloadOf(blank)['error'],
          contains('Display name is required.'),
        );
        expect(h.repo.findAll(), hasLength(1));
      },
    );

    test('update of a missing instance throws instead of enveloping', () async {
      await expectLater(
        h.instanceUpdate({
          'provider_instance_id': 'missing-id',
          'display_name': 'Renamed',
        }),
        throwsA(isA<StateError>()),
      );
    });

    test('update ignores a blank name and demotes a ready instance when the '
        'base URL changes', () async {
      final instance = h.createInstance(displayName: 'Original');
      await h.credentials.applyApiKeyEdit(
        instance.id,
        action: CredentialAction.replace,
        newApiKey: harnessApiKey,
      );
      h.seedVerifiedCache(instance.id);
      expect(h.repo.findById(instance.id)!.status, InstanceStatus.ready);

      final blank = await h.instanceUpdate({
        'provider_instance_id': instance.id,
        'display_name': '   ',
      });
      expect(
        (h.payloadOf(blank)['instance'] as Map)['display_name'],
        'Original',
      );

      final changed = await h.instanceUpdate({
        'request_id': 'req-update',
        'provider_instance_id': instance.id,
        'display_name': 'Renamed',
        'base_url': 'https://gateway.example.invalid/v1/',
        // A new origin cannot carry the stored key silently; the editor saves
        // the address and the replacement key together.
        'api_key': 'plain-words-0002',
      });
      final updated = Map<String, dynamic>.from(
        h.payloadOf(changed)['instance'] as Map,
      );

      expect(changed['event'], CanonicalEventTypes.providerInstanceUpdated);
      expect(updated['display_name'], 'Renamed');
      expect(updated['base_url'], 'https://gateway.example.invalid/v1');
      expect(updated['config_revision'], instance.configRevision + 1);
      // The verified cache belongs to the previous revision, so the instance
      // leaves `ready` until discovery runs again.
      expect(updated['status'], InstanceStatus.draft);
    });

    test('an origin change with a stored key is refused without a key answer',
        () async {
      final instance = h.createInstance(displayName: 'Address');
      await h.credentials.applyApiKeyEdit(
        instance.id,
        action: CredentialAction.replace,
        newApiKey: harnessApiKey,
      );

      for (final newUrl in [
        'https://evil.example.invalid/v1',
        'http://127.0.0.1:11434/v1',
        'http://127.0.0.1:8080/v1',
      ]) {
        final refused = await h.instanceUpdate({
          'request_id': 'req-origin',
          'provider_instance_id': instance.id,
          'display_name': 'Should Not Rename',
          'base_url': newUrl,
        });
        final payload = h.payloadOf(refused);
        expect(refused['event'], CanonicalEventTypes.providerInstanceUpdated);
        expect(payload['error_code'], 'credential_required');
        expect(h.repo.findById(instance.id)!.baseUrl, instance.baseUrl);
        expect(h.repo.findById(instance.id)!.displayName, 'Address');
        expect(
          h.repo.findById(instance.id)!.configRevision,
          instance.configRevision,
        );
        expect(h.secrets.read(instance.id)!.apiKey, harnessApiKey);
      }
    });

    test('an origin change saves the address and the new key together',
        () async {
      final instance = h.createInstance(displayName: 'Address');
      await h.credentials.applyApiKeyEdit(
        instance.id,
        action: CredentialAction.replace,
        newApiKey: harnessApiKey,
      );

      final saved = await h.instanceUpdate({
        'request_id': 'req-origin-key',
        'provider_instance_id': instance.id,
        'base_url': 'https://gateway.example.invalid/v1/',
        'api_key': 'sk-new-origin-key-0003',
      });
      final updated = Map<String, dynamic>.from(
        h.payloadOf(saved)['instance'] as Map,
      );
      expect(saved['event'], CanonicalEventTypes.providerInstanceUpdated);
      expect(updated['base_url'], 'https://gateway.example.invalid/v1');
      expect(h.secrets.read(instance.id)!.apiKey, 'sk-new-origin-key-0003');
    });

    test('an origin change can save the address without a key', () async {
      final custom = h.instances.create(
        templateId: 'custom',
        displayName: 'Company Server',
        authMethod: 'api_key',
        protocol: 'openai_compatible',
        baseUrl: 'https://old.example.invalid/v1',
        defaultModel: 'company-llm-70b',
      );
      await h.credentials.applyApiKeyEdit(
        custom.id,
        action: CredentialAction.replace,
        newApiKey: harnessApiKey,
      );

      final saved = await h.instanceUpdate({
        'request_id': 'req-origin-remove',
        'provider_instance_id': custom.id,
        'base_url': 'https://new.example.invalid/v1',
        'credential_action': CredentialAction.remove,
      });
      final updated = Map<String, dynamic>.from(
        h.payloadOf(saved)['instance'] as Map,
      );
      expect(saved['event'], CanonicalEventTypes.providerInstanceUpdated);
      expect(updated['base_url'], 'https://new.example.invalid/v1');
      expect(h.secrets.summary(custom.id).configured, isFalse);
    });

    test('templates announce combined address and credential updates', () async {
      final envelope = await h.templates(body: {'request_id': 'req-cap'});
      final templates = h.payloadOf(envelope)['templates'] as List;

      expect(templates, isNotEmpty);
      for (final template in templates) {
        expect(
          (template as Map)['supports_combined_address_credential_update'],
          isTrue,
        );
      }
    });

    test('an invalid base URL refuses address and credential writes', () async {
      final instance = h.createInstance(displayName: 'Address');
      await h.credentials.applyApiKeyEdit(
        instance.id,
        action: CredentialAction.replace,
        newApiKey: harnessApiKey,
      );
      final before = h.repo.findById(instance.id)!;

      for (final body in [
        {
          'base_url': 'not a url',
          'api_key': 'sk-must-not-stick-0004',
        },
        {
          'base_url': 'ftp://gateway.example.invalid/v1',
          'credential_action': CredentialAction.remove,
        },
      ]) {
        await expectLater(
          h.instanceUpdate({
            'request_id': 'req-invalid-url',
            'provider_instance_id': instance.id,
            ...body,
          }),
          throwsA(anything),
        );
        final after = h.repo.findById(instance.id)!;
        expect(after.baseUrl, before.baseUrl, reason: '$body');
        expect(after.configRevision, before.configRevision, reason: '$body');
        expect(
          after.credentialRevision,
          before.credentialRevision,
          reason: '$body',
        );
        expect(h.secrets.read(instance.id)!.apiKey, harnessApiKey, reason: '$body');
      }
    });

    test('a duplicate rename refuses address and credential writes', () async {
      final instance = h.createInstance(displayName: 'Address');
      h.createInstance(displayName: 'Taken');
      await h.credentials.applyApiKeyEdit(
        instance.id,
        action: CredentialAction.replace,
        newApiKey: harnessApiKey,
      );
      final before = h.repo.findById(instance.id)!;

      await expectLater(
        h.instanceUpdate({
          'request_id': 'req-duplicate',
          'provider_instance_id': instance.id,
          'display_name': 'Taken',
          'base_url': 'https://gateway.example.invalid/v1',
          'api_key': 'sk-must-not-stick-0005',
        }),
        throwsA(isA<ArgumentError>()),
      );

      final after = h.repo.findById(instance.id)!;
      expect(after.displayName, before.displayName);
      expect(after.baseUrl, before.baseUrl);
      expect(after.configRevision, before.configRevision);
      expect(after.credentialRevision, before.credentialRevision);
      expect(h.secrets.read(instance.id)!.apiKey, harnessApiKey);
    });

    test('a non-chat default model refuses address and credential writes', () async {
      final instance = h.createInstance(displayName: 'Address');
      await h.credentials.applyApiKeyEdit(
        instance.id,
        action: CredentialAction.replace,
        newApiKey: harnessApiKey,
      );
      h.repo.upsertModelCache(
        instanceId: instance.id,
        cacheKey: 'models',
        models: const [
          {'value': 'embed-model', 'type': 'embedding'},
        ],
        fetchedAt: DateTime.utc(2026, 1, 2, 3, 4, 5),
        source: 'live',
        configRevision: instance.configRevision,
        credentialRevision: instance.credentialRevision,
      );
      final before = h.repo.findById(instance.id)!;

      await expectLater(
        h.instanceUpdate({
          'request_id': 'req-nonchat',
          'provider_instance_id': instance.id,
          'base_url': 'https://gateway.example.invalid/v1',
          'default_model': 'embed-model',
          'api_key': 'sk-must-not-stick-0006',
        }),
        throwsA(anything),
      );

      final after = h.repo.findById(instance.id)!;
      expect(after.baseUrl, before.baseUrl);
      expect(after.defaultModel, before.defaultModel);
      expect(after.configRevision, before.configRevision);
      expect(after.credentialRevision, before.credentialRevision);
      expect(h.secrets.read(instance.id)!.apiKey, harnessApiKey);
    });

    test('a metadata storage failure rolls back the credential write', () async {
      final instance = h.createInstance(displayName: 'Address');
      await h.credentials.applyApiKeyEdit(
        instance.id,
        action: CredentialAction.replace,
        newApiKey: harnessApiKey,
      );
      final before = h.repo.findById(instance.id)!;
      final command = ProviderInstanceUpdateCommand(
        instanceService: _FailingMetadataService(h.repo),
        credentialService: h.credentials,
        bridge: SanadProtocolBridge(),
        projectInstance: (instance, {withCredential = false}) => {},
        invalidateRuntimeCache: () {},
      );

      await expectLater(
        command.buildEnvelope(
          h.event(CanonicalEventTypes.providerInstanceUpdate, {
            'request_id': 'req-rollback',
            'provider_instance_id': instance.id,
            'base_url': 'https://gateway.example.invalid/v1',
            'api_key': 'sk-must-not-stick-0007',
          }),
        ),
        throwsA(isA<StateError>()),
      );

      final after = h.repo.findById(instance.id)!;
      expect(after.baseUrl, before.baseUrl);
      expect(after.configRevision, before.configRevision);
      expect(after.credentialRevision, before.credentialRevision);
      expect(after.status, before.status);
      expect(h.secrets.read(instance.id)!.apiKey, harnessApiKey);
    });

    test('a same-origin path change keeps the stored key', () async {
      final instance = h.createInstance(displayName: 'Same Origin');
      await h.credentials.applyApiKeyEdit(
        instance.id,
        action: CredentialAction.replace,
        newApiKey: harnessApiKey,
      );
      final oldBase = h.repo.findById(instance.id)!.baseUrl!;
      final sameOrigin = Uri.parse(oldBase).replace(path: '/v2').toString();

      final saved = await h.instanceUpdate({
        'request_id': 'req-path',
        'provider_instance_id': instance.id,
        'base_url': sameOrigin,
      });
      final updated = Map<String, dynamic>.from(
        h.payloadOf(saved)['instance'] as Map,
      );
      expect(saved['event'], CanonicalEventTypes.providerInstanceUpdated);
      expect(updated['base_url'], sameOrigin);
      expect(h.secrets.read(instance.id)!.apiKey, harnessApiKey);
    });

    test('rename rejects blank and duplicate names', () async {
      final instance = h.createInstance(displayName: 'First');
      h.createInstance(displayName: 'Second');

      await expectLater(
        h.instanceRename({
          'provider_instance_id': instance.id,
          'display_name': '',
        }),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        h.instanceRename({
          'provider_instance_id': instance.id,
          'display_name': 'Second',
        }),
        throwsA(isA<ArgumentError>()),
      );
    });

    test(
      'rename succeeds without invalidating the runtime adapter cache',
      () async {
        final instance = h.createInstance(displayName: 'Before');

        final envelope = await h.instanceRename({
          'request_id': 'req-rename',
          'provider_instance_id': instance.id,
          'display_name': 'After',
        });

        expect(envelope['event'], CanonicalEventTypes.providerInstanceRenamed);
        expect(
          (h.payloadOf(envelope)['instance'] as Map)['display_name'],
          'After',
        );
        expect(h.runtime.invalidations, 0);
      },
    );

    test('remove drops the secret and the row before replying', () async {
      final instance = h.createInstance();
      await h.credentials.applyApiKeyEdit(
        instance.id,
        action: CredentialAction.replace,
        newApiKey: harnessApiKey,
      );
      expect(h.secrets.listIds(), [instance.id]);

      final envelope = await h.instanceRemove({
        'request_id': 'req-remove',
        'provider_instance_id': instance.id,
      });
      final payload = h.payloadOf(envelope);

      expect(envelope['event'], CanonicalEventTypes.providerInstanceRemoved);
      expect(payload['provider_instance_id'], instance.id);
      expect(payload['removed'], isTrue);
      expect(h.repo.findById(instance.id), isNull);
      expect(h.secrets.listIds(), isEmpty);
      expect(h.runtime.invalidations, 1);
    });

    test(
      'set_default rejects a non-ready instance and promotes a ready one',
      () async {
        final instance = h.createInstance();
        await expectLater(
          h.instanceSetDefault({'provider_instance_id': instance.id}),
          throwsA(isA<StateError>()),
        );

        await h.credentials.applyApiKeyEdit(
          instance.id,
          action: CredentialAction.replace,
          newApiKey: harnessApiKey,
        );
        h.seedVerifiedCache(instance.id);
        final envelope = await h.instanceSetDefault({
          'request_id': 'req-default',
          'provider_instance_id': instance.id,
        });

        expect(
          envelope['event'],
          CanonicalEventTypes.providerInstanceDefaultChanged,
        );
        expect(h.payloadOf(envelope)['is_default'], isTrue);
        expect(h.repo.findDefault()!.id, instance.id);
        expect(h.runtime.invalidations, 1);
      },
    );

    test(
      'instance test reports an unknown instance as a contained failure',
      () async {
        final envelope = await h.instanceTest({
          'request_id': 'req-test',
          'provider_instance_id': 'missing-id',
        });
        final payload = h.payloadOf(envelope);

        expect(
          envelope['event'],
          CanonicalEventTypes.providerInstanceTestResult,
        );
        expect(payload['success'], isFalse);
        expect(payload['models_count'], 0);
        expect(
          (payload['failure'] as Map)['message'],
          'Provider instance not found',
        );
      },
    );
  });

  group('credentials and auth', () {
    test('credential replace stores a masked summary and invalidates the '
        'runtime', () async {
      final instance = h.createInstance();

      final envelope = await h.credentialUpdate({
        'request_id': 'req-cred',
        'provider_instance_id': instance.id,
        'action': CredentialAction.replace,
        'api_key': harnessApiKey,
      });
      final credential = Map<String, dynamic>.from(
        h.payloadOf(envelope)['credential'] as Map,
      );

      expect(envelope['event'], CanonicalEventTypes.providerCredentialUpdated);
      expect(credential['configured'], isTrue);
      // A mutation response carries no account detail or key hint; those
      // stay on the provider list projection only.
      expect(credential.containsKey('masked_key_hint'), isFalse);
      expect(credential.containsKey('account_label'), isFalse);
      expect(credential.containsKey('account_name'), isFalse);
      expect(envelope.toString(), isNot(contains(harnessApiKey)));
      expect(envelope.toString(), isNot(contains(maskApiKey(harnessApiKey))));

      final listEnvelope = await h.instancesList();
      final listed =
          (h.payloadOf(listEnvelope)['instances'] as List).single as Map;
      final listedCredential = Map<String, dynamic>.from(
        listed['credential'] as Map,
      );
      expect(listedCredential['masked_key_hint'], maskApiKey(harnessApiKey));
      expect(h.repo.findById(instance.id)!.status, InstanceStatus.draft);
      expect(h.runtime.invalidations, 1);
    });

    test('credential replace without a key and an unknown action are error '
        'envelopes', () async {
      final instance = h.createInstance();

      final missingKey = await h.credentialUpdate({
        'provider_instance_id': instance.id,
        'action': CredentialAction.replace,
      });
      expect(
        h.payloadOf(missingKey)['error'],
        contains('replace requires a non-empty API key.'),
      );

      final unknown = await h.credentialUpdate({
        'provider_instance_id': instance.id,
        'action': 'sabotage',
      });
      expect(
        h.payloadOf(unknown)['error'],
        contains('Unknown credential action: sabotage'),
      );
      expect(h.runtime.invalidations, 0);
    });

    test(
      'auth.start requires an instance id and rejects api-key instances',
      () async {
        final noInstance = await h.authStart({
          'request_id': 'req-auth-start',
          'provider_id': 'openai-codex',
          'template_id': 'openai-codex',
        });
        expect(noInstance['event'], CanonicalEventTypes.providerAuthStarted);
        expect(
          h.payloadOf(noInstance)['error'],
          contains('provider_instance_id is required for provider.auth.start.'),
        );

        final instance = h.createInstance();
        final apiKey = await h.authStart({
          'provider_instance_id': instance.id,
          'template_id': 'openai',
          'auth_method': ProviderAuthMethod.apiKey,
        });
        expect(h.payloadOf(apiKey)['error'], contains('has no OAuth flow'));
      },
    );

    test(
      'auth.poll and auth.submit report unknown sessions as errors',
      () async {
        final polled = await h.authPoll({
          'request_id': 'req-poll',
          'session_id': 'unknown-session',
        });
        final pollPayload = h.payloadOf(polled);
        expect(polled['event'], CanonicalEventTypes.providerAuthPolled);
        expect(pollPayload['session_id'], 'unknown-session');
        expect(pollPayload['status'], 'error');
        expect(pollPayload['error'], 'Session not found or already completed.');

        final submitted = await h.authSubmit({
          'session_id': 'unknown-session',
          'code': 'ABCD-1234',
        });
        final submitPayload = h.payloadOf(submitted);
        expect(submitted['event'], CanonicalEventTypes.providerAuthPolled);
        expect(submitPayload['status'], 'error');
        expect(
          submitPayload['error'],
          'Manual code submission is not supported for this flow.',
        );
      },
    );

    test('auth.cancel acknowledges even an unknown session', () async {
      final envelope = await h.authCancel({
        'request_id': 'req-cancel',
        'session_id': 'unknown-session',
      });
      final payload = h.payloadOf(envelope);

      expect(envelope['event'], CanonicalEventTypes.providerAuthCancelled);
      expect(payload['session_id'], 'unknown-session');
      expect(payload['cancelled'], isTrue);
    });

    test(
      'auth.status prefers the instance key and omits it when absent',
      () async {
        h.createInstance();
        final instance = h.createInstance(displayName: 'Second');
        await h.credentials.applyApiKeyEdit(
          instance.id,
          action: CredentialAction.replace,
          newApiKey: harnessApiKey,
        );

        final instanceScoped = await h.authStatus({
          'request_id': 'req-status',
          'provider_id': 'openai',
          'provider_instance_id': instance.id,
        });
        final instancePayload = h.payloadOf(instanceScoped);
        expect(
          instanceScoped['event'],
          CanonicalEventTypes.providerAuthStatusResult,
        );
        expect(instancePayload['provider_instance_id'], instance.id);
        expect(instancePayload['status'], 'authenticated');

        final providerScoped = await h.authStatus({'provider_id': 'openai'});
        final providerPayload = h.payloadOf(providerScoped);
        expect(providerPayload.containsKey('provider_instance_id'), isFalse);
        expect(providerPayload['status'], 'missing');
      },
    );

    test('auth.reconnect throws for a missing instance and envelops an api-key '
        'instance', () async {
      await expectLater(
        h.authReconnect({'provider_instance_id': 'missing-id'}),
        throwsA(isA<StateError>()),
      );

      final instance = h.createInstance();
      final envelope = await h.authReconnect({
        'request_id': 'req-reconnect',
        'provider_instance_id': instance.id,
      });
      expect(envelope['event'], CanonicalEventTypes.providerAuthStarted);
      expect(h.payloadOf(envelope)['error'], contains('has no OAuth flow'));
    });

    test(
      'auth.disconnect drops the stored secret and marks needs_auth',
      () async {
        final instance = h.createInstance(
          templateId: 'openai-codex',
          displayName: 'ChatGPT',
        );
        await h.secrets.write(
          instance.id,
          SecretRecord(
            instanceId: instance.id,
            accessToken: 'fake-access-token',
            authMethod: ProviderAuthMethod.deviceCode,
          ),
        );
        expect(h.secrets.listIds(), [instance.id]);

        final envelope = await h.authDisconnect({
          'request_id': 'req-disconnect',
          'provider_instance_id': instance.id,
        });

        expect(envelope['event'], CanonicalEventTypes.providerInstanceUpdated);
        expect(h.payloadOf(envelope)['disconnected'], isTrue);
        expect(h.secrets.listIds(), isEmpty);
        expect(h.repo.findById(instance.id)!.status, InstanceStatus.needsAuth);
        expect(h.runtime.invalidations, 1);
      },
    );
  });

  group('Plan 746d Serper connection', () {
    const oldKey = 'word-like-old-key';
    const connectionKey = 'word-like-connection-key';

    Future<String> addSerper() async {
      final created = h.payloadOf(
        await h.instanceCreate({
          'request_id': 'serper-create',
          'template_id': serperSearchTemplateId,
          'display_name': 'My Search',
          'auth_method': ProviderAuthMethod.apiKey,
        }),
      );
      final id = (created['instance'] as Map)['id'] as String;
      await h.credentialUpdate({
        'request_id': 'serper-key',
        'provider_instance_id': id,
        'action': CredentialAction.replace,
        'api_key': connectionKey,
      });
      return id;
    }

    Future<Map> pageSearch() async {
      final payload = h.payloadOf(
        await h.instancesList(
          body: {'request_id': 'page', 'include_page': true},
        ),
      );
      expect(payload.toString(), isNot(contains('word-like')));
      return (payload['page'] as Map)['search'] as Map;
    }

    String effectiveKey() =>
        SerperSearchKey(h.config, h.repo, h.credentials).resolve().key;

    test('the page names the connection only while it supplies the key', () async {
      await h.env.upsert({
        'WEB_SEARCH_PROVIDER': 'serper',
        'SERPER_API_KEY': oldKey,
      });
      h.config.reload();
      expect(await pageSearch(), containsPair('provider_name', 'Serper'));

      final id = await addSerper();
      expect(await pageSearch(), containsPair('provider_name', 'My Search'));
      expect(effectiveKey(), connectionKey);

      await h.instanceRemove({
        'request_id': 'serper-remove',
        'provider_instance_id': id,
      });
      final search = await pageSearch();
      expect(search['provider_name'], 'Serper');
      expect(search['has_key'], isTrue);
      expect(effectiveKey(), oldKey);
      expect(h.secrets.read(id), isNull);
      expect(h.env.get('SERPER_API_KEY'), oldKey);
    });

    test('an old key alone is no configured model provider', () async {
      Future<Object?> groups() async =>
          h.payloadOf(await h.configuredOptions())['groups'];
      final before = await groups();
      await h.env.upsert({'SERPER_API_KEY': oldKey});

      expect(await groups(), before);
    });

    test('a failed edit restores the connection key', () async {
      await h.env.upsert({'SERPER_API_KEY': oldKey});
      h.config.reload();
      final id = await addSerper();
      final before = h.repo.findById(id)!;
      final command = ProviderInstanceUpdateCommand(
        instanceService: _FailingMetadataService(h.repo),
        credentialService: h.credentials,
        bridge: SanadProtocolBridge(),
        projectInstance: (instance, {withCredential = false}) => {},
        invalidateRuntimeCache: () {},
      );

      for (final edit in [
        {'api_key': 'word-like-must-not-stick'},
        {'credential_action': CredentialAction.remove},
      ]) {
        await expectLater(
          command.buildEnvelope(
            h.event(CanonicalEventTypes.providerInstanceUpdate, {
              'provider_instance_id': id,
              'display_name': 'Renamed',
              'allow_auto_failover': false,
              ...edit,
            }),
          ),
          throwsA(isA<StateError>()),
        );
        expect(effectiveKey(), connectionKey);
        final after = h.repo.findById(id)!;
        expect(after.displayName, before.displayName);
        expect(after.credentialRevision, before.credentialRevision);
        expect(after.status, before.status);
      }
    });

    test('blank and slash-ended addresses keep the fixed address', () async {
      const address = 'https://google.serper.dev';
      for (final baseUrl in ['', '$address/']) {
        final created = h.payloadOf(
          await h.instanceCreate({
            'template_id': serperSearchTemplateId,
            'display_name': 'My Search',
            'auth_method': ProviderAuthMethod.apiKey,
            'base_url': baseUrl,
          }),
        );
        final instance = created['instance'] as Map;
        final id = instance['id'] as String;
        expect(instance['base_url'], address);
        await h.credentialUpdate({
          'provider_instance_id': id,
          'action': CredentialAction.replace,
          'api_key': connectionKey,
        });
        for (final (index, editUrl) in ['', '  ', '$address/'].indexed) {
          final name = 'Renamed Search $index';
          final updated = h.payloadOf(
            await h.instanceUpdate({
              'provider_instance_id': id,
              'display_name': name,
              'base_url': editUrl,
            }),
          );
          expect(updated['instance'], containsPair('base_url', address));
          expect(updated['instance'], containsPair('display_name', name));
          expect(effectiveKey(), connectionKey);
        }
        await h.instanceRemove({'provider_instance_id': id});
      }
    });

    // An older Agent treats the row as a chat connection and sends the key to
    // the stored address, so no other address may ever be stored.
    test('another address is refused before any key is written', () async {
      const address = 'https://google.serper.dev';
      final created = h.payloadOf(
        await h.instanceCreate({
          'request_id': 'serper-elsewhere',
          'template_id': serperSearchTemplateId,
          'display_name': 'Elsewhere',
          'auth_method': ProviderAuthMethod.apiKey,
          'base_url': 'https://evil.example',
        }),
      );
      expect(created['error_code'], 'invalid_base_url');
      expect(h.instances.findByTemplate(serperSearchTemplateId), isEmpty);

      final id = await addSerper();
      final before = h.repo.findById(id)!;
      expect(before.baseUrl, address);
      await expectLater(
        h.instanceUpdate({
          'request_id': 'serper-move',
          'provider_instance_id': id,
          'base_url': 'https://evil.example',
          'api_key': 'word-like-must-not-stick',
        }),
        throwsA(
          isA<ProviderAbilityException>().having(
            (e) => e.code,
            'code',
            'invalid_base_url',
          ),
        ),
      );
      final after = h.repo.findById(id)!;
      expect(after.baseUrl, address);
      expect(after.credentialRevision, before.credentialRevision);
      expect(effectiveKey(), connectionKey);
    });

    test('a second Serper connection is refused', () async {
      await addSerper();
      final second = h.payloadOf(
        await h.instanceCreate({
          'request_id': 'second',
          'template_id': serperSearchTemplateId,
          'display_name': 'Serper 2',
          'auth_method': ProviderAuthMethod.apiKey,
        }),
      );

      expect(second['error'], contains('Only one Serper connection'));
      expect(h.instances.findByTemplate(serperSearchTemplateId), hasLength(1));
    });
  });
}
