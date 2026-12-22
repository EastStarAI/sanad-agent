import 'package:sanad_agent/core/provider_usage/provider_usage_service.dart';

/// Projects the daemon's allowlisted provider-usage result for one session
/// projection when the CLI explicitly asked for usage enrichment.
///
/// - Plain status/history reads never call this, so polling stays network-free.
/// - A known session without a provider route answers `unsupported` with
///   `no_provider_route`, doing no credential lookup or adapter I/O.
/// - The provider instance comes from the authoritative session route
///   projection, never from a CLI override or the prior context sample.
/// - A missing service wiring omits the field entirely rather than inventing
///   `unsupported`.
Future<Map<String, dynamic>?> projectSessionProviderUsage({
  required ProviderUsageService? usageService,
  required Map<String, dynamic>? sessionPayload,
}) async {
  if (usageService == null || sessionPayload == null) return null;
  final raw = sessionPayload['provider_instance_id']?.toString().trim() ?? '';
  if (raw.isEmpty) {
    return <String, dynamic>{
      'status': 'unsupported',
      'reason': 'no_provider_route',
    };
  }
  return usageService.readCliUsage(raw);
}
