import 'package:logging/logging.dart';

import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_failure_reason.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_notice.dart';
import 'package:sanad_agent/core/provider_runtime/terminal_failure_record.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/failed_turn_commit_repository.dart';
import 'package:sanad_agent/engine/runtime/continuation_checkpoint_coordinator.dart';
import 'interrupted_tool_resolver.dart';

/// Reconciles one narrow legacy upgrade state: a work item left `blocked`
/// behind a positively identified terminal provider notice from the old
/// notice-gated recovery path.
///
/// The correspondence must be exact (same request, owner run/generation,
/// provider, and a known non-`unknown` reason), the checkpoint must not be an
/// in-flight provider request, and no unresolved/unpaired tools may exist.
/// Ambiguous and interactive checkpoints are deliberately left untouched.
class LegacyFailedTurnReconciler {
  static final Logger _logger = Logger('LegacyFailedTurnReconciler');

  const LegacyFailedTurnReconciler({
    InterruptedToolResolver toolResolver = const InterruptedToolResolver(),
  }) : _toolResolver = toolResolver;

  final InterruptedToolResolver _toolResolver;

  Future<bool> reconcileSession({
    required PersistedRuntimeStateRepository store,
    required String sessionId,
  }) async {
    final active = store.findActiveWorkItem(sessionId);
    if (active == null || active.state != SessionWorkState.blocked) {
      return false;
    }
    final notice = store.findNotice(sessionId);
    if (notice == null || !_matchesLegacyTerminalProvider(active, notice)) {
      return false;
    }
    final reason = _parseReason(notice.reason);
    if (reason == null || reason == RuntimeFailureReason.unknown) {
      return false;
    }
    final runId = notice.runId!.trim();
    final generation = _generationOf(active.continuationMetadata)!;
    final requestId = active.requestId!.trim();
    final history = store.findActiveMessages(sessionId);
    final hasRoot = history.any(
      (message) =>
          message.role == MessageRole.user &&
          MessageHistoryIdentity.requestIdOf(message) == requestId,
    );
    if (!hasRoot) return false;
    if (history.any(
      (message) =>
          message.metadata?[TerminalFailureRecord.displayKindKey] ==
              TerminalFailureRecord.failedTurnDisplayKind &&
          MessageHistoryIdentity.requestIdOf(message) == requestId,
    )) {
      return false;
    }

    final prepared = await _toolResolver.prepare(
      sessionId: sessionId,
      continuationMetadata: active.continuationMetadata,
      history: const [],
      durableHistory: history,
      runId: runId,
      generation: generation,
      includeUnpairedToolCalls: true,
      reason: 'turn_failed',
    );
    if (!prepared.isEmpty) return false;

    final created = DateTime.tryParse(notice.createdAt) ?? DateTime.now();
    final record = TerminalFailureRecord.fromFailure(
      sessionId: sessionId,
      requestId: requestId,
      runId: runId,
      workItemId: active.workItemId,
      providerInstanceId: active.providerInstanceId,
      providerDisplayName: notice.providerDisplayName,
      model: active.modelId,
      reason: reason,
      title: notice.title,
      message: notice.message,
      createdAt: created,
    );
    final result = FailedTurnCommitRepository(store).commit(
      sessionId: sessionId,
      workItemId: active.workItemId,
      runId: runId,
      generation: generation,
      record: record,
      allowLegacyBlockedOwner: true,
    );
    if (result.outcome != FailedTurnCommitOutcome.committed) {
      _logger.warning(
        'Could not reconcile legacy blocked provider turn for session '
        '$sessionId (${result.outcome.name}).',
      );
      return false;
    }
    final executionChange = result.executionChange;
    if (executionChange != null) {
      store.executionState.publishCommittedChange(executionChange);
    }
    return true;
  }

  bool _matchesLegacyTerminalProvider(
    SessionWorkItem active,
    PersistedRuntimeNotice notice,
  ) {
    final status = notice.status;
    if (status != RuntimeNoticeStatus.blocked.name &&
        status != RuntimeNoticeStatus.fatal.name) {
      return false;
    }
    final requestId = notice.requestId?.trim();
    if (requestId == null ||
        requestId.isEmpty ||
        active.requestId?.trim() != requestId) {
      return false;
    }
    final noticeRunId = notice.runId?.trim();
    if (noticeRunId == null ||
        noticeRunId.isEmpty ||
        active.continuationMetadata['owner_run_id']?.toString() != noticeRunId) {
      return false;
    }
    if (_generationOf(active.continuationMetadata) == null) return false;
    final providerId = notice.providerInstanceId?.trim();
    if (providerId == null ||
        providerId.isEmpty ||
        active.providerInstanceId?.trim() != providerId) {
      return false;
    }
    final checkpointKind = active.continuationMetadata['checkpoint_kind']
        ?.toString();
    if (checkpointKind ==
        ContinuationCheckpointCoordinator.checkpointKindModelRequestInFlight) {
      return false;
    }
    return true;
  }

  int? _generationOf(Map<String, dynamic> metadata) {
    final raw = metadata['owner_generation'];
    return raw is int ? raw : int.tryParse('$raw');
  }

  RuntimeFailureReason? _parseReason(String persisted) {
    final wire = TerminalFailureRecord.snakeCase(persisted);
    for (final reason in RuntimeFailureReason.values) {
      if (TerminalFailureRecord.snakeCase(reason.name) == wire) {
        return reason;
      }
    }
    return null;
  }
}
