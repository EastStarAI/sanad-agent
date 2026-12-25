import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/core/provider_usage/provider_usage_service.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_route_preference_store.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_selection_resolver.dart';
import 'package:sanad_agent/evolution/db/compaction_boundary_repository.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/session_route_transition_repository.dart';
import 'package:sanad_agent/evolution/db/session_history_summary.dart';
import 'package:sanad_agent/evolution/models/compaction_operation_record.dart';
import 'package:sanad_agent/evolution/models/session_route_transition.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';

import '../../sanad_protocol_bridge.dart';
import '../support/session_provider_usage_projection.dart';
import '../support/session_runtime_projection.dart';
import '../../protocol/failed_turn_event_projection.dart';

/// Bounded, whole-session status projection for `get_session_status`.
///
/// This owner deliberately never reads a history page, invokes the history
/// projector, or serializes messages. It composes the session record, runtime
/// projection, whole-session summary counts, latest visible compaction, and
/// the optional latest display-only failed-turn descriptor.
class SessionStatusHandler {
  final SessionManager _sessionManager;
  final SanadProtocolBridge _bridge;
  final CompactionBoundaryRepository? _compactionBoundaries;
  final SessionRouteTransitionRepository? _routeTransitions;
  final ProviderUsageService? _usageService;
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
    SessionRouteTransitionRepository? routeTransitions,
    ProviderUsageService? usageService,
    PlatformRuntimeBridge? runtimeBridge,
  }) : _sessionManager = sessionManager,
       _bridge = bridge,
       _compactionBoundaries = compactionBoundaries,
       _routeTransitions = routeTransitions,
       _usageService = usageService,
       _runtimeProjection = SessionRuntimeProjection(
         sessionManager: sessionManager,
         orchestrator: orchestrator,
         runtimeRecovery: runtimeRecovery,
         persistedState: persistedState,
         thinkingSelectionResolver: thinkingSelectionResolver,
         thinkingPreferenceStore: thinkingPreferenceStore,
         runtimeBridge: runtimeBridge,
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
    final sessionMetadata = session == null
        ? null
        : _sessionManager.getSessionMetadata(sessionId);
    // Explicit CLI enrichment: `show` asks for the persisted metadata reading
    // and its source marker. Plain status reads stay byte-identical and never
    // claim a source. The status path still reads only session metadata and
    // never decodes message rows.
    final includePersistedContext =
        event.payload['include_persisted_context'] == true;
    final persistedContextUsage =
        session != null && includePersistedContext
        ? persistedContextUsageFor(sessionMetadata)
        : null;
    final pendingRequests = _runtimeProjection.pendingPermissionRequests(
      sessionId,
    );
    final pending = pendingRequests.isEmpty ? null : pendingRequests.first;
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
    final summary = historyProjection.summary.withExtraRows(
      session == null
          ? 0
          : historyProjection.visibleCompactionCount +
                _visibleForkMarkerCount(session) +
                _visibleAutoFailoverNoticeCount(sessionId),
    );
    final compaction = historyProjection.latestCompaction;
    final latestFailedTurn = historyProjection.latestFailedTurn;
    final latestFailedTurnPayload = latestFailedTurn == null
        ? null
        : FailedTurnEventProjection.payload(
            message: latestFailedTurn,
            id:
                latestFailedTurn.metadata?['message_id']?.toString() ??
                'latest_failed_turn',
            sessionId: sessionId,
          );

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
              sessionMetadata: sessionMetadata,
              metadataOverrides: includePersistedContext
                  ? {'context_usage': ?persistedContextUsage}
                  : null,
            ),
          if (persistedContextUsage != null) ...{
            'context_usage': persistedContextUsage,
            'context_usage_source': persistedContextUsageSource,
          },
          'execution_snapshot': executionSnapshot,
          'in_flight': inFlight,
          'runtime_notice': ?runtimeNotice,
          'pending_permission_request': pending,
          'pending_permission_requests': pendingRequests,
          'summary': summary.toPayload(),
          'message_count': summary.messageCount,
          'failed_turns': historyProjection.failedTurnCount,
          'latest_failed_turn': ?latestFailedTurnPayload,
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

  /// Status envelope with optional explicit CLI usage enrichment.
  ///
  /// The plain [buildStatusEnvelope] path performs zero provider I/O. Only a
  /// request carrying `include_usage: true` resolves the known session's
  /// authoritative provider route and attaches the daemon's allowlisted
  /// `provider_usage` projection. An unknown session or an error envelope is
  /// returned unchanged, so an unknown id never triggers a provider read.
  Future<Map<String, dynamic>> buildStatusEnvelopeAsync(
    CanonicalEvent event,
  ) async {
    final envelope = buildStatusEnvelope(event);
    if (event.payload['include_usage'] != true) return envelope;
    final sessionId =
        (event.sessionId ?? event.payload['session_id']?.toString())?.trim() ??
        '';
    if (sessionId.isEmpty) return envelope;
    if (_sessionManager.getSessionRecord(sessionId) == null) return envelope;
    final payload = envelope['payload'];
    if (payload is! Map) return envelope;
    final usage = await projectSessionProviderUsage(
      usageService: _usageService,
      sessionPayload: Map<String, dynamic>.from(payload),
    );
    if (usage == null) return envelope;
    return {
      ...envelope,
      'payload': {...Map<String, dynamic>.from(payload), 'provider_usage': usage},
    };
  }

  /// History renders one fork marker when the session carries fork identity;
  /// the marker always lands on the tail page when no copied prefix row exists.
  int _visibleForkMarkerCount(SessionState session) {
    if (session.forkSequence <= 0 ||
        session.forkedFromMessageId == null ||
        session.forkedFromTurnId == null) {
      return 0;
    }
    return 1;
  }

  /// History renders automatic-failover notices only; an anchored notice lives
  /// on its anchor page and a legacy unresolvable one on the tail page, so each
  /// transition is visible once in whole-session history.
  int _visibleAutoFailoverNoticeCount(String sessionId) {
    return _routeTransitions
            ?.findForSession(sessionId)
            .where(
              (transition) =>
                  transition.source == SessionRouteSource.autoFailover,
            )
            .length ??
        0;
  }
}
