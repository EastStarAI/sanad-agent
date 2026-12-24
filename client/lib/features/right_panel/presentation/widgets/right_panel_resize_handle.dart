import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// The docked panel's resize affordance: pointer drag, arrow keys and an
/// adjustable semantics value. The phone sheet has no handle.
class RightPanelResizeHandle extends StatefulWidget {
  /// The hit area, and the room the handle takes from the panel's leading
  /// edge so the conversation keeps its full budget.
  static const double width = 10;

  /// How far one arrow key or semantics step moves the panel.
  static const double keyboardStep = 16;

  final double value;
  final double minValue;
  final double maxValue;
  final ValueChanged<double> onChanged;

  /// Semantics label and value format; the tree column reuse the same drag,
  /// keyboard, and semantics behavior with its own wording and key.
  final String? semanticsLabel;

  /// Paints a thin divider while the handle is idle, so the boundary between
  /// the file and the tree stays visible without hover or focus.
  final bool showIdleDivider;
  final String Function(BuildContext context, int width)? widthLabel;
  final Key? semanticsKey;

  const RightPanelResizeHandle({
    super.key,
    required this.value,
    required this.minValue,
    required this.maxValue,
    required this.onChanged,
    this.semanticsLabel,
    this.widthLabel,
    this.semanticsKey,
    this.showIdleDivider = false,
  });

  @override
  State<RightPanelResizeHandle> createState() => _RightPanelResizeHandleState();
}

class _RightPanelResizeHandleState extends State<RightPanelResizeHandle> {
  final FocusNode _focusNode = FocusNode(debugLabel: 'right_panel_resize_handle');
  bool _hovered = false;
  bool _focused = false;
  bool _dragging = false;

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  /// The last value sent while the parent has not rebuilt yet, so several
  /// pointer or key events inside one frame keep accumulating.
  double? _pending;

  @override
  void didUpdateWidget(RightPanelResizeHandle oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value) _pending = null;
  }

  bool get _active => _hovered || _focused || _dragging;

  double get _current => _pending ?? widget.value;

  void _commit(double value) {
    final next = value.clamp(widget.minValue, widget.maxValue).toDouble();
    _pending = next;
    if (next != widget.value) widget.onChanged(next);
  }

  /// The panel is anchored at the logical end, so growing it moves the
  /// divider toward the conversation: leftwards in LTR, rightwards in RTL.
  void _nudge(double dx) {
    final isRtl = Directionality.of(context) == TextDirection.rtl;
    _commit(_current + (isRtl ? dx : -dx));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    const step = RightPanelResizeHandle.keyboardStep;
    final increased = (widget.value + step).clamp(widget.minValue, widget.maxValue).round();
    final decreased = (widget.value - step).clamp(widget.minValue, widget.maxValue).round();
    final widthLabel = widget.widthLabel ?? (context, width) => l10n.rightPanelResizeValue(width);

    return Semantics(
      key: widget.semanticsKey ?? const Key('right_panel_resize_handle'),
      container: true,
      label: widget.semanticsLabel ?? l10n.rightPanelResizeLabel,
      slider: true,
      value: widthLabel(context, widget.value.round()),
      minValue: widthLabel(context, widget.minValue.round()),
      maxValue: widthLabel(context, widget.maxValue.round()),
      increasedValue: widthLabel(context, increased),
      decreasedValue: widthLabel(context, decreased),
      onIncrease: () => _commit(_current + step),
      onDecrease: () => _commit(_current - step),
      child: CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _nudge(-step),
          const SingleActivator(LogicalKeyboardKey.arrowRight): () => _nudge(step),
        },
        child: FocusableActionDetector(
          focusNode: _focusNode,
          mouseCursor: SystemMouseCursors.resizeLeftRight,
          onShowHoverHighlight: (hovered) => setState(() => _hovered = hovered),
          onShowFocusHighlight: (focused) => setState(() => _focused = focused),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            // Resizing tracks the pointer from the touch-down point instead of
            // dropping the first slop worth of movement.
            dragStartBehavior: DragStartBehavior.down,
            onTap: _focusNode.requestFocus,
            onHorizontalDragStart: (_) {
              _focusNode.requestFocus();
              setState(() => _dragging = true);
            },
            onHorizontalDragUpdate: (details) => _nudge(details.delta.dx),
            onHorizontalDragEnd: (_) => setState(() => _dragging = false),
            onHorizontalDragCancel: () => setState(() => _dragging = false),
            child: SizedBox(
              width: RightPanelResizeHandle.width,
              child: Center(
                child: AnimatedContainer(
                  key: const Key('right_panel_resize_divider'),
                  duration: const Duration(milliseconds: 120),
                  width: _active ? 2 : (widget.showIdleDivider ? 1 : 0),
                  height: widget.showIdleDivider ? double.infinity : 32,
                  decoration: BoxDecoration(
                    color: _active
                        ? theme.colorScheme.primary
                        : widget.showIdleDivider
                        ? theme.colorScheme.outline.withValues(alpha: 0.35)
                        : theme.colorScheme.outline,
                    borderRadius: BorderRadius.circular(1),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
