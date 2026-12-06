import 'package:equatable/equatable.dart';

/// One opaque re-admission grant the daemon minted for an acknowledged Stop.
///
/// The client never learns the source admission id: it only echoes
/// [grantId] and the attachment ids it still shows, and the daemon resolves
/// the rest under the authenticated session and actor.
class RecoveryGrantAssignment extends Equatable {
  final String grantId;
  final List<String> attachmentIds;

  const RecoveryGrantAssignment({
    required this.grantId,
    required this.attachmentIds,
  });

  static RecoveryGrantAssignment? tryParse(Object? value) {
    if (value is! Map) return null;
    final grantId = value['grant_id']?.toString().trim() ?? '';
    final rawIds = value['attachment_ids'];
    if (grantId.isEmpty || rawIds is! List) return null;
    final attachmentIds = rawIds
        .map((id) => id?.toString().trim() ?? '')
        .where((id) => id.isNotEmpty)
        .toList(growable: false);
    if (attachmentIds.isEmpty) return null;
    return RecoveryGrantAssignment(grantId: grantId, attachmentIds: attachmentIds);
  }

  @override
  List<Object?> get props => [grantId, attachmentIds];
}

/// Correlated answer to `session.stop_recovery_ack`.
///
/// [acknowledged] is false only when the daemon refused the presented actor or
/// the outcome was already claimed by another actor. The event is additive: an
/// older client never asks for it, and a lost reply is recoverable because the
/// same acknowledgement replays the same grant ids.
class StopRecoveryAckResult extends Equatable {
  final String sessionId;
  final String stopRequestId;
  final bool acknowledged;
  final List<RecoveryGrantAssignment> grants;

  const StopRecoveryAckResult({
    required this.sessionId,
    required this.stopRequestId,
    required this.acknowledged,
    this.grants = const [],
  });

  factory StopRecoveryAckResult.fromJson(Map<String, dynamic> json) {
    final sessionId = json['session_id']?.toString() ?? '';
    final stopRequestId = json['stop_request_id']?.toString() ?? '';
    if (sessionId.isEmpty || stopRequestId.isEmpty) {
      throw const FormatException(
        'Stop recovery acknowledgement requires session_id and stop_request_id.',
      );
    }
    final rawGrants = json['grants'];
    return StopRecoveryAckResult(
      sessionId: sessionId,
      stopRequestId: stopRequestId,
      acknowledged: json['acknowledged'] == true,
      grants: rawGrants is List
          ? rawGrants
                .map(RecoveryGrantAssignment.tryParse)
                .whereType<RecoveryGrantAssignment>()
                .toList(growable: false)
          : const [],
    );
  }

  @override
  List<Object?> get props => [
    sessionId,
    stopRequestId,
    acknowledged,
    grants,
  ];
}
