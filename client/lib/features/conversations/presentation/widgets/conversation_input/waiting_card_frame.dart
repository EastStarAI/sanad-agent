import 'package:flutter/material.dart';
import 'package:sanad_client/core/theme/app_typography.dart';

import 'composer_surface.dart';

/// The one frame of every waiting card in the conversation, the timeline and
/// the Background tasks list: a translucent composer surface with a small icon
/// and a title, the request body, and its actions at the reading-direction end.
class WaitingCardFrame extends StatelessWidget {
  const WaitingCardFrame({
    super.key,
    required this.icon,
    required this.title,
    this.titleTrailing,
    this.body,
    this.actions,
    this.highlighted = false,
    this.translucent = true,
    this.padding = const EdgeInsets.all(16),
  });

  final IconData icon;
  final String title;
  final Widget? titleTrailing;
  final Widget? body;
  final Widget? actions;
  final bool highlighted;
  final bool translucent;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ComposerSurface(
      blur: false,
      translucent: translucent,
      color: highlighted ? ComposerSurface.fill(scheme, highlighted: true, translucent: translucent) : null,
      borderColor: highlighted ? scheme.primary : null,
      child: Padding(
        padding: padding,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  icon,
                  size: 16,
                  color: highlighted ? scheme.primary : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: AppTypography.text(
                      context,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      height: 1.25,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
                if (titleTrailing != null)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(start: 6),
                    child: titleTrailing,
                  ),
              ],
            ),
            if (body != null) ...[
              const SizedBox(height: 10),
              body!,
            ],
            if (actions != null) ...[
              const SizedBox(height: 12),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: actions!,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The actions of a waiting card: small content-width controls at the end of
/// the reading direction, wrapping onto another line only when they must.
class WaitingCardActions extends StatelessWidget {
  const WaitingCardActions({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 6,
      children: children,
    );
  }
}

/// One text action of a waiting card. The emphasised action is the inverse
/// surface; every other action is a quiet outlined control.
class WaitingCardActionButton extends StatelessWidget {
  const WaitingCardActionButton({
    super.key,
    required this.label,
    required this.onTap,
    this.emphasised = false,
    this.fullWidth = false,
    this.icon,
    this.labelDirection,
  });

  final String label;
  final VoidCallback? onTap;
  final bool emphasised;
  final bool fullWidth;
  final IconData? icon;
  final TextDirection? labelDirection;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onTap != null;
    final radius = BorderRadius.circular(9);
    final foreground = emphasised ? scheme.surface : scheme.onSurface;
    final content = Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: emphasised ? scheme.onSurface : Colors.transparent,
        borderRadius: radius,
        border: Border.all(
          color: emphasised ? Colors.transparent : scheme.outline.withValues(alpha: 0.28),
        ),
      ),
      child: Row(
        mainAxisSize: fullWidth ? MainAxisSize.max : MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Flexible(
            child: Text(
              label,
              textDirection: labelDirection,
              textAlign: labelDirection == TextDirection.rtl
                  ? TextAlign.right
                  : labelDirection == TextDirection.ltr
                  ? TextAlign.left
                  : TextAlign.center,
              style: AppTypography.text(
                context,
                fontSize: 12.5,
                fontWeight: emphasised ? FontWeight.w600 : FontWeight.w500,
                height: 1.25,
                color: foreground,
              ),
            ),
          ),
          if (icon != null) ...[
            const SizedBox(width: 4),
            Icon(icon, size: 16, color: foreground),
          ],
        ],
      ),
    );

    return Opacity(
      opacity: enabled ? 1 : 0.5,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: label,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            borderRadius: radius,
            child: fullWidth ? SizedBox(width: double.infinity, child: content) : content,
          ),
        ),
      ),
    );
  }
}

/// One compact icon action of a waiting card, with a tooltip and a semantics
/// name because it carries no visible label.
class WaitingCardIconButton extends StatelessWidget {
  const WaitingCardIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.emphasised = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool emphasised;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onPressed != null;
    final radius = BorderRadius.circular(9);
    final foreground = emphasised ? scheme.surface : scheme.onSurface;
    return Opacity(
      opacity: enabled ? 1 : 0.5,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: tooltip,
        child: Tooltip(
          message: tooltip,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: onPressed,
              borderRadius: radius,
              child: Container(
                width: 36,
                height: 32,
                decoration: BoxDecoration(
                  color: emphasised ? scheme.onSurface : Colors.transparent,
                  borderRadius: radius,
                  border: Border.all(
                    color: emphasised ? Colors.transparent : scheme.outline.withValues(alpha: 0.28),
                  ),
                ),
                child: Icon(icon, size: 16, color: foreground),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
