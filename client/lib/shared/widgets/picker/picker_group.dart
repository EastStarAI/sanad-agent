import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderProxySliver;
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';
import 'package:sanad_client/shared/widgets/picker/picker_expand_toggle.dart';
import 'package:sanad_client/shared/widgets/picker/picker_provider_header.dart';

/// One rounded box of a picker window: the [header] (usually a
/// [PickerProviderHeader]) and its rows in [children], separated by thin
/// dividers, with an optional "show more / show less" row at the foot.
/// Inside a window the box carries only the faint inner wash over the
/// window's one blur, like the boxes of the present Change sheets.
class PickerGroup extends StatelessWidget {
  const PickerGroup({
    super.key,
    required this.children,
    this.header,
    this.expandLabel,
    this.expandIcon = Icons.expand_more,
    this.onExpandTap,
    this.expandKey,
  });

  /// Header slot pinned at the top of the box.
  final Widget? header;

  /// Row widgets inside the box.
  final List<Widget> children;

  /// When set (with [onExpandTap]), the expand row under the rows.
  final String? expandLabel;
  final IconData expandIcon;
  final VoidCallback? onExpandTap;
  final Key? expandKey;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final items = <Widget>[];
    void add(Widget child) {
      if (items.isNotEmpty) {
        items.add(
          Divider(
            height: 1,
            thickness: 1,
            color: scheme.outlineVariant.withValues(alpha: 0.5),
          ),
        );
      }
      items.add(child);
    }

    if (header != null) add(header!);
    // A provider header carries its own 1px line underneath, so the group
    // does not add a second one between it and the first row.
    for (final child in children) {
      if (header is PickerProviderHeader && items.length == 1) {
        items.add(child);
      } else {
        add(child);
      }
    }
    if (expandLabel != null && onExpandTap != null) {
      add(
        PickerExpandToggle(
          label: expandLabel!,
          icon: expandIcon,
          onTap: onExpandTap!,
          interactionKey: expandKey,
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: AppGlass.innerSurface(context),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppGlass.innerBorder(context)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: items,
      ),
    );
  }
}

/// The scrolling form of [PickerGroup] for a picker window's body: one
/// rounded, clipped, see-through box (a [SliverMainAxisGroup] behind a
/// decorated sliver) whose provider header sticks only while its own
/// group scrolls, passing to the next group as that one leaves. Rows are
/// built lazily ([itemBuilder] runs only near the viewport), with a thin
/// divider above each row after the first, plus the optional show
/// more/less row. The box's [padding] — the body's side padding and the
/// gap above the group — belongs to the group.
class SliverPickerGroup extends StatelessWidget {
  const SliverPickerGroup({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    this.headerName,
    this.headerKey,
    this.headerIcon,
    this.headerSelected = false,
    this.headerErrorSlot,
    this.headerUsageSlot,
    this.headerCountLabel,
    this.headerTint,
    this.headerExtent = 36,
    this.expandLabel,
    this.expandIcon = Icons.expand_more,
    this.onExpandTap,
    this.expandKey,
    this.padding = const EdgeInsets.fromLTRB(8, 12, 8, 0),
  });

  /// Number of lazily built rows.
  final int itemCount;

  /// Builds the row at [index]; called only for rows near the viewport.
  final IndexedWidgetBuilder itemBuilder;

  /// Provider header shown pinned at the top of the box; omitted when null.
  final String? headerName;

  /// Key of the header box; the caller's established group key.
  final Key? headerKey;
  final Widget? headerIcon;
  final bool headerSelected;
  final Widget? headerErrorSlot;
  final Widget? headerUsageSlot;
  final String? headerCountLabel;
  final Color? headerTint;
  final double headerExtent;

  /// Show more/less row at the foot of the box, when both are set.
  final String? expandLabel;
  final IconData expandIcon;
  final VoidCallback? onExpandTap;
  final Key? expandKey;

  /// Side padding and the gap above (and optionally below) this group.
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dividerColor = scheme.outlineVariant.withValues(alpha: 0.5);
    return SliverPadding(
      padding: padding,
      sliver: _PickerGroupBoxSliver(
        fill: AppGlass.innerSurface(context),
        borderColor: AppGlass.innerBorder(context),
        sliver: SliverMainAxisGroup(
          slivers: [
            if (headerName != null)
              SliverPersistentHeader(
                pinned: true,
                delegate: PickerProviderHeaderDelegate(
                  name: headerName!,
                  headerKey: headerKey,
                  icon: headerIcon,
                  selected: headerSelected,
                  errorSlot: headerErrorSlot,
                  usageSlot: headerUsageSlot,
                  countLabel: headerCountLabel,
                  tint: headerTint,
                  extent: headerExtent,
                ),
              ),
            SliverList.builder(
              itemCount: itemCount,
              addAutomaticKeepAlives: false,
              itemBuilder: (context, index) {
                final row = itemBuilder(context, index);
                if (index == 0) return row;
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Divider(height: 1, thickness: 1, color: dividerColor),
                    row,
                  ],
                );
              },
            ),
            if (expandLabel != null && onExpandTap != null)
              SliverToBoxAdapter(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Divider(height: 1, thickness: 1, color: dividerColor),
                    PickerExpandToggle(
                      label: expandLabel!,
                      icon: expandIcon,
                      onTap: onExpandTap!,
                      interactionKey: expandKey,
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Paints the rounded box behind a group's slivers and clips them to it.
/// Corner radius appears only where the box's own edge is on screen, so a
/// group scrolling through the viewport never shows phantom corners.
class _PickerGroupBoxSliver extends SingleChildRenderObjectWidget {
  const _PickerGroupBoxSliver({
    required this.fill,
    required this.borderColor,
    required Widget sliver,
  }) : super(child: sliver);

  final Color fill;
  final Color borderColor;

  @override
  _RenderPickerGroupBox createRenderObject(BuildContext context) {
    return _RenderPickerGroupBox(fill: fill, borderColor: borderColor);
  }

  @override
  void updateRenderObject(BuildContext context, _RenderPickerGroupBox renderObject) {
    renderObject
      ..fill = fill
      ..borderColor = borderColor;
  }
}

class _RenderPickerGroupBox extends RenderProxySliver {
  _RenderPickerGroupBox({required Color fill, required Color borderColor}) : _fill = fill, _borderColor = borderColor;

  static const double _radius = 14;

  Color _fill;
  Color get fill => _fill;
  set fill(Color value) {
    if (_fill == value) return;
    _fill = value;
    markNeedsPaint();
  }

  Color _borderColor;
  Color get borderColor => _borderColor;
  set borderColor(Color value) {
    if (_borderColor == value) return;
    _borderColor = value;
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null || !child!.geometry!.visible) return;
    final geometry = this.geometry!;
    // Local coordinates: pushClipRRect shifts by the paint offset itself.
    final rect = Rect.fromLTWH(0, 0, constraints.crossAxisExtent, geometry.paintExtent);
    const top = _radius;
    final reachedEnd = constraints.scrollOffset + geometry.paintExtent >= geometry.scrollExtent - 0.5;
    final bottom = reachedEnd ? _radius : 0.0;
    final rrect = RRect.fromRectAndCorners(
      rect,
      topLeft: Radius.circular(top),
      topRight: Radius.circular(top),
      bottomLeft: Radius.circular(bottom),
      bottomRight: Radius.circular(bottom),
    );
    final canvas = context.canvas;
    final shifted = rrect.shift(offset);
    canvas.drawRRect(shifted, Paint()..color = _fill);
    // A real clip layer, not a canvas clip: a canvas clip never reaches the
    // separate layers rows paint for hover and focus, so a chosen first or
    // last row (and its ink) squared out past the rounded border.
    context.pushClipRRect(true, offset, rect, rrect, (inner, innerOffset) {
      inner.paintChild(child!, innerOffset);
    });
    // Fresh canvas: pushClipRRect may have swapped the recording canvas.
    context.canvas.drawRRect(
      shifted,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = _borderColor,
    );
  }
}
