import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';

/// Owns the answer of a preserved card whose call moved to the background.
///
/// A moved call is no longer executed by a work item, so the durable
/// `background_tool_tasks` row authorizes the resume
/// (`SuspendedResumeService.resumeBackgroundDecision`) instead. Once the
/// resumed call wrote its real outcome into the conversation, the record owes
/// nothing and is superseded, exactly as startup reconciliation supersedes a
/// record whose outcome is already in history.
class BackgroundCardAnswerCoordinator {
  BackgroundCardAnswerCoordinator({
    BackgroundToolTaskRepository Function()? repository,
  }) : _repository = repository;

  final BackgroundToolTaskRepository Function()? _repository;

  BackgroundToolTaskRepository? get _records {
    final provided = _repository;
    if (provided != null) return provided();
    if (!getIt.isRegistered<PersistedRuntimeStateRepository>()) return null;
    return getIt<PersistedRuntimeStateRepository>().backgroundTasks;
  }

  /// The unfinished background record that owns [toolCallId], if any.
  ///
  /// Only a non-terminal record authorizes an answer: an ended task can no
  /// longer be answered, so its card keeps the ordinary route.
  BackgroundToolTaskRecord? recordFor({
    required String sessionId,
    required String toolCallId,
  }) {
    final records = _records;
    if (records == null) return null;
    for (final record in records.findTasksForSession(sessionId)) {
      if (record.toolCallId == toolCallId && !record.status.isTerminal) {
        return record;
      }
    }
    return null;
  }

  /// Supersedes the record of a card that was answered.
  ///
  /// The resumed call already appended its real tool row, so the record owes
  /// nothing: it is removed exactly as startup reconciliation removes one. It
  /// is deliberately not marked terminal instead - a terminal record without
  /// the deterministic machine entry would be handed a synthetic second entry
  /// at the next startup.
  void settleAnswered(BackgroundToolTaskRecord record) {
    _records?.deleteTask(record.taskId);
  }
}
