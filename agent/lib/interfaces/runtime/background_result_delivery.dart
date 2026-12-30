import 'dart:async';

import 'package:logging/logging.dart';
import 'package:sanad_agent/capabilities/runtime/interactive_request_answer.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/engine/runtime/background_entry_handoff.dart';
import 'package:sanad_agent/engine/runtime/background_tool_task.dart';
import 'package:sanad_agent/engine/runtime/machine_entry_appender.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/engine/runtime/work_notification_attribution.dart';

export 'package:sanad_agent/engine/runtime/work_notification_attribution.dart'
    show WorkNotificationAttribution, ScheduledRunCloseReason;
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/tool_argument_display.dart';

/// Runs [action] inside the session's one decision chain.
typedef SessionOperationSerializer =
    Future<T> Function<T>(String sessionId, Future<T> Function() action);

/// The second entry of a background tool call.
///
/// It writes one machine-origin history message per finished task, inside the
/// per-session decision chain, and only then moves the durable record to
/// `delivered`. The identity is deterministic (`background:<taskId>`), so a
/// crash between the append and the record update replays into the same row.
///
/// Two paths, one entry each:
/// - a running turn gets the entry appended to its live history at the safe
///   point the chain protects;
/// - an idle session gets its history appended and is then woken: the queued
///   head is drained into the same request, or a continuation turn runs when
///   nothing is queued.
class BackgroundResultDeliveryService implements BackgroundEntryDelivery {
  final BackgroundToolTaskRepository Function() _repository;
  final SessionOperationSerializer _serialize;
  final MachineEntryAppender Function(String sessionId) _runnerFor;
  final MachineEntryTurnQueue? Function(String sessionId) _activeRunnerFor;
  final bool Function(String sessionId) _isSessionBusy;
  final bool Function(String sessionId) _isCompacting;
  final bool Function(String sessionId) _hasQueued;
  final void Function(String sessionId) _drainQueue;
  final Future<void> Function(
    String sessionId,
    String wakeId,
    WorkNotificationAttribution attribution,
  )
  _startWake;
  final void Function(String sessionId, void Function() retry)
  _retryAfterCompaction;
  final void Function(CanonicalEvent event)? _publishFamilyEvent;
  final void Function({
    required String sessionId,
    required String taskId,
    required WorkNotificationAttribution attribution,
  })?
  _onTaskSettledNotification;
  final void Function({
    required String sessionId,
    required String scheduleId,
    required String runId,
    required ScheduledRunCloseReason reason,
    String? activeTurnRunId,
  })?
  _onScheduledRunClose;
  final Logger _logger = Logger('BackgroundResultDelivery');

  final Map<String, List<_PendingResult>> _pending = {};
  final Set<String> _scheduled = {};
  final Set<String> _followUp = {};
  final Map<String, Future<void>> _inFlight = {};

  BackgroundResultDeliveryService({
    required BackgroundToolTaskRepository Function() repository,
    required SessionOperationSerializer serializeOperation,
    required MachineEntryAppender Function(String sessionId) runnerFor,
    required MachineEntryTurnQueue? Function(String sessionId) activeRunnerFor,
    required bool Function(String sessionId) isSessionBusy,
    required bool Function(String sessionId) isCompacting,
    required bool Function(String sessionId) hasQueued,
    required void Function(String sessionId) drainQueue,
    required Future<void> Function(
      String sessionId,
      String wakeId,
      WorkNotificationAttribution attribution,
    )
    startWake,
    required void Function(String sessionId, void Function() retry)
    retryAfterCompaction,
    void Function(CanonicalEvent event)? publishFamilyEvent,
    void Function({
      required String sessionId,
      required String taskId,
      required WorkNotificationAttribution attribution,
    })?
    onTaskSettledNotification,
    void Function({
      required String sessionId,
      required String scheduleId,
      required String runId,
      required ScheduledRunCloseReason reason,
      String? activeTurnRunId,
    })?
    onScheduledRunClose,
  }) : _repository = repository,
       _serialize = serializeOperation,
       _runnerFor = runnerFor,
       _activeRunnerFor = activeRunnerFor,
       _isSessionBusy = isSessionBusy,
       _isCompacting = isCompacting,
       _hasQueued = hasQueued,
       _drainQueue = drainQueue,
       _startWake = startWake,
       _retryAfterCompaction = retryAfterCompaction,
       _publishFamilyEvent = publishFamilyEvent,
       _onTaskSettledNotification = onTaskSettledNotification,
       _onScheduledRunClose = onScheduledRunClose;

  @override
  void onTaskSettled(
    BackgroundToolTask task,
    ToolExecutionResult result,
    BackgroundToolTaskStatus status, {
    Duration? runtime,
  }) {
    // An interactive task is not delivered at the answer: it waits for the
    // call's real outcome, which arrives as its own terminal settle.
    if (!status.isTerminal || status == BackgroundToolTaskStatus.delivered) {
      return;
    }
    final stoppedByUser =
        status == BackgroundToolTaskStatus.cancelled &&
        task.cancellationScope.reason == RunCancellationReason.userStop;
    _pending
        .putIfAbsent(task.sessionId, () => [])
        .removeWhere((pending) => pending.task.taskId == task.taskId);
    _pending
        .putIfAbsent(task.sessionId, () => [])
        .add(
          _PendingResult(
            task,
            result,
            status,
            runtime,
            stoppedByUser: stoppedByUser,
          ),
        );
    _schedule(task.sessionId, followUp: true);
    if (!stoppedByUser) {
      _onTaskSettledNotification?.call(
        sessionId: task.sessionId,
        taskId: task.taskId,
        attribution: task.attribution,
      );
    }
  }

  /// Whether a settled task still waits for its row or for the turn's safe
  /// point.
  bool hasPendingDelivery(String sessionId) =>
      _pending[sessionId]?.isNotEmpty ?? false;

  /// The second entry of [record] while it is settled and still owed, or null
  /// when nothing waits for it. It is the delivered projection, so a Client
  /// reading during the wait and after delivery sees the same result.
  Message? pendingSecondEntry(BackgroundToolTaskRecord record) {
    for (final pending
        in _pending[record.sessionId] ?? const <_PendingResult>[]) {
      if (pending.task.taskId == record.taskId) {
        return _secondEntry(_Deliverable(record, pending));
      }
    }
    return null;
  }

  /// Schedules a kept delivery after a turn released its session (Stop, Send
  /// now, or any turn close).
  ///
  /// The entry queued on the retiring runner is not lost: its durable record
  /// is still terminal, so the retry appends it idle and wakes the session, or
  /// joins the successor turn once that has started.
  static void scheduleKeptDeliveryRetry(String sessionId) {
    if (!getIt.isRegistered<BackgroundResultDeliveryService>()) return;
    final delivery = getIt<BackgroundResultDeliveryService>();
    if (!delivery.hasPendingDelivery(sessionId)) return;
    // The released run's successor (if any) starts in a microtask; one event
    // turn later the retry either joins it or sees an idle session.
    unawaited(Future<void>(() => delivery.retry(sessionId)));
  }

  /// Delivers every entry kept for [sessionId] that is still owed, and waits
  /// for the current delivery round to finish.
  Future<void> retry(String sessionId) async {
    // A round already in flight can have queued the entry on a runner that is
    // retiring, so after it settles one fresh round runs for what it left.
    final inFlight = _inFlight[sessionId];
    if (inFlight != null) await inFlight;
    if (!hasPendingDelivery(sessionId)) return;
    _schedule(sessionId);
    await _inFlight[sessionId];
  }

  void _schedule(String sessionId, {bool followUp = false}) {
    if (!_scheduled.add(sessionId)) {
      // Only a new settlement arriving while this round runs earns one more
      // round after its wake; an unchanged deferred entry never does.
      if (followUp) _followUp.add(sessionId);
      return;
    }
    _followUp.remove(sessionId);
    final future = _runQueue(sessionId);
    _inFlight[sessionId] = future;
    unawaited(future);
  }

  /// One delivery round after another until nothing is owed for the session,
  /// then one wake for everything the rounds delivered.
  ///
  /// Coalescing the wake matters: two tasks finishing together must produce
  /// two entries and one wake, not two turns racing for the same session.
  /// A new settlement during that wake arms one follow-up round, so it is
  /// never swallowed by the round's guard.
  Future<void> _runQueue(String sessionId) async {
    try {
      while (true) {
        String? wakeId;
        var wakeAttribution = WorkNotificationAttribution.user;
        final scheduledDelivered = <WorkNotificationAttribution>[];
        var deliveredIdle = false;
        while (true) {
          final wake = await _serialize(
            sessionId,
            () => _deliverInChain(sessionId),
          );
          if (wake != null) deliveredIdle = true;
          scheduledDelivered.addAll(wake?.scheduledAttributions ?? const []);
          if (wakeId == null && wake?.wakeId != null) {
            wakeAttribution = wake!.attribution;
          }
          wakeId ??= wake?.wakeId;
          // A round without a delivery made no progress: whatever stayed
          // pending was deferred for compaction or postponed by an error, and
          // its own retry trigger runs it again. Looping here would spin.
          if (wake == null) break;
          if (_pending[sessionId]?.isEmpty ?? true) break;
        }
        if (deliveredIdle) {
          await _wake(sessionId, wakeId, wakeAttribution, scheduledDelivered);
        }
        if (!_followUp.remove(sessionId)) break;
      }
    } finally {
      _scheduled.remove(sessionId);
      _inFlight.remove(sessionId);
      if (_followUp.remove(sessionId) && hasPendingDelivery(sessionId)) {
        _schedule(sessionId);
      }
    }
  }

  /// [wakeId] is null when every entry this round delivered was a user stop:
  /// the entries are in history for the next request, whatever starts it,
  /// but no turn of their own — a message already waiting is still drained.
  Future<void> _wake(
    String sessionId,
    String? wakeId,
    WorkNotificationAttribution attribution,
    List<WorkNotificationAttribution> scheduledDelivered,
  ) async {
    // Every scheduled run delivered this round closes through the one
    // table as covered; the wake's own run is passed as the active turn's
    // run id, so the table leaves it for the wake turn's end to decide.
    void coverExcept(String? carriedRunId) {
      for (final scheduled in scheduledDelivered) {
        _onScheduledRunClose?.call(
          sessionId: sessionId,
          scheduleId: scheduled.scheduleId ?? '',
          runId: scheduled.scheduleRunId ?? '',
          reason: ScheduledRunCloseReason.covered,
          activeTurnRunId: carriedRunId,
        );
      }
    }

    if (_isSessionBusy(sessionId)) {
      // A turn already started while the entries were written; its next
      // request reads them from history, so no second wake is started.
      coverExcept(null);
      _drainQueue(sessionId);
      return;
    }
    if (_hasQueued(sessionId)) {
      coverExcept(null);
      _drainQueue(sessionId);
      return;
    }
    if (wakeId == null) {
      // Every entry was a user stop: no wake carries any run, so each
      // delivered scheduled run still closes through the table.
      coverExcept(null);
      return;
    }
    coverExcept(attribution.scheduleRunId);
    await _startWake(sessionId, wakeId, attribution);
  }

  Future<_WakeRequest?> _deliverInChain(String sessionId) async {
    final batch = List<_PendingResult>.of(
      _pending[sessionId] ?? const <_PendingResult>[],
    );
    if (batch.isEmpty) return null;
    final repository = _repository();
    final deliverable = <_Deliverable>[];
    for (final pending in batch) {
      final record = repository.findTask(pending.task.taskId);
      if (record == null || record.resultMessageId != null) {
        _removePending(sessionId, pending);
        continue;
      }
      if (!record.status.isTerminal) {
        _removePending(sessionId, pending);
        continue;
      }
      deliverable.add(_Deliverable(record, pending));
    }
    if (deliverable.isEmpty) return null;
    if (_isCompacting(sessionId)) {
      // Never into a history a compaction is replacing: keep every entry and
      // retry after the compaction releases the chain.
      _retryAfterCompaction(sessionId, () => _schedule(sessionId));
      return null;
    }
    // A running turn takes the entry only at its next safe point: inserting it
    // mid-request would put a user row between a tool call and its results, or
    // after the request it was meant to reach. The turn flushes it and makes
    // one more request, so no wake is needed. An idle session gets the entry in
    // history first and is then woken.
    final active = _activeRunnerFor(sessionId);
    final idleRunner = active == null ? _runnerFor(sessionId) : null;
    String? wakeId;
    var wakeAttribution = WorkNotificationAttribution.user;
    final scheduledAttributions = <WorkNotificationAttribution>[];
    var deliveredIdle = false;
    for (final item in deliverable) {
      final message = _secondEntry(item);
      try {
        if (active != null) {
          active.queueMachineEntry(
            message,
            onAppended: () {
              _markDelivered(item.record.taskId, message);
              _removePending(sessionId, item.pending);
              _publishEntry(sessionId, message);
              // Delivered inside the active turn: no wake will carry this
              // run, so its row closes covered by that turn's outcome.
              _coverScheduled(sessionId, _itemAttribution(item));
            },
          );
          continue;
        }
        await idleRunner!.appendMachineEntry(message);
        _removePending(sessionId, item.pending);
        _markDelivered(item.record.taskId, message);
        _publishEntry(sessionId, message);
        deliveredIdle = true;
        // A user stop is written like every other entry but earns no wake:
        // the cause is known in memory from the settlement and, after a
        // restart, from the record's cancel reason. A model stop, a self
        // finish, a failure and a timeout all keep their wake.
        final itemAttribution = _itemAttribution(item);
        if (!item.pending.stoppedByUser && !item.record.stoppedByUser) {
          if (wakeId == null) wakeAttribution = itemAttribution;
          wakeId ??= _wakeId(item);
          if (itemAttribution.isScheduled) {
            scheduledAttributions.add(itemAttribution);
          }
        } else {
          // A user stop earns no wake, but its scheduled run must not
          // close yet: a finished sibling in this same batch may still
          // wake the run, and only the wake's own run id tells the close
          // table to defer. Collect it like the finished items; _wake
          // decides every collected run after the loop.
          if (itemAttribution.isScheduled) {
            scheduledAttributions.add(itemAttribution);
          }
        }
      } catch (error) {
        _logger.warning(
          'Second entry for task ${item.record.taskId} is postponed: $error',
        );
      }
    }
    return deliveredIdle
        ? _WakeRequest(wakeId, wakeAttribution, scheduledAttributions)
        : null;
  }

  void _removePending(String sessionId, _PendingResult pending) {
    final list = _pending[sessionId];
    if (list == null) return;
    list.remove(pending);
    if (list.isEmpty) _pending.remove(sessionId);
  }

  /// The durable identity of one task's machine entry: the same id on the live
  /// event, the persisted message, and the history row.
  static String messageIdFor(String taskId) => 'background:$taskId';

  /// The live event of one committed machine entry.
  ///
  /// It carries the same type, id, and fields the history projection gives the
  /// persisted row, so a Client folds the live arrival and a reloaded row into
  /// exactly one entry by `message_id`. A reader that does not know the event
  /// type ignores it; nothing here is a user bubble.
  static CanonicalEvent secondEntryEvent({
    required String sessionId,
    required String taskId,
    required String taskStatus,
    required String content,
    required String timestamp,
    String? toolName,
    Map<String, dynamic>? toolArguments,
    int? runtimeMs,
  }) {
    final messageId = messageIdFor(taskId);
    const originKind = MessageHistoryIdentity.backgroundResultOriginKind;
    return CanonicalEvent(
      type: CanonicalEventTypes.backgroundResult,
      sessionId: sessionId,
      payload: {
        'content': content,
        'status': taskStatus,
        'timestamp': timestamp,
        'message_id': messageId,
        'history_status': MessageHistoryIdentity.active,
        'replay_eligible': false,
        'origin_kind': originKind,
        'background_task_id': taskId,
        'background_task_status': taskStatus,
        'metadata': {
          'message_id': messageId,
          'origin_kind': originKind,
          'background_task_id': taskId,
          'background_task_status': taskStatus,
          'background_tool_name': ?toolName,
          if (toolArguments != null && toolArguments.isNotEmpty)
            'background_tool_arguments': toolArguments,
          'background_runtime_ms': ?runtimeMs,
          'received_at': timestamp,
        },
      },
    );
  }

  /// The live copy of the row that was just committed.
  void _publishEntry(String sessionId, Message message) {
    final publish = _publishFamilyEvent;
    if (publish == null) return;
    final metadata = message.metadata;
    try {
      publish(
        secondEntryEvent(
          sessionId: sessionId,
          taskId: metadata?['background_task_id'] as String,
          taskStatus: metadata?['background_task_status'] as String,
          content: message.content ?? '',
          timestamp: metadata?['received_at'] as String,
          toolName: metadata?['background_tool_name'] as String?,
          toolArguments: metadata?['background_tool_arguments'] is Map
              ? Map<String, dynamic>.from(
                  metadata!['background_tool_arguments'] as Map,
                )
              : null,
          runtimeMs: metadata?['background_runtime_ms'] as int?,
        ),
      );
    } catch (error) {
      // A transport failure must never fail the durable delivery it follows.
      _logger.fine('Live event for the second entry failed: $error');
    }
  }

  /// Moves the durable record after its row exists, never before.
  void _markDelivered(String taskId, Message message) {
    _repository().transition(
      taskId: taskId,
      to: BackgroundToolTaskStatus.delivered,
      resultMessageId: message.metadata!['message_id'] as String,
    );
  }

  /// One wake per batch: the first delivered task names it, so a retry of the
  /// same batch reuses the same wake identity.
  String _wakeId(_Deliverable item) => 'background-wake:${item.record.taskId}';

  /// The machine-origin history message of one finished task.
  Message _secondEntry(_Deliverable item) {
    final record = item.record;
    final result = item.pending.result;
    final status = item.pending.status;
    final arguments = _displayArguments(
      record.toolName,
      item.pending.task.arguments,
    );
    final runtimeMs = item.pending.runtime?.inMilliseconds;
    return Message(
      role: MessageRole.user,
      content: _entryText(record, result, status, item.pending.task),
      metadata: {
        'message_id': messageIdFor(record.taskId),
        MessageHistoryIdentity.originKindKey:
            MessageHistoryIdentity.backgroundResultOriginKind,
        'background_task_id': record.taskId,
        'background_task_status': status.storageName,
        // Additive identity of the tool behind the entry, so a Client that no
        // longer holds the call row still draws the same tool again. The model
        // reads only the content, never this metadata.
        'background_tool_name': record.toolName,
        if (arguments.isNotEmpty) 'background_tool_arguments': arguments,
        // The call's whole run, from its start to this settlement: never the
        // delivery time, and never the partial runtime of the move. A
        // record-only carrier (a restart) has none and omits the key.
        if (runtimeMs != null && runtimeMs > 0)
          'background_runtime_ms': runtimeMs,
        'received_at': DateTime.now().toUtc().toIso8601String(),
      },
    );
  }

  static String _entryText(
    BackgroundToolTaskRecord record,
    ToolExecutionResult result,
    BackgroundToolTaskStatus status,
    BackgroundToolTask task,
  ) {
    // An interactive card's answer reaches the model exactly as the live and
    // restored paths give it: no status, task id, error code or warning is
    // woven into it, and no second raw command repeats it. Those stay in the
    // entry's metadata.
    final stoppedByAssistant =
        task.cancellationScope.reason == RunCancellationReason.assistantStop;
    if (_isCardAnswer(record, result)) {
      return status == BackgroundToolTaskStatus.cancelled && stoppedByAssistant
          ? InteractiveRequestAnswer.forCancel(
              toolName: record.toolName,
              byAssistant: true,
            ).resultText
          : result.displayText;
    }
    final state = switch (status) {
      BackgroundToolTaskStatus.done => 'finished',
      BackgroundToolTaskStatus.error => 'failed',
      BackgroundToolTaskStatus.timedOut => 'timed out',
      BackgroundToolTaskStatus.cancelled => stoppedByAssistant
          ? 'cancelled by the assistant'
          : 'cancelled by the user',
      BackgroundToolTaskStatus.interrupted => 'interrupted by a restart',
      _ => status.storageName,
    };
    final buffer = StringBuffer()
      ..writeln('Background task ${record.taskId} $state.')
      ..writeln('Tool: ${record.toolName}');
    final output = result.displayText.trimRight();
    final command = task.arguments['command'];
    // The answer already names the command when it came from a card; a second
    // raw rendering would repeat it outside the answer's escaping.
    if (command is String &&
        command.trim().isNotEmpty &&
        !output.contains(command.trim())) {
      buffer.writeln('Command: ${_oneLineBounded(command)}');
    }
    final errorCode = result.errorCodeWire;
    if (errorCode != null) buffer.writeln('Error: $errorCode');
    if (output.isNotEmpty) {
      buffer
        ..writeln('Output:')
        ..write(output);
    }
    if (status == BackgroundToolTaskStatus.timedOut) {
      buffer.write(
        '\nIt may have had effects already; check them before running it '
        'again.',
      );
    }
    return buffer.toString();
  }

  /// Whether [result] is an interactive card's answer, by its typed
  /// identity: the card's own tool, or a permission refusal (a deny, a skip
  /// or an elapsed deadline all refuse through the same exception).
  static bool _isCardAnswer(
    BackgroundToolTaskRecord record,
    ToolExecutionResult result,
  ) =>
      InteractiveRequestAnswer.kindOf(record.toolName) !=
          InteractiveRequestKind.permission ||
      result.errorCode == ToolResultErrorCode.permissionDenied;

  /// The arguments a Client may show for this entry.
  ///
  /// The same projection the ordinary tool row uses, so the two rows agree,
  /// except for a secret request: that one carries names only.
  static Map<String, dynamic> _displayArguments(
    String toolName,
    Map<String, dynamic> arguments,
  ) {
    if (toolName == InteractiveRequestAnswer.secretRequestToolName) {
      return ToolArgumentDisplay.secretRequestNamesOnly(arguments);
    }
    return ToolArgumentDisplay.visible(toolName, arguments);
  }

  /// One bounded line: a long or multi-line command cannot flood or reshape
  /// the entry, and a character at the cut is never split.
  static String _oneLineBounded(String value) {
    final flat = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    return InteractiveRequestAnswer.boundedRequestText(flat, limit: 200);
  }

  /// The attribution of one delivered item: the live task's own when it
  /// knows more than the default, else the stored record's.
  WorkNotificationAttribution _itemAttribution(_Deliverable item) =>
      item.pending.task.attribution.isDefaultUser
      ? (item.record.attribution ?? item.pending.task.attribution)
      : item.pending.task.attribution;

  /// Asks for a covered close of one delivered item's scheduled run; the
  /// close table (open work, active turn, already closed) decides.
  void _coverScheduled(String sessionId, WorkNotificationAttribution attribution) {
    if (!attribution.isScheduled) return;
    _onScheduledRunClose?.call(
      sessionId: sessionId,
      scheduleId: attribution.scheduleId ?? '',
      runId: attribution.scheduleRunId ?? '',
      reason: ScheduledRunCloseReason.covered,
    );
  }
}

class _PendingResult {
  const _PendingResult(this.task, this.result, this.status, this.runtime, {
    this.stoppedByUser = false,
  });

  final BackgroundToolTask task;
  final ToolExecutionResult result;
  final BackgroundToolTaskStatus status;

  /// Whether the user stopped this task, known at the settlement from its
  /// cancellation scope. A record-only carrier (a restart) has no scope
  /// reason; the durable record's `cancel_reason` covers that path.
  final bool stoppedByUser;

  /// The call's whole run, handed over by the settlement; null for a
  /// record-only carrier whose live start is gone.
  final Duration? runtime;
}

class _Deliverable {
  const _Deliverable(this.record, this.pending);

  final BackgroundToolTaskRecord record;
  final _PendingResult pending;
}

class _WakeRequest {
  const _WakeRequest(this.wakeId, this.attribution, this.scheduledAttributions);

  /// Null when the round delivered idle entries but every one was a user
  /// stop: history is written, and only a waiting queue still drains.
  final String? wakeId;

  /// The origin of the work whose task this wake continues, so the wake
  /// turn decides notifications from the same value as the settlement.
  final WorkNotificationAttribution attribution;

  /// Scheduled runs this round delivered idle: if the wake is discarded or
  /// carries another run, these close covered by the turn that reads them.
  final List<WorkNotificationAttribution> scheduledAttributions;
}
