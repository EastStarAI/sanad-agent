import 'package:flutter/material.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';

/// One selectable row of a picker window (a model, a voice, ...).
///
/// A long [title] wraps instead of being cut, and a Latin name keeps its
/// left-to-right order inside Arabic text. The row is at least 44 logical
/// pixels high. [selected] paints the chosen tint and (unless [showCheck] is
/// false) a check at the far end; [highlighted] is the keyboard-focus row;
/// [inset] indents the row
/// (a voice nested under its model); [progress] draws a determinate bar
/// under the row (a download) and [busy] a spinner in the trailing slot
/// area; [expanded] adds the expand/collapse arrow. [details] puts caller
/// content under the subtitle (badges, size, progress) inside the row.
class PickerRow extends StatelessWidget {
  const PickerRow({
    super.key,
    required this.title,
    this.titleKey,
    this.subtitle,
    this.details,
    this.centerSingleLine = false,
    this.leading,
    this.trailing,
    this.selected = false,
    this.showCheck = true,
    this.highlighted = false,
    this.enabled = true,
    this.busy = false,
    this.progress,
    this.expanded,
    this.inset = 0,
    this.onTap,
    this.semanticsLabel,
  });

  final String title;

  /// Key on the title text, for consumers whose tests address it by id.
  final Key? titleKey;
  final String? subtitle;

  /// Optional block under the subtitle (badges, size, progress, ...).
  final Widget? details;

  /// Centre title-only content in the minimum row height.
  final bool centerSingleLine;

  /// Optional leading slot (brand mark, play button, ...).
  final Widget? leading;

  /// Optional trailing signs slot (capability marks, actions, ...).
  final Widget? trailing;

  final bool selected;

  /// Whether [selected] also shows the check sign; false keeps only the tint
  /// (a chosen row in the recently-used group, whose group row carries the
  /// one check).
  final bool showCheck;
  final bool highlighted;
  final bool enabled;
  final bool busy;

  /// Determinate progress in `0..1` drawn under the row; null hides it.
  final double? progress;

  /// When non-null, the expand/collapse arrow (true = expanded).
  final bool? expanded;

  /// Extra start-side indent inside the group box.
  final double inset;

  final VoidCallback? onTap;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tappable = enabled && onTap != null;
    final titleColor = enabled ? scheme.onSurface : scheme.onSurface.withValues(alpha: 0.45);
    final subtitleColor = enabled ? scheme.onSurfaceVariant : scheme.onSurface.withValues(alpha: 0.35);

    final content = Padding(
      padding: EdgeInsetsDirectional.only(
        start: 14 + inset,
        end: 14,
        top: 7,
        bottom: 7,
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: centerSingleLine && subtitle == null && details == null && progress == null
              ? MainAxisAlignment.center
              : MainAxisAlignment.start,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                if (leading != null) ...[leading!, const SizedBox(width: 10)],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        key: titleKey,
                        textDirection: _strongDirection(title),
                        style: TextStyle(
                          color: titleColor,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w500,
                          height: 1.5,
                        ),
                      ),
                      if (subtitle != null)
                        Text(
                          subtitle!,
                          textDirection: _strongDirection(subtitle!),
                          style: TextStyle(
                            color: subtitleColor,
                            fontSize: 12,
                            height: 1.5,
                          ),
                        ),
                      if (details != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: details!,
                        ),
                    ],
                  ),
                ),
                if (busy) ...[
                  const SizedBox(width: 10),
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: AppProgressIndicator(strokeWidth: 2),
                  ),
                ],
                if (trailing != null) ...[const SizedBox(width: 10), trailing!],
                if (expanded != null) ...[
                  const SizedBox(width: 6),
                  Icon(
                    expanded! ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                    color: subtitleColor,
                  ),
                ],
                if (selected && showCheck) ...[
                  const SizedBox(width: 6),
                  Icon(Icons.check_circle, size: 20, color: scheme.primary),
                ],
              ],
            ),
            if (progress != null) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(
                value: progress!.clamp(0, 1),
                minHeight: 2,
              ),
            ],
          ],
        ),
      ),
    );

    final color = highlighted
        ? scheme.primary.withValues(alpha: 0.16)
        : selected
        ? scheme.primary.withValues(alpha: 0.11)
        : Colors.transparent;

    // The label is read once: by default the title/subtitle texts carry
    // it; a custom semanticsLabel replaces them (texts excluded) instead
    // of being read on top of them.
    return Semantics(
      button: onTap != null,
      selected: selected,
      enabled: enabled,
      label: semanticsLabel,
      child: Material(
        color: color,
        child: ExcludeSemantics(
          excluding: semanticsLabel != null,
          child: tappable ? InkWell(onTap: onTap, child: content) : content,
        ),
      ),
    );
  }
}

/// Direction of the first strong character in [text] (Latin vs Arabic), so
/// a Latin model name keeps its order inside Arabic UI text and vice versa.
/// Null lets the ambient directionality decide (no strong character).
TextDirection? _strongDirection(String text) {
  for (final rune in text.runes) {
    if ((rune >= 0x41 && rune <= 0x5A) || (rune >= 0x61 && rune <= 0x7A)) {
      return TextDirection.ltr;
    }
    if ((rune >= 0x600 && rune <= 0x6FF) ||
        (rune >= 0x750 && rune <= 0x77F) ||
        (rune >= 0x8A0 && rune <= 0x8FF) ||
        (rune >= 0xFB50 && rune <= 0xFDFF) ||
        (rune >= 0xFE70 && rune <= 0xFEFF)) {
      return TextDirection.rtl;
    }
  }
  return null;
}
