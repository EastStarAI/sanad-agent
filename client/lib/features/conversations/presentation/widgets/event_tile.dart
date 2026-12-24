import 'dart:async';

import 'package:flutter/material.dart';
import 'package:sanad_client/core/presentation/activity/activity_dots_indicator.dart';
import 'package:sanad_client/features/conversations/presentation/utils/numbered_label.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_clock_scope.dart';
import 'package:sanad_client/utils/format_utils.dart';
import 'package:sanad_client/utils/link_utils.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/plan_task_list.dart';
import 'package:sanad_client/shared/widgets/copy_button.dart';
import 'package:sanad_client/shared/widgets/file_extension_icon.dart';
import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/compaction_event_snapshot.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/compaction_event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/utils/text_utils.dart';
import 'package:sanad_client/features/conversations/presentation/utils/tool_presentation_helper.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/file_tool_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/terminal_tool_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/web_tool_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/ask_user_tool_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/background_tool_controls.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/generic_tool_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/moved_tool_waiting_view.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/skill_load_tool_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/view_image_tool_card.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/user_message_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_fork_event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/failed_turn_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/app_markdown_renderer.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_arm.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/streamed_markdown_reveal.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_probe.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_scope.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_open_intent.dart';

enum ToolWaitingIndicator { none, permission, question }

class EventTile extends StatefulWidget {
  final CanonicalEvent event;
  final bool? isExpanded;
  final ValueChanged<bool>? onToggleExpanded;
  final Future<void> Function(String requestId)? onCancelPendingSteer;
  final bool isCancellingPendingSteer;
  final Future<void> Function(String messageId)? onSendPendingSteerNow;
  final bool isSendNowInFlight;
  final bool supportsPendingSteerSendNow;
  final bool canReplay;
  final bool isEditing;
  final bool isReplayPending;
  final TextEditingController? editController;
  final VoidCallback? onBeginEdit;
  final VoidCallback? onCancelEdit;
  final Future<void> Function()? onSubmitEdit;
  final Future<void> Function()? onRetry;
  final bool isLatestActiveRoot;
  final Future<void> Function()? onChangeModelProvider;
  final bool canFork;
  final bool isForkPending;
  final Future<void> Function()? onFork;
  final ToolWaitingIndicator waitingIndicator;
  final ViewImageMediaLoader? viewImageMediaLoader;
  final UserAttachmentMediaLoader? userAttachmentMediaLoader;
  final String? sessionId;
  final List<InlineEditAttachment> editAttachments;
  final String? editAttachmentError;
  final Future<void> Function()? onAddEditAttachment;
  final ValueChanged<String>? onRemoveEditAttachment;
  final ValueChanged<String>? onRetryEditAttachment;
  final VoidCallback? onDismissEditAttachmentError;

  /// Whether streamed assistant reveal must bypass pacing for this row. The
  /// default keeps all non-timeline callers on the direct full-text path.
  final bool streamRevealBypassed;

  /// Post-frame callback after a committed reveal growth, owned by the outer
  /// timeline follow logic.
  final VoidCallback? onStreamedRevealLayout;

  /// The tool output of the machine-origin second entry paired with a moved
  /// question, so its row shows the answer once.
  final String? backgroundResultOutput;

  const EventTile({
    super.key,
    required this.event,
    this.sessionId,
    this.isExpanded,
    this.onToggleExpanded,
    this.onCancelPendingSteer,
    this.isCancellingPendingSteer = false,
    this.onSendPendingSteerNow,
    this.isSendNowInFlight = false,
    this.supportsPendingSteerSendNow = false,
    this.canReplay = false,
    this.isEditing = false,
    this.isReplayPending = false,
    this.editController,
    this.onBeginEdit,
    this.onCancelEdit,
    this.onSubmitEdit,
    this.onRetry,
    this.isLatestActiveRoot = false,
    this.onChangeModelProvider,
    this.canFork = false,
    this.isForkPending = false,
    this.onFork,
    this.waitingIndicator = ToolWaitingIndicator.none,
    this.viewImageMediaLoader,
    this.userAttachmentMediaLoader,
    this.editAttachments = const [],
    this.editAttachmentError,
    this.onAddEditAttachment,
    this.onRemoveEditAttachment,
    this.onRetryEditAttachment,
    this.onDismissEditAttachmentError,
    this.streamRevealBypassed = true,
    this.onStreamedRevealLayout,
    this.backgroundResultOutput,
  });

  @override
  State<EventTile> createState() => _EventTileState();
}

class _EventTileState extends State<EventTile> with TickerProviderStateMixin {
  bool _isExpanded = true;
  late AnimationController _expansionController;
  late Animation<double> _expansionAnimation;
  final MarkdownMessageBidi _primaryMarkdownBidi = MarkdownMessageBidi();
  final AssistantMarkdownMaterializationTracker _materializationTracker =
      AssistantMarkdownMaterializationTracker();
  // ── Lifecycle ─────────────────────────────────────────────────────────────

  @override
  void initState() {
    super.initState();
    _initAnimations();
    _initExpansionState();
  }

  void _initAnimations() {
    _expansionController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
    );

    _expansionController.addStatusListener((status) {
      if (status == AnimationStatus.dismissed || status == AnimationStatus.completed) {
        if (mounted) {
          setState(() {});
        }
      }
    });

    _expansionAnimation = CurvedAnimation(
      parent: _expansionController,
      curve: Curves.easeInOut,
    );
  }

  void _initExpansionState() {
    if (widget.event.toolName == 'system_ask_user') {
      _isExpanded = true;
    } else if (widget.isExpanded != null) {
      _isExpanded = widget.isExpanded!;
    } else {
      // Default fallback if no external state is provided
      _isExpanded =
          widget.event.kind == EventKind.userMessage ||
          widget.event.kind == EventKind.finalAnswer ||
          widget.event.isMediaToolEvent;
    }

    if (_isExpanded) {
      _expansionController.value = 1.0;
    }
  }

  @override
  void didUpdateWidget(covariant EventTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.event.toolName == 'system_ask_user') {
      _setExpanded(true, notifyParent: false, rebuild: false);
      return;
    }

    if (widget.isExpanded != null && widget.isExpanded != oldWidget.isExpanded) {
      _setExpanded(widget.isExpanded!, notifyParent: false, rebuild: false);
    }
  }

  @override
  void dispose() {
    _expansionController.dispose();
    super.dispose();
  }

  void _toggleExpanded() {
    _setExpanded(!_isExpanded);
  }

  void _setExpanded(
    bool expanded, {
    bool notifyParent = true,
    bool rebuild = true,
  }) {
    if (_isExpanded == expanded) return;

    void apply() {
      _isExpanded = expanded;
      if (expanded) {
        unawaited(_expansionController.forward());
      } else {
        unawaited(_expansionController.reverse());
      }
    }

    if (rebuild) {
      setState(apply);
    } else {
      apply();
    }
    if (notifyParent) widget.onToggleExpanded?.call(expanded);
  }

  // ── Build Methods ─────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    if (widget.event.isFailedTurn) {
      return FailedTurnTile(
        event: widget.event,
        isLatestRoot: widget.isLatestActiveRoot,
        isReplayPending: widget.isReplayPending,
        onRetry: widget.onRetry,
        onChangeModelProvider: widget.onChangeModelProvider,
      );
    }
    if (widget.event.isBackgroundResult) {
      return BackgroundResultEventTile(event: widget.event);
    }
    switch (widget.event.kind) {
      case EventKind.finalAnswer:
        return _buildPrimaryResponse(context, showFinalFooter: true);
      case EventKind.thinking:
        // Streaming assistant text renders exactly like the final answer
        // (full-width markdown, copy action) but without the final footer and
        // without the transient "Thinking"/"Thoughts" header label.
        return _buildPrimaryResponse(context, showCopyAction: true);
      case EventKind.reasoning:
        // Provider reasoning is a transient, live-only artifact rendered like
        // a running tool row: a small spinner, a dim "Thinking:" label, and
        // the first few content words. It is removed from state as soon as a
        // successor event arrives, so it never appears from history.
        return _buildReasoningRow(context);
      case EventKind.userMessage:
        return UserMessageTile(
          event: widget.event,
          sessionId: widget.sessionId ?? widget.event.sessionId,
          onCancelPendingSteer: widget.onCancelPendingSteer,
          isCancellingPendingSteer: widget.isCancellingPendingSteer,
          onSendPendingSteerNow: widget.onSendPendingSteerNow,
          isSendNowInFlight: widget.isSendNowInFlight,
          supportsPendingSteerSendNow: widget.supportsPendingSteerSendNow,
          canReplay: widget.canReplay,
          isEditing: widget.isEditing,
          isReplayPending: widget.isReplayPending,
          editController: widget.editController,
          onBeginEdit: widget.onBeginEdit,
          onCancelEdit: widget.onCancelEdit,
          onSubmitEdit: widget.onSubmitEdit,
          onRetry: widget.onRetry,
          attachmentMediaLoader: widget.userAttachmentMediaLoader,
          editAttachments: widget.editAttachments,
          editAttachmentError: widget.editAttachmentError,
          onAddEditAttachment: widget.onAddEditAttachment,
          onRemoveEditAttachment: widget.onRemoveEditAttachment,
          onRetryEditAttachment: widget.onRetryEditAttachment,
          onDismissEditAttachmentError: widget.onDismissEditAttachmentError,
        );
      case EventKind.informational:
        if (widget.event.metadata?['informational_kind'] == 'session_fork') {
          return ConversationForkEventTile(event: widget.event);
        }
        return _buildInformational(context);
      default:
        return _buildCollapsibleEvent(context);
    }
  }

  Widget _buildInformational(BuildContext context) {
    if (widget.event.metadata?['compaction_event'] == true) {
      final metadata = widget.event.metadata ?? const {};
      final snapshot = CompactionEventSnapshot(
        sessionId: widget.event.sessionId ?? '',
        compactionId: metadata['compaction_id']?.toString() ?? widget.event.id,
        status: widget.event.status,
        trigger: CompactionTriggerKind.fromWire(
          metadata['compaction_trigger'] ?? 'manual',
        ),
        failureReason: metadata['failure_reason']?.toString() ?? metadata['failureReason']?.toString(),
        failureStage: metadata['failure_stage']?.toString() ?? metadata['failureStage']?.toString(),
        failureCause: metadata['failure_cause']?.toString() ?? metadata['failureCause']?.toString(),
        contextWindowTokens: metadata['context_window_tokens'] as int?,
        effectiveInputBudgetTokens: metadata['effective_input_budget_tokens'] as int?,
        autoThresholdTokens: metadata['auto_threshold_tokens'] as int?,
        estimatedRequestTokensBefore: metadata['estimated_request_tokens_before'] as int?,
        estimatedRequestTokensAfter: metadata['estimated_request_tokens_after'] as int?,
        beforeMeasurementKind: metadata['before_measurement_kind']?.toString(),
        providerConfirmedRequestTokensAfter: metadata['provider_confirmed_request_tokens_after'] as int?,
        retainedTailTokens: metadata['retained_tail_tokens'] as int?,
        durationMs: metadata['duration_ms'] as int?,
      );
      return CompactionEventTile(snapshot: snapshot);
    }

    return Semantics(
      label: AppLocalizations.of(context)!.sessionRouteChanged,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.swap_horiz,
              size: 16,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                widget.event.text,
                style: AppTypography.text(
                  context,
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPrimaryResponse(
    BuildContext context, {
    bool showFinalFooter = false,
    bool showCopyAction = false,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildPrimaryMarkdown(context),
          if (showFinalFooter) ...[
            const SizedBox(height: 8),
            _buildFinalAnswerFooter(context),
          ] else if (showCopyAction) ...[
            const SizedBox(height: 8),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: CopyButton(
                text: widget.event.text,
                successMessage: 'Content copied to clipboard',
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Transient provider-reasoning row styled like a running tool call:
  /// a small spinner, a dim `Thinking:` prefix, then the first few words of
  /// the streamed reasoning content. Live-only; never rendered from history.
  Widget _buildReasoningRow(BuildContext context) {
    final color = Theme.of(context).colorScheme.onSurface;
    final isRunning = widget.event.status == EventStatus.running;
    final textDirection = Directionality.of(context);
    final isArabic = textDirection == TextDirection.rtl;
    final preview = _firstWords(widget.event.text, 5);

    return Semantics(
      label: AppLocalizations.of(context)!.thinkingLabel,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4.0, horizontal: 12.0),
        child: Directionality(
          textDirection: textDirection,
          child: Row(
            children: [
              if (isRunning)
                SizedBox(
                  width: kActivityDotsInlineSize,
                  height: kActivityDotsInlineSize,
                  child: ActivityDotsIndicator(
                    color: Theme.of(context).colorScheme.primary,
                  ),
                )
              else
                Icon(
                  Icons.psychology_outlined,
                  size: 18,
                  color: color.withValues(alpha: 0.4),
                ),
              const SizedBox(width: 8),
              Flexible(
                child: RichText(
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  text: TextSpan(
                    style: AppTypography.text(context, fontSize: 13, letterSpacing: 0.5),
                    children: [
                      TextSpan(
                        text: isArabic ? 'تفكير: ' : 'Thinking: ',
                        style: TextStyle(
                          color: color.withValues(alpha: 0.4),
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      if (preview.isNotEmpty)
                        TextSpan(
                          text: preview,
                          style: TextStyle(
                            color: isRunning ? Theme.of(context).colorScheme.primary : color.withValues(alpha: 0.55),
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _firstWords(String text, int count) {
    final words = text.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) return '';
    return words.take(count).join(' ');
  }

  Widget _buildPrimaryMarkdown(BuildContext context) {
    final text = widget.event.text;
    final view = widget.event.textView;
    final probe = MarkdownRenderScope.maybeOf(context)?.probe;
    _materializationTracker.record(text: text, view: view, probe: probe);
    _primaryMarkdownBidi.update(
      text,
      viewIdentity: view,
      onScan: probe?.recordDirectionScan,
    );
    return AssistantMarkdownBody(
      eventId: widget.event.id,
      eventStatus: widget.event.status,
      data: text,
      textView: view,
      direction: _primaryMarkdownBidi.direction,
      containsRtl: _primaryMarkdownBidi.containsRtl,
      streamRevealBypassed: widget.streamRevealBypassed,
      blockMode: !useLockedMarkdownArm,
      assistantProbe: true,
      onTapLink: _onTapLink,
      onLayoutChanged: widget.onStreamedRevealLayout,
    );
  }

  Widget _buildFinalAnswerFooter(BuildContext context) {
    final metaParts = EventMetadataFormatter.responseMetaParts(
      widget.event,
      context,
    );
    final timestampText = EventMetadataFormatter.timestampText(
      widget.event.timestamp,
      context,
    );
    final subTextStyle = AppTypography.text(
      context,
      color: Theme.of(context).colorScheme.onSurfaceVariant.withValues(alpha: 0.8),
      fontSize: 11,
    );

    return Directionality(
      textDirection: TextDirection.ltr,
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 4,
        children: [
          if (timestampText.isNotEmpty)
            Tooltip(
              message: EventMetadataFormatter.dateTooltip(
                widget.event.timestamp,
                context,
              ),
              child: Text(
                timestampText,
                style: subTextStyle,
              ),
            ),
          for (int i = 0; i < metaParts.length; i++)
            Text(
              (i == 0 && timestampText.isEmpty) ? metaParts[i] : bulletLabel(metaParts[i]),
              style: subTextStyle,
            ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.canFork) ...[
                Semantics(
                  label: AppLocalizations.of(context)!.fork,
                  child: IconButton(
                    key: const Key('fork_conversation_button'),
                    tooltip: AppLocalizations.of(context)!.fork,
                    style: ConversationActionStyle.buttonStyle,
                    visualDensity: VisualDensity.compact,
                    constraints: ConversationActionStyle.constraints,
                    padding: EdgeInsets.zero,
                    onPressed: widget.isForkPending || widget.onFork == null ? null : () => unawaited(widget.onFork!()),
                    icon: widget.isForkPending
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: AppProgressIndicator(strokeWidth: 2),
                          )
                        : Icon(
                            Icons.account_tree_outlined,
                            size: ConversationActionStyle.iconSize,
                            color: ConversationActionStyle.iconColor(context),
                          ),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              CopyButton(
                text: widget.event.text,
                successMessage: 'Answer copied to clipboard',
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildCollapsibleEvent(BuildContext context) {
    if (widget.event.toolName == 'system_ask_user') {
      return _buildEventBody();
    }

    final bool isToolLike = widget.event.kind == EventKind.toolCall || widget.event.kind == EventKind.plan;
    final bool canExpand = isToolLike;

    return Column(children: [_buildEventHeader(canExpand), _buildEventBody()]);
  }

  // ── Sub-Components ────────────────────────────────────────────────────────

  Widget _buildEventHeader(bool canExpand) {
    final bool isError = widget.event.status == EventStatus.error;
    final textDirection = Directionality.of(context);
    final isArabic = textDirection == TextDirection.rtl;

    final Widget header = InkWell(
      onTap: canExpand ? _toggleExpanded : null,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4.0, horizontal: 12.0),
        child: Directionality(
          textDirection: textDirection,
          child: Row(
            children: [
              _buildStatusIndicator(context),
              const SizedBox(width: 8),
              Flexible(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    const double narrowHeaderWidth = 600.0;
                    final titleGroup = Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: ToolPresentationHelper.buildTitleWidget(
                            context: context,
                            event: widget.event,
                            titleColor: _getTitleColor(context),
                            textDirection: textDirection,
                            isArabic: isArabic,
                          ),
                        ),
                        if (canExpand) ...[
                          const SizedBox(width: 4),
                          RotationTransition(
                            turns: _expansionAnimation.drive(
                              Tween<double>(begin: 0.0, end: 0.25),
                            ),
                            child: Icon(
                              Icons.chevron_right,
                              color: Theme.of(context).colorScheme.onSurfaceVariant,
                              size: 20,
                            ),
                          ),
                        ],
                        _buildToolHeaderTimer(context),
                        if (isError) ...[
                          const SizedBox(width: 6),
                          Icon(
                            Icons.error_outline_rounded,
                            size: 14,
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ],
                      ],
                    );
                    final badge = BackgroundToolBadge(event: widget.event);
                    final controls = BackgroundToolControls(event: widget.event);
                    if (constraints.maxWidth < narrowHeaderWidth) {
                      // Wraps background badge and controls onto the next line
                      // on narrow rows so the open and cancel icons stay inside
                      // the viewport and tappable instead of overflowing right.
                      return Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        runSpacing: 2,
                        children: [titleGroup, badge, controls],
                      );
                    }
                    return Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(child: titleGroup),
                        badge,
                        controls,
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );

    return header;
  }

  Widget _buildToolHeaderTimer(BuildContext context) {
    if (widget.event.kind != EventKind.toolCall) {
      return const SizedBox.shrink();
    }

    final textStyle = AppTypography.text(
      context,
      fontSize: 11.5,
      fontWeight: FontWeight.w500,
      fontFeatures: const [FontFeature.tabularFigures()],
      color: Theme.of(context).colorScheme.onSurfaceVariant.withValues(alpha: 0.65),
    );

    if (widget.event.status == EventStatus.running) {
      final startedAt = DateTime.tryParse(
        widget.event.metadata?['started_at']?.toString() ?? '',
      );
      final startTime = startedAt ?? widget.event.timestamp;
      final clock = ConversationClockScope.maybeOf(context);
      if (clock != null) {
        return Padding(
          padding: const EdgeInsetsDirectional.only(start: 6),
          child: ValueListenableBuilder<DateTime>(
            valueListenable: clock,
            builder: (context, now, _) {
              final diff = now.difference(startTime);
              final text = EventMetadataFormatter.formatRuntime(
                diff.inMilliseconds < 0 ? 0 : diff.inMilliseconds,
              );
              return Text(
                text.isEmpty ? AppLocalizations.of(context)!.zeroSeconds : text,
                key: const Key('tool_header_timer'),
                style: textStyle,
              );
            },
          ),
        );
      }
      final diff = DateTime.now().difference(startTime);
      final text = EventMetadataFormatter.formatRuntime(
        diff.inMilliseconds < 0 ? 0 : diff.inMilliseconds,
      );
      return Padding(
        padding: const EdgeInsetsDirectional.only(start: 6),
        child: Text(
          text.isEmpty ? AppLocalizations.of(context)!.zeroSeconds : text,
          key: const Key('tool_header_timer'),
          style: textStyle,
        ),
      );
    }

    final runtimeMs =
        widget.event.runtimeMs ??
        (() {
          final raw = widget.event.metadata?['runtime_ms'];
          if (raw is num) return raw.toInt();
          final startedAt = DateTime.tryParse(widget.event.metadata?['started_at']?.toString() ?? '');
          final terminalAt = DateTime.tryParse(widget.event.metadata?['terminal_at']?.toString() ?? '');
          if (startedAt != null && terminalAt != null) {
            final diff = terminalAt.difference(startedAt).inMilliseconds;
            return diff >= 0 ? diff : null;
          }
          return null;
        })();
    if (runtimeMs != null) {
      final text = EventMetadataFormatter.formatRuntime(runtimeMs);
      if (text.isNotEmpty) {
        return Padding(
          padding: const EdgeInsetsDirectional.only(start: 6),
          child: Text(
            text,
            key: const Key('tool_header_runtime'),
            style: textStyle,
          ),
        );
      }
    }

    return const SizedBox.shrink();
  }

  Widget _buildEventBody() {
    // A moved call's first entry is written for the model. While the durable
    // task waits for the user, the row says so; the question row owns its own
    // waiting layout in AskUserToolTile.
    final background = widget.event.background;
    if (background != null &&
        background.isAwaitingUser &&
        widget.event.toolName != 'system_ask_user') {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
        child: MovedToolWaitingView(event: widget.event),
      );
    }

    final isAskUserRunning = widget.event.toolName == 'system_ask_user' && widget.event.status == EventStatus.running;
    final hasContent =
        (widget.event.text.trim().isNotEmpty ||
            widget.event.kind == EventKind.toolCall ||
            widget.event.kind == EventKind.plan) &&
        !isAskUserRunning;

    if (!hasContent) return const SizedBox.shrink();

    final isClosed = !_isExpanded && _expansionController.isDismissed;

    return SizeTransition(
      sizeFactor: _expansionAnimation,
      alignment: AlignmentDirectional.topStart,
      child: isClosed
          ? const SizedBox.shrink()
          : Container(
              margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 16),
              decoration: BoxDecoration(
                color: Theme.of(context).scaffoldBackgroundColor.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.05),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: SelectionArea(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 500),
                    child: SingleChildScrollView(child: _buildEventContent()),
                  ),
                ),
              ),
            ),
    );
  }

  Widget _buildStatusIndicator(BuildContext context) {
    if (widget.waitingIndicator != ToolWaitingIndicator.none) {
      final isQuestion = widget.waitingIndicator == ToolWaitingIndicator.question;
      return Semantics(
        label: isQuestion
            ? AppLocalizations.of(context)!.waitingForAnswer
            : AppLocalizations.of(context)!.waitingForPermission,
        child: Icon(
          isQuestion ? Icons.help_outline_rounded : Icons.shield_outlined,
          key: Key(
            isQuestion ? 'tool_waiting_question_icon' : 'tool_waiting_permission_icon',
          ),
          size: 18,
          color: Theme.of(context).colorScheme.tertiary,
        ),
      );
    }
    if (widget.event.status == EventStatus.running && widget.event.toolName != 'system_ask_user') {
      return Padding(
        padding: const EdgeInsets.all(2),
        child: SizedBox(
          width: kActivityDotsInlineSize,
          height: kActivityDotsInlineSize,
          child: ActivityDotsIndicator(
            key: const Key('tool_running_progress_indicator'),
            color: Theme.of(context).colorScheme.primary,
          ),
        ),
      );
    }

    final rawName = widget.event.toolName ?? '';
    final cleanName = ToolPresentationHelper.cleanToolTitle(rawName);
    if (widget.event.kind == EventKind.toolCall) {
      if (cleanName == 'Read' || cleanName == 'Write' || cleanName == 'Edit') {
        final fileName = ToolPresentationHelper.getToolDetailSuffix(
          widget.event,
        );
        if (fileName.isNotEmpty) {
          return FileExtensionIcon(fileName: fileName, size: 18);
        }
      } else if (cleanName == 'Ran' && !ToolPresentationHelper.wasNotRun(widget.event)) {
        return const FileExtensionIcon(fileName: 'terminal', size: 18);
      } else if (cleanName == 'Search' || cleanName == 'Grep') {
        return const FileExtensionIcon(fileName: 'search', size: 18);
      }
    }

    final (icon, color) = ToolPresentationHelper.getEventIconData(
      context,
      widget.event,
    );
    return Icon(icon, size: 18, color: color.withValues(alpha: 0.7));
  }

  Widget _buildEventContent() {
    switch (widget.event.kind) {
      case EventKind.toolCall:
        return _buildToolContent();
      case EventKind.plan:
        return PlanTaskList(plan: widget.event.plan);
      default:
        final text = widget.event.text;
        return Directionality(
          textDirection: TextUtils.getTextDirection(text),
          child: AppMarkdownRenderer(
            data: text,
            isFinal: false,
            onTapLink: _onTapLink,
          ),
        );
    }
  }

  Widget _buildToolContent() {
    final toolName = widget.event.toolName ?? '';
    final category = ToolPresentationHelper.cleanToolTitle(toolName);
    // A completed `system_screenshot` without media metadata is a text-only
    // outcome (route without image input, or a capture rejected by the image
    // policy) and keeps the regular tool presentation below.
    if (widget.event.rendersAsMediaCard) {
      return ViewImageToolCard(
        event: widget.event,
        loader: widget.viewImageMediaLoader,
      );
    }

    // A terminal result can arrive before its matching tool-use input during
    // live/history reconciliation. The specialized tile still unwraps and
    // renders that result safely without requiring a command suffix.
    if (category == 'Ran') {
      return Directionality(
        textDirection: TextDirection.ltr,
        child: TerminalToolTile(event: widget.event),
      );
    }

    final details = ToolPresentationHelper.getToolDetailSuffix(widget.event);

    // If we could not extract any suffix details, fall back to the old GenericToolTile (input/output JSON)
    if (details.isEmpty) {
      return Directionality(
        textDirection: TextDirection.ltr,
        child: GenericToolTile(event: widget.event),
      );
    }

    switch (category) {
      case 'Read':
      case 'Write':
      case 'Edit':
      case 'Search':
      case 'Grep':
        return Directionality(
          textDirection: TextDirection.ltr,
          child: FileToolTile(
            event: widget.event,
            isFullyExpanded: _isExpanded && _expansionController.isCompleted,
            // A tool row's path is untrusted conversation text; the panel's
            // open intent only forwards it to the viewer's Agent request.
            onOpenFile: RightPanelOpenIntent.maybeOpenFile(context),
          ),
        );
      case 'Search Web':
      case 'Fetch':
        return WebToolTile(event: widget.event);
      case 'Ask':
        return AskUserToolTile(
          event: widget.event,
          backgroundResultOutput: widget.backgroundResultOutput,
        );
      case 'Skill Load':
        return SkillLoadToolTile(event: widget.event);
      // todo : Memory presentation remains suspended until its UI is fixed.
      // case 'Memory':
      //   return MemoryToolTile(event: widget.event);
      default:
        return Directionality(
          textDirection: TextDirection.ltr,
          child: GenericToolTile(event: widget.event),
        );
    }
  }

  void _onTapLink(String text, String? href, String title) {
    unawaited(openExternalUrl(href));
  }

  // ── Helpers & Data ────────────────────────────────────────────────────────

  Color _getTitleColor(BuildContext context) {
    if (widget.event.status == EventStatus.running) {
      return Theme.of(context).colorScheme.primary;
    }
    if (widget.event.status == EventStatus.cancelled) {
      return Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6);
    }
    if (widget.event.kind == EventKind.error || widget.event.status == EventStatus.error) {
      return Theme.of(context).colorScheme.error;
    }
    return Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.7);
  }
}
