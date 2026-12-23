import 'package:meta/meta.dart';
import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/models/message.dart';

import '../compaction/compaction_enums.dart';
import '../compaction/compaction_pressure.dart';
import '../adapters/llm_adapter.dart';

/// Provider-confirmed input usage tied to the exact request material it measured.
///
/// The active baseline is held in memory. After a restart it may be restored
/// from persisted assistant usage by remeasuring that response's exact request
/// prefix. Consumers may extend it with a newly appended message suffix, but
/// must discard it when route, prompt, schemas, or measured messages change.
@immutable
class ConfirmedInputUsageBaseline {
  final RouteSignature routeSignature;
  final int inputTokens;
  final List<Message> conversationMessages;
  final String systemPrompt;
  final String runtimeContext;
  final List<Map<String, dynamic>> toolSchemas;
  final WireInputMeasurement? wireMeasurement;

  /// Wire-estimate cost of the volatile system tail when this baseline was
  /// measured, or null when it was restored from a persisted receipt (or a
  /// pre-normalization proof) and that earlier cost is unknown.
  ///
  /// The tail is excluded from the wire proof, so a consumer prices its growth
  /// separately; an unknown earlier cost reserves the current tail in full.
  final int? volatileTokens;

  ConfirmedInputUsageBaseline({
    required this.routeSignature,
    required this.inputTokens,
    required List<Message> conversationMessages,
    required this.systemPrompt,
    required this.runtimeContext,
    required List<Map<String, dynamic>> toolSchemas,
    this.wireMeasurement,
    this.volatileTokens,
  }) : assert(inputTokens >= 0),
       conversationMessages = List.unmodifiable(conversationMessages),
       toolSchemas = List.unmodifiable(toolSchemas);

  ConfirmedInputUsageBaseline copyWithInputTokens(int value) {
    return ConfirmedInputUsageBaseline(
      routeSignature: routeSignature,
      inputTokens: value,
      conversationMessages: conversationMessages,
      systemPrompt: systemPrompt,
      runtimeContext: runtimeContext,
      toolSchemas: toolSchemas,
      wireMeasurement: wireMeasurement,
      volatileTokens: volatileTokens,
    );
  }
}

/// Components included in the next provider request estimate (Plan 53c C0).
@immutable
class RequestPressureComponents {
  final int historyTokens;
  final int systemPromptTokens;
  final int runtimeContextTokens;
  final int toolSchemaTokens;
  final int mediaTokens;
  final int reasoningTokens;
  final int providerReplayTokens;

  const RequestPressureComponents({
    required this.historyTokens,
    required this.systemPromptTokens,
    required this.runtimeContextTokens,
    required this.toolSchemaTokens,
    required this.mediaTokens,
    this.reasoningTokens = 0,
    this.providerReplayTokens = 0,
  }) : assert(
         historyTokens >= 0 &&
             systemPromptTokens >= 0 &&
             runtimeContextTokens >= 0 &&
             toolSchemaTokens >= 0 &&
             mediaTokens >= 0 &&
             reasoningTokens >= 0 &&
             providerReplayTokens >= 0,
       );

  int get total =>
      historyTokens +
      systemPromptTokens +
      runtimeContextTokens +
      toolSchemaTokens +
      mediaTokens +
      reasoningTokens +
      providerReplayTokens;
}

/// Full prospective request pressure snapshot (Plan 53c Gate C0).
@immutable
class RequestPressureSnapshot {
  final RouteSignature routeSignature;
  final int contextWindowTokens;
  final int? inputLimitTokens;
  final int outputReservationTokens;
  final int safetyBufferTokens;
  final RequestPressureComponents components;
  final int estimatedRequestTokens;
  final int? confirmedInputTokens;
  final CompactionMeasurementKind measurementKind;
  final double thresholdRatio;

  const RequestPressureSnapshot({
    required this.routeSignature,
    required this.contextWindowTokens,
    this.inputLimitTokens,
    required this.outputReservationTokens,
    required this.safetyBufferTokens,
    required this.components,
    required this.estimatedRequestTokens,
    this.confirmedInputTokens,
    required this.measurementKind,
    this.thresholdRatio = 1.0,
  });

  /// The same snapshot with a better measurement of the complete request,
  /// for example the route's wire measurement of the active projection.
  RequestPressureSnapshot withRequestTokens(
    int requestTokens,
    CompactionMeasurementKind kind, {
    int? confirmedInputTokens,
  }) {
    return RequestPressureSnapshot(
      routeSignature: routeSignature,
      contextWindowTokens: contextWindowTokens,
      inputLimitTokens: inputLimitTokens,
      outputReservationTokens: outputReservationTokens,
      safetyBufferTokens: safetyBufferTokens,
      components: components,
      estimatedRequestTokens: requestTokens,
      confirmedInputTokens: confirmedInputTokens,
      measurementKind: kind,
      thresholdRatio: thresholdRatio,
    );
  }

  /// The full resolved window `W`: the public denominator (Task 118).
  int get windowTokens => inputLimitTokens ?? contextWindowTokens;

  int get effectiveInputBudget {
    final window = inputLimitTokens ?? contextWindowTokens;
    return calculateEffectiveInputWindow(
      window,
      outputReservationTokens: outputReservationTokens,
      safetyBufferTokens: safetyBufferTokens,
    );
  }

  /// The policy threshold over the full resolved window `W` (Task 118): the
  /// public denominator, so 90% of W=258000 is 232200.
  int get nominalThresholdTokens =>
      ((inputLimitTokens ?? contextWindowTokens) * thresholdRatio).floor();

  /// The automatic trigger: the nominal threshold, capped by the usable input
  /// budget so the internal output/safety reservation is still protected.
  int get thresholdTokens {
    final nominal = nominalThresholdTokens;
    final usable = effectiveInputBudget;
    return nominal < usable ? nominal : usable;
  }

  /// True when the internal usable-budget protection, not the nominal
  /// threshold, decides the trigger. Diagnostics must report it as such.
  bool get thresholdCappedByUsableBudget =>
      nominalThresholdTokens > effectiveInputBudget;

  bool get exceedsThreshold => estimatedRequestTokens > thresholdTokens;

  CompactionPressure toCompactionPressure() {
    return CompactionPressure(
      routeSignature: routeSignature,
      contextWindowTokens: contextWindowTokens,
      outputReservationTokens: outputReservationTokens,
      safetyBufferTokens: safetyBufferTokens,
      estimatedRequestTokens: estimatedRequestTokens,
      confirmedInputTokens: confirmedInputTokens,
      measurementKind: measurementKind,
    );
  }
}

int calculateEffectiveInputWindow(
  int window, {
  int outputReservationTokens = 4096,
  int safetyBufferTokens = 1024,
}) {
  if (window <= 0) return 0;
  final requestedReservation = outputReservationTokens + safetyBufferTokens;
  if (requestedReservation < window) {
    return window - requestedReservation;
  }
  return (window * 0.75).floor().clamp(1, window);
}
