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
    this.headerAction,
    this.body,
    this.actions,
    this.actionsAlignment = AlignmentDirectional.centerEnd,
    this.highlighted = false,
    this.translucent = true,
    this.padding = const EdgeInsets.all(16),
  });

  final IconData icon;
  final String title;
  final Widget? titleTrailing;
  final Widget? headerAction;
  final Widget? body;
  final Widget? actions;
  final AlignmentGeometry actionsAlignment;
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
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(
                  icon,
                  size: 16,
                  color: highlighted ? scheme.primary : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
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
                ),
                if (headerAction != null)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(start: 6),
                    child: headerAction,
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
                alignment: actionsAlignment,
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
  const WaitingCardActions({
    super.key,
    required this.children,
    this.alignment = WrapAlignment.end,
  });

  final List<Widget> children;
  final WrapAlignment alignment;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      alignment: alignment,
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
    this.dashed = false,
    this.icon,
    this.labelDirection,
  });

  final String label;
  final VoidCallback? onTap;
  final bool emphasised;
  final bool fullWidth;
  final bool dashed;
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
        border: dashed
            ? null
            : Border.all(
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

    final body = fullWidth ? SizedBox(width: double.infinity, child: content) : content;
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
            child: dashed
                ? CustomPaint(
                    foregroundPainter: _DashedRoundedBorderPainter(
                      color: scheme.outline.withValues(alpha: 0.4),
                      radius: radius,
                    ),
                    child: body,
                  )
                : body,
          ),
        ),
      ),
    );
  }
}

class _DashedRoundedBorderPainter extends CustomPainter {
  const _DashedRoundedBorderPainter({required this.color, required this.radius});

  final Color color;
  final BorderRadius radius;

  @override
  void paint(Canvas canvas, Size size) {
    const strokeWidth = 1.0;
    const dash = 4.0;
    const gap = 3.0;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth;
    final rect = (Offset.zero & size).deflate(strokeWidth / 2);
    final path = Path()..addRRect(radius.toRRect(rect));
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final end = (distance + dash).clamp(0.0, metric.length);
        canvas.drawPath(metric.extractPath(distance, end), paint);
        distance += dash + gap;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedRoundedBorderPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.radius != radius;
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
