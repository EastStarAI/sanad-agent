import '../../core/di.dart';
import '../../core/secrets_redactor.dart';
import '../../core/models/message.dart';
import '../../core/models/tool_call.dart';
import '../../core/models/tool_execution_result.dart';
import '../../evolution/db/persisted_runtime_state_repository.dart';
import 'deferred_tool_result.dart';
import 'tool_terminal_record.dart';

/// Builds, persists, and restores per-turn continuation checkpoints so a
/// daemon crash mid-tool-batch can be safely resumed without replaying
/// non-idempotent side effects or corrupting history.
///
/// **Ownership boundaries (Gate C refactor):**
/// - The coordinator owns the *schema* and *write/read* logic for checkpoint
///   metadata stored on the active `SessionWorkItem`. It is the single writer
///   to `continuation_metadata` checkpoint fields.
/// - It does **not** own `history` or `_currentTurnStartIndex`. Those live on
///   `AgentRunner`. The runner passes the current values in via the
///   [CheckpointContext] record and receives restored values via [ResumeResult].
/// - No independent source of truth is created: the coordinator reads the
///   active work item from `PersistedRuntimeStateRepository` (the existing
///   persistence owner) and writes back to the same item.
///
/// All public methods are no-ops when no `PersistedRuntimeStateRepository` is
/// registered in DI (e.g. isolated unit tests that don't test durability).
class ContinuationCheckpointCoordinator {
  static const String checkpointKindModelRequestInFlight =
      'model_request_in_flight';
  static const String checkpointKindInitialModelRequest =
      'initial_model_request';
  static const String checkpointKindAfterToolResult = 'after_tool_result';
  static const String _completedToolResultsV2 = 'completed_tool_results_v2';
  static const String corruptToolResultMarker =
      '[Tool result unavailable: stored rich result is corrupt.]';
  static const String automaticUnknownToolRecoveryKey =
      'auto_recover_interrupted_tools_as_unknown';

  /// Allowed checkpoint kinds for safe resume (Gate D.1).
  static const Set<String> _allowedKinds = {
    checkpointKindInitialModelRequest,
    checkpointKindAfterToolResult,
  };

  /// Returns metadata that atomically reclaims a provider request explicitly
  /// interrupted by a forced restart. The caller must persist this metadata in
  /// the same transition that claims the blocked work item for resume.
  ///
  /// A null result means the interruption does not contain enough evidence to
  /// identify the checkpoint that safely preceded the provider request.
  static Map<String, dynamic>? metadataForInterruptedProviderRetry(
    Map<String, dynamic> metadata, {
    bool requireExplicitRestartMarker = true,
  }) {
    if (metadata['checkpoint_kind'] != checkpointKindModelRequestInFlight ||
        (requireExplicitRestartMarker &&
            metadata['restart_interrupted_provider_request'] != true) ||
        List<Object?>.from(
          metadata['currently_executing_tools'] as List? ?? const [],
        ).isNotEmpty) {
      return null;
    }
    final previousKind = metadata['checkpoint_before_model_request']
        ?.toString();
    if (!_allowedKinds.contains(previousKind)) return null;

    return Map<String, dynamic>.from(metadata)
      ..['checkpoint_kind'] = previousKind
      ..remove('checkpoint_before_model_request')
      ..remove('restart_interrupted_provider_request');
  }

  final String sessionId;

  /// Secrets redactor applied to every tool-output record persisted in the
  /// checkpoint so replay/diagnostics never leak credentials.
  final SecretsRedactor _secretsRedactor;

  ContinuationCheckpointCoordinator({
    required this.sessionId,
    SecretsRedactor? secretsRedactor,
  }) : _secretsRedactor = secretsRedactor ?? const SecretsRedactor();

  /// Lazily resolves the repository, returning null when unregistered so
  /// isolated tests (and non-durable runs) silently skip checkpointing.
  PersistedRuntimeStateRepository? get _repo =>
      getIt.isRegistered<PersistedRuntimeStateRepository>()
      ? getIt<PersistedRuntimeStateRepository>()
      : null;

  /// Saves (or merges) checkpoint metadata onto the active work item.
  ///
  /// Passing [ctx] keeps the coordinator free of history ownership: the
  /// runner supplies the live `historyLength`-independent values it needs
  /// persisted (turn start index, model-step id).
  void saveCheckpoint({
    required CheckpointContext ctx,
    List<String>? currentlyExecutingToolCallIds,
    Map<String, String>? additionalToolResults,
    Map<String, ToolExecutionResult>? additionalToolResultsV2,
    Map<String, Map<String, dynamic>>? additionalToolOutputs,
    Map<String, Map<String, dynamic>>? additionalDeferredToolResults,
    Iterable<String>? removeDeferredToolCallIds,
    Iterable<String>? removeRestartTerminalizedToolCallIds,
    Iterable<String>? removeCompletedToolCallIds,
    Iterable<String>? backgroundMoveBlockedToolCallIds,
    Map<String, bool>? toolReplaySafety,
    String? checkpointKind,
    int? resumeHistoryLength,
  }) {
    final repo = _repo;
    if (repo == null) return;

    final activeItem = repo.findActiveWorkItem(sessionId);
    if (activeItem == null) return;

    final meta = Map<String, dynamic>.from(activeItem.continuationMetadata);

    meta['currentTurnStartIndex'] = ctx.currentTurnStartIndex;
    if (ctx.currentModelStepId != null) {
      meta['model_step_id'] = ctx.currentModelStepId;
    }
    if (checkpointKind != null) {
      if (checkpointKind == checkpointKindModelRequestInFlight &&
          meta['checkpoint_kind'] != checkpointKindModelRequestInFlight) {
        meta['checkpoint_before_model_request'] = meta['checkpoint_kind'];
      } else if (checkpointKind != checkpointKindModelRequestInFlight) {
        meta.remove('checkpoint_before_model_request');
      }
      meta['checkpoint_kind'] = checkpointKind;
    }
    if (resumeHistoryLength != null) {
      meta['resume_history_length'] = resumeHistoryLength;
    }

    final results = Map<String, dynamic>.from(
      meta['completed_tool_results'] as Map? ?? const {},
    );
    if (removeCompletedToolCallIds != null) {
      for (final toolCallId in removeCompletedToolCallIds) {
        results.remove(toolCallId);
      }
    }
    if (additionalToolResults != null) {
      results.addAll(additionalToolResults);
    }
    meta['completed_tool_results'] = results;

    if (additionalToolResultsV2 != null) {
      final ownerRunId = meta['owner_run_id'];
      final ownerGeneration = meta['owner_generation'];
      // Legacy/non-owned work remains text-only. Rich durability is enabled
      // only after authoritative run ownership has been bound.
      if (ownerRunId is String && ownerGeneration is int) {
        final richResults = Map<String, dynamic>.from(
          meta[_completedToolResultsV2] as Map? ?? const {},
        );
        for (final entry in additionalToolResultsV2.entries) {
          richResults[entry.key] = {
            'schema_version': 2,
            'session_id': sessionId,
            'work_item_id': activeItem.workItemId,
            'run_id': ownerRunId,
            'generation': ownerGeneration,
            'tool_call_id': entry.key,
            'result': entry.value.toJson(),
          };
        }
        meta[_completedToolResultsV2] = richResults;
      }
    }

    final outputs = Map<String, dynamic>.from(
      meta['completed_tool_outputs'] as Map? ?? const {},
    );
    if (removeCompletedToolCallIds != null) {
      for (final toolCallId in removeCompletedToolCallIds) {
        outputs.remove(toolCallId);
      }
    }
    if (additionalToolOutputs != null) {
      // Tag each persisted output record with the owning model step so a
      // completed result is only ever reused for the same causal invocation.
      final ownerStepId = ctx.currentModelStepId;
      outputs.addAll(
        additionalToolOutputs.map(
          (key, value) => MapEntry(
            key,
            _redactedToolOutput({...value, 'model_step_id': ?ownerStepId}),
          ),
        ),
      );
    }
    if (outputs.isNotEmpty) {
      meta['completed_tool_outputs'] = outputs;
    }

    if (removeRestartTerminalizedToolCallIds != null) {
      final restartTerminalizedToolIds = <String>{
        ...List<String>.from(
          meta['restart_terminalized_tool_ids'] as List? ?? const [],
        ),
      }..removeAll(removeRestartTerminalizedToolCallIds);
      if (restartTerminalizedToolIds.isEmpty) {
        meta.remove('restart_terminalized_tool_ids');
      } else {
        meta['restart_terminalized_tool_ids'] = restartTerminalizedToolIds
            .toList();
      }
    }

    final deferredResults = Map<String, dynamic>.from(
      meta['deferred_tool_results'] as Map? ?? const {},
    );
    if (additionalDeferredToolResults != null) {
      deferredResults.addAll(additionalDeferredToolResults);
    }
    if (removeDeferredToolCallIds != null) {
      for (final toolCallId in removeDeferredToolCallIds) {
        deferredResults.remove(toolCallId);
      }
    }
    if (deferredResults.isEmpty) {
      meta.remove('deferred_tool_results');
    } else {
      meta['deferred_tool_results'] = deferredResults;
    }

    if (currentlyExecutingToolCallIds != null &&
        currentlyExecutingToolCallIds.isNotEmpty) {
      meta['currently_executing_tools'] = currentlyExecutingToolCallIds;
      final startedAt = Map<String, dynamic>.from(
        meta['tool_started_at'] as Map? ?? const {},
      );
      final now = DateTime.now().toUtc().toIso8601String();
      for (final toolCallId in currentlyExecutingToolCallIds) {
        startedAt.putIfAbsent(toolCallId, () => now);
      }
      startedAt.removeWhere(
        (toolCallId, _) => !currentlyExecutingToolCallIds.contains(toolCallId),
      );
      meta['tool_started_at'] = startedAt;
      final backgroundMove = Map<String, dynamic>.from(
        meta['tool_background_move'] as Map? ?? const {},
      );
      for (final toolCallId in removeCompletedToolCallIds ?? const <String>[]) {
        backgroundMove.remove(toolCallId);
      }
      for (final toolCallId
          in backgroundMoveBlockedToolCallIds ?? const <String>[]) {
        if (currentlyExecutingToolCallIds.contains(toolCallId)) {
          backgroundMove[toolCallId] = false;
        }
      }
      backgroundMove.removeWhere(
        (toolCallId, _) =>
            !currentlyExecutingToolCallIds.contains(toolCallId),
      );
      if (backgroundMove.isEmpty) {
        meta.remove('tool_background_move');
      } else {
        meta['tool_background_move'] = backgroundMove;
      }
    } else {
      meta.remove('currently_executing_tools');
      if (currentlyExecutingToolCallIds != null) {
        meta.remove('tool_started_at');
        meta.remove('tool_background_move');
      }
    }

    final progress = Map<String, dynamic>.from(
      meta['executing_tool_progress'] as Map? ?? const {},
    );
    if (currentlyExecutingToolCallIds != null) {
      progress.removeWhere(
        (toolCallId, _) => !currentlyExecutingToolCallIds.contains(toolCallId),
      );
      if (progress.isEmpty) {
        meta.remove('executing_tool_progress');
      } else {
        meta['executing_tool_progress'] = progress;
      }
    }

    final replaySafety = Map<String, dynamic>.from(
      meta['tool_replay_safety'] as Map? ?? const {},
    );
    if (toolReplaySafety != null) {
      replaySafety.addAll(toolReplaySafety);
    }
    if (replaySafety.isNotEmpty) {
      meta['tool_replay_safety'] = replaySafety;
    }

    repo.transitionWorkItemState(
      workItemId: activeItem.workItemId,
      fromState: activeItem.state,
      toState: activeItem.state,
      continuationMetadata: meta,
    );
  }

  /// Restores owner-bound rich results without reopening their source paths.
  /// Corrupt payloads become deterministic text-only terminal results and are
  /// never re-executed.
  Map<String, ToolExecutionResult> restoreCompletedToolResultsV2() {
    final repo = _repo;
    if (repo == null) return <String, ToolExecutionResult>{};
    final activeItem = repo.findActiveWorkItem(sessionId);
    if (activeItem == null) return <String, ToolExecutionResult>{};
    return _decodeRichResults(
      activeItem.continuationMetadata,
      workItemId: activeItem.workItemId,
    );
  }

  /// Atomically promotes one checkpointed rich result into canonical history.
  /// A stale owner or missing checkpoint is a hard stop: appending only to the
  /// runner's in-memory history would make an executed tool replayable.
  void promoteCompletedToolResult(Message toolMessage) {
    final repo = _repo;
    if (repo == null) return;
    final activeItem = repo.findActiveWorkItem(sessionId);
    if (activeItem == null) return;
    final toolCallId = toolMessage.toolCallId;
    final richResults =
        activeItem.continuationMetadata[_completedToolResultsV2];
    if (toolCallId == null ||
        richResults is! Map ||
        !richResults.containsKey(toolCallId)) {
      return;
    }
    final runId = activeItem.continuationMetadata['owner_run_id'];
    final generation = activeItem.continuationMetadata['owner_generation'];
    if (runId is! String ||
        generation is! int ||
        !repo.executionState.promoteCompletedToolResult(
          sessionId: sessionId,
          workItemId: activeItem.workItemId,
          runId: runId,
          generation: generation,
          toolCallId: toolCallId,
          historyMessage: toolMessage,
        )) {
      throw StateError('Cannot atomically promote tool result for $toolCallId');
    }
  }

  Map<String, ToolExecutionResult> _decodeRichResults(
    Map<String, dynamic> metadata, {
    required String workItemId,
  }) {
    final rawResults = metadata[_completedToolResultsV2];
    if (rawResults == null) return <String, ToolExecutionResult>{};
    if (rawResults is! Map) {
      throw StateError('Invalid rich tool-result checkpoint container');
    }
    final ownerRunId = metadata['owner_run_id'];
    final ownerGeneration = metadata['owner_generation'];
    if (ownerRunId is! String || ownerGeneration is! int) {
      throw StateError('Rich tool-result checkpoint has no active owner');
    }
    final decoded = <String, ToolExecutionResult>{};
    for (final entry in rawResults.entries) {
      final toolCallId = entry.key.toString();
      final raw = entry.value;
      if (raw is! Map) {
        decoded[toolCallId] = _corruptToolResult();
        continue;
      }
      final envelope = Map<String, dynamic>.from(raw);
      if (envelope['session_id'] != sessionId ||
          envelope['work_item_id'] != workItemId ||
          envelope['run_id'] != ownerRunId ||
          envelope['generation'] != ownerGeneration ||
          envelope['tool_call_id'] != toolCallId) {
        throw StateError('Stale rich tool-result checkpoint owner');
      }
      final rawResult = envelope['result'];
      if (envelope['schema_version'] != 2 || rawResult is! Map) {
        decoded[toolCallId] = _corruptToolResult();
        continue;
      }
      try {
        decoded[toolCallId] = ToolExecutionResult.fromJson(
          Map<String, dynamic>.from(rawResult),
        );
      } catch (_) {
        decoded[toolCallId] = _corruptToolResult();
      }
    }
    return decoded;
  }

  static ToolExecutionResult _corruptToolResult() => ToolExecutionResult.text(
    corruptToolResultMarker,
    isError: true,
    errorCode: ToolResultErrorCode.executionFailed,
  );

  void saveExecutingToolProgress(
    String toolCallId,
    Map<String, dynamic> progress,
  ) {
    final repo = _repo;
    if (repo == null) return;
    final activeItem = repo.findActiveWorkItem(sessionId);
    if (activeItem == null) return;
    final meta = Map<String, dynamic>.from(activeItem.continuationMetadata);
    final executing = List<String>.from(
      meta['currently_executing_tools'] as List? ?? const [],
    );
    if (!executing.contains(toolCallId)) return;
    final snapshots = Map<String, dynamic>.from(
      meta['executing_tool_progress'] as Map? ?? const {},
    );
    snapshots[toolCallId] = _secretsRedactor.redactMap(progress);
    meta['executing_tool_progress'] = snapshots;
    repo.transitionWorkItemState(
      workItemId: activeItem.workItemId,
      fromState: activeItem.state,
      toState: activeItem.state,
      continuationMetadata: meta,
    );
  }

  /// Restores the checkpoint that owned progression before the provider call.
  ///
  /// This is valid after either a durable provider response or a known request
  /// failure. A restart-timeout interruption keeps the in-flight marker so its
  /// unknown provider outcome cannot be mistaken for replay-safe work.
  void markModelRequestSettled({required CheckpointContext ctx}) {
    final repo = _repo;
    if (repo == null) return;
    final activeItem = repo.findActiveWorkItem(sessionId);
    if (activeItem == null) return;
    final meta = Map<String, dynamic>.from(activeItem.continuationMetadata);
    if (meta['checkpoint_kind'] != checkpointKindModelRequestInFlight ||
        meta['restart_interrupted_provider_request'] == true) {
      return;
    }
    final previousKind = meta
        .remove('checkpoint_before_model_request')
        ?.toString();
    meta['checkpoint_kind'] = previousKind == checkpointKindAfterToolResult
        ? checkpointKindAfterToolResult
        : checkpointKindInitialModelRequest;
    meta['currentTurnStartIndex'] = ctx.currentTurnStartIndex;
    if (ctx.currentModelStepId != null) {
      meta['model_step_id'] = ctx.currentModelStepId;
    }
    repo.transitionWorkItemState(
      workItemId: activeItem.workItemId,
      fromState: activeItem.state,
      toState: activeItem.state,
      continuationMetadata: meta,
    );
  }

  void clearAutomaticUnknownToolRecoveryIntent() {
    final repo = _repo;
    if (repo == null) return;
    final activeItem = repo.findActiveWorkItem(sessionId);
    if (activeItem == null) return;
    final meta = Map<String, dynamic>.from(activeItem.continuationMetadata);
    if (meta.remove(automaticUnknownToolRecoveryKey) == null) return;
    repo.transitionWorkItemState(
      workItemId: activeItem.workItemId,
      fromState: activeItem.state,
      toState: activeItem.state,
      continuationMetadata: meta,
    );
  }

  /// Repairs only the crash window after the owned user message was saved and
  /// before the first provider checkpoint was written.
  bool repairMissingPreProviderCheckpoint({
    required CheckpointContext ctx,
    required int resumeHistoryLength,
    required bool hasOwnedUserMessage,
    String? requestId,
  }) {
    final repo = _repo;
    if (repo == null || !hasOwnedUserMessage) return false;
    final activeItem = repo.findActiveWorkItem(sessionId);
    if (activeItem == null) return false;
    final meta = Map<String, dynamic>.from(activeItem.continuationMetadata);
    if (meta['checkpoint_kind'] != null ||
        (requestId != null && activeItem.requestId != requestId) ||
        List<Object?>.from(
          meta['currently_executing_tools'] as List? ?? const [],
        ).isNotEmpty ||
        Map<Object?, Object?>.from(
          meta['completed_tool_results'] as Map? ?? const {},
        ).isNotEmpty ||
        Map<Object?, Object?>.from(
          meta['completed_tool_outputs'] as Map? ?? const {},
        ).isNotEmpty ||
        Map<Object?, Object?>.from(
          meta['deferred_tool_results'] as Map? ?? const {},
        ).isNotEmpty) {
      return false;
    }
    meta['checkpoint_kind'] = checkpointKindInitialModelRequest;
    meta['resume_history_length'] = resumeHistoryLength;
    meta['currentTurnStartIndex'] = ctx.currentTurnStartIndex;
    if (ctx.currentModelStepId != null) {
      meta['model_step_id'] = ctx.currentModelStepId;
    }
    meta['checkpoint_repaired_after_restart'] = true;
    repo.transitionWorkItemState(
      workItemId: activeItem.workItemId,
      fromState: activeItem.state,
      toState: activeItem.state,
      continuationMetadata: meta,
    );
    return true;
  }

  /// Whether [metadata] carries a checkpoint [restoreCheckpointForResume]
  /// can safely resume from: a recognized kind (Gate D.1) with a valid
  /// persisted history length.
  static bool hasRestorableCheckpoint(Map<dynamic, dynamic> metadata) {
    final kind = metadata['checkpoint_kind']?.toString();
    if (kind == null || !_allowedKinds.contains(kind)) return false;
    final raw = metadata['resume_history_length'];
    final length = raw is int ? raw : int.tryParse('$raw');
    return length != null && length >= 0;
  }

  /// Restores checkpoint state for a resume operation.
  ///
  /// Validates the persisted checkpoint is safe to resume from (Gate D.1/D.2)
  /// and returns the values the runner needs to trim/restore its own state.
  /// Throws [StateError] on any unsafe resume condition. The caller is
  /// responsible for applying [ResumeResult] to its own history/index.
  ///
  /// [currentHistoryLength] is the runner's live history length, used to
  /// validate the persisted `resume_history_length` is still consistent.
  ResumeResult restoreCheckpointForResume({
    required int currentHistoryLength,
    bool allowAmbiguousToolInterruption = false,
    bool neutralizeAllInterruptedTools = false,
  }) {
    final repo = _repo;
    if (repo == null) {
      return ResumeResult.empty;
    }

    final activeItem = repo.findActiveWorkItem(sessionId);
    if (activeItem == null) {
      return ResumeResult.empty;
    }

    final meta = Map<String, dynamic>.from(activeItem.continuationMetadata);
    _decodeRichResults(meta, workItemId: activeItem.workItemId);
    final checkpointKind = meta['checkpoint_kind']?.toString();

    // Gate D.1: never classify an ambiguous event as one of the safe kinds.
    if (checkpointKind == null || !_allowedKinds.contains(checkpointKind)) {
      throw StateError(
        'Cannot safely resume session $sessionId without a recognized checkpoint kind.',
      );
    }

    // Gate D.2: do not resume a side-effect tool call without a trustworthy
    // checkpoint (completed result) or idempotency contract.
    final currentlyExecuting = List<String>.from(
      meta['currently_executing_tools'] as List? ?? const [],
    );
    final completedResults = Map<String, dynamic>.from(
      meta['completed_tool_results'] as Map? ?? const {},
    );
    final completedOutputs = Map<String, dynamic>.from(
      meta['completed_tool_outputs'] as Map? ?? const {},
    );
    final toolReplaySafety = Map<String, dynamic>.from(
      meta['tool_replay_safety'] as Map? ?? const {},
    );
    final ambiguousToolCallIds = <String>[];
    final deferredToolCallIds = <String>[];
    final restartTerminalizedToolCallIds = <String>[];
    final deferredResults = Map<String, dynamic>.from(
      meta['deferred_tool_results'] as Map? ?? const {},
    );
    for (final toolId in currentlyExecuting) {
      if (completedResults.containsKey(toolId)) continue;
      final deferred = DeferredToolResultDescriptor.tryParseMetadata(
        deferredResults[toolId],
      );
      if (deferred != null &&
          deferred.requesterSessionId == sessionId &&
          deferred.requesterToolCallId == toolId) {
        deferredToolCallIds.add(toolId);
        continue;
      }
      if (neutralizeAllInterruptedTools) {
        ambiguousToolCallIds.add(toolId);
        continue;
      }
      final isReplaySafe = toolReplaySafety[toolId] == true;
      if (!isReplaySafe) {
        if (allowAmbiguousToolInterruption) {
          ambiguousToolCallIds.add(toolId);
          continue;
        }
        throw StateError(
          'Cannot safely resume session $sessionId: tool $toolId has ambiguous execution state and is not idempotent.',
        );
      }
    }
    for (final toolId in List<String>.from(
      meta['restart_terminalized_tool_ids'] as List? ?? const [],
    )) {
      final output = completedOutputs[toolId];
      if (!completedResults.containsKey(toolId) ||
          output is! Map ||
          output['status'] != ToolTerminalStatus.interrupted.name ||
          output['reason'] != 'daemon_interrupted') {
        throw StateError(
          'Cannot safely resume session $sessionId: restart-terminalized '
          'tool $toolId has incomplete interruption evidence.',
        );
      }
      restartTerminalizedToolCallIds.add(toolId);
    }

    final resumeHistoryLengthRaw = meta['resume_history_length'];
    final resumeHistoryLength = switch (resumeHistoryLengthRaw) {
      int() => resumeHistoryLengthRaw,
      String() => int.tryParse(resumeHistoryLengthRaw),
      _ => null,
    };
    if (resumeHistoryLength == null ||
        resumeHistoryLength < 0 ||
        resumeHistoryLength > currentHistoryLength) {
      throw StateError(
        'Cannot safely resume session $sessionId with invalid checkpoint history length.',
      );
    }

    final savedTurnStartRaw = meta['currentTurnStartIndex'];
    final savedTurnStart = switch (savedTurnStartRaw) {
      int() => savedTurnStartRaw,
      String() => int.tryParse(savedTurnStartRaw),
      _ => null,
    };

    final savedModelStepId =
        (meta['model_step_id'] ?? meta['currentModelRunId'])?.toString();

    return ResumeResult(
      resumeHistoryLength: resumeHistoryLength,
      ambiguousToolCallIds: ambiguousToolCallIds,
      deferredToolCallIds: deferredToolCallIds,
      restartTerminalizedToolCallIds: restartTerminalizedToolCallIds,
      savedTurnStartIndex:
          (savedTurnStart != null &&
              savedTurnStart >= 0 &&
              savedTurnStart <= currentHistoryLength)
          ? savedTurnStart
          : null,
      savedModelStepId:
          (savedModelStepId != null && savedModelStepId.isNotEmpty)
          ? savedModelStepId
          : null,
    );
  }

  /// Returns the persisted completed-output record for [toolCallId], if any.
  Map<String, dynamic>? completedToolOutputFor(
    Map<String, dynamic> continuationMetadata,
    String toolCallId,
  ) {
    final outputs = continuationMetadata['completed_tool_outputs'];
    final raw = outputs is Map ? outputs[toolCallId] : null;
    return raw is Map ? Map<String, dynamic>.from(raw) : null;
  }

  /// Keeps a late tool result from overwriting a terminal cancellation the
  /// checkpoint already recorded for [toolCallId].
  ///
  /// A cancelled call may still deliver its result after the turn locked the
  /// cancellation; the recorded terminal outcome wins.
  ToolExecutionResult isolateLateResult(
    String toolCallId,
    ToolExecutionResult result,
  ) {
    final record = lateCancelledRecord(toolCallId);
    if (record == null) return result;
    return ToolExecutionResult.text(
      record.resultContent,
      isError: true,
      errorCode: ToolResultErrorCode.executionFailed,
    );
  }

  /// The terminal cancelled record already stored for [toolCallId], if any.
  ToolTerminalRecord? lateCancelledRecord(String toolCallId) {
    final meta = _repo?.findActiveWorkItem(sessionId)?.continuationMetadata;
    final raw = meta == null ? null : completedToolOutputFor(meta, toolCallId);
    if (raw == null) return null;
    final record = ToolTerminalRecord.fromCheckpointOutput(raw);
    return record?.isTerminalCancelled == true ? record : null;
  }

  /// True when the persisted completed output for [toolCall.id] belongs to the
  /// same causal model step and matches [toolCall]'s name and arguments.
  ///
  /// This gates checkpoint-result reuse in [ToolExecutionCoordinator]: a
  /// completed result is only returned for the exact model invocation that
  /// produced it. A genuinely new call that reuses a provider tool-call id
  /// across steps (or turns) will not match and therefore executes once.
  bool isCompletedResultForCausalToolCall(
    Map<String, dynamic> continuationMetadata,
    ToolCall toolCall, {
    required String modelStepId,
  }) {
    final record = completedToolOutputFor(continuationMetadata, toolCall.id);
    if (record == null) return false;
    final tag = record['model_step_id']?.toString();
    if (tag == null || tag.isEmpty) {
      // Legacy durable record (written before model-step scoping): no owner is
      // recorded, so it is treated as a legitimate result of the current
      // checkpoint context and is reused rather than re-executed.
      return true;
    }
    return tag == modelStepId &&
        record['tool_name'] == toolCall.name &&
        jsonLikeEquals(record['arguments'], toolCall.arguments);
  }

  static bool jsonLikeEquals(Object? left, Object? right) {
    if (identical(left, right)) return true;
    if (left is Map && right is Map) {
      if (left.length != right.length) return false;
      for (final key in left.keys) {
        if (!right.containsKey(key) ||
            !jsonLikeEquals(left[key], right[key])) {
          return false;
        }
      }
      return true;
    }
    if (left is List && right is List) {
      if (left.length != right.length) return false;
      for (var index = 0; index < left.length; index++) {
        if (!jsonLikeEquals(left[index], right[index])) return false;
      }
      return true;
    }
    return left == right;
  }

  /// Converts a tool execution failure into a durable blocked state instead
  /// of silently swallowing the work item (Gate D.3).
  ///
  /// Called when resume or checkpoint restoration fails. Leaves the active
  /// work item in `blocked` so the user can act on it.
  void blockWorkItemOnResumeFailure(Object error) {
    final repo = _repo;
    if (repo == null) return;
    final activeItem = repo.findActiveWorkItem(sessionId);
    if (activeItem == null) return;

    const allowedBlockedFrom = {
      SessionWorkState.running,
      SessionWorkState.resuming,
      SessionWorkState.waiting,
    };
    if (!allowedBlockedFrom.contains(activeItem.state)) return;

    final meta = Map<String, dynamic>.from(activeItem.continuationMetadata);
    meta['resume_failure_reason'] = error.toString();

    repo.transitionWorkItemState(
      workItemId: activeItem.workItemId,
      fromState: activeItem.state,
      toState: SessionWorkState.blocked,
      continuationMetadata: meta,
    );
  }

  /// Builds a redacted tool-output record for checkpoint persistence.
  Map<String, dynamic> toolOutputRecord(
    ToolCall toolCall,
    String result, {
    required bool isError,
    required bool sentToProvider,
  }) {
    return _redactedToolOutput({
      'tool_call_id': toolCall.id,
      'tool_name': toolCall.name,
      'arguments': toolCall.arguments,
      'result': result,
      'is_error': isError,
      'sent_to_provider': sentToProvider,
    });
  }

  Map<String, dynamic> _redactedToolOutput(Map<String, dynamic> output) =>
      _secretsRedactor.redactMap(output);
}

/// Snapshot of runner-owned state passed into checkpoint saves so the
/// coordinator never holds a reference to `history` or the runner itself.
typedef CheckpointContext = ({
  int currentTurnStartIndex,
  String? currentModelStepId,
});

/// Values restored from a persisted checkpoint that the runner applies to its
/// own state (history trimming, turn index, model-step id).
class ResumeResult {
  final int resumeHistoryLength;
  final int? savedTurnStartIndex;
  final String? savedModelStepId;
  final List<String> ambiguousToolCallIds;
  final List<String> deferredToolCallIds;
  final List<String> restartTerminalizedToolCallIds;

  const ResumeResult({
    required this.resumeHistoryLength,
    this.savedTurnStartIndex,
    this.savedModelStepId,
    this.ambiguousToolCallIds = const [],
    this.deferredToolCallIds = const [],
    this.restartTerminalizedToolCallIds = const [],
  });

  static const ResumeResult empty = ResumeResult(resumeHistoryLength: -1);
}
