import 'dart:async';

import '../../core/models/tool_call.dart';
import '../../core/models/tool_execution_result.dart';
import 'continuation_checkpoint_coordinator.dart';

/// Outcome of one tool start gated by [ToolStartFreeze].
enum ToolStartAdmission {
  /// The tool may start now.
  proceed,

  /// The run was stopped; the tool must not start and nothing is persisted.
  cancelled,

  /// A controlled restart is proceeding: the tool never started and the model
  /// is told plainly that it did not run.
  notRun,
}

/// Gates every tool start of one run while a controlled restart drains.
///
/// A held start is never reported as an interrupted command: when the restart
/// proceeds it becomes a durable "did not run" result on the normal tool-result
/// checkpoint, and when the restart is cancelled it starts. Tool batches in
/// flight are counted here so a restart can wait, bounded, for the results of
/// the starts it released to reach their checkpoint before the daemon exits.
class ToolStartFreeze {
  /// Plain result the model receives for a call the freeze kept from starting.
  static const String notRunMessage =
      'Error: This tool call did not run. The daemon restarted while it waited '
      'for the restart freeze to end, so the tool was never started and no '
      'result exists. Call it again if it is still needed.';

  bool _frozen = false;
  bool _notRunLatched = false;
  bool _cancelled = false;
  final List<Completer<ToolStartAdmission>> _held = [];
  int _activeBatches = 0;
  final Set<Completer<void>> _settledWaiters = {};

  /// Holds every new tool start until [release] resolves the holds.
  void freeze() {
    _frozen = true;
    _notRunLatched = false;
  }

  /// Refuses every tool start of a stopped run, now and afterwards.
  void cancel() {
    _cancelled = true;
    _release(ToolStartAdmission.cancelled);
  }

  /// Reopens starts after a stop was cleared for a new run.
  void reset() {
    _cancelled = false;
    _frozen = false;
    _notRunLatched = false;
  }

  /// Admits a start synchronously, or returns null while the freeze holds it.
  ToolStartAdmission? tryAdmit() {
    if (_cancelled) return ToolStartAdmission.cancelled;
    if (_notRunLatched) return ToolStartAdmission.notRun;
    if (_frozen) return null;
    return ToolStartAdmission.proceed;
  }

  /// Admits one tool start, waiting while the freeze holds it.
  Future<ToolStartAdmission> admit() {
    final immediate = tryAdmit();
    if (immediate != null) return Future<ToolStartAdmission>.value(immediate);
    final held = Completer<ToolStartAdmission>();
    _held.add(held);
    return held.future;
  }

  /// Resolves every held start with [admission] and records what that means
  /// for the starts that come later.
  ///
  /// [ToolStartAdmission.notRun] keeps the freeze closed for the rest of the
  /// process, so no later event can start a tool once the restart is committed.
  void release(ToolStartAdmission admission) => _release(admission);

  void _release(ToolStartAdmission admission) {
    switch (admission) {
      case ToolStartAdmission.proceed:
        _frozen = false;
        _notRunLatched = false;
      case ToolStartAdmission.notRun:
        _frozen = true;
        _notRunLatched = true;
      case ToolStartAdmission.cancelled:
        break;
    }
    if (_held.isEmpty) return;
    final held = List<Completer<ToolStartAdmission>>.of(_held);
    _held.clear();
    for (final pending in held) {
      if (!pending.isCompleted) pending.complete(admission);
    }
  }

  /// Counts one tool batch in flight; its end completes [waitForBatchesSettled].
  void batchStarted() => _activeBatches += 1;

  void batchEnded() {
    if (_activeBatches > 0) _activeBatches -= 1;
    if (_activeBatches != 0) return;
    final waiters = List<Completer<void>>.of(_settledWaiters);
    _settledWaiters.clear();
    for (final waiter in waiters) {
      if (!waiter.isCompleted) waiter.complete();
    }
  }

  /// Completes when every tool batch in flight committed its results and
  /// checkpoint, including the "did not run" results of released holds.
  Future<void> waitForBatchesSettled() {
    if (_activeBatches == 0) return Future<void>.value();
    final waiter = Completer<void>();
    _settledWaiters.add(waiter);
    return waiter.future;
  }

  /// Shapes the result, durable output, and timing a held tool call reports to
  /// the model through the ordinary tool-result checkpoint.
  static ({
    Map<String, String> results,
    Map<String, ToolExecutionResult> typed,
    Map<String, Map<String, dynamic>> outputs,
  })
  notRunRecords({
    required Iterable<ToolCall> calls,
    required ContinuationCheckpointCoordinator checkpointCoordinator,
  }) {
    final results = <String, String>{};
    final typed = <String, ToolExecutionResult>{};
    final outputs = <String, Map<String, dynamic>>{};
    for (final call in calls) {
      final result = ToolExecutionResult.text(
        notRunMessage,
        isError: true,
        errorCode: ToolResultErrorCode.executionFailed,
      );
      results[call.id] = result.displayText;
      typed[call.id] = result;
      outputs[call.id] = checkpointCoordinator.toolOutputRecord(
        call,
        result.displayText,
        isError: true,
        sentToProvider: false,
      );
    }
    return (results: results, typed: typed, outputs: outputs);
  }
}
