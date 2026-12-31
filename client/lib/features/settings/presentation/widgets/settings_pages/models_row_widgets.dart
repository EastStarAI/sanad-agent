import 'package:flutter/material.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';

import 'models_change_shell.dart';

/// Small row primitives of the Models and Providers page: the place badge,
/// the provider-filter chip, the row action button, and the row divider.

class ModelsPlaceBadge extends StatelessWidget {
  const ModelsPlaceBadge({super.key, required this.place});

  final String place;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final colors = ModelsChangeColors.of(context);
    final (Color background, Color foreground, String label) = switch (place) {
      'local' => (
        const Color(0xFF45350F),
        dark ? const Color(0xFFE5B04F) : colors.localForeground,
        l10n.modelsPlaceLocal,
      ),
      'inside_sanad' => (
        const Color(0xFF103B2D),
        dark ? const Color(0xFF4FD1A5) : colors.insideForeground,
        l10n.modelsPlaceInsideSanad,
      ),
      _ => (
        theme.colorScheme.surfaceContainerHighest,
        theme.colorScheme.onSurfaceVariant,
        place,
      ),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: dark ? background : background.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelMedium?.copyWith(
          color: foreground,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class ModelsFilterChip extends StatelessWidget {
  const ModelsFilterChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onSelected,
  });

  final String label;
  final bool selected;
  final VoidCallback onSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => onSelected(),
      showCheckmark: false,
      selectedColor: theme.colorScheme.onSurface,
      backgroundColor: AppGlass.innerSurface(context),
      labelStyle: theme.textTheme.labelMedium?.copyWith(
        color: selected ? theme.colorScheme.surface : theme.colorScheme.onSurfaceVariant,
        fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
      ),
      side: BorderSide(
        color: selected ? theme.colorScheme.onSurface : theme.colorScheme.outline.withValues(alpha: 0.5),
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    );
  }
}

class ModelsActionButton extends StatelessWidget {
  const ModelsActionButton({
    super.key,
    required this.label,
    required this.onPressed,
  });

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 88),
      child: OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          foregroundColor: theme.colorScheme.onSurface,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
          side: BorderSide(
            color: theme.colorScheme.outline.withValues(alpha: 0.5),
          ),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
        child: Text(label),
      ),
    );
  }
}

Widget modelsRowDivider(BuildContext context) => Divider(
  height: 1,
  thickness: 1,
  color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.35),
);
