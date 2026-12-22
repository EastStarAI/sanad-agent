import 'dart:async';

import 'package:sanad_agent/capabilities/models/tool_schema.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/agent_response.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/core/provider_runtime/provider_dispatch_hold_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_rate_limiter.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_failure_reason.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_notice.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_exception.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_http_exception.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/engine/adapters/rate_limited_llm_adapter.dart';
import 'package:sanad_agent/engine/runtime/continuation_checkpoint_coordinator.dart';
import 'package:sanad_agent/engine/runtime/runner_recovery_coordinator.dart';
import 'package:sanad_agent/engine/runtime/tool_execution_coordinator.dart';
import 'package:sanad_agent/engine/runtime/turn_route_state.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/interfaces/runtime/session_queue_coordinator.dart';
import 'package:sanad_agent/interfaces/runtime/session_recovery_send_router.dart';
import 'package:sanad_agent/interfaces/runtime/session_turn_executor.dart';
import 'package:sanad_agent/plugins/plugin_manager.dart';
import 'package:test/fake.dart';
import 'package:test/test.dart';

String _envelope({required int resetsInSeconds}) =>
    '{"error":{"type":"usage_limit_reached",'
    '"resets_in_seconds":$resetsInSeconds}}';

/// Counts the real upstream calls of the wired dispatch path.
class _Upstream extends LLMAdapter {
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

/// An upstream whose first call fails with the provider closed-window 429 and
/// whose retry succeeds, so the real first attempt can feed the coordinator.
class _FailingOnceUpstream extends _Upstream {
  _FailingOnceUpstream(this.firstError);

  final LlmHttpException firstError;

  @override
  Future<AgentResponse> generateResponse(
    List<Message> history, {
    List<ToolSchema>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async {
    if (calls == 0) {
      calls++;
      throw firstError;
    }
    return super.generateResponse(
      history,
      tools: tools,
      modelOverride: modelOverride,
      options: options,
    );
  }
}

/// Answers with [toolCallCount] tool calls so the real tool batch runs after
/// the wait.
class _ToolCallingUpstream extends _Upstream {
  _ToolCallingUpstream(this.toolCallCount);

  final int toolCallCount;

  @override
  Future<AgentResponse> generateResponse(
    List<Message> history, {
    List<ToolSchema>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async {
    calls++;
    return AgentResponse(
      message: Message(
        role: MessageRole.assistant,
        content: 'answer',
        toolCalls: [
          for (var index = 0; index < toolCallCount; index++)
            ToolCall(id: 'call-$index', name: 'noop', arguments: const {}),
        ],
      ),
    );
  }
}

/// Counts its own executions: the batch must run each call exactly once.
class _CountingTool extends BaseTool {
  int runs = 0;

  @override
  ToolSchema get schema => ToolSchema(
    name: 'noop',
    description: 'counts executions',
    parameters: const {'type': 'object'},
  );

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async {
    runs++;
    return ToolExecutionResult.text('ran');
  }

  @override
  Future<String> execute(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => (await executeResult(args, context: context)).displayText;
}

/// Minimal history bridge for the real tool-execution coordinator.
class _RecordingCallbacks extends ToolExecutionCallbacks {
  final Map<String, String> results = {};

  @override
  Future<void> addToolMessage(
    ToolCall toolCall,
    String result, {
    required bool isError,
    DateTime? startedAt,
    DateTime? terminalAt,
    int? runtimeMs,
  }) async {
    results[toolCall.id] = result;
  }

  @override
  bool isToolMessagePresent(String toolCallId) =>
      results.containsKey(toolCallId);

  @override
  void saveHistory() {}

  @override
  int currentHistoryLength() => results.length;

  @override
  void applyPendingSteerToToolResults(int numToolCalls) {}
}

class _WakeTurn extends Fake implements TurnRouteState {
  _WakeTurn(this.turnRequestId);

  @override
  final String? turnRequestId;

  @override
  String? get effectiveModel => 'gpt-4o';

  @override
  void refreshFromSession() {}

  @override
  ({String? providerId, String? model, String? baseUrl, String? apiKey})
  resolveTurnRouting() {
    return (providerId: null, model: null, baseUrl: null, apiKey: null);
  }
}

/// The runner boundary around a real coordinator, limiter and recovery service.
class _Host extends Fake implements RunnerRecoveryHost {
  int claims = 0;
  @override
  final String sessionId;
  final String runId;
  final _WakeTurn _wakeTurn;

  final bool Function()? claimOwned;

  _Host({
    this.sessionId = 's-a',
    this.runId = 'run-a',
    String requestId = 'turn-a',
    this.claimOwned,
  }) : _wakeTurn = _WakeTurn(requestId);

  @override
  TurnRouteState get turnRoute => _wakeTurn;

  @override
  String get authoritativeRunId => runId;

  @override
  String? get authoritativeWorkItemId => 'work-a';

  @override
  int? get authoritativeGeneration => 7;

  @override
  bool claimOwnedAutomaticRetry() {
    claims++;
    return claimOwned?.call() ?? true;
  }

  @override
  bool turnCapabilityProfileMatchesRoute(
    String? providerInstanceId,
    String? modelId,
  ) => true;

  @override
  void clearTurnCapabilityProfile() {}
}

/// A timer driven by the test, so no wall-clock wait is needed.
class _Timer implements Timer {
  final Duration duration;
  final void Function() _callback;
  bool _active = true;

  _Timer(this.duration, this._callback);

  @override
  bool get isActive => _active;

  Future<void> fire() async {
    if (!_active) return;
    _callback();
    await Future<void>.delayed(Duration.zero);
  }

  @override
  void cancel() {
    _active = false;
  }

  @override
  int get tick => 0;
}

Future<void> _pump() => Future<void>.delayed(
  const Duration(milliseconds: 20),
);

void main() {
  late AgentStateDatabase state;
  late ProviderInstanceRepository repo;
  late PersistedRuntimeStateRepository persisted;
  late SessionManager sessionManager;
  late DateTime clock;
  late DateTime base;
  late ProviderRateLimiter limiter;
  late RuntimeRecoveryService recovery;
  late List<_Timer> timers;
  late _Upstream upstream;
  late _Upstream provider2Upstream;
  late AgentRuntimeService runtime;

  void seedSession(String sessionId) {
    state.db.execute(
      'INSERT OR IGNORE INTO sessions (session_id, model, created_at, updated_at) '
      "VALUES (?, 'gpt-4o', '2026-12-18', '2026-12-18')",
      [sessionId],
    );
  }

  Timer recordTimer(Duration delay, void Function() callback) {
    final timer = _Timer(delay, callback);
    timers.add(timer);
    return timer;
  }

  setUp(() {
    state = AgentStateDatabase.inMemory();
    getIt.registerSingleton<AgentStateDatabase>(state);
    SessionManager.resetForTesting();
    sessionManager = SessionManager();
    repo = ProviderInstanceRepository.fromDatabase(state.db);
    persisted = PersistedRuntimeStateRepository(state.db);
    base = DateTime.utc(2026, 12, 18, 12);
    clock = base;
    seedSession('s-a');
    seedSession('s-b');
    seedSession('s-c');
    repo.createInstance(
      ProviderInstance(
        id: 'provider-1',
        templateId: 'openai',
        displayName: 'provider-1',
        protocol: ProviderProtocol.openaiCompatible,
        authMethod: ProviderAuthMethod.apiKey,
        defaultModel: 'gpt-4o',
        status: InstanceStatus.ready,
        // A zero RPM instance: admission must still enforce the durable hold.
        requestsPerMinute: 0,
        createdAt: base,
        updatedAt: base,
      ),
    );
    repo.createInstance(
      ProviderInstance(
        id: 'provider-2',
        templateId: 'openai',
        displayName: 'provider-2',
        protocol: ProviderProtocol.openaiCompatible,
        authMethod: ProviderAuthMethod.apiKey,
        defaultModel: 'gpt-4o',
        status: InstanceStatus.ready,
        createdAt: base,
        updatedAt: base,
      ),
    );
    limiter = ProviderRateLimiter(
      now: () => clock,
      holdRepository: ProviderDispatchHoldRepository(
        state.db,
        now: () => clock,
      ),
    );
    timers = <_Timer>[];
    recovery = RuntimeRecoveryService(
      repo,
      limiter,
      autoFailoverEnabled: false,
      now: () => clock,
      scheduleTimer: recordTimer,
    )..attachPersistedState(persisted);
    upstream = _Upstream();
    provider2Upstream = _Upstream();
    runtime = AgentRuntimeService(
      Config(),
      repo,
      rateLimiter: limiter,
      recoveryService: recovery,
      adapterFactory: (sig) => sig.providerInstanceId == 'provider-2'
          ? provider2Upstream
          : upstream,
    );
    getIt.registerSingleton<RuntimeRecoveryService>(recovery);
  });

  tearDown(() {
    SessionManager.resetForTesting();
    getIt.reset();
    state.dispose();
  });

  Future<bool> failWithReset(
    _Host host, {
    required int resetsInSeconds,
    bool streamStarted = false,
  }) {
    return RunnerRecoveryCoordinator(host).handleRuntimeFailure(
      LlmHttpException(
        statusCode: 429,
        body: _envelope(resetsInSeconds: resetsInSeconds),
        headers: const {},
        operation: 'codex.responses',
      ),
      providerInstanceId: 'provider-1',
      modelId: 'gpt-4o',
      attempt: 0,
      streamStarted: streamStarted,
      failedProviderInstanceIds: <String>{},
    );
  }

  test(
    'the waiting turn retry is the only upstream call at reset',
    () async {
      // The coordinator's wake claims the durable work item through the real
      // repository compare-and-set: the exact durable owner must still match.
      final host = _Host(
        claimOwned: () => persisted.claimOwnedAutomaticRetry(
          sessionId: 's-a',
          workItemId: 'work-a',
          runId: 'run-a',
          generation: 7,
          requestId: 'turn-a',
        ),
      );
      final due = base.add(const Duration(seconds: 2));
      final failure = LlmHttpException(
        statusCode: 429,
        body: _envelope(resetsInSeconds: 2),
        headers: const {},
        operation: 'codex.responses',
      );
      final turnUpstream = _FailingOnceUpstream(failure);
      final turnRuntime = AgentRuntimeService(
        Config(),
        repo,
        rateLimiter: limiter,
        recoveryService: recovery,
        adapterFactory: (_) => turnUpstream,
      );
      final turnSignature = turnRuntime.resolveSignature(
        providerId: 'provider-1',
        modelId: 'gpt-4o',
      );

      // The turn's real first attempt goes through production dispatch and
      // fails with the provider envelope.
      await expectLater(
        turnRuntime
            .adapterForTurn(turnSignature, sessionId: 's-a', runId: 'run-a')
            .generateResponse(const []),
        throwsA(isA<LlmHttpException>()),
      );
      expect(turnUpstream.calls, 1);

      // The runner hands that failure to the coordinator.
      final future = RunnerRecoveryCoordinator(host).handleRuntimeFailure(
        failure,
        providerInstanceId: 'provider-1',
        modelId: 'gpt-4o',
        attempt: 0,
        streamStarted: false,
        failedProviderInstanceIds: <String>{},
      );
      await _pump();

      final active = recovery.activeNotice('s-a')!;
      final row = persisted.findNotice('s-a')!;
      expect(active.resumeAt!.toUtc(), due);
      expect(DateTime.parse(row.resumeAt!).toUtc(), due);
      expect(limiter.usageHoldUntil('provider-1'), due);
      expect(active.waitKind, RuntimeNotice.waitKindUsageWindowReset);
      expect(active.status, RuntimeNoticeStatus.waiting);
      expect(active.message, isNot(contains('Retrying automatically in')));
      expect(timers.single.duration, const Duration(seconds: 2));

      // The durable waiting work item is owned by the waiting run.
      persisted.insertWorkItem(
        SessionWorkItem(
          workItemId: 'work-a',
          sessionId: 's-a',
          requestId: 'turn-a',
          sequence: 1,
          attempt: 0,
          state: SessionWorkState.waiting,
          continuationMetadata: const {
            'owner_run_id': 'run-a',
            'owner_generation': 7,
          },
          createdAt: base,
          updatedAt: base,
        ),
      );

      // Reset minus one tick: production dispatch from another session on the
      // same instance is still held and makes no upstream call.
      clock = due.subtract(const Duration(milliseconds: 1));
      final probe = turnRuntime.adapterForTurn(
        turnSignature,
        sessionId: 's-b',
        runId: 'run-b',
      );
      final probeFuture = probe.generateResponse(const []);
      await _pump();
      expect(turnUpstream.calls, 1, reason: 'the probe never reached upstream');
      recovery.abort('s-b', runId: 'run-b');
      await expectLater(probeFuture, throwsA(isA<RateLimitCancelled>()));
      expect(turnUpstream.calls, 1);

      // At reset the scheduled wake claims once and the waiting turn's own
      // retry is the one upstream call that succeeds.
      clock = due;
      await timers.single.fire();
      expect(await future, isTrue);
      expect(host.claims, 1);
      final response = await turnRuntime
          .adapterForTurn(turnSignature, sessionId: 's-a', runId: 'run-a')
          .generateResponse(const []);
      expect(response.message.content, 'ok');
      expect(
        turnUpstream.calls,
        2,
        reason: 'one failing attempt, then exactly one eligible retry',
      );
      await timers.single.fire();
      expect(host.claims, 1, reason: 'no second wake claim');
      // The real durable claim ran once and moved the work item to resuming.
      expect(host.claims, 1);
      expect(
        persisted.findWorkItem('work-a')!.state,
        SessionWorkState.resuming,
        reason: 'the coordinator claim went through the durable CAS',
      );
      // A stale or competing owner is refused by that same durable CAS.
      expect(
        persisted.claimOwnedAutomaticRetry(
          sessionId: 's-a',
          workItemId: 'work-a',
          runId: 'run-a',
          generation: 7,
          requestId: 'turn-a',
        ),
        isFalse,
      );
      expect(
        persisted.claimOwnedAutomaticRetry(
          sessionId: 's-a',
          workItemId: 'work-a',
          runId: 'run-intruder',
          generation: 7,
          requestId: 'turn-a',
        ),
        isFalse,
      );
    },
  );

  test('Stop cancels the scheduled wake and no stale wake claims', () async {
    final host = _Host();
    final future = failWithReset(host, resetsInSeconds: 30);
    await _pump();
    final due = base.add(const Duration(seconds: 30));

    // The production Stop sequence: abort the wait, then mark it stopped.
    recovery.abort('s-a', runId: 'run-a');
    recovery.clear('s-a', reasonOverride: 'stopped', runId: 'run-a');
    expect(recovery.isStopped('s-a', runId: 'run-a'), isTrue);
    await expectLater(future, throwsA(isA<RuntimeRecoveryCancelled>()));
    expect(host.claims, 0);
    expect(
      limiter.usageHoldUntil('provider-1'),
      due,
      reason: 'a session Stop never clears the provider-level hold',
    );

    clock = due;
    await timers.single.fire();
    await _pump();
    expect(host.claims, 0, reason: 'no stale wake after Stop');
  });

  test(
    'restart honors durable ownership and dispatches the waiting turn once',
    () async {
      final host = _Host();
      // The daemon goes away mid-wait; the pending wait is never completed.
      unawaited(failWithReset(host, resetsInSeconds: 30));
      await _pump();
      final due = base.add(const Duration(seconds: 30));
      expect(recovery.activeNotice('s-a')!.resumeAt!.toUtc(), due);

      // Durable work for this waiting turn is first owned by another run.
      seedSession('s-a');
      final work = SessionWorkItem(
        workItemId: 'work-a',
        sessionId: 's-a',
        requestId: 'turn-a',
        sequence: 1,
        attempt: 0,
        state: SessionWorkState.waiting,
        continuationMetadata: const {'owner_run_id': 'run-other'},
        createdAt: base,
        updatedAt: base,
      );
      persisted.insertWorkItem(work);

      // A fresh process restores the wait from durable state only.
      timers.clear();
      final restartedLimiter = ProviderRateLimiter(
        now: () => clock,
        holdRepository: ProviderDispatchHoldRepository(
          state.db,
          now: () => clock,
        ),
      );
      final restarted = RuntimeRecoveryService(
        repo,
        restartedLimiter,
        autoFailoverEnabled: false,
        now: () => clock,
        scheduleTimer: recordTimer,
      )..attachPersistedState(persisted);
      final wakes = <String?>[];
      restarted.attachResumeHandler((notice) async {
        wakes.add(notice.runId);
      });
      restarted.restoreActiveNotices();
      expect(timers.single.duration, const Duration(seconds: 30));
      expect(restarted.activeNotice('s-a')!.resumeAt!.toUtc(), due);
      expect(restartedLimiter.usageHoldUntil('provider-1'), due);

      final restartedUpstream = _Upstream();
      final restartedRuntime = AgentRuntimeService(
        Config(),
        repo,
        rateLimiter: restartedLimiter,
        recoveryService: restarted,
        adapterFactory: (_) => restartedUpstream,
      );
      final restartedSignature = restartedRuntime.resolveSignature(
        providerId: 'provider-1',
        modelId: 'gpt-4o',
      );

      // At the deadline, another run still owns the work: no wake happens.
      clock = due;
      await timers.single.fire();
      await _pump();
      expect(wakes, isEmpty, reason: 'another run owns the waiting work');
      expect(restartedUpstream.calls, 0);

      // The waiting run owns the work again: the restored callback claims once
      // and the waiting turn's retry is the upstream call at reset.
      persisted.updateWorkItem(
        work.copyWith(continuationMetadata: const {'owner_run_id': 'run-a'}),
      );
      await timers.single.fire();
      await _pump();
      expect(wakes, equals(['run-a']));
      await restartedRuntime
          .adapterForTurn(
            restartedSignature,
            sessionId: 's-a',
            runId: 'run-a',
          )
          .generateResponse(const []);
      expect(restartedUpstream.calls, 1);
      await timers.single.fire();
      expect(wakes, equals(['run-a']), reason: 'no stale or second claim');
      expect(restartedUpstream.calls, 1);
    },
  );

  test('a same-provider Send queues once and an explicit switch wakes', () async {
    final session = sessionManager.createSession(
      'gpt-4o',
      providerId: 'provider-1',
    );
    final sid = session.sessionId;
    final host = _Host(sessionId: sid, runId: 'run-a', requestId: 'turn-send');
    final future = failWithReset(host, resetsInSeconds: 30);
    await _pump();
    final due = base.add(const Duration(seconds: 30));
    final queue = SessionQueueCoordinator(
      getPersistedState: () => persisted,
      defaultModelForProvider: (_) => 'gpt-4o',
    );
    const router = SessionRecoverySendRouter();

    // A same-provider automatic Send: the orchestrator enqueues first, then
    // leaves the held wait alone.
    final sameProviderEvent = GatewayEvent(
      sessionId: sid,
      platformId: 'local',
      message: Message(role: MessageRole.user, content: 'follow up'),
    );
    final sameProviderRequest = AgentTurnRequest(
      sessionId: sid,
      message: 'follow up',
      providerInstanceId: 'provider-1',
      model: 'gpt-4o',
      requestId: 'req-same',
    );
    final queued = queue.enqueue(
      sid,
      sameProviderEvent,
      sameProviderRequest,
      SessionWorkState.queued,
    );
    expect(queued, isNotNull);
    expect(queue.getQueuedEvents(sid).length, 1);
    expect(
      persisted.workItems.findByRequestId(sid, 'req-same'),
      isNotNull,
      reason: 'the Send is queued exactly once',
    );
    expect(
      router.wakesWaitingTurn(
        recovery: recovery,
        sessionId: sid,
        automaticDelivery: true,
        requestedProviderInstanceId: 'provider-1',
      ),
      isFalse,
    );
    expect(timers.length, 1, reason: 'the queued Send schedules no wake');
    expect(recovery.activeNotice(sid)!.resumeAt!.toUtc(), due);

    // An explicit switch to another provider routes the Send and wakes the
    // waiting turn through existing routing.
    final executor = SessionTurnExecutor(
      emitResponse: (_) {},
      getPersistedState: () => persisted,
    );
    expect(
      router.wakesWaitingTurn(
        recovery: recovery,
        sessionId: sid,
        automaticDelivery: true,
        requestedProviderInstanceId: 'provider-2',
      ),
      isTrue,
    );
    await router.routeSend(
      recovery: recovery,
      sessionId: sid,
      turnRequest: AgentTurnRequest(
        sessionId: sid,
        message: 'switch',
        providerInstanceId: 'provider-2',
        model: 'gpt-4o',
        requestId: 'req-switch',
        deliveryIntent: MessageDeliveryIntent.auto,
      ),
      requestId: 'req-switch',
      suspendedEvents: {},
      sessionManager: sessionManager,
      queueCoordinator: queue,
      turnExecutor: executor,
      defaultModelForProvider: (_) => 'gpt-4o',
      resumeSuspended:
          (sessionId, {providerInstanceId, modelId, recoveryReason, recoveryMessage}) async {},
    );

    expect(await future, isTrue, reason: 'the switch wakes the waiting turn');
    expect(host.claims, 1);
    expect(sessionManager.getSessionRecord(sid)!.providerId, 'provider-2');
    expect(queue.getQueuedEvents(sid).length, 1);

    // The resumed retry runs on the new provider; provider-1 gets no call.
    await runtime
        .adapterForTurn(
          runtime.resolveSignature(
            providerId: 'provider-2',
            modelId: 'gpt-4o',
          ),
          sessionId: sid,
          runId: 'run-a',
        )
        .generateResponse(const []);
    expect(provider2Upstream.calls, 1);
    expect(upstream.calls, 0);
    await timers.single.fire();
    expect(host.claims, 1, reason: 'no stale wake after the switch');
  });

  test(
    'a valid reset after streaming starts is persisted terminal with no wake',
    () async {
      final host = _Host();
      await expectLater(
        failWithReset(host, resetsInSeconds: 30, streamStarted: true),
        throwsA(isA<RuntimeRecoveryRequired>()),
      );

      final active = recovery.activeNotice('s-a')!;
      final row = persisted.findNotice('s-a')!;
      expect(active.status, RuntimeNoticeStatus.blocked);
      expect(row.status, 'blocked');
      // D2: a terminal failure is parked with no deadline and no wait metadata.
      // The reset time is not a promise of another attempt, so it is not
      // persisted as one.
      expect(active.resumeAt, isNull);
      expect(row.resumeAt, isNull);
      expect(active.waitKind, isNull);
      expect(active.message, isNot(contains('Retrying automatically')));
      expect(active.isAutomaticRetryPending, isFalse);
      expect(timers, isEmpty, reason: 'a terminal notice schedules no retry');
      expect(host.claims, 0);
    },
  );

  test('the failure reason is a retryable rate limit, not a wall', () async {
    // The wire-level envelope is classified once; a coherent lifecycle never
    // turns it into a billing wall while a trusted reset exists.
    final host = _Host();
    final future = failWithReset(host, resetsInSeconds: 2);
    await _pump();
    final notice = recovery.activeNotice('s-a')!;
    expect(notice.reason, RuntimeFailureReason.rateLimit);
    recovery.abort('s-a', runId: 'run-a');
    recovery.clear('s-a', reasonOverride: 'stopped', runId: 'run-a');
    await expectLater(future, throwsA(isA<RuntimeRecoveryCancelled>()));
  });

  /// Runs one turn behind a real usage-window hold: the adapter waits at
  /// admission, the wait resumes at the deadline, and the answer's tool batch
  /// executes through the real coordinator. Returns the counting tool.
  Future<_CountingTool> waitedToolBatch(int toolCallCount) async {
    getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
    persisted.insertWorkItem(
      SessionWorkItem(
        workItemId: 'work-wait',
        sessionId: 's-a',
        requestId: 'turn-wait',
        sequence: 1,
        attempt: 0,
        state: SessionWorkState.running,
        continuationMetadata: const {
          'owner_run_id': 'run-a',
          'owner_generation': 7,
        },
        createdAt: base,
        updatedAt: base,
      ),
    );
    // The turn's own 429 reset time becomes the durable provider hold the
    // admission gate waits out.
    final failure = LlmHttpException(
      statusCode: 429,
      body: _envelope(resetsInSeconds: 1),
      headers: const {},
      operation: 'codex.responses',
    );
    final due = clock.add(failure.resolveRetryHint(clock)!.retryAfter);
    limiter.recordUsageHoldUntil('provider-1', due);
    // The wait is real time; the injected clock reaches the deadline while it
    // runs.
    final advance = Timer(const Duration(milliseconds: 800), () => clock = due);

    final tool = _CountingTool();
    final coordinator = ToolExecutionCoordinator(
      sessionId: 's-a',
      registry: ToolsRegistry()..registerTool(tool),
      sessionManager: sessionManager,
      pluginManager: PluginManager(),
      checkpointCoordinator: ContinuationCheckpointCoordinator(
        sessionId: 's-a',
      ),
    );
    final toolRuntime = AgentRuntimeService(
      Config(),
      repo,
      rateLimiter: limiter,
      recoveryService: recovery,
      adapterFactory: (_) => _ToolCallingUpstream(toolCallCount),
    );
    final signature = toolRuntime.resolveSignature(
      providerId: 'provider-1',
      modelId: 'gpt-4o',
    );

    late final AgentResponse response;
    try {
      // The answer arrives only after the admission wait resumed at the
      // deadline, inside the same run.
      response = await toolRuntime
          .adapterForTurn(
            signature,
            sessionId: 's-a',
            requestId: 'turn-wait',
            runId: 'run-a',
            workItemId: 'work-wait',
            generation: 7,
          )
          .generateResponse(const []);
    } finally {
      advance.cancel();
    }
    final calls = response.message.toolCalls!;
    expect(calls, hasLength(toolCallCount));
    expect(
      persisted.findActiveWorkItem('s-a')!.state,
      SessionWorkState.resuming,
      reason: 'the finished wait must restore the durable owner',
    );
    expect(
      recovery.activeNotice('s-a')?.status,
      RuntimeNoticeStatus.resuming,
      reason: 'the waiting notice ends with the wait',
    );

    final callbacks = _RecordingCallbacks();
    await coordinator.executeToolCalls(
      calls,
      parallel: false,
      callbacks: callbacks,
      ctx: (currentTurnStartIndex: 0, currentModelStepId: 'step-1'),
    );
    expect(tool.runs, toolCallCount, reason: 'each call executes exactly once');
    for (var index = 0; index < toolCallCount; index++) {
      expect(callbacks.results['call-$index'], 'ran');
    }
    return tool;
  }

  for (final toolCallCount in [1, 2]) {
    test(
      'a turn that waited for the usage window promotes $toolCallCount tool '
      'result${toolCallCount == 1 ? '' : 's'}',
      () async {
        await waitedToolBatch(toolCallCount);
      },
    );
  }

  test('a restart during the wait resumes the owner and promotes', () async {
    getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
    persisted.insertWorkItem(
      SessionWorkItem(
        workItemId: 'work-wait',
        sessionId: 's-a',
        requestId: 'turn-wait',
        sequence: 1,
        attempt: 0,
        state: SessionWorkState.running,
        continuationMetadata: const {
          'owner_run_id': 'run-a',
          'owner_generation': 7,
        },
        createdAt: base,
        updatedAt: base,
      ),
    );
    final due = clock.add(const Duration(seconds: 30));
    limiter.recordUsageHoldUntil('provider-1', due);

    // The daemon goes away mid-wait: the in-memory wait never completes.
    final blocked = runtime
        .adapterForTurn(
          runtime.resolveSignature(
            providerId: 'provider-1',
            modelId: 'gpt-4o',
          ),
          sessionId: 's-a',
          requestId: 'turn-wait',
          runId: 'run-a',
          workItemId: 'work-wait',
          generation: 7,
        )
        .generateResponse(const []);
    await _pump();
    expect(
      persisted.findActiveWorkItem('s-a')!.state,
      SessionWorkState.waiting,
    );
    recovery.abort('s-a', runId: 'run-a');
    await expectLater(blocked, throwsA(isA<RateLimitCancelled>()));

    // A fresh process restores the wait from durable state only and claims it
    // at the deadline, then the resumed run binds a new owner.
    timers.clear();
    final restartedLimiter = ProviderRateLimiter(
      now: () => clock,
      holdRepository: ProviderDispatchHoldRepository(
        state.db,
        now: () => clock,
      ),
    );
    final restarted = RuntimeRecoveryService(
      repo,
      restartedLimiter,
      autoFailoverEnabled: false,
      now: () => clock,
      scheduleTimer: recordTimer,
    )..attachPersistedState(persisted);
    restarted.attachResumeHandler((notice) async {
      // The production restored path claims the exact waiting owner through
      // the durable CAS, then the resumed run rebinds ownership before it
      // executes; the test never writes `resuming` itself.
      expect(
        persisted.claimOwnedAutomaticRetry(
          sessionId: 's-a',
          workItemId: 'work-wait',
          runId: 'run-a',
          generation: 7,
          requestId: 'turn-wait',
        ),
        isTrue,
      );
      expect(
        persisted.bindRunOwnership(
          sessionId: 's-a',
          workItemId: 'work-wait',
          runId: 'run-b',
          generation: 8,
        ),
        isTrue,
      );
    });
    restarted.restoreActiveNotices();

    clock = due;
    await timers.single.fire();
    await _pump();
    expect(
      persisted.findActiveWorkItem('s-a')!.state,
      SessionWorkState.resuming,
    );

    final tool = _CountingTool();
    final coordinator = ToolExecutionCoordinator(
      sessionId: 's-a',
      registry: ToolsRegistry()..registerTool(tool),
      sessionManager: sessionManager,
      pluginManager: PluginManager(),
      checkpointCoordinator: ContinuationCheckpointCoordinator(
        sessionId: 's-a',
      ),
    );
    final restartedRuntime = AgentRuntimeService(
      Config(),
      repo,
      rateLimiter: restartedLimiter,
      recoveryService: restarted,
      adapterFactory: (_) => _ToolCallingUpstream(2),
    );
    final response = await restartedRuntime
        .adapterForTurn(
          restartedRuntime.resolveSignature(
            providerId: 'provider-1',
            modelId: 'gpt-4o',
          ),
          sessionId: 's-a',
          requestId: 'turn-wait',
          runId: 'run-b',
          workItemId: 'work-wait',
          generation: 8,
        )
        .generateResponse(const []);
    await coordinator.executeToolCalls(
      response.message.toolCalls!,
      parallel: false,
      callbacks: _RecordingCallbacks(),
      ctx: (currentTurnStartIndex: 0, currentModelStepId: 'step-1'),
    );
    expect(tool.runs, 2);
  });

  test('Stop during the admission wait cancels it and never resumes', () async {
    getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
    persisted.insertWorkItem(
      SessionWorkItem(
        workItemId: 'work-wait',
        sessionId: 's-a',
        requestId: 'turn-wait',
        sequence: 1,
        attempt: 0,
        state: SessionWorkState.running,
        continuationMetadata: const {
          'owner_run_id': 'run-a',
          'owner_generation': 7,
        },
        createdAt: base,
        updatedAt: base,
      ),
    );
    limiter.recordUsageHoldUntil(
      'provider-1',
      clock.add(const Duration(seconds: 30)),
    );
    final notices = <Map<String, dynamic>>[];
    recovery.attachNoticeSink(notices.add);
    final pending = runtime
        .adapterForTurn(
          runtime.resolveSignature(
            providerId: 'provider-1',
            modelId: 'gpt-4o',
          ),
          sessionId: 's-a',
          requestId: 'turn-wait',
          runId: 'run-a',
          workItemId: 'work-wait',
          generation: 7,
        )
        .generateResponse(const []);
    await _pump();
    expect(
      persisted.findActiveWorkItem('s-a')!.state,
      SessionWorkState.waiting,
    );

    // The production Stop sequence: abort the wait, then mark it stopped.
    recovery.abort('s-a', runId: 'run-a');
    recovery.clear('s-a', reasonOverride: 'stopped', runId: 'run-a');
    await expectLater(pending, throwsA(isA<RateLimitCancelled>()));
    expect(recovery.isStopped('s-a', runId: 'run-a'), isTrue);
    expect(
      persisted.findActiveWorkItem('s-a')!.state,
      isNot(SessionWorkState.resuming),
      reason: 'a stopped turn is never resumed by a finished wait',
    );
    expect(
      notices.where((payload) => payload['status'] == 'resuming'),
      isEmpty,
      reason: 'an aborted wait never publishes a stale resume',
    );
  });

  test('a refused claim after a granted wait never dispatches', () async {
    getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
    persisted.insertWorkItem(
      SessionWorkItem(
        workItemId: 'work-wait',
        sessionId: 's-a',
        requestId: 'turn-wait',
        sequence: 1,
        attempt: 0,
        state: SessionWorkState.running,
        continuationMetadata: const {
          'owner_run_id': 'run-a',
          'owner_generation': 7,
        },
        createdAt: base,
        updatedAt: base,
      ),
    );
    final notices = <Map<String, dynamic>>[];
    recovery.attachNoticeSink(notices.add);
    limiter.recordUsageHoldUntil(
      'provider-1',
      clock.add(const Duration(milliseconds: 200)),
    );
    final pending = runtime
        .adapterForTurn(
          runtime.resolveSignature(
            providerId: 'provider-1',
            modelId: 'gpt-4o',
          ),
          sessionId: 's-a',
          requestId: 'turn-wait',
          runId: 'run-a',
          workItemId: 'work-wait',
          generation: 7,
        )
        .generateResponse(const []);
    await _pump();
    expect(
      persisted.findActiveWorkItem('s-a')!.state,
      SessionWorkState.waiting,
    );

    // A newer owner replaces the parked one while the wait is still blocked.
    final parked = persisted.findActiveWorkItem('s-a')!;
    persisted.updateWorkItem(
      parked.copyWith(
        continuationMetadata: const {
          'owner_run_id': 'run-b',
          'owner_generation': 8,
        },
      ),
    );
    final advance = Timer(
      const Duration(milliseconds: 100),
      () => clock = clock.add(const Duration(milliseconds: 200)),
    );
    await expectLater(pending, throwsA(isA<RateLimitCancelled>()));
    advance.cancel();

    expect(upstream.calls, 0, reason: 'a refused claim never reaches upstream');
    final winner = persisted.findActiveWorkItem('s-a')!;
    expect(winner.state, SessionWorkState.waiting);
    expect(winner.continuationMetadata['owner_run_id'], 'run-b');
    expect(winner.continuationMetadata['owner_generation'], 8);
    expect(
      notices.where((payload) => payload['status'] == 'cleared'),
      isEmpty,
      reason: "the winner's notice is never cleared by the refused claim",
    );
  });

  final ownerRefusals = <({
    String label,
    SessionWorkState state,
    String ownerRun,
    int ownerGeneration,
    String rowRequest,
    String adapterRequest,
  })>[
    (
      label: 'a mismatched request',
      state: SessionWorkState.running,
      ownerRun: 'run-a',
      ownerGeneration: 7,
      rowRequest: 'turn-other',
      adapterRequest: 'turn-wait',
    ),
    (
      label: 'a stale run',
      state: SessionWorkState.running,
      ownerRun: 'run-b',
      ownerGeneration: 7,
      rowRequest: 'turn-wait',
      adapterRequest: 'turn-wait',
    ),
    (
      label: 'a stale generation',
      state: SessionWorkState.running,
      ownerRun: 'run-a',
      ownerGeneration: 8,
      rowRequest: 'turn-wait',
      adapterRequest: 'turn-wait',
    ),
    (
      label: 'an already parked owner',
      state: SessionWorkState.waiting,
      ownerRun: 'run-a',
      ownerGeneration: 7,
      rowRequest: 'turn-wait',
      adapterRequest: 'turn-wait',
    ),
  ];
  for (final refusal in ownerRefusals) {
    test(
      'an admission wait refuses ${refusal.label} before publication',
      () async {
        getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
        persisted.insertWorkItem(
          SessionWorkItem(
            workItemId: 'work-wait',
            sessionId: 's-a',
            requestId: refusal.rowRequest,
            sequence: 1,
            attempt: 0,
            state: refusal.state,
            continuationMetadata: {
              'owner_run_id': refusal.ownerRun,
              'owner_generation': refusal.ownerGeneration,
            },
            createdAt: base,
            updatedAt: base,
          ),
        );
        final notices = <Map<String, dynamic>>[];
        recovery.attachNoticeSink(notices.add);
        limiter.recordUsageHoldUntil(
          'provider-1',
          clock.add(const Duration(seconds: 30)),
        );

        await expectLater(
          runtime
              .adapterForTurn(
                runtime.resolveSignature(
                  providerId: 'provider-1',
                  modelId: 'gpt-4o',
                ),
                sessionId: 's-a',
                requestId: refusal.adapterRequest,
                runId: 'run-a',
                workItemId: 'work-wait',
                generation: 7,
              )
              .generateResponse(const [])
              .timeout(const Duration(seconds: 1)),
          throwsA(isA<RateLimitCancelled>()),
        );

        expect(upstream.calls, 0, reason: 'a refused owner never dispatches');
        final row = persisted.findActiveWorkItem('s-a')!;
        expect(row.state, refusal.state);
        expect(row.requestId, refusal.rowRequest);
        expect(row.continuationMetadata['owner_run_id'], refusal.ownerRun);
        expect(
          row.continuationMetadata['owner_generation'],
          refusal.ownerGeneration,
        );
        expect(
          notices,
          isEmpty,
          reason: 'nothing is published before the park commits',
        );
        expect(recovery.activeNotice('s-a'), isNull);
        expect(persisted.findNotice('s-a'), isNull);
      },
    );
  }

  test('a provider change during a second wait in one turn cancels it', () async {
    getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
    persisted.insertWorkItem(
      SessionWorkItem(
        workItemId: 'work-wait',
        sessionId: 's-a',
        requestId: 'turn-wait',
        sequence: 1,
        attempt: 0,
        state: SessionWorkState.running,
        continuationMetadata: const {
          'owner_run_id': 'run-a',
          'owner_generation': 7,
        },
        createdAt: base,
        updatedAt: base,
      ),
    );
    final notices = <Map<String, dynamic>>[];
    recovery.attachNoticeSink(notices.add);
    final adapter = runtime.adapterForTurn(
      runtime.resolveSignature(providerId: 'provider-1', modelId: 'gpt-4o'),
      sessionId: 's-a',
      requestId: 'turn-wait',
      runId: 'run-a',
      workItemId: 'work-wait',
      generation: 7,
    );

    // First wait: the hold expires and the parked owner is restored.
    limiter.recordUsageHoldUntil(
      'provider-1',
      clock.add(const Duration(milliseconds: 200)),
    );
    final firstAdvance = Timer(
      const Duration(milliseconds: 100),
      () => clock = clock.add(const Duration(milliseconds: 200)),
    );
    await adapter.generateResponse(const []);
    firstAdvance.cancel();
    expect(upstream.calls, 1);
    expect(
      persisted.findActiveWorkItem('s-a')!.state,
      SessionWorkState.resuming,
    );

    // The resumed turn shows progress: its resuming notice and token retire.
    recovery.clearResumingOnProgress('s-a', runId: 'run-a');

    // Second wait: a provider change must cancel this wait, not a retired one.
    limiter.recordUsageHoldUntil(
      'provider-1',
      clock.add(const Duration(seconds: 30)),
    );
    final second = adapter.generateResponse(const []);
    await _pump();
    expect(upstream.calls, 1);
    recovery.abort('s-a', runId: 'run-a');
    await expectLater(second, throwsA(isA<RateLimitCancelled>()));
    expect(
      upstream.calls,
      1,
      reason: 'the cancelled second wait never dispatched',
    );
    expect(
      notices.where((payload) => payload['status'] == 'resuming'),
      hasLength(1),
      reason: 'only the granted first wait published a resume',
    );
    expect(
      persisted.findActiveWorkItem('s-a')!.state,
      SessionWorkState.waiting,
      reason: 'the cancelled second wait never resumed its owner',
    );
  });
}
