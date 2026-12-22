import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';

/// Handles debug/E2E fixture protocol events accepted by the local daemon
/// gateway without coupling fixture dispatch to the production server.
Future<bool> handleLocalE2eFixtureProtocolEvent(CanonicalEvent event) async {
  switch (event.type) {
    case 'debug.runtime_notice_wait':
      if (!getIt.isRegistered<RuntimeRecoveryService>()) {
        return true;
      }
      final sessionId =
          event.sessionId ?? event.payload['session_id']?.toString() ?? '';
      if (sessionId.isEmpty) {
        return true;
      }
      final retryAfterMs =
          int.tryParse(event.payload['retry_after_ms']?.toString() ?? '') ??
          30000;
      // Notice-only: the fixture never acquires a turn owner, so it cannot
      // park, wake, or claim a turn.
      getIt<RuntimeRecoveryService>().reportRateLimitWait(
        sessionId: sessionId,
        providerInstanceId:
            event.payload['provider_instance_id']?.toString() ?? 'e2e-provider',
        retryAfter: Duration(milliseconds: retryAfterMs),
        requestId: event.payload['request_id']?.toString(),
        limit: int.tryParse(
          event.payload['requests_per_minute']?.toString() ?? '',
        ),
      );
      return true;
  }
  return false;
}
