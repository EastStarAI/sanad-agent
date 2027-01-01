import 'package:flutter/material.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';

/// The provider-usage ring of the picker headers: a small determinate ring
/// whose colour turns orange at 70% used and red at 90%. Extracted from the
/// model-picker header so every picker window shows usage the same way.
/// Tapping it (when [tooltip] is set) reveals the usage details.
class PickerUsageRing extends StatelessWidget {
  const PickerUsageRing({super.key, this.value, this.tooltip, this.size = 14});

  /// Used fraction in `0..1`; null renders an indeterminate ring.
  final double? value;

  /// Tap-to-reveal detail text; null shows no tooltip.
  final String? tooltip;

  final double size;

  static const Color warnColor = Color(0xFFFB8C00);
  static const Color dangerColor = Color(0xFFE53935);

  /// Ring colour for [used] (0..1): primary below 70%, orange from 70%,
  /// red from 90%.
  static Color colorFor(BuildContext context, double used) {
    if (used >= 0.9) return dangerColor;
    if (used >= 0.7) return warnColor;
    return Theme.of(context).colorScheme.primary;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ring = SizedBox(
      width: size,
      height: size,
      child: AppProgressIndicator(
        value: value,
        strokeWidth: 2.0,
        backgroundColor: theme.colorScheme.onSurface.withValues(alpha: 0.08),
        valueColor: AlwaysStoppedAnimation<Color>(
          colorFor(context, value ?? 0).withValues(alpha: 0.90),
        ),
      ),
    );
    if (tooltip == null) return ring;
    return Tooltip(
      message: tooltip!,
      triggerMode: TooltipTriggerMode.tap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: ring,
      ),
    );
  }
}
