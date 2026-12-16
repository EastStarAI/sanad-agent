import 'package:equatable/equatable.dart';

/// Outcomes of the daemon's atomic pending-steer send-now transition.
enum PendingSteerSendNowOutcome {
  promoted,
  alreadyDelivered,
  alreadyCancelled,
  notFound,
  error;

  static PendingSteerSendNowOutcome fromWire(Object? value) {
    return switch (value?.toString()) {
      'promoted' => PendingSteerSendNowOutcome.promoted,
      'already_delivered' => PendingSteerSendNowOutcome.alreadyDelivered,
      'already_cancelled' => PendingSteerSendNowOutcome.alreadyCancelled,
      'not_found' => PendingSteerSendNowOutcome.notFound,
      'error' => PendingSteerSendNowOutcome.error,
      _ => throw FormatException('Unknown pending steer send-now outcome: $value'),
    };
  }
}

class PromotedSteerEntry extends Equatable {
  final String messageId;
  final String turnId;
  final String requestId;
  final String role;
  final String inputKind;
  final bool replayEligible;

  const PromotedSteerEntry({
    required this.messageId,
    required this.turnId,
    required this.requestId,
    this.role = 'user',
    this.inputKind = 'root_turn',
    this.replayEligible = true,
  });

  factory PromotedSteerEntry.fromJson(Map<String, dynamic> json) {
    return PromotedSteerEntry(
      messageId: json['message_id']?.toString() ?? '',
      turnId: json['turn_id']?.toString() ?? '',
      requestId: json['request_id']?.toString() ?? '',
      role: json['role']?.toString() ?? 'user',
      inputKind: json['input_kind']?.toString() ?? 'root_turn',
      replayEligible: json['replay_eligible'] == true,
    );
  }

  @override
  List<Object?> get props => [messageId, turnId, requestId, role, inputKind, replayEligible];
}

/// Authoritative `session.pending_steer_send_now_result` payload.
class PendingSteerSendNowResult extends Equatable {
  final String requestId;
  final String sessionId;
  final String targetMessageId;
  final PendingSteerSendNowOutcome outcome;
  final String? interruptedTurnId;
  final List<String> stoppedToolCallIds;
  final List<PromotedSteerEntry> promoted;
  final String? errorCode;
  final String? errorMessage;

  const PendingSteerSendNowResult({
    required this.requestId,
    required this.sessionId,
    required this.targetMessageId,
    required this.outcome,
    this.interruptedTurnId,
    this.stoppedToolCallIds = const [],
    this.promoted = const [],
    this.errorCode,
    this.errorMessage,
  });

  factory PendingSteerSendNowResult.fromJson(Map<String, dynamic> json) {
    final sessionId = json['session_id']?.toString().trim() ?? '';
    if (sessionId.isEmpty) {
      throw const FormatException('Pending steer send-now result requires session_id.');
    }
    final error = json['error'];
    final errorMap = error is Map ? error : const {};
    final promotedRaw = json['promoted'];
    final promoted = promotedRaw is List
        ? promotedRaw
              .whereType<Map>()
              .map((entry) => PromotedSteerEntry.fromJson(Map<String, dynamic>.from(entry)))
              .toList(growable: false)
        : const <PromotedSteerEntry>[];
    final stoppedRaw = json['stopped_tool_call_ids'];
    final stopped = stoppedRaw is List
        ? stoppedRaw.map((id) => id.toString()).where((id) => id.isNotEmpty).toList(growable: false)
        : const <String>[];
    return PendingSteerSendNowResult(
      requestId: json['request_id']?.toString().trim() ?? '',
      sessionId: sessionId,
      targetMessageId: json['target_message_id']?.toString().trim() ?? '',
      outcome: PendingSteerSendNowOutcome.fromWire(json['outcome']),
      interruptedTurnId: _optionalText(json['interrupted_turn_id']),
      stoppedToolCallIds: stopped,
      promoted: promoted,
      errorCode: _optionalText(errorMap['code']),
      errorMessage: _optionalText(errorMap['message']),
    );
  }

  static String? _optionalText(Object? value) {
    final text = value?.toString().trim();
    return text == null || text.isEmpty ? null : text;
  }

  @override
  List<Object?> get props => [
    requestId,
    sessionId,
    targetMessageId,
    outcome,
    interruptedTurnId,
    stoppedToolCallIds,
    promoted,
    errorCode,
    errorMessage,
  ];
}
