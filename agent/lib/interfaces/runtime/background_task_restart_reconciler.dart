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
///   the turn being restored.
class BackgroundTaskRestartReconciler {
  static final Logger _logger = Logger('BackgroundTaskRestartReconciler');

  final BackgroundToolTaskRepository Function() _repository;
  final BackgroundResultDeliveryService _delivery;
  final ProcessTreeTerminator _terminate;
  final SessionWorkItem? Function(String sessionId) _activeWorkItemFor;
  final Future<List<SuspendedCheckpoint>> Function() _listSuspendedCheckpoints;
  final List<Message> Function(String sessionId) _historyFor;

  final List<BackgroundToolTaskRecord> _settled = [];
  final Map<String, List<Message>> _history = {};
  Future<List<SuspendedCheckpoint>>? _checkpoints;

  BackgroundTaskRestartReconciler({
    required BackgroundToolTaskRepository Function() repository,
    required BackgroundResultDeliveryService delivery,
    required SessionWorkItem? Function(String sessionId) activeWorkItemFor,
    required Future<List<SuspendedCheckpoint>> Function()
    listSuspendedCheckpoints,
    required List<Message> Function(String sessionId) historyFor,
    ProcessTreeTerminator terminate = ProcessTreeController.terminatePersisted,
  }) : _repository = repository,
       _delivery = delivery,
       _activeWorkItemFor = activeWorkItemFor,
       _listSuspendedCheckpoints = listSuspendedCheckpoints,
       _historyFor = historyFor,
       _terminate = terminate;

  /// Settles every unsettled durable record.
  ///
  /// Idempotent: a record that is already terminal is skipped, and a settled
  /// entry is only ever delivered under its deterministic message id.
  Future<void> settleAfterRestart() async {
    final repository = _repository();
    for (final record in repository.findUnsettledTasks()) {
      try {
        if (record.status.isTerminal) {
          // A crash between the terminal write and the delivered update leaves
          // exactly one entry owed. `resultMessageId` is the durable proof that
          // it was written, so a record that has one is never queued again; the
          // rest are retried under their deterministic message id, which makes
          // an append that did happen idempotent instead of duplicated.
          if (record.resultMessageId == null) _settled.add(record);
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
        // An outcome already in history (an answered card, a completed replay,
        // an earlier interruption) is the call's one result. A record left over
        // from it owes nothing and must never add a second entry.
        if (_outcomeAlreadyInHistory(record)) {
          repository.deleteTask(record.taskId);
          _logger.info(
            'Removed background task ${record.taskId}: tool call '
            '${record.toolCallId} already has its outcome in history.',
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
        if (fingerprint != null) {
          try {
            final report = await _terminate(fingerprint);
            cleanupOutcome = report.outcome.name;
          } catch (error) {
            cleanupOutcome = 'terminationFailed';
            _logger.warning(
              'Could not terminate the persisted process tree of background '
              'task ${record.taskId} (pid ${fingerprint.pid}): $error',
            );
          }
          _logger.info(
            'Terminated the persisted process tree of background task '
            '${record.taskId} (pid ${fingerprint.pid}): $cleanupOutcome.',
          );
        }
        final settled = repository.transition(
          taskId: record.taskId,
          to: BackgroundToolTaskStatus.interrupted,
        );
        if (settled != null) _settled.add(settled);
      } catch (error) {
        // A failing record must never block startup or the other records.
        _logger.warning(
          'Skipped background task ${record.taskId} during restart '
          'reconciliation: $error',
        );
      }
    }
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

  /// Whether history holds a tool result for the call that is not the first
  /// entry (the move notice always names its own task id).
  bool _outcomeAlreadyInHistory(BackgroundToolTaskRecord record) {
    final history = _history[record.sessionId] ??= _historyFor(
      record.sessionId,
    );
    final firstEntryMarker =
        'Still running in the background as task ${record.taskId}.';
    return history.any(
      (message) =>
          message.role == MessageRole.tool &&
          message.toolCallId == record.toolCallId &&
          !(message.content ?? '').contains(firstEntryMarker),
    );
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

  /// Delivers every settled record through the one second-entry owner.
  ///
  /// It hands the owner the same settle a live task would produce: the durable
  /// record's identity, its tool arguments and the recovered outcome. The
  /// append and the wake stay the owner's; a delivery that waits for a safe
  /// point is not waited on here, because the record's terminal state is what
  /// makes a later retry safe.
  Future<void> deliverSettled() async {
    final sessions = <String>{};
    for (final record in _settled) {
      try {
        _delivery.onTaskSettled(
          _carrier(record),
          _recoveredResult(record),
          record.status,
        );
        sessions.add(record.sessionId);
      } catch (error) {
        _logger.warning(
          'Could not hand background task ${record.taskId} to delivery: $error',
        );
      }
    }
    _settled.clear();
    for (final sessionId in sessions) {
      try {
        await _delivery.retry(sessionId);
      } catch (error) {
        _logger.warning(
          'Background result delivery for session $sessionId did not finish: '
          '$error',
        );
      }
    }
  }

  /// The live-task shape the delivery owner reads: identity and arguments.
  /// Nothing here owns a process or a cancellation; the task is already dead.
  BackgroundToolTask _carrier(BackgroundToolTaskRecord record) =>
      BackgroundToolTask(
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
        ),
        startedAt: record.createdAt,
        arguments: _argumentsFor(record),
      );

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
  /// entry states only what the durable record proves.
  ToolExecutionResult _recoveredResult(BackgroundToolTaskRecord record) {
    if (record.status == BackgroundToolTaskStatus.interrupted) {
      return ToolExecutionResult.text(
        'The daemon restarted while this task ran. Its process tree was '
        'terminated and its output was not preserved.',
        isError: true,
      );
    }
    return ToolExecutionResult.text(
      'The daemon restarted before this result was delivered.',
    );
  }
}
