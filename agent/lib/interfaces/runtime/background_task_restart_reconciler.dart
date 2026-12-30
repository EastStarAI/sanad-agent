import 'dart:async';

import 'package:logging/logging.dart';
import 'package:sanad_agent/capabilities/tools/system/process_tree_controller.dart';
import 'package:sanad_agent/capabilities/tools/tool_execution_outcome.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';

import 'background_result_delivery.dart';

/// Terminates a persisted process tree from its stored fingerprint.
typedef ProcessTreeTerminator =
    Future<ToolProcessCleanupReport> Function(ProcessFingerprint fingerprint);

/// Starts the machine continuation turn of an already delivered entry.
typedef BackgroundWakeStarter =
    Future<void> Function(
      String sessionId,
      String wakeId,
      WorkNotificationAttribution attribution,
    );

/// Settles the durable background records left by a daemon that exited.
///
/// The registry is empty on start, so the `background_tool_tasks` rows are the
/// only truth about calls that outlived their turn. Nothing is ever adopted or
/// reattached: a still-running command is terminated from its stored
/// fingerprint (the fingerprint's start identity refuses a reused PID), and
/// every record ends in a state that says what happened.
///
/// Two phases, because session recovery runs between them:
/// - [settleAfterRestart] decides and writes each record's terminal state
///   before startup recovery inspects the work items.
/// - [deliverSettled] hands the recovered outcomes to
///   [BackgroundResultDeliveryService] after recovery, so an entry never races
///   the turn being restored. It never waits for a delivery round or a model
///   turn: startup must not depend on a provider.
class BackgroundTaskRestartReconciler {
  static final Logger _logger = Logger('BackgroundTaskRestartReconciler');

  final BackgroundToolTaskRepository Function() _repository;
  final BackgroundResultDeliveryService _delivery;
  final ProcessTreeTerminator _terminate;
  final SessionWorkItem? Function(String sessionId) _activeWorkItemFor;
  final Future<List<SuspendedCheckpoint>> Function() _listSuspendedCheckpoints;
  final List<Message> Function(String sessionId) _historyFor;
  final BackgroundWakeStarter _startWake;
  final bool Function(String sessionId) _isSessionBusy;
  final bool Function(String sessionId) _hasQueuedEvents;
  final void Function({
    required String sessionId,
    required String scheduleId,
    required String runId,
    required ScheduledRunCloseReason reason,
    String? activeTurnRunId,
  })?
  _onScheduledRunClose;

  final List<_SettledRecord> _settled = [];
  final List<BackgroundToolTaskRecord> _wakeNeeded = [];
  final Map<String, List<Message>> _history = {};
  Future<List<SuspendedCheckpoint>>? _checkpoints;

  BackgroundTaskRestartReconciler({
    required BackgroundToolTaskRepository Function() repository,
    required BackgroundResultDeliveryService delivery,
    required SessionWorkItem? Function(String sessionId) activeWorkItemFor,
    required Future<List<SuspendedCheckpoint>> Function()
    listSuspendedCheckpoints,
    required List<Message> Function(String sessionId) historyFor,
    required BackgroundWakeStarter startWake,
    required bool Function(String sessionId) isSessionBusy,
    required bool Function(String sessionId) hasQueuedEvents,
    void Function({
      required String sessionId,
      required String scheduleId,
      required String runId,
      required ScheduledRunCloseReason reason,
      String? activeTurnRunId,
    })?
    onScheduledRunClose,
    ProcessTreeTerminator terminate = ProcessTreeController.terminatePersisted,
  }) : _onScheduledRunClose = onScheduledRunClose,
       _repository = repository,
       _delivery = delivery,
       _activeWorkItemFor = activeWorkItemFor,
       _listSuspendedCheckpoints = listSuspendedCheckpoints,
       _historyFor = historyFor,
       _startWake = startWake,
       _isSessionBusy = isSessionBusy,
       _hasQueuedEvents = hasQueuedEvents,
       _terminate = terminate;

  /// Settles every unsettled durable record.
  ///
  /// Idempotent: a record that is already terminal is skipped, an entry that is
  /// already in history is only marked delivered (never rewritten), and a
  /// second start terminates nothing and appends nothing.
  Future<void> settleAfterRestart() async {
    final repository = _repository();
    for (final record in repository.findUnsettledTasks()) {
      try {
        // The second entry already reached history before the crash: the real
        // row is the outcome, so keep it and close the record. The delivery
        // owner would rewrite it with a synthetic text because it rewrites an
        // existing message id whose payload differs.
        final existingEntryId = _existingMachineEntryId(record);
        if (existingEntryId != null && record.status.isTerminal) {
          if (record.resultMessageId == null) {
            repository.transition(
              taskId: record.taskId,
              to: BackgroundToolTaskStatus.delivered,
              resultMessageId: existingEntryId,
            );
            // A user stop's entry was written but never woke the Agent on
            // purpose; a restart must not wake it either.
            if (!_wasProcessed(record) && !record.stoppedByUser) {
              _wakeNeeded.add(record);
            }
          }
          // Crash between the entry append and the covered close (or a
          // user stop that never woke): no wake will carry this run, so
          // close it covered now instead of leaving it running forever.
          // The close table itself ignores already-closed runs and runs
          // whose other work is still open.
          if (record.stoppedByUser) _closeCovered(record);
          continue;
        }
        if (record.status.isTerminal) {
          // A crash between the terminal write and the delivered update leaves
          // exactly one entry owed. `resultMessageId` is the durable proof that
          // it was written, so a record that has one is never queued again; the
          // rest are retried under their deterministic message id, which makes
          // an append that did happen idempotent instead of duplicated.
          if (record.resultMessageId == null) {
            _settled.add(_SettledRecord(record: record));
          }
          continue;
        }
        // An outcome already in history (an answered card, a completed replay,
        // an earlier interruption) is the call's one result. A record left over
        // from it owes nothing and must never add a second entry, even if a
        // stale checkpoint (such as decision_ready) was not deleted yet.
        if (_outcomeAlreadyInHistory(record)) {
          repository.deleteTask(record.taskId);
          _logger.info(
            'Removed background task ${record.taskId}: tool call '
            '${record.toolCallId} already has its outcome in history.',
          );
          continue;
        }
        // A card that survived the restart keeps its record: the suspended
        // checkpoint owns the wait (and the record still carries its deadline).
        if (await _preservesInteractiveWait(record)) {
          if (record.status == BackgroundToolTaskStatus.running) {
            repository.transition(
              taskId: record.taskId,
              to: BackgroundToolTaskStatus.awaitingUser,
            );
          }
          _logger.info(
            'Kept background task ${record.taskId} awaiting the user: its card '
            'is preserved across the restart.',
          );
          continue;
        }
        // Work still executing in a restored work item is owned by that
        // recovery path: it replays a replay-safe call or terminalizes an
        // interrupted one. Delivering here would give one call two outcomes.
        if (_isOwnedBySessionRecovery(record)) {
          repository.deleteTask(record.taskId);
          _logger.info(
            'Removed background task ${record.taskId}: session recovery owns '
            'tool call ${record.toolCallId}, so no second entry is delivered.',
          );
          continue;
        }
        final fingerprint = ProcessFingerprint.tryParse(
          record.processFingerprint,
        );
        String? cleanupOutcome;
        String? cleanupDiagnostics;
        if (fingerprint != null) {
          try {
            final report = await _terminate(fingerprint);
            cleanupOutcome = report.outcome.name;
            cleanupDiagnostics = report.diagnostics;
          } catch (error) {
            cleanupOutcome = 'terminationFailed';
            _logger.warning(
              'Restart cleanup check failed for background task '
              '${record.taskId} (pid ${fingerprint.pid}): $error',
            );
          }
          if (cleanupDiagnostics == 'already_exited_after_restart') {
            _logger.info(
              'Restart check did not detect a running process for background '
              'task ${record.taskId} (pid ${fingerprint.pid}) before cleanup.',
            );
          } else if (cleanupOutcome == 'exited' ||
              cleanupOutcome == 'escalated') {
            _logger.info(
              'Restart check did not detect a running process for background '
              'task ${record.taskId} (pid ${fingerprint.pid}) after cleanup.',
            );
          } else {
            _logger.warning(
              'Process of background task ${record.taskId} '
              '(pid ${fingerprint.pid}) could not be confirmed as stopped: '
              '$cleanupOutcome.',
            );
          }
        }
        final settled = repository.transition(
          taskId: record.taskId,
          to: BackgroundToolTaskStatus.interrupted,
        );
        if (settled != null) {
          _settled.add(
            _SettledRecord(
              record: settled,
              cleanupOutcome: cleanupOutcome,
              cleanupDiagnostics: cleanupDiagnostics,
            ),
          );
        }
      } catch (error) {
        // A failing record must never block startup or the other records.
        _logger.warning(
          'Skipped background task ${record.taskId} during restart '
          'reconciliation: $error',
        );
      }
    }
  }

  /// Hands settled records to the one second-entry owner and wakes a session
  /// whose existing entry was never processed.
  ///
  /// Neither the delivery round nor the wake is awaited: a wake is a model
  /// turn, and startup must finish while a provider is slow or unavailable.
  /// Errors are caught and logged here; a record's terminal state is what makes
  /// a later retry safe.
  Future<void> deliverSettled() async {
    final sessions = <String>{};
    for (final settled in _settled) {
      try {
        _delivery.onTaskSettled(
          _carrier(settled.record),
          _recoveredResult(settled),
          settled.record.status,
        );
        sessions.add(settled.record.sessionId);
      } catch (error) {
        _logger.warning(
          'Could not hand background task ${settled.record.taskId} to '
          'delivery: $error',
        );
      }
    }
    _settled.clear();
    for (final sessionId in sessions) {
      unawaited(_triggerDelivery(sessionId));
    }
    final wake = _wakeNeeded.toList(growable: false);
    _wakeNeeded.clear();
    for (final record in wake) {
      unawaited(_wakeIfIdle(record));
    }
  }

  Future<void> _triggerDelivery(String sessionId) async {
    try {
      await _delivery.retry(sessionId);
    } catch (error) {
      _logger.warning(
        'Background result delivery for session $sessionId did not finish: '
        '$error',
      );
    }
  }

  /// Asks for a covered close of a restored scheduled task's run; the
  /// close table decides (open work, active turn, already closed).
  void _closeCovered(BackgroundToolTaskRecord record) {
    final attribution = record.attribution;
    if (attribution == null || !attribution.isScheduled) return;
    _onScheduledRunClose?.call(
      sessionId: record.sessionId,
      scheduleId: attribution.scheduleId ?? '',
      runId: attribution.scheduleRunId ?? '',
      reason: ScheduledRunCloseReason.covered,
    );
  }

  Future<void> _wakeIfIdle(BackgroundToolTaskRecord record) async {
    try {
      if (_isSessionBusy(record.sessionId) ||
          _hasQueuedEvents(record.sessionId)) {
        // Another turn will read this entry instead of a wake carrying the
        // run: ask for a covered close; the table defers to that turn's
        // end when it carries this run.
        _closeCovered(record);
        return;
      }
      await _startWake(
        record.sessionId,
        'background-wake:${record.taskId}',
        // The stored origin decides: known attribution (e.g. the exact
        // scheduled run) rides the wake so its end still decides exactly
        // once; a task restored without attribution stays silent.
        record.attribution ?? WorkNotificationAttribution.user.silenced(),
      );
    } catch (error) {
      _logger.warning(
        'Could not wake session ${record.sessionId} for background task '
        '${record.taskId}: $error',
      );
    }
  }

  /// The message id of this task's second entry when history already has it.
  String? _existingMachineEntryId(BackgroundToolTaskRecord record) {
    final id = 'background:${record.taskId}';
    final history = _history[record.sessionId] ??= _historyFor(
      record.sessionId,
    );
    return history.any((message) => message.metadata?['message_id'] == id)
        ? id
        : null;
  }

  /// Whether the model already saw the existing entry: a later assistant
  /// message means a request was built after the append.
  bool _wasProcessed(BackgroundToolTaskRecord record) {
    final id = 'background:${record.taskId}';
    final history = _history[record.sessionId] ?? const <Message>[];
    final index = history.indexWhere(
      (message) => message.metadata?['message_id'] == id,
    );
    if (index == -1) return false;
    return history
        .skip(index + 1)
        .any((message) => message.role == MessageRole.assistant);
  }

  /// Mirrors the startup preservation rule: every executing tool of the work
  /// item is owned by a suspended user-input checkpoint that never started its
  /// side effect.
  Future<bool> _preservesInteractiveWait(
    BackgroundToolTaskRecord record,
  ) async {
    final checkpoints = await (_checkpoints ??= _listSuspendedCheckpoints());
    return checkpoints.any(
      (checkpoint) =>
          checkpoint.sessionId == record.sessionId &&
          checkpoint.toolCallId == record.toolCallId &&
          checkpoint.status != 'executing_tool',
    );
  }

  /// Whether history holds this call's outcome: either its own second entry
  /// (the machine row) or a tool result that is not the first entry (the move
  /// notice always names its own task id).
  bool _outcomeAlreadyInHistory(BackgroundToolTaskRecord record) {
    if (_existingMachineEntryId(record) != null) return true;
    final history = _history[record.sessionId] ??= _historyFor(
      record.sessionId,
    );
    final firstEntryMarker =
        'Still running in the background as task ${record.taskId}.';
    return history.any((message) {
      if (message.role != MessageRole.tool ||
          message.toolCallId != record.toolCallId) {
        return false;
      }
      final background = message.metadata?['background'];
      if (background is Map) {
        return background['task_id'] == record.taskId &&
            BackgroundToolTaskStatus.values.any(
              (status) =>
                  status.isTerminal && status.storageName == background['state'],
            );
      }
      // Older result rows lack the block; only those need the text heuristic.
      return !(message.content ?? '').contains(firstEntryMarker);
    });
  }

  bool _isOwnedBySessionRecovery(BackgroundToolTaskRecord record) {
    final item = _activeWorkItemFor(record.sessionId);
    if (item == null) return false;
    final executing = List<String>.from(
      item.continuationMetadata['currently_executing_tools'] as List? ??
          const [],
    );
    return executing.contains(record.toolCallId);
  }

  /// The live-task shape the delivery owner reads: identity and arguments.
  /// Nothing here owns a process or a cancellation; the task is already dead.
  BackgroundToolTask _carrier(BackgroundToolTaskRecord record) {
    // Replay carrier: the stored attribution when the record knows the
    // origin, otherwise silenced so a restart never re-announces what it
    // cannot attribute. The durable cancel reason rides along so a user
    // stop recovered here is still a stop, never a fresh completed task.
    final attribution =
        record.attribution ?? WorkNotificationAttribution.user.silenced();
    return BackgroundToolTask(
      taskId: record.taskId,
      sessionId: record.sessionId,
      toolCallId: record.toolCallId,
      toolName: record.toolName,
      runId: record.runId,
      generation: record.generation,
      cancellationScope: RunCancellationScope(
        sessionId: record.sessionId,
        runId: record.runId,
        workItemId: null,
        generation: record.generation,
        attribution: attribution,
        restoredReason: RunCancellationReason.values
            .where((reason) => reason.name == record.cancelReason)
            .firstOrNull,
      ),
      attribution: attribution,
      startedAt: record.createdAt,
      arguments: _argumentsFor(record),
    );
  }

  /// The call's input arguments from the durable conversation, so the entry
  /// keeps its command line. The record stores no arguments of its own.
  Map<String, dynamic> _argumentsFor(BackgroundToolTaskRecord record) {
    final history = _history[record.sessionId] ??= _historyFor(
      record.sessionId,
    );
    for (final message in history.reversed) {
      final calls = message.toolCalls;
      if (message.role != MessageRole.assistant || calls == null) continue;
      for (final call in calls) {
        if (call.id == record.toolCallId) return call.arguments;
      }
    }
    return const {};
  }

  /// The entry's output line: the real output died with the process, so the
  /// entry states only what the durable record and the cleanup prove.
  ToolExecutionResult _recoveredResult(_SettledRecord settled) {
    final record = settled.record;
    if (record.status != BackgroundToolTaskStatus.interrupted) {
      return ToolExecutionResult.text(
        'The daemon restarted before this result was delivered.',
      );
    }
    final cleanup = settled.cleanupOutcome;
    final outcome = switch (cleanup) {
      'exited'
          when settled.cleanupDiagnostics == 'already_exited_after_restart' =>
        'The restart check did not detect a running process before cleanup.',
      'exited' || 'escalated' =>
        'The restart check did not detect a running process after cleanup.',
      null => 'It had no process fingerprint to terminate.',
      _ =>
        'Its process could not be confirmed as stopped (cleanup: '
            '$cleanup).',
    };
    return ToolExecutionResult.text(
      'The daemon restarted before or during execution. $outcome Its output '
      'was not preserved.',
      isError: true,
    );
  }
}

/// One settled record with the cleanup outcome that settled it.
class _SettledRecord {
  const _SettledRecord({
    required this.record,
    this.cleanupOutcome,
    this.cleanupDiagnostics,
  });

  final BackgroundToolTaskRecord record;
  final String? cleanupOutcome;
  final String? cleanupDiagnostics;
}
