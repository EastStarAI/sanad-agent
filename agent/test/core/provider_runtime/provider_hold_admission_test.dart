import 'dart:async';

import 'package:sanad_agent/capabilities/models/tool_schema.dart';
import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/models/agent_response.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/provider_runtime/provider_dispatch_hold_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_rate_limiter.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/engine/adapters/rate_limited_llm_adapter.dart';
import 'package:sanad_agent/engine/context/compaction_summarizer.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:test/test.dart';

/// The upstream call counter: nothing else about a provider is observable here.
class _CountingAdapter extends LLMAdapter {
  int calls = 0;

  @override
  Future<int> getContextLimit([String? modelOverride]) async => 128000;

  @override
  Future<List<ModelOption>> getAvailableModels() async => const [];

  @override
  Future<AgentResponse> generateResponse(
    List<Message> history, {
    List<ToolSchema>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async {
    calls++;
    return AgentResponse(
      message: Message(role: MessageRole.assistant, content: 'ok'),
    );
  }

  @override
  Stream<AgentResponse> generateStream(
    List<Message> history, {
    List<ToolSchema>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async* {
    calls++;
    yield AgentResponse(
      message: Message(role: MessageRole.assistant, content: 'ok'),
    );
  }
}

void main() {
  late AgentStateDatabase state;
  late ProviderInstanceRepository repo;
  late DateTime clock;
  late _CountingAdapter upstream;

  ProviderInstance seed(String id, {int rpm = 0}) {
    final now = DateTime.utc(2026, 12, 17, 12);
    final instance = ProviderInstance(
      id: id,
      templateId: 'openai',
      displayName: id,
      protocol: ProviderProtocol.openaiCompatible,
      authMethod: ProviderAuthMethod.apiKey,
      defaultModel: 'gpt-4o',
      status: InstanceStatus.ready,
      requestsPerMinute: rpm,
      createdAt: now,
      updatedAt: now,
    );
    repo.createInstance(instance);
    return instance;
  }

  ProviderRateLimiter buildLimiter() => ProviderRateLimiter(
    now: () => clock,
    holdRepository: ProviderDispatchHoldRepository(state.db, now: () => clock),
  );

  AgentRuntimeService buildRuntime(
    ProviderRateLimiter limiter,
    RuntimeRecoveryService recovery,
  ) {
    final runtime = AgentRuntimeService(
      Config(),
      repo,
      rateLimiter: limiter,
      recoveryService: recovery,
      adapterFactory: (signature) => upstream,
    );
    return runtime;
  }

  setUp(() {
    state = AgentStateDatabase.inMemory();
    repo = ProviderInstanceRepository.fromDatabase(state.db);
    clock = DateTime.utc(2026, 12, 17, 12);
    upstream = _CountingAdapter();
  });

  tearDown(() => state.dispose());

  group('production dispatch admission keeps the durable provider hold', () {
    test('an RPM-0 turn and title still select the rate-limited wrapper', () {
      final instance = seed('inst-a');
      final limiter = buildLimiter();
      final recovery = RuntimeRecoveryService(
        repo,
        limiter,
        now: () => clock,
        autoFailoverEnabled: false,
      );
      final runtime = buildRuntime(limiter, recovery);
      final signature = runtime.resolveSignature(
        providerId: instance.id,
        modelId: 'gpt-4o',
      );

      expect(
        runtime.adapterForTurn(signature, sessionId: 's-b'),
        isA<RateLimitedLLMAdapter>(),
        reason: 'RPM 0 must not bypass provider admission',
      );
      expect(
        runtime.titleAdapterFor(signature),
        isA<RateLimitedLLMAdapter>(),
      );
    });

    test(
      'a turn-owned summary without a work item is not a manual wait',
      () async {
        final instance = seed('inst-a');
        final limiter = buildLimiter();
        final recovery = RuntimeRecoveryService(
          repo,
          limiter,
          now: () => clock,
        );
        final runtime = buildRuntime(limiter, recovery);
        final scope = RunCancellationScope(
          sessionId: 's-a',
          runId: 'run-a',
          workItemId: null,
          generation: 1,
        );
        recovery.beginRun(scope.sessionId, scope.runId);
        limiter.recordUsageHoldUntil(
          instance.id,
          clock.add(const Duration(hours: 1)),
        );
        final summary = ProviderBackedCompactionSummarizer(runtime)
            .summarizeProvider(
              CompactionProviderRequest(
                baseProjection: const [],
                tools: const [],
                routeSignature: runtime.resolveSignature(
                  providerId: instance.id,
                ),
                options: LLMRequestOptions(
                  sessionId: scope.sessionId,
                  cancellationScope: scope,
                ),
                instruction: 'Summarize',
              ),
            );
        final notice = recovery.activeNotice(scope.sessionId);
        final cancelled = expectLater(
          summary,
          throwsA(isA<CompactionCancelled>()),
        );
        scope.invalidate();
        await cancelled;
        expect(upstream.calls, 0);
        expect(
          notice,
          isNull,
          reason: 'only a manual reservation can own this banner',
        );
      },
    );

    test(
      'a session behind a stop-and-restart hold at RPM 0 never reaches upstream',
      () async {
        final instance = seed('inst-a');
        final other = seed('inst-b');

        // Session A learns the validated provider reset, then is stopped.
        final limiterA = buildLimiter();
        final recoveryA = RuntimeRecoveryService(
          repo,
          limiterA,
          now: () => clock,
          autoFailoverEnabled: false,
        );
        limiterA.recordUsageHoldUntil(
          instance.id,
          clock.add(const Duration(seconds: 6593)),
        );
        recoveryA.beginRun('s-a', 'run-a');
        recoveryA.abort('s-a');
        recoveryA.clear('s-a', reasonOverride: 'stopped');

        // A rebuilt runtime restores the hold with no session notice.
        final limiterB = buildLimiter();
        final recoveryB = RuntimeRecoveryService(
          repo,
          limiterB,
          now: () => clock,
          autoFailoverEnabled: false,
        );
        final runtimeB = buildRuntime(limiterB, recoveryB);
        final signatureA = runtimeB.resolveSignature(
          providerId: instance.id,
          modelId: 'gpt-4o',
        );
        final signatureB = runtimeB.resolveSignature(
          providerId: other.id,
          modelId: 'gpt-4o',
        );

        // Session B on the same RPM-0 instance cannot dispatch.
        final cancel = Completer<void>();
        final blocked = runtimeB.adapterForTurn(
          signatureA,
          sessionId: 's-b',
          runId: 'run-b',
        );
        final blockedFuture = blocked.generateResponse(
          const [],
          options: LLMRequestOptions(cancellationScope: null),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(
          upstream.calls,
          0,
          reason: 'the held instance must not reach upstream at RPM 0',
        );
        // The wait is cancelable, so the test never sleeps the window.
        recoveryB.beginRun('s-b', 'run-b');
        recoveryB.abort('s-b');
        cancel.complete();
        await expectLater(blockedFuture, throwsA(isA<RateLimitCancelled>()));

        // A different instance is unaffected.
        final otherWrapper = runtimeB.adapterForTurn(
          signatureB,
          sessionId: 's-b',
          runId: 'run-b',
        );
        await otherWrapper.generateResponse(const []);
        expect(upstream.calls, 1);

        // At/after the reset the held instance dispatches again.
        clock = clock.add(const Duration(seconds: 6594));
        final limiterC = buildLimiter();
        final runtimeC = buildRuntime(
          limiterC,
          RuntimeRecoveryService(
            repo,
            limiterC,
            now: () => clock,
            autoFailoverEnabled: false,
          ),
        );
        await runtimeC
            .adapterForTurn(signatureA, sessionId: 's-c', runId: 'run-c')
            .generateResponse(const []);
        expect(upstream.calls, 2);
      },
    );
  });
}
