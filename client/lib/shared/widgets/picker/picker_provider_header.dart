import 'package:flutter/material.dart';

/// The provider header row of a picker window: the provider [icon] slot,
/// its [name], a readiness/choice check shown only when [selected], an
/// optional error-sign slot, the usage slot (a [PickerUsageRing] plus its
/// refresh button, composed by the caller), and the item [countLabel] at
/// the far end. The background is a coloured see-through tint; while stuck
/// (see [PickerProviderHeaderDelegate]) [overlapsContent] makes it opaque
/// so the rows scrolling underneath stay unreadable through it.
class PickerProviderHeader extends StatelessWidget {
  const PickerProviderHeader({
    super.key,
    required this.name,
    this.icon,
    this.selected = false,
    this.errorSlot,
    this.usageSlot,
    this.countLabel,
    this.tint,
    this.overlapsContent = false,
  });

  final String name;

  /// Provider brand slot shown before the name.
  final Widget? icon;

  /// When true, one check appears after the name.
  final bool selected;

  /// Optional error/readiness sign slot after the check.
  final Widget? errorSlot;

  /// Optional usage slot (ring and refresh).
  final Widget? usageSlot;

  /// Count shown at the far end.
  final String? countLabel;

  /// See-through tint; defaults to a primary tint.
  final Color? tint;

  /// True while pinned over scrolled content: opaque background.
  final bool overlapsContent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final baseTint = tint ?? scheme.primary.withValues(alpha: 0.16);
    final color = overlapsContent ? Color.alphaBlend(baseTint, scheme.surface) : baseTint;
    return ClipRRect(
      // The header band sits on the group's rounded top; clip it even while
      // the header is pinned over scrolled rows so its corners never square
      // out past the group box.
      borderRadius: const BorderRadius.vertical(top: Radius.circular(14)),
      child: Container(
        decoration: BoxDecoration(
          color: color,
          // The thin line under the header separates it from its first row
          // in every state, stuck or not.
          border: Border(
            bottom: BorderSide(
              color: scheme.outlineVariant.withValues(alpha: 0.5),
              width: 1,
            ),
          ),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
        alignment: AlignmentDirectional.centerStart,
        child: Row(
          children: [
            Expanded(
              child: Row(
                children: [
                  if (icon != null) ...[icon!, const SizedBox(width: 8)],
                  Flexible(
                    // A long name ellipsizes on the row but stays fully readable
                    // in its tooltip (the sticky extent cannot grow a second line).
                    child: Tooltip(
                      message: name,
                      child: Text(
                        name,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelLarge?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                  if (selected) ...[
                    const SizedBox(width: 8),
                    Icon(Icons.check_circle, size: 14, color: scheme.primary),
                  ],
                  if (errorSlot != null) ...[
                    const SizedBox(width: 8),
                    errorSlot!,
                  ],
                  if (usageSlot != null) ...[
                    const SizedBox(width: 8),
                    usageSlot!,
                  ],
                ],
              ),
            ),
            if (countLabel != null) ...[
              const SizedBox(width: 8),
              Text(
                countLabel!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Sticky form of [PickerProviderHeader] for a `CustomScrollView`: pinned
/// while its group scrolls, opaque while content passes underneath.
class PickerProviderHeaderDelegate extends SliverPersistentHeaderDelegate {
  PickerProviderHeaderDelegate({
    required this.name,
    this.headerKey,
    this.icon,
    this.selected = false,
    this.errorSlot,
    this.usageSlot,
    this.countLabel,
    this.tint,
    this.extent = 36,
  });

  final String name;

  /// Key of the header box itself, so a surface's established group key
  /// stays on its header.
  final Key? headerKey;
  final Widget? icon;
  final bool selected;
  final Widget? errorSlot;
  final Widget? usageSlot;
  final String? countLabel;
  final Color? tint;
  final double extent;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    return PickerProviderHeader(
      key: headerKey,
      name: name,
      icon: icon,
      selected: selected,
      errorSlot: errorSlot,
      usageSlot: usageSlot,
      countLabel: countLabel,
      tint: tint,
      // A pinned header with min == max extent never reports
      // overlapsContent, so the 1px shrink below is the stuck signal.
      overlapsContent: overlapsContent || shrinkOffset > 0,
    );
  }

  @override
  double get maxExtent => extent;

  @override
  double get minExtent => extent > 1 ? extent - 1 : extent;

  @override
  bool shouldRebuild(covariant PickerProviderHeaderDelegate oldDelegate) {
    return oldDelegate.name != name ||
        oldDelegate.headerKey != headerKey ||
        oldDelegate.selected != selected ||
        oldDelegate.countLabel != countLabel ||
        oldDelegate.tint != tint ||
        oldDelegate.extent != extent ||
        !identical(oldDelegate.icon, icon) ||
        !identical(oldDelegate.errorSlot, errorSlot) ||
        !identical(oldDelegate.usageSlot, usageSlot);
  }
}
