/// Plan 252f: after a daemon restart every durable background record settles
/// honestly, and a second start never repeats a termination or an entry.
library;

import 'package:sanad_agent/capabilities/tools/system/process_tree_controller.dart';
import 'package:sanad_agent/capabilities/tools/tool_execution_outcome.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/runtime/machine_entry_appender.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/interfaces/runtime/background_result_delivery.dart';
import 'package:sanad_agent/interfaces/runtime/background_task_restart_reconciler.dart';
import 'package:test/test.dart';

/// The history writer, with the runner's `message_id` idempotency.
class _RecordingAppender implements MachineEntryAppender {
  final List<Message> rows = [];

  @override
  Future<void> appendMachineEntry(Message message) async {
    final id = message.metadata?['message_id'];
    final existing = rows.indexWhere(
      (row) => row.metadata?['message_id'] == id,
    );
    if (existing != -1) {
      rows[existing] = message;
      return;
    }
    rows.add(message);
  }
}

Future<T> _direct<T>(String sessionId, Future<T> Function() action) => action();

void main() {
  const sessionId = 'session-252f';
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository persisted;
  late _RecordingAppender appender;
  late List<ProcessFingerprint> terminated;
  late BackgroundTaskRestartReconciler reconciler;

  setUp(() {
    state = AgentStateDatabase.inMemory();
    persisted = PersistedRuntimeStateRepository.fromState(state);
    state.db.execute(
      "INSERT INTO sessions (session_id, model, created_at, updated_at) "
      "VALUES ('$sessionId', 'gpt-4o', '2026-12-23', '2026-12-23')",
    );
    appender = _RecordingAppender();
    terminated = [];
    final delivery = BackgroundResultDeliveryService(
      repository: () => persisted.backgroundTasks,
      serializeOperation: _direct,
      runnerFor: (_) => appender,
      activeRunnerFor: (_) => null,
      isSessionBusy: (_) => false,
      isCompacting: (_) => false,
      hasQueued: (_) => false,
      drainQueue: (_) {},
      startWake: (_, _) async {},
      retryAfterCompaction: (_, _) {},
    );
    reconciler = BackgroundTaskRestartReconciler(
      repository: () => persisted.backgroundTasks,
      delivery: delivery,
      terminate: (fingerprint) async {
        terminated.add(fingerprint);
        return ToolProcessCleanupReport(
          outcome: ToolProcessCleanupOutcome.exited,
          pid: fingerprint.pid,
        );
      },
    );
  });

  tearDown(() => state.dispose());

  void insertTask(
    String taskId, {
    BackgroundToolTaskStatus status = BackgroundToolTaskStatus.running,
    Map<String, dynamic>? fingerprint,
  }) {
    persisted.backgroundTasks.insertTask(
      BackgroundToolTaskRecord(
        taskId: taskId,
        sessionId: sessionId,
        toolCallId: 'call-$taskId',
        toolName: 'shell_execute',
        runId: 'run-1',
        generation: 1,
        status: status,
        movedAt: DateTime.utc(2026, 12, 23),
        processFingerprint: fingerprint,
        createdAt: DateTime.utc(2026, 12, 23),
        updatedAt: DateTime.utc(2026, 12, 23),
      ),
    );
  }

  Future<void> reconcile() async {
    await reconciler.settleAfterRestart();
    await reconciler.deliverSettled();
  }

  test('a running record with a fingerprint is terminated and gets one '
      'interrupted entry', () async {
    insertTask(
      'task-1',
      fingerprint: {
        'pid': 4242,
        'captured_at': '2026-12-23T00:00:00.000Z',
        'start_identity': 'start-4242',
        'containment_identity': 'pid:4242',
        'process_group_id': null,
        'uses_process_group': false,
      },
    );

    await reconcile();

    expect(terminated.map((f) => f.pid), [4242]);
    expect(appender.rows, hasLength(1));
    final entry = appender.rows.single;
    expect(entry.metadata?['message_id'], 'background:task-1');
    expect(entry.content, contains('Background task task-1 interrupted'));
    expect(entry.content, contains('interrupted by a restart'));
    final record = persisted.backgroundTasks.findTask('task-1')!;
    expect(record.status, BackgroundToolTaskStatus.delivered);
    expect(record.resultMessageId, 'background:task-1');
  });

  test('a second start is a no-op', () async {
    insertTask(
      'task-1',
      fingerprint: {
        'pid': 4242,
        'captured_at': '2026-12-23T00:00:00.000Z',
        'start_identity': 'start-4242',
        'containment_identity': 'pid:4242',
        'process_group_id': null,
        'uses_process_group': false,
      },
    );

    await reconcile();
    await reconcile();

    expect(terminated, hasLength(1));
    expect(appender.rows, hasLength(1));
  });
}
