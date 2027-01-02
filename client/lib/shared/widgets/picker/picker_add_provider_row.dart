import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import 'picker_group.dart';
import 'picker_row.dart';

/// The one Add provider row at the bottom of a picker window: a single-row
/// group carrying the plus mark, opening the Add provider flow for the
/// window's bound device.
class PickerAddProviderRow extends StatelessWidget {
  const PickerAddProviderRow({
    super.key,
    required this.label,
    this.onTap,
  });

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
      child: PickerGroup(
        children: [
          PickerRow(
            centerSingleLine: true,
            title: label,
            leading: Icon(
              Symbols.add,
              size: 18,
              color: Theme.of(context).colorScheme.primary,
            ),
            onTap: onTap,
          ),
        ],
      ),
    );
  }
}
