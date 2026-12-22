import 'package:sanad_agent/core/provider_usage/provider_usage_service.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';

/// Owns the dedicated CLI `provider.usage.read` command (Task 662 O6).
///
/// Kept as its own focused handler rather than folded into
/// [ProviderCommandHandler]: the CLI read depends only on
/// [ProviderUsageService], and constructing the full provider handler would
/// drag every unrelated provider dependency into usage-only callers.
class ProviderUsageReadCommandHandler {
  const ProviderUsageReadCommandHandler({
    required ProviderUsageService? usageService,
    required this.buildEnvelope,
  }) : _usageService = usageService;

  final ProviderUsageService? _usageService;

  /// Emits one canonical event envelope; the bridge passes its builder.
  final Map<String, dynamic> Function(CanonicalEvent event) buildEnvelope;

  /// `provider.usage.read` → `provider.usage.read_result`.
  ///
  /// Uses the same bounded live read, last-good cache fallback, and allowlisted
  /// projection as `session show` enrichment. A missing `provider_instance_id`
  /// is a typed `invalid_request` error.
  Future<Map<String, dynamic>> buildRead(CanonicalEvent event) async {
    final requestId = event.payload['request_id'] as String?;
    final instanceId =
        event.payload['provider_instance_id']?.toString().trim() ?? '';
    if (instanceId.isEmpty) {
      return buildEnvelope(
        CanonicalEvent(
          type: 'error',
          payload: {
            'request_id': requestId,
            'code': 'invalid_request',
            'message': 'provider_instance_id is required',
          },
        ),
      );
    }
    final projection = _usageService != null
        ? await _usageService.readCliUsage(instanceId)
        : <String, dynamic>{
            'status': 'unsupported',
            'provider_instance_id': instanceId,
            'reason': 'usage_service_unavailable',
          };
    return buildEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.providerUsageReadResult,
        payload: {'request_id': requestId, ...projection},
      ),
    );
  }
}
