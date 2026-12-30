import 'package:sanad_agent/capabilities/models/tool_schema.dart';
import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/engine/compaction/compaction.dart';

import 'compaction_request_budget.dart';
import 'compaction_tail_selector.dart';
import 'request_pressure_snapshot.dart';

/// Engine input for one compaction attempt (Plan 53c).
class CompactionEngineRequest {
  final String compactionId;
  final String sessionId;
  final CompactionTrigger trigger;
  final CompactionHistoryRevision sourceRevision;
  final RouteSignature routeSignature;
  final int contextWindowTokens;
  final int? inputLimitTokens;
  final ConfirmedInputUsageBaseline? confirmedInputUsage;
  final RequestPressureSnapshot? preflightPressure;
  final List<IndexedConversationMessage> timeline;
  final String systemPrompt;
  final String runtimeContext;
  final List<Map<String, dynamic>> toolSchemas;
  final List<Message>? providerProjection;
  final List<ToolSchema> providerTools;
  final LLMRequestOptions providerRequestOptions;
  final int projectionRevision;
  final CompactionInternalSummary? previousSummary;
  final CompactionMessageRange? previousSourceRange;

  /// Additional summary instructions produced by a PreCompact hook for this
  /// one compaction, appended after the fixed summary rules. Null when no
  /// PreCompact hook produced output.
  final String? preCompactInstructions;

  /// Complete post-compaction request target over the full window `W`
  /// (Task 118 Stage3A): `targetRatio × W`.
  final int targetRequestTokens;
  final double thresholdRatio;
  final double? targetRatio;

  /// The active route's wire measurement of a provider projection, when the
  /// route exposes one.
  final CompactionWireMeter? wireMeter;

  /// Shapes a projection for provider-receipt proof comparison the way the
  /// persisted proof was produced, without dropping the volatile tail from the
  /// complete-request measurement (card 814).
  final CompactionProjectionNormalizer? normalizeProjection;

  /// The model's output reservation from route capability (provider
  /// metadata or models.dev) and where it came from, for the pre-send fit
  /// check of the full summary pass. Settings win through
  /// [LLMRequestOptions.maxOutputTokens].
  final int? outputReservationTokens;
  final String? outputReservationSource;

  const CompactionEngineRequest({
    required this.compactionId,
    required this.sessionId,
    required this.trigger,
    required this.sourceRevision,
    required this.routeSignature,
    required this.contextWindowTokens,
    this.inputLimitTokens,
    this.confirmedInputUsage,
    this.preflightPressure,
    required this.timeline,
    required this.systemPrompt,
    required this.runtimeContext,
    required this.toolSchemas,
    this.providerProjection,
    this.providerTools = const [],
    this.providerRequestOptions = const LLMRequestOptions(),
    this.projectionRevision = 0,
    this.previousSummary,
    this.previousSourceRange,
    this.preCompactInstructions,
    required this.targetRequestTokens,
    this.thresholdRatio = 0.90,
    this.targetRatio,
    this.wireMeter,
    this.normalizeProjection,
    this.outputReservationTokens,
    this.outputReservationSource,
  });

  /// This request with or without PreCompact instructions for the summary pass.
  CompactionEngineRequest withPreCompactInstructions(String? instructions) {
    if (instructions == preCompactInstructions) return this;
    return CompactionEngineRequest(
      compactionId: compactionId,
      sessionId: sessionId,
      trigger: trigger,
      sourceRevision: sourceRevision,
      routeSignature: routeSignature,
      contextWindowTokens: contextWindowTokens,
      inputLimitTokens: inputLimitTokens,
      confirmedInputUsage: confirmedInputUsage,
      preflightPressure: preflightPressure,
      timeline: timeline,
      systemPrompt: systemPrompt,
      runtimeContext: runtimeContext,
      toolSchemas: toolSchemas,
      providerProjection: providerProjection,
      providerTools: providerTools,
      providerRequestOptions: providerRequestOptions,
      projectionRevision: projectionRevision,
      previousSummary: previousSummary,
      previousSourceRange: previousSourceRange,
      preCompactInstructions: instructions,
      targetRequestTokens: targetRequestTokens,
      thresholdRatio: thresholdRatio,
      targetRatio: targetRatio,
      wireMeter: wireMeter,
      normalizeProjection: normalizeProjection,
      outputReservationTokens: outputReservationTokens,
      outputReservationSource: outputReservationSource,
    );
  }
}
