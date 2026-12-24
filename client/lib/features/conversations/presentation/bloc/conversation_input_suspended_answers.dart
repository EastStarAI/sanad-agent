import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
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
        allow: true,
        scope: scope,
      );
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
    }
  }

  Future<void> denyPendingSuspendedRequest({
    required DeviceSuspendedRequest request,
    String? comment,
  }) async {
    try {
      await messagesCubit.respondToSuspendedRequest(
        request,
        allow: false,
        scope: request.scope,
        comment: comment,
      );
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
    }
  }

  /// Skips one waiting request without answering it: an explicit refusal for
  /// every kind, so a permission never runs its command and a question or
  /// secret ends unanswered. The Agent words the skip from `decision`.
  Future<void> skipPendingSuspendedRequest({
    required DeviceSuspendedRequest request,
  }) async {
    try {
      await messagesCubit.respondToSuspendedRequest(
        request,
        allow: false,
        decision: 'skip',
      );
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
    }
  }

  /// Sends secret values for a `system_request_secret` form. The values go
  /// only into the response command and are never kept in Client state.
  Future<void> submitSecretRequest({
    required DeviceSuspendedRequest request,
    required Map<String, String> values,
  }) async {
    try {
      await messagesCubit.respondToSuspendedRequest(
        request,
        allow: true,
        scope: 'once',
        secretValues: values,
      );
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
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
        allow: true,
        scope: 'once',
        elicitationAction: 'accept',
        elicitationContent: content,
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
        allow: false,
        scope: 'once',
        elicitationAction: action,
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
        allow: true,
        answer: answer,
      );
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
    }
  }
}
