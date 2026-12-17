import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/pending_steer_record.dart';
import 'package:sanad_client/features/conversations/domain/models/runtime_notice.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/session_route_snapshot.dart';

/// Immutable state captured by the device conversation store for restoration.
class DeviceConversationStoreSnapshot {
  final List<CanonicalEvent> messages;
  final String? currentSessionId;
  final bool isDraftSession;
  final bool isDraftProcessing;
  final String? pendingSessionRequestId;
  final Set<String> processingSessionIds;
  final DeviceSuspendedRequest? pendingSuspendedRequest;
  final RuntimeNotice? runtimeNotice;
  final Map<String, SessionExecutionSnapshot> executionSnapshots;
  final Map<String, DeviceSuspendedRequest> pendingSuspendedRequests;
  final Map<String, RuntimeNotice> runtimeNotices;
  final Map<String, SessionRouteSnapshot> routeSnapshots;
  final Map<String, Map<String, PendingSteerRecord>> pendingSteers;
  final bool historyHasMore;
  final String? historyNextCursor;
  final bool historyHasNewer;
  final String? historyNextNewerCursor;

  const DeviceConversationStoreSnapshot({
    required this.messages,
    required this.currentSessionId,
    required this.isDraftSession,
    required this.isDraftProcessing,
    required this.pendingSessionRequestId,
    required this.processingSessionIds,
    required this.pendingSuspendedRequest,
    required this.runtimeNotice,
    this.executionSnapshots = const {},
    this.pendingSuspendedRequests = const {},
    this.runtimeNotices = const {},
    this.routeSnapshots = const {},
    this.pendingSteers = const {},
    this.historyHasMore = false,
    this.historyNextCursor,
    this.historyHasNewer = false,
    this.historyNextNewerCursor,
  });
}
