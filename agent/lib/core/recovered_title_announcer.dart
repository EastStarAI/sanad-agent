import 'package:sanad_agent/interfaces/gateway_manager.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/session_payload_builder.dart';

import '../evolution/session_manager.dart';
import 'di.dart';

/// Announces a title written by startup recovery as a family
/// `session_updated`, carrying the same full stored projection (title and
/// `updated_at` included) every other session update carries, so an
/// already-open client updates its list live instead of waiting for the next
/// session list. A missing session or gateway announces nothing.
void publishRecoveredTitleUpdate(String sessionId, String title) {
  if (!getIt.isRegistered<GatewayManager>() ||
      !getIt.isRegistered<SessionManager>()) {
    return;
  }
  final sessions = getIt<SessionManager>();
  final session = sessions.getSession(sessionId);
  if (session == null) return;
  getIt<GatewayManager>().publishFamilyEvent(
    CanonicalEvent(
      type: CanonicalEventTypes.sessionUpdated,
      sessionId: sessionId,
      payload: {
        'id': sessionId,
        'session_id': sessionId,
        ...buildSessionPayload(
          session: session,
          sessionMetadata: sessions.getSessionMetadata(sessionId),
        ),
      },
    ),
  );
}
