// Task 927: a background task that moves, waits, resumes or ends publishes the
// session's new counts on the family channel, and an
// unchanged count publishes nothing.
library;

import 'dart:async';

import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/background_task_summary_publisher.dart';
import 'package:test/test.dart';

void main() {
  late AgentStateDatabase state;
  late BackgroundToolTaskRepository records;
  late BackgroundTaskSummaryPublisher publisher;
  late ToolBackgroundRegistry registry;
  late List<CanonicalEvent> published;
  late String sessionId;

  setUp(() async {
    await getIt.reset();
    SessionManager.resetForTesting();
    state = AgentStateDatabase.inMemory();
    getIt.registerSingleton<AgentStateDatabase>(state);
    published = [];
    late final PersistedRuntimeStateRepository runtime;
    runtime = PersistedRuntimeStateRepository.fromState(
      state,
      onBackgroundTasksChanged: (session) => publisher.publishFor(session),
    );
    records = runtime.backgroundTasks;
    publisher = BackgroundTaskSummaryPublisher(
      repository: () => runtime.backgroundTasks,
      publishFamilyEvent: published.add,
    );
    registry = ToolBackgroundRegistry(repository: records);
    sessionId = SessionManager().createSession('model-927').sessionId;
  });

  tearDown(() async {
    SessionManager.resetForTesting();
    await getIt.reset();
  });

  Map<String, dynamic> countsOf(CanonicalEvent event) =>
      Map<String, dynamic>.from(
        (event.payload[BackgroundTaskSummary.key] as Map),
      );

  test('a task moving, waiting and resuming publishes each new count', () async {
    final task = registry.register(
      sessionId: sessionId,
      toolCall: ToolCall(id: 'call-1', name: 'shell_execute', arguments: const {}),
      runId: 'run-1',
      generation: 1,
    );
    final future = Completer<ToolExecutionResult>();
    registry.move(task, future: future.future);

    expect(published, hasLength(1));
    // Older Clients treat every `session_updated` as conversation activity.
    expect(published.last.type, 'session.background_tasks_changed');
    expect(published.last.sessionId, sessionId);
    expect(published.last.payload, {
      'session_id': sessionId,
      'background_tasks': {'running': 1, 'awaiting': 0},
    });

    // The wait starts: the task is awaiting the user instead of running.
    registry.pauseDeadlineForApproval(sessionId, 'call-1');
    expect(countsOf(published.last), {
      'running': 0,
      'awaiting': 1,
      'awaiting_tool_call_ids': ['call-1'],
    });

    // The answer resumes it.
    registry.resumeDeadlineAfterApproval(sessionId, 'call-1');
    expect(countsOf(published.last), {'running': 1, 'awaiting': 0});

    // It ends: the last task clears the counts instead of omitting them.
    future.complete(ToolExecutionResult.text('done'));
    await task.settled.future;
    expect(countsOf(published.last), {'running': 0, 'awaiting': 0});

    // Reaching `delivered` changes no count, so nothing is published.
    final beforeDelivered = published.length;
    records.transition(
      taskId: task.taskId,
      to: BackgroundToolTaskStatus.delivered,
    );
    expect(published, hasLength(beforeDelivered));
  });

  test('a deadline rewrite publishes nothing; a removal publishes zero', () {
    final task = registry.register(
      sessionId: sessionId,
      toolCall: ToolCall(id: 'call-2', name: 'shell_execute', arguments: const {}),
      runId: 'run-1',
      generation: 1,
    );
    task.budget = const Duration(minutes: 5);
    registry.move(task, future: Completer<ToolExecutionResult>().future);
    expect(published, hasLength(1));
    task.deadlineTimer?.cancel();

    // A fingerprint or deadline rewrite of the same state changes no count.
    registry.recordProgress(task.taskId, {
      'process': {'pid': 42, 'start_identity': 'start-42'},
    });
    records.transition(
      taskId: task.taskId,
      to: BackgroundToolTaskStatus.running,
      deadlineAt: DateTime.utc(2026, 12, 28, 13),
    );
    expect(published, hasLength(1));

    // A superseded record removed from the durable table clears its count.
    records.deleteTask(task.taskId);
    expect(countsOf(published.last), {'running': 0, 'awaiting': 0});
  });

  test('a failed hand-over repeats on the next publish and is not swallowed', () async {
    final task = registry.register(
      sessionId: sessionId,
      toolCall: ToolCall(id: 'call-retry', name: 'shell_execute', arguments: const {}),
      runId: 'run-retry',
      generation: 1,
    );
    final future = Completer<ToolExecutionResult>();
    registry.move(task, future: future.future);

    final delivered = <CanonicalEvent>[];
    var attempts = 0;
    final retrying = BackgroundTaskSummaryPublisher(
      repository: () => records,
      publishFamilyEvent: (event) {
        attempts++;
        if (attempts == 1) throw StateError('gateway unavailable');
        delivered.add(event);
      },
    );

    expect(() => retrying.publishFor(sessionId), throwsStateError);
    expect(delivered, isEmpty);

    retrying.publishFor(sessionId);
    expect(attempts, 2);
    expect(delivered, hasLength(1));
    expect(
      Map<String, dynamic>.from(
        delivered.single.payload[BackgroundTaskSummary.key] as Map,
      ),
      {'running': 1, 'awaiting': 0},
    );

    retrying.publishFor(sessionId);
    expect(attempts, 2, reason: 'only a successful hand-over is remembered');

    future.complete(ToolExecutionResult.text('done'));
    await task.settled.future;
  });
}
