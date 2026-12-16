import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_route_preference_store.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_selection_resolver.dart';
import 'package:sanad_agent/evolution/db/compaction_boundary_repository.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/session_history_summary.dart';
import 'package:sanad_agent/evolution/models/compaction_operation_record.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';

import '../../sanad_protocol_bridge.dart';
import '../support/session_runtime_projection.dart';

/// Bounded, whole-session status projection for `get_session_status`.
///
/// This owner deliberately never reads a history page, invokes the history
/// projector, or serializes messages. It composes the session record, runtime
/// projection, whole-session summary counts, and latest visible compaction so
/// polling observers pay only for bounded state.
class SessionStatusHandler {
  final SessionManager _sessionManager;
  final SanadProtocolBridge _bridge;
  final CompactionBoundaryRepository? _compactionBoundaries;
  final SessionRuntimeProjection _runtimeProjection;

  SessionStatusHandler({
    required SessionManager sessionManager,
    required SanadProtocolBridge bridge,
    SessionRunOrchestrator? orchestrator,
    RuntimeRecoveryService? runtimeRecovery,
    PersistedRuntimeStateRepository? persistedState,
    ThinkingSelectionResolver? thinkingSelectionResolver,
    ThinkingRoutePreferenceStore? thinkingPreferenceStore,
    CompactionBoundaryRepository? compactionBoundaries,
  }) : _sessionManager = sessionManager,
       _bridge = bridge,
       _compactionBoundaries = compactionBoundaries,
       _runtimeProjection = SessionRuntimeProjection(
         sessionManager: sessionManager,
         orchestrator: orchestrator,
         runtimeRecovery: runtimeRecovery,
         persistedState: persistedState,
         thinkingSelectionResolver: thinkingSelectionResolver,
         thinkingPreferenceStore: thinkingPreferenceStore,
       );

  Map<String, dynamic> buildStatusEnvelope(CanonicalEvent event) {
    final requestId = event.payload['request_id'];
    final sessionId =
        (event.sessionId ?? event.payload['session_id']?.toString())
            ?.trim() ??
        '';
    if (sessionId.isEmpty) {
      return _bridge.buildAgentEventEnvelope(
        CanonicalEvent(
          type: 'error',
          payload: {
            'request_id': requestId,
            'code': 'invalid_request',
            'message': 'session_id is required',
          },
        ),
      );
    }

    final session = _sessionManager.getSessionRecord(sessionId);
    final pending = _runtimeProjection.pendingPermissionRequest(sessionId);
    final inFlight = _sessionManager.getInFlightSnapshot(sessionId);
    final runtimeNotice = _runtimeProjection.runtimeNotice(sessionId);
    final executionSnapshot = _runtimeProjection
        .executionSnapshot(sessionId)
        .toPayload();
    final historyProjection = session == null
        ? SessionHistoryStatusProjection.empty()
        : _sessionManager.projectStatusHistory(
            sessionId,
            _compactionBoundaries?.listLifecycleForSession(sessionId) ??
                const <CompactionOperationRecord>[],
          );
    final summary = historyProjection.summary;
    final compaction = historyProjection.latestCompaction;

    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.sessionStatus,
        sessionId: sessionId,
        payload: {
          'request_id': requestId,
          'session_id': sessionId,
          if (session != null)
            ..._runtimeProjection.sessionPayloadFor(
              session: session,
              sessionMetadata: _sessionManager.getSessionMetadata(sessionId),
            ),
          'execution_snapshot': executionSnapshot,
          'in_flight': inFlight,
          'runtime_notice': ?runtimeNotice,
          'pending_permission_request': pending,
          'summary': summary.toPayload(),
          'message_count': summary.messageCount,
          if (compaction != null)
            'compaction': {
              'compaction_id': compaction.compactionId,
              'status': compaction.status.wireValue,
              'trigger': compaction.trigger.wireValue,
            },
        },
      ),
    );
  }
}
