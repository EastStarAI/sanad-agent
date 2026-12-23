import 'package:equatable/equatable.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/runtime_notice.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';

enum SessionAttentionVisualState {
  userQuestionOrPermission,
  blockedOrFatal,
  waiting,
  stopping,
  runningOrResuming,
  queued,
  normal,
}

class SessionAttentionState extends Equatable {
  final String sessionId;
  final SessionExecutionSnapshot executionSnapshot;
  final RuntimeNotice? runtimeNotice;
  final DeviceSuspendedRequest? pendingSuspendedRequest;
  final List<DeviceSuspendedRequest> pendingSuspendedRequests;

  /// Whether [pendingSuspendedRequests] reflects a complete snapshot.
  ///
  /// False for a session known only from the list: an empty list then means
  /// "not loaded", not "nothing pending".
  final bool pendingStateKnown;

  SessionAttentionState({
    required this.sessionId,
    required this.executionSnapshot,
    required this.runtimeNotice,
    DeviceSuspendedRequest? pendingSuspendedRequest,
    List<DeviceSuspendedRequest> pendingSuspendedRequests = const [],
    this.pendingStateKnown = false,
  }) : pendingSuspendedRequests = pendingSuspendedRequests.isNotEmpty
           ? List.unmodifiable(pendingSuspendedRequests)
           : (pendingSuspendedRequest != null ? List.unmodifiable([pendingSuspendedRequest]) : const []),
       pendingSuspendedRequest = pendingSuspendedRequest ?? pendingSuspendedRequests.firstOrNull;

  String get attentionRevision => [
    'execution:${executionSnapshot.revision}',
    'notice:${runtimeNotice?.requestId ?? '-'}:${runtimeNotice?.status ?? '-'}',
    'permission:${pendingSuspendedRequests.isEmpty ? '-' : pendingSuspendedRequests.map((r) => r.requestId).join(',')}',
    'pending-known:${pendingStateKnown ? 1 : 0}',
  ].join('|');

  SessionAttentionVisualState get visualState {
    if (pendingSuspendedRequests.isNotEmpty) {
      return SessionAttentionVisualState.userQuestionOrPermission;
    }
    if (executionSnapshot.state == SessionExecutionState.blocked ||
        runtimeNotice?.isBlocked == true ||
        runtimeNotice?.isFatal == true) {
      return SessionAttentionVisualState.blockedOrFatal;
    }
    if (executionSnapshot.state == SessionExecutionState.waiting || runtimeNotice?.isWaiting == true) {
      return SessionAttentionVisualState.waiting;
    }
    return switch (executionSnapshot.state) {
      SessionExecutionState.stopping => SessionAttentionVisualState.stopping,
      SessionExecutionState.running || SessionExecutionState.resuming => SessionAttentionVisualState.runningOrResuming,
      SessionExecutionState.queued => SessionAttentionVisualState.queued,
      SessionExecutionState.idle ||
      SessionExecutionState.waiting ||
      SessionExecutionState.blocked => SessionAttentionVisualState.normal,
    };
  }

  @override
  List<Object?> get props => [
    sessionId,
    executionSnapshot,
    runtimeNotice,
    pendingSuspendedRequest,
    pendingSuspendedRequests,
    pendingStateKnown,
  ];
}
