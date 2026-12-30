import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/background_task_source.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/background_task_source_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_state.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/background_tasks_projection.dart';

import '../../helpers/fake_conversation_repository.dart';

AgentBackgroundTask task(
  String id, {
  BackgroundTaskState state = BackgroundTaskState.running,
  Map<String, dynamic>? arguments,
}) => AgentBackgroundTask(
  taskId: id,
  toolCallId: 'call-$id',
  toolName: 'shell_execute',
  arguments: arguments ?? const {'command': 'sleep 300', 'description': 'Watch for new events'},
  state: state,
  startedAt: DateTime.utc(2026, 12, 28, 9),
  movedAt: DateTime.utc(2026, 12, 28, 9),
  finishedAt: state == BackgroundTaskState.running ? null : DateTime.utc(2026, 12, 28, 9, 12),
  runtimeMs: state == BackgroundTaskState.running ? null : 720000,
);

Session session(String id, {String deviceId = 'device-1'}) => Session(
  id: id,
  title: id,
  deviceId: deviceId,
  createdAt: DateTime.utc(2026, 12, 1),
  updatedAt: DateTime.utc(2026, 12, 1),
);

class _DelayedSecondPageRepository extends FakeConversationRepository {
  final Completer<AgentBackgroundTaskList?> secondPage = Completer();

  @override
  Future<AgentBackgroundTaskList?> loadBackgroundTasks(
    DeviceConfig agent,
    String sessionId, {
    int limit = 10,
    String? cursor,
  }) {
    backgroundTaskListRequests.add((sessionId, cursor));
    if (cursor != null) return secondPage.future;
    return Future.value(backgroundTaskListResponse);
  }
}

class _TestCubit<T> extends Cubit<T> {
  _TestCubit(super.initialState);
  void push(T next) => emit(next);
}

void main() {
  late FakeConversationRepository repository;
  late _TestCubit<DeviceState> agentCubit;
  late _TestCubit<SessionState> sessionCubit;
  late BackgroundTaskSourceCubit cubit;

  DeviceConfig agent({bool online = true}) => DeviceConfig(id: 'device-1', name: 'Mac', isOnline: online);

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  void build({
    bool supportsTaskSource = true,
    String? selectedSession = 's1',
    bool online = true,
    bool visible = true,
    bool Function(String)? readCapability,
    Stream<void>? capabilityChanges,
    int pageSize = 10,
  }) {
    final device = agent(online: online);
    agentCubit = _TestCubit<DeviceState>(DeviceActive(activeAgent: device, agents: [device]));
    sessionCubit = _TestCubit<SessionState>(
      SessionState(selectedSession: selectedSession == null ? null : session(selectedSession)),
    );
    cubit = BackgroundTaskSourceCubit(
      agentStates: agentCubit.stream,
      agentState: () => agentCubit.state,
      sessionStates: sessionCubit.stream,
      sessionState: () => sessionCubit.state,
      repository: repository,
      supportsTaskSource: readCapability ?? (_) => supportsTaskSource,
      capabilityChanges: capabilityChanges,
      pageSize: pageSize,
    );
    if (visible) cubit.setVisible(true);
  }

  setUp(() {
    repository = FakeConversationRepository();
  });

  tearDown(() async {
    await cubit.close();
    await agentCubit.close();
    await sessionCubit.close();
  });

  test('lists and counts a live task from the Agent list, never the loaded history', () async {
    repository.backgroundTaskListResponse = AgentBackgroundTaskList(
      live: [task('t-old')],
      finished: const [],
      hasMore: false,
      nextCursor: null,
    );
    build();
    await settle();

    expect(repository.backgroundTaskListRequests, [('s1', null)]);
    expect(cubit.state.sessionId, 's1');
    expect(cubit.state.hasLoaded, isTrue);
    expect(cubit.state.live.map((t) => t.taskId), ['t-old']);

    // The view the panel and the pill share counts the Agent list with an
    // empty loaded conversation: the task began before the loaded window.
    final view = BackgroundTasksView.fromAgentTasks(
      live: cubit.state.live,
      finished: cubit.state.finished,
      hasMoreFinished: cubit.state.hasMore,
      sessionId: 's1',
    );
    expect(view.agentSourced, isTrue);
    expect(view.runningCount, 1);
    expect(view.runningTasks.single.taskId, 't-old');
    expect(view.runningTasks.single.toolDetail, 'Watch for new events');
  });

  test('pages finished tasks with the cursor, newest pages appended without repeats', () async {
    repository.backgroundTaskListResponse = AgentBackgroundTaskList(
      live: const [],
      finished: [task('t1', state: BackgroundTaskState.done), task('t2', state: BackgroundTaskState.done)],
      hasMore: true,
      nextCursor: 'c1',
    );
    repository.backgroundTaskListResponseByCursor = {
      'c1': AgentBackgroundTaskList(
        live: const [],
        finished: [
          task('t2', state: BackgroundTaskState.done),
          task('t3', state: BackgroundTaskState.cancelled),
        ],
        hasMore: false,
        nextCursor: null,
      ),
    };
    build();
    await settle();
    expect(cubit.state.finished.map((t) => t.taskId), ['t1', 't2']);
    expect(cubit.state.hasMore, isTrue);

    await cubit.loadMore();
    expect(repository.backgroundTaskListRequests, [('s1', null), ('s1', 'c1')]);
    expect(cubit.state.finished.map((t) => t.taskId), ['t1', 't2', 't3']);
    expect(cubit.state.finished.last.state, BackgroundTaskState.cancelled);
    expect(cubit.state.hasMore, isFalse);

    await cubit.loadMore();
    expect(repository.backgroundTaskListRequests.length, 2, reason: 'no further page is read after the last one');
  });

  test('refreshes on the live counts signal of the shown conversation only, never by polling', () async {
    repository.backgroundTaskListResponse = const AgentBackgroundTaskList(
      live: [],
      finished: [],
      hasMore: false,
      nextCursor: null,
    );
    build();
    await settle();
    expect(repository.backgroundTaskListRequests.length, 1);

    repository.emitBackgroundTasksChanged('s-other');
    await settle();
    expect(repository.backgroundTaskListRequests.length, 1, reason: 'another conversation never refreshes the shown list');

    repository.emitBackgroundTasksChanged('s1');
    await settle();
    expect(repository.backgroundTaskListRequests, [('s1', null), ('s1', null)]);

    // No polling: nothing else reads the list on its own.
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(repository.backgroundTaskListRequests.length, 2);
  });

  test('a conversation change reads the new conversation and clears the old one', () async {
    repository.backgroundTaskListResponse = AgentBackgroundTaskList(
      live: [task('t1')],
      finished: const [],
      hasMore: false,
      nextCursor: null,
    );
    build();
    await settle();
    expect(cubit.state.live.map((t) => t.taskId), ['t1']);

    repository.backgroundTaskListResponse = AgentBackgroundTaskList(
      live: [task('t2')],
      finished: const [],
      hasMore: false,
      nextCursor: null,
    );
    sessionCubit.push(SessionState(selectedSession: session('s2')));
    await settle();
    expect(repository.backgroundTaskListRequests, [('s1', null), ('s2', null)]);
    expect(cubit.state.sessionId, 's2');
    expect(cubit.state.live.map((t) => t.taskId), ['t2']);
  });

  test('an open tab refreshes on reconnect and closes its reads when hidden', () async {
    repository.backgroundTaskListResponse = const AgentBackgroundTaskList(
      live: [],
      finished: [],
      hasMore: false,
      nextCursor: null,
    );
    build();
    await settle();
    expect(repository.backgroundTaskListRequests.length, 1);

    repository.emitResynchronized(agent());
    await settle();
    expect(repository.backgroundTaskListRequests.length, 2, reason: 'reconnect reads the list once while open');

    cubit.setVisible(false);
    repository.emitBackgroundTasksChanged('s1');
    repository.emitResynchronized(agent());
    await settle();
    expect(repository.backgroundTaskListRequests.length, 2, reason: 'closed tab reads nothing');
  });

  test('closed tab reads nothing on conversation change, live event or reconnect', () async {
    repository.backgroundTaskListResponse = const AgentBackgroundTaskList(
      live: [],
      finished: [],
      hasMore: false,
      nextCursor: null,
    );
    build(visible: false);
    await settle();
    expect(repository.backgroundTaskListRequests, isEmpty);

    repository.emitBackgroundTasksChanged('s1');
    repository.emitResynchronized(agent());
    sessionCubit.push(SessionState(selectedSession: session('s2')));
    await settle();
    expect(repository.backgroundTaskListRequests, isEmpty);

    cubit.setVisible(true);
    await settle();
    expect(repository.backgroundTaskListRequests, [('s2', null)]);
  });

  test('a capability response enables the source without navigating away', () async {
    final changes = StreamController<void>.broadcast();
    addTearDown(changes.close);
    var supported = false;
    build(readCapability: (_) => supported, capabilityChanges: changes.stream);
    expect(repository.backgroundTaskListRequests, isEmpty);

    supported = true;
    changes.add(null);
    await settle();
    expect(repository.backgroundTaskListRequests, [('s1', null)]);
  });

  test('an Agent first seen offline reads the list on its first reconnect', () async {
    build(online: false);
    await settle();
    repository.emitResynchronized(agent());
    await settle();
    expect(repository.backgroundTaskListRequests, [('s1', null), ('s1', null)]);
  });

  test('an older Agent without task_source reads nothing and keeps the empty state', () async {
    build(supportsTaskSource: false);
    await settle();
    expect(repository.backgroundTaskListRequests, isEmpty);
    expect(cubit.state, BackgroundTaskSourceState.empty);
  });

  test('a list change keeps every loaded page instead of truncating to the first page', () async {
    repository.backgroundTaskListResponse = AgentBackgroundTaskList(
      live: const [],
      finished: [task('t0', state: BackgroundTaskState.done), task('t1', state: BackgroundTaskState.done)],
      hasMore: true,
      nextCursor: 'c1',
    );
    repository.backgroundTaskListResponseByCursor = {
      'c1': AgentBackgroundTaskList(
        live: const [],
        finished: [task('t2', state: BackgroundTaskState.done), task('t3', state: BackgroundTaskState.done)],
        hasMore: false,
        nextCursor: null,
      ),
    };
    build(pageSize: 2);
    await settle();
    await cubit.loadMore();
    expect(cubit.state.finished.map((t) => t.taskId), ['t0', 't1', 't2', 't3']);

    repository.emitBackgroundTasksChanged('s1');
    await settle();
    await settle();
    await settle();

    expect(cubit.state.finished.map((t) => t.taskId), ['t0', 't1', 't2', 't3']);
    expect(cubit.state.hasMore, isFalse);
  });

  test('a failed refresh keeps the loaded pages and leaves Load more usable', () async {
    repository = _DelayedSecondPageRepository();
    repository.backgroundTaskListResponse = AgentBackgroundTaskList(
      live: const [],
      finished: [task('t0', state: BackgroundTaskState.done), task('t1', state: BackgroundTaskState.done)],
      hasMore: true,
      nextCursor: 'c1',
    );
    build(pageSize: 2);
    await settle();

    final more = cubit.loadMore();
    await settle();
    expect(cubit.state.loadingMore, isTrue);

    // A list change whose refresh fails while Load more is in flight.
    repository.backgroundTaskListResponse = null;
    repository.emitBackgroundTasksChanged('s1');
    await settle();
    await settle();

    expect(cubit.state.finished.map((t) => t.taskId), ['t0', 't1']);
    expect(cubit.state.hasMore, isTrue);
    expect(cubit.state.nextCursor, 'c1');
    expect(cubit.state.loadingMore, isFalse, reason: 'the failed refresh settles Load more');

    (repository as _DelayedSecondPageRepository).secondPage.complete(
      AgentBackgroundTaskList(
        live: const [],
        finished: [task('t2', state: BackgroundTaskState.done)],
        hasMore: false,
        nextCursor: null,
      ),
    );
    await more;
    expect(cubit.state.loadingMore, isFalse);
    expect(cubit.state.nextCursor, 'c1', reason: 'the superseded page did not replace the kept pages');
  });

  test('reads one task output for the shown session', () async {
    repository.backgroundTaskListResponse = const AgentBackgroundTaskList(live: [], finished: [], hasMore: false, nextCursor: null);
    repository.backgroundTaskOutputs['t1'] = const AgentBackgroundTaskOutput(
      taskId: 't1',
      state: BackgroundTaskState.running,
      output: 'listening on :3000',
      truncated: false,
    );
    build();
    await settle();
    final output = await cubit.readOutput('t1');
    expect(output?.output, 'listening on :3000');
    expect(output?.truncated, isFalse);
  });
}
