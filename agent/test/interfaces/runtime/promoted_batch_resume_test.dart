// A promoted batch interrupted mid-step must resume with the same single
// compaction bypass. The marker is daemon-owned: the restorer re-derives it
// from the claimed durable row (marker plus a Send now delivered promotion),
// and never from metadata a Client could have written.

import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/runtime/runner_compaction_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/local_runtime_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/models/pending_steer_send_now.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/runtime/session_queue_coordinator.dart';
import 'package:sanad_agent/interfaces/runtime/session_recovery_restorer.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:test/fake.dart';
import 'package:test/test.dart';

class _Runner extends Fake implements AgentRunner {}

class _CompactionHost extends Fake implements RunnerCompactionHost {}

class _ResumeRunner extends Fake implements AgentRunner {
  @override
  final RunnerCompactionOrchestrator compactionOrchestrator =
      RunnerCompactionOrchestrator(_CompactionHost());
  @override
  final ToolsRegistry registry = ToolsRegistry();

  @override
  void setTurnRequestId(String? requestId) {}
}

class _Workspace extends Fake implements LocalWorkspaceRuntimeService {}

class _Catalog extends Fake implements LocalRuntimeCatalog {
  @override
  Future<List<BaseTool>> buildTools({
    required ToolsRegistry registry,
    required AgentTurnRequest request,
    List<String> pendingAttachmentIds = const [],
  }) async => const [];
}

void main() {
  const sessionId = 's-promoted-resume';
  const requestId = 'req-promoted-resume';
  const commandRequestId = 'cmd-now-promoted-resume';

  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository runtime;
  late Map<String, SuspendedRun> suspendedEvents;

  setUp(() {
    getIt.allowReassignment = true;
    state = AgentStateDatabase.inMemory();
    runtime = PersistedRuntimeStateRepository.fromState(state);
    getIt.registerSingleton<AgentStateDatabase>(state);
    getIt.registerSingleton<PersistedRuntimeStateRepository>(runtime);
    getIt.registerFactoryParam<AgentRunner, String?, dynamic>(
      (_, _) => _Runner(),
    );
    state.db.execute('''
      INSERT INTO sessions (session_id, model, created_at, updated_at)
      VALUES ('$sessionId', 'model-a', '2026-12-22', '2026-12-22')
      ''');
    suspendedEvents = <String, SuspendedRun>{};
  });

  tearDown(() async {
    await getIt.reset();
    state.dispose();
  });

  void seedActiveWorkItem({required bool deliveredBySendNow}) {
    final now = DateTime.now().toUtc();
    runtime.insertWorkItem(
      SessionWorkItem(
        workItemId: 'work-promoted-resume',
        sessionId: sessionId,
        requestId: requestId,
        sequence: 1,
        state: SessionWorkState.resuming,
        attempt: 0,
        payload: {
          'message': 'continue the promoted batch',
          'eventMetadata': {
            compactionCancelPromotedKey: true,
            'request_id': requestId,
          },
        },
        continuationMetadata: {
          'owner_run_id': 'run-promoted',
          'owner_generation': 1,
          'checkpoint_kind': AgentRunner.checkpointKindInitialModelRequest,
        },
        createdAt: now,
        updatedAt: now,
      ),
    );
    runtime.pendingInputs.insertPending(
      sessionId: sessionId,
      requestId: requestId,
      runId: 'run-promoted',
      generation: 1,
      text: 'steer that promoted the batch',
      receivedAt: now,
    );
    if (deliveredBySendNow) {
      runtime.pendingInputs.markPromoted(
        sessionId: sessionId,
        requestId: requestId,
        commandRequestId: commandRequestId,
        messageId: 'message-promoted',
        turnId: 'turn-promoted',
        historyRevision: 1,
      );
    }
  }

  Future<void> restore() {
    final queue = SessionQueueCoordinator(
      getPersistedState: () => runtime,
      defaultModelForProvider: (_) => null,
    );
    return SessionRecoveryRestorer(
      getPersistedState: () => runtime,
      queueCoordinator: queue,
      canDrainQueue: (_) => false,
      suspendedEvents: suspendedEvents,
      busySessions: <String>{},
      listAwaitingSuspensions: () async => const [],
      runTurnCallback:
          ({
            required GatewayEvent event,
            required AgentTurnRequest turnRequest,
            required AgentRunner agentRunner,
            required bool isResume,
          }) async {},
      resumeSuspendedCallback: (_) async {},
    ).restorePersistedState();
  }

  test(
    'an interrupted promoted batch restores the bypass from its claimed row',
    () async {
      seedActiveWorkItem(deliveredBySendNow: true);

      await restore();

      expect(suspendedEvents[sessionId], isNotNull);
      expect(
        suspendedEvents[sessionId]!.request.metadata[compactionCancelPromotedKey],
        isTrue,
      );
    },
  );

  test('a resumed request arms the bypass from its validated marker', () {
    final runner = _ResumeRunner();
    LocalRuntimeOrchestrator(
      _Workspace(),
      _Catalog(),
    ).resumeTurn(
      agentRunner: runner,
      request: AgentTurnRequest(
        sessionId: sessionId,
        message: '',
        metadata: const {compactionCancelPromotedKey: true},
      ),
    );

    expect(runner.compactionOrchestrator.takePromotedBatchStep(), isTrue);
  });

  test('a resumed request without the marker compacts normally', () {
    final runner = _ResumeRunner();
    LocalRuntimeOrchestrator(
      _Workspace(),
      _Catalog(),
    ).resumeTurn(
      agentRunner: runner,
      request: AgentTurnRequest(sessionId: sessionId, message: ''),
    );

    expect(runner.compactionOrchestrator.takePromotedBatchStep(), isFalse);
  });

  test('client metadata alone never restores the promoted bypass', () async {
    seedActiveWorkItem(deliveredBySendNow: false);

    await restore();

    expect(suspendedEvents[sessionId], isNotNull);
    expect(
      suspendedEvents[sessionId]!.request.metadata[compactionCancelPromotedKey],
      isNull,
    );
  });
}
