import 'dart:io';

import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/compaction/compaction.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/compaction_boundary_repository.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/db/session_history_revision_repository.dart';
import 'package:sanad_agent/evolution/models/session_execution_snapshot.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/interfaces/runtime/session_queue_coordinator.dart';
import 'package:sanad_agent/interfaces/runtime/session_recovery_restorer.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:test/test.dart';
import '../support/isolated_sanad_test_home.dart';

RouteSignature _route() => const RouteSignature(
  providerInstanceId: 'provider-1',
  templateId: 'openai',
  protocol: 'openai_compatible',
  normalizedBaseUrl: 'https://api.example.com/v1',
  modelId: 'gpt-4o',
  configRevision: 1,
  credentialRevision: 1,
);

CompactionCandidate _candidate({
  required String id,
  required CompactionHistoryRevision revision,
}) {
  const summary = CompactionInternalSummary(
    currentGoal: 'Goal',
    remainingWork: 'Work left',
  );
  return CompactionCandidate(
    compactionId: id,
    sessionId: 'session-restart',
    trigger: CompactionTrigger.auto,
    sourceRevision: revision,
    sourceRange: CompactionMessageRange(
      start: const CompactionMessageIdentity(1),
      end: const CompactionMessageIdentity(1),
    ),
    retainedTailRange: CompactionMessageRange(
      start: const CompactionMessageIdentity(2),
      end: const CompactionMessageIdentity(3),
    ),
    internalSummary: summary,
    continuityResult: CompactionContinuityResult.fromSummary(summary),
    metrics: CompactionMetrics(
      contextWindowTokens: 128_000,
      estimatedRequestTokensBefore: 90_000,
      estimatedRequestTokensAfter: 20_000,
      retainedTailTokens: 5_000,
    ),
    routeSignature: _route(),
  );
}

void main() {
  useIsolatedSanadStateRoot();
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('compaction-restart-test');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('completed boundary survives database reopen for history parity', () {
    final state = AgentStateDatabase.atPath(tempDir.path);
    final sessions = SessionDB.fromState(state);
    final revisions = SessionHistoryRevisionRepository(state);
    final boundaries = CompactionBoundaryRepository(state, revisions);
    final now = DateTime.utc(2026, 8, 29);
    sessions.saveSession(
      SessionState(
        sessionId: 'session-restart',
        model: 'gpt-4o',
        createdAt: now,
        updatedAt: now,
        lastUserMessageAt: now,
      ),
    );
    sessions.replaceMessages('session-restart', [
      Message(role: MessageRole.user, content: 'one'),
      Message(role: MessageRole.assistant, content: 'two'),
      Message(role: MessageRole.user, content: 'three'),
    ]);

    final startedAt = DateTime.utc(2026, 8, 29, 1);
    final claim = boundaries.tryClaim(
      compactionId: 'cmp-restart',
      sessionId: 'session-restart',
      trigger: CompactionTrigger.auto,
      sourceRange: CompactionMessageRange(
        start: const CompactionMessageIdentity(1),
        end: const CompactionMessageIdentity(1),
      ),
      retainedTailRange: CompactionMessageRange(
        start: const CompactionMessageIdentity(2),
        end: const CompactionMessageIdentity(3),
      ),
      routeSignature: _route(),
      startedAt: startedAt,
    );
    boundaries.completeStarted(
      candidate: _candidate(
        id: 'cmp-restart',
        revision: claim.record!.sourceHistoryRevision,
      ),
      startedAt: startedAt,
      completedAt: DateTime.utc(2026, 8, 29, 2),
    );
    state.dispose();

    final reopened = AgentStateDatabase.atPath(tempDir.path);
    addTearDown(reopened.dispose);
    final reopenedBoundaries = CompactionBoundaryRepository(
      reopened,
      SessionHistoryRevisionRepository(reopened),
    );

    final lifecycle = reopenedBoundaries.listLifecycleForSession(
      'session-restart',
    );
    expect(lifecycle, hasLength(1));
    expect(lifecycle.single.status, CompactionStatus.completed);
    expect(lifecycle.single.compactionId, 'cmp-restart');
    expect(lifecycle.single.internalSummary?.currentGoal, 'Goal');
  });

  test('reopen converts an unactivated started row to interrupted failure', () {
    final state = AgentStateDatabase.atPath(tempDir.path);
    final sessions = SessionDB.fromState(state);
    final boundaries = CompactionBoundaryRepository(
      state,
      SessionHistoryRevisionRepository(state),
    );
    final now = DateTime.utc(2026, 8, 29);
    sessions.saveSession(
      SessionState(
        sessionId: 'session-restart',
        model: 'gpt-4o',
        createdAt: now,
        updatedAt: now,
        lastUserMessageAt: now,
      ),
    );
    sessions.replaceMessages('session-restart', [
      Message(role: MessageRole.user, content: 'one'),
      Message(role: MessageRole.assistant, content: 'two'),
      Message(role: MessageRole.user, content: 'three'),
    ]);
    boundaries.tryClaim(
      compactionId: 'cmp-interrupted-restart',
      sessionId: 'session-restart',
      trigger: CompactionTrigger.auto,
      sourceRange: CompactionMessageRange(
        start: const CompactionMessageIdentity(1),
        end: const CompactionMessageIdentity(1),
      ),
      retainedTailRange: CompactionMessageRange(
        start: const CompactionMessageIdentity(2),
        end: const CompactionMessageIdentity(3),
      ),
      routeSignature: _route(),
      startedAt: now,
    );
    state.dispose();

    final reopened = AgentStateDatabase.atPath(tempDir.path);
    addTearDown(reopened.dispose);
    final reopenedBoundaries = CompactionBoundaryRepository(
      reopened,
      SessionHistoryRevisionRepository(reopened),
    );
    reopenedBoundaries.recoverInterruptedStartedOperations(
      completedAt: now.add(const Duration(seconds: 1)),
    );

    final row = reopenedBoundaries.findById('cmp-interrupted-restart');
    expect(row?.status, CompactionStatus.failed);
    expect(row?.failureReason, CompactionFailureReason.interrupted);
    expect(
      reopenedBoundaries.findLatestCompletedForSession('session-restart'),
      isNull,
    );
  });

  group('startup repair of stale compaction snapshots', () {
    SessionRecoveryRestorer createRestorer(
      PersistedRuntimeStateRepository store, {
      SessionQueueCoordinator? queueCoordinator,
    }) {
      final queue =
          queueCoordinator ??
          SessionQueueCoordinator(
            getPersistedState: () => store,
            defaultModelForProvider: (_) => null,
          );
      return SessionRecoveryRestorer(
        getPersistedState: () => store,
        queueCoordinator: queue,
        canDrainQueue: (_) => false,
        suspendedEvents: <String, SuspendedRun>{},
        busySessions: <String>{},
        listAwaitingSuspensions: () async => const [],
        runTurnCallback:
            ({
              required event,
              required turnRequest,
              required agentRunner,
              required isResume,
            }) async {},
        resumeSuspendedCallback: (_) async {},
      );
    }

    void seedSession(AgentStateDatabase state, String sessionId) {
      final sessions = SessionDB.fromState(state);
      final now = DateTime.utc(2026, 8, 29);
      sessions.saveSession(
        SessionState(
          sessionId: sessionId,
          model: 'gpt-4o',
          createdAt: now,
          updatedAt: now,
          lastUserMessageAt: now,
        ),
      );
      sessions.replaceMessages(sessionId, [
        Message(role: MessageRole.user, content: 'one'),
        Message(role: MessageRole.assistant, content: 'two'),
        Message(role: MessageRole.user, content: 'three'),
      ]);
    }

    tearDown(() async {
      await getIt.reset();
    });

    for (final withQueued in [false, true]) {
      final queueLabel = withQueued ? 'with queued work' : 'without queued work';

      test(
        'repairs stale running snapshot before claim $queueLabel',
        () async {
          final state = AgentStateDatabase.atPath(tempDir.path);
          seedSession(state, 'session-restart');
          final store = PersistedRuntimeStateRepository.fromState(state);
          if (withQueued) {
            store.executionState.enqueueWorkItem(
              workItemId: 'q-1',
              sessionId: 'session-restart',
              requestId: 'req-q-1',
              payload: const {'message': 'queued follow-up'},
            );
          }
          store.executionSnapshots.updateSnapshot(
            sessionId: 'session-restart',
            state: SessionExecutionState.running,
            requestId: 'compact-before-claim',
            turnStartedAt: DateTime.utc(2026, 8, 29, 1),
          );
          state.dispose();

          final reopened = AgentStateDatabase.atPath(tempDir.path);
          addTearDown(reopened.dispose);
          final reopenedStore = PersistedRuntimeStateRepository.fromState(
            reopened,
          );
          final reopenedBoundaries = CompactionBoundaryRepository(
            reopened,
            SessionHistoryRevisionRepository(reopened),
          );
          getIt.allowReassignment = true;
          getIt.registerSingleton<CompactionBoundaryRepository>(
            reopenedBoundaries,
          );

          final queue = SessionQueueCoordinator(
            getPersistedState: () => reopenedStore,
            defaultModelForProvider: (_) => null,
          );
          await createRestorer(reopenedStore, queueCoordinator: queue)
              .restorePersistedState();

          final snapshot = reopenedStore.executionSnapshots.getSnapshot(
            'session-restart',
          );
          expect(
            snapshot.state,
            withQueued
                ? SessionExecutionState.queued
                : SessionExecutionState.idle,
          );
          expect(snapshot.workItemId, withQueued ? 'q-1' : isNull);
          expect(snapshot.requestId, withQueued ? 'req-q-1' : isNull);
          expect(
            queue.getQueuedEvents('session-restart'),
            hasLength(withQueued ? 1 : 0),
          );
          expect(
            reopenedBoundaries.listLifecycleForSession('session-restart'),
            isEmpty,
          );
        },
      );

      test(
        'repairs stale running snapshot after claim $queueLabel',
        () async {
          final state = AgentStateDatabase.atPath(tempDir.path);
          seedSession(state, 'session-restart');
          final store = PersistedRuntimeStateRepository.fromState(state);
          final boundaries = CompactionBoundaryRepository(
            state,
            SessionHistoryRevisionRepository(state),
          );
          final now = DateTime.utc(2026, 8, 29, 1);
          boundaries.tryClaim(
            compactionId: 'cmp-claimed',
            sessionId: 'session-restart',
            trigger: CompactionTrigger.manual,
            sourceRange: CompactionMessageRange(
              start: const CompactionMessageIdentity(1),
              end: const CompactionMessageIdentity(1),
            ),
            retainedTailRange: CompactionMessageRange(
              start: const CompactionMessageIdentity(2),
              end: const CompactionMessageIdentity(3),
            ),
            routeSignature: _route(),
            startedAt: now,
          );
          if (withQueued) {
            store.executionState.enqueueWorkItem(
              workItemId: 'q-after-claim',
              sessionId: 'session-restart',
              requestId: 'req-q-after-claim',
              payload: const {'message': 'queued after claim'},
            );
          }
          store.executionSnapshots.updateSnapshot(
            sessionId: 'session-restart',
            state: SessionExecutionState.running,
            requestId: 'compact-after-claim',
            turnStartedAt: now,
          );
          state.dispose();

          final reopened = AgentStateDatabase.atPath(tempDir.path);
          addTearDown(reopened.dispose);
          final reopenedStore = PersistedRuntimeStateRepository.fromState(
            reopened,
          );
          final reopenedBoundaries = CompactionBoundaryRepository(
            reopened,
            SessionHistoryRevisionRepository(reopened),
          );
          getIt.allowReassignment = true;
          getIt.registerSingleton<CompactionBoundaryRepository>(
            reopenedBoundaries,
          );

          final queue = SessionQueueCoordinator(
            getPersistedState: () => reopenedStore,
            defaultModelForProvider: (_) => null,
          );
          await createRestorer(reopenedStore, queueCoordinator: queue)
              .restorePersistedState();

          final row = reopenedBoundaries.findById('cmp-claimed');
          expect(row?.status, CompactionStatus.failed);
          expect(row?.failureReason, CompactionFailureReason.interrupted);
          final snapshot = reopenedStore.executionSnapshots.getSnapshot(
            'session-restart',
          );
          expect(
            snapshot.state,
            withQueued
                ? SessionExecutionState.queued
                : SessionExecutionState.idle,
          );
          expect(snapshot.workItemId, withQueued ? 'q-after-claim' : isNull);
          expect(
            queue.getQueuedEvents('session-restart'),
            hasLength(withQueued ? 1 : 0),
          );
        },
      );

      test(
        'repairs stale snapshot after terminal commit before publication $queueLabel',
        () async {
          final state = AgentStateDatabase.atPath(tempDir.path);
          seedSession(state, 'session-restart');
          seedSession(state, 'session-cancelled');
          final store = PersistedRuntimeStateRepository.fromState(state);
          final boundaries = CompactionBoundaryRepository(
            state,
            SessionHistoryRevisionRepository(state),
          );
          final startedAt = DateTime.utc(2026, 8, 29, 1);
          final completedClaim = boundaries.tryClaim(
            compactionId: 'cmp-completed',
            sessionId: 'session-restart',
            trigger: CompactionTrigger.manual,
            sourceRange: CompactionMessageRange(
              start: const CompactionMessageIdentity(1),
              end: const CompactionMessageIdentity(1),
            ),
            retainedTailRange: CompactionMessageRange(
              start: const CompactionMessageIdentity(2),
              end: const CompactionMessageIdentity(3),
            ),
            routeSignature: _route(),
            startedAt: startedAt,
          );
          boundaries.completeStarted(
            candidate: _candidate(
              id: 'cmp-completed',
              revision: completedClaim.record!.sourceHistoryRevision,
            ),
            startedAt: startedAt,
            completedAt: startedAt.add(const Duration(seconds: 2)),
          );
          boundaries.tryClaim(
            compactionId: 'cmp-cancelled',
            sessionId: 'session-cancelled',
            trigger: CompactionTrigger.manual,
            sourceRange: CompactionMessageRange(
              start: const CompactionMessageIdentity(1),
              end: const CompactionMessageIdentity(1),
            ),
            retainedTailRange: CompactionMessageRange(
              start: const CompactionMessageIdentity(2),
              end: const CompactionMessageIdentity(3),
            ),
            routeSignature: _route(),
            startedAt: startedAt,
          );
          boundaries.cancelStarted(
            compactionId: 'cmp-cancelled',
            cancelledAt: startedAt.add(const Duration(seconds: 1)),
          );
          if (withQueued) {
            store.executionState.enqueueWorkItem(
              workItemId: 'q-completed',
              sessionId: 'session-restart',
              requestId: 'req-q-completed',
              payload: const {'message': 'queued after complete'},
            );
            store.executionState.enqueueWorkItem(
              workItemId: 'q-cancelled',
              sessionId: 'session-cancelled',
              requestId: 'req-q-cancelled',
              payload: const {'message': 'queued after cancel'},
            );
          }
          store.executionSnapshots.updateSnapshot(
            sessionId: 'session-restart',
            state: SessionExecutionState.running,
            requestId: 'cmp-req-completed',
            turnStartedAt: startedAt,
          );
          store.executionSnapshots.updateSnapshot(
            sessionId: 'session-cancelled',
            state: SessionExecutionState.stopping,
            requestId: 'cmp-req-cancelled',
            turnStartedAt: startedAt,
          );
          state.dispose();

          final reopened = AgentStateDatabase.atPath(tempDir.path);
          addTearDown(reopened.dispose);
          final reopenedStore = PersistedRuntimeStateRepository.fromState(
            reopened,
          );
          final reopenedBoundaries = CompactionBoundaryRepository(
            reopened,
            SessionHistoryRevisionRepository(reopened),
          );
          getIt.allowReassignment = true;
          getIt.registerSingleton<CompactionBoundaryRepository>(
            reopenedBoundaries,
          );

          await createRestorer(reopenedStore).restorePersistedState();

          expect(
            reopenedBoundaries.findById('cmp-completed')?.status,
            CompactionStatus.completed,
          );
          expect(
            reopenedBoundaries.findLatestCompletedForSession('session-restart')
                ?.compactionId,
            'cmp-completed',
          );
          expect(
            reopenedBoundaries.findById('cmp-cancelled')?.status,
            CompactionStatus.cancelled,
          );
          expect(
            reopenedStore.executionSnapshots
                .getSnapshot('session-restart')
                .state,
            withQueued
                ? SessionExecutionState.queued
                : SessionExecutionState.idle,
          );
          expect(
            reopenedStore.executionSnapshots
                .getSnapshot('session-cancelled')
                .state,
            withQueued
                ? SessionExecutionState.queued
                : SessionExecutionState.idle,
          );
        },
      );
    }

    test(
      'repairs non-idle snapshot without work items and leaves durable active owner untouched',
      () async {
        final state = AgentStateDatabase.atPath(tempDir.path);
        seedSession(state, 'session-snapshot-only');
        seedSession(state, 'session-owned');
        final store = PersistedRuntimeStateRepository.fromState(state);
        final startedAt = DateTime.utc(2026, 8, 29, 1);
        store.executionSnapshots.updateSnapshot(
          sessionId: 'session-snapshot-only',
          state: SessionExecutionState.stopping,
          requestId: 'orphan-stop',
          turnStartedAt: startedAt,
        );
        store.executionState.enqueueWorkItem(
          workItemId: 'active-owned',
          sessionId: 'session-owned',
          requestId: 'req-owned',
          state: SessionWorkState.running,
          continuationMetadata: const {
            'currently_executing_tools': ['tool-unknown'],
            'checkpoint_kind': 'unknown',
          },
        );
        final ownedRevision = store.executionSnapshots
            .getSnapshot('session-owned')
            .revision;
        state.dispose();

        final reopened = AgentStateDatabase.atPath(tempDir.path);
        addTearDown(reopened.dispose);
        final reopenedStore = PersistedRuntimeStateRepository.fromState(
          reopened,
        );
        final emittedStates = <String, List<SessionExecutionState>>{};
        final sub = reopenedStore.executionState.changes.listen((snapshot) {
          emittedStates
              .putIfAbsent(snapshot.sessionId, () => [])
              .add(snapshot.state);
        });
        addTearDown(sub.cancel);
        getIt.allowReassignment = true;
        getIt.registerFactoryParam<AgentRunner, String, void>(
          (_, _) => _StubRunner(),
        );

        await createRestorer(reopenedStore).restorePersistedState();

        final orphan = reopenedStore.executionSnapshots.getSnapshot(
          'session-snapshot-only',
        );
        expect(orphan.state, SessionExecutionState.idle);
        expect(orphan.requestId, isNull);
        expect(orphan.workItemId, isNull);
        // The durable active owner kept its active state and transitioned
        // strictly through normal work-item recovery (never idle).
        final owned = reopenedStore.executionSnapshots.getSnapshot(
          'session-owned',
        );
        expect(owned.state, SessionExecutionState.blocked);
        expect(owned.workItemId, 'active-owned');
        expect(owned.revision, greaterThanOrEqualTo(ownedRevision));
        expect(
          emittedStates['session-owned'],
          isNot(contains(SessionExecutionState.idle)),
        );
      },
    );
  });
}

/// Minimal session-scoped runner: the durable-owner test never runs a turn.
class _StubRunner implements AgentRunner {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
