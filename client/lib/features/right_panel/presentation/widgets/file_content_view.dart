import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/conversations/presentation/utils/text_utils.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/app_markdown_renderer.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/code_highlighting.dart';
import 'package:sanad_client/shared/widgets/code_content_view.dart';

/// Threshold above which a file renders as lazy plain rows instead of one
/// selectable [CodeContentView] text (highlighted for known languages).
const int kHighlightedCodeMaxChars = 24000;

/// Threshold above which Markdown renders as lazy plain rows instead of [AppMarkdownRenderer].
const int kMarkdownRenderMaxChars = 32000;

/// Cumulative character cap kept in memory for one open file tab.
const int kMaxDisplayChars = 200000;

/// Logical lines requested per page from the Agent.
const int kFileReadPageLines = 200;

bool isMarkdownFilePath(String path) {
  final lower = path.toLowerCase();
  return lower.endsWith('.md') || lower.endsWith('.markdown');
}

/// Renders one loaded file as safe Markdown, highlighted code, or lazy plain rows.
class FileContentView extends StatelessWidget {
  const FileContentView({
    super.key,
    required this.path,
    required this.storageScope,
    required this.lines,
    required this.contentLength,
    required this.maxLineLength,
    required this.scrollController,
    required this.highlightCache,
    this.smallContent,
    this.showMarkdown = true,
  });

  final String path;

  /// Conversation identity scoping remembered scroll places, so the same path
  /// open in another conversation starts at its own offset.
  final String storageScope;

  final List<String> lines;
  final int contentLength;
  final int maxLineLength;
  final ScrollController scrollController;
  final CodeHighlightCache highlightCache;
  final String? smallContent;

  /// False renders a Markdown file through the same code/plain paths as
  /// every other text file, with the same size limits.
  final bool showMarkdown;

  @override
  Widget build(BuildContext context) {
    final content = smallContent;
    if (content != null && showMarkdown && isMarkdownFilePath(path) && contentLength <= kMarkdownRenderMaxChars) {
      final dir = TextUtils.getTextDirection(content);
      return SingleChildScrollView(
        key: const Key('right_panel_file_markdown'),
        controller: scrollController,
        padding: const EdgeInsets.all(12),
        child: SelectionArea(
          child: Directionality(
            textDirection: dir,
            child: AppMarkdownRenderer(data: content, isFinal: true, safeMode: true),
          ),
        ),
      );
    }

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final monoStyle = AppTypography.mono(fontSize: 11, color: theme.colorScheme.onSurface, height: 1.5);
    final hasKnownLang = languageNameForPath(path) != null;

    // Up to the cap every non-Markdown file is one selectable text: highlighted
    // for a known language, plain colours otherwise. Line numbers stay in a
    // separate unselectable gutter, so copies keep the line breaks only.
    if (content != null && contentLength <= kHighlightedCodeMaxChars) {
      final span = hasKnownLang
          ? highlightCache.codeBlockSpan(content, path, baseStyle: monoStyle, isDark: isDark)
          : null;
      return CodeContentView(
        key: const Key('right_panel_file_code'),
        code: content,
        highlightedSpan: span,
        scrollController: scrollController,
        horizontalScrollKey: const Key('right_panel_file_code_horizontal'),
        horizontalScrollStorageKey: PageStorageKey<String>(
          'right_panel_file_code_horizontal:$storageScope:$path',
        ),
        decorated: false,
      );
    }

    // Large code, large Markdown, and unknown formats stay lazy and LTR.
    final gutterWidth = math.max(24.0, lines.length.toString().length * 8.0 + 8.0);
    final lineNumberStyle = AppTypography.mono(
      fontSize: 11,
      color: theme.colorScheme.onSurface.withValues(alpha: 0.35),
      height: 1.5,
    );
    final estimatedWidth = gutterWidth + 12 + maxLineLength * 7.4 + 24;

    return Directionality(
      textDirection: TextDirection.ltr,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = math.max(constraints.maxWidth, estimatedWidth);
          return KeyedSubtree(
            key: PageStorageKey<String>('right_panel_file_plain_horizontal:$storageScope:$path'),
            child: SingleChildScrollView(
              key: const Key('right_panel_file_plain_horizontal'),
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: width,
                child: ListView.builder(
                  key: const Key('right_panel_file_plain_list'),
                  controller: scrollController,
                  padding: const EdgeInsets.all(10),
                  itemExtent: 18,
                  itemCount: lines.length,
                  itemBuilder: (context, index) => Row(
                    children: [
                      SizedBox(
                        width: gutterWidth,
                        child: Text(
                          '${index + 1}',
                          textAlign: TextAlign.right,
                          maxLines: 1,
                          style: lineNumberStyle,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          lines[index],
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.visible,
                          style: monoStyle,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
