import '../../core/models/message.dart';
import '../db/message_history_identity.dart';

/// A delivered attachment steer row that cannot be claimed safely.
///
/// The code is a fixed, non-user-facing reason. Delivery treats it as a
/// steer-local refusal: the transaction rolls back, the steer stays pending,
/// and the active turn is allowed to answer.
class SteerAttachmentClaimException implements Exception {
  final String code;

  const SteerAttachmentClaimException(this.code);

  @override
  String toString() => 'SteerAttachmentClaimException($code)';
}

/// Validates that [deliveredAt] is the steer row for [requestId] and carries
/// exactly [expectedIds] in admitted order.
///
/// An attachment steer is only valid as its own steer row whose admission
/// identity is the steer request id. Anything else is a mismatched claim and
/// must roll back whole.
void requireSteerAttachmentRow(
  Message deliveredAt, {
  required String requestId,
  required List<String> expectedIds,
}) {
  if (!MessageHistoryIdentity.isSteer(deliveredAt) ||
      MessageHistoryIdentity.requestIdOf(deliveredAt) != requestId) {
    throw const SteerAttachmentClaimException('row_identity');
  }
  final actual = deliveredAt.attachments;
  if (actual.length != expectedIds.length) {
    throw const SteerAttachmentClaimException('row_shortfall');
  }
  for (var i = 0; i < expectedIds.length; i++) {
    if (actual[i].id != expectedIds[i]) {
      throw const SteerAttachmentClaimException('row_order');
    }
  }
}
