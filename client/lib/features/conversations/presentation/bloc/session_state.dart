import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:equatable/equatable.dart';
import 'package:sanad_client/features/conversations/domain/models/session_attention_state.dart';
import 'package:sanad_client/features/conversations/domain/models/session_route_snapshot.dart';

class SessionState extends Equatable {
  final Session? selectedSession;
  final Map<String, List<Session>> agentSessions;
  final Map<String, bool> loadingSessions;
  final Map<String, Set<String>> processingSessionIds;
  final Map<String, Set<String>> suspendedSessionIds;
  final Map<String, Map<String, SessionAttentionState>> attentionStates;
  final Map<String, Map<String, SessionRouteSnapshot>> routeSnapshots;
  final String? error;

  const SessionState({
    this.selectedSession,
    this.agentSessions = const {},
    this.loadingSessions = const {},
    this.processingSessionIds = const {},
    this.suspendedSessionIds = const {},
    this.attentionStates = const {},
    this.routeSnapshots = const {},
    this.error,
  });

  SessionState copyWith({
    Session? selectedSession,
    bool clearSelectedSession = false,
    Map<String, List<Session>>? agentSessions,
    Map<String, bool>? loadingSessions,
    Map<String, Set<String>>? processingSessionIds,
    Map<String, Set<String>>? suspendedSessionIds,
    Map<String, Map<String, SessionAttentionState>>? attentionStates,
    Map<String, Map<String, SessionRouteSnapshot>>? routeSnapshots,
    String? error,
    bool clearError = false,
  }) {
    return SessionState(
      selectedSession: clearSelectedSession ? null : selectedSession ?? this.selectedSession,
      agentSessions: agentSessions ?? this.agentSessions,
      loadingSessions: loadingSessions ?? this.loadingSessions,
      processingSessionIds: processingSessionIds ?? this.processingSessionIds,
      suspendedSessionIds: suspendedSessionIds ?? this.suspendedSessionIds,
      attentionStates: attentionStates ?? this.attentionStates,
      routeSnapshots: routeSnapshots ?? this.routeSnapshots,
      error: clearError ? null : error ?? this.error,
    );
  }

  bool isSessionProcessing(String deviceId, String sessionId) =>
      processingSessionIds[deviceId]?.contains(sessionId) ?? false;
  bool hasPendingSuspension(String deviceId, String sessionId) =>
      suspendedSessionIds[deviceId]?.contains(sessionId) ?? false;
  SessionAttentionState? attentionStateFor(String deviceId, String sessionId) => attentionStates[deviceId]?[sessionId];
  SessionRouteSnapshot? routeSnapshotFor(String deviceId, String sessionId) => routeSnapshots[deviceId]?[sessionId];

  @override
  List<Object?> get props => [
    selectedSession,
    agentSessions,
    loadingSessions,
    processingSessionIds,
    suspendedSessionIds,
    attentionStates,
    routeSnapshots,
    error,
  ];
}

/// One conversation's notification switch bookkeeping.
///
/// [confirmed] is the Agent's last reported or accepted raw metadata value,
/// kept apart from the optimistic projection so a refusal restores the true
/// value. [tail] serializes requests, and [pending] counts the requests still
/// in flight so only the last one settles the projection.
class SessionNotificationSwitchState {
  Object? confirmed;
  bool hasConfirmed = false;
  Future<void> tail = Future<void>.value();
  int pending = 0;
}
