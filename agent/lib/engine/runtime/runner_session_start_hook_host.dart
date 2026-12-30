import '../../capabilities/hooks/hook_settings.dart';
import '../../capabilities/hooks/session_start_hooks.dart';
import '../../capabilities/hooks/turn_hooks.dart';
import '../../core/di.dart';
import '../../core/models/llm_finish_reason.dart';
import '../../core/models/message.dart';
import '../../evolution/db/compaction_boundary_repository.dart';
import '../../evolution/db/message_history_identity.dart';
import 'run_cancellation_scope.dart';

/// True when [history] holds a conversation entry older than [durableRoot].
///
/// The current root is excluded by message or turn identity so an admission-
/// precommitted root never makes a first message look like a resumed session;
/// flagged promoted roots stay excluded until their batch dispatches.
bool hasPriorHistoryForRoot(List<Message> history, Message durableRoot) {
  final rootIdentity = MessageHistoryIdentity.read(durableRoot);
  return history.any((message) {
    if (message.metadata?['root_precommitted'] == true) return false;
    final identity = MessageHistoryIdentity.read(message);
    if (rootIdentity.messageId.isNotEmpty &&
        identity.messageId == rootIdentity.messageId) {
      return false;
    }
    if (rootIdentity.turnId.isNotEmpty &&
        identity.turnId == rootIdentity.turnId) {
      return false;
    }
    return true;
  });
}

/// Runs configured SessionStart hooks for one agent runner through the
/// runner's own machine-entry append path.
mixin RunnerSessionStartHookHost
    implements SessionStartHookHost, ContextThresholdHookHost, TurnHookHost {
  String get sessionId;
  List<Message> get history;
  bool get rootFreshlyAdmitted;
  RunCancellationScope? get cancellationScope;
  Future<void> appendMachineEntry(Message message);
  bool get hasPendingMachineEntries;
  Future<int> flushPendingMachineEntries();

  @override
  bool get isSubAgentRunner;

  /// Keys of user messages that already had their UserPromptSubmit seat,
  /// for this runner's lifetime (one runner per conversation). Stable
  /// identity keys, so history replacements never re-fire a message.
  final Set<String> _userPromptSubmitDone = {};

  TurnHookService? get _turnHooks =>
      getIt.isRegistered<TurnHookService>() ? getIt<TurnHookService>() : null;

  @override
  Future<void> runUserPromptSubmitHooksForMessage(Message message) async {
    _userPromptSubmitDone.add(userPromptSubmitKey(message));
    await _runUserPromptSubmit(message.content ?? '');
  }

  @override
  Future<void> runPendingUserPromptSubmitHooks() async {
    if (isSubAgentRunner) return;
    final pending = pendingUserPromptSubmitMessages(
      history,
      _userPromptSubmitDone,
    );
    if (pending.isEmpty) return;
    // Claim before running: a failing hook must not re-run every step.
    for (final message in pending) {
      _userPromptSubmitDone.add(userPromptSubmitKey(message));
    }
    for (final message in pending) {
      await _runUserPromptSubmit(message.content ?? '');
    }
    if (hasPendingMachineEntries) {
      await flushPendingMachineEntries();
    }
  }

  Future<void> _runUserPromptSubmit(String prompt) async {
    if (isSubAgentRunner) return;
    final hooks = _turnHooks;
    if (hooks == null) return;
    await hooks.runUserPromptSubmit(
      sessionId: sessionId,
      prompt: prompt,
      appendEntry: appendMachineEntry,
      cancellationScope: cancellationScope,
    );
  }

  @override
  Future<String?> claimStopContinuationHooks({
    required LLMFinishReason finishReason,
  }) async {
    final hooks = _turnHooks;
    if (hooks == null) return null;
    return hooks.claimStopContinuation(
      sessionId: sessionId,
      event: isSubAgentRunner ? HookEvent.subagentStop : HookEvent.stop,
      finishReason: finishReason,
      appendEntry: appendMachineEntry,
      cancellationScope: cancellationScope,
    );
  }

  @override
  void resetStopHookContinuations() {
    _turnHooks?.resetStopContinuations(sessionId);
  }

  @override
  Future<void> runSessionStartTurnHooks({
    required bool priorHistory,
    required Message durableRoot,
  }) async {
    if (!getIt.isRegistered<SessionStartHookService>()) return;
    final hasPriorHistory = rootFreshlyAdmitted
        ? hasPriorHistoryForRoot(history, durableRoot)
        : priorHistory;
    await getIt<SessionStartHookService>().runForTurn(
      sessionId: sessionId,
      source: hasPriorHistory ? HookSource.resume : HookSource.startup,
      appendEntry: appendMachineEntry,
      cancellationScope: cancellationScope,
    );
  }

  @override
  Future<void> runContextThresholdHooks({required double usedPercent}) async {
    if (!getIt.isRegistered<SessionStartHookService>()) return;
    // Lazy boundary lookup: the service resolves it only after the cached
    // settings show a reached threshold, so a model step with no
    // ContextThreshold hook configured performs no database read at all.
    // When resolved, only the latest completed compaction row is read.
    DateTime? lastCompactionCompletedAt() {
      if (!getIt.isRegistered<CompactionBoundaryRepository>()) return null;
      try {
        return getIt<CompactionBoundaryRepository>()
            .findLatestCompletedAtForSession(sessionId);
      } catch (_) {
        // The in-history derivation without a boundary time still applies.
        return null;
      }
    }

    await getIt<SessionStartHookService>().runForContextThreshold(
      sessionId: sessionId,
      usedPercent: usedPercent,
      history: history,
      lastCompactionCompletedAt: lastCompactionCompletedAt,
      appendEntry: appendMachineEntry,
      cancellationScope: cancellationScope,
    );
  }

  @override
  Future<void> runSessionStartCompactionHooks({
    RunCancellationScope? cancellationScope,
  }) async {
    if (!getIt.isRegistered<SessionStartHookService>()) return;
    await getIt<SessionStartHookService>().runForCompaction(
      sessionId: sessionId,
      appendEntry: appendMachineEntry,
      cancellationScope: cancellationScope ?? this.cancellationScope,
    );
  }
}
