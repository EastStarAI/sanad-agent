import 'dart:async';
import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/conversations/data/media/mobile_attachment_picker.dart';
import 'package:sanad_client/features/conversations/domain/diagnostics/conversation_latency_trace.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/llm_usage_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/slash_command_entry.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/composer_slash_commands_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/composer_slash_commands_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/controllers/slash_command_text_controller.dart';
import 'package:sanad_client/features/conversations/presentation/utils/composer_input_router.dart' show ComposerInputRouter, ComposerRouteResult, ComposerRoutableItem;
import 'package:sanad_client/features/conversations/presentation/utils/text_utils.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/conversation_input_slices.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/route_thinking_mode_selector.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/multiline_submission_shortcuts.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_state.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_state.dart';
import 'package:sanad_client/features/dictation/presentation/widgets/dictation_mic_button.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:sanad_client/utils/toast_utils.dart';

import 'attachment_source_sheet.dart';
import 'composer_attachment_rail.dart';
import 'composer_helpers.dart';
import 'composer_mode_row.dart';
import 'composer_model_chip.dart';
import 'composer_permission_mode_chip.dart';
import 'composer_send_stop_button.dart';
import 'composer_workspace_warning.dart';
import 'package:sanad_client/features/dictation/presentation/widgets/dictation_composer_backdrop.dart';
import 'package:sanad_client/core/theme/activity_animation_policy.dart';

/// The composer card: input field, attachment rail, and the bottom action row.
class ComposerContainer extends StatelessWidget {
  final SlashCommandTextController chatController;
  final FocusNode chatFocusNode;
  final ConversationInputAgentSlice agentSlice;
  final ConversationInputSlice inputSlice;
  final Capability capabilities;
  final Color inputBgColor;
  final Color borderColor;
  final Color dimTextColor;
  final Color chipBgColor;
  final void Function(SlashCommandEntry entry) onSelectSlashSuggestion;
  final void Function({
    MessageDeliveryIntent intent,
    SendLatencyStamp? sendStamp,
  }) onSendAttempt;
  final MessageDeliveryIntent lastSendIntent;
  final VoidCallback? onStop;
  final String? sessionId;
  final Future<bool> Function() onConfirmFullAccess;
  final GlobalKey<PopupMenuButtonState<String>> agentSelectorKey;
  final Future<void> Function(DeviceConfig? activeAgent) onPickAndCreateWorkspace;
  final Future<List<XFile>> Function()? pickAttachmentFiles;
  final MobileAttachmentPicker? mobileAttachmentPicker;
  final bool supportsKeyboardSlashNavigation;
  final ComposerSlashCommandsState slashState;
  final BuildContext context;
  final int maxLines;

  const ComposerContainer({
    required this.chatController,
    required this.chatFocusNode,
    required this.agentSlice,
    required this.inputSlice,
    required this.capabilities,
    required this.inputBgColor,
    required this.borderColor,
    required this.dimTextColor,
    required this.chipBgColor,
    required this.onSelectSlashSuggestion,
    required this.onSendAttempt,
    this.lastSendIntent = MessageDeliveryIntent.auto,
    required this.onStop,
    required this.onConfirmFullAccess,
    required this.agentSelectorKey,
    required this.onPickAndCreateWorkspace,
    this.pickAttachmentFiles,
    this.mobileAttachmentPicker,
    required this.supportsKeyboardSlashNavigation,
    required this.slashState,
    required this.context,
    required this.maxLines,
    this.sessionId,
  });

  @override
  Widget build(BuildContext context) {
    final composerCard = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
          if (inputSlice.requiresWorkspace && inputSlice.selectedWorkspace == null) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: ComposerWorkspaceWarning(
                onRefresh: () => context.read<ConversationInputCubit>().refreshWorkspaces(),
              ),
            ),
          ],
          _buildAttachmentRail(context),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: MultilineSubmissionShortcuts(
              controller: chatController,
              onSubmit: () {
                if (slashState.activeQuery != null && slashState.visibleEntries.isNotEmpty) {
                  onSelectSlashSuggestion(slashState.visibleEntries[slashState.highlightedIndex]);
                  return;
                }
                onSendAttempt(
                  intent: MessageDeliveryIntent.auto,
                  sendStamp: ConversationLatencyTrace.instance.captureSendStamp(),
                );
              },
              additionalDesktopBindings: {
                if (supportsKeyboardSlashNavigation && slashState.visibleEntries.isNotEmpty)
                  const SingleActivator(LogicalKeyboardKey.arrowDown, includeRepeats: false): () {
                    context.read<ComposerSlashCommandsCubit>().moveHighlight(1);
                  },
                if (supportsKeyboardSlashNavigation && slashState.visibleEntries.isNotEmpty)
                  const SingleActivator(LogicalKeyboardKey.arrowUp, includeRepeats: false): () {
                    context.read<ComposerSlashCommandsCubit>().moveHighlight(-1);
                  },
                if (slashState.visibleEntries.isNotEmpty)
                  const SingleActivator(LogicalKeyboardKey.escape, includeRepeats: false): () {
                    context.read<ComposerSlashCommandsCubit>().clear();
                  },
                // Escape also abandons a pending "send after dictation" wait.
                // The slash menu owns Escape when it is open, hence the guard.
                if (slashState.visibleEntries.isEmpty && (maybeDictationCubit(context)?.state.awaitingSend ?? false))
                  const SingleActivator(LogicalKeyboardKey.escape, includeRepeats: false): () {
                    readDictationCubit(context)?.cancelPendingSend();
                  },
                const SingleActivator(LogicalKeyboardKey.enter, meta: true, includeRepeats: false): () {
                  onSendAttempt(
                    intent: MessageDeliveryIntent.queue,
                    sendStamp: ConversationLatencyTrace.instance.captureSendStamp(),
                  );
                },
                const SingleActivator(
                  LogicalKeyboardKey.enter,
                  control: true,
                  includeRepeats: false,
                ): () {
                  onSendAttempt(
                    intent: MessageDeliveryIntent.queue,
                    sendStamp: ConversationLatencyTrace.instance.captureSendStamp(),
                  );
                },
              },
              child: ValueListenableBuilder<TextEditingValue>(
                valueListenable: chatController,
                builder: (context, value, _) {
                  final plainText = chatController.exportPlainText();
                  final ambientDirection = Directionality.of(context);
                  final textDirection = plainText.trim().isEmpty
                      ? ambientDirection
                      : TextUtils.getTextDirection(plainText);
                  return TextField(
                    cursorOpacityAnimates: ActivityAnimationPolicy.allowCaretOpacityAnimation,
                    key: const Key('chat_input'),
                    controller: chatController,
                    focusNode: chatFocusNode,
                    // Desktop/web keep main's outside-tap dismissal (#488).
                    // On mobile, ComposerTapDismissRegion classifies
                    // deliberate tap-ups so scrolling and holds never
                    // dismiss, and this callback stays a no-op.
                    onTapOutside: AppPlatform.isMobile ? (_) {} : (_) => chatFocusNode.unfocus(),
                    style: (Theme.of(context).textTheme.bodyMedium ?? const TextStyle()).copyWith(
                      color: Theme.of(context).colorScheme.onSurface,
                      fontSize: 15,
                      height: 1.5,
                    ),
                    keyboardType: TextInputType.multiline,
                    textInputAction: TextInputAction.newline,
                    maxLines: maxLines,
                    minLines: 1,
                    textAlign: textDirection == TextDirection.rtl ? TextAlign.right : TextAlign.left,
                    textDirection: textDirection,
                    decoration: InputDecoration(
                      hintText: AppLocalizations.of(context)!.composerHint,
                      hintStyle: (Theme.of(context).textTheme.bodyMedium ?? const TextStyle()).copyWith(
                        color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.35),
                        fontSize: 15,
                      ),
                      border: InputBorder.none,
                      isDense: true,
                      contentPadding: EdgeInsets.zero,
                    ),
                  );
                },
              ),
            ),
          ),
          _buildBottomRow(context),
        ],
    );

    final focusSurface = GestureDetector(
      key: const Key('composer_focus_surface'),
      behavior: HitTestBehavior.opaque,
      onTap: chatFocusNode.requestFocus,
      child: composerCard,
    );
    final surface = AppPlatform.isMobile ? TextFieldTapRegion(child: focusSurface) : focusSurface;
    return _ComposerDeviceOnlineEdge(
      activeAgent: agentSlice.activeAgent,
      child: _ComposerWordFadeVsync(controller: chatController, child: surface),
    );
  }

  Widget _buildAttachmentRail(BuildContext context) {
    final cubit = maybeInputCubit(context);
    if (cubit == null) return const SizedBox.shrink();
    return BlocBuilder<ConversationInputCubit, ConversationInputState>(
      bloc: cubit,
      buildWhen: (previous, current) =>
          previous.draftAttachments != current.draftAttachments || previous.attachmentError != current.attachmentError,
      builder: (context, state) => ComposerAttachmentRail(
        attachments: state.draftAttachments,
        error: state.attachmentError,
        borderColor: borderColor,
        dimTextColor: dimTextColor,
        onRetry: (id) {
          final current = cubit.state;
          if (current.isSubmittingMessage ||
              !current.draftAttachments.any((a) => a.id == id && a.status == DraftAttachmentStatus.failed)) {
            return;
          }
          // Let Send explain the block without consuming the failed tile's retry.
          if (!current.draftAttachments.any((a) => a.isUnavailable)) {
            cubit.retryFailedSubmission(id);
          }
          onSendAttempt(
            intent: lastSendIntent,
            sendStamp: ConversationLatencyTrace.instance.captureSendStamp(),
          );
        },
      ),
    );
  }

  /// Desktop and web open the document dialog directly. Mobile first offers
  /// the camera, the photo library, or that same dialog as `Files`.
  Future<void> _handleAddAttachment(BuildContext context) async {
    if (!AppPlatform.isMobile) {
      await _pickFiles(context);
      return;
    }
    final picker = mobileAttachmentPicker ?? MobileAttachmentPicker();
    await _recoverLostMobileCapture(context, picker);
    if (!context.mounted) return;
    dismissComposerKeyboardForOverlay(context);
    final source = await showAttachmentSourceSheet(context);
    if (source == null || !context.mounted) return;
    switch (source) {
      case AttachmentSource.files:
        await _pickFiles(context);
      case AttachmentSource.camera:
        await _pickFromMobileSource(context, picker, fromCamera: true);
      case AttachmentSource.gallery:
        await _pickFromMobileSource(context, picker, fromCamera: false);
    }
  }

  /// Android can destroy the activity that started the camera intent; the
  /// platform keeps that capture and hands it back once, so it is admitted
  /// through the same routing matrix instead of being lost.
  Future<void> _recoverLostMobileCapture(BuildContext context, MobileAttachmentPicker picker) async {
    if (!AppPlatform.isAndroid) return;
    final files = await picker.recoverLostCapture();
    if (!context.mounted || files.isEmpty) return;
    await attachFiles(context, files);
  }

  Future<void> _pickFromMobileSource(
    BuildContext context,
    MobileAttachmentPicker picker, {
    required bool fromCamera,
  }) async {
    final List<XFile> files;
    try {
      files = fromCamera ? await picker.pickFromCamera() : await picker.pickFromGallery();
    } catch (_) {
      if (context.mounted) {
        ToastUtils.showError(context, AppLocalizations.of(context)!.attachmentPickerFailed);
      }
      return;
    }
    if (!context.mounted || files.isEmpty) return;
    await attachFiles(context, files);
  }

  Future<void> _pickFiles(BuildContext context) async {
    final files = await (pickAttachmentFiles ?? openFiles)();
    await attachFiles(context, files);
  }

  /// Routes picked files through the shared composer attachment matrix.
  ///
  /// The picker, mobile capture recovery, and the driver-only attach hook all
  /// use this one entry so attachment behavior is never forked.
  Future<List<ComposerRouteResult>> attachFiles(BuildContext context, List<XFile> files) async {
    final items = <ComposerRoutableItem>[];
    for (final file in files) {
      items.add(await ComposerRoutableItem.fromXFile(file));
    }
    final cubit = maybeInputCubit(context);
    var results = const <ComposerRouteResult>[];
    if (cubit != null && items.isNotEmpty) {
      results = await ComposerInputRouter.routeItems(
        items: items,
        controller: chatController,
        inputCubit: cubit,
        activeAgent: agentSlice.activeAgent,
        capability: capabilities,
        source: DraftAttachmentSource.picker,
        draftScope: ConversationInputCubit.draftScopeKey(deviceId: agentSlice.activeAgent?.id, sessionId: sessionId),
      );
    }
    // A cancelled mobile picker leaves the IME hidden, so focus would raise it
    // again over the composer; only an attached item returns focus on mobile.
    // Desktop and web keep their main behavior.
    if (!AppPlatform.isMobile || items.isNotEmpty) {
      chatFocusNode.requestFocus();
    }
    return results;
  }

  Widget _buildBottomRow(BuildContext context) {
    final dictationCubit = maybeDictationCubit(context);
    if (dictationCubit == null) {
      return _buildBottomRowContent(context, dictationActive: false);
    }
    // The row stays in dictation mode for the whole session, including
    // finalizing and a pending send, so x is always reachable.
    return BlocBuilder<DictationCubit, DictationState>(
      bloc: dictationCubit,
      buildWhen: (previous, current) => previous.status != current.status || previous.isActive != current.isActive,
      builder: (context, state) => _buildBottomRowContent(
        context,
        dictationActive: state.isActive,
      ),
    );
  }

  Widget _buildBottomRowContent(
    BuildContext context, {
    required bool dictationActive,
  }) {
    final hasPendingRequest = inputSlice.pendingSuspendedRequest != null;

    // The picker is the only route to provider setup, so it stays available
    // whether or not the device has a capability snapshot or a configured
    // provider. An empty catalog is a valid picker state, not a reason to hide
    // the control.

    // Dictation is optional surface-wise: when the app shell has not provided a
    // cubit (some composer tests, embedded composers), the mic simply does not
    // render. When it is provided, visibility follows the agent, never the
    // capability — the capability only styles the inactive state.
    DictationCubit? dictationCubit;
    try {
      dictationCubit = context.read<DictationCubit>();
    } on Object {
      dictationCubit = null;
    }
    final canDictate = dictationCubit != null && agentSlice.activeAgent != null;
    final l10n = AppLocalizations.of(context)!;

    // The leading control turns into x while dictating: one key, one tap path.
    Widget buildLeading(BuildContext context, double o) {
      final scheme = Theme.of(context).colorScheme;
      final label = dictationActive ? l10n.dictationCancelTooltip : l10n.attachmentAdd;
      final width = 30 + 6 * o;
      return Semantics(
        label: label,
        button: true,
        child: SizedBox(
          width: width,
          height: 36,
          child: IconButton(
            key: const Key('composer_add_attachment'),
            tooltip: label,
            onPressed: () {
              if (dictationActive) {
                final cubit = dictationCubit;
                if (cubit != null) unawaited(cubit.abort());
                return;
              }
              unawaited(_handleAddAttachment(context));
            },
            padding: EdgeInsets.zero,
            constraints: BoxConstraints.tightFor(width: width, height: 36),
            style: IconButton.styleFrom(
              backgroundColor: scheme.onSurface.withValues(alpha: 0.12 * o),
              disabledBackgroundColor: Colors.transparent,
              shape: const CircleBorder(),
            ),
            icon: Transform.rotate(
              angle: 45 * o * math.pi / 180,
              child: Icon(
                Symbols.add,
                size: 22,
                color: Color.lerp(dimTextColor, scheme.onSurface, o),
              ),
            ),
          ),
        ),
      );
    }

    Widget buildSend(BuildContext context, bool recordingLook) => ValueListenableBuilder<TextEditingValue>(
      valueListenable: chatController,
      builder: (context, value, _) {
        return ComposerSendStopButton(
          agentSlice: agentSlice,
          inputSlice: inputSlice,
          capabilities: capabilities,
          chatController: chatController,
          onSendAttempt: onSendAttempt,
          onStop: onStop,
          dimTextColor: dimTextColor,
          dictationLook: recordingLook,
        );
      },
    );

    Widget buildMic(BuildContext context, bool recordingLook) {
      return DictationMicButton(
        chatController: chatController,
        device: agentSlice.activeAgent,
        scopeKey: sessionId,
        focusNode: chatFocusNode,
        dimTextColor: dimTextColor,
        recordingLook: recordingLook,
      );
    }

    // One row for every width: the row's own width decides the selector shape,
    // and the model chip is the only flexible child, so nothing ever wraps.
    return LayoutBuilder(
      builder: (context, constraints) {
        final rowCompact = AppPlatform.isMobile || constraints.maxWidth < 600;
        final modelChip = _ComposerBoundModelChip(
          agentSlice: agentSlice,
          inputSlice: inputSlice,
          capabilities: capabilities,
          dimTextColor: dimTextColor,
          chipBgColor: chipBgColor,
          borderColor: borderColor,
          rowWidth: rowCompact ? ComposerModelChip.composerRowWidthCompact : ComposerModelChip.composerRowWidthWide,
        );
        final thinkingModeChip = RouteThinkingModeSelector(
          capabilities: capabilities,
          inputSlice: inputSlice,
          activeAgent: agentSlice.activeAgent,
          sessionId: sessionId,
          chipBuilder: (context, label, {required enabled}) => _buildThinkingModeChipShell(
            context,
            label: label,
            enabled: enabled,
            compact: rowCompact,
          ),
        );
        final showPermission = ComposerPermissionGate.shouldShow(
          hasPendingRequest: hasPendingRequest,
          capabilities: capabilities,
          inputSlice: inputSlice,
        );
        const gap = SizedBox(width: 5);
        final chips = Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            if (showPermission) ...[
              ComposerPermissionModeChip(
                permissionMode: inputSlice.permissionMode,
                isLoadingPermissionMode: inputSlice.isLoadingPermissionMode,
                iconOnly: rowCompact,
                dimTextColor: dimTextColor,
                chipBgColor: chipBgColor,
                borderColor: borderColor,
                onConfirmFullAccess: onConfirmFullAccess,
                workspacePath: inputSlice.selectedWorkspace?.path,
                deviceId: agentSlice.activeAgent?.id,
                sessionId: sessionId,
                workspaceId: inputSlice.selectedWorkspace?.id,
              ),
              gap,
            ],
            // Permission stays beside +, free space separates it from the
            // thinking-model pair, and thinking sits directly beside the model.
            Expanded(
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [thinkingModeChip, gap, Flexible(child: modelChip)],
                ),
              ),
            ),
          ],
        );
        return ComposerModeRow(
          key: const Key('composer_bottom_row'),
          dictating: dictationActive,
          chips: chips,
          leadingBuilder: buildLeading,
          meterBuilder: (context, progress) => DictationComposerBackdrop(
            progress: progress,
            visible: dictationActive || progress > 0,
          ),
          micBuilder: canDictate ? buildMic : null,
          sendBuilder: buildSend,
        );
      },
    );
  }

  Widget _buildThinkingModeChipShell(
    BuildContext context, {
    required String label,
    required bool enabled,
    required bool compact,
  }) {
    final color = dimTextColor;
    final decoration = BoxDecoration(
      color: chipBgColor.withValues(alpha: 0.50),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: borderColor),
    );
    if (compact) {
      final iconOnly = Container(
        width: 36,
        height: 36,
        decoration: decoration,
        alignment: Alignment.center,
        child: Icon(Symbols.neurology, size: 20, color: color),
      );
      return Opacity(
        opacity: enabled ? 1 : 0.55,
        child: Semantics(label: label, button: enabled, child: iconOnly),
      );
    }
    return Opacity(
      opacity: enabled ? 1 : 0.55,
      child: Container(
        constraints: const BoxConstraints(minHeight: 36),
        padding: const EdgeInsets.symmetric(horizontal: 7),
        decoration: decoration,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Symbols.neurology, size: 16, color: color),
            const SizedBox(width: 5),
            // The always-visible control must stay horizontally bounded in a
            // narrow composer: the label shrinks instead of overflowing the row.
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.text(context, color: color, fontSize: 12),
              ),
            ),
            if (enabled) ...[
              const SizedBox(width: 5),
              Icon(Icons.keyboard_arrow_down, size: 13, color: color),
            ],
          ],
        ),
      ),
    );
  }
}

/// The composer's single Offline->Online edge forwarder for every capability
/// shape (including catalog-only composers without thinking controls). It stays
/// mounted for the composer lifetime, so names/snapshot recovery receives one
/// owner delivery per edge instead of forwarding from individual controls.
class _ComposerDeviceOnlineEdge extends StatefulWidget {
  final DeviceConfig? activeAgent;
  final Widget child;

  const _ComposerDeviceOnlineEdge({
    required this.activeAgent,
    required this.child,
  });

  @override
  State<_ComposerDeviceOnlineEdge> createState() => _ComposerDeviceOnlineEdgeState();
}

class _ComposerDeviceOnlineEdgeState extends State<_ComposerDeviceOnlineEdge> {
  @override
  void didUpdateWidget(covariant _ComposerDeviceOnlineEdge oldWidget) {
    super.didUpdateWidget(oldWidget);
    final previous = oldWidget.activeAgent;
    final current = widget.activeAgent;
    if (previous == null || current == null) return;
    if (previous.canonicalDeviceKey != current.canonicalDeviceKey) return;
    if (previous.isOnline || !current.isOnline) return;
    if (!getIt.isRegistered<ProviderUsageCubit>()) return;
    getIt<ProviderUsageCubit>().noteDeviceCameOnline(agent: current);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Supplies vsync for the editor, independently of the lifetime of its mic.
class _ComposerWordFadeVsync extends StatefulWidget {
  const _ComposerWordFadeVsync({required this.controller, required this.child});

  final SlashCommandTextController controller;
  final Widget child;

  @override
  State<_ComposerWordFadeVsync> createState() => _ComposerWordFadeVsyncState();
}

class _ComposerWordFadeVsyncState extends State<_ComposerWordFadeVsync> with TickerProviderStateMixin {
  @override
  void initState() {
    super.initState();
    widget.controller.setDictationFadeVsync(this);
  }

  @override
  void didUpdateWidget(covariant _ComposerWordFadeVsync oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller == widget.controller) return;
    oldWidget.controller.setDictationFadeVsync(null);
    widget.controller.setDictationFadeVsync(this);
  }

  @override
  void dispose() {
    widget.controller.setDictationFadeVsync(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Binds the composer's conversation state to the reusable
/// [ComposerModelChip]: it resolves the effective route, supplies the live
/// context usage, and forwards a pick to the composer's input cubit.
class _ComposerBoundModelChip extends StatelessWidget {
  final ConversationInputAgentSlice agentSlice;
  final ConversationInputSlice inputSlice;
  final Capability capabilities;
  final Color dimTextColor;
  final Color chipBgColor;
  final Color borderColor;
  final double rowWidth;

  const _ComposerBoundModelChip({
    required this.agentSlice,
    required this.inputSlice,
    required this.capabilities,
    required this.dimTextColor,
    required this.chipBgColor,
    required this.borderColor,
    required this.rowWidth,
  });

  @override
  Widget build(BuildContext context) {
    final selectedSession = context.select<SessionCubit, Session?>((cubit) => cubit.state.selectedSession);
    final contextUsage = context.select<SessionMessagesCubit, LlmUsageSnapshot?>(
      (cubit) => latestContextUsage(cubit.state.messages),
    );

    final providerId = ComposerModelChip.resolveProviderId(
      nextMessageProviderId: inputSlice.nextMessageProviderId,
      session: selectedSession,
    );
    final modelId = ComposerModelChip.resolveModelId(
      nextMessageModel: inputSlice.nextMessageModel,
      session: selectedSession,
    );
    final usageCubit = getIt.isRegistered<ProviderUsageCubit>() ? getIt<ProviderUsageCubit>() : null;
    final displayOwnerKey = ProviderModelSnapshotDisplay.ownerKeyFor(
      conversationId: selectedSession?.id,
      logicalDeviceKey: agentSlice.activeAgent?.canonicalDeviceKey ?? usageCubit?.localDeviceId,
      providerId: providerId,
      modelId: modelId,
    );

    return ComposerModelChip(
      activeAgent: agentSlice.activeAgent,
      providerId: providerId,
      modelId: modelId,
      contextUsage: contextUsage,
      session: selectedSession,
      displayOwnerKey: displayOwnerKey,
      dimTextColor: dimTextColor,
      chipBgColor: chipBgColor,
      borderColor: borderColor,
      dismissComposerKeyboardOnOpen: true,
      inComposerRow: true,
      composerRowWidth: rowWidth,
      onModelSelected: (providerId, modelId) {
        unawaited(
          context.read<ConversationInputCubit>().selectModel(
            scope: capabilities.modelSelectionScope,
            providerId: providerId,
            model: modelId,
          ),
        );
      },
    );
  }
}
