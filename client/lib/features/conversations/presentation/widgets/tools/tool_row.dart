import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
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

  /// The full vertical touch target of a trailing control on every platform
  /// that lays out a compact-looking row.
  static const double touchTargetHeight = 48.0;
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
    Widget compactSlot(double width, Widget? child) => _OverflowHitBox(
      width: width,
      height: ToolRowMetrics.controlSlotHeight,
      childHeight: ToolRowMetrics.touchTargetHeight,
      child: Center(child: child ?? const SizedBox.shrink()),
    );
    return _OverflowHitBox(
      height: ToolRowMetrics.controlSlotHeight,
      childHeight: ToolRowMetrics.touchTargetHeight,
      child: Row(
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
      ),
    );
  }
}

/// Keeps the compact layout height while hit-testing its oversized touch
/// targets outside that height. The reported box is [height] high; the child
/// is laid out [childHeight] high and centered, and [hitTest] delegates to it
/// without clipping to the reported box.
class _OverflowHitBox extends SingleChildRenderObjectWidget {
  const _OverflowHitBox({super.child, this.width, required this.height, required this.childHeight});

  final double? width;
  final double height;
  final double childHeight;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderOverflowHitBox(width, height, childHeight);

  @override
  void updateRenderObject(BuildContext context, covariant _RenderOverflowHitBox renderObject) {
    renderObject
      ..width = width
      ..height = height
      ..childHeight = childHeight;
  }
}

class _RenderOverflowHitBox extends RenderShiftedBox {
  _RenderOverflowHitBox(this._width, this._height, this._childHeight) : super(null);

  double? _width;
  double _height;
  double _childHeight;

  set width(double? value) {
    if (_width == value) return;
    _width = value;
    markNeedsLayout();
  }

  set height(double value) {
    if (_height == value) return;
    _height = value;
    markNeedsLayout();
  }

  set childHeight(double value) {
    if (_childHeight == value) return;
    _childHeight = value;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    final child = this.child!;
    final width = _width ?? (constraints.maxWidth.isFinite ? constraints.maxWidth : constraints.minWidth);
    child.layout(BoxConstraints.tightFor(width: width, height: _childHeight), parentUsesSize: true);
    size = constraints.constrain(Size(width, _height));
    (child.parentData! as BoxParentData).offset = Offset(
      (size.width - child.size.width) / 2,
      (size.height - child.size.height) / 2,
    );
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (hitTestChildren(result, position: position) || hitTestSelf(position)) {
      result.add(BoxHitTestEntry(this, position));
      return true;
    }
    return false;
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
