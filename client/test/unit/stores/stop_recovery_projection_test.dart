import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/stop_draft_recovery.dart';
import 'package:sanad_client/features/conversations/domain/models/stop_recovery_ack_result.dart';
import 'package:sanad_client/features/conversations/domain/stores/stop_recovery_projection.dart';

void main() {
  const recovery = StopDraftRecovery(
    sessionId: 'session-1',
    stopRequestId: 'stop-1',
    inputs: [],
  );
  const acknowledged = StopRecoveryAckResult(
    sessionId: 'session-1',
    stopRequestId: 'stop-1',
    acknowledged: true,
  );

  test('relays both stop-recovery signals and closes both streams on dispose', () async {
    final projection = StopRecoveryProjection();
    final recoveries = <StopDraftRecovery>[];
    final acknowledgements = <StopRecoveryAckResult>[];
    final recoveryClosed = Completer<void>();
    final acknowledgementClosed = Completer<void>();
    projection.recoveries.listen(recoveries.add, onDone: recoveryClosed.complete);
    projection.ackResults.listen(
      acknowledgements.add,
      onDone: acknowledgementClosed.complete,
    );

    projection.publish(recovery);
    projection.publishAckResult(acknowledged);
    await Future<void>.delayed(Duration.zero);

    expect(recoveries, [recovery]);
    expect(acknowledgements, [acknowledged]);

    projection.dispose();
    await recoveryClosed.future;
    await acknowledgementClosed.future;

    // A late daemon signal after disposal is dropped instead of throwing.
    projection.publish(recovery);
    projection.publishAckResult(acknowledged);
    await Future<void>.delayed(Duration.zero);
    expect(recoveries, hasLength(1));
    expect(acknowledgements, hasLength(1));
  });
}
