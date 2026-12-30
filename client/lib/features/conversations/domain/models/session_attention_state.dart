import 'package:equatable/equatable.dart';
import 'package:sanad_client/features/conversations/domain/models/background_task_summary.dart';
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

  /// Whether a complete pending-ask snapshot has been reconciled for this
  /// session. A session merely present in the session list, or holding only a
  /// non-exhaustive legacy singleton, is not an authoritative snapshot.
  final bool pendingStateKnown;

  /// The Agent-reported background task counts of the session; zero on an
  /// Agent without `background_tools_v1.task_source` (no pulse).
  final BackgroundTaskSummary backgroundSummary;

  SessionAttentionState({
    required this.sessionId,
    required this.executionSnapshot,
    required this.runtimeNotice,
    DeviceSuspendedRequest? pendingSuspendedRequest,
    List<DeviceSuspendedRequest> pendingSuspendedRequests = const [],
    this.pendingStateKnown = false,
    this.backgroundSummary = BackgroundTaskSummary.zero,
  }) : pendingSuspendedRequests = pendingSuspendedRequests.isNotEmpty
             ? List.unmodifiable(pendingSuspendedRequests)
             : (pendingSuspendedRequest != null ? List.unmodifiable([pendingSuspendedRequest]) : const []),
         pendingSuspendedRequest = pendingSuspendedRequest ?? pendingSuspendedRequests.firstOrNull;

  String get attentionRevision => [
    'execution:${executionSnapshot.revision}',
    'notice:${runtimeNotice?.requestId ?? '-'}:${runtimeNotice?.status ?? '-'}',
    'permission:${pendingSuspendedRequests.isEmpty ? '-' : pendingSuspendedRequests.map((r) => r.requestId).join(',')}',
    'pending_known:${pendingStateKnown ? 1 : 0}',
    'background:${backgroundSummary.running}/${backgroundSummary.awaiting}',
  ].join('|');

  /// A stopped conversation with a running background task shows the working
  /// pulse in the sidebar; a question or permission keeps its own indicator
  /// because it already owns [visualState], and a running turn stays as today.
  bool get showsBackgroundPulse =>
      visualState == SessionAttentionVisualState.normal && backgroundSummary.running > 0;

  /// Whether the sidebar row draws the working pulse: a running/resuming turn
  /// or a stopped conversation with a running background task.
  bool get showsWorkingPulse =>
      visualState == SessionAttentionVisualState.runningOrResuming || showsBackgroundPulse;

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
    backgroundSummary,
  ];
}
