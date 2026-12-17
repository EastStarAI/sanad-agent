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

/// Validates that [deliveredAt] is the root turn row for [requestId] carrying
/// exactly [expectedIds] in admitted order.
void requireRootSteerAttachmentRow(
  Message deliveredAt, {
  required String requestId,
  required List<String> expectedIds,
}) {
  final identity = MessageHistoryIdentity.read(deliveredAt);
  if (!MessageHistoryIdentity.isRootUser(deliveredAt) ||
      identity.inputKind != MessageHistoryIdentity.rootTurn ||
      identity.requestId != requestId) {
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
