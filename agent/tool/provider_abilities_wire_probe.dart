/// Emits the real Agent ability wire output for the joint Client test.
///
/// The Client's joint test runs this script with its own Dart SDK and decodes
/// stdout with the real Client DTOs, so neither side is a checked-in fixture.
/// Run it by hand with: `cd agent && fvm dart run tool/provider_abilities_wire_probe.dart`
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:get_it/get_it.dart';
import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/auth/agent_secret_store_contract.dart';
import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/provider_runtime/env_file_service.dart';
import 'package:sanad_agent/core/provider_runtime/model_options_service.dart';
import 'package:sanad_agent/core/provider_runtime/model_selection_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_auth_session_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_catalog_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_resolver.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_store.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_model_cache_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_readiness_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_state_service.dart';
import 'package:sanad_agent/core/provider_runtime/recent_model_selection_service.dart';
import 'package:sanad_agent/core/provider_runtime/secure_file_secret_store.dart';
import 'package:sanad_agent/core/provider_thinking/provider_thinking_di.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/provider_command_handler.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';

/// The probe stores no device credential; the bridge only reads the identity.
class _ProbeAgentSecretStore implements AgentSecretStore {
  @override
  Future<String?> read(String key) async => null;

  @override
  Future<void> write(String key, String value) async {}

  @override
  Future<void> delete(String key) async {}
}

Map<String, dynamic> _payloadOf(Map<String, dynamic> envelope) =>
    Map<String, dynamic>.from(envelope['payload'] as Map);

void main() async {
  AgentStateDatabase.ensureSqliteOverride();
  final root = Directory.systemTemp.createTempSync('provider-ability-probe-');
  try {
    // The protocol bridge stamps the hardware identity from AuthManager.
    GetIt.instance.registerSingleton<AuthManager>(
      AuthManager(authFileLock: null, secretStore: _ProbeAgentSecretStore()),
    );
    final state = AgentStateDatabase.inMemory();
    final repo = ProviderInstanceRepository(state);
    final secrets = SecureFileSecretStore(
      storePath: p.join(root.path, 'providers.json'),
    );
    final credStore = ProviderCredentialStore(
      storePath: p.join(root.path, 'provider_auth.json'),
    );
    final env = EnvFileService(envPath: p.join(root.path, '.env'));
    File(env.envPath).writeAsStringSync('LLM_MODEL=kimi-k2.7-code\n');
    // Pin the search provider so the joint assertion never depends on the
    // developer machine's .env; the projection still sends no key.
    final config = Config(environment: const {'WEB_SEARCH_PROVIDER': 'ddg'});
    final instances = ProviderInstanceService(repo);
    final credentials = ProviderCredentialService(repo, secrets);
    final authSession = ProviderAuthSessionService(
      credStore,
      credService: credentials,
      instanceService: instances,
    );
    final cache = ProviderModelCacheService(
      repo,
      AgentRuntimeService(config, repo),
      buildDefaultThinkingCapabilityAssembler(),
    );
    final handler = ProviderCommandHandler(
      catalog: ProviderCatalogService(),
      instanceService: instances,
      credentialService: credentials,
      authSession: authSession,
      cacheService: cache,
      repository: repo,
      recentService: RecentModelSelectionService(repo),
      modelOptions: ModelOptionsService(
        env,
        ProviderCredentialResolver(env, credStore),
      ),
      modelSelection: ModelSelectionService(env),
      readiness: ProviderReadinessService(repo, secrets),
      state: ProviderStateService(env, credStore),
      config: config,
      bridge: SanadProtocolBridge(),
    );

    final templates = _payloadOf(
      await handler.buildTemplatesListEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.providerTemplatesList,
          payload: {'request_id': 'probe-templates'},
        ),
      ),
    )['templates'];

    final created = instances.create(
      templateId: 'opencode-go',
      displayName: 'OpenCode Go',
      authMethod: ProviderAuthMethod.apiKey,
      defaultModel: 'kimi-k2.7-code',
      makeDefault: true,
    );

    Future<Map<String, dynamic>> listPayload({
      bool includePage = false,
    }) async => _payloadOf(
      await handler.buildInstancesListEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.providerInstancesList,
          payload: {
            'request_id': 'probe-instances',
            if (includePage) kProviderInstancesListIncludePageField: true,
          },
        ),
      ),
    );

    final legacyOnList = await listPayload();
    final onList = await listPayload(includePage: true);
    final onProjection = (onList['instances'] as List)
        .cast<Map>()
        .single
        .cast<String, dynamic>();
    final pageOn = onList['page'];

    final offEnvelope = await handler.buildAbilitySetEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.providerAbilitySet,
        payload: {
          'request_id': 'probe-off',
          'provider_instance_id': created.id,
          'ability': 'chat',
          'enabled': false,
        },
      ),
    );
    final offResult = _payloadOf(offEnvelope);
    final offList = await listPayload(includePage: true);
    final offProjection = (offList['instances'] as List)
        .cast<Map>()
        .single
        .cast<String, dynamic>();
    final pageOff = offList['page'];

    // The pre-746a Agent answer is the same projection without the additive
    // ability key; this is exactly what an older Agent sends a newer Client.
    final legacyProjection = Map<String, dynamic>.from(offProjection)
      ..remove('abilities');

    final snapshot = _payloadOf(
      await handler.buildModelSnapshotEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.modelSnapshot,
          payload: {'request_id': 'probe-snapshot'},
        ),
      ),
    );

    // Plan 746c: the real commands accept per-ability state on create/update
    // and refuse an unexecutable declaration before writing anything.
    final createAbilities = _payloadOf(
      await handler.buildInstanceCreateEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.providerInstanceCreate,
          payload: {
            'request_id': 'probe-create-abilities',
            'template_id': 'groq',
            'display_name': 'Groq Probe',
            'auth_method': 'api_key',
            'abilities': [
              {'ability': 'chat', 'enabled': true},
            ],
          },
        ),
      ),
    );
    final createAbilitiesId =
        (createAbilities['instance'] as Map)['id'] as String;
    final updateAbilities = _payloadOf(
      await handler.buildInstanceUpdateEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.providerInstanceUpdate,
          payload: {
            'request_id': 'probe-update-abilities',
            'provider_instance_id': createAbilitiesId,
            'abilities': [
              {'ability': 'chat', 'enabled': false},
            ],
          },
        ),
      ),
    );
    final createUnexecutable = _payloadOf(
      await handler.buildInstanceCreateEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.providerInstanceCreate,
          payload: {
            'request_id': 'probe-create-unexecutable',
            'template_id': 'groq',
            'display_name': 'Groq Refused',
            'auth_method': 'api_key',
            'abilities': [
              {'ability': 'transcription', 'enabled': true},
            ],
          },
        ),
      ),
    );
    final olderClientCreate = _payloadOf(
      await handler.buildInstanceCreateEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.providerInstanceCreate,
          payload: {
            'request_id': 'probe-create-older-client',
            'template_id': 'openai',
            'display_name': 'OpenAI Legacy Probe',
            'auth_method': 'api_key',
          },
        ),
      ),
    );

    stdout.write(
      jsonEncode({
        'templates': templates,
        'create_with_abilities': createAbilities['instance'],
        'update_with_abilities': updateAbilities['instance'],
        'create_unexecutable_error_code': createUnexecutable['error_code'],
        'older_client_create': olderClientCreate['instance'],
        'instance_chat_on': onProjection,
        'instance_chat_off': offProjection,
        'legacy_instance_without_abilities': legacyProjection,
        'page_on': pageOn,
        'page_off': pageOff,
        'legacy_instances_list_without_page': legacyOnList,
        'snapshot_after_chat_off': {
          'default_instance_id': snapshot['default_instance_id'],
          'instances': snapshot['instances'],
        },
        'ability_set_result': {
          'event': offEnvelope['event'],
          'ability': offResult['ability'],
          'enabled': offResult['enabled'],
          'chat_unassigned': offResult['chat_unassigned'],
        },
      }),
    );
  } finally {
    if (root.existsSync()) root.deleteSync(recursive: true);
  }
}
