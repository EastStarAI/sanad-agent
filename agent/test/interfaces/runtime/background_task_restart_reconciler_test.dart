/// Plan 252f: after a daemon restart every durable background record settles
/// honestly, and a second start never repeats a termination or an entry.
library;

import 'dart:async';

import 'package:sanad_agent/capabilities/tools/system/process_tree_controller.dart';
import 'package:sanad_agent/capabilities/tools/tool_execution_outcome.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/engine/runtime/machine_entry_appender.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/interfaces/runtime/background_result_delivery.dart';
import 'package:sanad_agent/interfaces/runtime/background_task_restart_reconciler.dart';
import 'package:test/test.dart';

/// The history writer, with the runner's `message_id` idempotency: an append
/// for an id that already exists REPLACES that row.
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

void main() {
  const sessionId = 'session-252f';
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository persisted;
  late _RecordingAppender appender;
  late List<ProcessFingerprint> terminated;
  late List<SuspendedCheckpoint> checkpoints;
  late Map<String, List<Message>> histories;
  late Set<int> failingPids;
  late Set<int> alreadyExitedPids;
  late Set<int> unverifiedPids;
  late List<String> wakes;
  late List<WorkNotificationAttribution> settledAttributions;
  late List<WorkNotificationAttribution> wakeAttributions;
  late bool wakeError;
  late bool sessionBusy;
  late bool queuedEvents;
  late bool hangingDelivery;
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
    checkpoints = [];
    // History is the same store the appender writes, as in the real runtime.
    histories = {sessionId: appender.rows};
    failingPids = {};
    alreadyExitedPids = {};
    unverifiedPids = {};
    wakes = [];
    settledAttributions = [];
    wakeAttributions = [];
    wakeError = false;
    sessionBusy = false;
    queuedEvents = false;
    hangingDelivery = false;
    Future<T> serialize<T>(String session, Future<T> Function() action) =>
        hangingDelivery ? Completer<T>().future : action();
    final delivery = BackgroundResultDeliveryService(
      repository: () => persisted.backgroundTasks,
      serializeOperation: serialize,
      runnerFor: (_) => appender,
      activeRunnerFor: (_) => null,
      isSessionBusy: (_) => false,
      isCompacting: (_) => false,
      hasQueued: (_) => false,
      drainQueue: (_) {},
      startWake: (_, _, attribution) async {
        wakeAttributions.add(attribution);
        if (wakeError) throw StateError('wake failed');
      },
      retryAfterCompaction: (_, _) {},
      onTaskSettledNotification:
          ({
            required String sessionId,
            required String taskId,
            required WorkNotificationAttribution attribution,
          }) => settledAttributions.add(attribution),
    );
    reconciler = BackgroundTaskRestartReconciler(
      repository: () => persisted.backgroundTasks,
      delivery: delivery,
      activeWorkItemFor: (session) => persisted.findActiveWorkItem(session),
      listSuspendedCheckpoints: () async => checkpoints,
      historyFor: (session) => histories[session] ?? const [],
      startWake: (session, wakeId, _) async {
        if (wakeError) throw StateError('wake failed');
        wakes.add('$session:$wakeId');
      },
      isSessionBusy: (_) => sessionBusy,
      hasQueuedEvents: (_) => queuedEvents,
      terminate: (fingerprint) async {
        if (failingPids.contains(fingerprint.pid)) {
          throw StateError('termination failed');
        }
        terminated.add(fingerprint);
        final unverified = unverifiedPids.contains(fingerprint.pid);
        return ToolProcessCleanupReport(
          outcome: unverified
              ? ToolProcessCleanupOutcome.failed
              : ToolProcessCleanupOutcome.exited,
          pid: fingerprint.pid,
          diagnostics: unverified
              ? 'restart_cleanup_unverified'
              : alreadyExitedPids.contains(fingerprint.pid)
              ? 'already_exited_after_restart'
              : null,
        );
      },
    );
  });

  tearDown(() => state.dispose());

  Map<String, dynamic> fingerprint(int pid) => {
    'pid': pid,
    'captured_at': '2026-12-23T00:00:00.000Z',
    'start_identity': 'start-$pid',
    'containment_identity': 'pid:$pid',
    'process_group_id': null,
    'uses_process_group': false,
  };

  void insertTask(
    String taskId, {
    String toolCallId = 'call',
    String toolName = 'shell_execute',
    BackgroundToolTaskStatus status = BackgroundToolTaskStatus.running,
    Map<String, dynamic>? processFingerprint,
    String? cancelReason,
    WorkNotificationAttribution? attribution,
  }) {
    persisted.backgroundTasks.insertTask(
      BackgroundToolTaskRecord(
        taskId: taskId,
        sessionId: sessionId,
        toolCallId: toolCallId,
        toolName: toolName,
        runId: 'run-1',
        generation: 1,
        status: status,
        cancelReason: cancelReason,
        attribution: attribution,
        movedAt: DateTime.utc(2026, 12, 23),
        processFingerprint: processFingerprint,
        createdAt: DateTime.utc(2026, 12, 23),
        updatedAt: DateTime.utc(2026, 12, 23),
      ),
    );
  }

  Future<void> reconcile() async {
    await reconciler.settleAfterRestart();
    await reconciler.deliverSettled();
    // The delivery round and the wake are deliberately not awaited by the
    // reconciler; drain them here so the assertions observe their outcome.
    await pumpEventQueue();
  }

  test('a running record with a fingerprint is terminated and gets one '
      'interrupted entry', () async {
    insertTask(
      'task-1',
      toolCallId: 'call-1',
      processFingerprint: fingerprint(4242),
    );

    await reconcile();

    expect(terminated.map((f) => f.pid), [4242]);
    expect(appender.rows, hasLength(1));
    final entry = appender.rows.single;
    expect(entry.metadata?['message_id'], 'background:task-1');
    expect(entry.content, contains('Background task task-1 interrupted'));
    expect(entry.content, contains('interrupted by a restart'));
    expect(entry.content, contains('The daemon restarted before or during execution.'));
    expect(entry.content, isNot(contains('while this task ran')));
    expect(
      entry.content,
      contains('The restart check did not detect a running process after cleanup.'),
    );
    expect(entry.content, isNot(contains('was terminated')));
    final record = persisted.backgroundTasks.findTask('task-1')!;
    expect(record.status, BackgroundToolTaskStatus.delivered);
    expect(record.resultMessageId, 'background:task-1');
  });

  test('replay settlement is silenced so a restart never re-announces', () async {
    insertTask(
      'task-1',
      toolCallId: 'call-1',
      processFingerprint: fingerprint(4242),
    );

    await reconcile();

    // The entry is still delivered; only the announcement is silenced.
    expect(appender.rows, hasLength(1));
    expect(settledAttributions, hasLength(1));
    expect(settledAttributions.single.notifyEnabled, isFalse);
    expect(settledAttributions.single.suppressesNotifications, isTrue);
  });

  test('a restored scheduled task wakes with its stored run attribution', () async {
    insertTask(
      'task-sched',
      toolCallId: 'call-sched',
      status: BackgroundToolTaskStatus.done,
      attribution: WorkNotificationAttribution.scheduled(
        scheduleId: 'sch-1',
        scheduleRunId: 'run-7',
      ),
    );

    await reconcile();

    // The origin is known from the stored record, so the wake carries the
    // exact run and its turn end can decide exactly once.
    expect(wakeAttributions, hasLength(1));
    expect(wakeAttributions.single.isScheduled, isTrue);
    expect(wakeAttributions.single.scheduleRunId, 'run-7');
    expect(wakeAttributions.single.notifyEnabled, isTrue);
    expect(settledAttributions.single.scheduleRunId, 'run-7');
  });

  test('an unconfirmed cleanup is not reported as a termination', () async {
    failingPids.add(4242);
    insertTask(
      'task-1',
      toolCallId: 'call-1',
      processFingerprint: fingerprint(4242),
    );

    await reconcile();

    final entry = appender.rows.single;
    expect(entry.content, contains('could not be confirmed as stopped'));
    expect(entry.content, isNot(contains('was terminated')));
    expect(
      persisted.backgroundTasks.findTask('task-1')!.status,
      BackgroundToolTaskStatus.delivered,
    );
  });

  test('an unverified cleanup report is not reported as a termination',
      () async {
    unverifiedPids.add(4242);
    insertTask(
      'task-1',
      toolCallId: 'call-1',
      processFingerprint: fingerprint(4242),
    );

    await reconcile();

    final entry = appender.rows.single;
    expect(entry.content, contains('could not be confirmed as stopped'));
    expect(entry.content, isNot(contains('no longer running')));
    expect(entry.content, isNot(contains('was terminated')));
  });

  test('an already-exited tree and a missing fingerprint do not claim termination', () async {
    alreadyExitedPids.add(4242);
    insertTask(
      'task-exited',
      toolCallId: 'call-exited',
      processFingerprint: fingerprint(4242),
    );
    insertTask('task-none', toolCallId: 'call-none');

    await reconcile();

    final exited = appender.rows.singleWhere(
      (row) => row.metadata?['message_id'] == 'background:task-exited',
    );
    expect(
      exited.content,
      contains('The restart check did not detect a running process before cleanup.'),
    );
    expect(exited.content, isNot(contains('was terminated')));

    final missing = appender.rows.singleWhere(
      (row) => row.metadata?['message_id'] == 'background:task-none',
    );
    expect(missing.content, contains('It had no process fingerprint to terminate.'));
    expect(missing.content, isNot(contains('was terminated')));
  });

  test('a second start is a no-op', () async {
    insertTask(
      'task-1',
      toolCallId: 'call-1',
      processFingerprint: fingerprint(4242),
    );

    await reconcile();
    await reconcile();

    expect(terminated, hasLength(1));
    expect(appender.rows, hasLength(1));
  });

  test('command, waiting card and replay-safe call each keep exactly one '
      'owner', () async {
    insertTask(
      'task-command',
      toolCallId: 'call-command',
      processFingerprint: fingerprint(4242),
    );
    insertTask(
      'task-card',
      toolCallId: 'call-card',
      toolName: 'system_ask_user',
      status: BackgroundToolTaskStatus.awaitingUser,
    );
    checkpoints = [
      SuspendedCheckpoint(
        checkpointId: 'cp-card',
        sessionId: sessionId,
        requestId: 'req-card',
        toolCallId: 'call-card',
        toolName: 'system_ask_user',
        status: 'awaiting_permission',
        toolArguments: const {},
        permissionPayload: const {},
        createdAt: DateTime.utc(2026, 12, 23),
        updatedAt: DateTime.utc(2026, 12, 23),
      ),
    ];
    insertTask(
      'task-replay',
      toolCallId: 'call-replay',
      toolName: 'read_file',
      processFingerprint: fingerprint(5252),
    );
    persisted.executionState.enqueueWorkItem(
      workItemId: 'work-replay',
      sessionId: sessionId,
      state: SessionWorkState.running,
      continuationMetadata: const {
        'currently_executing_tools': ['call-replay'],
        'tool_replay_safety': {'call-replay': true},
      },
    );
    histories[sessionId] = [
      Message(
        role: MessageRole.assistant,
        toolCalls: [
          ToolCall(
            id: 'call-command',
            name: 'shell_execute',
            arguments: const {'command': 'echo hi'},
          ),
        ],
      ),
      // The first entry of the moved command is not its outcome.
      Message(
        role: MessageRole.tool,
        toolCallId: 'call-command',
        content:
            'partial\nStill running in the background as task task-command. '
            'The result will arrive in this conversation by itself.',
      ),
    ];

    await reconcile();

    // The one process interaction is the dead command's own fingerprint.
    expect(
      terminated.map((f) => f.pid),
      [4242],
      reason: 'the card and the replay-owned call are never adopted or killed',
    );
    expect(
      persisted.backgroundTasks.findTask('task-command')!.status,
      BackgroundToolTaskStatus.delivered,
    );
    expect(
      persisted.backgroundTasks.findTask('task-card')!.status,
      BackgroundToolTaskStatus.awaitingUser,
      reason: 'the preserved card keeps its record and its deadline',
    );
    expect(
      persisted.backgroundTasks.findTask('task-replay'),
      isNull,
      reason: 'the replay owner produces the call outcome, so no entry is owed',
    );
    expect(appender.rows, hasLength(1));
    expect(appender.rows.single.content, contains('Command: echo hi'));
  });

  test('an answered card is superseded by its outcome in history', () async {
    insertTask(
      'task-card',
      toolCallId: 'call-card',
      toolName: 'system_ask_user',
      status: BackgroundToolTaskStatus.awaitingUser,
    );
    histories[sessionId] = [
      Message(
        role: MessageRole.tool,
        toolCallId: 'call-card',
        content: 'src/main.dart',
      ),
    ];

    await reconcile();

    expect(persisted.backgroundTasks.findTask('task-card'), isNull);
    expect(appender.rows, isEmpty);
    expect(terminated, isEmpty);
  });

  test('a non-cancelled terminal result row committed before the crash keeps '
      'its background block and owes no second entry, delivery or wake', () async {
    insertTask(
      'task-terminal',
      toolCallId: 'call-terminal',
      processFingerprint: fingerprint(4242),
    );
    histories[sessionId] = [
      Message(
        role: MessageRole.tool,
        toolCallId: 'call-terminal',
        // Real output may quote the placeholder verbatim.
        content: 'Still running in the background as task task-terminal.',
        metadata: const {
          'tool_call_id': 'call-terminal',
          'is_error': false,
          'background': {'state': 'done', 'task_id': 'task-terminal'},
        },
      ),
    ];

    await reconcile();

    expect(persisted.backgroundTasks.findTask('task-terminal'), isNull);
    expect(terminated, isEmpty, reason: 'the call already ended');
    expect(appender.rows, isEmpty, reason: 'the real row is the outcome');
    expect(wakes, isEmpty);
    final row = histories[sessionId]!.single;
    expect(
      (row.metadata?['background'] as Map?)?['state'],
      'done',
      reason: 'the row itself keeps the terminal identity',
    );
  });

  test('a crash after the append but before the delivered update keeps the '
      'real entry', () async {
    insertTask(
      'task-1',
      toolCallId: 'call-1',
      status: BackgroundToolTaskStatus.interrupted,
    );
    const realEntry =
        'Background task task-1 finished.\n'
        'Tool: shell_execute\n'
        'Output:\n'
        'real output: 42 files changed';
    appender.rows.add(
      Message(
        role: MessageRole.user,
        content: realEntry,
        metadata: const {'message_id': 'background:task-1'},
      ),
    );

    await reconcile();

    expect(appender.rows, hasLength(1));
    expect(
      appender.rows.single.content,
      realEntry,
      reason: 'the delivered row is never rewritten with a synthetic text',
    );
    final record = persisted.backgroundTasks.findTask('task-1')!;
    expect(record.status, BackgroundToolTaskStatus.delivered);
    expect(record.resultMessageId, 'background:task-1');
  });

  test('an existing entry that was never processed wakes the session once',
      () async {
    insertTask(
      'task-1',
      toolCallId: 'call-1',
      status: BackgroundToolTaskStatus.interrupted,
    );
    appender.rows.add(
      Message(
        role: MessageRole.user,
        content: 'real output',
        metadata: const {'message_id': 'background:task-1'},
      ),
    );

    await reconcile();

    expect(wakes, ['$sessionId:background-wake:task-1']);
  });

  test('a user stop entry that was never processed does not wake', () async {
    insertTask(
      'task-1',
      toolCallId: 'call-1',
      status: BackgroundToolTaskStatus.cancelled,
      cancelReason: 'userStop',
    );
    appender.rows.add(
      Message(
        role: MessageRole.user,
        content: 'cancelled by the user',
        metadata: const {'message_id': 'background:task-1'},
      ),
    );

    await reconcile();

    expect(wakes, isEmpty, reason: 'a restart never wakes for a user stop');
    expect(
      persisted.backgroundTasks.findTask('task-1')?.status,
      BackgroundToolTaskStatus.delivered,
    );
  });

  test('an existing entry the model already saw does not wake', () async {
    insertTask(
      'task-1',
      toolCallId: 'call-1',
      status: BackgroundToolTaskStatus.interrupted,
    );
    appender.rows
      ..add(
        Message(
          role: MessageRole.user,
          content: 'real output',
          metadata: const {'message_id': 'background:task-1'},
        ),
      )
      ..add(Message(role: MessageRole.assistant, content: 'Seen.'));

    await reconcile();

    expect(wakes, isEmpty);
  });

  test('a moved record whose entry already exists owes nothing', () async {
    insertTask('task-1', toolCallId: 'call-1');
    appender.rows.add(
      Message(
        role: MessageRole.user,
        content: 'entry',
        metadata: const {'message_id': 'background:task-1'},
      ),
    );

    await reconcile();

    expect(persisted.backgroundTasks.findTask('task-1'), isNull);
    expect(appender.rows, hasLength(1));
    expect(terminated, isEmpty);
  });

  test('a delivery round that never completes does not block startup',
      () async {
    hangingDelivery = true;
    insertTask(
      'task-1',
      toolCallId: 'call-1',
      status: BackgroundToolTaskStatus.done,
    );

    await reconciler.settleAfterRestart();
    await reconciler.deliverSettled().timeout(const Duration(seconds: 5));
  });

  test('a failing process cleanup still settles every record', () async {
    failingPids.add(4242);
    insertTask(
      'task-1',
      toolCallId: 'call-1',
      processFingerprint: fingerprint(4242),
    );
    insertTask(
      'task-2',
      toolCallId: 'call-2',
      processFingerprint: fingerprint(5252),
    );

    await reconcile();

    expect(terminated.map((f) => f.pid), [5252]);
    expect(
      persisted.backgroundTasks.findTask('task-1')!.status,
      BackgroundToolTaskStatus.delivered,
    );
    expect(
      persisted.backgroundTasks.findTask('task-2')!.status,
      BackgroundToolTaskStatus.delivered,
    );
    expect(appender.rows, hasLength(2));
  });

  test('a failing delivery wake does not abort startup', () async {
    wakeError = true;
    insertTask(
      'task-1',
      toolCallId: 'call-1',
      status: BackgroundToolTaskStatus.done,
    );

    await reconcile();

    expect(
      persisted.backgroundTasks.findTask('task-1')!.status,
      BackgroundToolTaskStatus.delivered,
    );
  });

  test('a delivered record is skipped', () async {
    insertTask(
      'task-1',
      toolCallId: 'call-1',
      status: BackgroundToolTaskStatus.delivered,
      processFingerprint: fingerprint(4242),
    );

    await reconcile();

    expect(terminated, isEmpty);
    expect(appender.rows, isEmpty);
  });

  test('a decision_ready card whose real result is already in history settles '
      'from history', () async {
    insertTask(
      'task-ready-history',
      toolCallId: 'call-ready-history',
      toolName: 'system_ask_user',
      status: BackgroundToolTaskStatus.awaitingUser,
    );
    checkpoints = [
      SuspendedCheckpoint(
        checkpointId: 'cp-ready-history',
        sessionId: sessionId,
        requestId: 'req-ready-history',
        toolCallId: 'call-ready-history',
        toolName: 'system_ask_user',
        status: 'decision_ready',
        toolArguments: const {},
        permissionPayload: const {},
        resolvedDecision: const {'answer': 'already committed'},
        createdAt: DateTime.utc(2026, 12, 23),
        updatedAt: DateTime.utc(2026, 12, 23),
      ),
    ];
    histories[sessionId] = [
      Message(
        role: MessageRole.tool,
        toolCallId: 'call-ready-history',
        content: 'already committed',
      ),
    ];

    await reconcile();

    expect(persisted.backgroundTasks.findTask('task-ready-history'), isNull);
    expect(appender.rows, isEmpty);
    expect(terminated, isEmpty);
  });
}
