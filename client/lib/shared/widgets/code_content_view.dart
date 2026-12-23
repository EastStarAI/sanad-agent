import 'package:flutter/material.dart';
import 'package:sanad_client/core/theme/app_typography.dart';

/// Renders code with line numbers, LTR direction, selection, and scrolling.
///
/// Shared by the conversation file tool row and the right-panel file viewer.
class CodeContentView extends StatelessWidget {
  const CodeContentView({
    super.key,
    required this.code,
    this.highlightedSpan,
    this.startLine = 1,
    this.scrollController,
    this.horizontalScrollKey,
    this.horizontalScrollStorageKey,
    this.height,
    this.decorated = true,
  });

  final String code;
  final TextSpan? highlightedSpan;
  final int startLine;
  final ScrollController? scrollController;
  final Key? horizontalScrollKey;
  final Key? horizontalScrollStorageKey;
  final double? height;
  final bool decorated;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final defaultStyle = AppTypography.mono(
      fontSize: 11,
      color: theme.colorScheme.onSurface,
      height: 1.5,
    );
    final lineCount = '\n'.allMatches(code).length + 1;
    final lineNumbers = List.generate(lineCount, (i) => '${startLine + i}').join('\n');
    final lineNumbersStyle = AppTypography.mono(
      fontSize: 11,
      color: theme.colorScheme.onSurface.withValues(alpha: 0.3),
      height: 1.5,
    );

    Widget horizontalScroll = SingleChildScrollView(
      key: horizontalScrollKey,
      scrollDirection: Axis.horizontal,
      child: SelectableText.rich(
        highlightedSpan ?? TextSpan(text: code, style: defaultStyle),
      ),
    );
    if (horizontalScrollStorageKey != null) {
      horizontalScroll = KeyedSubtree(key: horizontalScrollStorageKey, child: horizontalScroll);
    }

    final body = Directionality(
      textDirection: TextDirection.ltr,
      child: SingleChildScrollView(
        controller: scrollController,
        scrollDirection: Axis.vertical,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              lineNumbers,
              style: lineNumbersStyle,
              textAlign: TextAlign.right,
            ),
            const SizedBox(width: 12),
            Expanded(child: horizontalScroll),
          ],
        ),
      ),
    );

    final child = decorated
        ? Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: isDark ? 0.1 : 0.3),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.05),
              ),
            ),
            child: body,
          )
        : Padding(padding: const EdgeInsets.all(10), child: body);

    return height == null ? child : SizedBox(height: height, width: double.infinity, child: child);
  }
}
