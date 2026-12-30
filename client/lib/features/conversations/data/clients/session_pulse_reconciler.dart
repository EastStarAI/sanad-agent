import 'dart:async';

import 'package:sanad_client/features/conversations/data/transport/command_response_errors.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_command_gateway.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_request_id.dart';
import 'package:sanad_client/features/conversations/domain/diagnostics/conversation_latency_trace.dart';
import 'package:sanad_client/features/conversations/domain/models/background_task_source.dart';
import 'package:sanad_client/features/conversations/domain/models/background_task_state.dart';
import 'package:sanad_client/features/conversations/domain/models/session_attention_state.dart';
import 'package:sanad_client/features/conversations/domain/stores/device_conversation_store.dart';

/// Reconciles a sidebar row that still shows the working pulse while the
/// connection stays up and the last live event was missed.
///
/// One timer exists only while at least one row pulses. Each tick reads only
/// those rows, at most one bounded per-session read per stale signal
/// (`get_session_status` for a running turn, `get_background_tasks` for a
/// running background count). A failed read, an omitted page, or time alone
/// never clears the pulse, and an answer older than a summary applied meanwhile
/// is discarded.
class SessionPulseReconciler {
  static const Duration interval = Duration(seconds: 20);
  static const int _backgroundReadLimit = 1;

  final DeviceConversationStore _store;
  final ConversationCommandGateway? Function() _gateway;
  final bool Function() _supportsBackgroundTasks;
  late final StreamSubscription<Map<String, SessionAttentionState>> _subscription;
  bool _checking = false;
  String? _requestId;

  bool ownsRequest(String? id) => id != null && id == _requestId;
  Timer? _timer;
  bool _disposed = false;

  SessionPulseReconciler({
    required DeviceConversationStore store,
    required ConversationCommandGateway? Function() gateway,
    required bool Function() supportsBackgroundTasks,
  }) : _store = store,
       _gateway = gateway,
       _supportsBackgroundTasks = supportsBackgroundTasks {
    _subscription = store.attentionStates.listen((_) => syncTimer());
    syncTimer();
  }

  bool get _hasPulsingRow =>
      _store.currentAttentionStates.values.any((state) => state.showsWorkingPulse);

  void syncTimer() {
    if (_disposed) return;
    if (_gateway()?.isConnected == true && _hasPulsingRow) {
      _timer ??= Timer.periodic(interval, (_) => unawaited(_check()));
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  Future<void> _check() async {
    final gateway = _gateway();
    if (_disposed || _checking || gateway == null || !gateway.isConnected) return;
    _checking = true;
    try {
      final pulsing = _store.currentAttentionStates.values.where((state) => state.showsWorkingPulse);
      for (final row in pulsing) {
        if (_disposed || !identical(_gateway(), gateway) || !gateway.isConnected) break;
        final id = row.sessionId;
        final attention = _store.attentionStateFor(id);
        if (!attention.showsWorkingPulse) continue;
        if (attention.executionSnapshot.isExecuting) await _reconcileExecution(gateway, id);
        if (_disposed || !identical(_gateway(), gateway) || !gateway.isConnected) break;
        final current = _store.attentionStateFor(id);
        if (current.showsWorkingPulse && current.backgroundSummary.running > 0 && _supportsBackgroundTasks()) {
          await _reconcileBackground(gateway, id);
        }
      }
    } finally {
      _checking = false;
      syncTimer();
    }
  }

  /// Reads the session's authoritative background counts and applies them when
  /// no summary was applied since the request (a newer live event wins).
  Future<void> _reconcileBackground(ConversationCommandGateway gateway, String sessionId) async {
    try {
      final version = _store.backgroundSummaryVersionFor(sessionId);
      final requestId = _requestId = generateConversationRequestId();
      final result = await gateway.request(
        command: 'get_background_tasks',
        payload: {
          'request_id': requestId,
          'session_id': sessionId,
          'limit': _backgroundReadLimit,
        },
        requestId: requestId,
      );
      if (_disposed || !identical(_gateway(), gateway) || result == null || responseError(result) != null) return;
      final payload = responsePayload(result);
      if (payload['session_id'] != sessionId || payload['live'] is! List) return;
      final list = agentBackgroundTaskListFromJson(payload);
      if (list == null || list.live.length != (payload['live'] as List).length) return;
      final running = list.live.where((task) => task.state == BackgroundTaskState.running).length;
      final awaiting = list.live.where((task) => task.state == BackgroundTaskState.awaitingUser).length;
      if (_store.backgroundSummaryVersionFor(sessionId) != version) return;
      _store.applyBackgroundTaskSummary(sessionId, {'running': running, 'awaiting': awaiting});
    } catch (_) {
      // A failed read never clears the pulse.
    } finally {
      _requestId = null;
    }
  }

  Future<void> _reconcileExecution(ConversationCommandGateway gateway, String sessionId) async {
    try {
      final requestId = _requestId = generateConversationRequestId();
      final result = await gateway.request(
        command: 'get_session_status',
        payload: {'request_id': requestId, 'session_id': sessionId},
        requestId: requestId,
      );
      if (_disposed || !identical(_gateway(), gateway) || result == null || responseError(result) != null) return;
      final snapshot = responsePayload(result)['execution_snapshot'];
      if (snapshot is! Map) return;
      final payload = Map<String, dynamic>.from(snapshot);
      if (payload['session_id']?.toString() != sessionId) return;
      _store.hydrateExecutionSnapshot(
        payload,
        sessionId: sessionId,
        source: ExecutionApplySource.reconciliation,
      );
    } catch (_) {
      // A failed read never clears the pulse.
    } finally {
      _requestId = null;
    }
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    unawaited(_subscription.cancel());
  }
}
