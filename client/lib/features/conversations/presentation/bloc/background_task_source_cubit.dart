import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import 'package:sanad_client/features/conversations/domain/conversation_client.dart';
import 'package:sanad_client/features/conversations/domain/models/background_task_source.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_workspace_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';

/// The Agent-owned background task list of the shown conversation (Task 927):
/// what is live and the finished pages the user has loaded so far.
@immutable
class BackgroundTaskSourceState extends Equatable {
  const BackgroundTaskSourceState({
    this.sessionId,
    this.hasLoaded = false,
    this.live = const [],
    this.finished = const [],
    this.hasMore = false,
    this.nextCursor,
    this.loadingMore = false,
  });

  static const empty = BackgroundTaskSourceState();

  final String? sessionId;

  /// Whether the first page of this conversation's list has arrived.
  final bool hasLoaded;
  final List<AgentBackgroundTask> live;
  final List<AgentBackgroundTask> finished;
  final bool hasMore;
  final String? nextCursor;
  final bool loadingMore;

  BackgroundTaskSourceState copyWith({
    String? sessionId,
    bool clearSession = false,
    bool? hasLoaded,
    List<AgentBackgroundTask>? live,
    List<AgentBackgroundTask>? finished,
    bool? hasMore,
    String? nextCursor,
    bool clearCursor = false,
    bool? loadingMore,
  }) => BackgroundTaskSourceState(
    sessionId: clearSession ? null : (sessionId ?? this.sessionId),
    hasLoaded: hasLoaded ?? this.hasLoaded,
    live: live ?? this.live,
    finished: finished ?? this.finished,
    hasMore: hasMore ?? this.hasMore,
    nextCursor: clearCursor ? null : (nextCursor ?? this.nextCursor),
    loadingMore: loadingMore ?? this.loadingMore,
  );

  @override
  List<Object?> get props => [sessionId, hasLoaded, live, finished, hasMore, nextCursor, loadingMore];
}

/// The one owner of the Agent's background task list for the shown
/// conversation. While a view that renders the rows is on screen ([setVisible])
/// it reads the list on opening, when the Agent's live counts signal that
/// conversation and on reconnect; while closed it reads nothing. It never
/// polls the list. Only [readOutput] is a per-task read, issued by the opened
/// row while the task runs.
class BackgroundTaskSourceCubit extends Cubit<BackgroundTaskSourceState> {
  BackgroundTaskSourceCubit({
    required this.agentStates,
    required this.agentState,
    required this.sessionStates,
    required this.sessionState,
    required this.repository,
    required this.supportsTaskSource,
    Stream<void>? capabilityChanges,
    this.pageSize = 10,
  }) : super(BackgroundTaskSourceState.empty) {
    _agentSubscription = agentStates.listen(_onAgentState);
    _sessionSubscription = sessionStates.listen((_) => _bind());
    _capabilitySubscription = capabilityChanges?.listen((_) => _bind());
    final source = repository;
    if (source is ConversationResynchronizationSource) {
      _resyncSubscription = (source as ConversationResynchronizationSource).resynchronizations.listen(
        _onResynchronized,
      );
    }
    _bind();
  }

  /// Marks whether a view that renders the Agent rows is on screen. Only while
  /// visible does this cubit transact `get_background_tasks`.
  void setVisible(bool visible) {
    if (_visible == visible || isClosed) return;
    _visible = visible;
    _listToken++;
    final agent = _agent;
    if (visible && agent != null && _sessionId != null) unawaited(refresh());
  }

  /// The device inventory and the selected conversation, read through one
  /// subscription each so the list owner follows the conversation on its own.
  final Stream<DeviceState> agentStates;
  final DeviceState Function() agentState;
  final Stream<SessionState> sessionStates;
  final SessionState Function() sessionState;
  final ConversationRepository repository;

  /// Whether the Agent of the device advertises `background_tools_v1.task_source`.
  final bool Function(String deviceId) supportsTaskSource;
  final int pageSize;

  /// The Agent accepts at most 50 rows in one `get_background_tasks` page.
  static const int agentPageCap = 50;

  StreamSubscription? _agentSubscription;
  StreamSubscription? _sessionSubscription;
  StreamSubscription<void>? _capabilitySubscription;
  StreamSubscription<String>? _changesSubscription;
  StreamSubscription<DeviceConfig>? _resyncSubscription;
  DeviceConfig? _agent;
  String? _sessionId;
  bool _visible = false;
  int _listToken = 0;

  DeviceConfig? _agentFor(Session? session) {
    final state = agentState();
    if (state is! DeviceActive) return null;
    for (final agent in state.agents) {
      if (SessionWorkspaceCoordinator.sessionMatchesAgent(session, agent)) return agent;
    }
    return null;
  }

  void _onAgentState(DeviceState _) => _bind();

  void _onResynchronized(DeviceConfig agent) {
    if (isClosed || !_visible || _agent?.id != agent.id || _sessionId == null) return;
    unawaited(refresh());
  }

  void _bind() {
    final session = sessionState().selectedSession;
    final agent = _agentFor(session);
    final supported = agent != null && supportsTaskSource(agent.id);
    final nextSessionId = supported && session != null ? session.id : null;
    final sameTarget = nextSessionId == _sessionId && agent?.id == _agent?.id;
    _agent = agent;
    if (sameTarget) return;
    _sessionId = nextSessionId;
    unawaited(_changesSubscription?.cancel());
    _changesSubscription = null;
    _listToken++;
    if (nextSessionId == null || agent == null) {
      emit(BackgroundTaskSourceState.empty);
      return;
    }
    emit(BackgroundTaskSourceState(sessionId: nextSessionId));
    _changesSubscription = repository.watchBackgroundTasksChanged(agent).listen((sessionId) {
      if (sessionId == _sessionId && _visible) unawaited(refresh());
    });
    if (_visible) unawaited(refresh());
  }

  /// Reads the shown conversation's list, keeping the finished pages already
  /// loaded: it reads as many rows as are shown now, following the cursor
  /// chain when the Agent's page cap splits the answer. Called when the panel
  /// opens and on every trigger the Agent supplies instead of polling. A
  /// failed read keeps the pages and clears Load more's in-flight flag.
  Future<void> refresh() async {
    final agent = _agent;
    final sessionId = _sessionId;
    if (agent == null || sessionId == null) return;
    final token = ++_listToken;
    final preserve = state.finished.length;
    final target = preserve > pageSize ? preserve : pageSize;
    final finished = <AgentBackgroundTask>[];
    final seen = <String>{};
    var live = state.live;
    var hasMore = false;
    String? nextCursor;
    String? cursor;
    var first = true;
    while (first || finished.length < target) {
      final remaining = target - finished.length;
      final limit = remaining > agentPageCap ? agentPageCap : (remaining < 1 ? 1 : remaining);
      final page = await repository.loadBackgroundTasks(agent, sessionId, limit: limit, cursor: cursor);
      if (isClosed || token != _listToken) return;
      if (page == null) {
        if (state.loadingMore) emit(state.copyWith(loadingMore: false));
        return;
      }
      if (first) live = page.live;
      first = false;
      for (final task in page.finished) {
        if (seen.add(task.taskId)) finished.add(task);
      }
      hasMore = page.hasMore;
      nextCursor = page.nextCursor;
      cursor = nextCursor;
      if (preserve == 0 || !hasMore || cursor == null || page.finished.isEmpty) break;
    }
    if (isClosed || token != _listToken) return;
    emit(
      state.copyWith(
        sessionId: sessionId,
        hasLoaded: true,
        live: live,
        finished: finished,
        hasMore: hasMore,
        nextCursor: nextCursor,
        clearCursor: nextCursor == null,
        loadingMore: false,
      ),
    );
  }

  /// Reads the next page of finished tasks and appends it.
  Future<void> loadMore() async {
    final agent = _agent;
    final sessionId = _sessionId;
    final cursor = state.nextCursor;
    if (agent == null || sessionId == null || !state.hasMore || cursor == null || state.loadingMore) return;
    final token = _listToken;
    emit(state.copyWith(loadingMore: true));
    final page = await repository.loadBackgroundTasks(agent, sessionId, limit: pageSize, cursor: cursor);
    if (isClosed || token != _listToken || page == null) {
      if (!isClosed && token == _listToken) emit(state.copyWith(loadingMore: false));
      return;
    }
    final seen = {for (final task in state.finished) task.taskId};
    emit(
      state.copyWith(
        finished: [
          ...state.finished,
          for (final task in page.finished)
            if (seen.add(task.taskId)) task,
        ],
        hasMore: page.hasMore,
        nextCursor: page.nextCursor,
        clearCursor: page.nextCursor == null,
        loadingMore: false,
      ),
    );
  }

  /// Reads one task's output: the partial output of a running task or the
  /// delivered result of a finished one. `null` when the read failed.
  Future<AgentBackgroundTaskOutput?> readOutput(String taskId) {
    final agent = _agent;
    final sessionId = _sessionId;
    if (agent == null || sessionId == null) return Future.value(null);
    return repository.loadBackgroundTaskOutput(agent, sessionId: sessionId, taskId: taskId);
  }

  @override
  Future<void> close() async {
    await _changesSubscription?.cancel();
    await _resyncSubscription?.cancel();
    await _agentSubscription?.cancel();
    await _sessionSubscription?.cancel();
    await _capabilitySubscription?.cancel();
    return super.close();
  }
}
