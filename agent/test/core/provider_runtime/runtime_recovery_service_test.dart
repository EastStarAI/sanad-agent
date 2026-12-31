import 'dart:async';

import 'package:logging/logging.dart';
import 'package:test/test.dart';
import 'package:sanad_agent/core/provider_runtime/provider_dispatch_hold_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_abilities.dart';
import 'package:sanad_agent/core/provider_runtime/provider_ability_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_rate_limiter.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_failure_reason.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_notice.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/models/session_execution_snapshot.dart';

/// `session_work_items.session_id` is foreign-keyed to a session row.
void _seedSession(AgentStateDatabase state, String sessionId) {
  state.db.execute(
    'INSERT OR IGNORE INTO sessions (session_id, model, created_at, updated_at) '
    "VALUES (?, 'model-a', '2026-07-19', '2026-07-19')",
    [sessionId],
  );
}

void main() {
  late AgentStateDatabase state;
  late ProviderInstanceRepository repo;
  late ProviderInstanceService instanceService;
  late List<Map<String, dynamic>> emitted;
  late RuntimeRecoveryService recovery;

  setUp(() {
    state = AgentStateDatabase.inMemory();
    repo = ProviderInstanceRepository.fromDatabase(state.db);
    instanceService = ProviderInstanceService(repo);
    emitted = [];
    recovery = RuntimeRecoveryService(
      repo,
      ProviderRateLimiter(),
      noticeSink: emitted.add,
      autoFailoverEnabled: true,
    );
  });

  tearDown(() => state.dispose());

  /// Helper: create a ready instance with a model.
  String readyInstance({
    required String templateId,
    required String name,
    String model = 'gpt-4o',
    bool allowAutoFailover = true,
    int rpm = 0,
  }) {
    final inst = instanceService.create(
      templateId: templateId,
      displayName: name,
      authMethod: ProviderAuthMethod.apiKey,
      defaultModel: model,
      requestsPerMinute: rpm,
      allowAutoFailover: allowAutoFailover,
    );
    // Force-ready via repo so we don't need credentials/cache.
    repo.update(inst.copyWith(status: InstanceStatus.ready));
    return inst.id;
  }

  group('RuntimeRecoveryService — notice emission', () {
    test('runtime notice transitions keep their daemon log category', () {
      final root = Logger.root;
      final previousLevel = root.level;
      root.level = Level.INFO;
      addTearDown(() => root.level = previousLevel);
      final records = <LogRecord>[];
      final subscription = Logger.root.onRecord.listen(records.add);
      addTearDown(subscription.cancel);
      recovery.reportRateLimitWait(
        sessionId: 's1',
        providerInstanceId: 'p1',
        retryAfter: const Duration(seconds: 24),
        limit: 38,
      );
      final transition = records.singleWhere(
        (record) => record.message.startsWith('RuntimeNotice [waiting]'),
      );
      expect(transition.loggerName, 'RuntimeRecoveryService');
    });

    test(
      'reportRateLimitWait emits a waiting notice with limit + resume_at',
      () {
        recovery.reportRateLimitWait(
          sessionId: 's1',
          providerInstanceId: 'p1',
          retryAfter: const Duration(seconds: 24),
          limit: 38,
        );
        expect(emitted, hasLength(1));
        final payload = emitted.single;
        expect(payload['status'], equals('waiting'));
        expect(payload['reason'], equals('rate_limit'));
        expect(payload['limit']['requests_per_minute'], equals(38));
        expect(payload['resume_at'], isNotNull);
        expect(payload['actions'], contains('stop'));
      },
    );

    test('reportFailure emits blocked notice for network error', () {
      final decision = recovery.reportFailure(
        sessionId: 's1',
        reason: RuntimeFailureReason.networkError,
        providerInstanceId: 'p1',
      );
      expect(decision.noticeStatus, equals(RuntimeNoticeStatus.blocked));
      expect(emitted, hasLength(1));
      expect(emitted.single['status'], equals('blocked'));
      expect(emitted.single['reason'], equals('network_error'));
    });

    test('reportFailure prepends stop for blocked auth notice', () {
      recovery.reportFailure(
        sessionId: 's1',
        reason: RuntimeFailureReason.auth,
        providerInstanceId: 'p1',
      );
      expect(emitted.single['actions'], contains('stop'));
    });

    test('reportFailure emits fatal notice for content policy', () {
      recovery.reportFailure(
        sessionId: 's1',
        reason: RuntimeFailureReason.contentPolicyBlocked,
      );
      expect(emitted.single['status'], equals('fatal'));
    });

    test('a full local disk names storage, never the provider', () {
      final instanceId = readyInstance(
        templateId: 'opencode-go',
        name: 'OpenCodeGo',
      );

      recovery.reportFailure(
        sessionId: 's1',
        reason: RuntimeFailureReason.storageFull,
        providerInstanceId: instanceId,
        forceBlocked: true,
      );

      final payload = emitted.single;
      expect(payload['reason'], equals('storage_full'));
      expect(payload['status'], equals('blocked'));
      expect(payload['title'], equals('Storage full'));
      expect(
        payload['title'],
        isNot(contains('OpenCodeGo')),
        reason: 'a local disk failure is not a provider error',
      );
      expect(
        payload['message'],
        contains('disk is full'),
        reason: 'the message must state the real cause',
      );
      expect(
        payload['message'],
        isNot(contains('OpenCodeGo')),
        reason: 'the message must not blame the provider',
      );
      expect(payload['actions'], contains('retry'));
      expect(
        payload['actions'],
        isNot(contains('change_provider')),
        reason: 'switching providers cannot free disk space',
      );
    });

    test(
      'a scheduled automatic retry is a waiting notice, never blocked',
      () {
        // `timeout` presents as blocked by default, but the runtime has already
        // scheduled attempt 1 of 1. `blocked` would tell every observer to give
        // up on a turn the daemon is about to continue.
        recovery.reportFailure(
          sessionId: 's1',
          reason: RuntimeFailureReason.timeout,
          providerInstanceId: 'p1',
          retryAfter: const Duration(seconds: 2),
          automaticRetryScheduled: true,
          retryAttempt: 1,
          retryBudget: 1,
        );
        final payload = emitted.single;
        expect(payload['status'], equals('waiting'));
        expect(payload['reason'], equals('timeout'));
        expect(payload['retry_attempt'], equals(1));
        expect(payload['retry_budget'], equals(1));
        expect(payload['resume_at'], isNotNull);
        expect(payload['actions'], contains('stop'));
        expect(
          payload['actions'],
          isNot(contains('retry')),
          reason: 'a manual retry has nothing to resume: the attempt is '
              'already scheduled',
        );
      },
    );

    test('an exhausted retry budget is a blocked notice with no budget left', () {
      recovery.reportFailure(
        sessionId: 's1',
        reason: RuntimeFailureReason.timeout,
        providerInstanceId: 'p1',
        retryAttempt: 1,
        retryBudget: 1,
      );
      final payload = emitted.single;
      expect(payload['status'], equals('blocked'));
      expect(payload['retry_attempt'], equals(1));
      expect(payload['retry_budget'], equals(1));
      expect(payload['resume_at'], isNull);
    });

    test('clear emits a cleared notice and removes active state', () {
      recovery.reportRateLimitWait(
        sessionId: 's1',
        providerInstanceId: 'p1',
        retryAfter: const Duration(seconds: 5),
      );
      expect(recovery.hasActiveNotice('s1'), isTrue);
      recovery.clear('s1');
      expect(recovery.hasActiveNotice('s1'), isFalse);
      expect(emitted.last['status'], equals('cleared'));
    });

    test('emitResuming broadcasts a resuming notice', () {
      recovery.emitResuming(
        sessionId: 's1',
        reason: 'manual_retry',
        message: 'Retrying the last request.',
      );
      expect(emitted.single['status'], equals('resuming'));
      expect(emitted.single['reason'], equals('manual_retry'));
    });
  });

  group('RuntimeRecoveryService — durable execution transitions', () {
    void seedSession(String sessionId) {
      state.db.execute(
        '''
        INSERT INTO sessions (session_id, model, created_at, updated_at)
        VALUES (?, ?, ?, ?)
        ''',
        [sessionId, 'model-a', '2026-07-19', '2026-07-19'],
      );
    }

    test('a retry failure moves resuming work back to waiting', () {
      const sessionId = 's-resuming-wait';
      seedSession(sessionId);
      final persisted = PersistedRuntimeStateRepository.fromState(state);
      recovery.attachPersistedState(persisted);
      persisted.executionState.enqueueWorkItem(
        workItemId: 'work-resuming-wait',
        sessionId: sessionId,
        requestId: 'request-resuming-wait',
        state: SessionWorkState.resuming,
      );

      recovery.reportFailure(
        sessionId: sessionId,
        reason: RuntimeFailureReason.rateLimit,
        requestId: 'request-resuming-wait',
        providerInstanceId: 'provider-a',
        retryAfter: const Duration(seconds: 5),
      );

      expect(
        persisted.findActiveWorkItem(sessionId)?.state,
        SessionWorkState.waiting,
      );
      expect(
        persisted.executionSnapshots.getSnapshot(sessionId).state,
        SessionExecutionState.waiting,
      );
    });

    test('a scheduled automatic retry projects durable execution as waiting', () {
      const sessionId = 's-timeout-retrying';
      seedSession(sessionId);
      final persisted = PersistedRuntimeStateRepository.fromState(state);
      recovery.attachPersistedState(persisted);
      persisted.executionState.enqueueWorkItem(
        workItemId: 'work-timeout-retrying',
        sessionId: sessionId,
        requestId: 'request-timeout-retrying',
        state: SessionWorkState.running,
      );

      recovery.reportFailure(
        sessionId: sessionId,
        reason: RuntimeFailureReason.timeout,
        requestId: 'request-timeout-retrying',
        providerInstanceId: 'provider-a',
        retryAfter: const Duration(seconds: 2),
        automaticRetryScheduled: true,
        retryAttempt: 1,
        retryBudget: 1,
      );

      expect(
        persisted.findActiveWorkItem(sessionId)?.state,
        SessionWorkState.waiting,
      );
      expect(
        persisted.executionSnapshots.getSnapshot(sessionId).state,
        SessionExecutionState.waiting,
        reason:
            'a session show reader must see the retry in progress, not a stop',
      );
    });

    test('a blocking failure promotes waiting work to blocked', () {
      const sessionId = 's-waiting-blocked';
      seedSession(sessionId);
      final persisted = PersistedRuntimeStateRepository.fromState(state);
      recovery.attachPersistedState(persisted);
      persisted.executionState.enqueueWorkItem(
        workItemId: 'work-waiting-blocked',
        sessionId: sessionId,
        requestId: 'request-waiting-blocked',
        state: SessionWorkState.running,
      );
      persisted.transitionWorkItemState(
        workItemId: 'work-waiting-blocked',
        fromState: SessionWorkState.running,
        toState: SessionWorkState.waiting,
      );

      recovery.reportFailure(
        sessionId: sessionId,
        reason: RuntimeFailureReason.networkError,
        requestId: 'request-waiting-blocked',
        providerInstanceId: 'provider-a',
      );

      expect(
        persisted.findActiveWorkItem(sessionId)?.state,
        SessionWorkState.blocked,
      );
      expect(
        persisted.executionSnapshots.getSnapshot(sessionId).state,
        SessionExecutionState.blocked,
      );
    });

    test('a fatal notice projects durable execution as blocked', () {
      const sessionId = 's-running-fatal';
      seedSession(sessionId);
      final persisted = PersistedRuntimeStateRepository.fromState(state);
      recovery.attachPersistedState(persisted);
      persisted.executionState.enqueueWorkItem(
        workItemId: 'work-running-fatal',
        sessionId: sessionId,
        requestId: 'request-running-fatal',
        state: SessionWorkState.running,
      );

      recovery.reportFailure(
        sessionId: sessionId,
        reason: RuntimeFailureReason.contentPolicyBlocked,
        requestId: 'request-running-fatal',
        providerInstanceId: 'provider-a',
      );

      expect(
        persisted.findActiveWorkItem(sessionId)?.state,
        SessionWorkState.blocked,
      );
      expect(
        persisted.executionSnapshots.getSnapshot(sessionId).state,
        SessionExecutionState.blocked,
      );
      expect(
        recovery.activeNotice(sessionId)?.status,
        RuntimeNoticeStatus.fatal,
      );
    });

    test('an owned wait without a persisted store fails closed', () {
      const owner = (
        workItemId: 'work-unstored',
        runId: 'run-unstored',
        generation: 1,
      );

      expect(
        recovery.reportRateLimitWait(
          sessionId: 's-unstored',
          providerInstanceId: 'p1',
          retryAfter: const Duration(seconds: 1),
          owner: owner,
        ),
        isFalse,
      );
      expect(recovery.activeNotice('s-unstored'), isNull);
      expect(emitted, isEmpty);

      expect(
        recovery.completeRateLimitWait(sessionId: 's-unstored', owner: owner),
        isFalse,
      );
      expect(emitted, isEmpty);
    });

    test('a completed wait token refuses the wake at the grant boundary', () {
      const sessionId = 's-boundary';
      seedSession(sessionId);
      final persisted = PersistedRuntimeStateRepository.fromState(state);
      recovery.attachPersistedState(persisted);
      persisted.executionState.enqueueWorkItem(
        workItemId: 'work-boundary',
        sessionId: sessionId,
        requestId: 'request-boundary',
        state: SessionWorkState.running,
      );
      expect(
        persisted.bindRunOwnership(
          sessionId: sessionId,
          workItemId: 'work-boundary',
          runId: 'run-a',
          generation: 7,
        ),
        isTrue,
      );
      const owner = (
        workItemId: 'work-boundary',
        runId: 'run-a',
        generation: 7,
      );

      expect(
        recovery.reportRateLimitWait(
          sessionId: sessionId,
          providerInstanceId: 'provider-a',
          retryAfter: const Duration(seconds: 1),
          requestId: 'request-boundary',
          owner: owner,
        ),
        isTrue,
      );
      expect(
        persisted.findActiveWorkItem(sessionId)!.state,
        SessionWorkState.waiting,
      );

      // A provider change at the grant boundary completes this wait's token.
      recovery.abort(sessionId, runId: 'run-a');

      expect(
        recovery.completeRateLimitWait(
          sessionId: sessionId,
          requestId: 'request-boundary',
          owner: owner,
        ),
        isFalse,
        reason: 'a completed wait token must refuse the wake',
      );
      expect(
        persisted.findActiveWorkItem(sessionId)!.state,
        SessionWorkState.waiting,
        reason: 'the boundary refusal never wakes the row',
      );
    });
  });

  group('RuntimeRecoveryService — auto failover candidate selection', () {
    test('returns null when autoFailover disabled', () {
      recovery.autoFailoverEnabled = false;
      readyInstance(templateId: 'openai', name: 'OpenAI A', model: 'gpt-4o');
      final candidate = recovery.selectFailoverCandidate(
        failedInstanceId: 'nonexistent',
        requestedModelId: 'gpt-4o',
        excludedInstanceIds: const {},
      );
      expect(candidate, isNull);
    });

    test('prefers same template + same model', () {
      final a = readyInstance(templateId: 'openai', name: 'OpenAI A');
      final b = readyInstance(templateId: 'openai', name: 'OpenAI B');
      readyInstance(templateId: 'anthropic', name: 'Claude', model: 'gpt-4o');
      final candidate = recovery.selectFailoverCandidate(
        failedInstanceId: a,
        requestedModelId: 'gpt-4o',
        excludedInstanceIds: const {},
      );
      expect(candidate, isNotNull);
      expect(candidate!.id, equals(b));
      expect(candidate.templateId, equals('openai'));
    });

    test('falls back to any template with same model', () {
      final a = readyInstance(templateId: 'openai', name: 'OpenAI A');
      final other = readyInstance(
        templateId: 'anthropic',
        name: 'Claude',
        model: 'gpt-4o',
      );
      // No other openai instance with gpt-4o exists.
      final candidate = recovery.selectFailoverCandidate(
        failedInstanceId: a,
        requestedModelId: 'gpt-4o',
        excludedInstanceIds: const {},
      );
      expect(candidate, isNotNull);
      expect(candidate!.id, equals(other));
    });

    test('skips instances with allowAutoFailover=false', () {
      final a = readyInstance(templateId: 'openai', name: 'OpenAI A');
      readyInstance(
        templateId: 'openai',
        name: 'OpenAI Personal',
        model: 'gpt-4o',
        allowAutoFailover: false,
      );
      final candidate = recovery.selectFailoverCandidate(
        failedInstanceId: a,
        requestedModelId: 'gpt-4o',
        excludedInstanceIds: const {},
      );
      expect(candidate, isNull);
    });

    test('skips a chat-off instance', () {
      final a = readyInstance(templateId: 'openai', name: 'OpenAI A');
      final b = readyInstance(templateId: 'openai', name: 'OpenAI B');
      ProviderAbilityService(repo).setAbilityEnabled(
        instance: repo.findById(b)!,
        ability: ProviderAbility.chat,
        enabled: false,
      );
      final candidate = recovery.selectFailoverCandidate(
        failedInstanceId: a,
        requestedModelId: 'gpt-4o',
        excludedInstanceIds: const {},
      );
      expect(candidate, isNull);
    });

    test('skips excluded (rate-limited/exhausted) instances', () {
      final a = readyInstance(templateId: 'openai', name: 'OpenAI A');
      final b = readyInstance(templateId: 'openai', name: 'OpenAI B');
      final candidate = recovery.selectFailoverCandidate(
        failedInstanceId: a,
        requestedModelId: 'gpt-4o',
        excludedInstanceIds: {b},
      );
      expect(candidate, isNull);
    });

    test('skips non-ready instances', () {
      final a = readyInstance(templateId: 'openai', name: 'OpenAI A');
      // Create a draft instance (not ready) with the same model.
      instanceService.create(
        templateId: 'openai',
        displayName: 'OpenAI Draft',
        authMethod: ProviderAuthMethod.apiKey,
        defaultModel: 'gpt-4o',
      );
      final candidate = recovery.selectFailoverCandidate(
        failedInstanceId: a,
        requestedModelId: 'gpt-4o',
        excludedInstanceIds: const {},
      );
      expect(candidate, isNull);
    });

    test('returns null when no model match exists', () {
      final a = readyInstance(templateId: 'openai', name: 'OpenAI A');
      readyInstance(
        templateId: 'openai',
        name: 'OpenAI B',
        model: 'gpt-4o-mini',
      );
      final candidate = recovery.selectFailoverCandidate(
        failedInstanceId: a,
        requestedModelId: 'gpt-4o',
        excludedInstanceIds: const {},
      );
      expect(candidate, isNull);
    });

    test('skips a Zen candidate the one decision refuses cold', () {
      final go = readyInstance(
        templateId: 'opencode-go',
        name: 'Go A',
        model: 'gpt-6-luna',
      );
      final zen = instanceService.create(
        templateId: 'opencode-zen',
        displayName: 'Zen A',
        authMethod: ProviderAuthMethod.apiKey,
        defaultModel: 'deepseek-v4.1-flash',
      );
      // Old state or warm intent can store gpt-6-luna; cold failover must
      // still refuse the Zen replacement before claiming it.
      repo.update(
        zen.copyWith(
          status: InstanceStatus.ready,
          defaultModel: 'gpt-6-luna',
        ),
      );
      final candidate = recovery.selectFailoverCandidate(
        failedInstanceId: go,
        requestedModelId: 'gpt-6-luna',
        excludedInstanceIds: const {},
      );
      expect(candidate, isNull);
    });
  });

  group('RuntimeRecoveryService — abort + cancel token', () {
    test('cancel token exists before the first notice is emitted', () {
      final token = recovery.cancelToken('s1');
      expect(token, isA<Future<void>>());
    });

    test('abort makes the cancel token resolve', () async {
      recovery.reportRateLimitWait(
        sessionId: 's1',
        providerInstanceId: 'p1',
        retryAfter: const Duration(seconds: 5),
      );
      final token = recovery.cancelToken('s1');
      recovery.abort('s1');
      // The token should complete.
      expect(token, completes);
    });

    test('activeNotice returns the stored notice', () {
      recovery.reportRateLimitWait(
        sessionId: 's1',
        providerInstanceId: 'p1',
        retryAfter: const Duration(seconds: 5),
      );
      final notice = recovery.activeNotice('s1');
      expect(notice, isNotNull);
      expect(notice!.status, equals(RuntimeNoticeStatus.waiting));
    });

    test('waitForRetry returns false when abort cancels the wait', () async {
      final future = recovery.waitForRetry('s1', const Duration(seconds: 5));
      recovery.abort('s1');
      await expectLater(future, completion(isFalse));
    });

    test('a provider reset wait is one cancelable exact timer', () async {
      final timers = <_RecordingTimer>[];
      final scheduled = <Duration>[];
      final service = RuntimeRecoveryService(
        repo,
        ProviderRateLimiter(),
        scheduleTimer: (delay, callback) {
          scheduled.add(delay);
          final timer = _RecordingTimer(delay, callback);
          timers.add(timer);
          return timer;
        },
      );

      final future = service.waitForRetry(
        's-reset',
        const Duration(seconds: 6593),
        addJitter: false,
      );
      await Future<void>.delayed(Duration.zero);

      expect(timers, hasLength(1));
      expect(
        scheduled.single,
        const Duration(seconds: 6593),
        reason: 'the reset deadline is waited for exactly, with no jitter',
      );
      expect(timers.single.isActive, isTrue);

      service.abort('s-reset');
      await expectLater(future, completion(isFalse));
      expect(
        timers.single.isActive,
        isFalse,
        reason: 'the scheduled retry timer is canceled, not left pending',
      );
    });
  });

  group('RuntimeRecoveryService — restoreActiveNotices', () {
    test(
      'restores waiting notices into active memory and keeps blocked notices durable-only',
      () {
        final persisted = PersistedRuntimeStateRepository(state.db);
        recovery.attachPersistedState(persisted);
        final futureResume = DateTime.now().add(const Duration(minutes: 3));
        persisted.upsertNotice(
          sessionId: 's-wait',
          requestId: 'req-wait',
          status: 'waiting',
          reason: 'rateLimit',
          title: 'Wait',
          message: 'waiting',
          providerInstanceId: 'prov-wait',
          resumeAt: futureResume.toUtc().toIso8601String(),
          actions: const ['stop', 'retry', 'changeProvider'],
        );
        persisted.upsertNotice(
          sessionId: 's-block',
          requestId: 'req-block',
          status: 'blocked',
          reason: 'unknown',
          title: 'Blocked',
          message: 'blocked',
          providerInstanceId: 'prov-block',
        );

        recovery.restoreActiveNotices();

        expect(recovery.hasActiveNotice('s-wait'), isTrue);
        expect(
          recovery.activeNotice('s-wait')?.status,
          RuntimeNoticeStatus.waiting,
        );
        expect(recovery.hasActiveNotice('s-block'), isFalse);
        expect(
          recovery.activeNotice('s-wait')!.actions,
          isNot(contains(RuntimeNoticeAction.retry)),
          reason:
              'the restored wait owns an automatic attempt, so Retry is absent',
        );
        expect(recovery.cancelToken('s-wait'), isA<Future<void>>());
        expect(persisted.findNotice('s-block')?.status, equals('blocked'));
      },
    );

    test(
      'an overdue restored wait is claimed once by its durable owner only',
      () async {
        final persisted = PersistedRuntimeStateRepository(state.db);
        final timers = <_RecordingTimer>[];
        final service = RuntimeRecoveryService(
          repo,
          ProviderRateLimiter(),
          scheduleTimer: (delay, callback) {
            final timer = _RecordingTimer(delay, callback);
            timers.add(timer);
            return timer;
          },
        )..attachPersistedState(persisted);
        var claims = 0;
        service.attachResumeHandler((notice) async {
          claims++;
        });

        // An overdue wait whose durable work is owned by another run is not
        // claimed by this notice.
        _seedSession(state, 's-owned');
        persisted.insertWorkItem(
          SessionWorkItem(
            workItemId: 'work-owned',
            sessionId: 's-owned',
            requestId: 'req-owned',
            sequence: 1,
            attempt: 0,
            state: SessionWorkState.waiting,
            continuationMetadata: const {'owner_run_id': 'other-run'},
            createdAt: DateTime.now(),
            updatedAt: DateTime.now(),
          ),
        );
        persisted.upsertNotice(
          sessionId: 's-owned',
          requestId: 'req-owned',
          runId: 'run-owned',
          status: 'waiting',
          reason: 'rateLimit',
          title: 'Wait',
          message: 'waiting',
          providerInstanceId: 'prov-owned',
          resumeAt: DateTime.now()
              .subtract(const Duration(seconds: 1))
              .toUtc()
              .toIso8601String(),
          waitKind: RuntimeNotice.waitKindUsageWindowReset,
        );

        service.restoreActiveNotices();
        await timers.last.fire();
        expect(claims, 0, reason: 'a different run owns the waiting work');

        // The same wait with its real owner is claimed exactly once, even if a
        // restored callback fires again.
        persisted.updateWorkItem(
          persisted.findWorkItem('work-owned')!.copyWith(
            continuationMetadata: const {'owner_run_id': 'run-owned'},
          ),
        );
        await timers.last.fire();
        await timers.last.fire();
        expect(claims, 1, reason: 'an overdue wait is claimed once');
      },
    );

    test(
      'a restored wait that fires before its deadline reschedules instead of claiming',
      () async {
        final persisted = PersistedRuntimeStateRepository(state.db);
        final timers = <_RecordingTimer>[];
        final service = RuntimeRecoveryService(
          repo,
          ProviderRateLimiter(),
          scheduleTimer: (delay, callback) {
            final timer = _RecordingTimer(delay, callback);
            timers.add(timer);
            return timer;
          },
        )..attachPersistedState(persisted);
        var claims = 0;
        service.attachResumeHandler((notice) async {
          claims++;
        });
        _seedSession(state, 's-early');
        persisted.insertWorkItem(
          SessionWorkItem(
            workItemId: 'work-early',
            sessionId: 's-early',
            requestId: 'req-early',
            sequence: 1,
            attempt: 0,
            state: SessionWorkState.waiting,
            continuationMetadata: const {'owner_run_id': 'run-early'},
            createdAt: DateTime.now(),
            updatedAt: DateTime.now(),
          ),
        );
        persisted.upsertNotice(
          sessionId: 's-early',
          requestId: 'req-early',
          runId: 'run-early',
          status: 'waiting',
          reason: 'rateLimit',
          title: 'Wait',
          message: 'waiting',
          providerInstanceId: 'prov-early',
          resumeAt: DateTime.now()
              .add(const Duration(minutes: 5))
              .toUtc()
              .toIso8601String(),
        );

        service.restoreActiveNotices();
        final first = timers.last;
        // The callback fires early: the deadline is rechecked before claiming.
        await first.fire();
        expect(claims, 0);
        expect(
          timers.length,
          greaterThan(1),
          reason: 'the wait is rescheduled for its remaining interval',
        );
      },
    );

    test(
      'a scheduled retry keeps its attempt counters across a restart',
      () {
        final persisted = PersistedRuntimeStateRepository(state.db);
        recovery.attachPersistedState(persisted);
        recovery.reportFailure(
          sessionId: 's-counter',
          reason: RuntimeFailureReason.upstreamRateLimit,
          requestId: 'req-counter',
          providerInstanceId: readyInstance(
            templateId: 'openai',
            name: 'OpenCodeGo',
          ),
          retryAfter: const Duration(seconds: 30),
          automaticRetryScheduled: true,
          retryAttempt: 1,
          retryBudget: 3,
          providerMessage: 'Provider is busy.',
        );

        final row = persisted.findNotice('s-counter');
        expect(row, isNotNull);
        expect(row!.status, 'waiting');
        expect(
          row.retryAttempt,
          1,
          reason:
              'the durable row is what a restarted daemon reads back; without '
              'the counters every observer loses `retrying (n/N)`',
        );
        expect(row.retryBudget, 3);
        expect(row.toPayload()['retry_attempt'], 1);
        expect(row.toPayload()['retry_budget'], 3);
        expect(row.toPayload()['provider_message'], 'Provider is busy.');

        // A restart: a fresh service over the same durable store.
        final restarted = RuntimeRecoveryService(
          repo,
          ProviderRateLimiter(),
          noticeSink: emitted.add,
          autoFailoverEnabled: true,
        );
        restarted.attachPersistedState(persisted);
        restarted.restoreActiveNotices();

        final restored = restarted.activeNotice('s-counter');
        expect(restored, isNotNull);
        expect(restored!.status, RuntimeNoticeStatus.waiting);
        expect(restored.retryAttempt, 1);
        expect(restored.retryBudget, 3);
        expect(restored.isAutomaticRetryPending, isTrue);
        expect(restored.toPayload()['retry_attempt'], 1);
        expect(restored.toPayload()['retry_budget'], 3);
        expect(
          restored.providerMessage,
          'Provider is busy.',
          reason:
              'the split body survives the restart, so the Client never falls '
              'back to the English retry sentence',
        );
        restarted.clear('s-counter');
      },
    );

    test(
      'future resume_at restores provider cooldown and past resume_at becomes immediately eligible',
      () {
        final persisted = PersistedRuntimeStateRepository(state.db);
        final limiter = ProviderRateLimiter();
        recovery = RuntimeRecoveryService(
          repo,
          limiter,
          noticeSink: emitted.add,
          autoFailoverEnabled: true,
        );
        recovery.attachPersistedState(persisted);

        final futureResume = DateTime.now().add(const Duration(seconds: 30));
        final pastResume = DateTime.now().subtract(const Duration(seconds: 30));
        persisted.upsertNotice(
          sessionId: 's-future',
          requestId: 'req-future',
          status: 'waiting',
          reason: 'rateLimit',
          title: 'Future wait',
          message: 'wait',
          providerInstanceId: 'prov-future',
          resumeAt: futureResume.toUtc().toIso8601String(),
        );
        persisted.upsertNotice(
          sessionId: 's-past',
          requestId: 'req-past',
          status: 'waiting',
          reason: 'rateLimit',
          title: 'Past wait',
          message: 'wait',
          providerInstanceId: 'prov-past',
          resumeAt: pastResume.toUtc().toIso8601String(),
        );

        recovery.restoreActiveNotices();

        final futurePermit = limiter.tryAcquire('prov-future', 1);
        expect(futurePermit.granted, isFalse);
        expect(futurePermit.retryAfter, greaterThan(Duration.zero));

        final pastPermit = limiter.tryAcquire('prov-past', 1);
        expect(pastPermit.granted, isTrue);
      },
    );

    test(
      'restored future waiting notice triggers the auto-resume callback',
      () async {
        final persisted = PersistedRuntimeStateRepository(state.db);
        recovery.attachPersistedState(persisted);

        final resumed = <String>[];
        recovery.attachResumeHandler((notice) async {
          resumed.add(notice.sessionId);
        });

        final soon = DateTime.now().add(const Duration(milliseconds: 30));
        persisted.upsertNotice(
          sessionId: 's-auto-future',
          requestId: 'req-auto-future',
          status: 'waiting',
          reason: 'rateLimit',
          title: 'Wait',
          message: 'waiting',
          providerInstanceId: 'prov-auto-future',
          resumeAt: soon.toUtc().toIso8601String(),
        );
        _seedSession(state, 's-auto-future');
        persisted.insertWorkItem(
          SessionWorkItem(
            workItemId: 'work-auto-future',
            sessionId: 's-auto-future',
            requestId: 'req-auto-future',
            sequence: 1,
            attempt: 0,
            state: SessionWorkState.waiting,
            createdAt: DateTime.now(),
            updatedAt: DateTime.now(),
          ),
        );

        recovery.restoreActiveNotices();
        await Future<void>.delayed(const Duration(milliseconds: 80));

        expect(resumed, equals(['s-auto-future']));
      },
    );

    test(
      'restored past waiting notice triggers the auto-resume callback once',
      () async {
        final persisted = PersistedRuntimeStateRepository(state.db);
        recovery.attachPersistedState(persisted);

        final resumed = <String>[];
        recovery.attachResumeHandler((notice) async {
          resumed.add(notice.sessionId);
        });

        final past = DateTime.now().subtract(const Duration(seconds: 1));
        persisted.upsertNotice(
          sessionId: 's-auto-past',
          requestId: 'req-auto-past',
          status: 'waiting',
          reason: 'rateLimit',
          title: 'Wait',
          message: 'waiting',
          providerInstanceId: 'prov-auto-past',
          resumeAt: past.toUtc().toIso8601String(),
        );
        _seedSession(state, 's-auto-past');
        persisted.insertWorkItem(
          SessionWorkItem(
            workItemId: 'work-auto-past',
            sessionId: 's-auto-past',
            requestId: 'req-auto-past',
            sequence: 1,
            attempt: 0,
            state: SessionWorkState.waiting,
            createdAt: DateTime.now(),
            updatedAt: DateTime.now(),
          ),
        );

        recovery.restoreActiveNotices();
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(resumed, equals(['s-auto-past']));
      },
    );

    test(
      'a usage-window admission notice carries the typed hold deadline',
      () async {
        final base = DateTime.utc(2026, 12, 17, 12);
        var clock = base;
        final limiter = ProviderRateLimiter(now: () => clock);
        final service = RuntimeRecoveryService(
          repo,
          limiter,
          autoFailoverEnabled: false,
          now: () => clock,
        );
        final held = base.add(const Duration(seconds: 6593));
        limiter.recordUsageHoldUntil('prov-window', held);
        // An owned wait requires the durable store that owns the turn.
        final persisted = PersistedRuntimeStateRepository(state.db);
        service.attachPersistedState(persisted);
        _seedSession(state, 's-admit');
        persisted.insertWorkItem(
          SessionWorkItem(
            workItemId: 'work-admit',
            sessionId: 's-admit',
            requestId: 'req-admit',
            sequence: 1,
            attempt: 0,
            state: SessionWorkState.running,
            continuationMetadata: const {
              'owner_run_id': 'run-admit',
              'owner_generation': 1,
            },
            createdAt: base,
            updatedAt: base,
          ),
        );

        service.reportRateLimitWait(
          sessionId: 's-admit',
          providerInstanceId: 'prov-window',
          retryAfter: const Duration(seconds: 6593),
          usageHoldUntil: held,
          requestId: 'req-admit',
          owner: (
            workItemId: 'work-admit',
            runId: 'run-admit',
            generation: 1,
          ),
        );

        final notice = service.activeNotice('s-admit')!;
        expect(notice.status, RuntimeNoticeStatus.waiting);
        expect(notice.waitKind, RuntimeNotice.waitKindUsageWindowReset);
        expect(notice.resumeAt!.toUtc(), held);
        expect(notice.message, isNot(contains('Continuing automatically in')));
        expect(notice.limit, isNull);
      },
    );

    test(
      'a restored usage-window wait adopts the absolute hold instant',
      () {
        final persisted = PersistedRuntimeStateRepository(state.db);
        final base = DateTime.utc(2026, 12, 17, 12);
        var clock = base;
        final limiter = ProviderRateLimiter(
          now: () => clock,
          holdRepository: ProviderDispatchHoldRepository(
            state.db,
            now: () => clock,
          ),
        );
        final timers = <_RecordingTimer>[];
        final service = RuntimeRecoveryService(
          repo,
          limiter,
          autoFailoverEnabled: false,
          now: () => clock,
          scheduleTimer: (delay, callback) {
            final timer = _RecordingTimer(delay, callback);
            timers.add(timer);
            return timer;
          },
        )..attachPersistedState(persisted);
        service.attachResumeHandler((_) async {});
        _seedSession(state, 's-window');
        final stored = base.add(const Duration(seconds: 7000));
        limiter.recordUsageHoldUntil('prov-window', stored);
        persisted.upsertNotice(
          sessionId: 's-window',
          requestId: 'req-window',
          runId: 'run-window',
          status: 'waiting',
          reason: 'rateLimit',
          title: 'Wait',
          message: 'waiting',
          providerInstanceId: 'prov-window',
          resumeAt: base
              .add(const Duration(seconds: 6593))
              .toUtc()
              .toIso8601String(),
          waitKind: RuntimeNotice.waitKindUsageWindowReset,
        );

        service.restoreActiveNotices();

        expect(
          service.activeNotice('s-window')!.resumeAt!.toUtc(),
          stored,
          reason: 'the visible deadline is the canonical hold instant',
        );
        expect(
          timers.single.duration,
          const Duration(seconds: 7000),
          reason: 'the restored timer waits for the absolute hold instant',
        );
        expect(limiter.usageHoldUntil('prov-window'), stored);
      },
    );

    test(
      'a compaction-owned wait stays out of the store when its hold extends',
      () {
        final persisted = PersistedRuntimeStateRepository(state.db);
        final base = DateTime.utc(2026, 12, 17, 12);
        final limiter = ProviderRateLimiter(now: () => base);
        final service = RuntimeRecoveryService(
          repo,
          limiter,
          autoFailoverEnabled: false,
          now: () => base,
        )..attachPersistedState(persisted);
        _seedSession(state, 's-compact-hold');
        final initial = base.add(const Duration(seconds: 30));
        service.reportRateLimitWait(
          sessionId: 's-compact-hold',
          providerInstanceId: 'prov-compact-hold',
          retryAfter: const Duration(seconds: 30),
          usageHoldUntil: initial,
          compactionId: 'comp-hold-1',
        );
        expect(service.activeNotice('s-compact-hold')?.runId, 'comp-hold-1');
        expect(persisted.findNotice('s-compact-hold'), isNull);

        final extended = base.add(const Duration(seconds: 90));
        service.recordUsageHoldUntil('prov-compact-hold', extended);

        expect(
          service.activeNotice('s-compact-hold')?.resumeAt?.toUtc(),
          extended,
        );
        expect(
          persisted.findNotice('s-compact-hold'),
          isNull,
          reason: 'a restart must not restore a compaction wait',
        );
      },
    );

    test(
      'a restored callback publishes a hold extension before waking',
      () async {
        final persisted = PersistedRuntimeStateRepository(state.db);
        final base = DateTime.utc(2026, 12, 17, 12);
        var clock = base;
        final limiter = ProviderRateLimiter(
          now: () => clock,
          holdRepository: ProviderDispatchHoldRepository(
            state.db,
            now: () => clock,
          ),
        );
        final timers = <_RecordingTimer>[];
        final service = RuntimeRecoveryService(
          repo,
          limiter,
          autoFailoverEnabled: false,
          now: () => clock,
          scheduleTimer: (delay, callback) {
            final timer = _RecordingTimer(delay, callback);
            timers.add(timer);
            return timer;
          },
        )..attachPersistedState(persisted);
        final wakes = <String?>[];
        service.attachResumeHandler((notice) async {
          wakes.add(notice.runId);
        });
        _seedSession(state, 's-ext');
        final initial = base.add(const Duration(seconds: 30));
        limiter.recordUsageHoldUntil('prov-ext', initial);
        persisted.upsertNotice(
          sessionId: 's-ext',
          requestId: 'req-ext',
          runId: 'run-ext',
          status: 'waiting',
          reason: 'rateLimit',
          title: 'Wait',
          message: 'waiting',
          providerInstanceId: 'prov-ext',
          resumeAt: initial.toUtc().toIso8601String(),
          waitKind: RuntimeNotice.waitKindUsageWindowReset,
        );
        service.restoreActiveNotices();
        final restoredTimer = timers.single;
        expect(restoredTimer.duration, const Duration(seconds: 30));

        // Another session extends the provider hold after bootstrap.
        final extended = base.add(const Duration(seconds: 90));
        clock = base.add(const Duration(seconds: 10));
        limiter.recordUsageHoldUntil('prov-ext', extended);

        clock = initial;
        await restoredTimer.fire();
        expect(wakes, isEmpty, reason: 'the hold was extended');
        expect(
          service.activeNotice('s-ext')!.resumeAt!.toUtc(),
          extended,
          reason: 'the visible deadline names the extended instant',
        );
        final row = persisted.findNotice('s-ext');
        expect(DateTime.parse(row!.resumeAt!).toUtc(), extended);
        expect(timers.last.duration, const Duration(seconds: 60));

        clock = extended;
        await timers.last.fire();
        expect(wakes, equals(['run-ext']));
      },
    );

    test(
      'a stale restored callback never claims a replaced run',
      () async {
        final persisted = PersistedRuntimeStateRepository(state.db);
        final base = DateTime.utc(2026, 12, 17, 12);
        var clock = base;
        final timers = <_RecordingTimer>[];
        final service = RuntimeRecoveryService(
          repo,
          ProviderRateLimiter(now: () => clock),
          autoFailoverEnabled: false,
          now: () => clock,
          scheduleTimer: (delay, callback) {
            final timer = _RecordingTimer(delay, callback);
            timers.add(timer);
            return timer;
          },
        )..attachPersistedState(persisted);
        final claimed = <String?>[];
        service.attachResumeHandler((notice) async {
          claimed.add(notice.runId);
        });
        _seedSession(state, 's-stale');
        final work = SessionWorkItem(
          workItemId: 'work-stale',
          sessionId: 's-stale',
          requestId: 'req-stale',
          sequence: 1,
          attempt: 0,
          state: SessionWorkState.waiting,
          continuationMetadata: const {'owner_run_id': 'run-old'},
          createdAt: base,
          updatedAt: base,
        );
        persisted.insertWorkItem(work);
        persisted.upsertNotice(
          sessionId: 's-stale',
          requestId: 'req-stale',
          runId: 'run-old',
          status: 'waiting',
          reason: 'rateLimit',
          title: 'Wait',
          message: 'waiting',
          providerInstanceId: 'prov-stale',
          resumeAt: base
              .add(const Duration(seconds: 6593))
              .toUtc()
              .toIso8601String(),
        );
        service.restoreActiveNotices();
        final oldTimer = timers.single;

        // The same session now waits on a replacement run with its own
        // deadline and durable ownership.
        persisted.updateWorkItem(
          work.copyWith(
            continuationMetadata: const {'owner_run_id': 'run-new'},
          ),
        );
        service.beginRun('s-stale', 'run-new');
        service.reportFailure(
          sessionId: 's-stale',
          reason: RuntimeFailureReason.rateLimit,
          providerInstanceId: 'prov-stale',
          requestId: 'req-stale',
          runId: 'run-new',
          retryAfter: const Duration(seconds: 3000),
          resumeAt: base.add(const Duration(seconds: 3000)),
          automaticRetryScheduled: true,
          retryAttempt: 1,
          retryBudget: 3,
        );

        clock = base.add(const Duration(seconds: 6593));
        await oldTimer.fire();
        expect(
          claimed,
          isEmpty,
          reason: 'the old callback is bound to the run it was restored for',
        );
        expect(timers.length, 2, reason: 'the replacement wait reschedules');

        await timers.last.fire();
        expect(claimed, equals(['run-new']));
      },
    );
  });
}

/// A timer whose firing is driven by the test, so cancellation and duration are
/// observable without waiting through real time.
class _RecordingTimer implements Timer {
  final Duration duration;
  final void Function() _callback;
  bool _active = true;
  int _tick = 0;

  _RecordingTimer(this.duration, this._callback);

  @override
  bool get isActive => _active;

  @override
  int get tick => _tick;

  @override
  void cancel() {
    _active = false;
  }

  Future<void> fire() async {
    if (!_active) return;
    _tick += 1;
    _callback();
    await Future<void>.delayed(Duration.zero);
  }
}
