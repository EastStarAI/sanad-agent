import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'package:sanad_client/features/conversations/domain/models/background_task_source.dart';
import 'package:sanad_client/features/conversations/domain/models/background_task_summary.dart';
import 'package:sanad_client/features/conversations/domain/models/background_task_state.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/presentation/utils/tool_presentation_helper.dart';
import 'package:sanad_client/utils/wire_instant.dart';

export 'package:sanad_client/features/conversations/domain/models/background_task_state.dart';

/// One background task of the conversation, projected from the entries the
/// Client already holds: the moved call's first entry and, once it ends, the
/// machine-origin second entry.
///
/// Nothing here is stored: the same events always project the same list, so a
/// reload, a reconnect and a second device agree without a new Agent request.
@immutable
class BackgroundTaskEntry {
  const BackgroundTaskEntry({
    required this.taskId,
    required this.toolName,
    required this.toolCallId,
    required this.sessionId,
    required this.pendingRequestId,
    required this.state,
    required this.movedAt,
    required this.deadlineAt,
    required this.finishedAt,
    required this.resultText,
    required this.partialOutput,
    required this.hasPendingCard,
    required this.toolDetail,
    required this.startedAt,
    this.command = '',
    this.runtimeMs,
  });

  /// The globally unique task id the Agent names in both entries.
  final String taskId;
  final String toolName;

  /// The tool call the row's own cancel request already targets.
  final String? toolCallId;

  /// The session of the moved call, so a reveal is scoped to it.
  final String? sessionId;

  /// The request id of the waiting card this Client holds for the call, so a
  /// reveal names the card itself rather than the call.
  final String? pendingRequestId;
  final BackgroundTaskState state;
  final DateTime? movedAt;
  final DateTime? deadlineAt;
  final DateTime? finishedAt;

  /// The second entry's text, present once the task finished.
  final String? resultText;

  /// The first entry's partial tool output, if it had one.
  final String? partialOutput;

  /// Whether this Client holds the waiting card of the call: the row can then
  /// lead to it. A durable `awaiting_user` row without a card has nothing to
  /// open (the card was answered elsewhere or has not been hydrated yet).
  final bool hasPendingCard;

  /// The command (or short target) the running row names instead of the raw
  /// tool name; empty when the call carried no detail.
  final String toolDetail;

  /// When the call started, so a running row can tick its elapsed time.
  final DateTime? startedAt;

  /// The command the terminal view prints, when the call carried one.
  final String command;

  /// The recorded runtime of a finished task, when the Agent reported one.
  final int? runtimeMs;

  /// Whether the task still owns live work and can be stopped.
  bool get isLive => state == BackgroundTaskState.running || state == BackgroundTaskState.awaitingUser;

  String get title => toolName.isEmpty ? taskId : toolName;

  /// Stable ordering key: when it moved, else when its result arrived.
  DateTime? get orderTime => movedAt ?? finishedAt;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is BackgroundTaskEntry &&
        other.taskId == taskId &&
        other.toolName == toolName &&
        other.toolCallId == toolCallId &&
        other.sessionId == sessionId &&
        other.pendingRequestId == pendingRequestId &&
        other.state == state &&
        other.movedAt == movedAt &&
        other.deadlineAt == deadlineAt &&
        other.finishedAt == finishedAt &&
        other.resultText == resultText &&
        other.partialOutput == partialOutput &&
        other.hasPendingCard == hasPendingCard &&
        other.toolDetail == toolDetail &&
        other.startedAt == startedAt &&
        other.command == command &&
        other.runtimeMs == runtimeMs;
  }

  @override
  int get hashCode => Object.hash(
    taskId,
    toolName,
    toolCallId,
    sessionId,
    pendingRequestId,
    state,
    movedAt,
    deadlineAt,
    finishedAt,
    resultText,
    partialOutput,
    hasPendingCard,
    toolDetail,
    startedAt,
    command,
    runtimeMs,
  );
}

/// The durable states of a background task are owned by
/// `background_task_state.dart` and re-exported here for the panel.

/// Projects every background task of [events] once, ordered by move time.
///
/// The first entry carries the `background` block (task id, state, move and
/// deadline times); the second entry is a machine-origin user message with
/// `background_task_id` and `background_task_status`. Both entries of one task
/// join on the task id, so a task appears exactly once and keeps its terminal
/// state and result after later events.
///
/// [awaitingRequestIdsByToolCallId] are calls with a pending card the Client
/// already holds, mapped to that card's request id: a moved call waiting on the
/// user is shown as waiting, never running, even before the durable row's next
/// update reaches history.
List<BackgroundTaskEntry> projectBackgroundTasks(
  List<CanonicalEvent> events, {
  Map<String, String> awaitingRequestIdsByToolCallId = const {},
}) {
  final byTaskId = <String, _TaskAccumulator>{};

  _TaskAccumulator accumulator(String taskId) => byTaskId.putIfAbsent(taskId, () => _TaskAccumulator(taskId));

  for (final event in events) {
    final background = event.background;
    if (background != null) {
      final task = accumulator(background.taskId);
      task.movedAt ??= background.movedAt ?? event.timestamp;
      task.deadlineAt ??= background.deadlineAt;
      if (task.toolName.isEmpty) task.toolName = event.toolName ?? '';
      task.toolCallId ??= event.toolCallId;
      task.sessionId ??= event.sessionId;
      if (task.toolDetail.isEmpty) task.toolDetail = _toolDetailOf(event);
      if (task.command.isEmpty) task.command = _commandOf(event);
      task.startedAt ??= WireInstant.tryParse(event.metadata?['started_at']) ?? event.timestamp;
      if (task.toolCallId case final callId?) {
        task.hasPendingCard = awaitingRequestIdsByToolCallId.containsKey(callId);
        task.pendingRequestId ??= awaitingRequestIdsByToolCallId[callId];
      }
      // The first entry is never rewritten; a terminal second entry wins.
      if (task.finishedAt == null) {
        final state = backgroundTaskStateFromToken(background.state);
        task.state =
            state == BackgroundTaskState.running && awaitingRequestIdsByToolCallId.containsKey(event.toolCallId)
            ? BackgroundTaskState.awaitingUser
            : state;
      }
      final output = event.toolOutput;
      if (task.partialOutput == null && output is String && output.trim().isNotEmpty) {
        task.partialOutput = output;
      }
    }

    final resultTaskId = _backgroundResultTaskId(event);
    if (resultTaskId != null) {
      final task = accumulator(resultTaskId);
      task.finishedAt = event.timestamp;
      task.runtimeMs ??= event.runtimeMs;
      task.state = backgroundTaskStateFromToken(
        _backgroundResultStatus(event) ?? 'done',
      );
      final text = event.text.trim();
      if (text.isNotEmpty) task.resultText = text;
    }
  }

  final tasks = byTaskId.values.map((task) => task.toEntry()).toList(growable: false);
  tasks.sort((a, b) {
    final left = a.orderTime;
    final right = b.orderTime;
    if (left != null && right != null) {
      final byTime = left.compareTo(right);
      if (byTime != 0) return byTime;
    } else if (left != null) {
      return -1;
    } else if (right != null) {
      return 1;
    }
    return a.taskId.compareTo(b.taskId);
  });
  return List<BackgroundTaskEntry>.unmodifiable(tasks);
}

String? _backgroundResultTaskId(CanonicalEvent event) {
  if (event.metadata?['origin_kind']?.toString().trim() != 'background_result') return null;
  final taskId = event.metadata?['background_task_id']?.toString().trim();
  if (taskId != null && taskId.isNotEmpty) return taskId;
  return event.background?.taskId;
}

/// The value the Background tasks tab and its entry points watch.
///
/// It is value-equal: two states with the same tasks and waiting requests
/// compare equal, so a streamed text delta rebuilds neither the tab nor its
/// projection. [waitingRequests] is the conversation's pending list itself (the
/// same requests the cards render), never a second store; [runningTasks] drops
/// what finished and what already waits for the user, so a call appears in one
/// section only.
@immutable
class BackgroundTasksView {
  final List<BackgroundTaskEntry> tasks;
  final List<DeviceSuspendedRequest> waitingRequests;

  /// The finished tasks the Agent's own list returned, newest first; empty on
  /// an older Agent without `background_tools_v1.task_source`.
  final List<BackgroundTaskEntry> finishedTasks;

  /// Whether the Agent holds another page of finished tasks.
  final bool hasMoreFinished;

  /// Whether the live list and the counts come from the Agent's own list
  /// instead of the loaded history window.
  final bool agentSourced;

  const BackgroundTasksView(
    this.tasks, {
    this.waitingRequests = const <DeviceSuspendedRequest>[],
    this.finishedTasks = const <BackgroundTaskEntry>[],
    this.hasMoreFinished = false,
    this.agentSourced = false,
  });

  static const BackgroundTasksView empty = BackgroundTasksView(
    <BackgroundTaskEntry>[],
  );

  /// The view of the Agent's own task list: live tasks (oldest first) and the
  /// loaded finished pages (newest first), joined with the cards this Client
  /// already holds, so a live task whose card is held waits instead of runs.
  factory BackgroundTasksView.fromAgentTasks({
    required List<AgentBackgroundTask> live,
    required List<AgentBackgroundTask> finished,
    required bool hasMoreFinished,
    Iterable<DeviceSuspendedRequest> pendingRequests = const [],
    String? sessionId,
  }) {
    final waiting = _waitingRequests(pendingRequests, sessionId);
    final cards = _awaitingRequestIdsByToolCallId(waiting);
    return BackgroundTasksView(
      [
        for (final task in live)
          _agentTaskEntry(
            task,
            sessionId: sessionId,
            cardRequestId: task.toolCallId == null ? null : cards[task.toolCallId],
          ),
      ],
      waitingRequests: List<DeviceSuspendedRequest>.unmodifiable(waiting),
      finishedTasks: [
        for (final task in finished) _agentTaskEntry(task, sessionId: sessionId, cardRequestId: null),
      ],
      hasMoreFinished: hasMoreFinished,
      agentSourced: true,
    );
  }

  /// Projects only the background-relevant events: an unrelated delta costs
  /// one metadata check per event and produces an equal view.
  factory BackgroundTasksView.fromState(
    List<CanonicalEvent> events, {
    Iterable<DeviceSuspendedRequest> pendingRequests = const [],
    String? sessionId,
  }) {
    final waiting = _waitingRequests(pendingRequests, sessionId);
    return _project(
      [
        for (final event in events)
          if (_isBackgroundEvent(event)) event,
      ],
      waiting,
    );
  }

  static BackgroundTasksView _project(
    List<CanonicalEvent> backgroundEvents,
    List<DeviceSuspendedRequest> waiting,
  ) => BackgroundTasksView(
    projectBackgroundTasks(
      backgroundEvents,
      awaitingRequestIdsByToolCallId: _awaitingRequestIdsByToolCallId(waiting),
    ),
    waitingRequests: List<DeviceSuspendedRequest>.unmodifiable(waiting),
  );

  /// The tasks still running in the background, once a waiting card is not
  /// theirs: a finished task and a task waiting for the user are not running.
  List<BackgroundTaskEntry> get runningTasks => [
    for (final task in tasks)
      if (task.state == BackgroundTaskState.running && !task.hasPendingCard) task,
  ];

  /// Durable tasks waiting for the user whose card this Client does not hold.
  ///
  /// They have no card to link to, but they are still waiting: dropping them
  /// would hide a request from the user, so the list shows them and the
  /// indicator counts them.
  List<BackgroundTaskEntry> get unheldWaitingTasks => [
    for (final task in tasks)
      if (task.state == BackgroundTaskState.awaitingUser && !task.hasPendingCard) task,
  ];

  int get runningCount => runningTasks.length;

  int get waitingCount => waitingRequests.length + unheldWaitingTasks.length;

  /// Whether the indicator has anything to say.
  bool get hasCounts => runningCount > 0 || waitingCount > 0;

  bool get isEmpty =>
      tasks.isEmpty && waitingRequests.isEmpty && finishedTasks.isEmpty && !agentSourced;

  static bool _isBackgroundEvent(CanonicalEvent event) =>
      event.metadata?['background'] is Map || event.metadata?['origin_kind']?.toString().trim() == 'background_result';

  @override
  bool operator ==(Object other) =>
      other is BackgroundTasksView &&
      listEquals(tasks, other.tasks) &&
      listEquals(waitingRequests, other.waitingRequests) &&
      listEquals(finishedTasks, other.finishedTasks) &&
      other.hasMoreFinished == hasMoreFinished &&
      other.agentSourced == agentSourced;

  @override
  int get hashCode => Object.hash(
    Object.hashAll(tasks),
    Object.hashAll(waitingRequests),
    Object.hashAll(finishedTasks),
    hasMoreFinished,
    agentSourced,
  );
}

/// The compact indicator counts from the one summary store: the Agent's
/// summary carries running and awaiting background tasks, and waiting joins
/// the waiting cards the Client holds with the awaiting tasks. A held card
/// whose tool-call identity matches an awaiting Agent task is counted by the
/// summary once, even when its history row is outside the loaded window. A
/// card without a matching identity is counted as a foreground waiting card
/// unless loaded history already names it as one of those background tasks.
({int running, int waiting}) backgroundTaskCountsFromSummary(
  BackgroundTaskSummary summary, {
  required List<DeviceSuspendedRequest> waitingRequests,
  required List<BackgroundTaskEntry> backgroundTasks,
}) {
  final summaryIds = summary.awaiting > 0 ? summary.awaitingToolCallIds.toSet() : const <String>{};
  final knownBackgroundRequestIds = {
    for (final task in backgroundTasks)
      if (task.state == BackgroundTaskState.awaitingUser && task.hasPendingCard && task.pendingRequestId != null)
        task.pendingRequestId!,
  };
  final knownBackgroundToolCallIds = {
    for (final task in backgroundTasks)
      if (task.state == BackgroundTaskState.awaitingUser && task.toolCallId != null) task.toolCallId!,
  };
  var foregroundWaiting = 0;
  for (final request in waitingRequests) {
    final toolCallId = request.toolCallId?.trim();
    if (toolCallId != null && toolCallId.isNotEmpty && summaryIds.contains(toolCallId)) continue;
    if (knownBackgroundRequestIds.contains(request.requestId)) continue;
    if (toolCallId != null && knownBackgroundToolCallIds.contains(toolCallId)) continue;
    foregroundWaiting++;
  }
  return (running: summary.running, waiting: summary.awaiting + foregroundWaiting);
}

BackgroundTaskEntry _agentTaskEntry(
  AgentBackgroundTask task, {
  String? sessionId,
  String? cardRequestId,
}) {
  final command = task.command;
  final detail = task.description.isNotEmpty
      ? task.description
      : (command.isNotEmpty ? command.replaceAll(RegExp(r'\s+'), ' ') : ToolPresentationHelper.cleanToolTitle(task.toolName));
  final liveState = task.state == BackgroundTaskState.running && cardRequestId != null
      ? BackgroundTaskState.awaitingUser
      : task.state;
  return BackgroundTaskEntry(
    taskId: task.taskId,
    toolName: task.toolName,
    toolCallId: task.toolCallId,
    sessionId: sessionId,
    pendingRequestId: cardRequestId,
    state: liveState,
    movedAt: task.movedAt,
    deadlineAt: null,
    finishedAt: task.finishedAt,
    resultText: null,
    partialOutput: null,
    hasPendingCard: cardRequestId != null,
    toolDetail: detail,
    startedAt: task.startedAt ?? task.movedAt ?? task.finishedAt,
    command: command,
    runtimeMs: task.runtimeMs,
  );
}

List<DeviceSuspendedRequest> _waitingRequests(
  Iterable<DeviceSuspendedRequest> requests,
  String? sessionId,
) => [
  for (final request in requests)
    if (sessionId == null || request.sessionId == sessionId) request,
];

Map<String, String> _awaitingRequestIdsByToolCallId(
  Iterable<DeviceSuspendedRequest> pendingRequests,
) => {
  for (final request in pendingRequests)
    if (request.toolCallId case final id? when id.isNotEmpty) id: request.requestId,
};

/// The projection owner of one Background tasks tab.
///
/// [viewFor] is the tab's only projection point, and it is gated on a cheap
/// change signal: the background-relevant events compared by identity plus the
/// session's waiting list compared by value. A streamed text delta changes
/// neither,
/// so the per-task accumulation, sorting and entry building are skipped and
/// the last view is returned as-is. [projectionCount] records how many times
/// the tasks were actually projected so a test can prove that.
class BackgroundTasksProjection {
  List<CanonicalEvent> _backgroundEvents = const [];
  List<DeviceSuspendedRequest> _waiting = const [];
  BackgroundTasksView _view = BackgroundTasksView.empty;
  bool _projected = false;
  int _projections = 0;

  /// How many times the tasks were projected.
  @visibleForTesting
  int get projectionCount => _projections;

  BackgroundTasksView viewFor(
    List<CanonicalEvent> events, {
    Iterable<DeviceSuspendedRequest> pendingRequests = const [],
    String? sessionId,
  }) {
    final backgroundEvents = <CanonicalEvent>[
      for (final event in events)
        if (BackgroundTasksView._isBackgroundEvent(event)) event,
    ];
    final waiting = _waitingRequests(pendingRequests, sessionId);
    if (_projected && _sameEvents(backgroundEvents, _backgroundEvents) && listEquals(waiting, _waiting)) {
      return _view;
    }
    _backgroundEvents = backgroundEvents;
    _waiting = waiting;
    _projected = true;
    _projections++;
    return _view = BackgroundTasksView._project(backgroundEvents, waiting);
  }

  static bool _sameEvents(List<CanonicalEvent> left, List<CanonicalEvent> right) {
    if (left.length != right.length) return false;
    for (var index = 0; index < left.length; index++) {
      if (!identical(left[index], right[index])) return false;
    }
    return true;
  }
}

String? _backgroundResultStatus(CanonicalEvent event) {
  final status = event.metadata?['background_task_status']?.toString().trim();
  return status == null || status.isEmpty ? null : status;
}

String _commandOf(CanonicalEvent event) {
  final input = event.toolInput;
  Map<String, dynamic>? map;
  if (input is Map) {
    map = Map<String, dynamic>.from(input);
  } else if (input is String) {
    try {
      final decoded = jsonDecode(input);
      if (decoded is Map) map = Map<String, dynamic>.from(decoded);
    } catch (_) {}
  }
  return map?['command']?.toString() ?? '';
}

/// The detail a row names: the model's description, the command when it wrote
/// none, then the shared tool suffix.
String _toolDetailOf(CanonicalEvent event) {
  final input = event.toolInput;
  Map<String, dynamic>? map;
  if (input is Map) {
    map = Map<String, dynamic>.from(input);
  } else if (input is String) {
    try {
      final decoded = jsonDecode(input);
      if (decoded is Map) map = Map<String, dynamic>.from(decoded);
    } catch (_) {}
  }
  if (map != null) {
    final description = map['description']?.toString().trim();
    if (description != null && description.isNotEmpty) return description;
    final command = map['command']?.toString().trim();
    if (command != null && command.isNotEmpty) return command.replaceAll(RegExp(r'\s+'), ' ');
  }
  return ToolPresentationHelper.getToolDetailSuffix(event).trim();
}

class _TaskAccumulator {
  _TaskAccumulator(this.taskId);

  final String taskId;
  String toolName = '';
  String? toolCallId;
  String? sessionId;
  String? pendingRequestId;
  BackgroundTaskState state = BackgroundTaskState.unknown;
  DateTime? movedAt;
  DateTime? deadlineAt;
  DateTime? finishedAt;
  String? resultText;
  String? partialOutput;
  bool hasPendingCard = false;
  String toolDetail = '';
  String command = '';
  int? runtimeMs;
  DateTime? startedAt;

  BackgroundTaskEntry toEntry() => BackgroundTaskEntry(
    taskId: taskId,
    toolName: toolName,
    toolCallId: toolCallId,
    sessionId: sessionId,
    pendingRequestId: pendingRequestId,
    state: state,
    movedAt: movedAt,
    deadlineAt: deadlineAt,
    finishedAt: finishedAt,
    resultText: resultText,
    partialOutput: partialOutput,
    hasPendingCard: hasPendingCard,
    toolDetail: toolDetail,
    startedAt: startedAt,
    command: command,
    runtimeMs: runtimeMs,
  );
}
