import 'package:flutter/foundation.dart';

import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';

/// One answer to a suspended request, carried unchanged from the composer to
/// the response command.
///
/// It is the single place that names the wire fields of an answer, so no caller
/// repeats them and [skip] alone decides what leaving a request unanswered
/// means for each request kind.
@immutable
class SuspendedRequestResponse {
  const SuspendedRequestResponse({
    required this.allow,
    this.scope,
    this.decision,
    this.comment,
    this.answer,
    this.secretValues,
    this.elicitationAction,
    this.elicitationContent,
  });

  /// Leaves [request] unanswered.
  ///
  /// A permission, question, or secret is an explicit refusal (`decision:
  /// skip`) that never runs the tool. A connector elicitation is different:
  /// the Agent requires an accept, decline, or cancel action, and decline is
  /// the same "no answer" the card's own dismiss means.
  factory SuspendedRequestResponse.skip(DeviceSuspendedRequest request) =>
      SuspendedRequestResponse(
        allow: false,
        decision: 'skip',
        elicitationAction: request.isElicitationRequest ? 'decline' : null,
      );

  final bool allow;
  final String? scope;
  final String? decision;
  final String? comment;
  final String? answer;
  final Map<String, String>? secretValues;
  final String? elicitationAction;
  final Map<String, dynamic>? elicitationContent;
}
