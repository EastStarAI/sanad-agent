import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/core/provider_runtime/recovery_notice_copy.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_notice.dart';
import 'package:sanad_agent/core/provider_thinking/session_route_thinking_control.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_route_preference_store.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_selection_resolver.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/models/session_execution_snapshot.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/engine/runtime/compaction_failure_notice.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:sanad_agent/interfaces/session_payload_builder.dart';

/// Source marker emitted beside an explicitly requested persisted context reading.
const String persistedContextUsageSource = 'persisted_metadata';

/// Returns the persisted session-metadata `context_usage` map, or null when the
/// metadata carries none.
///
/// This is the only source an explicitly persisted context request may trust:
/// `SessionHistoryProjector._latestContextUsage` can derive a value from an
/// assistant message row, which is not the persisted reading.
Map<String, dynamic>? persistedContextUsageFor(
  Map<String, dynamic>? sessionMetadata,
) {
  final persisted = sessionMetadata?['context_usage'];
  return persisted is Map ? Map<String, dynamic>.from(persisted) : null;
}

/// Shared runtime lookups for session projections (history and status).
///
/// Keeping these lookups in one owner means a bounded status read and a full
/// history read observe the same pending permission request, execution
/// snapshot, runtime notice, and session payload shape.
class SessionRuntimeProjection {
  final SessionManager sessionManager;
  final SessionRunOrchestrator? orchestrator;
  final RuntimeRecoveryService? runtimeRecovery;
  final PersistedRuntimeStateRepository? persistedState;
  final ThinkingSelectionResolver? thinkingSelectionResolver;
  final ThinkingRoutePreferenceStore? thinkingPreferenceStore;
  final PlatformRuntimeBridge? runtimeBridge;

  const SessionRuntimeProjection({
    required this.sessionManager,
    this.orchestrator,
    this.runtimeRecovery,
    this.persistedState,
    this.thinkingSelectionResolver,
    this.thinkingPreferenceStore,
    this.runtimeBridge,
  });

  Map<String, dynamic> sessionPayloadFor({
    required SessionState session,
    Map<String, dynamic>? sessionMetadata,
    Map<String, dynamic>? metadataOverrides,
  }) {
    final resolver = thinkingSelectionResolver;
    final correction = thinkingPreferenceStore
        ?.readCorrection(session.sessionId)
        ?.toMap();
    return buildSessionPayload(
      session: session,
      sessionMetadata: sessionMetadata,
      metadataOverrides: metadataOverrides,
      thinkingControl: resolver == null
          ? null
          : resolveSessionRouteThinkingControl(
              resolver: resolver,
              session: session,
            ),
      thinkingCorrection: correction,
    );
  }

  Map<String, dynamic>? pendingPermissionRequest(String sessionId) =>
      pendingPermissionRequests(sessionId).firstOrNull;

  /// Every open waiting payload for [sessionId]: live in-memory bridge waiters
  /// first, then durable `awaiting_permission` checkpoints, deduplicated by
  /// request id. One authoritative read carries every card a fresh Client
  /// must render and answer.
  List<Map<String, dynamic>> pendingPermissionRequests(String sessionId) {
    final byId = <String, Map<String, dynamic>>{};
    for (final payload
        in runtimeBridge?.pendingPermissionRequestPayloadsForSession(
              sessionId,
            ) ??
            const <Map<String, dynamic>>[]) {
      final requestId = payload['request_id']?.toString() ?? '';
      if (requestId.isNotEmpty) byId[requestId] = payload;
    }
    for (final checkpoint in sessionManager.listSuspendedCheckpoints(
      status: 'awaiting_permission',
    )) {
      if (checkpoint.sessionId != sessionId || checkpoint.requestId.isEmpty) {
        continue;
      }
      byId.putIfAbsent(checkpoint.requestId, () => checkpoint.permissionPayload);
    }
    return byId.values.toList(growable: false);
  }

  /// Complete deduplicated list of open request ids for [sessionId], combining
  /// live in-memory bridge waiters and durable `awaiting_permission` checkpoints.
  List<String> pendingPermissionRequestIds(String sessionId) => [
    for (final payload in pendingPermissionRequests(sessionId))
      payload['request_id'].toString(),
  ];

  SessionExecutionSnapshot executionSnapshot(String sessionId) {
    return persistedState?.executionSnapshots.getSnapshot(sessionId) ??
        SessionExecutionSnapshot.virtualIdle(sessionId);
  }

  Map<String, dynamic>? runtimeNotice(String sessionId) {
    return runtimeRecovery?.activeNotice(sessionId)?.toPayload() ??
        _persistedNoticePayload(sessionId);
  }

  Map<String, dynamic>? _persistedNoticePayload(String sessionId) {
    // The durable row is readable in every composition that answers a query:
    // the explicit store wins when both are wired, and the orchestrator's
    // store answers otherwise.
    final persisted = (persistedState ?? orchestrator?.persistedState)
        ?.findNotice(sessionId);
    if (persisted == null) return null;
    // A non-recovery warning (a failed automatic compaction) is projected as
    // it was stored: it describes a degraded session that kept running, so it
    // offers no recovery action.
    if (CompactionFailureNotice.isCompactionWarning(persisted)) {
      return Map<String, dynamic>.from(persisted.toPayload());
    }
    // Every other non-cleared row is a recovery state an observer must see.
    // Narrowing this to `blocked` made a scheduled retry invisible before the
    // in-memory notice hydrated.
    if (persisted.status == 'cleared') {
      return null;
    }
    final payload = Map<String, dynamic>.from(persisted.toPayload());
    // The same Retry rule as a live or hydrated notice: a parked failure keeps
    // Retry, while a scheduled wait already owns its next attempt and must not
    // offer a manual one. Stop and Change provider stay reachable for every
    // projected recovery state.
    final status = RuntimeNoticeStatus.values.firstWhere(
      (value) => value.name == persisted.status,
      orElse: () => RuntimeNoticeStatus.blocked,
    );
    final actions = <String>{
      ...((payload['actions'] as List?) ?? const [])
          .map((e) => e.toString())
          // A row written by an older build may still carry the manual Retry
          // for a scheduled wait; the rule below is the only source of Retry.
          .where((action) => action != 'retry'),
      'stop',
      if (RecoveryNoticeCopy.retryAvailableFor(status)) 'retry',
      'change_provider',
    }.toList();
    payload['actions'] = actions;
    return payload;
  }
}
