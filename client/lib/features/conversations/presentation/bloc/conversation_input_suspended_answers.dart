import 'dart:convert';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/suspended_request_response.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_intervention_coordinator.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';

/// Answers server-initiated suspended requests on behalf of the composer.
///
/// Every answer travels only in the response command: no value is kept in
/// [ConversationInputState], a cache, or a log line. A failure surfaces as the
/// composer error instead of leaving a request silently pending.
mixin ConversationInputSuspendedAnswers on Cubit<ConversationInputState> {
  /// The message owner that carries the pending request.
  SessionMessagesCubit get messagesCubit;

  Future<void> approvePendingSuspendedRequest({
    required DeviceSuspendedRequest request,
    required String scope,
  }) async {
    try {
      await messagesCubit.respondToSuspendedRequest(
        request,
        SuspendedRequestResponse(allow: true, scope: scope),
      );
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
    }
  }

  Future<bool> denyPendingSuspendedRequest({
    required DeviceSuspendedRequest request,
    String? comment,
  }) async {
    try {
      return await messagesCubit.respondToSuspendedRequest(
        request,
        SuspendedRequestResponse(
          allow: false,
          scope: request.scope,
          comment: comment,
        ),
      );
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
      return false;
    }
  }

  /// Skips one waiting request without answering it and reports whether the
  /// answer left the Client, so the caller can say when it did not.
  ///
  /// [SuspendedRequestResponse.skip] owns what a skip means per kind: an
  /// explicit refusal for a permission, question, or secret, and the decline
  /// action the Agent requires for a connector elicitation.
  Future<bool> skipPendingSuspendedRequest({
    required DeviceSuspendedRequest request,
  }) async {
    if (request.toolName == 'system_ask_user' && request.questions.isNotEmpty) {
      return skipAllClarifyingQuestions(request: request);
    }
    try {
      return await messagesCubit.respondToSuspendedRequest(
        request,
        SuspendedRequestResponse.skip(request),
      );
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
      return false;
    }
  }

  /// Skips every question of a clarifying-question request with the payload
  /// the Agent expects when the user dismisses all questions.
  Future<bool> skipAllClarifyingQuestions({
    required DeviceSuspendedRequest request,
  }) async {
    final answersPayload = <Map<String, String>>[
      for (final question in request.questions)
        {
          'question': question['question']?.toString() ?? '',
          'answer': 'user skipped this questions',
        },
    ];
    try {
      return await messagesCubit.respondToSuspendedRequest(
        request,
        SuspendedRequestResponse(
          allow: true,
          answer: jsonEncode(answersPayload),
        ),
      );
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
      return false;
    }
  }

  /// Sends secret values for a `system_request_secret` form. The values go
  /// only into the response command and are never kept in Client state.
  Future<bool> submitSecretRequest({
    required DeviceSuspendedRequest request,
    required Map<String, String> values,
  }) async {
    try {
      return await messagesCubit.respondToSuspendedRequest(
        request,
        SuspendedRequestResponse(allow: true, scope: 'once', secretValues: values),
      );
    } catch (e) {
      emit(
        state.copyWith(
          error: SessionInterventionCoordinator.secretSafeError(e, values),
        ),
      );
      return false;
    }
  }

  /// Sends a server-initiated MCP elicitation answer. Values go only into the
  /// response command and are never kept in Client state, caches or logs.
  Future<void> submitElicitationResponse({
    required DeviceSuspendedRequest request,
    required Map<String, dynamic> content,
  }) async {
    try {
      await messagesCubit.respondToSuspendedRequest(
        request,
        SuspendedRequestResponse(
          allow: true,
          scope: 'once',
          elicitationAction: 'accept',
          elicitationContent: content,
        ),
      );
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
    }
  }

  /// Declines or cancels a server-initiated MCP elicitation without accepting.
  Future<void> respondElicitationRequest({
    required DeviceSuspendedRequest request,
    required String action,
  }) async {
    try {
      await messagesCubit.respondToSuspendedRequest(
        request,
        SuspendedRequestResponse(
          allow: false,
          scope: 'once',
          elicitationAction: action,
        ),
      );
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
    }
  }

  Future<void> answerPendingSuspendedRequest({
    required DeviceSuspendedRequest request,
    required String answer,
  }) async {
    try {
      await messagesCubit.respondToSuspendedRequest(
        request,
        SuspendedRequestResponse(allow: true, answer: answer),
      );
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
    }
  }
}
