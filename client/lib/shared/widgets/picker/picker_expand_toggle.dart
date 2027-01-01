import 'package:flutter/material.dart';

/// The "show more / show less" affordance at the foot of a [PickerGroup].
/// Moved here from the conversation model picker, which re-exports it under
/// its old name.
class PickerExpandToggle extends StatelessWidget {
  const PickerExpandToggle({
    super.key,
    required this.label,
    required this.icon,
    required this.onTap,
    this.interactionKey,
  });

  /// Localized affordance text.
  final String label;

  /// Chevron shown before the label.
  final IconData icon;

  /// Toggles the owning group.
  final VoidCallback onTap;

  /// Optional key for the tap surface.
  final Key? interactionKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.5);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
        child: InkWell(
          key: interactionKey,
          onTap: onTap,
          borderRadius: BorderRadius.circular(4),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 14, color: muted),
                const SizedBox(width: 6),
                Text(label, style: TextStyle(fontSize: 11, color: muted)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
