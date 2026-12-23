import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';

import 'compaction_token_estimator.dart';
import 'context_compaction_engine.dart';

/// Pre-send fit check of the full compaction summary pass (Task 118b).
///
/// The whole summary request (the projection, the appended instruction and the
/// tools) plus the output the provider reserves must fit the window `W`. The
/// reservation comes from route capability: settings
/// ([LLMRequestOptions.maxOutputTokens]), then provider metadata or models.dev
/// ([CompactionEngineRequest.outputReservationTokens]), then the documented
/// conservative fallback. It is a planning value only; no output cap is sent.
class CompactionFullPassFit {
  const CompactionFullPassFit({required this.fallbackOutputReservationTokens});

  /// The documented conservative reservation when no capability declares one.
  final int fallbackOutputReservationTokens;

  /// The conservative ceiling: the fallback bounded to a quarter of the window
  /// like the internal reservation of tiny windows
  /// ([RequestPressureEvaluator.calculateEffectiveInputWindow]), so a small
  /// window never assumes an output it could not hold.
  int reservationCeiling(CompactionEngineRequest request) {
    final window = request.inputLimitTokens ?? request.contextWindowTokens;
    final quarter = (window * 0.25).floor();
    return fallbackOutputReservationTokens < quarter
        ? fallbackOutputReservationTokens
        : quarter;
  }

  /// Returns the decision fields when the full pass cannot fit, or `null` when
  /// it fits.
  Future<Map<String, dynamic>?> evaluate(
    CompactionEngineRequest request, {
    required List<Message> base,
    required String instruction,
    required List<Map<String, dynamic>> toolSchemas,
  }) async {
    final settings = request.providerRequestOptions.maxOutputTokens;
    final (declared, source) = settings != null && settings > 0
        ? (settings, 'settings')
        : request.outputReservationTokens != null &&
              request.outputReservationTokens! > 0
        ? (
            request.outputReservationTokens!,
            request.outputReservationSource ?? 'route_capability',
          )
        : (null, 'fallback');
    // A wrong skip costs at least one extra billed pass and summary quality;
    // a wrong send costs one unbilled provider rejection. So the reservation
    // is bounded by the conservative ceiling even when a much larger output is
    // declared. A settings value is sent on the wire with the pass, so the
    // provider reserves exactly it and it is used as is.
    final ceiling = reservationCeiling(request);
    final exact = source == 'settings';
    final reservation = declared == null
        ? ceiling
        : exact || declared <= ceiling
        ? declared
        : ceiling;
    final capped = declared != null && !exact && declared > ceiling;
    final summaryRequest = [
      ...base,
      Message(role: MessageRole.user, content: instruction),
    ];
    int? requestTokens;
    final meter = request.wireMeter;
    if (meter != null) {
      try {
        requestTokens = (await meter(summaryRequest))?.estimatedTokens;
      } catch (_) {
        requestTokens = null;
      }
    }
    requestTokens ??=
        CompactionTokenEstimator.estimateMessages(summaryRequest) +
        CompactionTokenEstimator.estimateMediaTokens(summaryRequest) +
        CompactionTokenEstimator.estimateToolSchemas(toolSchemas);
    final window = request.inputLimitTokens ?? request.contextWindowTokens;
    if (requestTokens + reservation <= window) return null;
    return {
      'full_pass_skipped': 'presend_over_window',
      'presend_request_tokens': requestTokens,
      'output_reservation_tokens': reservation,
      'output_reservation_source': source,
      if (capped) 'output_reservation_capped': true,
    };
  }
}
