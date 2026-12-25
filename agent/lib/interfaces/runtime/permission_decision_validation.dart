import 'package:logging/logging.dart';

import '../../capabilities/runtime/interactive_request_answer.dart';
import '../../capabilities/secrets/secret_acquisition.dart';

class PermissionDecisionOutcome {
  final bool isSuccess;
  final String outcome;
  final String? errorCode;
  final String? errorMessage;

  const PermissionDecisionOutcome.success({this.outcome = 'resolved'})
    : isSuccess = true,
      errorCode = null,
      errorMessage = null;

  const PermissionDecisionOutcome.failure({
    required this.outcome,
    required this.errorCode,
    required this.errorMessage,
  }) : isSuccess = false;
}

/// Validates a client's answer against the kind of request it answers.
///
/// A stale, cross-kind, or malformed answer fails closed with a typed
/// outcome; the secret check logs its failure code only and never quotes a
/// submitted value.
class PermissionDecisionValidator {
  PermissionDecisionValidator._();

  static final Logger _logger = Logger('PermissionDecisionValidator');

  static PermissionDecisionOutcome? validateToolDecision(
    Map<String, dynamic> payload,
  ) {
    if (payload.containsKey('answer')) {
      return const PermissionDecisionOutcome.failure(
        outcome: 'wrong_kind',
        errorCode: 'INVALID_INTERVENTION_KIND',
        errorMessage:
            'Cannot submit an answer to an ordinary tool permission request.',
      );
    }

    if (InteractiveRequestAnswer.hasContradictoryPermissionDecision(payload)) {
      return const PermissionDecisionOutcome.failure(
        outcome: 'invalid_decision',
        errorCode: 'CONTRADICTORY_DECISION',
        errorMessage:
            'Contradictory decision: a skip cannot allow the tool to run.',
      );
    }

    final hasAllowed = payload.containsKey('allowed');
    final hasDecision = payload.containsKey('decision');

    if (!hasAllowed && !hasDecision) {
      return const PermissionDecisionOutcome.failure(
        outcome: 'wrong_kind',
        errorCode: 'INVALID_DECISION',
        errorMessage:
            'Request is a tool permission and requires an allow or deny decision.',
      );
    }

    bool? allowed;
    if (hasAllowed) {
      final rawAllowed = payload['allowed'];
      if (rawAllowed is! bool) {
        return const PermissionDecisionOutcome.failure(
          outcome: 'invalid_decision',
          errorCode: 'MALFORMED_DECISION',
          errorMessage: 'The "allowed" field must be a boolean.',
        );
      }
      allowed = rawAllowed;
    }

    String? decision;
    if (hasDecision) {
      final rawDecision = payload['decision']?.toString().toLowerCase().trim();
      if (rawDecision != 'allow' &&
          rawDecision != 'deny' &&
          rawDecision != 'skip') {
        return const PermissionDecisionOutcome.failure(
          outcome: 'invalid_decision',
          errorCode: 'MALFORMED_DECISION',
          errorMessage:
              'The "decision" field must be "allow", "deny" or "skip".',
        );
      }
      decision = rawDecision;
    }

    if (allowed != null && decision != null) {
      final decisionAllowed = decision == 'allow';
      if (allowed != decisionAllowed) {
        return PermissionDecisionOutcome.failure(
          outcome: 'invalid_decision',
          errorCode: 'CONTRADICTORY_DECISION',
          errorMessage:
              'Contradictory decision: "allowed" is $allowed but "decision" is "$decision".',
        );
      }
    }

    return null;
  }

  static PermissionDecisionOutcome? validateClarificationDecision(
    Map<String, dynamic> payload,
  ) {
    if (!payload.containsKey('answer') &&
        InteractiveRequestAnswer.isSkipDecision(payload)) {
      return null;
    }
    if (!payload.containsKey('answer')) {
      return const PermissionDecisionOutcome.failure(
        outcome: 'wrong_kind',
        errorCode: 'INVALID_ANSWER',
        errorMessage:
            'Request is a clarification question and requires a non-empty answer.',
      );
    }
    final rawAnswer = payload['answer'];
    if (rawAnswer == null) {
      return const PermissionDecisionOutcome.failure(
        outcome: 'wrong_kind',
        errorCode: 'INVALID_ANSWER',
        errorMessage:
            'Request is a clarification question and requires a non-empty answer.',
      );
    }
    final answer = rawAnswer.toString().trim();
    if (answer.isEmpty) {
      return const PermissionDecisionOutcome.failure(
        outcome: 'wrong_kind',
        errorCode: 'INVALID_ANSWER',
        errorMessage:
            'Request is a clarification question and requires a non-empty answer.',
      );
    }
    return null;
  }

  static PermissionDecisionOutcome? validateSecretDecision(
    Map<String, dynamic> permissionPayload,
    Map<String, dynamic> decision,
  ) {
    final failure = SecretAcquisition.validate(permissionPayload, decision);
    if (failure == null) return null;
    // Typed code only: the message never quotes a submitted value.
    _logger.warning('Secret response rejected: code=${failure.code}');
    return PermissionDecisionOutcome.failure(
      outcome: failure.code == 'PERMISSION_DENIED'
          ? 'permission_denied'
          : 'invalid_decision',
      errorCode: failure.code,
      errorMessage: failure.message,
    );
  }
}
