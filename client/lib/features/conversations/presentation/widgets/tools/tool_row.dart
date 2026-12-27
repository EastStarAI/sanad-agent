import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/copy_button.dart';
import 'package:sanad_client/utils/app_platform.dart';

/// Shared metrics of a one-line tool row: the same duration column at the end
/// keeps durations aligned on every row of a list.
abstract final class ToolRowMetrics {
  static const double durationWidth = 62.0;

  /// The height the row reports. Its controls keep their full touch target and
  /// overflow this height vertically instead of making every tool row as tall
  /// as a button.
  static const double controlSlotHeight = 26.0;

  /// The full vertical touch target of a row control on every platform that
  /// lays out a compact-looking row.
  static const double touchTargetHeight = 48.0;
}

/// One-line tool row: the title takes the remaining width with the start-side
/// controls directly after it, then the fixed duration column at the end.
///
/// The controls sit after the title and its chevron so the name keeps its
/// place; a long title ellipsizes inside its own widget and never pushes them
/// out. The duration column is reserved on every tool call so durations line up
/// even when one row has controls and another does not.
class ToolRowLayout extends StatelessWidget {
  const ToolRowLayout({
    super.key,
    required this.title,
    this.leading,
    this.duration,
    this.reserveTrailingColumns = true,
  });

  final Widget title;

  /// Controls directly after the title: Send to background, the background
  /// mark and Stop, in that order.
  final Widget? leading;
  final Widget? duration;
  final bool reserveTrailingColumns;

  @override
  Widget build(BuildContext context) {
    final titleWithControls = Row(
      children: [
        Flexible(child: title),
        if (leading != null) leading!,
      ],
    );
    if (!reserveTrailingColumns) {
      return Row(
        children: [
          Expanded(child: titleWithControls),
          if (duration != null) duration!,
        ],
      );
    }
    final scaledDurationWidth =
        ToolRowMetrics.durationWidth * MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 2.0);
    return _OverflowHitBox(
      height: ToolRowMetrics.controlSlotHeight,
      childHeight: ToolRowMetrics.touchTargetHeight,
      child: Row(
        children: [
          Expanded(child: titleWithControls),
          SizedBox(
            width: scaledDurationWidth,
            child: Center(
              child: duration == null ? const SizedBox.shrink() : FittedBox(fit: BoxFit.scaleDown, child: duration),
            ),
          ),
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
  const _OverflowHitBox({super.child, required this.height, required this.childHeight});

  final double height;
  final double childHeight;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderOverflowHitBox(height, childHeight);

  @override
  void updateRenderObject(BuildContext context, covariant _RenderOverflowHitBox renderObject) {
    renderObject
      ..height = height
      ..childHeight = childHeight;
  }
}

class _RenderOverflowHitBox extends RenderShiftedBox {
  _RenderOverflowHitBox(this._height, this._childHeight) : super(null);

  double _height;
  double _childHeight;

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
    final width = constraints.maxWidth.isFinite ? constraints.maxWidth : constraints.minWidth;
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
