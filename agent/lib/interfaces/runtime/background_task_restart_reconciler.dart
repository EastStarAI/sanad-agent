import 'dart:async';

import 'package:logging/logging.dart';
import 'package:sanad_agent/capabilities/tools/system/process_tree_controller.dart';
import 'package:sanad_agent/capabilities/tools/tool_execution_outcome.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';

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

  final List<BackgroundToolTaskRecord> _settled = [];

  BackgroundTaskRestartReconciler({
    required BackgroundToolTaskRepository Function() repository,
    required BackgroundResultDeliveryService delivery,
    ProcessTreeTerminator terminate = ProcessTreeController.terminatePersisted,
  }) : _repository = repository,
       _delivery = delivery,
       _terminate = terminate;

  /// Settles every unsettled durable record.
  ///
  /// Idempotent: a record that is already terminal is skipped, and a settled
  /// entry is only ever delivered under its deterministic message id.
  Future<void> settleAfterRestart() async {
    final repository = _repository();
    for (final record in repository.findUnsettledTasks()) {
      if (record.status.isTerminal) continue;
      final fingerprint = ProcessFingerprint.tryParse(
        record.processFingerprint,
      );
      String? cleanupOutcome;
      if (fingerprint != null) {
        final report = await _terminate(fingerprint);
        cleanupOutcome = report.outcome.name;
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
    }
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
      _delivery.onTaskSettled(
        _carrier(record),
        _recoveredResult(record),
        record.status,
      );
      sessions.add(record.sessionId);
    }
    _settled.clear();
    for (final sessionId in sessions) {
      await _delivery.retry(sessionId);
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
      );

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
