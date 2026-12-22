import 'package:flutter/material.dart';

import '../../theme/app_color_contrast.dart';

/// One choice of a [SegmentedPillBar].
class SegmentedPillSegment<T> {
  const SegmentedPillSegment({
    required this.value,
    required this.label,
    this.icon,
    this.semanticLabel,
  });

  final T value;

  /// Visible text of the segment. A caller that localizes it keeps its own key
  /// on the text widget.
  final String label;

  final IconData? icon;

  /// Spoken label when the visible text alone is not enough (for example an
  /// icon-only segment).
  final String? semanticLabel;
}

/// A compact segmented capsule control: one rounded container with the active
/// segment highlighted.
///
/// It is the shared visual language for segmented choices, so a page never
/// ships its own variant. Each segment is an [InkWell], which keeps Enter and
/// Space activation and focus traversal working without a custom intent
/// handler, and exposes `selected` semantics for driver snapshots.
class SegmentedPillBar<T> extends StatelessWidget {
  const SegmentedPillBar({
    super.key,
    required this.segments,
    required this.selected,
    required this.onSelected,
    this.segmentKeyBuilder,
    this.semanticsLabel,
    this.compact = false,
  });

  final List<SegmentedPillSegment<T>> segments;
  final T selected;
  final ValueChanged<T> onSelected;

  /// Stable key per segment value. Keys are protocol for automation, so they
  /// are supplied by the owner of the vocabulary rather than derived from a
  /// localized label.
  final Key? Function(T value)? segmentKeyBuilder;

  final String? semanticsLabel;

  /// Tighter padding for a header row.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Semantics(
      container: true,
      label: semanticsLabel,
      child: Material(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(999),
        clipBehavior: Clip.antiAlias,
        child: Container(
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: scheme.outline.withValues(alpha: 0.6)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final segment in segments)
                _PillSegment(
                  key: segmentKeyBuilder?.call(segment.value),
                  segment: segment,
                  selected: segment.value == selected,
                  compact: compact,
                  onTap: () => onSelected(segment.value),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PillSegment<T> extends StatefulWidget {
  const _PillSegment({
    super.key,
    required this.segment,
    required this.selected,
    required this.compact,
    required this.onTap,
  });

  final SegmentedPillSegment<T> segment;
  final bool selected;
  final bool compact;
  final VoidCallback onTap;

  @override
  State<_PillSegment<T>> createState() => _PillSegmentState<T>();
}

class _PillSegmentState<T> extends State<_PillSegment<T>> {
  bool _hovered = false;
  bool _focused = false;

  /// The inactive segment is transparent over the capsule surface, and hover
  /// or focus raises it one surface step, so its label must reach AA on both.
  /// The palette's muted token is used only when it passes; the body token is
  /// the existing-role fallback when it does not.
  Color _inactiveForeground(ColorScheme scheme) {
    final backgrounds = <Color>[
      scheme.surfaceContainerHigh,
      scheme.surfaceContainerHighest,
    ];
    bool readable(Color candidate) => backgrounds.every(
      (background) =>
          AppColorContrast.ratio(candidate, background) >=
          AppColorContrast.minimumText,
    );
    return readable(scheme.onSurfaceVariant)
        ? scheme.onSurfaceVariant
        : scheme.onSurface;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final selected = widget.selected;
    final foreground = selected ? scheme.onPrimary : _inactiveForeground(scheme);
    final background = selected
        ? scheme.primary
        : (_hovered || _focused)
        ? scheme.surfaceContainerHighest
        : Colors.transparent;
    // A neutral selected fill can sit almost on the capsule surface, so the
    // active segment keeps a hairline edge when the fill alone is not enough.
    final selectedEdge = selected
        ? Border.all(
            color: scheme.onPrimary.withValues(
              alpha:
                  AppColorContrast.ratio(
                        scheme.primary,
                        scheme.surfaceContainerHigh,
                      ) <
                      AppColorContrast.minimumUi
                  ? 0.35
                  : 0.12,
            ),
          )
        : null;

    // The selected/button semantics live inside the Material and directly
    // around the InkWell: an outer Semantics above FocusableActionDetector
    // stayed a separate node, so a screen reader heard a selected button with
    // no tap action and a second node holding the label.
    return FocusableActionDetector(
      onShowHoverHighlight: (value) => setState(() => _hovered = value),
      onShowFocusHighlight: (value) => setState(() => _focused = value),
      child: Material(
        color: background,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(999),
          side: selectedEdge?.top ?? BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: Semantics(
          button: true,
          selected: selected,
          label: widget.segment.semanticLabel,
          child: InkWell(
            onTap: widget.onTap,
            borderRadius: BorderRadius.circular(999),
            hoverColor: Colors.transparent,
            focusColor: Colors.transparent,
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: widget.compact ? 12 : 16,
                vertical: widget.compact ? 6 : 8,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.segment.icon != null) ...[
                    Icon(widget.segment.icon, size: 16, color: foreground),
                    const SizedBox(width: 6),
                  ],
                  Text(
                    widget.segment.label,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: foreground,
                      fontWeight:
                          selected ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
