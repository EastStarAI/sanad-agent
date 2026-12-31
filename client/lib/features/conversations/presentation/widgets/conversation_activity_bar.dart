import 'dart:async';
import 'dart:math';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_clock_scope.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_timeline_projection.dart';
import 'package:sanad_client/features/conversations/presentation/utils/tool_presentation_helper.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_surface.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';
import 'package:sanad_client/core/presentation/activity/activity_dots_indicator.dart';

class ConversationActivityBar extends StatefulWidget {
  const ConversationActivityBar({
    super.key,
    this.activity,
    this.latestDescription,
    this.executionSnapshot,
    this.isRtl = false,
    this.random,
    this.now,
    this.clock,
    this.showActivity = true,
    this.waitingIndicator,
    this.waitingCount,
    this.attachmentCount,
    this.showComposerBlur = true,
  });

  final ConversationActivity? activity;
  final String? latestDescription;
  final SessionExecutionSnapshot? executionSnapshot;
  final bool isRtl;
  final Random? random;
  final DateTime Function()? now;
  final ValueListenable<DateTime>? clock;

  /// Whether the Agent's activity (dots, line, timer) is shown. False keeps
  /// the bar for its [waitingIndicator] alone while the Agent is idle.
  final bool showActivity;

  /// The waiting/background entry point rendered beside the timer, or alone
  /// when [showActivity] is false.
  final Widget? waitingIndicator;

  /// How many requests wait for the user. The waiting-only hand and label
  /// appear only while this is positive; a background-only indicator uses no
  /// label.
  final int? waitingCount;

  /// Drafted attachments; the bar names the count only when more than one.
  final int? attachmentCount;

  /// Whether the composer uses its translucent blur surface. The bar shares
  /// that material, so it stays solid exactly when the composer does.
  final bool showComposerBlur;

  static const List<String> arabicPhrases = [
    'أفكر في الحل الأنسب…',
    'أعمل على إنجاز طلبك…',
    'أقوم بتحليل المعطيات…',
    'أعالج الخطوة التالية…',
    'أتفقد تفاصيل مساحة العمل…',
    'أراجع المعلومات المتاحة…',
    'أنسق الخطوات القادمة…',
    'أحضر الإجابة المناسبة…',
    'أتحقق من صحة النتائج…',
    'أتابع العمل الجاري…',
  ];

  static const List<String> englishPhrases = [
    'Thinking about the best approach…',
    'Working on your request…',
    'Analyzing the context…',
    'Processing the next step…',
    'Checking workspace details…',
    'Reviewing available information…',
    'Coordinating the next action…',
    'Preparing the response…',
    'Verifying the results…',
    'Continuing in-progress work…',
  ];

  static String formatElapsed(Duration elapsed) {
    final totalSeconds = elapsed.inSeconds;
    if (totalSeconds < Duration.secondsPerMinute) {
      return '${totalSeconds}s';
    }
    final totalMinutes = elapsed.inMinutes;
    final remainingSeconds = totalSeconds % Duration.secondsPerMinute;
    if (totalMinutes < Duration.minutesPerHour) {
      return '${totalMinutes}m ${remainingSeconds}s';
    }
    final hours = elapsed.inHours;
    final remainingMinutes = totalMinutes % Duration.minutesPerHour;
    return '${hours}h ${remainingMinutes}m ${remainingSeconds}s';
  }

  @override
  State<ConversationActivityBar> createState() => _ConversationActivityBarState();
}

class _ConversationActivityBarState extends State<ConversationActivityBar> {
  late final Random _random = widget.random ?? Random();
  Timer? _phraseTimer;
  int _phraseIndex = 0;

  @override
  void initState() {
    super.initState();
    if (widget.showActivity) _scheduleNextPhrase();
  }

  @override
  void didUpdateWidget(covariant ConversationActivityBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.showActivity == widget.showActivity) return;
    if (widget.showActivity) {
      _scheduleNextPhrase();
    } else {
      _phraseTimer?.cancel();
      _phraseTimer = null;
    }
  }

  @override
  void dispose() {
    _phraseTimer?.cancel();
    super.dispose();
  }

  void _scheduleNextPhrase() {
    _phraseTimer?.cancel();
    final seconds = _random.nextInt(8) + 3; // Random duration between 3 and 10 seconds
    _phraseTimer = Timer(Duration(seconds: seconds), () {
      if (!mounted) return;
      setState(() {
        _phraseIndex = (_phraseIndex + 1) % ConversationActivityBar.englishPhrases.length;
      });
      _scheduleNextPhrase();
    });
  }

  String _currentText(BuildContext context) {
    // Priority 1: Model Reasoning / Thinking (first non-empty line, max 7 words + '...')
    final reasoningText = widget.activity?.event?.text.trim();
    if (reasoningText != null && reasoningText.isNotEmpty) {
      final firstLine = reasoningText
          .split('\n')
          .firstWhere(
            (line) => line.trim().isNotEmpty,
            orElse: () => '',
          )
          .trim();
      if (firstLine.isNotEmpty) {
        final words = firstLine.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
        if (words.length > 7) {
          return '${words.take(7).join(' ')}...';
        }
        return firstLine;
      }
    }

    // Priority 2: Tool Description / Intent (not shown when model is in thinking/idle state between tools)
    if (widget.activity?.kind != ConversationActivityKind.thinking) {
      final desc = widget.latestDescription?.trim();
      if (desc != null && desc.isNotEmpty) {
        return desc;
      }

      if (widget.activity?.kind == ConversationActivityKind.runningTool && widget.activity?.event != null) {
        final detail = ToolPresentationHelper.getToolDetailSuffix(widget.activity!.event!);
        if (detail.isNotEmpty) {
          final action = ToolPresentationHelper.cleanToolTitle(widget.activity!.event!.toolName ?? '');
          return action == 'Ran' || action.isEmpty ? detail : '$action: $detail';
        }
      }
    }

    // Priority 3: Rotating Conventional Phrases (strictly matches the App's current UI locale)
    final isAppArabic = Localizations.localeOf(context).languageCode == 'ar';
    final phrases = isAppArabic ? ConversationActivityBar.arabicPhrases : ConversationActivityBar.englishPhrases;
    return phrases[_phraseIndex % phrases.length];
  }

  Widget _buildElapsedText(BuildContext context, ColorScheme colors) {
    if (widget.executionSnapshot?.elapsedMs == null) {
      return const SizedBox.shrink();
    }
    final clock = widget.clock ?? ConversationClockScope.maybeOf(context);
    if (clock != null) {
      return ValueListenableBuilder<DateTime>(
        valueListenable: clock,
        builder: (context, now, _) {
          final elapsed = widget.executionSnapshot!.elapsedAt(now);
          if (elapsed == null) return const SizedBox.shrink();
          return _elapsedTextWidget(ConversationActivityBar.formatElapsed(elapsed), colors);
        },
      );
    }
    final elapsed = widget.executionSnapshot!.elapsedAt(
      widget.now?.call() ?? DateTime.now(),
    );
    if (elapsed == null) return const SizedBox.shrink();
    return _elapsedTextWidget(ConversationActivityBar.formatElapsed(elapsed), colors);
  }

  Widget _elapsedTextWidget(String text, ColorScheme colors) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 8),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Text(
          text,
          key: const Key('conversation_activity_elapsed'),
          style: AppTypography.text(
            context,
            fontSize: 12.5,
            fontWeight: FontWeight.w500,
            fontFeatures: const [FontFeature.tabularFigures()],
            color: colors.onSurface.withValues(alpha: 0.55),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final showActivity = widget.showActivity;
    final text = showActivity ? _currentText(context) : null;
    final waitingIndicator = widget.waitingIndicator;
    final attachmentCount = (widget.attachmentCount ?? 0) > 1 ? widget.attachmentCount : null;
    if (!showActivity && waitingIndicator == null && attachmentCount == null) {
      return const SizedBox.shrink();
    }
    final waitingOnly =
        !showActivity && waitingIndicator != null && (widget.waitingCount == null || widget.waitingCount! > 0);
    final l10n = AppLocalizations.of(context)!;

    // The bar is the composer's own surface grown upward: it takes the
    // composer's fill, outline, blur and corner radius, rounds only its top
    // corners, and carries no bottom edge of its own, so the composer's top
    // edge is the seam where the two meet. Its height follows its content.
    final showComposerBlur = widget.showComposerBlur;
    final topRadius = BorderRadius.only(
      topLeft: Radius.circular(ComposerSurface.topRadius),
      topRight: Radius.circular(ComposerSurface.topRadius),
    );
    final outline = BorderSide(color: colors.outline.withValues(alpha: ComposerSurface.outlineAlpha), width: 1.0);

    final surface = Container(
      key: const Key('conversation_activity_bar_surface'),
      decoration: BoxDecoration(
        color: ComposerSurface.fill(colors, translucent: showComposerBlur),
        borderRadius: topRadius,
        border: Border(top: outline, left: outline, right: outline),
      ),
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
      child: Row(
        mainAxisSize: MainAxisSize.max,
        mainAxisAlignment: showActivity || waitingOnly ? MainAxisAlignment.start : MainAxisAlignment.end,
        children: [
          if (showActivity) ...[
            SizedBox.square(
              dimension: kActivityDotsStatusSize,
              child: ActivityDotsIndicator(
                key: const Key('conversation_activity_progress'),
                color: colors.primary,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                text!,
                key: const Key('conversation_activity_text'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.start,
                style: AppTypography.text(
                  context,
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  letterSpacing: 0.3,
                  color: colors.primary,
                ),
              ),
            ),
          ],
          if (waitingOnly) ...[
            Icon(Icons.front_hand_outlined, size: 16, color: colors.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                l10n.backgroundTasksWaitingSection,
                key: const Key('conversation_waiting_only_label'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.text(
                  context,
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  letterSpacing: 0.3,
                  color: colors.primary,
                ),
              ),
            ),
          ],
          if (waitingIndicator != null)
            Padding(
              padding: EdgeInsetsDirectional.only(start: showActivity || waitingOnly ? 8 : 0),
              child: waitingIndicator,
            ),
          if (showActivity) _buildElapsedText(context, colors),
          if (attachmentCount != null)
            Flexible(
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                widthFactor: showActivity || waitingOnly ? null : 1,
                heightFactor: 1,
                child: Padding(
                  padding: EdgeInsetsDirectional.only(
                    start: showActivity || waitingOnly || waitingIndicator != null ? 8 : 0,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Symbols.attach_file,
                        size: 16,
                        color: colors.onSurface.withValues(alpha: 0.6),
                      ),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          l10n.attachmentCount(attachmentCount),
                          key: const Key('conversation_attachment_count'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.text(
                            context,
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: colors.onSurface.withValues(alpha: 0.8),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
    final content = ClipRRect(
      borderRadius: topRadius,
      child: showComposerBlur
          ? GlassBackdropFilter(
              filter: ImageFilter.blur(sigmaX: ComposerSurface.blurSigma, sigmaY: ComposerSurface.blurSigma),
              child: surface,
            )
          : surface,
    );
    if (!showActivity) return content;
    return Semantics(
      label: AppLocalizations.of(context)!.sessionActivitySemantics(text!),
      child: content,
    );
  }
}
