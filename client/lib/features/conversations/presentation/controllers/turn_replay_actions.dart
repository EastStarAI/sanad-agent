import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/turn_replay_result.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/utils/turn_replay_error_message.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/model_picker_dialog.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/turn_replay_confirmation_dialog.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/shared/widgets/picker/picker.dart';

const String _unconfirmedReplayError =
    'Replay outcome could not be confirmed. Check conversation history before retrying.';

int latestReplayableRootIndex(List<CanonicalEvent> messages) {
  final latestCompletedCompaction = messages.lastIndexWhere(
    (event) => event.metadata?['compaction_event'] == true && event.status == EventStatus.done,
  );
  for (var index = messages.length - 1; index > latestCompletedCompaction; index--) {
    if (messages[index].isReplayableRootTurn) return index;
  }
  return -1;
}

/// Whether [event] is the failed card for the latest active replayable root.
bool failedTurnRootIsLatest(
  List<CanonicalEvent> messages,
  CanonicalEvent event, {
  bool hasNewerHistory = false,
}) {
  if (!event.isFailedTurn || hasNewerHistory) return false;
  final rootMessageId = event.repliesToMessageId;
  final requestId = event.requestId;
  if (rootMessageId == null || requestId == null) return false;
  final latestRootIndex = latestReplayableRootIndex(messages);
  if (latestRootIndex < 0) return false;
  final latestRoot = messages[latestRootIndex];
  return latestRoot.isReplayableRootTurn && latestRoot.messageId == rootMessageId && latestRoot.requestId == requestId;
}

class TurnReplayRequest {
  final String targetRequestId;
  final String? targetMessageId;
  final String? targetTurnId;
  final int? expectedHistoryRevision;
  final TurnReplayAction action;
  final String? message;
  final List<Map<String, dynamic>>? attachmentEdits;
  final bool requireLatestRoot;

  const TurnReplayRequest({
    required this.targetRequestId,
    this.targetMessageId,
    this.targetTurnId,
    this.expectedHistoryRevision,
    required this.action,
    this.message,
    this.attachmentEdits,
    this.requireLatestRoot = false,
  });

  factory TurnReplayRequest.forRootEvent(
    CanonicalEvent event, {
    required TurnReplayAction action,
    String? message,
    List<Map<String, dynamic>>? attachmentEdits,
  }) => TurnReplayRequest(
    targetRequestId: event.requestId ?? '',
    targetMessageId: event.messageId,
    targetTurnId: event.turnId,
    action: action,
    message: message,
    attachmentEdits: attachmentEdits,
  );

  /// Retry is a new turn using the latest root's committed identity.
  factory TurnReplayRequest.forFailedTurn(
    CanonicalEvent event, {
    int? expectedHistoryRevision,
  }) => TurnReplayRequest(
    targetRequestId: event.requestId ?? '',
    targetMessageId: event.repliesToMessageId,
    targetTurnId: event.turnId,
    expectedHistoryRevision: expectedHistoryRevision,
    action: TurnReplayAction.retry,
    requireLatestRoot: true,
  );
}

/// Shared confirmation/revision loop for `session.turn_replay` actions.
class TurnReplayActions {
  const TurnReplayActions._();

  static Future<TurnReplayResult?> execute({
    required BuildContext context,
    required SessionMessagesCubit messagesCubit,
    required TurnReplayRequest request,
  }) async {
    var confirmedUnsafe = false;
    var confirmedDropSteers = false;
    var retriedAfterRevisionMismatch = false;
    var expectedRevision = request.expectedHistoryRevision;

    while (true) {
      final result = await messagesCubit.replayTurn(
        targetRequestId: request.targetRequestId,
        targetMessageId: request.targetMessageId,
        targetTurnId: request.targetTurnId,
        expectedHistoryRevision: expectedRevision,
        action: request.action,
        message: request.message,
        attachmentEdits: request.attachmentEdits,
        confirmedReplayUnsafe: confirmedUnsafe,
        confirmedDropSteers: confirmedDropSteers,
        requireLatestRoot: request.requireLatestRoot,
      );
      if (!context.mounted) return null;
      if (result.outcome == 'history_revision_mismatch' &&
          !retriedAfterRevisionMismatch &&
          result.historyRevision != null) {
        retriedAfterRevisionMismatch = true;
        expectedRevision = result.historyRevision;
        continue;
      }
      final needsUnsafeConfirmation = result.requiresConfirmation && !confirmedUnsafe;
      final needsSteerDropConfirmation =
          (result.requiresSteerDropConfirmation || result.containsSteers) && !confirmedDropSteers;
      if (needsUnsafeConfirmation || needsSteerDropConfirmation) {
        final confirmed = await showTurnReplayConfirmation(
          context: context,
          action: request.action,
          safety: result.safety,
          confirmsUnsafe: needsUnsafeConfirmation,
          confirmsSteerDrop: needsSteerDropConfirmation,
        );
        if (!confirmed || !context.mounted) return null;
        confirmedUnsafe = confirmedUnsafe || needsUnsafeConfirmation;
        confirmedDropSteers = confirmedDropSteers || needsSteerDropConfirmation;
        continue;
      }
      return result;
    }
  }

  static Future<void> run({
    required BuildContext context,
    required SessionMessagesCubit messagesCubit,
    required CanonicalEvent event,
    required TurnReplayRequest request,
    required ValueChanged<bool> onPendingChanged,
    required bool Function() isMounted,
    VoidCallback? onAccepted,
    required ValueChanged<String> onError,
  }) async {
    onPendingChanged(true);
    try {
      final result = await execute(
        context: context,
        messagesCubit: messagesCubit,
        request: request,
      );
      if (!isMounted() || result == null) return;
      if (result.isAccepted) {
        onAccepted?.call();
        return;
      }
      onError(turnReplayErrorMessage(result.outcome));
    } catch (_) {
      if (isMounted()) onError(_unconfirmedReplayError);
    } finally {
      if (isMounted()) onPendingChanged(false);
    }
  }

  /// Runs Retry or Change model/provider for a failed-turn card using the
  /// shared confirmation/history-revision loop.
  static Future<void> runFailedTurnAction({
    required BuildContext context,
    required SessionMessagesCubit messagesCubit,
    required CanonicalEvent event,
    int? expectedHistoryRevision,
    required bool changeRoute,
    required ValueChanged<bool> onPendingChanged,
    required bool Function() isMounted,
    VoidCallback? onAccepted,
    required ValueChanged<String> onError,
  }) async {
    if (changeRoute) {
      await runFailedTurnChangeRouteAndReplay(
        context: context,
        messagesCubit: messagesCubit,
        event: event,
        expectedHistoryRevision: expectedHistoryRevision,
        onPendingChanged: onPendingChanged,
        isMounted: isMounted,
        onAccepted: onAccepted,
        onError: onError,
      );
      return;
    }
    await run(
      context: context,
      messagesCubit: messagesCubit,
      event: event,
      request: TurnReplayRequest.forFailedTurn(
        event,
        expectedHistoryRevision: expectedHistoryRevision,
      ),
      onPendingChanged: onPendingChanged,
      isMounted: isMounted,
      onAccepted: onAccepted,
      onError: onError,
    );
  }

  /// Change model/provider updates the session route, then replays the latest
  /// root as a new turn with the selected provider instance and model.
  static Future<void> runFailedTurnChangeRouteAndReplay({
    required BuildContext context,
    required SessionMessagesCubit messagesCubit,
    required CanonicalEvent event,
    int? expectedHistoryRevision,
    required ValueChanged<bool> onPendingChanged,
    required bool Function() isMounted,
    VoidCallback? onAccepted,
    required ValueChanged<String> onError,
    Future<({String providerId, String modelId})?> Function(BuildContext context)? pickRoute,
  }) async {
    if (event.requestId == null) {
      onError(turnReplayErrorMessage('identity_incomplete'));
      return;
    }
    final picker = pickRoute ?? (ctx) => _pickRoute(ctx, messagesCubit, event);
    final selection = await picker(context);
    if (selection == null || !isMounted()) return;

    onPendingChanged(true);
    try {
      await messagesCubit.updateSessionPreferences(
        providerId: selection.providerId,
        model: selection.modelId,
      );
      final result = await execute(
        context: context,
        messagesCubit: messagesCubit,
        request: TurnReplayRequest.forFailedTurn(
          event,
          expectedHistoryRevision: expectedHistoryRevision,
        ),
      );
      if (!isMounted() || result == null) return;
      if (result.isAccepted) {
        onAccepted?.call();
        return;
      }
      onError(turnReplayErrorMessage(result.outcome));
    } catch (_) {
      if (isMounted()) onError(_unconfirmedReplayError);
    } finally {
      if (isMounted()) onPendingChanged(false);
    }
  }

  static Future<({String providerId, String modelId})?> _pickRoute(
    BuildContext context,
    SessionMessagesCubit messagesCubit,
    CanonicalEvent event,
  ) async {
    final deviceState = context.read<DeviceCubit>().state;
    final activeAgent = deviceState is DeviceActive ? deviceState.activeAgent : null;
    final selectedSession = messagesCubit.sessionCubit.state.selectedSession;
    String? nonEmpty(String? value) {
      final trimmed = value?.trim();
      return trimmed == null || trimmed.isEmpty ? null : trimmed;
    }

    final activeProviderId =
        nonEmpty(messagesCubit.state.nextMessageProviderId) ??
        nonEmpty(selectedSession?.modelProvider) ??
        event.failedTurnProviderInstanceId;
    final activeModelId =
        nonEmpty(messagesCubit.state.nextMessageModel) ?? nonEmpty(selectedSession?.model) ?? event.failedTurnModel;
    ({String providerId, String modelId})? selection;
    await showPickerWindow<void>(
      context,
      builder: (dialogContext, isSheet) => ModelPickerDialog(
        isSheet: isSheet,
        agent: activeAgent,
        activeProviderId: activeProviderId,
        activeModelId: activeModelId,
        onSelected: (providerId, modelId) async {
          selection = (providerId: providerId, modelId: modelId);
          return true;
        },
      ),
    );
    return selection;
  }
}
