import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:uuid/uuid.dart';

import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_abilities.dart';
import 'package:sanad_agent/core/provider_runtime/provider_auth_session_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_store.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_discovery_error.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_model_id.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/secret_record.dart';
import 'package:sanad_agent/core/provider_runtime/secure_file_secret_store.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/engine/adapters/provider_registry.dart';

void main() {
  late AgentStateDatabase state;
  late ProviderInstanceRepository repo;
  late ProviderInstanceService instanceService;
  late SecureFileSecretStore secrets;

  setUp(() {
    state = AgentStateDatabase.inMemory();
    repo = ProviderInstanceRepository.fromDatabase(state.db);
    instanceService = ProviderInstanceService(repo);
  });

  tearDown(() {
    state.dispose();
  });

  group('ProviderInstanceService — name suggestion', () {
    test('suggests base name when free', () {
      final t = ProviderRegistry.findByNameOrAlias('openai')!;
      expect(instanceService.suggestName(t), equals('OpenAI'));
    });

    test('suggests OpenAI 2, OpenAI 3 when base taken', () {
      final t = ProviderRegistry.findByNameOrAlias('openai')!;
      instanceService.create(
        templateId: 'openai',
        displayName: 'OpenAI',
        authMethod: ProviderAuthMethod.apiKey,
      );
      expect(instanceService.suggestName(t), equals('OpenAI 2'));
      instanceService.create(
        templateId: 'openai',
        displayName: 'OpenAI 2',
        authMethod: ProviderAuthMethod.apiKey,
      );
      expect(instanceService.suggestName(t), equals('OpenAI 3'));
    });
  });

  group('ProviderInstanceService — create', () {
    test('create assigns a UUID and draft status', () {
      final inst = instanceService.create(
        templateId: 'openai',
        displayName: 'OpenAI Work',
        authMethod: ProviderAuthMethod.apiKey,
      );
      expect(inst.id, isNotEmpty);
      expect(inst.templateId, equals('openai'));
      expect(inst.status, equals(InstanceStatus.draft));
      expect(inst.protocol, equals(ProviderProtocol.openaiCompatible));
    });

    test('create rejects duplicate display name (case-insensitive)', () {
      instanceService.create(
        templateId: 'openai',
        displayName: 'OpenAI',
        authMethod: ProviderAuthMethod.apiKey,
      );
      expect(
        () => instanceService.create(
          templateId: 'openai',
          displayName: 'openai',
          authMethod: ProviderAuthMethod.apiKey,
        ),
        throwsArgumentError,
      );
    });

    test('create rejects empty display name', () {
      expect(
        () => instanceService.create(
          templateId: 'openai',
          displayName: '   ',
          authMethod: ProviderAuthMethod.apiKey,
        ),
        throwsArgumentError,
      );
    });

    test('custom requires explicit protocol + base URL', () {
      expect(
        () => instanceService.create(
          templateId: 'custom',
          displayName: 'My Gateway',
          authMethod: ProviderAuthMethod.apiKey,
        ),
        throwsArgumentError,
      );
      final inst = instanceService.create(
        templateId: 'custom',
        displayName: 'My Gateway',
        authMethod: ProviderAuthMethod.apiKey,
        protocol: ProviderProtocol.anthropicCompatible,
        baseUrl: 'https://gw.example.com/v1',
      );
      expect(inst.protocol, equals(ProviderProtocol.anthropicCompatible));
      expect(inst.baseUrl, equals('https://gw.example.com/v1'));
    });

    test('normalizes copied URL labels before persistence', () {
      final inst = instanceService.create(
        templateId: 'custom',
        displayName: 'Cursor',
        authMethod: ProviderAuthMethod.apiKey,
        protocol: ProviderProtocol.openaiCompatible,
        baseUrl: 'url https://api.cursor.com/v1/',
      );

      expect(inst.baseUrl, equals('https://api.cursor.com/v1'));
    });

    test('rejects invalid or unsupported base URLs', () {
      for (final value in ['not a url', 'file:///tmp/models']) {
        expect(
          () => instanceService.create(
            templateId: 'custom',
            displayName: 'Invalid $value',
            authMethod: ProviderAuthMethod.apiKey,
            protocol: ProviderProtocol.openaiCompatible,
            baseUrl: value,
          ),
          throwsFormatException,
        );
      }
    });

    test('a Serper connection keeps exactly the template address', () {
      const address = 'https://google.serper.dev';
      final refused = throwsA(
        isA<ProviderAbilityException>().having(
          (e) => e.code,
          'code',
          'invalid_base_url',
        ),
      );
      ProviderInstance create([String? baseUrl]) => instanceService.create(
        templateId: 'serper',
        displayName: 'My Search',
        authMethod: ProviderAuthMethod.apiKey,
        baseUrl: baseUrl,
      );
      const others = [
        'https://evil.example',
        'http://google.serper.dev',
        'https://google.serper.dev:8443',
        'https://google.serper.dev/search',
        'https://google.serper.dev?x=1',
      ];
      for (final other in others) {
        expect(() => create(other), refused, reason: other);
      }
      expect(repo.findAll(), isEmpty);

      final serper = create('$address/');
      expect(serper.baseUrl, address);
      for (final other in others) {
        expect(
          () => instanceService.updateMetadata(serper.id, baseUrl: other),
          refused,
          reason: other,
        );
        expect(
          () => instanceService.validateMetadataEdit(serper.id, baseUrl: other),
          refused,
          reason: other,
        );
      }
      expect(repo.findById(serper.id)!.baseUrl, address);
      expect(
        instanceService.updateMetadata(serper.id, baseUrl: address).baseUrl,
        address,
      );
    });

    test('unknown template is rejected', () {
      expect(
        () => instanceService.create(
          templateId: 'no-such-template',
          displayName: 'X',
          authMethod: ProviderAuthMethod.apiKey,
        ),
        throwsArgumentError,
      );
    });

    test('rejects an auth method not advertised by the template', () {
      expect(
        () => instanceService.create(
          templateId: 'openai',
          displayName: 'Invalid OpenAI OAuth',
          authMethod: ProviderAuthMethod.deviceCode,
        ),
        throwsArgumentError,
      );
      expect(
        () => instanceService.create(
          templateId: 'openai-codex',
          displayName: 'Invalid Codex API Key',
          authMethod: ProviderAuthMethod.apiKey,
        ),
        throwsArgumentError,
      );
    });

    test('accepts the single auth method advertised by the template', () {
      final codex = instanceService.create(
        templateId: 'openai-codex',
        displayName: 'ChatGPT',
        authMethod: ProviderAuthMethod.deviceCode,
      );
      expect(codex.authMethod, equals(ProviderAuthMethod.deviceCode));
    });

    test('makeDefault marks the instance default', () {
      final inst = instanceService.create(
        templateId: 'openai',
        displayName: 'OpenAI',
        authMethod: ProviderAuthMethod.apiKey,
        makeDefault: true,
      );
      expect(instanceService.findDefault()!.id, equals(inst.id));
    });
  });

  group('ProviderInstanceService — rename preserves identity', () {
    test('rename keeps UUID, updates name, does not bump revisions', () {
      final inst = instanceService.create(
        templateId: 'openai',
        displayName: 'OpenAI',
        authMethod: ProviderAuthMethod.apiKey,
      );
      final before = instanceService.findById(inst.id)!;
      final renamed = instanceService.rename(inst.id, 'OpenAI Work');
      expect(renamed.id, equals(inst.id));
      expect(renamed.displayName, equals('OpenAI Work'));
      expect(renamed.configRevision, equals(before.configRevision));
      expect(renamed.credentialRevision, equals(before.credentialRevision));
    });

    test('rename rejects duplicate name', () {
      instanceService.create(
        templateId: 'openai',
        displayName: 'OpenAI',
        authMethod: ProviderAuthMethod.apiKey,
      );
      final b = instanceService.create(
        templateId: 'openai',
        displayName: 'OpenAI 2',
        authMethod: ProviderAuthMethod.apiKey,
      );
      expect(() => instanceService.rename(b.id, 'OpenAI'), throwsArgumentError);
    });
  });

  group('ProviderInstanceService — metadata update bumps configRevision', () {
    test('changing base URL bumps config revision', () {
      final inst = instanceService.create(
        templateId: 'custom',
        displayName: 'GW',
        authMethod: ProviderAuthMethod.apiKey,
        protocol: ProviderProtocol.openaiCompatible,
        baseUrl: 'https://gw.example.com/v1',
      );
      final updated = instanceService.updateMetadata(
        inst.id,
        baseUrl: 'https://gw2.example.com/v1',
      );
      expect(updated.configRevision, equals(inst.configRevision + 1));
    });

    test('unchanged base URL does not bump config revision', () {
      final inst = instanceService.create(
        templateId: 'openai',
        displayName: 'OpenAI',
        authMethod: ProviderAuthMethod.apiKey,
      );
      final updated = instanceService.updateMetadata(
        inst.id,
        baseUrl: inst.baseUrl,
      );
      expect(updated.configRevision, equals(inst.configRevision));
    });

    test('creating with a userinfo base URL is refused before storage', () {
      expect(
        () => instanceService.create(
          templateId: 'custom',
          displayName: 'Legacy GW',
          authMethod: ProviderAuthMethod.apiKey,
          protocol: ProviderProtocol.openaiCompatible,
          baseUrl: 'https://user:s3cret-fixture@gw.example.com/v1',
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            isNot(contains('s3cret-fixture')),
          ),
        ),
      );
      expect(repo.findAll(), isEmpty);
    });

    test(
      'a stored userinfo address keeps working; writing it again is refused',
      () {
        final legacy = ProviderInstance(
          id: 'legacy-userinfo',
          templateId: 'custom',
          displayName: 'Legacy GW',
          protocol: ProviderProtocol.openaiCompatible,
          authMethod: ProviderAuthMethod.apiKey,
          baseUrl: 'https://user:s3cret-fixture@gw.example.com/v1',
          status: InstanceStatus.draft,
          configRevision: 1,
          credentialRevision: 1,
          createdAt: DateTime.now(),
          updatedAt: DateTime.now(),
        );
        repo.createInstance(legacy);

        // Metadata edits that do not write the address keep working.
        final updated = instanceService.updateMetadata(
          legacy.id,
          defaultModel: 'some-model',
        );
        expect(updated.baseUrl, legacy.baseUrl);

        expect(
          () => instanceService.updateMetadata(
            legacy.id,
            baseUrl: 'https://user:s3cret-fixture@other.example.com/v1',
          ),
          throwsA(isA<FormatException>()),
        );
        expect(repo.findById(legacy.id)!.baseUrl, legacy.baseUrl);
      },
    );

    test('changing base URL demotes a ready instance back to draft', () {
      final inst = instanceService.create(
        templateId: 'openai',
        displayName: 'OpenAI',
        authMethod: ProviderAuthMethod.apiKey,
        defaultModel: 'gpt-4o',
      );
      repo.upsertModelCache(
        instanceId: inst.id,
        cacheKey: 'models',
        models: const [
          {'value': 'gpt-4o', 'label': 'GPT-4o'},
        ],
        fetchedAt: DateTime.now(),
        source: 'live',
        configRevision: inst.configRevision,
        credentialRevision: inst.credentialRevision,
      );
      instanceService.markReadyIfComplete(inst.id);

      final updated = instanceService.updateMetadata(
        inst.id,
        baseUrl: 'https://proxy.example.com/v1',
      );

      expect(updated.status, equals(InstanceStatus.draft));
    });
  });

  group(
    'ProviderInstanceService — ready promotion requires verified cache',
    () {
      test(
        'markReadyIfComplete keeps draft without a successful cache row',
        () {
          final inst = instanceService.create(
            templateId: 'openai',
            displayName: 'OpenAI',
            authMethod: ProviderAuthMethod.apiKey,
            defaultModel: 'gpt-4o',
          );

          instanceService.markReadyIfComplete(inst.id);

          expect(
            instanceService.findById(inst.id)!.status,
            equals(InstanceStatus.draft),
          );
        },
      );

      test(
        'markReadyIfComplete promotes only after matching cache success',
        () {
          final inst = instanceService.create(
            templateId: 'openai',
            displayName: 'OpenAI',
            authMethod: ProviderAuthMethod.apiKey,
            defaultModel: 'gpt-4o',
          );
          repo.upsertModelCache(
            instanceId: inst.id,
            cacheKey: 'models',
            models: const [
              {'value': 'gpt-4o', 'label': 'GPT-4o'},
            ],
            fetchedAt: DateTime.now(),
            source: 'live',
            configRevision: inst.configRevision,
            credentialRevision: inst.credentialRevision,
          );

          instanceService.markReadyIfComplete(inst.id);

          expect(
            instanceService.findById(inst.id)!.status,
            equals(InstanceStatus.ready),
          );
        },
      );
    },
  );

  group('ProviderInstanceService — reconcileStatus and default safety', () {
    test(
      'reconcileStatus keeps optional-key instances in draft after remove',
      () {
        final inst = instanceService.create(
          templateId: 'custom',
          displayName: 'Local Gateway',
          authMethod: ProviderAuthMethod.apiKey,
          protocol: ProviderProtocol.openaiCompatible,
          baseUrl: 'http://localhost:11434/v1',
          defaultModel: 'llama3.1',
        );
        instanceService.reconcileStatus(inst.id, credentialConfigured: false);

        expect(
          instanceService.findById(inst.id)!.status,
          equals(InstanceStatus.draft),
        );
      },
    );

    test('setDefault rejects non-ready instances', () {
      final inst = instanceService.create(
        templateId: 'openai',
        displayName: 'OpenAI',
        authMethod: ProviderAuthMethod.apiKey,
      );

      expect(() => instanceService.setDefault(inst.id), throwsStateError);
    });

    ProviderInstance readyInstance(
      String id,
      String name, {
      String templateId = 'openai',
      required String model,
      bool isDefault = false,
    }) => ProviderInstance(
      id: id,
      templateId: templateId,
      displayName: name,
      protocol: ProviderProtocol.openaiCompatible,
      authMethod: ProviderAuthMethod.apiKey,
      defaultModel: model,
      status: InstanceStatus.ready,
      isDefault: isDefault,
      configRevision: 1,
      credentialRevision: 1,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );

    test('setDefault with defaultModel writes provider and model together', () {
      repo.createInstance(
        readyInstance('inst-first', 'First', model: 'gpt-4o', isDefault: true),
      );
      repo.createInstance(
        readyInstance('inst-second', 'Second', model: 'gpt-4o'),
      );

      instanceService.setDefault('inst-second', defaultModel: 'gpt-4.1');

      final stored = repo.findById('inst-second')!;
      expect(stored.isDefault, isTrue);
      expect(stored.defaultModel, contains('gpt-4.1'));
      expect(repo.findById('inst-first')!.isDefault, isFalse);
    });

    test('setDefault with defaultModel rolls back the model write when the '
        'second (default flag) write fails', () {
      repo.createInstance(
        readyInstance(
          'inst-current',
          'Current',
          model: 'gpt-4o',
          isDefault: true,
        ),
      );
      repo.createInstance(
        readyInstance('inst-other', 'Other', model: 'gpt-4o'),
      );
      // Fail the SECOND SQL write inside the atomic pair: clearing the
      // defaults succeeds, setting the new default aborts. The model
      // rewrite that ran first must roll back with it, unlike the
      // non-chat rejection above which fires before any write.
      repo.db.execute('''
          CREATE TRIGGER fail_second_default_write
          BEFORE UPDATE OF is_default ON provider_instances
          WHEN NEW.is_default = 1
          BEGIN
            SELECT RAISE(ABORT, 'second write failed');
          END
        ''');

      expect(
        () => instanceService.setDefault('inst-other', defaultModel: 'gpt-4.1'),
        throwsA(anything),
      );

      expect(repo.findById('inst-current')!.isDefault, isTrue);
      expect(repo.findById('inst-other')!.isDefault, isFalse);
      expect(repo.findById('inst-other')!.defaultModel, 'gpt-4o');
      repo.db.execute('DROP TRIGGER fail_second_default_write');
    });

    test(
      'setDefault with a non-chat model leaves the previous default untouched',
      () {
        repo.createInstance(
          readyInstance(
            'inst-current',
            'Current',
            model: 'gpt-4o',
            isDefault: true,
          ),
        );
        repo.createInstance(
          readyInstance('inst-other', 'Other', model: 'gpt-4o'),
        );
        repo.upsertModelCache(
          instanceId: 'inst-other',
          cacheKey: 'models',
          models: [
            {'value': 'gpt-4o'},
            {'value': 'glm-5', 'type': 'decision'},
          ],
          fetchedAt: DateTime.utc(2026, 1, 2),
          source: 'live',
          configRevision: 1,
          credentialRevision: 1,
        );

        expect(
          () => instanceService.setDefault('inst-other', defaultModel: 'glm-5'),
          throwsA(anything),
        );
        expect(repo.findById('inst-current')!.isDefault, isTrue);
        expect(repo.findById('inst-other')!.isDefault, isFalse);
        expect(repo.findById('inst-other')!.defaultModel, 'gpt-4o');
      },
    );

    /// Seeds a cache row for the instance's current revisions.
    void seedCache(
      String instanceId, {
      required String source,
      List<Map<String, String>> models = const [
        {'value': 'gpt-4o'},
      ],
      ProviderDiscoveryError? error,
    }) {
      final instance = instanceService.findById(instanceId)!;
      repo.upsertModelCache(
        instanceId: instanceId,
        cacheKey: 'models',
        models: models,
        fetchedAt: DateTime.utc(2026, 1, 2),
        source: source,
        configRevision: instance.configRevision,
        credentialRevision: instance.credentialRevision,
        lastError: error?.summary,
        lastErrorDetail: error?.toJson(),
      );
    }

    ProviderDiscoveryError failureFor(String kind, {int? statusCode}) =>
        ProviderDiscoveryError(
          kind: kind,
          statusCode: statusCode,
          message: ProviderDiscoveryError.reasonForStatus(statusCode),
        );

    test(
      'applyConnectionOutcome promotes a rejected credential to needs_auth',
      () {
        final inst = instanceService.create(
          templateId: 'openai',
          displayName: 'OpenAI',
          authMethod: ProviderAuthMethod.apiKey,
          defaultModel: 'gpt-4o',
        );
        seedCache(
          inst.id,
          source: 'fallback',
          error: failureFor(
            ProviderFailureCategory.invalidCredential,
            statusCode: 401,
          ),
        );

        instanceService.applyConnectionOutcome(
          inst.id,
          failureFor(
            ProviderFailureCategory.invalidCredential,
            statusCode: 401,
          ),
        );

        expect(
          instanceService.findById(inst.id)!.status,
          equals(InstanceStatus.needsAuth),
        );
      },
    );

    test(
      'applyConnectionOutcome marks a definitive endpoint failure error',
      () {
        final inst = instanceService.create(
          templateId: 'openai',
          displayName: 'OpenAI',
          authMethod: ProviderAuthMethod.apiKey,
          defaultModel: 'gpt-4o',
        );

        instanceService.applyConnectionOutcome(
          inst.id,
          failureFor(ProviderFailureCategory.endpointNotFound, statusCode: 404),
        );

        expect(
          instanceService.findById(inst.id)!.status,
          equals(InstanceStatus.error),
        );
      },
    );

    test('applyConnectionOutcome never demotes for an unproven failure', () {
      final inst = instanceService.create(
        templateId: 'openai',
        displayName: 'OpenAI',
        authMethod: ProviderAuthMethod.apiKey,
        defaultModel: 'gpt-4o',
      );
      instanceService.markNeedsAuth(inst.id);

      // A transport failure says nothing about the credential, so the earlier
      // rejected-key verdict survives it (issue 339 review 2: only a
      // definitive cause may move the status).
      instanceService.applyConnectionOutcome(
        inst.id,
        failureFor(ProviderFailureCategory.network),
      );

      expect(
        instanceService.findById(inst.id)!.status,
        equals(InstanceStatus.needsAuth),
      );
    });

    test('applyConnectionOutcome restores ready after a verified outcome', () {
      final inst = instanceService.create(
        templateId: 'openai',
        displayName: 'OpenAI',
        authMethod: ProviderAuthMethod.apiKey,
        defaultModel: 'gpt-4o',
      );
      instanceService.markNeedsAuth(inst.id);
      seedCache(inst.id, source: 'live');

      instanceService.applyConnectionOutcome(inst.id, null);

      expect(
        instanceService.findById(inst.id)!.status,
        equals(InstanceStatus.ready),
      );
    });

    test('reconcileStatus re-derives a rejected credential from the cache', () {
      final inst = instanceService.create(
        templateId: 'openai',
        displayName: 'OpenAI',
        authMethod: ProviderAuthMethod.apiKey,
        defaultModel: 'gpt-4o',
      );
      seedCache(
        inst.id,
        source: 'fallback',
        error: failureFor(
          ProviderFailureCategory.invalidCredential,
          statusCode: 401,
        ),
      );

      instanceService.reconcileStatus(inst.id, credentialConfigured: true);

      expect(
        instanceService.findById(inst.id)!.status,
        equals(InstanceStatus.needsAuth),
      );

      // A metadata-only edit must not silently reset the derived status.
      instanceService.rename(inst.id, 'OpenAI Renamed');
      instanceService.reconcileStatus(inst.id, credentialConfigured: true);
      expect(
        instanceService.findById(inst.id)!.status,
        equals(InstanceStatus.needsAuth),
      );
    });

    test('reconcileStatus re-derives an endpoint failure as error', () {
      final inst = instanceService.create(
        templateId: 'openai',
        displayName: 'OpenAI',
        authMethod: ProviderAuthMethod.apiKey,
        defaultModel: 'gpt-4o',
      );
      seedCache(
        inst.id,
        source: 'cache_stale',
        error: failureFor(
          ProviderFailureCategory.endpointNotFound,
          statusCode: 404,
        ),
      );

      instanceService.reconcileStatus(inst.id, credentialConfigured: true);

      expect(
        instanceService.findById(inst.id)!.status,
        equals(InstanceStatus.error),
      );

      // A provider outage is a moment, not the configuration: the status stays
      // where it was and the cause is reported as a warning instead.
      final outage = instanceService.create(
        templateId: 'openai',
        displayName: 'OpenAI outage',
        authMethod: ProviderAuthMethod.apiKey,
        defaultModel: 'gpt-4o',
      );
      seedCache(
        outage.id,
        source: 'fallback',
        error: failureFor(ProviderFailureCategory.serverError, statusCode: 503),
      );

      instanceService.reconcileStatus(outage.id, credentialConfigured: true);

      expect(
        instanceService.findById(outage.id)!.status,
        equals(InstanceStatus.draft),
      );
    });

    test('a stale-revision failure is not treated as the current reason', () {
      final inst = instanceService.create(
        templateId: 'openai',
        displayName: 'OpenAI',
        authMethod: ProviderAuthMethod.apiKey,
        defaultModel: 'gpt-4o',
      );
      seedCache(
        inst.id,
        source: 'fallback',
        error: failureFor(
          ProviderFailureCategory.invalidCredential,
          statusCode: 401,
        ),
      );
      // The credential was replaced: the stored 401 describes the old one.
      instanceService.reconcileStatus(inst.id, credentialConfigured: true);
      final updated = repo.findById(inst.id)!.copyWith(credentialRevision: 2);
      repo.update(updated);

      instanceService.reconcileStatus(inst.id, credentialConfigured: true);

      expect(
        instanceService.findById(inst.id)!.status,
        equals(InstanceStatus.draft),
      );
    });
  });

  group('ProviderCredentialService — keep/replace/remove isolation', () {
    setUp(() async {
      secrets = SecureFileSecretStore(storePath: _tempStorePath());
    });
    tearDown(() async {
      await secrets.remove('a');
      await secrets.remove('b');
    });

    ProviderCredentialService credService() =>
        ProviderCredentialService(repo, secrets);

    test('keep does not change the secret or revision', () async {
      final a = instanceService.create(
        templateId: 'openai',
        displayName: 'OpenAI A',
        authMethod: ProviderAuthMethod.apiKey,
      );
      await credService().applyApiKeyEdit(
        a.id,
        action: CredentialAction.replace,
        newApiKey: 'sk-aaa',
      );
      final before = repo.findById(a.id)!;
      final beforeKey = secrets.read(a.id)!.apiKey;

      await credService().applyApiKeyEdit(a.id, action: CredentialAction.keep);

      expect(secrets.read(a.id)!.apiKey, equals(beforeKey));
      expect(
        repo.findById(a.id)!.credentialRevision,
        equals(before.credentialRevision),
      );
    });

    test('replace writes the new key and bumps credentialRevision', () async {
      final a = instanceService.create(
        templateId: 'openai',
        displayName: 'OpenAI A',
        authMethod: ProviderAuthMethod.apiKey,
      );
      await credService().applyApiKeyEdit(
        a.id,
        action: CredentialAction.replace,
        newApiKey: 'sk-aaa',
      );
      final rev1 = repo.findById(a.id)!.credentialRevision;

      await credService().applyApiKeyEdit(
        a.id,
        action: CredentialAction.replace,
        newApiKey: 'sk-aaa-new',
      );

      expect(secrets.read(a.id)!.apiKey, equals('sk-aaa-new'));
      expect(repo.findById(a.id)!.credentialRevision, equals(rev1 + 1));
    });

    test('replace prunes secrets for instances absent from metadata', () async {
      final active = instanceService.create(
        templateId: 'openai',
        displayName: 'OpenAI Active',
        authMethod: ProviderAuthMethod.apiKey,
      );
      const orphanId = 'deleted-instance';
      await secrets.write(
        orphanId,
        SecureFileSecretStore.apiKeyRecord(orphanId, 'sk-orphan'),
      );

      await credService().applyApiKeyEdit(
        active.id,
        action: CredentialAction.replace,
        newApiKey: 'sk-active',
      );

      expect(secrets.listIds(), equals([active.id]));
      expect(secrets.read(active.id)!.apiKey, equals('sk-active'));
      expect(secrets.read(orphanId), isNull);
    });

    test(
      'replace does not prune across an isolated state-home boundary',
      () async {
        final active = instanceService.create(
          templateId: 'openai',
          displayName: 'OpenAI Isolated',
          authMethod: ProviderAuthMethod.apiKey,
        );
        const orphanId = 'other-state-instance';
        await secrets.write(
          orphanId,
          SecureFileSecretStore.apiKeyRecord(orphanId, 'sk-other-state'),
        );
        setSanadHomeOverride('/sanad-home');
        setSanadStateHomeOverride('/isolated-state-home');
        try {
          await credService().applyApiKeyEdit(
            active.id,
            action: CredentialAction.replace,
            newApiKey: 'sk-active',
          );

          expect(secrets.read(orphanId), isNotNull);
        } finally {
          setSanadStateHomeOverride(null);
          setSanadHomeOverride(null);
        }
      },
    );

    test('replace with empty value is rejected', () async {
      final a = instanceService.create(
        templateId: 'openai',
        displayName: 'OpenAI A',
        authMethod: ProviderAuthMethod.apiKey,
      );
      expect(
        () => credService().applyApiKeyEdit(
          a.id,
          action: CredentialAction.replace,
          newApiKey: '   ',
        ),
        throwsArgumentError,
      );
    });

    test('remove deletes the secret and bumps revision', () async {
      final a = instanceService.create(
        templateId: 'openai',
        displayName: 'OpenAI A',
        authMethod: ProviderAuthMethod.apiKey,
      );
      await credService().applyApiKeyEdit(
        a.id,
        action: CredentialAction.replace,
        newApiKey: 'sk-aaa',
      );
      final rev1 = repo.findById(a.id)!.credentialRevision;

      await credService().applyApiKeyEdit(
        a.id,
        action: CredentialAction.remove,
      );

      expect(secrets.read(a.id), isNull);
      expect(repo.findById(a.id)!.credentialRevision, equals(rev1 + 1));
    });

    test('replace/remove on one instance never touches another', () async {
      final a = instanceService.create(
        templateId: 'openai',
        displayName: 'OpenAI A',
        authMethod: ProviderAuthMethod.apiKey,
      );
      final b = instanceService.create(
        templateId: 'openai',
        displayName: 'OpenAI B',
        authMethod: ProviderAuthMethod.apiKey,
      );
      await credService().applyApiKeyEdit(
        a.id,
        action: CredentialAction.replace,
        newApiKey: 'sk-aaa',
      );
      await credService().applyApiKeyEdit(
        b.id,
        action: CredentialAction.replace,
        newApiKey: 'sk-bbb',
      );
      final bRevBefore = repo.findById(b.id)!.credentialRevision;

      await credService().applyApiKeyEdit(
        a.id,
        action: CredentialAction.replace,
        newApiKey: 'sk-aaa-new',
      );

      expect(secrets.read(a.id)!.apiKey, equals('sk-aaa-new'));
      expect(secrets.read(b.id)!.apiKey, equals('sk-bbb'));
      expect(repo.findById(b.id)!.credentialRevision, equals(bRevBefore));
    });

    test('summary is masked and never returns the raw key', () async {
      final a = instanceService.create(
        templateId: 'openai',
        displayName: 'OpenAI A',
        authMethod: ProviderAuthMethod.apiKey,
      );
      await credService().applyApiKeyEdit(
        a.id,
        action: CredentialAction.replace,
        newApiKey: 'sk-1234567890abcdef',
      );
      final summary = credService().summary(a.id);
      expect(summary.maskedKeyHint, isNot(contains('1234567890abcdef')));
      expect(summary.configured, isTrue);
    });
  });

  group('Multi-account OAuth — two independent instances', () {
    setUp(() {
      _FakeClient._counter = 0;
      _FakeClient._tokenCounter = 0;
      secrets = SecureFileSecretStore(storePath: _tempStorePath());
    });
    tearDown(() async {
      // Remove any leaked secrets for instances created in these tests.
      for (final inst in repo.findAll()) {
        await secrets.remove(inst.id);
      }
    });

    test(
      'both reach approved; tokens stored independently by instance UUID',
      () async {
        final cred = ProviderCredentialService(repo, secrets);
        final svc = ProviderAuthSessionService(
          _legacyStore(),
          credService: cred,
          clientFactory: _FakeClient.successFactory(),
        );
        final i1 = instanceService.create(
          templateId: 'openai-codex',
          displayName: 'Codex Work',
          authMethod: ProviderAuthMethod.deviceCode,
        );
        final i2 = instanceService.create(
          templateId: 'openai-codex',
          displayName: 'Codex Personal',
          authMethod: ProviderAuthMethod.deviceCode,
        );

        final s1 = await svc.startForInstance(
          instanceId: i1.id,
          templateId: 'openai-codex',
          authMethod: ProviderAuthMethod.deviceCode,
        );
        final s2 = await svc.startForInstance(
          instanceId: i2.id,
          templateId: 'openai-codex',
          authMethod: ProviderAuthMethod.deviceCode,
        );
        final r1 = await svc.poll(s1.sessionId);
        final r2 = await svc.poll(s2.sessionId);

        expect(r1.status, equals(AuthSessionStatus.approved));
        expect(r2.status, equals(AuthSessionStatus.approved));

        final t1 = secrets.read(i1.id);
        final t2 = secrets.read(i2.id);
        expect(t1, isNotNull);
        expect(t2, isNotNull);
        expect(t1!.accessToken, isNot(equals(t2!.accessToken)));
        expect(t1.accountLabel, equals('user-1@example.com'));
        expect(t1.accountName, equals('User 1'));
        expect(t2.accountLabel, equals('user-2@example.com'));
        expect(t2.accountName, equals('User 2'));
        expect(repo.findById(i1.id)!.credentialRevision, greaterThan(0));
        expect(repo.findById(i2.id)!.credentialRevision, greaterThan(0));
      },
    );

    test('failure in one instance never mutates the other', () async {
      final cred = ProviderCredentialService(repo, secrets);
      final i1 = instanceService.create(
        templateId: 'openai-codex',
        displayName: 'Codex Work',
        authMethod: ProviderAuthMethod.deviceCode,
      );
      final i2 = instanceService.create(
        templateId: 'openai-codex',
        displayName: 'Codex Personal',
        authMethod: ProviderAuthMethod.deviceCode,
      );
      // Seed instance 2 with a successful token first.
      await cred.writeOAuthBundle(
        i2.id,
        SecretRecord(
          instanceId: i2.id,
          accessToken: 'pre-existing',
          authMethod: ProviderAuthMethod.deviceCode,
        ),
      );
      final before2 = repo.findById(i2.id)!.credentialRevision;

      final svc = ProviderAuthSessionService(
        _legacyStore(),
        credService: cred,
        clientFactory: _FakeClient.failureFactory(),
      );

      final s1 = await svc.startForInstance(
        instanceId: i1.id,
        templateId: 'openai-codex',
        authMethod: ProviderAuthMethod.deviceCode,
      );
      final r1 = await svc.poll(s1.sessionId);

      expect(r1.status, equals(AuthSessionStatus.error));
      expect(secrets.read(i1.id), isNull);
      // Instance 2 untouched.
      expect(secrets.read(i2.id)!.accessToken, equals('pre-existing'));
      expect(repo.findById(i2.id)!.credentialRevision, equals(before2));
    });

    test('api-key instance cannot start an OAuth flow', () async {
      final cred = ProviderCredentialService(repo, secrets);
      final svc = ProviderAuthSessionService(
        _legacyStore(),
        credService: cred,
        clientFactory: _FakeClient.successFactory(),
      );
      expect(
        () => svc.startForInstance(
          instanceId: 'inst-key',
          templateId: 'openai',
          authMethod: ProviderAuthMethod.apiKey,
        ),
        throwsStateError,
      );
    });

    test(
      'reconnect/disconnect operate only on the targeted instance',
      () async {
        final cred = ProviderCredentialService(repo, secrets);
        final svc = ProviderAuthSessionService(
          _legacyStore(),
          credService: cred,
          clientFactory: _FakeClient.successFactory(),
        );
        // Create two instances.
        instanceService.create(
          templateId: 'openai-codex',
          displayName: 'Codex 1',
          authMethod: ProviderAuthMethod.deviceCode,
        );
        final id1 = repo
            .findAll()
            .firstWhere((i) => i.templateId == 'openai-codex')
            .id;
        instanceService.create(
          templateId: 'openai-codex',
          displayName: 'Codex 2',
          authMethod: ProviderAuthMethod.deviceCode,
        );
        final id2 = repo
            .findAll()
            .firstWhere((i) => i.templateId == 'openai-codex' && i.id != id1)
            .id;

        final start = await svc.reconnectForInstance(
          instanceId: id1,
          templateId: 'openai-codex',
          authMethod: ProviderAuthMethod.deviceCode,
        );
        await svc.poll(start.sessionId);
        expect(secrets.read(id1), isNotNull);
        expect(secrets.read(id2), isNull);

        await svc.disconnectForInstance(id1);
        expect(secrets.read(id1), isNull);
      },
    );
  });

  group('delete cascade includes secret', () {
    setUp(() {
      secrets = SecureFileSecretStore(storePath: _tempStorePath());
    });
    tearDown(() async {
      await secrets.remove('del-1');
    });

    test('deleteInstance clears the secret too', () async {
      final cred = ProviderCredentialService(repo, secrets);
      final inst = instanceService.create(
        templateId: 'openai',
        displayName: 'OpenAI',
        authMethod: ProviderAuthMethod.apiKey,
      );
      await cred.applyApiKeyEdit(
        inst.id,
        action: CredentialAction.replace,
        newApiKey: 'sk-x',
      );
      expect(secrets.read(inst.id), isNotNull);

      await cred.deleteSecret(inst.id);
      instanceService.delete(inst.id);

      expect(secrets.read(inst.id), isNull);
      expect(instanceService.findById(inst.id), isNull);
    });
  });
  group('ProviderInstanceService — saved prefixed default', () {
    test('keeping an old prefixed decision default is accepted', () {
      final created = instanceService.create(
        templateId: 'opencode-go',
        displayName: 'Legacy Go',
        authMethod: ProviderAuthMethod.apiKey,
      );
      repo.db.execute(
        'UPDATE provider_instances SET default_model = ?, config_revision = 1, credential_revision = 1 WHERE id = ?',
        ['opencode-go/zen-decision', created.id],
      );
      repo.upsertModelCache(
        instanceId: created.id,
        cacheKey: 'models',
        models: const [
          {'value': 'opencode-go/zen-decision', 'type': 'decision'},
          {'value': 'embed-1', 'type': 'embedding'},
          {'value': 'gpt-4o'},
        ],
        fetchedAt: DateTime.utc(2026, 3, 1),
        source: 'live',
        configRevision: 1,
        credentialRevision: 1,
      );

      final unchanged = instanceService.updateMetadata(
        created.id,
        baseUrl: 'https://new.example/v1',
        defaultModel: 'opencode-go/zen-decision',
      );
      expect(unchanged.defaultModel, 'zen-decision');
      expect(unchanged.baseUrl, 'https://new.example/v1');

      // A real change to a cached non-chat model is still refused.
      expect(
        () =>
            instanceService.updateMetadata(created.id, defaultModel: 'embed-1'),
        throwsA(
          isA<ProviderAbilityException>().having(
            (e) => e.code,
            'code',
            'model_not_chat',
          ),
        ),
      );
      expect(repo.findById(created.id)!.defaultModel, 'zen-decision');
    });
  });

  group('stored connections keep their old addresses (card 1209)', () {
    // A stored connection's address, model, key and id never change when a
    // template address is corrected: template edits apply to new instances
    // only. This group fails if anything rewrites a stored address to the
    // new template default.
    test('stored opencode-go, kimi (.cn/.ai) and xai rows stay unchanged', () {
      const cases = [
        (
          templateId: 'opencode-go',
          name: 'Go stored',
          baseUrl: 'https://opencode.ai/zen/go/v1',
          model: 'kimi-k2.7-code',
        ),
        (
          templateId: 'kimi',
          name: 'Kimi CN stored',
          baseUrl: 'https://api.moonshot.cn/v1',
          model: 'moonshot-v1-8k',
        ),
        (
          templateId: 'kimi',
          name: 'Kimi AI stored',
          baseUrl: 'https://api.moonshot.ai/v1',
          model: 'moonshot-v1-32k',
        ),
        (
          templateId: 'xai',
          name: 'XAI stored',
          baseUrl: 'https://api.x.ai/v1',
          model: 'grok-2-1212',
        ),
      ];

      for (final c in cases) {
        final created = instanceService.create(
          templateId: c.templateId,
          displayName: c.name,
          authMethod: ProviderAuthMethod.apiKey,
          baseUrl: c.baseUrl,
          defaultModel: c.model,
        );

        final stored = repo.findById(created.id)!;
        expect(stored.id, created.id, reason: c.name);
        expect(stored.baseUrl, c.baseUrl, reason: c.name);
        expect(
          stored.defaultModel,
          ProviderModelId.normalize(
            templateId: c.templateId,
            protocol: stored.protocol,
            rawModelId: c.model,
          ),
          reason: c.name,
        );
        // The corrected template still recognizes the stored address.
        expect(
          stored.template!.baseUrlMatches(stored.baseUrl),
          isTrue,
          reason: c.name,
        );
        expect(stored.effectiveBaseUrl, c.baseUrl, reason: c.name);
      }
    });

    test('new instances receive the corrected template address', () {
      final go = instanceService.create(
        templateId: 'opencode-go',
        displayName: 'Go new',
        authMethod: ProviderAuthMethod.apiKey,
      );
      expect(go.baseUrl, 'https://opencode.ai/inference/go/openai/v1');

      final llama = instanceService.create(
        templateId: 'llama-cpp',
        displayName: 'Llama new',
        authMethod: ProviderAuthMethod.apiKey,
      );
      expect(llama.baseUrl, 'http://localhost:9931/v1');
      // No fixed model: creation works with an empty default.
      expect(llama.defaultModel, isNull);
    });
  });
}

// ── Test helpers ─────────────────────────────────────────────────────────

/// A unique temp path for the secret store per test process.
String _tempStorePath() =>
    '/tmp/sanad-secret-store-test-${DateTime.now().microsecondsSinceEpoch}-${const Uuid().v4()}.json';

/// A throwaway legacy provider credential store so the legacy path is wired
/// (never used by the instance-keyed tests, but the constructor requires it).
ProviderCredentialStore _legacyStore() =>
    ProviderCredentialStore(storePath: _tempStorePath());

/// A fake http client that returns canned device-auth + token responses keyed
/// by the requested device_auth_id, so two parallel flows get distinct tokens.
class _FakeClient extends http.BaseClient {
  final bool _succeed;
  // Shared across concurrent clients so parallel flows get distinct tokens.
  static int _counter = 0;
  static int _tokenCounter = 0;

  _FakeClient(this._succeed);

  static http.Client Function() successFactory() =>
      () => _FakeClient(true);
  static http.Client Function() failureFactory() =>
      () => _FakeClient(false);

  static String _jwt(Map<String, dynamic> claims) {
    final header = base64Url
        .encode(utf8.encode(jsonEncode({'alg': 'none', 'typ': 'JWT'})))
        .replaceAll('=', '');
    final payload = base64Url
        .encode(utf8.encode(jsonEncode(claims)))
        .replaceAll('=', '');
    return '$header.$payload.test-signature';
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final uri = request.url.toString();
    if (uri.endsWith('/usercode')) {
      final id = 'device_auth_${++_counter}';
      final body = jsonEncode({
        'user_code': 'UC-$id',
        'device_auth_id': id,
        'interval': 5,
      });
      return _resp(body, 200);
    }
    if (uri.endsWith('/token') && uri.contains('deviceauth')) {
      // The poll body isn't parsed here; just approve immediately.
      final body = jsonEncode({
        'authorization_code': 'code-$_counter',
        'code_verifier': 'ver-$_counter',
      });
      return _resp(body, 200);
    }
    if (uri.endsWith('oauth/token')) {
      if (!_succeed) {
        return _resp('{"error":"denied"}', 400);
      }
      final n = ++_tokenCounter;
      final body = jsonEncode({
        'access_token': 'access-for-$n',
        'refresh_token': 'refresh-$n',
        'id_token': _jwt({'email': 'user-$n@example.com', 'name': 'User $n'}),
        'token_type': 'Bearer',
        'expires_in': 3600,
        'scope': 'openid',
      });
      return _resp(body, 200);
    }
    return _resp('not found', 404);
  }

  http.StreamedResponse _resp(String body, int status) {
    final bytes = utf8.encode(body);
    return http.StreamedResponse(
      Stream<List<int>>.value(bytes),
      status,
      contentLength: bytes.length,
    );
  }
}
