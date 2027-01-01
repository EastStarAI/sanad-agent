import 'dart:async';

import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_state.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/conversations/domain/diagnostics/conversation_latency_trace.dart';
import 'package:sanad_client/features/conversations/domain/models/slash_command_entry.dart';
import 'package:sanad_client/features/conversations/domain/models/conversation_draft.dart';
import 'package:sanad_client/features/conversations/domain/models/device_conversation_cache_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/compaction_command_rejection.dart';
import 'package:sanad_client/features/conversations/presentation/utils/compaction_failure_formatter.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/composer_slash_commands_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/controllers/slash_command_text_controller.dart';
import 'package:sanad_client/features/conversations/presentation/utils/composer_input_router.dart';
import 'package:sanad_client/features/conversations/presentation/utils/skill_composer_utils.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_surface.dart';
import 'package:sanad_client/shared/widgets/app_menu.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/conversation_input_composer.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/full_access_confirmation_dialog.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/conversation_input_slices.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/queued_messages_box.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/workspace_browser_dialog.dart';
import 'package:sanad_client/utils/workspace_picker_helper.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/sidebar/sidebar_composition.dart';
import 'package:sanad_client/features/voice/presentation/bloc/voice_stream_cubit.dart';
import 'package:sanad_client/features/voice/presentation/bloc/voice_stream_state.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/voice/presentation/widgets/voice_stream_panel.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/conversation_context_chips.dart';
import 'package:sanad_client/utils/toast_utils.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';

class ConversationInputPanel extends StatefulWidget {
  final void Function(
    String, {
    MessageDeliveryIntent intent,
    SendLatencyStamp? sendStamp,
  }) onSendMessage;
  final VoidCallback? onStop;
  final String? sessionId;

  @visibleForTesting
  static VoidCallback? debugOnBottomActionsBuild;

  @visibleForTesting
  static Future<String?> Function()? debugPickDirectoryPath;

  @visibleForTesting
  static ValueChanged<String>? debugOnValidationError;

  final bool showBlur;
  final int maxLines;
  final bool joinedWithStatusBar;

  const ConversationInputPanel({
    super.key,
    required this.onSendMessage,
    this.onStop,
    this.sessionId,
    this.showBlur = true,
    this.maxLines = 8,
    this.joinedWithStatusBar = false,
  });

  @override
  State<ConversationInputPanel> createState() => _ConversationInputPanelState();
}

class _ConversationInputPanelState extends State<ConversationInputPanel> {
  static const Duration _draftDebounceDelay = Duration(milliseconds: 500);

  final SlashCommandTextController _chatController = SlashCommandTextController();
  final GlobalKey<PopupMenuButtonState<String>> _agentSelectorKey = GlobalKey();
  final FocusNode _chatFocusNode = FocusNode();
  late final ComposerSlashCommandsCubit _slashCommandsCubit;
  late final ConversationInputCubit _inputCubit;
  ConversationCacheRepository? _draftRepository;
  Timer? _draftSaveDebouncer;

  /// True while a send is waiting for a live dictation session to finish, so a
  /// second press cannot dispatch the same text twice.
  bool _awaitingDictation = false;
  StreamSubscription? _draftCleanupSubscription;
  bool _isSettingDraftText = false;
  bool _hasUnsavedDraftChanges = false;

  /// The last composer value this panel handled. Visual-only controller
  /// notifications (the dictation word fade repaints every frame) carry an
  /// unchanged value and must not re-query slash commands or reschedule
  /// the draft save.
  TextEditingValue? _lastHandledComposerValue;

  /// Editor access registered with the messages cubit so a stop-draft
  /// recovery for the shown session merges with the current editor text
  /// (including edits still inside the save debounce) before it is
  /// acknowledged; applying a merged text cancels the pending save.
  String? _currentEditorText(String sessionId) =>
      widget.sessionId == sessionId ? _chatController.exportPlainText() : null;

  void _applyEditorText(String sessionId, String text) {
    if (!mounted || widget.sessionId != sessionId) return;
    _draftSaveDebouncer?.cancel();
    _setComposerText(text);
    _hasUnsavedDraftChanges = false;
  }

  late final String? Function(String sessionId) _recoveryEditorText = _currentEditorText;
  late final void Function(String sessionId, String text) _applyRecoveryText = _applyEditorText;
  bool _isRestoringDraftContext = false;
  final Set<String> _runtimeActionsInFlight = <String>{};
  String? _boundDeviceId;
  String? _observedPendingRequestId;
  MessageDeliveryIntent _lastSendIntent = MessageDeliveryIntent.auto;
  bool _isDragging = false;

  @override
  void initState() {
    super.initState();
    _inputCubit = context.read<ConversationInputCubit>();
    _boundDeviceId = _deviceIdFromState(context.read<DeviceCubit>().state);
    try {
      _draftRepository = context.read<ConversationCacheRepository>();
    } catch (_) {
      _draftRepository = null;
    }
    _slashCommandsCubit = ComposerSlashCommandsCubit(
      searcher: ({query, workspaceId}) {
        return _inputCubit.searchSlashCommands(query: query);
      },
    );
    _chatController.addListener(_handleComposerChanged);
    _inputCubit.messagesCubit.interventionCoordinator.registerStopRecoveryEditor(
      currentText: _recoveryEditorText,
      applyText: _applyRecoveryText,
    );
    _initDraftBinding();
    _focusNewConversationComposer();
  }

  void _focusNewConversationComposer() {
    if (widget.sessionId?.isNotEmpty == true) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_chatFocusNode.hasFocus) {
        _chatFocusNode.requestFocus();
      }
    });
  }

  @override
  void didUpdateWidget(covariant ConversationInputPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sessionId != widget.sessionId) {
      _draftSaveDebouncer?.cancel();
      if (_hasUnsavedDraftChanges) {
        _saveDraftNow(
          sessionIdOverride: oldWidget.sessionId,
          useSessionIdOverride: true,
        );
      }
      _initDraftBinding();
      _focusNewConversationComposer();
    }
  }

  void _initDraftBinding() {
    if (_draftRepository == null) return;
    _loadDraft();
    _subscribeDraftCleanup();
  }

  @override
  void dispose() {
    _draftSaveDebouncer?.cancel();
    if (_hasUnsavedDraftChanges) {
      _saveDraftNow();
    }
    _inputCubit.messagesCubit.interventionCoordinator.unregisterStopRecoveryEditor(
      currentText: _recoveryEditorText,
      applyText: _applyRecoveryText,
    );
    _chatController.removeListener(_handleComposerChanged);
    unawaited(_draftCleanupSubscription?.cancel());
    _chatFocusNode.dispose();
    _chatController.dispose();
    unawaited(_slashCommandsCubit.close());
    super.dispose();
  }

  ConversationInputAgentSlice _selectAgentSlice(DeviceState state) {
    return switch (state) {
      DeviceActive(activeAgent: final activeAgent, agents: final agents) => ConversationInputAgentSlice(
        activeAgent: activeAgent,
        agents: agents,
        phase: DevicesPhase.ready,
      ),
      DeviceNoActive(agents: final agents) => ConversationInputAgentSlice(
        activeAgent: null,
        agents: agents,
        phase: state.phase,
      ),
      DeviceLoading() || AgentInitial() => const ConversationInputAgentSlice(
        activeAgent: null,
        agents: <DeviceConfig>[],
        phase: DevicesPhase.loading,
      ),
      _ => const ConversationInputAgentSlice(
        activeAgent: null,
        agents: <DeviceConfig>[],
        phase: DevicesPhase.error,
      ),
    };
  }

  ConversationInputSlice _selectConversationSlice(ConversationInputState state) {
    return ConversationInputSlice(
      isProcessing: state.isProcessing,
      nextMessageModel: state.nextMessageModel,
      nextMessageProviderId: state.nextMessageProviderId,
      nextMessageThinkingMode: state.nextMessageThinkingMode,
      availableWorkspaces: state.availableWorkspaces,
      selectedWorkspace: state.selectedWorkspace,
      isLoadingWorkspaces: state.isLoadingWorkspaces,
      requiresWorkspace: state.requiresWorkspace,
      permissionMode: state.permissionMode,
      isLoadingPermissionMode: state.isLoadingPermissionMode,
      pendingSuspendedRequest: state.pendingSuspendedRequest,
      runtimeNotice: state.runtimeNotice,
      executionSnapshot: state.executionSnapshot,
      attentionState: state.attentionState,
      isAwaitingMessageAcceptance: state.isAwaitingMessageAcceptance || state.isSubmittingMessage,
      queuedMessages: state.queuedMessages,
      queuedMutationRequestIds: state.queuedMutationRequestIds,
    );
  }

  bool _validateSelections(
    ConversationInputAgentSlice agentSlice,
    ConversationInputSlice inputSlice,
  ) {
    final activeAgent = agentSlice.activeAgent;
    if (activeAgent == null) {
      _agentSelectorKey.currentState?.showButtonMenu();
      return false;
    }

    if (!activeAgent.isOnline) {
      _showValidationError('${activeAgent.name} is currently offline');
      return false;
    }

    if (inputSlice.nextMessageProviderId?.trim().isNotEmpty != true ||
        inputSlice.nextMessageModel?.trim().isNotEmpty != true) {
      _showValidationError(ConversationInputCubit.missingProviderModelError);
      return false;
    }

    if (inputSlice.requiresWorkspace && inputSlice.selectedWorkspace == null) {
      _showValidationError(
        'Choose a workspace before sending your first Sanad Agent message',
      );
      unawaited(context.read<ConversationInputCubit>().refreshWorkspaces());
      return false;
    }

    return true;
  }

  void _showValidationError(String message) {
    ConversationInputPanel.debugOnValidationError?.call(message);
    ToastUtils.showError(context, message);
  }

  void _handleComposerChanged() {
    final value = _chatController.value;
    if (value == _lastHandledComposerValue) return;
    _lastHandledComposerValue = value;
    _slashCommandsCubit.onComposerChanged(value);
    if (_isSettingDraftText) return;
    _hasUnsavedDraftChanges = true;
    _observedPendingRequestId = null;
    _setPendingAcceptance(null);
    _scheduleDraftSave();
  }

  void _setPendingAcceptance(String? requestId) {
    final pending = requestId?.trim().isNotEmpty == true;
    // A draft snapshot/rebind cannot clear the sending state while the
    // attachment admission is still in flight; the cubit owns that window.
    if (!pending && _inputCubit.state.isSubmittingMessage) return;
    _inputCubit.setMessageAcceptancePending(pending);
  }

  void _handleSendAttempt(
    ConversationInputAgentSlice agentSlice,
    ConversationInputSlice inputSlice, {
    MessageDeliveryIntent intent = MessageDeliveryIntent.auto,
    SendLatencyStamp? sendStamp,
  }) {
    if (inputSlice.isAwaitingMessageAcceptance || _inputCubit.state.isSubmittingMessage) return;
    if (_inputCubit.state.draftAttachments.any(
      (attachment) => attachment.status != DraftAttachmentStatus.ready,
    )) {
      if (_inputCubit.state.draftAttachments.any((attachment) => attachment.isUnavailable)) {
        final message = AppLocalizations.of(context)?.composerSendBlockedUnavailableAttachments;
        if (message != null) _showValidationError(message);
      }
      return;
    }
    if (!_validateSelections(agentSlice, inputSlice)) return;
    unawaited(_sendAfterDictation(intent: intent, sendStamp: sendStamp));
  }

  /// Sends the composer text, but never while dictation is still capturing.
  ///
  /// Pressing send mid-dictation must stop the session and wait for the
  /// transcript, otherwise the message goes out with the text the composer had
  /// *before* the user spoke and their words are silently dropped.
  Future<void> _sendAfterDictation({
    required MessageDeliveryIntent intent,
    SendLatencyStamp? sendStamp,
  }) async {
    if (_awaitingDictation) return;
    final dictation = _dictationOrNull();
    if (dictation != null && dictation.state.isActive) {
      _awaitingDictation = true;
      try {
        await dictation.stopAndWait();
      } finally {
        _awaitingDictation = false;
      }
      if (!mounted) return;
      // The transcript is written by the composer's listener; let that frame
      // land before reading the controller back.
      await Future<void>.delayed(Duration.zero);
      if (!mounted) return;
    }

    final dispatchExport = _chatController.exportForDispatch();
    final text = dispatchExport.plainText.trim();
    if (text.isEmpty && _inputCubit.state.draftAttachments.isEmpty) return;
    await _dispatchComposerText(text, intent: intent, sendStamp: sendStamp);
  }

  /// The dictation cubit, when this host provides one.
  ///
  /// Tests and hosts without dictation have no cubit above the composer, and
  /// sending must keep working there instead of throwing.
  DictationCubit? _dictationOrNull() {
    try {
      return context.read<DictationCubit>();
    } on Object {
      return null;
    }
  }

  Future<void> _dispatchComposerText(
    String text, {
    required MessageDeliveryIntent intent,
    SendLatencyStamp? sendStamp,
  }) async {
    final invocation = SkillComposerUtils.parseLeadingRuntimeInvocation(text);
    if (invocation != null) {
      final entry = await _resolveRuntimeAction(invocation.command);
      if (!mounted) return;
      if (entry != null) {
        if (invocation.arguments.isNotEmpty) {
          _showValidationError(
            '${entry.invocationText} does not accept arguments.',
          );
          return;
        }
        await _dispatchRuntimeAction(entry);
        return;
      }
    }

    _draftSaveDebouncer?.cancel();
    _saveDraftNow();
    _lastSendIntent = intent;
    _setPendingAcceptance('dispatching');
    widget.onSendMessage(text, intent: intent, sendStamp: sendStamp);
    _slashCommandsCubit.clear();
  }

  Future<SlashCommandEntry?> _resolveRuntimeAction(String command) async {
    bool matches(SlashCommandEntry entry) =>
        entry.type == SlashCommandType.runtimeAction &&
        entry.command.trim().replaceFirst(RegExp(r'^/+'), '').toLowerCase() == command;

    for (final entry in _slashCommandsCubit.state.availableEntries) {
      if (matches(entry)) return entry;
    }
    final entries = await _inputCubit.searchSlashCommands(query: command);
    for (final entry in entries) {
      if (matches(entry)) return entry;
    }
    return null;
  }

  Future<void> _dispatchRuntimeAction(SlashCommandEntry entry) async {
    final command = entry.command.trim().replaceFirst(RegExp(r'^/+'), '').toLowerCase();
    if (!_runtimeActionsInFlight.add(command)) return;
    try {
      final handler = <String, Future<void> Function()>{
        'compact': _dispatchCompactCommand,
      }[command];
      if (handler == null) {
        _showValidationError(
          '${entry.invocationText} is not supported by this client.',
        );
        return;
      }
      await handler();
    } finally {
      _runtimeActionsInFlight.remove(command);
    }
  }

  Future<void> _dispatchCompactCommand() async {
    final sessionId = widget.sessionId?.trim();
    if (sessionId == null || sessionId.isEmpty) {
      _showValidationError('Create or select a session before running /compact.');
      return;
    }
    _draftSaveDebouncer?.cancel();
    _chatController.clear();
    _slashCommandsCubit.clear();
    _hasUnsavedDraftChanges = false;
    _saveDraftNow();

    try {
      await _inputCubit.compactSession();
    } on CompactionCommandRejection catch (rejection) {
      if (!mounted) return;
      // A pre-claim rejection has no tile of its own, so the generic command
      // feedback carries its localized explanation.
      _showValidationError(
        CompactionFailureFormatter.resolve(
          stage: rejection.stage,
          cause: rejection.cause,
          failureReason: rejection.reason,
          l10n: AppLocalizations.of(context),
        ).explanation,
      );
    } catch (error) {
      if (!mounted) return;
      // Admission and transport failures use the generic command feedback;
      // the compaction lifecycle event owns the operation's own outcome.
      _showValidationError(error.toString());
    }
  }

  void _selectSlashSuggestion(SlashCommandEntry entry) {
    final query = _slashCommandsCubit.state.activeQuery;
    if (query == null) {
      return;
    }

    if (entry.type.selectionAction == SlashCommandSelectionAction.executeImmediately) {
      _chatController.value = _slashCommandsCubit.applySelection(
        SkillComposerUtils.applySlashSelectionText(
          _chatController.value,
          query: query,
          replacement: entry.invocationText,
        ),
      );
      _chatFocusNode.requestFocus();
      unawaited(_dispatchRuntimeAction(entry));
      return;
    }

    _chatController.value = _slashCommandsCubit.applySelection(
      _chatController.applySlashCommandSelection(
        value: _chatController.value,
        query: query,
        entry: entry,
      ),
    );
    _chatFocusNode.requestFocus();
  }

  // ---------------------------------------------------------------------------
  // Draft management
  // ---------------------------------------------------------------------------

  void _scheduleDraftSave() {
    if (_isSettingDraftText || _isRestoringDraftContext || _draftRepository == null) return;
    _draftSaveDebouncer?.cancel();
    _draftSaveDebouncer = Timer(_draftDebounceDelay, () {
      if (!mounted) return;
      _saveDraftNow();
    });
  }

  void _saveDraftNow({
    String? sessionIdOverride,
    bool useSessionIdOverride = false,
    String? deviceIdOverride,
    bool preserveBoundContext = false,
  }) {
    final repo = _draftRepository;
    final deviceId = deviceIdOverride ?? _boundDeviceId;
    if (repo == null || deviceId == null) return;

    final text = _chatController.exportPlainText();
    final sessionId = useSessionIdOverride ? sessionIdOverride : widget.sessionId;
    final inputState = _inputCubit.state;

    if (sessionId != null && sessionId.isNotEmpty) {
      final existing = repo.sessionDraft(deviceId, sessionId);
      // Editing through copyWith keeps the stop-recovery metadata (owner
      // markers, applied ids, claims) the existing draft carries: a plain
      // edit must never erase the marker that owns a recovery still in
      // flight, nor the record that one was already applied.
      repo.setSessionDraft(
        deviceId,
        sessionId,
        existing != null
            ? existing.copyWith(
                text: text,
                providerId: preserveBoundContext
                    ? existing.providerId
                    : (inputState.nextMessageProviderId ?? existing.providerId),
                model: preserveBoundContext
                    ? existing.model
                    : (inputState.nextMessageModel ?? existing.model),
                thinkingMode: preserveBoundContext
                    ? existing.thinkingMode
                    : (_inputCubit.explicitNextMessageThinkingMode ?? existing.thinkingMode),
                permissionMode: preserveBoundContext ? existing.permissionMode : inputState.permissionMode.name,
                clearPendingRequest: true,
                updatedAt: DateTime.now().toUtc(),
              )
            : ConversationDraft(
                text: text,
                workspaceId: null,
                providerId: preserveBoundContext ? null : inputState.nextMessageProviderId,
                model: preserveBoundContext ? null : inputState.nextMessageModel,
                thinkingMode: preserveBoundContext ? null : _inputCubit.explicitNextMessageThinkingMode,
                permissionMode: preserveBoundContext ? null : inputState.permissionMode.name,
                pendingRequestId: null,
                updatedAt: DateTime.now().toUtc(),
              ),
      );
    } else {
      if (preserveBoundContext) {
        repo.setNewConversationDraft(
          deviceId,
          text: text,
          clearPendingRequest: true,
        );
      } else {
        // Only an explicit thinking choice is persisted. A route default the
        // control admitted for display and the next send is never a choice,
        // so the draft keeps null and the same default resolves again.
        final explicitThinking = _inputCubit.explicitNextMessageThinkingMode;
        repo.setNewConversationDraft(
          deviceId,
          text: text,
          workspaceId: inputState.selectedWorkspace?.id,
          providerId: inputState.nextMessageProviderId,
          model: inputState.nextMessageModel,
          thinkingMode: explicitThinking,
          clearWorkspace: inputState.selectedWorkspace == null,
          clearProvider: inputState.nextMessageProviderId == null,
          clearModel: inputState.nextMessageModel == null,
          clearThinkingMode: explicitThinking == null,
          clearPermissionMode: true,
          clearPendingRequest: true,
        );
      }
    }
    _hasUnsavedDraftChanges = false;
  }

  void _loadDraft() {
    final repo = _draftRepository;
    final deviceId = _boundDeviceId;
    if (repo == null || deviceId == null) return;

    final sessionId = widget.sessionId;
    ConversationDraft? draft;

    if (sessionId != null && sessionId.isNotEmpty) {
      draft = repo.sessionDraft(deviceId, sessionId);
    } else {
      draft = repo.newConversationDraft(deviceId);
    }

    _observedPendingRequestId = draft?.pendingRequestId;
    _setPendingAcceptance(draft?.pendingRequestId);
    _setComposerText((draft != null && !draft.isEmpty) ? draft.text : '');
    _hasUnsavedDraftChanges = false;
    if ((sessionId == null || sessionId.isEmpty) && draft != null && !draft.isEmpty) {
      unawaited(_restoreNewConversationDraftContext(draft, deviceId));
    }
  }

  void _subscribeDraftCleanup() {
    unawaited(_draftCleanupSubscription?.cancel());
    final repo = _draftRepository;
    if (repo == null) return;
    _draftCleanupSubscription = repo.snapshotStream.listen((snapshot) {
      if (!mounted) return;
      final deviceId = _boundDeviceId;
      if (deviceId == null) return;
      final sessionId = widget.sessionId;
      final isNewConversation = sessionId == null || sessionId.isEmpty;
      final authoritativeDraft = !isNewConversation
          ? snapshot.sessionDrafts[DeviceConversationCacheSnapshot.sessionDraftKey(deviceId, sessionId)]
          : repo.newConversationDraft(deviceId);
      if (isNewConversation &&
          authoritativeDraft != null &&
          !authoritativeDraft.isEmpty &&
          !_isRestoringDraftContext &&
          !_draftContextMatchesInput(authoritativeDraft)) {
        unawaited(_restoreNewConversationDraftContext(authoritativeDraft, deviceId));
      }
      final pendingRequestId = !isNewConversation
          ? snapshot
                .sessionDrafts[DeviceConversationCacheSnapshot.sessionDraftKey(
                  deviceId,
                  sessionId,
                )]
                ?.pendingRequestId
          : snapshot.contexts[deviceId]?.newConversationDraftPendingRequestId;
      _setPendingAcceptance(pendingRequestId);
      if (pendingRequestId != null) {
        _observedPendingRequestId = pendingRequestId;
      } else if (_observedPendingRequestId != null) {
        _observedPendingRequestId = null;
        // An accepted send drops its draft, so the composer starts empty. A
        // released wait (a refused or blocked turn the daemon never accepted)
        // keeps the draft, and the user's text must come back for the retry
        // instead of being erased under them.
        final keptText = authoritativeDraft?.text ?? '';
        if (keptText.trim().isEmpty) {
          _setComposerText('');
        } else if (keptText != _chatController.exportPlainText()) {
          _setComposerText(keptText);
        }
        _hasUnsavedDraftChanges = false;
      } else if (!_hasUnsavedDraftChanges &&
          authoritativeDraft != null &&
          authoritativeDraft.text != _chatController.exportPlainText()) {
        _setComposerText(authoritativeDraft.text);
      }
    });
  }

  bool _draftContextMatchesInput(ConversationDraft draft) {
    final state = _inputCubit.state;
    // A draft without a complete route does not own the route, so the device
    // route it leaves in place is not a mismatch to restore again.
    if (!draft.hasCompleteRoute) {
      return state.selectedWorkspace?.id == draft.workspaceId;
    }
    // Compare the explicit thinking value: a draft never stores an admitted
    // route default, so comparing the next-send value would restore forever.
    return state.selectedWorkspace?.id == draft.workspaceId &&
        state.nextMessageProviderId == draft.providerId &&
        state.nextMessageModel == draft.model &&
        _inputCubit.explicitNextMessageThinkingMode == draft.thinkingMode;
  }

  Future<void> _restoreNewConversationDraftContext(
    ConversationDraft draft,
    String deviceId,
  ) async {
    _isRestoringDraftContext = true;
    try {
      if (draft.workspaceId != null) {
        var workspace = _inputCubit.state.availableWorkspaces.where((item) => item.id == draft.workspaceId).firstOrNull;
        if (workspace == null && !_inputCubit.state.isLoadingWorkspaces) {
          await _inputCubit.refreshWorkspaces();
          if (!mounted || _boundDeviceId != deviceId) return;
          workspace = _inputCubit.state.availableWorkspaces.where((item) => item.id == draft.workspaceId).firstOrNull;
        }
        if (workspace != null && _inputCubit.state.selectedWorkspace?.id != workspace.id) {
          _inputCubit.selectWorkspace(workspace);
        }
      } else if (_inputCubit.state.selectedWorkspace != null && !_inputCubit.state.requiresWorkspace) {
        _inputCubit.clearWorkspace();
      }
      _inputCubit.restoreNewConversationPreferences(
        providerId: draft.providerId,
        model: draft.model,
        thinkingMode: draft.thinkingMode,
      );
    } finally {
      _isRestoringDraftContext = false;
    }
  }

  void _handleDeviceChanged(DeviceState state) {
    final nextDeviceId = _deviceIdFromState(state);
    if (nextDeviceId == _boundDeviceId) return;
    _draftSaveDebouncer?.cancel();
    if (_hasUnsavedDraftChanges) {
      _saveDraftNow(
        deviceIdOverride: _boundDeviceId,
        preserveBoundContext: true,
      );
    }
    _boundDeviceId = nextDeviceId;
    _observedPendingRequestId = null;
    _initDraftBinding();
  }

  void _handleInputContextChanged(ConversationInputState state) {
    unawaited(_slashCommandsCubit.loadForWorkspace(state.selectedWorkspace?.id));
    if ((widget.sessionId == null || widget.sessionId!.isEmpty) && !_isRestoringDraftContext) {
      _hasUnsavedDraftChanges = true;
      _observedPendingRequestId = null;
      _scheduleDraftSave();
    }
  }

  void _setComposerText(String text) {
    _isSettingDraftText = true;
    _chatController.setDraftText(text);
    _isSettingDraftText = false;
  }

  String? _deviceIdFromState(DeviceState deviceState) {
    if (deviceState is DeviceActive) return deviceState.activeAgent.id;
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final inputBgColor = theme.colorScheme.surface;
    final chipBgColor = theme.colorScheme.surfaceContainerHighest;
    final borderColor = theme.colorScheme.outline.withValues(alpha: 0.20);
    final dimTextColor = theme.colorScheme.onSurfaceVariant;

    final mainContent = BlocProvider<ComposerSlashCommandsCubit>.value(
      value: _slashCommandsCubit,
      child: MultiBlocListener(
        listeners: [
          BlocListener<DeviceCubit, DeviceState>(
            listenWhen: (previous, current) => _deviceIdFromState(previous) != _deviceIdFromState(current),
            listener: (context, state) => _handleDeviceChanged(state),
          ),
          BlocListener<ConversationInputCubit, ConversationInputState>(
            listenWhen: (previous, current) =>
                previous.selectedWorkspace?.id != current.selectedWorkspace?.id ||
                previous.nextMessageProviderId != current.nextMessageProviderId ||
                previous.nextMessageModel != current.nextMessageModel ||
                previous.nextMessageThinkingMode != current.nextMessageThinkingMode ||
                previous.permissionMode != current.permissionMode,
            listener: (context, state) => _handleInputContextChanged(state),
          ),
        ],
        child: BlocSelector<DeviceCubit, DeviceState, ConversationInputAgentSlice>(
          selector: _selectAgentSlice,
          builder: (context, agentSlice) {
            return BlocSelector<ConversationInputCubit, ConversationInputState, ConversationInputSlice>(
              selector: _selectConversationSlice,
              builder: (context, inputSlice) {
                return BlocSelector<DeviceCapabilitiesCubit, DeviceCapabilitiesState, Capability>(
                  selector: (state) => state.getForAgent(agentSlice.capabilityAgentId ?? ''),
                  builder: (context, capabilities) {
                    assert(() {
                      ConversationInputPanel.debugOnBottomActionsBuild?.call();
                      return true;
                    }());

                    return BlocBuilder<VoiceStreamCubit, VoiceStreamState>(
                      builder: (context, voiceState) {
                        if (voiceState.isSessionActive && agentSlice.activeAgent != null) {
                          return Container(
                            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                            color: Colors.transparent,
                            child: VoiceStreamPanel(
                              voiceState: voiceState,
                              agent: agentSlice.activeAgent!,
                              borderColor: borderColor,
                              inputBgColor: inputBgColor,
                            ),
                          );
                        }

                        return Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (inputSlice.queuedMessages.isNotEmpty) ...[
                              Padding(
                                padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                                child: QueuedMessagesBox(
                                  key: const Key('queued_messages_box'),
                                  messages: inputSlice.queuedMessages,
                                  borderColor: borderColor,
                                  inputBgColor: inputBgColor,
                                  dimTextColor: dimTextColor,
                                  onSteer: (text, {required requestId}) {
                                    unawaited(
                                      context.read<ConversationInputCubit>().steerMessage(text, requestId: requestId),
                                    );
                                  },
                                  onDelete: ({required requestId}) {
                                    unawaited(
                                      context.read<ConversationInputCubit>().deleteQueuedMessage(requestId: requestId),
                                    );
                                  },
                                  pendingRequestIds: inputSlice.queuedMutationRequestIds,
                                  canSteer: inputSlice.canSteer,
                                ),
                              ),
                              const SizedBox(height: 12),
                            ],
                            ConversationInputComposer(
                              chatController: _chatController,
                              chatFocusNode: _chatFocusNode,
                              agentSlice: agentSlice,
                              inputSlice: inputSlice,
                              capabilities: capabilities,
                              inputBgColor: inputBgColor,
                              borderColor: borderColor,
                              dimTextColor: dimTextColor,
                              chipBgColor: chipBgColor,
                              onSelectSlashSuggestion: _selectSlashSuggestion,
                              onSendAttempt: ({intent = MessageDeliveryIntent.auto, sendStamp}) =>
                                  _handleSendAttempt(agentSlice, inputSlice, intent: intent, sendStamp: sendStamp),
                              lastSendIntent: _lastSendIntent,
                              onStop: widget.onStop,
                              sessionId: widget.sessionId,
                              onConfirmFullAccess: _confirmFullAccess,
                              agentSelectorKey: _agentSelectorKey,
                              onPickAndCreateWorkspace: _pickAndCreateWorkspace,
                              maxLines: widget.maxLines,
                            ),
                          ],
                        );
                      },
                    );
                  },
                );
              },
            );
          },
        ),
      ),
    );

    final isBlurEnabled = widget.showBlur;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    // Scaffold consumes the IME inset; the view still reports intermediate frames.
    final bottomGap = View.of(context).viewInsets.bottom > 0
        ? ComposerSurface.edgeGap + bottomInset
        : ComposerSurface.bottomGapFor(bottomInset);

    final borderCard = DropTarget(
      onDragEntered: (details) {
        setState(() {
          _isDragging = true;
        });
      },
      onDragExited: (details) {
        setState(() {
          _isDragging = false;
        });
      },
      onDragDone: (details) async {
        setState(() {
          _isDragging = false;
        });
        final items = details.files.map(ComposerRoutableItem.fromXFileSync).toList();
        if (items.isEmpty) return;
        final deviceState = context.read<DeviceCubit>().state;
        final activeAgent = deviceState is DeviceActive ? deviceState.activeAgent : null;
        final capabilities = context.read<DeviceCapabilitiesCubit>().state.getForAgent(activeAgent?.id ?? '');
        await ComposerInputRouter.routeItems(
          items: items,
          controller: _chatController,
          inputCubit: _inputCubit,
          activeAgent: activeAgent,
          capability: capabilities,
          source: DraftAttachmentSource.drop,
          draftScope: ConversationInputCubit.draftScopeKey(deviceId: activeAgent?.id, sessionId: widget.sessionId),
        );
        _chatFocusNode.requestFocus();
      },
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomGap),
        child: ClipRRect(
          borderRadius: ComposerSurface.radiusFor(context, joinedTop: widget.joinedWithStatusBar, bottomGap: bottomGap),
          // Without the blur the composer stays opaque, exactly as before.
          // The composer box is what the thinking and permission menus anchor
          // above: they open a fixed gap over it and never cover it.
          child: AppMenuAnchor(
            child: ComposerSurface(
              key: const Key('composer_surface'),
              blur: isBlurEnabled,
              translucent: isBlurEnabled,
              joinedTop: widget.joinedWithStatusBar,
              bottomGap: bottomGap,
              color: _isDragging ? theme.colorScheme.primary.withValues(alpha: 0.1) : null,
              borderColor: _isDragging ? theme.colorScheme.primary : null,
              child: mainContent,
            ),
          ),
        ),
      ),
    );

    final isNewChat = widget.sessionId == null || widget.sessionId!.isEmpty;

    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: SidebarBreakpoints.maxConversationWidth,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isNewChat)
              Padding(
                padding: const EdgeInsets.only(left: 8, right: 8, bottom: 8),
                child: BlocSelector<DeviceCubit, DeviceState, ConversationInputAgentSlice>(
                  selector: _selectAgentSlice,
                  builder: (context, agentSlice) {
                    return BlocSelector<ConversationInputCubit, ConversationInputState, ConversationInputSlice>(
                      selector: _selectConversationSlice,
                      builder: (context, inputSlice) {
                        return BlocSelector<DeviceCapabilitiesCubit, DeviceCapabilitiesState, Capability>(
                          selector: (state) => state.getForAgent(agentSlice.capabilityAgentId ?? ''),
                          builder: (context, capabilities) {
                            // The chips scroll horizontally on their own; they
                            // need a bounded width to do so in a compact window.
                            return Row(
                              children: [
                                Expanded(
                                  child: ConversationContextChips(
                                    agentSelectorKey: _agentSelectorKey,
                                    agentSlice: agentSlice,
                                    inputSlice: inputSlice,
                                    capabilities: capabilities,
                                    sessionId: widget.sessionId,
                                    inputBgColor: Colors.transparent,
                                    chipBgColor: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.8),
                                    borderColor: borderColor,
                                    dimTextColor: dimTextColor,
                                    onPickAndCreateWorkspace: _pickAndCreateWorkspace,
                                  ),
                                ),
                              ],
                            );
                          },
                        );
                      },
                    );
                  },
                ),
              ),
            borderCard,
          ],
        ),
      ),
    );
  }

  Future<void> _pickAndCreateWorkspace(DeviceConfig? activeAgent) async {
    final repository = _draftRepository;
    final selected = await WorkspacePickerHelper.promptCreateWorkspace(
      context: context,
      device: activeAgent,
      // Every remote browse and folder command targets the device the
      // workspace is being added to.
      remoteBrowser: activeAgent == null || repository == null
          ? null
          : WorkspaceBrowserCallbacks.forDevice(repository, activeAgent),
      debugLocalPath: ConversationInputPanel.debugPickDirectoryPath,
    );
    if (!mounted || selected == null) {
      return;
    }

    final workspace = await context.read<ConversationInputCubit>().createWorkspace(
      path: selected.path,
      name: selected.name,
      description: selected.description,
    );
    if (!mounted || workspace == null) {
      return;
    }

    ToastUtils.showSuccess(context, 'Workspace selected: ${workspace.name}');
  }

  Future<bool> _confirmFullAccess() => FullAccessConfirmationDialog.show(context);
}
