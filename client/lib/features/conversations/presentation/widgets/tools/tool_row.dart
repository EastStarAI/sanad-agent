import 'package:flutter/material.dart';
import 'package:sanad_client/core/presentation/activity/activity_dots_indicator.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/copy_button.dart';
import 'package:sanad_client/shared/widgets/file_extension_icon.dart';
import 'package:sanad_client/features/conversations/presentation/utils/text_utils.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:sanad_client/utils/format_utils.dart';
/// Shared metrics of a one-line tool row: the same duration position at the end
/// keeps durations aligned on every row of a list.
abstract final class ToolRowMetrics {
  /// The gap between the title and the duration at the row's end. The duration
  /// keeps its own text width, so a row without one reserves nothing.
  static const double titleDurationGap = 6.0;
}

/// The icon-only start-side action of a one-line tool row (Send to background,
/// Stop): the one widget the conversation row and the Background tasks list
/// both use, so both share its sizing, colour and touch target.
class ToolRowActionButton extends StatelessWidget {
  const ToolRowActionButton({
    super.key,
    required this.buttonKey,
    required this.label,
    required this.icon,
    required this.color,
    required this.onPressed,
  });

  static const double phoneActionWidth = 48.0;

  final Key buttonKey;
  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final isMobile = AppPlatform.isMobile;
    // Width only: the row's content height is the control's height, so a
    // control never makes its row taller than a plain one or reaches into the
    // neighbouring rows.
    final BoxConstraints constraints = BoxConstraints.tightFor(
      width: isMobile ? phoneActionWidth : ConversationActionStyle.buttonSize,
    );
    return Semantics(
      button: true,
      label: label,
      child: IconButton(
        key: buttonKey,
        tooltip: label,
        style: isMobile
            ? IconButton.styleFrom(
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.standard,
              )
            : ConversationActionStyle.buttonStyle,
        visualDensity: VisualDensity.standard,
        constraints: constraints,
        padding: EdgeInsets.zero,
        onPressed: onPressed,
        icon: Icon(icon, size: ConversationActionStyle.iconSize, color: color),
      ),
    );
  }
}

/// One-line tool row: the title takes the remaining width with the start-side
/// controls directly after it, then the duration at the end.
///
/// The controls sit after the title and its chevron so the name keeps its
/// place; a long title ellipsizes inside its own widget and never pushes them
/// out. The duration keeps only its own text width, so every duration ends on
/// the same end edge and the title gets the rest.
class ToolRowLayout extends StatelessWidget {
  const ToolRowLayout({
    super.key,
    required this.title,
    this.leading,
    this.duration,
  });

  final Widget title;

  /// Controls directly after the title: Send to background, the background
  /// mark and Stop, in that order.
  final Widget? leading;
  final Widget? duration;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          // The controls fill the row's content height, which the title
          // decides, so a control never makes the row taller than a plain one.
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Flexible(child: title),
                if (leading != null) leading!,
              ],
            ),
          ),
        ),
        if (duration != null) ...[
          const SizedBox(width: ToolRowMetrics.titleDurationGap),
          duration!,
        ],
      ],
    );
  }
}

/// The status mark of a running ordinary tool row.
class ToolRowRunningMark extends StatelessWidget {
  const ToolRowRunningMark({super.key, this.indicatorKey});

  final Key? indicatorKey;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(2),
      child: SizedBox(
        width: kActivityDotsInlineSize,
        height: kActivityDotsInlineSize,
        child: ActivityDotsIndicator(
          key: indicatorKey,
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }
}

/// The file or terminal status mark of a settled ordinary tool row.
class ToolRowFileMark extends StatelessWidget {
  const ToolRowFileMark(this.fileName, {super.key});

  final String fileName;

  @override
  Widget build(BuildContext context) => FileExtensionIcon(fileName: fileName, size: 18);
}

/// Title text of an ordinary tool row: prefix and detail share its styling.
class ToolRowTitleText extends StatelessWidget {
  const ToolRowTitleText({
    super.key,
    required this.children,
    this.textDirection,
    this.textKey,
  }) : prefix = null,
       detail = null,
       titleColor = null,
       prefixColor = null;

  const ToolRowTitleText.parts({
    super.key,
    required this.prefix,
    required this.detail,
    required this.titleColor,
    this.prefixColor,
    this.textDirection,
    this.textKey,
  }) : children = null;

  final List<InlineSpan>? children;
  final String? prefix;
  final String? detail;
  final Color? titleColor;

  /// Overrides the shared prefix colour, for a row that mutes its word more.
  final Color? prefixColor;
  final TextDirection? textDirection;
  final Key? textKey;

  static TextStyle baseStyle(BuildContext context) =>
      AppTypography.text(context, fontSize: 13, letterSpacing: 0.5);

  static TextStyle prefixStyle(BuildContext context) => TextStyle(
    color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.4),
    fontWeight: FontWeight.w500,
  );

  static TextStyle detailStyle(Color titleColor) => TextStyle(
    color: titleColor,
    fontWeight: FontWeight.w600,
  );

  static String _plainText(InlineSpan span) {
    if (span is! TextSpan) return '';
    final buffer = StringBuffer(span.text ?? '');
    for (final child in span.children ?? const <InlineSpan>[]) {
      buffer.write(_plainText(child));
    }
    return buffer.toString();
  }

  @override
  Widget build(BuildContext context) {
    final base = baseStyle(context);
    final spans = children ?? <InlineSpan>[
      TextSpan(
        text: prefix,
        style: prefixColor == null ? prefixStyle(context) : prefixStyle(context).copyWith(color: prefixColor),
      ),
      if (detail != null && detail!.isNotEmpty)
        TextSpan(text: detail, style: detailStyle(titleColor!)),
    ];
    final direction = textDirection ?? Directionality.of(context);
    final detailSpans = spans.length > 1 ? spans.sublist(1) : const <InlineSpan>[];
    final detailText = detailSpans.map(_plainText).join();
    final detailDirection = TextUtils.getTextDirection(detailText);
    // A lone RTL paragraph puts an LTR detail's closing punctuation and
    // ellipsis at the left edge, so the detail reads in its own paragraph.
    if (direction == TextDirection.rtl &&
        detailDirection == TextDirection.ltr &&
        detailText.trim().isNotEmpty) {
      final prefixSpan = TextSpan(style: base, children: [spans.first]);
      final detailSpan = TextSpan(style: base, children: detailSpans);
      double measure(TextSpan span, TextDirection textDirection) {
        final painter = TextPainter(
          text: span,
          textDirection: textDirection,
          maxLines: 1,
        )..layout();
        final width = painter.width;
        painter.dispose();
        return width;
      }
      final prefixFlex = measure(prefixSpan, direction).ceil().clamp(1, 1 << 30);
      final detailFlex = measure(detailSpan, detailDirection).ceil().clamp(1, 1 << 30);
      return Row(
        key: textKey,
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            flex: prefixFlex,
            child: RichText(
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textDirection: direction,
              text: prefixSpan,
            ),
          ),
          Flexible(
            flex: detailFlex,
            child: RichText(
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textDirection: detailDirection,
              text: detailSpan,
            ),
          ),
        ],
      );
    }
    return RichText(
      key: textKey,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textDirection: direction,
      text: TextSpan(style: base, children: spans),
    );
  }
}

/// Title line of an ordinary tool row with its chevron and error adornments.
class ToolRowTitle extends StatelessWidget {
  const ToolRowTitle({
    super.key,
    required this.title,
    required this.expanded,
    this.showChevron = true,
    this.showError = false,
    this.expansionAnimation,
  });

  final Widget title;
  final bool expanded;
  final bool showChevron;
  final bool showError;
  final Animation<double>? expansionAnimation;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final animation = expansionAnimation;
    final chevron = Icon(Icons.chevron_right, color: scheme.onSurfaceVariant, size: 20);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(child: title),
        if (showChevron) ...[
          const SizedBox(width: 4),
          if (animation != null)
            RotationTransition(
              turns: animation.drive(Tween<double>(begin: 0.0, end: 0.25)),
              child: chevron,
            )
          else
            AnimatedRotation(
              turns: expanded ? 0.25 : 0.0,
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeInOut,
              child: chevron,
            ),
        ],
        if (showError) ...[
          const SizedBox(width: 6),
          Icon(
            Icons.error_outline_rounded,
            size: 14,
            color: scheme.error,
          ),
        ],
      ],
    );
  }
}

/// The settled duration text at the end of an ordinary tool row.
class ToolRowSettledDuration extends StatelessWidget {
  const ToolRowSettledDuration({super.key, required this.text, this.textKey});

  final String text;
  final Key? textKey;

  static String format(int runtimeMs) => EventMetadataFormatter.formatRuntime(runtimeMs);

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      key: textKey,
      maxLines: 1,
      softWrap: false,
      style: AppTypography.text(
        context,
        fontSize: 11.5,
        fontWeight: FontWeight.w500,
        fontFeatures: const [FontFeature.tabularFigures()],
        color: Theme.of(context).colorScheme.onSurfaceVariant.withValues(alpha: 0.65),
      ),
    );
  }
}

/// The one-line row shell: status mark, title, controls and duration.
class ToolRowHeader extends StatelessWidget {
  const ToolRowHeader({
    super.key,
    required this.statusMark,
    required this.title,
    this.leading,
    this.duration,
    this.onTap,
    this.inkWellKey,
  });

  final Widget statusMark;
  final Widget title;
  final Widget? leading;
  final Widget? duration;
  final VoidCallback? onTap;
  final Key? inkWellKey;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      key: inkWellKey,
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4.0, horizontal: 12.0),
        child: Directionality(
          textDirection: Directionality.of(context),
          child: Row(
            children: [
              statusMark,
              const SizedBox(width: 8),
              Expanded(
                child: ToolRowLayout(
                  title: title,
                  leading: leading,
                  duration: duration,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The expanded body box of an ordinary tool row.
class ToolRowExpandedBox extends StatelessWidget {
  const ToolRowExpandedBox({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 16),
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.onSurface.withValues(alpha: 0.05)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: SelectionArea(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 500),
            child: SingleChildScrollView(child: child),
          ),
        ),
      ),
    );
  }
}

/// The icon-only mark of a call that moved to the background: the layers
/// icon, never a clock, a word or the task id. When the Background tasks panel
/// is reachable the mark itself opens it; otherwise it is a quiet tooltip.
class ToolBackgroundMark extends StatelessWidget {
  const ToolBackgroundMark({super.key, this.onTap, this.buttonKey, this.tooltip});

  final VoidCallback? onTap;
  final Key? buttonKey;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final label = tooltip ?? (onTap != null ? l10n.openBackgroundTasksTooltip : l10n.backgroundChipLabel);
    final interactive = onTap != null;
    final width = interactive && AppPlatform.isMobile ? 44.0 : 26.0;
    final icon = Icon(
      Icons.layers,
      size: ConversationActionStyle.iconSize,
      color: ConversationActionStyle.iconColor(context),
    );
    final body = SizedBox(
      width: width,
      child: Center(child: icon),
    );
    if (!interactive) {
      return Tooltip(
        message: label,
        child: Semantics(label: label, child: body),
      );
    }
    return Semantics(
      button: true,
      label: label,
      child: Tooltip(
        message: label,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            key: buttonKey,
            onTap: onTap,
            borderRadius: BorderRadius.circular(8),
            child: body,
          ),
        ),
      ),
    );
  }
}
