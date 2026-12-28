import '../../core/models/message.dart';
import '../adapters/llm_request_options.dart';
import '../agent_context_assembler.dart';
import '../context/compaction_tail_selector.dart';
import 'runner_compaction_orchestrator.dart';
import 'turn_route_state.dart';

/// Host interface providing state and callbacks to the recovery coordinator
/// so it does not own the runner or history directly.
abstract class RunnerRecoveryHost {
  String get sessionId;
  String? get authoritativeRunId;
  String? get authoritativeWorkItemId;
  int? get authoritativeGeneration;
  TurnRouteState get turnRoute;
  List<Message> get history;
  set history(List<Message> newHistory);

  /// `message_id` of the newest durable history row; anchors an automatic
  /// failover notice to the timeline position the user saw it at.
  String? latestPersistedMessageId();
  void saveHistory();
  Future<int?> getContextTokens();
  String assembleSystemPrompt();
  AgentContextAssembler get contextAssembler;
  List<IndexedConversationMessage> compactionTimelineForSession();
  int currentProjectionRevision();
  LLMRequestOptions compactionRequestOptions(
    String? providerInstanceId, {
    required String compactionId,
  });
  void refreshCanonicalHistoryAfterCompaction();
  bool claimOwnedAutomaticRetry();
  void updateSessionProviderId(String candidateId);

  /// Whether the admitted turn capability profile already belongs to
  /// [providerInstanceId]/[modelId].
  bool turnCapabilityProfileMatchesRoute(
    String? providerInstanceId,
    String? modelId,
  );

  /// Re-resolves the turn capability profile for a recovery route change
  /// (auto-failover candidate or a changed route on a retry wake).
  void resolveTurnCapabilityProfile({
    required String providerInstanceId,
    required String modelId,
  });

  /// Clears the turn capability profile when a retry wake has no route.
  void clearTurnCapabilityProfile();

  /// Per-run automatic-compaction breaker owned by the compaction
  /// orchestrator; overflow compaction is automatic too.
  bool get autoCompactionBlockedForRun;

  /// Opens the per-run automatic-compaction breaker.
  void markCompactionFailure();

  /// Owns the automatic-compaction cooldown shared by every compaction seat.
  RunnerCompactionOrchestrator get compactionOrchestrator;

  /// Whether the current logical model step is the first step of a promoted
  /// batch: it is dispatched un-compacted and stops honestly on hard overflow.
  bool get promotedBatchStep;

  /// Commits buffered steers as plain user rows at a settled compaction
  /// boundary; the single delivery owner shared with preflight compaction.
  int deliverPendingSteersAtCompactionBoundary();
}
