import 'package:flutter/material.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/copy_button.dart';
import 'package:sanad_client/utils/app_platform.dart';

/// Shared metrics of a one-line tool row: the same trailing columns keep
/// durations aligned in one column on every row of a list.
abstract final class ToolRowMetrics {
  static const double markSlotWidth = 26.0;
  static const double phoneMarkSlotWidth = 44.0;
  static const double durationWidth = 62.0;
  static const double desktopActionWidth = 30.0;
  static const double phoneActionWidth = 48.0;

  /// The height a trailing control contributes to the row. The control itself
  /// keeps its full touch target and overflows this slot vertically instead of
  /// making every tool row as tall as a button.
  static const double controlSlotHeight = 26.0;
}

/// One-line tool row: the title takes the remaining width, then the optional
/// background mark, the fixed duration column and the end action slot. The
/// trailing columns are reserved on every tool call so durations line up even
/// when one row has a mark or an action and another does not.
class ToolRowLayout extends StatelessWidget {
  const ToolRowLayout({
    super.key,
    required this.title,
    this.mark,
    this.duration,
    this.actions,
    this.reserveTrailingColumns = true,
    this.actionSlotWidth,
  });

  final Widget title;
  final Widget? mark;
  final Widget? duration;
  final Widget? actions;
  final bool reserveTrailingColumns;

  /// Overrides the end action slot width, for a panel row whose target is
  /// always the large touch size.
  final double? actionSlotWidth;

  @override
  Widget build(BuildContext context) {
    if (!reserveTrailingColumns) {
      return Row(
        children: [
          Expanded(child: title),
          if (mark != null) mark!,
          if (duration != null) duration!,
          if (actions != null) actions!,
        ],
      );
    }
    final isMobile = AppPlatform.isMobile;
    final markWidth = isMobile ? ToolRowMetrics.phoneMarkSlotWidth : ToolRowMetrics.markSlotWidth;
    final actionWidth =
        actionSlotWidth ?? (isMobile ? ToolRowMetrics.phoneActionWidth : ToolRowMetrics.desktopActionWidth);
    final scaledDurationWidth =
        ToolRowMetrics.durationWidth * MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 2.0);
    Widget compactSlot(double width, Widget? child) => SizedBox(
      width: width,
      height: ToolRowMetrics.controlSlotHeight,
      child: OverflowBox(
        maxHeight: double.infinity,
        alignment: Alignment.center,
        child: Center(child: child ?? const SizedBox.shrink()),
      ),
    );
    return Row(
      children: [
        Expanded(child: title),
        compactSlot(markWidth, mark),
        SizedBox(
          width: scaledDurationWidth,
          child: Center(
            child: duration == null ? const SizedBox.shrink() : FittedBox(fit: BoxFit.scaleDown, child: duration),
          ),
        ),
        compactSlot(actionWidth, actions),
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
    final side = interactive && AppPlatform.isMobile ? 44.0 : 26.0;
    final icon = Icon(
      Icons.layers,
      size: ConversationActionStyle.iconSize,
      color: ConversationActionStyle.iconColor(context),
    );
    final body = SizedBox(
      width: side,
      height: side,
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
