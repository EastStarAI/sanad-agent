import 'package:get_it/get_it.dart';
import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_verifier.dart';
import 'package:sanad_agent/core/provider_runtime/provider_model_cache_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_thinking/provider_thinking_di.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/provider_credential_command_handler.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
import 'package:test/test.dart';

import '../../../../support/isolated_sanad_test_home.dart';
import '../../../../support/memory_agent_secret_store.dart';
import '../../../../support/memory_provider_secret_store.dart';

class _TestAuthManager extends AuthManager {
  _TestAuthManager() : super(secretStore: MemoryAgentSecretStore());

  @override
  String? get hardwareId => 'device-characterization';
}

class _FakeVerifier extends ProviderInstanceVerifier {
  _FakeVerifier({
    required super.cache,
    required super.repository,
    required super.instances,
    required super.credentials,
  });

  @override
  Future<InstanceVerification> verify(
    String instanceId, {
    bool probe = true,
  }) async => const InstanceVerification(
    success: true,
    modelsCount: 3,
    probeState: ProbeState.passed,
    model: 'fixture-model',
  );
}

void main() {
  useIsolatedSanadTestHome();
  setUp(() {
    if (!GetIt.instance.isRegistered<AuthManager>()) {
      GetIt.instance.registerSingleton<AuthManager>(_TestAuthManager());
    }
  });

  test('test result carries no instance projection', () async {
    final repo = ProviderInstanceRepository.inMemory();
    repo.createInstance(
      ProviderInstance(
        id: 'inst-test',
        templateId: 'openai',
        displayName: 'OpenAI',
        protocol: ProviderProtocol.openaiCompatible,
        authMethod: ProviderAuthMethod.apiKey,
        defaultModel: 'gpt-4o',
        status: InstanceStatus.ready,
        isDefault: true,
        configRevision: 1,
        credentialRevision: 1,
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      ),
    );
    final instances = ProviderInstanceService(repo);
    final credentials = ProviderCredentialService(
      repo,
      MemoryProviderSecretStore(),
    );
    final verifier = _FakeVerifier(
      cache: ProviderModelCacheService(
        repo,
        AgentRuntimeService(Config(), repo),
        buildDefaultThinkingCapabilityAssembler(),
      ),
      repository: repo,
      instances: instances,
      credentials: credentials,
    );
    final handler = ProviderCredentialCommandHandler(
      credentials: credentials,
      instances: instances,
      verifier: verifier,
      bridge: SanadProtocolBridge(),
      invalidateRuntimeCache: () {},
    );

    final envelope = await handler.buildTestEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.providerInstanceTest,
        payload: {'request_id': 'req-1', 'provider_instance_id': 'inst-test'},
      ),
    );
    final payload = Map<String, dynamic>.from(envelope['payload'] as Map);

    expect(payload['success'], isTrue);
    expect(payload.containsKey('instance'), isFalse);
    final encoded = envelope.toString();
    expect(encoded, isNot(contains('owner@example.com')));
    expect(encoded, isNot(contains('Fixture Owner')));
    expect(encoded, isNot(contains('sk-f****0001')));
  });
}
