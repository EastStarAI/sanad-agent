import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// Small pill switching a Markdown file between its rendered and code views.
///
/// About the size of a neighbouring header icon button (52 x 24). The row
/// follows ambient directionality, so the segments mirror in RTL, but the
/// icons themselves never mirror: `</>` reads the same in both directions.
class MarkdownViewSwitch extends StatelessWidget {
  const MarkdownViewSwitch({super.key, required this.showMarkdown, required this.onChanged});

  /// True shows the rendered view; false shows the code view.
  final bool showMarkdown;
  final ValueChanged<bool> onChanged;

  static const double width = 52;
  static const double height = 24;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final colors = Theme.of(context).colorScheme;

    Widget segment({
      required bool selected,
      required String tooltip,
      required Key key,
      required IconData icon,
      required VoidCallback onPressed,
    }) {
      return Semantics(
        button: true,
        selected: selected,
        label: tooltip,
        child: IconButton(
          key: key,
          tooltip: tooltip,
          onPressed: onPressed,
          // Forced LTR: the code glyph is never mirrored in RTL.
          icon: Icon(icon, size: 16, textDirection: TextDirection.ltr),
          color: selected ? colors.onSurface : colors.onSurfaceVariant,
          padding: EdgeInsets.zero,
          visualDensity: VisualDensity.compact,
          constraints: const BoxConstraints.tightFor(height: 20),
          focusColor: colors.onSurface.withValues(alpha: 0.08),
          style: IconButton.styleFrom(
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            padding: EdgeInsets.zero,
            backgroundColor: selected ? colors.onSurface.withValues(alpha: 0.12) : Colors.transparent,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
        ),
      );
    }

    return Container(
      width: width,
      height: height,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(height / 2),
        border: Border.all(color: colors.outline.withValues(alpha: 0.16)),
      ),
      child: Row(
        children: [
          Expanded(
            child: segment(
              selected: showMarkdown,
              tooltip: l10n.markdownRenderedViewTooltip,
              key: const Key('view_mode_rendered_btn'),
              icon: Symbols.visibility_rounded,
              onPressed: () => onChanged(true),
            ),
          ),
          Expanded(
            child: segment(
              selected: !showMarkdown,
              tooltip: l10n.markdownCodeViewTooltip,
              key: const Key('view_mode_code_btn'),
              icon: Symbols.code_rounded,
              onPressed: () => onChanged(false),
            ),
          ),
        ],
      ),
    );
  }
}
