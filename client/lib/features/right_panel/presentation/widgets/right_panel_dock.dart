import 'package:flutter/material.dart';

import '../right_panel_controller.dart';
import '../right_panel_registry.dart';
import '../right_panel_widths.dart';
import 'right_panel_host.dart';
import 'right_panel_resize_handle.dart';

/// The docked presentation's slot in the workspace Row.
///
/// The slot width animates with the sidebar's duration and curve, while the
/// panel content is laid out once at its full width and revealed by clipping:
/// the conversation takes the animated remainder and the panel's tabs and file
/// tree are never rebuilt by the transition. While the panel is closed or the
/// sheet owns the presentation, the dock stays mounted offstage but builds no
/// tab body, so a hidden tab never loads.
class RightPanelDock extends StatefulWidget {
  const RightPanelDock({
    super.key,
    required this.controller,
    required this.registry,
    required this.availableWidth,
    required this.duration,
    required this.curve,
  });

  final RightPanelController controller;
  final RightPanelTabRegistry registry;

  /// Workspace width left for the conversation and the dock together.
  final double availableWidth;

  final Duration duration;
  final Curve curve;

  @override
  State<RightPanelDock> createState() => _RightPanelDockState();
}

class _RightPanelDockState extends State<RightPanelDock> {
  /// The width the panel content is laid out at. It is kept while closing so
  /// the content never re-lays out into a shrinking box.
  double _revealedWidth = RightPanelWidths.preferred;

  double? get _maxWidth => RightPanelWidths.maxDockWidth(widget.availableWidth);

  bool get _docked => widget.controller.isOpen && _maxWidth != null;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onPanelChanged);
    _readWidth();
  }

  @override
  void didUpdateWidget(RightPanelDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onPanelChanged);
      widget.controller.addListener(_onPanelChanged);
    }
    _readWidth();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onPanelChanged);
    super.dispose();
  }

  void _onPanelChanged() => setState(_readWidth);

  void _readWidth() {
    final max = _maxWidth;
    if (widget.controller.isOpen && max != null) {
      _revealedWidth = widget.controller.width.clamp(RightPanelWidths.minimum, max).toDouble();
    }
  }

  @override
  Widget build(BuildContext context) {
    final host = RightPanelHost(
      width: _revealedWidth,
      controller: widget.controller,
      registry: widget.registry,
      showBody: _docked,
      resizeHandle: RightPanelResizeHandle(
        value: _revealedWidth,
        minValue: RightPanelWidths.minimum,
        maxValue: _maxWidth ?? RightPanelWidths.preferred,
        onChanged: widget.controller.setWidth,
      ),
    );
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: _docked ? 1 : 0),
      // Losing the dock to the sheet swaps presentations, so it must not
      // animate; an open or close by the owner uses the sidebar's timing.
      duration: _maxWidth == null ? Duration.zero : widget.duration,
      curve: widget.curve,
      builder: (context, reveal, child) {
        // One constant chain: the host is never reparented, so its state (tab
        // scroll offsets, file tree) survives close and reopen.
        return SizedBox(
          key: const Key('right_panel_dock_slot'),
          width: _revealedWidth * reveal,
          child: ClipRect(
            child: OverflowBox(
              alignment: AlignmentDirectional.centerEnd,
              minWidth: _revealedWidth,
              maxWidth: _revealedWidth,
              child: Offstage(offstage: reveal == 0, child: child),
            ),
          ),
        );
      },
      child: host,
    );
  }
}
