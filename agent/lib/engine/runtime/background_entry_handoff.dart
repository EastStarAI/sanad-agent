import '../../core/models/tool_execution_result.dart';
import '../../evolution/db/runtime/background_tool_task_repository.dart';
import 'background_tool_task.dart';

/// The second-entry owner.
///
/// The registry settles a moved task and tells this port; it never writes the
/// machine entry itself, so delivery stays one implementation in the runtime
/// layer where the per-session decision chain lives.
abstract interface class BackgroundEntryDelivery {
  /// [runtime] is the call's whole run, from its start to the settlement that
  /// produced this outcome; a record-only carrier (a restart) has none.
  void onTaskSettled(
    BackgroundToolTask task,
    ToolExecutionResult result,
    BackgroundToolTaskStatus status, {
    Duration? runtime,
  });
}

/// One terminal record still owed to storage after both write attempts failed.
///
/// It keeps the original status and fingerprint independently of the live task
/// and of busy ownership, so the next registry write, settle or shutdown can
/// persist it; at most one entry exists per task id.
class PendingTerminalWrite {
  const PendingTerminalWrite({
    required this.status,
    required this.processFingerprint,
    required this.task,
    required this.result,
    required this.runtime,
  });

  final BackgroundToolTaskStatus status;
  final Map<String, dynamic>? processFingerprint;

  /// The call's whole run at its settlement, kept with the outcome so a
  /// retried delivery reports the same duration instead of the retry time.
  final Duration runtime;

  /// The settled call, kept so a later successful flush can hand it to the
  /// second-entry owner instead of leaving the result for a restart.
  final BackgroundToolTask task;
  final ToolExecutionResult result;
}
