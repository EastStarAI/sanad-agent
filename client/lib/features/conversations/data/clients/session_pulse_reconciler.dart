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
  final Set<String> _inFlight = {};
  Timer? _timer;
  bool _disposed = false;

  SessionPulseReconciler({
    required DeviceConversationStore store,
    required ConversationCommandGateway? Function() gateway,
    required bool Function() supportsBackgroundTasks,
  }) : _store = store,
       _gateway = gateway,
       _supportsBackgroundTasks = supportsBackgroundTasks {
    _subscription = store.attentionStates.listen((_) => _syncTimer());
    _syncTimer();
  }

  bool get _hasPulsingRow =>
      _store.currentAttentionStates.values.any((state) => state.showsWorkingPulse);

  void _syncTimer() {
    if (_disposed) return;
    if (_hasPulsingRow) {
      _timer ??= Timer.periodic(interval, (_) => _check());
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  void _check() {
    if (_disposed) return;
    final pulsing = _store.currentAttentionStates.values
        .where((state) => state.showsWorkingPulse)
        .toList(growable: false);
    if (pulsing.isEmpty) {
      _syncTimer();
      return;
    }
    for (final attention in pulsing) {
      if (attention.executionSnapshot.isExecuting) {
        unawaited(_reconcileExecution(attention.sessionId));
      }
      if (attention.backgroundSummary.running > 0) {
        unawaited(reconcileBackground(attention.sessionId));
      }
    }
  }

  /// Reads the session's authoritative background counts and applies them when
  /// no summary was applied since the request (a newer live event wins).
  Future<void> reconcileBackground(String sessionId) async {
    if (_disposed || !_supportsBackgroundTasks()) return;
    final gateway = _gateway();
    if (gateway == null || !gateway.isConnected) return;
    final key = 'background:$sessionId';
    if (!_inFlight.add(key)) return;
    try {
      final version = _store.backgroundSummaryVersionFor(sessionId);
      final requestId = generateConversationRequestId();
      final result = await gateway.request(
        command: 'get_background_tasks',
        payload: {
          'request_id': requestId,
          'session_id': sessionId,
          'limit': _backgroundReadLimit,
        },
        requestId: requestId,
      );
      if (result == null || responseError(result) != null) return;
      final list = agentBackgroundTaskListFromJson(responsePayload(result));
      if (list == null) return;
      final running = list.live.where((task) => task.state == BackgroundTaskState.running).length;
      final awaiting = list.live.where((task) => task.state == BackgroundTaskState.awaitingUser).length;
      if (_store.backgroundSummaryVersionFor(sessionId) != version) return;
      _store.applyBackgroundTaskSummary(sessionId, {'running': running, 'awaiting': awaiting});
    } catch (_) {
      // A failed read never clears the pulse.
    } finally {
      _inFlight.remove(key);
    }
  }

  Future<void> _reconcileExecution(String sessionId) async {
    if (_disposed) return;
    final gateway = _gateway();
    if (gateway == null || !gateway.isConnected) return;
    final key = 'execution:$sessionId';
    if (!_inFlight.add(key)) return;
    try {
      final requestId = generateConversationRequestId();
      final result = await gateway.request(
        command: 'get_session_status',
        payload: {'request_id': requestId, 'session_id': sessionId},
        requestId: requestId,
      );
      if (result == null || responseError(result) != null) return;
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
      _inFlight.remove(key);
    }
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    unawaited(_subscription.cancel());
  }
}
