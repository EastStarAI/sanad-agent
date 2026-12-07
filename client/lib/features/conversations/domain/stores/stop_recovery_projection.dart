import 'dart:async';

import 'package:sanad_client/features/conversations/domain/models/stop_draft_recovery.dart';
import 'package:sanad_client/features/conversations/domain/models/stop_recovery_ack_result.dart';

/// Owns the stop-recovery broadcast channels of a device conversation.
///
/// A Stop or restart outcome and its correlated acknowledgement answer are
/// daemon lifecycle signals, not timeline rows: they carry no bytes and the
/// draft owner is their only consumer, so this owner only relays them. The host
/// store keeps the projection that recovers pending steers and clears the
/// daemon-cancelled queue.
class StopRecoveryProjection {
  final StreamController<StopDraftRecovery> _recoveries =
      StreamController<StopDraftRecovery>.broadcast();
  final StreamController<StopRecoveryAckResult> _ackResults =
      StreamController<StopRecoveryAckResult>.broadcast();

  Stream<StopDraftRecovery> get recoveries => _recoveries.stream;
  Stream<StopRecoveryAckResult> get ackResults => _ackResults.stream;

  /// Publishes one durable Stop/restart outcome to its single owner.
  void publish(StopDraftRecovery recovery) {
    if (!_recoveries.isClosed) _recoveries.add(recovery);
  }

  /// Forwards the correlated acknowledgement answer to its single owner.
  void publishAckResult(StopRecoveryAckResult result) {
    if (!_ackResults.isClosed) _ackResults.add(result);
  }

  void dispose() {
    unawaited(_recoveries.close());
    unawaited(_ackResults.close());
  }
}
