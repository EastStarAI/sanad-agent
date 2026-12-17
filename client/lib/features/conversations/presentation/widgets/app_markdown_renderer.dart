import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:sanad_client/features/conversations/domain/models/stream_text_accumulator.dart';
import 'package:sanad_client/features/conversations/presentation/utils/text_utils.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/incremental_markdown_body.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_style_helper.dart';

/// Application-owned Markdown boundary for progressive and completed text.
///
/// Static callers use the single locked [MarkdownBody] document path.
/// Assistant streaming and settled rows enable [blockMode] so completed blocks
/// are parsed/rendered once, the tail renders live Markdown, and the settle
/// handoff reuses the scoped parse cache with whole-message bidi parity.
class AppMarkdownRenderer extends StatelessWidget {
  final String data;
  final bool isFinal;
  final void Function(String text, String? href, String title)? onTapLink;
  final Map<String, MarkdownElementBuilder>? builders;
  final bool blockMode;
  final StreamTextView? textView;
  final bool? containsRtl;

  const AppMarkdownRenderer({
    super.key,
    required this.data,
    required this.isFinal,
    this.onTapLink,
    this.builders,
    this.blockMode = false,
    this.textView,
    this.containsRtl,
  });

  @override
  Widget build(BuildContext context) {
    if (blockMode) {
      return MarkdownBlockBody(
        data: data,
        isFinal: isFinal,
        textView: textView,
        onTapLink: onTapLink,
        builders: builders,
        containsRtl: containsRtl,
      );
    }
    final markdownStyle = MarkdownStyleHelper.getStyleSheet(
      context,
      isFinal: isFinal,
    );
    return LayoutBuilder(
      builder: (layoutContext, constraints) {
        return MarkdownBody(
          data: data,
          styleSheet: markdownStyle,
          onTapLink: onTapLink,
          builders:
              builders ??
              {
                'code': AppInlineCodeBuilder(
                  context,
                  hasRtlText: TextUtils.containsRtl(data),
                  maxWidth: constraints.maxWidth,
                ),
              },
        );
      },
    );
  }
}
