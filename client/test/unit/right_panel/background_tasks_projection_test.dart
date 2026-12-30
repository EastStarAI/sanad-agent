import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/background_task_summary.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/background_tasks_projection.dart';

/// The first entry of a call that moved to the background: a tool event that
/// carries the additive `background` block.
CanonicalEvent movedCall({
  required String taskId,
  required String toolCallId,
  String tool = 'shell_execute',
  String state = 'running',
  DateTime? at,
  String? output,
}) {
  final movedAt = at ?? DateTime.utc(2026, 1, 1, 12);
  return CanonicalEvent(
    id: 'tool-$taskId',
    kind: EventKind.toolCall,
    status: EventStatus.done,
    timestamp: movedAt,
    toolCallId: toolCallId,
    tool: {
      'name': tool,
      'input': {'command': 'sleep 10'},
      'output': ?output,
    },
    metadata: {
      'background': {
        'state': state,
        'task_id': taskId,
        'moved_at': movedAt.toIso8601String(),
      },
    },
  );
}

/// The machine-origin second entry of a finished task.
CanonicalEvent resultEntry({
  required String taskId,
  required String status,
  String text = 'Background task finished.',
  DateTime? at,
}) {
  return CanonicalEvent(
    id: 'result-$taskId',
    kind: EventKind.userMessage,
    status: EventStatus.done,
    text: text,
    timestamp: at ?? DateTime.utc(2026, 1, 1, 12, 5),
    metadata: {
      'origin_kind': 'background_result',
      'background_task_id': taskId,
      'background_task_status': status,
    },
  );
}

DeviceSuspendedRequest waitingRequest({
  required String id,
  String sessionId = 'session-1',
  String? toolCallId,
  String tool = 'shell_execute',
}) => DeviceSuspendedRequest(
  requestId: id,
  sessionId: sessionId,
  toolCallId: toolCallId,
  toolName: tool,
  permissionClass: 'shell_execution',
  scope: 'once',
  workspaceId: 'ws-1',
  workspaceName: 'repo',
  workspacePath: '/repo',
  toolInput: const {},
  tool: const {},
);

CanonicalEvent plainEvent({String id = 'plain', DateTime? at}) => CanonicalEvent(
  id: id,
  kind: EventKind.finalAnswer,
  timestamp: at ?? DateTime.utc(2026, 1, 1, 13),
  text: 'done',
);

void main() {
  test('lists one entry per background record, ordered by move time', () {
    final tasks = projectBackgroundTasks([
      movedCall(taskId: 'task-b', toolCallId: 'call-b', at: DateTime.utc(2026, 1, 1, 12, 2)),
      movedCall(taskId: 'task-a', toolCallId: 'call-a', at: DateTime.utc(2026, 1, 1, 12, 1)),
    ]);

    expect(tasks.map((task) => task.taskId), ['task-a', 'task-b']);
    expect(tasks.every((task) => task.isLive), isTrue);
    expect(tasks.first.state, BackgroundTaskState.running);
    expect(tasks.first.toolCallId, 'call-a');
    expect(tasks.first.toolName, 'shell_execute');
    expect(tasks.first.movedAt, DateTime.utc(2026, 1, 1, 12, 1));
  });

  test('the second entry finishes the task once and carries its result', () {
    final tasks = projectBackgroundTasks([
      movedCall(taskId: 'task-a', toolCallId: 'call-a'),
      resultEntry(
        taskId: 'task-a',
        status: 'done',
        text: 'Background task task-a finished.\nOutput:\nhello',
      ),
    ]);

    expect(tasks, hasLength(1));
    expect(tasks.single.state, BackgroundTaskState.done);
    expect(tasks.single.isLive, isFalse);
    expect(tasks.single.resultText, contains('hello'));
    expect(tasks.single.finishedAt, DateTime.utc(2026, 1, 1, 12, 5));
  });

  test('a timeout token is read as timedOut or timed_out', () {
    for (final token in ['timedOut', 'timed_out']) {
      final tasks = projectBackgroundTasks([
        movedCall(taskId: 'task-$token', toolCallId: 'call'),
        resultEntry(taskId: 'task-$token', status: token),
      ]);
      expect(
        tasks.single.state,
        BackgroundTaskState.timedOut,
        reason: 'the token $token must both mean a timeout',
      );
    }
  });

  test('every state token maps to its state and an unknown one stays unknown', () {
    const expected = {
      'running': BackgroundTaskState.running,
      'awaiting_user': BackgroundTaskState.awaitingUser,
      'done': BackgroundTaskState.done,
      'delivered': BackgroundTaskState.done,
      'error': BackgroundTaskState.error,
      'cancelled': BackgroundTaskState.cancelled,
      'interrupted': BackgroundTaskState.interrupted,
      'something_new': BackgroundTaskState.unknown,
    };
    for (final entry in expected.entries) {
      final tasks = projectBackgroundTasks([
        movedCall(taskId: 'task', toolCallId: 'call', state: entry.key),
      ]);
      expect(tasks.single.state, entry.value, reason: entry.key);
    }
  });

  test('the same events project the same list after a reload or on a second device', () {
    final events = [
      movedCall(taskId: 'task-a', toolCallId: 'call-a'),
      movedCall(taskId: 'task-b', toolCallId: 'call-b', at: DateTime.utc(2026, 1, 1, 12, 3)),
      resultEntry(taskId: 'task-a', status: 'done'),
    ];

    String describe(BackgroundTaskEntry task) =>
        '${task.taskId}|${task.state}|${task.movedAt}|${task.finishedAt}|${task.resultText}';

    expect(
      projectBackgroundTasks(List.of(events)).map(describe),
      projectBackgroundTasks(events).map(describe),
    );
  });

  test('a result without its first entry still appears once', () {
    final tasks = projectBackgroundTasks([
      resultEntry(taskId: 'orphan', status: 'error', at: DateTime.utc(2026, 1, 1, 12, 9)),
    ]);

    expect(tasks, hasLength(1));
    expect(tasks.single.taskId, 'orphan');
    expect(tasks.single.state, BackgroundTaskState.error);
    expect(tasks.single.finishedAt, DateTime.utc(2026, 1, 1, 12, 9));
  });

  test('a finished task stays after later events', () {
    final tasks = projectBackgroundTasks([
      movedCall(taskId: 'task-a', toolCallId: 'call-a'),
      resultEntry(taskId: 'task-a', status: 'cancelled'),
      plainEvent(),
    ]);

    expect(tasks, hasLength(1));
    expect(tasks.single.state, BackgroundTaskState.cancelled);
  });

  group('BackgroundTasksView', () {
    test('carries the waiting requests and counts only running work', () {
      final view = BackgroundTasksView.fromState(
        [
          movedCall(taskId: 'task-a', toolCallId: 'call-a'),
          movedCall(
            taskId: 'task-b',
            toolCallId: 'call-b',
            at: DateTime.utc(2026, 1, 1, 12, 2),
          ),
          resultEntry(taskId: 'task-b', status: 'done'),
        ],
        pendingRequests: [
          waitingRequest(id: 'req-1'),
          waitingRequest(id: 'req-2'),
        ],
      );

      expect(view.waitingRequests.map((request) => request.requestId), [
        'req-1',
        'req-2',
      ]);
      expect(view.waitingCount, 2);
      expect(view.runningTasks.map((task) => task.taskId), ['task-a']);
      expect(view.runningCount, 1);
      expect(view.hasCounts, isTrue);
    });

    test('a moved call with its waiting card is waiting, never running', () {
      final view = BackgroundTasksView.fromState(
        [movedCall(taskId: 'task-a', toolCallId: 'call-a')],
        pendingRequests: [waitingRequest(id: 'req-1', toolCallId: 'call-a')],
      );

      expect(view.runningTasks, isEmpty);
      expect(view.runningCount, 0);
      expect(view.waitingRequests.single.requestId, 'req-1');
      expect(view.waitingCount, 1);
    });

    test('a finished task leaves the running section but stays projected', () {
      final view = BackgroundTasksView.fromState([
        movedCall(taskId: 'task-a', toolCallId: 'call-a'),
        resultEntry(taskId: 'task-a', status: 'done'),
      ]);

      expect(view.tasks, hasLength(1));
      expect(view.runningTasks, isEmpty);
      expect(view.hasCounts, isFalse);
    });

    test('a waiting task without a held card stays listed and counted', () {
      final view = BackgroundTasksView.fromState([
        movedCall(taskId: 'task-a', toolCallId: 'call-a', state: 'awaiting_user'),
      ]);

      expect(view.runningTasks, isEmpty);
      expect(view.unheldWaitingTasks.map((task) => task.taskId), ['task-a']);
      expect(view.waitingCount, 1);
      expect(view.hasCounts, isTrue);
    });

    test('a waiting task with its held card is listed once, by the card', () {
      final view = BackgroundTasksView.fromState(
        [movedCall(taskId: 'task-a', toolCallId: 'call-a', state: 'awaiting_user')],
        pendingRequests: [waitingRequest(id: 'req-1', toolCallId: 'call-a')],
      );

      expect(view.unheldWaitingTasks, isEmpty);
      expect(view.waitingRequests.single.requestId, 'req-1');
      expect(view.waitingCount, 1);
    });

    test('another session\'s waiting requests are not listed', () {
      final view = BackgroundTasksView.fromState(
        const [],
        pendingRequests: [
          waitingRequest(id: 'req-mine'),
          waitingRequest(id: 'req-other', sessionId: 'session-2'),
        ],
        sessionId: 'session-1',
      );

      expect(view.waitingRequests.map((request) => request.requestId), [
        'req-mine',
      ]);
    });

    test('no waiting request and no running task means no counts', () {
      final view = BackgroundTasksView.fromState(const []);

      expect(view.hasCounts, isFalse);
      expect(view.isEmpty, isTrue);
    });
  });

  test('a plain tool event projects no task', () {
    expect(
      projectBackgroundTasks([
        CanonicalEvent(
          id: 'tool-1',
          kind: EventKind.toolCall,
          status: EventStatus.done,
          timestamp: DateTime.utc(2026, 1, 1, 12),
          toolCallId: 'call-1',
          tool: {'name': 'shell_execute', 'output': 'ok'},
        ),
      ]),
      isEmpty,
    );
  });

  test('summary counts match held cards by Agent task identity and fall back without it', () {
    final heldWithIdentity = backgroundTaskCountsFromSummary(
      const BackgroundTaskSummary(
        running: 2,
        awaiting: 1,
        awaitingToolCallIds: ['call-1'],
      ),
      waitingRequests: [waitingRequest(id: 'req-1', toolCallId: 'call-1')],
      backgroundTasks: const [],
    );
    expect(heldWithIdentity.running, 2);
    expect(heldWithIdentity.waiting, 1, reason: 'the held card row is outside the loaded history');

    final heldWithoutIdentity = backgroundTaskCountsFromSummary(
      const BackgroundTaskSummary(running: 0, awaiting: 1),
      waitingRequests: [waitingRequest(id: 'req-foreground')],
      backgroundTasks: const [],
    );
    expect(heldWithoutIdentity.waiting, 2, reason: 'a foreground card plus an awaiting task without a card');

    final loadedBackgroundCard = backgroundTaskCountsFromSummary(
      const BackgroundTaskSummary(running: 0, awaiting: 1),
      waitingRequests: [waitingRequest(id: 'req-1', toolCallId: 'call-1')],
      backgroundTasks: [
        BackgroundTaskEntry(
          taskId: 'task-1',
          toolName: 'shell_execute',
          toolCallId: 'call-1',
          sessionId: 'session-1',
          pendingRequestId: 'req-1',
          state: BackgroundTaskState.awaitingUser,
          movedAt: DateTime.utc(2026, 1, 1, 12),
          deadlineAt: null,
          finishedAt: null,
          resultText: null,
          partialOutput: null,
          hasPendingCard: true,
          toolDetail: 'sleep',
          startedAt: DateTime.utc(2026, 1, 1, 12),
        ),
      ],
    );
    expect(loadedBackgroundCard.waiting, 1, reason: 'loaded history names the held background task once');
  });
}
