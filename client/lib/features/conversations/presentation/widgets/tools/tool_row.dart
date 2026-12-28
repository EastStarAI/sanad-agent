import 'package:flutter/material.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/copy_button.dart';
import 'package:sanad_client/utils/app_platform.dart';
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
