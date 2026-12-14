import 'package:flutter/material.dart';

/// Expand or collapse affordance for one provider section in the model picker.
///
/// The picker owns the provider expansion state; this widget owns only the
/// muted inline styling so the dialog itself stays inside the size ratchet.
class ModelPickerExpandToggle extends StatelessWidget {
  const ModelPickerExpandToggle({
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

  /// Toggles the owning provider section.
  final VoidCallback onTap;

  /// Optional key used by widget tests to target the tap surface.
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
