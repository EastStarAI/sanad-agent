import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/presentation/utils/tool_presentation_helper.dart';
import 'package:sanad_client/utils/wire_instant.dart';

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
        other.startedAt == startedAt;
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
  );
}

/// The durable states of a task, as the two entries spell them.
///
/// The Agent's stored tokens are the enum names (`timedOut`) or the two-word
/// storage name (`awaiting_user`), and older producers may send the snake-case
/// form (`timed_out`), so tokens are compared with separators removed.
enum BackgroundTaskState { running, awaitingUser, done, error, timedOut, cancelled, interrupted, unknown }

BackgroundTaskState backgroundTaskStateFromToken(String? token) =>
    switch ((token ?? '').replaceAll('_', '').toLowerCase()) {
      'running' => BackgroundTaskState.running,
      'awaitinguser' => BackgroundTaskState.awaitingUser,
      'done' || 'delivered' || 'finished' || 'completed' => BackgroundTaskState.done,
      'error' || 'failed' => BackgroundTaskState.error,
      'timedout' || 'timeout' => BackgroundTaskState.timedOut,
      'cancelled' || 'canceled' => BackgroundTaskState.cancelled,
      'interrupted' => BackgroundTaskState.interrupted,
      _ => BackgroundTaskState.unknown,
    };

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

  const BackgroundTasksView(
    this.tasks, {
    this.waitingRequests = const <DeviceSuspendedRequest>[],
  });

  static const BackgroundTasksView empty = BackgroundTasksView(
    <BackgroundTaskEntry>[],
  );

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

  bool get isEmpty => tasks.isEmpty && waitingRequests.isEmpty;

  static bool _isBackgroundEvent(CanonicalEvent event) =>
      event.metadata?['background'] is Map || event.metadata?['origin_kind']?.toString().trim() == 'background_result';

  @override
  bool operator ==(Object other) =>
      other is BackgroundTasksView &&
      listEquals(tasks, other.tasks) &&
      listEquals(waitingRequests, other.waitingRequests);

  @override
  int get hashCode => Object.hash(Object.hashAll(tasks), Object.hashAll(waitingRequests));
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
  );
}
