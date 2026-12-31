// Issue 339: `provider.instance.test` proves the credential with a live
// discovery. The optional generation probe adds route proof for the *selected*
// model and must never reject a valid credential, so its failures are warnings
// unless they are an outright credential rejection.
//
// Fakes only: no test reaches a real provider endpoint.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:logging/logging.dart';
import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/models/agent_response.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/provider_runtime/provider_abilities.dart';
import 'package:sanad_agent/core/provider_runtime/provider_ability_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_discovery_error.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_discovery_projection.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_verifier.dart';
import 'package:sanad_agent/core/provider_runtime/provider_model_cache_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_thinking/provider_thinking_di.dart';
import 'package:sanad_agent/engine/adapters/base_openai_adapter.dart';
import 'package:sanad_agent/engine/adapters/codex_responses_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/provider_profile.dart';
import 'package:sanad_agent/engine/adapters/llm_http_exception.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:test/test.dart';

import '../../support/memory_provider_secret_store.dart';

const _secret = 'sk-verifier-credential-000123456789';

/// Adapter whose discovery and generation outcomes are scripted per test.
class _ScriptedAdapter implements LLMAdapter {
  _ScriptedAdapter({
    this.models = const ['gpt-4o'],
    this.generationError,
    this.discoveryError,
    this.generationDelay,
    this.hang = false,
  });

  final List<String> models;
  final Object? generationError;
  final Object? discoveryError;
  final Duration? generationDelay;
  final bool hang;
  int generationCalls = 0;
  String? lastGenerationModel;
  LLMRequestOptions? lastGenerationOptions;

  @override
  Future<List<ModelOption>> getAvailableModels() async {
    if (discoveryError != null) throw discoveryError!;
    return models.map((m) => ModelOption(value: m, label: m)).toList();
  }

  @override
  Future<AgentResponse> generateResponse(
    List<dynamic> history, {
    List<dynamic>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async {
    generationCalls++;
    lastGenerationModel = modelOverride;
    lastGenerationOptions = options;
    if (hang) await Completer<AgentResponse>().future;
    if (generationDelay != null) await Future<void>.delayed(generationDelay!);
    if (generationError != null) throw generationError!;
    return AgentResponse(
      message: Message(role: MessageRole.assistant, content: 'OK'),
      model: modelOverride,
    );
  }

  @override
  Stream<AgentResponse> generateStream(
    List<dynamic> history, {
    List<dynamic>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) => throw UnimplementedError();

  @override
  Future<int> getContextLimit([String? modelOverride]) async => 4096;
}

class _FakeRuntime extends AgentRuntimeService {
  _FakeRuntime(super.config, super.repo, this.adapter);

  final LLMAdapter adapter;

  @override
  LLMAdapter adapterFor(RouteSignature signature) => adapter;
}

/// Builds an HTTP response carrying the provider's rejection body and the
/// credential-bearing header the transport keeps.
http.Response _response(int status, String body) => http.Response(
  body,
  status,
  headers: {'x-api-key': _secret},
);

LlmHttpException _http(int status, [String body = '']) =>
    LlmHttpException.fromResponse(
      _response(status, body),
      operation: 'chat',
    );

void main() {
  late AgentStateDatabase state;
  late ProviderInstanceRepository repo;
  late ProviderInstanceService instances;
  late ProviderCredentialService credentials;
  late MemoryProviderSecretStore secrets;
  late _ScriptedAdapter adapter;
  late Config config;

  setUp(() {
    state = AgentStateDatabase.inMemory();
    repo = ProviderInstanceRepository.fromDatabase(state.db);
    instances = ProviderInstanceService(repo);
    secrets = MemoryProviderSecretStore();
    credentials = ProviderCredentialService(repo, secrets);
    adapter = _ScriptedAdapter();
    config = Config(environment: {'OPENAI_API_KEY': _secret});
  });

  tearDown(() {
    state.dispose();
  });

  ProviderInstanceVerifier buildVerifier({
    Duration probeTimeout = const Duration(milliseconds: 200),
    Duration localProbeTimeout = const Duration(seconds: 1),
    bool probeEnabled = true,
    bool withRuntime = true,
    LLMAdapter? wireAdapter,
    http.Client? httpClient,
  }) {
    final runtime = _FakeRuntime(config, repo, wireAdapter ?? adapter);
    return ProviderInstanceVerifier(
      cache: ProviderModelCacheService(
        repo,
        runtime,
        buildDefaultThinkingCapabilityAssembler(),
      ),
      repository: repo,
      instances: instances,
      credentials: credentials,
      runtime: withRuntime ? runtime : null,
      probeEnabled: probeEnabled,
      probeTimeout: probeTimeout,
      localProbeTimeout: localProbeTimeout,
      httpClient: httpClient,
    );
  }

  ProviderInstance createInstance({
    String templateId = 'custom',
    String? baseUrl = 'https://gateway.example/v1',
    String? defaultModel = 'gpt-4o',
  }) {
    final instance = ProviderInstance(
      id: 'inst-verify',
      templateId: templateId,
      displayName: 'Verify Me',
      protocol: ProviderProtocol.openaiCompatible,
      authMethod: ProviderAuthMethod.apiKey,
      baseUrl: baseUrl,
      defaultModel: defaultModel,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    repo.createInstance(instance);
    return instance;
  }

  Future<void> storeCredential() =>
      credentials.applyApiKeyEdit('inst-verify', action: 'replace', newApiKey: _secret);

  String status() => repo.findById('inst-verify')!.status;

  group('setup gate is discovery-only', () {
    test('a valid key whose first model is not a chat model passes setup', () async {
      // OpenAI-style catalogs list embeddings, audio and TTS entries first.
      adapter = _ScriptedAdapter(
        models: const [
          'text-embedding-3-large',
          'whisper-1',
          'gpt-4o',
        ],
      );
      createInstance(defaultModel: null);
      await storeCredential();

      final result = await buildVerifier().verify('inst-verify', probe: false);

      expect(result.success, isTrue);
      expect(result.modelsCount, 3);
      expect(result.probeState, ProbeState.notRun);
      expect(result.failure, isNull);
      expect(result.warning, isNull);
      // No generation request was ever made.
      expect(adapter.generationCalls, 0);
      // A confirmed credential without a model is not usable yet.
      expect(status(), InstanceStatus.draft);
    });

    test('setup never probes even when a model is selected', () async {
      createInstance();
      await storeCredential();

      final result = await buildVerifier().verify('inst-verify', probe: false);

      expect(result.success, isTrue);
      expect(result.probeState, ProbeState.notRun);
      expect(adapter.generationCalls, 0);
      expect(result.toMap()['probe_state'], ProbeState.notRun);
    });

    test('a definitive discovery failure blocks setup', () async {
      adapter = _ScriptedAdapter(
        discoveryError: _http(401, '{"error":{"message":"bad key $_secret"}}'),
      );
      createInstance();
      await storeCredential();

      final result = await buildVerifier().verify('inst-verify', probe: false);

      expect(result.success, isFalse);
      expect(result.failure!.kind, ProviderFailureCategory.invalidCredential);
      expect(result.failure!.isDefinitive, isTrue);
      expect(result.toMap()['failure'], containsPair('definitive', true));
      expect(adapter.generationCalls, 0);
      expect(status(), InstanceStatus.needsAuth);
    });

    test('a transient discovery failure does not block setup', () async {
      adapter = _ScriptedAdapter(discoveryError: _http(503));
      createInstance();
      await storeCredential();

      final result = await buildVerifier().verify('inst-verify', probe: false);

      // The setup gate sees a failure, but it is not definitive: the client
      // keeps going instead of rejecting a possibly valid credential.
      expect(result.success, isFalse);
      expect(result.failure!.isDefinitive, isFalse);
      // A non-definitive failure never moves the status (owner decision:
      // READY + warning, never a demotion it cannot justify).
      expect(status(), InstanceStatus.draft);
    });
  });

  group('generation probe', () {
    test('ChatGPT probe omits its optional bound and reports the actual endpoint', () async {
      const base = 'https://chatgpt.com/backend-api/codex';
      createInstance(templateId: 'openai-codex', baseUrl: base);
      await storeCredential();
      late http.Request dispatched;
      final wire = CodexResponsesAdapter(
        config, const ProviderProfile(name: 'openai-codex'),
        baseUrlOverride: base, apiKeyOverride: _secret,
        client: MockClient((request) async {
          if (request.method == 'GET') {
            return http.Response('{"models":[{"slug":"gpt-4o"}]}', 200);
          }
          dispatched = request;
          return http.Response('{"error":"account limit"}', 429);
        }),
      );
      final result = await buildVerifier(wireAdapter: wire).verify('inst-verify');
      expect(dispatched.url.path, '/backend-api/codex/responses');
      expect(jsonDecode(dispatched.body), isNot(contains('max_output_tokens')));
      expect(result.warning!.kind, ProbeWarning.rateLimited);
      expect(result.warning!.cause.endpoint, '$base/responses');
    });

    test('OpenCode Go probe supplies one-shot affinity to the selected route', () async {
      const base = 'https://opencode.ai/zen/go/v1';
      const model = 'deepseek-v4.1-flash';
      createInstance(templateId: 'opencode-go', baseUrl: base, defaultModel: model);
      await storeCredential();
      final affinities = <String>[];
      final wire = BaseOpenAIAdapter(
        config, const ProviderProfile(name: 'opencode-go'),
        baseUrlOverride: base, apiKeyOverride: _secret,
        client: MockClient((request) async {
          if (request.method == 'GET') {
            return http.Response('{"data":[{"id":"$model"}]}', 200);
          }
          expect(request.url.path, '/zen/go/v1/chat/completions');
          final body = jsonDecode(request.body) as Map;
          expect(body['model'], model);
          expect(body, isNot(contains('max_completion_tokens')));
          final affinity = request.headers['x-opencode-session'];
          if (affinity == null) return http.Response('MissingSessionID', 400);
          affinities.add(affinity);
          return http.Response('{"model":"$model","choices":[{"message":{"role":"assistant","content":"OK"},"finish_reason":"stop"}]}', 200);
        }),
      );
      final verifier = buildVerifier(wireAdapter: wire);
      expect((await verifier.verify('inst-verify')).probeState, ProbeState.passed);
      expect((await verifier.verify('inst-verify')).probeState, ProbeState.passed);
      expect(affinities, everyElement(startsWith('probe-')));
      expect(affinities.toSet(), hasLength(2));
    });

    test('changing the default removes the previous model warning, not the catalog', () async {
      adapter = _ScriptedAdapter(generationError: _http(400));
      createInstance();
      await storeCredential();
      final result = await buildVerifier().verify('inst-verify');
      expect(result.warning, isNotNull);
      final changed = instances.updateMetadata('inst-verify', defaultModel: 'gpt-4o-mini');
      final projection = ProviderDiscoveryProjection.of(repo, changed);
      expect(projection.error, isNull);
      expect(projection.verified, isTrue);
    });
    test('a working credential passes discovery and the probe', () async {
      createInstance();
      await storeCredential();

      final result = await buildVerifier().verify('inst-verify');

      expect(result.success, isTrue);
      expect(result.modelsCount, 1);
      expect(result.model, 'gpt-4o');
      expect(result.probeState, ProbeState.passed);
      expect(result.failure, isNull);
      expect(result.warning, isNull);
      expect(result.probeLatency, isNotNull);
      expect(adapter.generationCalls, 1);
      expect(adapter.lastGenerationModel, 'gpt-4o');
      expect(status(), InstanceStatus.ready);

      final payload = result.toMap();
      expect(payload['success'], isTrue);
      expect(payload['models_count'], 1);
      expect(payload['probe_state'], ProbeState.passed);
      expect(payload['latency_ms'], isA<int>());
      expect(payload.containsKey('failure'), isFalse);
      expect(payload.containsKey('warning'), isFalse);
    });

    test('chat off skips the chat probe and keeps the connection ready', () async {
      createInstance();
      await storeCredential();
      ProviderAbilityService(repo).setAbilityEnabled(
        instance: repo.findById('inst-verify')!,
        ability: ProviderAbility.chat,
        enabled: false,
      );

      final result = await buildVerifier().verify('inst-verify');

      expect(result.success, isTrue);
      expect(result.modelsCount, 1);
      expect(result.probeState, ProbeState.skipped);
      expect(result.failure, isNull);
      expect(result.warning, isNull);
      expect(adapter.generationCalls, 0);
      expect(status(), InstanceStatus.ready);
      expect(repo.readModelCache('inst-verify', 'models')?['source'], 'live');
    });

    test('no selected model skips the probe and reports the partial state', () async {
      createInstance(defaultModel: null);
      await storeCredential();

      final result = await buildVerifier().verify('inst-verify');

      expect(result.success, isTrue);
      expect(result.modelsCount, 1);
      expect(result.probeState, ProbeState.skipped);
      expect(result.model, isNull);
      expect(result.probeLatency, isNull);
      expect(result.failure, isNull);
      expect(result.warning, isNull);
      expect(adapter.generationCalls, 0);
      // A confirmed credential without a model is not usable yet.
      expect(status(), InstanceStatus.draft);
      expect(result.toMap()['probe_state'], ProbeState.skipped);
    });

    test('the probe uses only the selected model, never a list entry', () async {
      adapter = _ScriptedAdapter(
        models: const ['text-embedding-3-large', 'gpt-4o', 'gpt-4o-mini'],
      );
      createInstance(defaultModel: 'gpt-4o-mini');
      await storeCredential();

      final result = await buildVerifier().verify('inst-verify');

      expect(result.probeState, ProbeState.passed);
      expect(adapter.lastGenerationModel, 'gpt-4o-mini');
    });

    test('a probe 403 is a warning and keeps the status', () async {
      // Discovery accepted the key; the account may just not run this model.
      adapter = _ScriptedAdapter(generationError: _http(403, 'forbidden'));
      createInstance();
      await storeCredential();
      instances.markReady('inst-verify');

      final result = await buildVerifier().verify('inst-verify');

      expect(result.success, isTrue);
      expect(result.probeState, ProbeState.warning);
      expect(result.failure, isNull);
      expect(result.warning!.kind, ProbeWarning.forbidden);
      expect(result.warning!.cause.isDefinitive, isFalse);
      expect(status(), InstanceStatus.ready);
      // The warning is durable: it survives a reload of the instance row.
      final row = repo.readModelCache('inst-verify', 'models')!;
      expect(row['last_error'], contains('Access denied (HTTP 403)'));
      final restored = ProviderDiscoveryError.tryRestore(
        detailJson: row['last_error_detail'],
        legacyText: row['last_error'],
      );
      expect(restored!.isDefinitive, isFalse);
      expect(restored.kind, ProviderFailureCategory.forbidden);
    });

    test('a probe 401 persists its cause so the demotion survives a restart', () async {
      adapter = _ScriptedAdapter(
        generationError: _http(401, '{"error":{"message":"revoked $_secret"}}'),
      );
      createInstance();
      await storeCredential();
      instances.markReady('inst-verify');

      final result = await buildVerifier().verify('inst-verify');

      expect(result.success, isFalse);
      expect(status(), InstanceStatus.needsAuth);
      // Durable cause, readable exactly as the card reads it after a restart.
      final row = repo.readModelCache('inst-verify', 'models')!;
      expect(row['last_error'], contains('Invalid credential (HTTP 401)'));
      final projected = ProviderDiscoveryProjection.of(repo, repo.findById('inst-verify')!);
      expect(projected.error!.kind, ProviderFailureCategory.invalidCredential);
      expect(projected.error!.isDefinitive, isTrue);
      expect(projected.error!.summary.contains(_secret), isFalse);
    });

    test('a probe 401 is definitive and marks needs_auth', () async {
      adapter = _ScriptedAdapter(
        generationError: _http(401, '{"error":{"message":"bad key $_secret"}}'),
      );
      createInstance();
      await storeCredential();

      final result = await buildVerifier().verify('inst-verify');

      expect(result.success, isFalse);
      expect(result.modelsCount, 1);
      expect(result.model, 'gpt-4o');
      expect(result.probeState, ProbeState.failed);
      expect(result.failure!.kind, ProviderFailureCategory.invalidCredential);
      // There is no request target on this fake error; do not invent one.
      expect(result.failure!.endpoint, isNull);
      expect(adapter.generationCalls, 1);
      expect(status(), InstanceStatus.needsAuth);
    });

    test('a probe 400 is a warning and leaves the status alone', () async {
      adapter = _ScriptedAdapter(generationError: _http(400));
      createInstance();
      await storeCredential();
      // The credential already proved itself: the instance is ready.
      instances.markReady('inst-verify');

      final result = await buildVerifier().verify('inst-verify');

      expect(result.success, isTrue);
      expect(result.probeState, ProbeState.warning);
      expect(result.failure, isNull);
      expect(result.warning!.kind, ProbeWarning.modelRejected);
      expect(result.warning!.model, 'gpt-4o');
      expect(result.warning!.cause.statusCode, 400);
      expect(status(), InstanceStatus.ready);
      expect(result.toMap()['warning'], containsPair('kind', 'model_rejected'));
    });

    test('a probe 404 keeps the instance ready', () async {
      adapter = _ScriptedAdapter(generationError: _http(404));
      createInstance();
      await storeCredential();
      instances.markReady('inst-verify');

      final result = await buildVerifier().verify('inst-verify');

      expect(result.probeState, ProbeState.warning);
      expect(result.warning!.kind, ProbeWarning.modelRejected);
      expect(status(), InstanceStatus.ready);
    });

    test('a probe 429 is a rate-limit warning', () async {
      adapter = _ScriptedAdapter(generationError: _http(429));
      createInstance();
      await storeCredential();
      instances.markReady('inst-verify');

      final result = await buildVerifier().verify('inst-verify');

      expect(result.probeState, ProbeState.warning);
      expect(result.warning!.kind, ProbeWarning.rateLimited);
      expect(status(), InstanceStatus.ready);
    });

    test('a probe 5xx is a warning, never needs_auth', () async {
      adapter = _ScriptedAdapter(generationError: _http(503));
      createInstance();
      await storeCredential();
      instances.markReady('inst-verify');

      final result = await buildVerifier().verify('inst-verify');

      expect(result.probeState, ProbeState.warning);
      expect(result.warning!.kind, ProbeWarning.unknown);
      expect(status(), InstanceStatus.ready);
    });

    test('a probe timeout is a warning and keeps readiness', () async {
      adapter = _ScriptedAdapter(hang: true);
      createInstance();
      await storeCredential();
      instances.markReady('inst-verify');

      final result = await buildVerifier(
        probeTimeout: const Duration(milliseconds: 30),
      ).verify('inst-verify');

      expect(result.success, isTrue);
      expect(result.probeState, ProbeState.warning);
      expect(result.warning!.kind, ProbeWarning.timeout);
      expect(status(), InstanceStatus.ready);
    });

    test('a probe network failure is a warning', () async {
      adapter = _ScriptedAdapter(
        generationError: const SocketException('Network unreachable'),
      );
      createInstance();
      await storeCredential();

      final result = await buildVerifier().verify('inst-verify');

      expect(result.probeState, ProbeState.warning);
      expect(result.warning!.kind, ProbeWarning.network);
    });

    test('the probe passes its output bound through the adapter options', () async {
      createInstance(templateId: 'openai');
      await storeCredential();

      await buildVerifier().verify('inst-verify');

      // Adapters translate the bound onto their own wire field; the verifier
      // never writes a wire parameter itself.
      expect(adapter.lastGenerationOptions?.maxOutputTokens, 8);
      expect(adapter.lastGenerationOptions?.connectionProbe, isTrue);
      expect(
        adapter.lastGenerationOptions?.timeout,
        const Duration(milliseconds: 200),
      );
    });

    test('an unavailable runtime verifies discovery only', () async {
      createInstance();
      await storeCredential();

      final result = await buildVerifier(withRuntime: false).verify('inst-verify');

      expect(result.success, isTrue);
      expect(result.probeState, ProbeState.notRun);
      expect(result.probeLatency, isNull);
      expect(adapter.generationCalls, 0);
      expect(status(), InstanceStatus.ready);
    });

    test('an empty model list fails without probing', () async {
      adapter = _ScriptedAdapter(models: const []);
      createInstance(defaultModel: null);

      final result = await buildVerifier().verify('inst-verify');

      expect(result.success, isFalse);
      expect(result.failure!.kind, ProviderFailureCategory.noModels);
      expect(adapter.generationCalls, 0);
    });
  });

  group('local engine probe budget', () {
    test('a slow local model passes inside the local budget', () async {
      adapter = _ScriptedAdapter(generationDelay: const Duration(milliseconds: 80));
      // `ollama` is a local template (optional API key) that may cold-load.
      createInstance(templateId: 'ollama', baseUrl: 'http://localhost:11434/v1');
      await storeCredential();

      final result = await buildVerifier(
        probeTimeout: const Duration(milliseconds: 20),
        localProbeTimeout: const Duration(seconds: 2),
      ).verify('inst-verify');

      expect(result.probeState, ProbeState.passed);
      expect(adapter.lastGenerationOptions?.timeout, const Duration(seconds: 2));
    });

    test('the same delay on a hosted provider times out as a warning', () async {
      adapter = _ScriptedAdapter(generationDelay: const Duration(milliseconds: 80));
      createInstance(templateId: 'openai');
      await storeCredential();

      final result = await buildVerifier(
        probeTimeout: const Duration(milliseconds: 20),
        localProbeTimeout: const Duration(seconds: 2),
      ).verify('inst-verify');

      expect(result.probeState, ProbeState.warning);
      expect(result.warning!.kind, ProbeWarning.timeout);
      expect(
        adapter.lastGenerationOptions?.timeout,
        const Duration(milliseconds: 20),
      );
    });
  });

  group('instance identity and status', () {
    test('an unknown instance is a contained failure', () async {
      final result = await buildVerifier().verify('missing-id');

      expect(result.success, isFalse);
      expect(result.modelsCount, 0);
      expect(result.probeState, ProbeState.notRun);
      expect(result.failure!.kind, ProviderFailureCategory.unknown);
      expect(result.failure!.message, 'Provider instance not found');
      expect(result.toMap()['message'], 'Provider instance not found');
    });

    test('a verified rediscovery returns a previously rejected instance to ready', () async {
      createInstance();
      await storeCredential();
      instances.applyConnectionOutcome(
        'inst-verify',
        const ProviderDiscoveryError(
          kind: ProviderFailureCategory.invalidCredential,
          statusCode: 401,
          message: 'Invalid credential (HTTP 401)',
        ),
        credentialConfigured: true,
      );
      expect(status(), InstanceStatus.needsAuth);

      final result = await buildVerifier().verify('inst-verify');

      expect(result.success, isTrue);
      expect(status(), InstanceStatus.ready);
    });

    test('discovery noise never depends on the credential value', () async {
      createInstance();
      await storeCredential();
      await buildVerifier().verify('inst-verify');

      expect(
        repo.readModelCache('inst-verify', 'models').toString().contains(_secret),
        isFalse,
      );
    });

    test('status mapping follows the failure category', () {
      String? statusFor(String kind, {int? statusCode}) =>
          ProviderInstanceService.statusForFailure(
            ProviderDiscoveryError(
              kind: kind,
              statusCode: statusCode,
              message: 'x',
            ),
          );

      expect(
        statusFor(ProviderFailureCategory.invalidCredential, statusCode: 401),
        InstanceStatus.needsAuth,
      );
      expect(
        statusFor(ProviderFailureCategory.forbidden, statusCode: 403),
        InstanceStatus.needsAuth,
      );
      expect(
        statusFor(ProviderFailureCategory.endpointNotFound, statusCode: 404),
        InstanceStatus.error,
      );
      expect(
        statusFor(ProviderFailureCategory.http, statusCode: 418),
        InstanceStatus.error,
      );
      // Non-definitive causes never map to a status: a rate limit, a provider
      // outage, a transport failure, or an unusable list describes the moment.
      for (final kind in [
        ProviderFailureCategory.rateLimited,
        ProviderFailureCategory.serverError,
        ProviderFailureCategory.network,
        ProviderFailureCategory.timeout,
        ProviderFailureCategory.noModels,
        ProviderFailureCategory.unknown,
      ]) {
        expect(statusFor(kind), isNull, reason: kind);
      }
      // A warning-grade copy never maps to a lifecycle status.
      expect(
        ProviderInstanceService.statusForFailure(
          const ProviderDiscoveryError(
            kind: ProviderFailureCategory.forbidden,
            statusCode: 403,
            message: 'x',
          ).asWarning(),
        ),
        isNull,
      );
    });

    test('definitiveness is narrower than the status mapping', () {
      expect(
        const ProviderDiscoveryError(
          kind: ProviderFailureCategory.invalidCredential,
          statusCode: 401,
          message: 'x',
        ).isDefinitive,
        isTrue,
      );
      // A warning-grade copy of a normally definitive kind proves nothing.
      expect(
        const ProviderDiscoveryError(
          kind: ProviderFailureCategory.forbidden,
          statusCode: 403,
          message: 'x',
        ).asWarning().isDefinitive,
        isFalse,
      );
      expect(
        const ProviderDiscoveryError(
          kind: ProviderFailureCategory.endpointNotFound,
          statusCode: 404,
          message: 'x',
        ).isDefinitive,
        isTrue,
      );
      expect(
        const ProviderDiscoveryError(
          kind: ProviderFailureCategory.rateLimited,
          statusCode: 429,
          message: 'x',
        ).isDefinitive,
        isFalse,
      );
      expect(
        const ProviderDiscoveryError(
          kind: ProviderFailureCategory.serverError,
          statusCode: 503,
          message: 'x',
        ).isDefinitive,
        isFalse,
      );
      expect(
        const ProviderDiscoveryError(
          kind: ProviderFailureCategory.timeout,
          message: 'x',
        ).isDefinitive,
        isFalse,
      );
    });
  });

  // Plan 746d: a search-only connection (Serper) has no chat model list and
  // no setup probe. Accepting the credential makes no request; a missing key
  // is the only setup refusal.
  group('search-only connection check (746d)', () {
    test('a stored key becomes ready without any request', () async {
      final seen = <String>[];
      createInstance(
        templateId: 'serper',
        baseUrl: null,
        defaultModel: null,
      );
      await storeCredential();

      final result = await buildVerifier(
        httpClient: MockClient((request) async {
          seen.add('${request.method} ${request.url}');
          return http.Response('{}', 200);
        }),
      ).verify('inst-verify', probe: true);

      expect(result.success, isTrue);
      expect(result.modelsCount, 0);
      expect(result.probeState, ProbeState.skipped);
      expect(result.failure, isNull);
      expect(status(), InstanceStatus.ready);
      expect(adapter.generationCalls, 0);
      expect(seen, isEmpty);
    });

    test('a missing key is a definitive needs_auth failure without a request',
        () async {
      final seen = <String>[];
      createInstance(
        templateId: 'serper',
        baseUrl: null,
        defaultModel: null,
      );

      final result = await buildVerifier(
        httpClient: MockClient((request) async {
          seen.add('${request.method} ${request.url}');
          return http.Response('{}', 200);
        }),
      ).verify('inst-verify', probe: false);

      expect(result.success, isFalse);
      expect(result.failure!.kind, ProviderFailureCategory.invalidCredential);
      expect(result.failure!.isDefinitive, isTrue);
      expect(status(), InstanceStatus.needsAuth);
      expect(seen, isEmpty);
    });
  });

  // Task 1383: a voice-only connection (ElevenLabs, Cartesia) has no chat
  // model list and no generation probe. One cheap authenticated GET proves
  // the key without a paid request; its outcome alone decides the state.
  group('voice-only connection check (1383)', () {
    const plainKey = 'voice-only-test-credential-words';

    Future<({ProviderInstanceVerifier verifier, List<http.BaseRequest> seen})>
    build(
      String templateId, {
      required int status,
      String? body,
      String? redirectTo,
      bool refuseUserInfo = false,
      String instanceId = 'inst-verify',
    }) async {
      final instance = ProviderInstance(
        id: instanceId,
        templateId: templateId,
        displayName: instanceId,
        protocol: ProviderProtocol.openaiCompatible,
        authMethod: ProviderAuthMethod.apiKey,
        baseUrl: null,
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      );
      repo.createInstance(instance);
      await credentials.applyApiKeyEdit(
        instanceId,
        action: 'replace',
        newApiKey: plainKey,
      );
      adapter = _ScriptedAdapter(
        discoveryError: StateError('no chat discovery'),
      );
      final seen = <http.BaseRequest>[];
      final verifier = buildVerifier(
        httpClient: MockClient((request) async {
          seen.add(request);
          if (refuseUserInfo && request.url.path == '/v1/user') {
            return http.Response('{"detail":"missing_permission"}', 401);
          }
          if (redirectTo != null) {
            return http.Response(
              '',
              302,
              headers: {'location': redirectTo},
            );
          }
          return http.Response(body ?? '{}', status);
        }),
      );
      return (verifier: verifier, seen: seen);
    }

    test('ElevenLabs checks GET /v2/voices?page_size=1 and becomes ready', () async {
      final built = await build(
        'elevenlabs',
        status: 200,
        body: '{"voices":[]}',
        refuseUserInfo: true,
      );

      final result = await built.verifier.verify('inst-verify', probe: true);

      expect(result.success, isTrue);
      expect(result.modelsCount, 0);
      expect(result.probeState, ProbeState.skipped);
      expect(result.failure, isNull);
      expect(status(), InstanceStatus.ready);
      expect(adapter.generationCalls, 0);
      expect(built.seen, hasLength(1));
      expect(built.seen.single.method, 'GET');
      expect(
        built.seen.single.url.toString(),
        'https://api.elevenlabs.io/v2/voices?page_size=1',
      );
      expect(built.seen.single.url.toString(), isNot(contains(plainKey)));
      expect(built.seen.single.headers['xi-api-key'], plainKey);
    });

    test('a redirect is never followed: one dispatch and a failed check', () async {
      var index = 0;
      for (final templateId in ['elevenlabs', 'cartesia']) {
        final original = templateId == 'elevenlabs'
            ? 'https://api.elevenlabs.io/v2/voices?page_size=1'
            : 'https://api.cartesia.ai/voices?limit=1';
        for (final location in [
          original,
          'https://evil.example/collect',
        ]) {
          final instanceId = 'inst-redirect-${index++}';
          final built = await build(
            templateId,
            status: 302,
            redirectTo: location,
            instanceId: instanceId,
          );

          final result = await built.verifier.verify(instanceId, probe: false);

          expect(result.success, isFalse, reason: '$templateId $location');
          expect(built.seen, hasLength(1), reason: '$templateId $location');
          expect(
            built.seen.single.url.toString(),
            original,
            reason: '$templateId $location',
          );
          expect(
            built.seen.single.headers['xi-api-key'] ??
                built.seen.single.headers['X-API-Key'],
            plainKey,
            reason: '$templateId $location',
          );
        }
      }
    });

    test('Cartesia checks GET /voices?limit=1 with X-API-Key and its version', () async {
      final built = await build(
        'cartesia',
        status: 200,
        body: '{"data":[],"has_more":false}',
      );

      final result = await built.verifier.verify('inst-verify', probe: false);

      expect(result.success, isTrue);
      expect(status(), InstanceStatus.ready);
      expect(adapter.generationCalls, 0);
      expect(built.seen, hasLength(1));
      expect(built.seen.single.method, 'GET');
      expect(
        built.seen.single.url.toString(),
        'https://api.cartesia.ai/voices?limit=1',
      );
      expect(built.seen.single.url.toString(), isNot(contains(plainKey)));
      expect(built.seen.single.headers['X-API-Key'], plainKey);
      expect(built.seen.single.headers['Cartesia-Version'], '2026-08-14');
    });

    test('a refused key is a definitive needs_auth failure', () async {
      final built = await build(
        'elevenlabs',
        status: 401,
        body: '{"detail":"bad key $plainKey"}',
      );

      final result = await built.verifier.verify('inst-verify', probe: false);

      expect(result.success, isFalse);
      expect(result.failure!.kind, ProviderFailureCategory.invalidCredential);
      expect(result.failure!.isDefinitive, isTrue);
      expect(result.failure!.summary, isNot(contains(plainKey)));
      expect(status(), InstanceStatus.needsAuth);
    });

    test('a rate-limited check is non-definitive and keeps the status', () async {
      final built = await build('cartesia', status: 429);

      final result = await built.verifier.verify('inst-verify', probe: false);

      expect(result.success, isFalse);
      expect(result.failure!.kind, ProviderFailureCategory.rateLimited);
      expect(result.failure!.isDefinitive, isFalse);
      expect(status(), InstanceStatus.draft);
    });

    test('a missing key is definitive without any request', () async {
      createInstance(templateId: 'elevenlabs', baseUrl: null, defaultModel: null);
      final seen = <http.BaseRequest>[];
      final verifier = buildVerifier(
        httpClient: MockClient((request) async {
          seen.add(request);
          return http.Response('{}', 200);
        }),
      );

      final result = await verifier.verify('inst-verify', probe: false);

      expect(result.success, isFalse);
      expect(result.failure!.kind, ProviderFailureCategory.invalidCredential);
      expect(result.failure!.isDefinitive, isTrue);
      expect(status(), InstanceStatus.needsAuth);
      expect(seen, isEmpty);
    });
  });

  // Task 1277: a transcription-only connection (Deepgram) has no chat model
  // list to discover and no generation probe. One cheap authenticated GET
  // proves the key; its outcome alone decides the connection state.
  group('transcription-only connection check (1277)', () {
    const plainKey = 'plain-test-credential-words';

    Future<({HttpServer server, List<String> seen})> loopbackProjects({
      required int status,
      String? redirectTo,
    }) async {
      final seen = <String>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      unawaited(
        server.listen((request) async {
          seen.add('${request.method} ${request.uri.path}');
          seen.add(request.headers.value('authorization') ?? '');
          if (redirectTo != null) {
            request.response.statusCode = 302;
            request.response.headers.set('location', redirectTo);
          } else {
            request.response.statusCode = status;
            request.response.write('{"projects":[]}');
          }
          await request.response.close();
        }).asFuture<void>().catchError((_) {}),
      );
      return (server: server, seen: seen);
    }

    Future<void> createDeepgram(String baseUrl) async {
      final instance = ProviderInstance(
        id: 'inst-verify',
        templateId: 'deepgram',
        displayName: 'Deepgram',
        protocol: ProviderProtocol.openaiCompatible,
        authMethod: ProviderAuthMethod.apiKey,
        baseUrl: baseUrl,
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      );
      repo.createInstance(instance);
      await credentials.applyApiKeyEdit(
        'inst-verify',
        action: 'replace',
        newApiKey: plainKey,
      );
      // A chat adapter answering anything must never be consulted.
      adapter = _ScriptedAdapter(
        discoveryError: StateError('no chat discovery'),
      );
    }

    test('an accepted key becomes ready without any chat model', () async {
      final loop = await loopbackProjects(status: 200);
      addTearDown(loop.server.close);
      await createDeepgram('http://127.0.0.1:${loop.server.port}/v1');

      final result = await buildVerifier().verify('inst-verify', probe: true);

      expect(result.success, isTrue);
      expect(result.modelsCount, 0);
      expect(result.probeState, ProbeState.skipped);
      expect(result.failure, isNull);
      expect(status(), InstanceStatus.ready);
      expect(adapter.generationCalls, 0);
      expect(
        loop.seen,
        containsAll(<String>['GET /v1/projects', 'Token $plainKey']),
      );
    });

    test('a refused key is a definitive needs_auth failure', () async {
      final loop = await loopbackProjects(status: 401);
      addTearDown(loop.server.close);
      await createDeepgram('http://127.0.0.1:${loop.server.port}/v1');

      final result = await buildVerifier().verify('inst-verify', probe: false);

      expect(result.success, isFalse);
      expect(result.failure!.kind, ProviderFailureCategory.invalidCredential);
      expect(result.failure!.isDefinitive, isTrue);
      expect(status(), InstanceStatus.needsAuth);
    });

    test('an unavailable endpoint does not move the status', () async {
      final loop = await loopbackProjects(status: 503);
      addTearDown(loop.server.close);
      await createDeepgram('http://127.0.0.1:${loop.server.port}/v1');

      final result = await buildVerifier().verify('inst-verify', probe: false);

      expect(result.success, isFalse);
      expect(result.failure!.kind, ProviderFailureCategory.serverError);
      expect(result.failure!.isDefinitive, isFalse);
      expect(status(), InstanceStatus.draft);
    });

    test('no network is a non-definitive network failure', () async {
      final probe = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final deadPort = probe.port;
      await probe.close();
      await createDeepgram('http://127.0.0.1:$deadPort/v1');

      final result = await buildVerifier().verify('inst-verify', probe: false);

      expect(result.success, isFalse);
      expect(result.failure!.kind, ProviderFailureCategory.network);
      expect(result.failure!.isDefinitive, isFalse);
      expect(status(), InstanceStatus.draft);
    });

    // Review 1281 point 1: the HTTP header validator throws a FormatException
    // carrying the whole header value (key included). Neither the fine log
    // nor the typed failure may ever contain the key text.
    test('a malformed key never reaches the log or the typed failure', () async {
      final loop = await loopbackProjects(status: 200);
      addTearDown(loop.server.close);
      await createDeepgram('http://127.0.0.1:${loop.server.port}/v1');
      const malformedKey = 'leakcanary\u0001words';
      await credentials.applyApiKeyEdit(
        'inst-verify',
        action: 'replace',
        newApiKey: malformedKey,
      );
      final records = <String>[];
      final previousLevel = Logger.root.level;
      Logger.root.level = Level.FINE;
      final sub = Logger.root.onRecord.listen((r) => records.add(r.message));
      addTearDown(() async {
        await sub.cancel();
        Logger.root.level = previousLevel;
      });

      final result = await buildVerifier().verify('inst-verify', probe: false);

      expect(result.success, isFalse);
      expect(records.join('\n'), isNot(contains('leakcanary')));
      expect(result.failure!.message, isNot(contains('leakcanary')));
      expect(result.failure!.toMap().values.toString(), isNot(contains('leakcanary')));
      expect(loop.seen, isEmpty);
    });

    test('a cross-origin redirect never carries the key onward', () async {
      final other = await loopbackProjects(status: 200);
      addTearDown(other.server.close);
      final loop = await loopbackProjects(
        status: 302,
        redirectTo: 'http://127.0.0.1:${other.server.port}/v1/projects',
      );
      addTearDown(loop.server.close);
      await createDeepgram('http://127.0.0.1:${loop.server.port}/v1');

      final result = await buildVerifier().verify('inst-verify', probe: false);

      expect(result.success, isFalse);
      expect(result.failure!.isDefinitive, isFalse);
      expect(other.seen, isEmpty);
      expect(status(), InstanceStatus.draft);
    });
  });
}
