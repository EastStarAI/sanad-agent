import 'package:flutter/material.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';
import 'package:sanad_client/shared/widgets/picker/picker_expand_toggle.dart';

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
    children.forEach(add);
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
