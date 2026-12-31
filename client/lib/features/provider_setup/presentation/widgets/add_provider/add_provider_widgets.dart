import 'package:flutter/material.dart';
import 'package:sanad_client/core/theme/app_color_scheme.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';

/// Plan 746c: shared visual pieces of the three-step Add provider surface.
/// Theme roles carry the approved values in dark mode and keep light mode
/// readable; only semantic status colours that have no scheme role are fixed.
class AddProviderPalette {
  const AddProviderPalette(this.scheme);

  final ColorScheme scheme;

  Color get sheet => scheme.surfaceContainerLow;
  Color get card => scheme.surfaceContainer;
  Color get cardBorder => scheme.outline.withValues(alpha: 0.55);
  Color get field => scheme.surfaceContainer;
  Color get fieldBorder => scheme.outline;
  Color get divider => scheme.outline.withValues(alpha: 0.4);
  Color get primary => scheme.primary;
  Color get error => scheme.error;
  Color get warning => const Color(0xFFF0B95A);
  Color get success => const Color(0xFF5FD3A4);
  Color get link => scheme.primary;
  Color get text => scheme.onSurface;
  Color get muted => scheme.onSurfaceVariant;
  Color get chipBackground => scheme.surfaceContainerLow;
  Color get chipSelected => scheme.onSurface;
  Color get onChipSelected => scheme.surface;
}

extension AddProviderPaletteContext on BuildContext {
  AddProviderPalette get ap => AddProviderPalette(Theme.of(this).colorScheme);

  bool get hasAddProviderGlass => findAncestorWidgetOfExactType<GlassDialogSurface>() != null;
  Color addProviderFill(Color fallback) => hasAddProviderGlass ? AppGlass.innerSurface(this) : fallback;
  Color addProviderEdge(Color fallback) => hasAddProviderGlass ? AppGlass.innerBorder(this) : fallback;

  /// Muted text on the glass sheet: the glass-owned darker ink in
  /// light themes, the palette role everywhere else (first-start and
  /// onboarding keep their opaque styling untouched).
  Color get glassMuted =>
      hasAddProviderGlass && Theme.of(this).brightness == Brightness.light ? AppGlass.mutedInk(this) : ap.muted;
  Color get glassPlaceholder => hasAddProviderGlass && Theme.of(this).brightness == Brightness.light
      ? AppGlass.placeholderInk(this)
      : ap.muted.withValues(alpha: 0.7);
}

// Material mirrors open_in_new by default; the approved glyph points up-right
// in both languages. Keep the surrounding button/link in its own direction.
Widget _actionIcon(IconData icon, double size, {Color? color}) => Icon(
  icon,
  size: size,
  color: color,
  textDirection: icon == Icons.open_in_new ? TextDirection.ltr : null,
);

class AddProviderHeader extends StatelessWidget {
  const AddProviderHeader({
    super.key,
    required this.title,
    required this.onClose,
    this.onBack,
    this.success = false,
    this.showClose = true,
  });

  final String title;
  final VoidCallback onClose;
  final VoidCallback? onBack;
  final bool success;

  /// False hides the close button (a host that owns dismissal, or a step
  /// where closing would lead nowhere).
  final bool showClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        if (success) ...[
          Icon(
            Icons.check_circle_outline,
            key: const Key('add_provider_connected_icon'),
            size: 26,
            color: context.ap.success,
          ),
          const SizedBox(width: 10),
        ] else if (onBack != null) ...[
          IconButton(
            key: const Key('add_provider_back'),
            onPressed: onBack,
            tooltip: AppLocalizations.of(context)!.back,
            icon: const Icon(Icons.arrow_back),
            color: context.glassMuted,
          ),
          const SizedBox(width: 2),
        ],
        Expanded(
          child: Text(
            title,
            key: const Key('add_provider_header_title'),
            style: theme.textTheme.titleMedium?.copyWith(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              color: context.ap.text,
            ),
          ),
        ),
        if (showClose)
          IconButton(
            key: const Key('add_provider_close'),
            onPressed: onClose,
            tooltip: AppLocalizations.of(context)!.close,
            icon: const Icon(Icons.close),
            color: context.glassMuted,
          ),
      ],
    );
  }
}

class AddProviderGroupLabel extends StatelessWidget {
  const AddProviderGroupLabel(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 12, 4, 6),
      child: Text(
        text,
        style: theme.textTheme.bodySmall?.copyWith(
          fontSize: 12.5,
          color: context.glassMuted,
        ),
      ),
    );
  }
}

class AddProviderNote extends StatelessWidget {
  const AddProviderNote(
    this.text, {
    super.key,
    this.alignment = TextAlign.start,
    this.top = 8,
  });

  final String text;
  final TextAlign alignment;
  final double top;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(4, top, 4, 0),
      child: Text(
        text,
        textAlign: alignment,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          fontSize: 12.5,
          height: 1.6,
          color: context.glassMuted,
        ),
      ),
    );
  }
}

class AddProviderCard extends StatelessWidget {
  const AddProviderCard({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: context.addProviderFill(context.ap.card),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.addProviderEdge(context.ap.cardBorder)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: children),
    );
  }
}

class AddProviderRow extends StatelessWidget {
  const AddProviderRow({
    super.key,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.divider = false,
    this.minHeight = 52,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool divider;
  final double minHeight;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final content = Container(
      constraints: BoxConstraints(minHeight: minHeight),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
      decoration: BoxDecoration(
        border: divider ? Border(top: BorderSide(color: context.ap.divider)) : null,
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w500,
                    color: context.ap.text,
                  ),
                ),
                if (subtitle != null && subtitle!.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontSize: 12,
                      color: context.glassMuted,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 10), trailing!],
        ],
      ),
    );
    if (onTap == null) return content;
    return Material(
      color: Colors.transparent,
      child: InkWell(onTap: onTap, child: content),
    );
  }
}

class AddProviderChevron extends StatelessWidget {
  const AddProviderChevron({super.key});

  @override
  Widget build(BuildContext context) => Icon(
    Icons.chevron_right,
    key: const Key('add_provider_chevron'),
    size: 20,
    color: context.glassMuted,
  );
}

class AddProviderPrimaryButton extends StatelessWidget {
  const AddProviderPrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.buttonKey,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  /// Literal key carried by the inner button itself (never this wrapper),
  /// so keyed finds and driver taps resolve to one FilledButton.
  final Key? buttonKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.labelLarge?.copyWith(
      fontSize: 14.5,
      fontWeight: FontWeight.w500,
    );
    return SizedBox(
      width: double.infinity,
      height: 44,
      child: FilledButton(
        key: buttonKey,
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: theme.colorScheme.solidActionColor,
          foregroundColor: Colors.white,
          disabledBackgroundColor: theme.colorScheme.solidActionColor.withValues(
            alpha: 0.5,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          textStyle: style,
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (icon != null) ...[_actionIcon(icon!, 18), const SizedBox(width: 6)],
            Flexible(
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                maxLines: 1,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class AddProviderLabeledField extends StatelessWidget {
  const AddProviderLabeledField({
    super.key,
    required this.label,
    required this.child,
    this.error,
  });

  final String label;
  final Widget child;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(2, 0, 2, 5),
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                fontSize: 12.5,
                color: context.glassMuted,
              ),
            ),
          ),
          child,
          if (error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(2, 6, 2, 0),
              child: Text(
                error!,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontSize: 12.5,
                  color: context.ap.error,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class AddProviderInput extends StatelessWidget {
  const AddProviderInput({
    super.key,
    required this.controller,
    this.hint,
    this.fieldKey,
    this.obscure = false,
    this.suffix,
    this.error = false,
    this.textAlign,
    this.dirLtr = false,
    this.keyboardType,
    this.onChanged,
    this.onSubmitted,
    this.focusNode,
    this.enabled = true,
  });

  final TextEditingController controller;
  final String? hint;
  final Key? fieldKey;
  final bool obscure;
  final Widget? suffix;
  final bool error;
  final TextAlign? textAlign;
  final bool dirLtr;
  final TextInputType? keyboardType;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final FocusNode? focusNode;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final direction = dirLtr ? TextDirection.ltr : Directionality.of(context);
    return Container(
      height: 46,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: context.addProviderFill(context.ap.field),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: error ? context.ap.error : context.addProviderEdge(context.ap.fieldBorder),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Directionality(
              textDirection: direction,
              child: TextField(
                key: fieldKey,
                controller: controller,
                obscureText: obscure,
                focusNode: focusNode,
                enabled: enabled,
                keyboardType: keyboardType,
                textAlign: textAlign ?? (dirLtr ? TextAlign.right : TextAlign.start),
                onChanged: onChanged,
                onSubmitted: onSubmitted,
                cursorOpacityAnimates: false,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontSize: 14,
                  color: context.ap.text,
                ),
                decoration: InputDecoration(
                  isCollapsed: true,
                  border: InputBorder.none,
                  hintText: hint,
                  hintStyle: theme.textTheme.bodyMedium?.copyWith(
                    fontSize: 14,
                    color: context.glassPlaceholder,
                  ),
                ),
              ),
            ),
          ),
          if (suffix != null) ...[const SizedBox(width: 8), suffix!],
        ],
      ),
    );
  }
}

class AddProviderMessageRow extends StatelessWidget {
  const AddProviderMessageRow({
    super.key,
    required this.icon,
    required this.text,
    required this.color,
    this.top = 8,
  });

  final IconData icon;
  final String text;
  final Color color;
  final double top;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(4, top, 4, 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 17, color: color),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              text,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                fontSize: 12.5,
                color: color,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class AddProviderLinkRow extends StatelessWidget {
  const AddProviderLinkRow({
    super.key,
    required this.icon,
    required this.text,
    required this.onTap,
    this.keyName,
  });

  final IconData icon;
  final String text;
  final VoidCallback? onTap;
  final String? keyName;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: InkWell(
        key: keyName == null ? null : Key(keyName!),
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _actionIcon(icon, 16, color: context.ap.link),
              const SizedBox(width: 5),
              Text(
                text,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: context.ap.link,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class AddProviderChip extends StatelessWidget {
  const AddProviderChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.chipKey,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Key? chipKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: selected ? context.ap.chipSelected : context.addProviderFill(context.ap.chipBackground),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(9),
        side: BorderSide(
          color: selected ? context.ap.chipSelected : context.addProviderEdge(context.ap.scheme.outline),
        ),
      ),
      child: InkWell(
        key: chipKey,
        onTap: onTap,
        borderRadius: BorderRadius.circular(9),
        child: Container(
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          alignment: Alignment.center,
          child: Text(
            label,
            style: theme.textTheme.labelMedium?.copyWith(
              fontSize: 12.5,
              color: selected ? context.ap.onChipSelected : theme.colorScheme.onSurfaceVariant,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ),
    );
  }
}

/// Field labels shared by the connect views.
String addProviderOptionalKeyLabel(AppLocalizations l10n) => l10n.providerSetupApiKeyOptional;

String addProviderFieldLabel(
  AppLocalizations l10n, {
  required bool displayName,
}) => displayName ? l10n.addProviderDisplayNameLabel : l10n.addProviderServerAddress;
