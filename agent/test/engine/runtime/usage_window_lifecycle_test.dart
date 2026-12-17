import 'dart:async';

import 'package:sanad_agent/capabilities/models/tool_schema.dart';
import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/agent_response.dart';
import 'package:sanad_agent/core/models/message.dart';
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
import 'package:sanad_agent/engine/runtime/runner_recovery_coordinator.dart';
import 'package:sanad_agent/engine/runtime/turn_route_state.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/interfaces/runtime/session_recovery_send_router.dart';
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

class _WakeTurn extends Fake implements TurnRouteState {
  @override
  String? get turnRequestId => 'turn-a';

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
  final TurnRouteState turnRoute = _WakeTurn();

  @override
  String get sessionId => 's-a';

  @override
  String get authoritativeRunId => 'run-a';

  @override
  bool claimOwnedAutomaticRetry() {
    claims++;
    return true;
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
  late DateTime clock;
  late DateTime base;
  late ProviderRateLimiter limiter;
  late RuntimeRecoveryService recovery;
  late List<_Timer> timers;
  late _Upstream upstream;
  late AgentRuntimeService runtime;
  late RouteSignature signature;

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
    runtime = AgentRuntimeService(
      Config(),
      repo,
      rateLimiter: limiter,
      recoveryService: recovery,
      adapterFactory: (signature) => upstream,
    );
    signature = runtime.resolveSignature(
      providerId: 'provider-1',
      modelId: 'gpt-4o',
    );
    getIt.registerSingleton<RuntimeRecoveryService>(recovery);
  });

  tearDown(() {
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
    'one upstream call per closed window: blocked until reset, one at reset',
    () async {
      final host = _Host();
      final future = failWithReset(host, resetsInSeconds: 2);
      await _pump();

      final due = base.add(const Duration(seconds: 2));
      final active = recovery.activeNotice('s-a')!;
      final row = persisted.findNotice('s-a')!;
      expect(active.resumeAt!.toUtc(), due);
      expect(DateTime.parse(row.resumeAt!).toUtc(), due);
      expect(limiter.usageHoldUntil('provider-1'), due);
      expect(active.waitKind, RuntimeNotice.waitKindUsageWindowReset);
      expect(active.status, RuntimeNoticeStatus.waiting);
      expect(active.message, isNot(contains('Retrying automatically in')));
      expect(timers.single.duration, const Duration(seconds: 2));

      // Reset minus one tick: real production dispatch is still held.
      clock = due.subtract(const Duration(milliseconds: 1));
      final probe = runtime.adapterForTurn(
        signature,
        sessionId: 's-b',
        runId: 'run-b',
      );
      final probeFuture = probe.generateResponse(const []);
      await _pump();
      expect(upstream.calls, 0);
      recovery.abort('s-b', runId: 'run-b');
      await expectLater(probeFuture, throwsA(isA<RateLimitCancelled>()));
      expect(
        upstream.calls,
        0,
        reason: 'no upstream call goes through at reset minus one tick',
      );

      // At reset the scheduled wake claims exactly once and one real call runs.
      clock = due;
      await timers.single.fire();
      expect(await future, isTrue);
      expect(host.claims, 1);
      await runtime
          .adapterForTurn(signature, sessionId: 's-c', runId: 'run-c')
          .generateResponse(const []);
      expect(upstream.calls, 1);
      await timers.single.fire();
      expect(host.claims, 1, reason: 'one eligible retry at reset');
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
    'restart restores the absolute wait and a route switch leaves no wake',
    () async {
      final host = _Host();
      // The daemon goes away mid-wait; the pending wait is never completed.
      unawaited(failWithReset(host, resetsInSeconds: 30));
      await _pump();
      final due = base.add(const Duration(seconds: 30));
      expect(recovery.activeNotice('s-a')!.resumeAt!.toUtc(), due);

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

      // A route switch aborts the restored wait; its old timer must not wake.
      restarted.abort('s-a', runId: 'run-a');
      clock = due;
      await timers.single.fire();
      await _pump();
      expect(wakes, isEmpty, reason: 'no stale wake after a route switch');
      expect(timers.length, 1, reason: 'the switched wait schedules no new wake');
    },
  );

  test('a same-provider Send queues behind the wait and adds no wake', () async {
    final host = _Host();
    final future = failWithReset(host, resetsInSeconds: 30);
    await _pump();
    const router = SessionRecoverySendRouter();

    for (var attempt = 0; attempt < 2; attempt++) {
      expect(
        router.wakesWaitingTurn(
          recovery: recovery,
          sessionId: 's-a',
          automaticDelivery: true,
          requestedProviderInstanceId: 'provider-1',
        ),
        isFalse,
        reason: 'a Send staying on the held provider queues behind the wait',
      );
    }
    expect(
      router.wakesWaitingTurn(
        recovery: recovery,
        sessionId: 's-a',
        automaticDelivery: true,
        requestedProviderInstanceId: 'provider-2',
      ),
      isTrue,
      reason: 'an explicit switch to another provider still wakes the turn',
    );
    expect(
      timers.length,
      1,
      reason: 'the queued Send schedules no second wake',
    );
    expect(
      recovery.activeNotice('s-a')!.resumeAt!.toUtc(),
      base.add(const Duration(seconds: 30)),
    );

    recovery.abort('s-a', runId: 'run-a');
    recovery.clear('s-a', reasonOverride: 'stopped', runId: 'run-a');
    await expectLater(future, throwsA(isA<RuntimeRecoveryCancelled>()));
  });

  test(
    'a valid reset after streaming starts is persisted terminal with no wake',
    () async {
      final host = _Host();
      await expectLater(
        failWithReset(host, resetsInSeconds: 30, streamStarted: true),
        throwsA(isA<RuntimeRecoveryRequired>()),
      );

      final due = base.add(const Duration(seconds: 30));
      final active = recovery.activeNotice('s-a')!;
      final row = persisted.findNotice('s-a')!;
      expect(active.status, RuntimeNoticeStatus.blocked);
      expect(row.status, 'blocked');
      expect(active.resumeAt!.toUtc(), due);
      expect(DateTime.parse(row.resumeAt!).toUtc(), due);
      expect(active.waitKind, RuntimeNotice.waitKindUsageWindowReset);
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
}
