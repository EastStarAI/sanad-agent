import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
// ignore: depend_on_referenced_packages
import 'package:markdown/markdown.dart' as md;
import 'package:sanad_client/features/conversations/domain/models/stream_text_accumulator.dart';
import 'package:sanad_client/features/conversations/presentation/utils/text_utils.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/incremental_markdown_body.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_probe.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_scope.dart';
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

  /// Attributes symmetric probe counts to assistant rows only. Static callers
  /// keep the locked renderer without attaching the measurement probe.
  final bool assistantProbe;

  /// Disables link callbacks and image loading for untrusted file content.
  final bool safeMode;
  final bool allowInlineImages;

  const AppMarkdownRenderer({
    super.key,
    required this.data,
    required this.isFinal,
    this.onTapLink,
    this.builders,
    this.blockMode = false,
    this.textView,
    this.containsRtl,
    this.assistantProbe = false,
    this.safeMode = false,
    this.allowInlineImages = true,
  });

  static Widget inlineImagePlaceholder(Uri uri, String? title, String? alt) {
    final label = alt?.trim();
    if (label == null || label.isEmpty) return const SizedBox.shrink();
    return Text(label);
  }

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
    final scopeProbe = assistantProbe
        ? MarkdownRenderScope.maybeOf(context)?.probe
        : null;
    return LayoutBuilder(
      builder: (layoutContext, constraints) {
        final effectiveBuilders =
            builders ??
            <String, MarkdownElementBuilder>{
              'code': AppInlineCodeBuilder(
                context,
                hasRtlText: containsRtl ?? TextUtils.containsRtl(data),
                maxWidth: constraints.maxWidth,
              ),
            };
        if (scopeProbe == null) {
          return MarkdownBody(
            data: data,
            styleSheet: markdownStyle,
            onTapLink: safeMode ? null : onTapLink,
            imageBuilder: (safeMode || !allowInlineImages) ? inlineImagePlaceholder : null,
            builders: effectiveBuilders,
          );
        }
        return _ProbedMarkdownBody(
          data: data,
          styleSheet: markdownStyle,
          onTapLink: safeMode ? null : onTapLink,
          imageBuilder: (safeMode || !allowInlineImages) ? inlineImagePlaceholder : null,
          builders: effectiveBuilders,
          probe: scopeProbe,
        );
      },
    );
  }
}

/// Locked [MarkdownBody] document path with probe hooks at the package parse
/// and builder execution sites. Used only when a probe is attached; without a
/// probe the exact package widget is used unchanged.
class _ProbedMarkdownBody extends MarkdownBody {
  const _ProbedMarkdownBody({
    required super.data,
    super.styleSheet,
    super.onTapLink,
    super.imageBuilder,
    super.builders,
    required this.probe,
  });

  final MarkdownRenderProbe probe;

  Widget buildWithChildren(BuildContext context, List<Widget>? children) {
    return super.build(context, children);
  }

  @override
  State<MarkdownWidget> createState() => _ProbedMarkdownBodyState();
}

class _ProbedMarkdownBodyState extends State<MarkdownWidget>
    implements MarkdownBuilderDelegate {
  List<Widget>? _children;
  final List<GestureRecognizer> _recognizers = <GestureRecognizer>[];

  MarkdownRenderProbe get _probe => (widget as _ProbedMarkdownBody).probe;

  @override
  void didChangeDependencies() {
    _parseMarkdown();
    super.didChangeDependencies();
  }

  @override
  void didUpdateWidget(covariant MarkdownWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.data != oldWidget.data ||
        widget.styleSheet != oldWidget.styleSheet) {
      _parseMarkdown();
    }
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  void _parseMarkdown() {
    final fallbackStyleSheet = MarkdownStyleSheet.fromTheme(
      Theme.of(context),
    ).copyWith(textScaler: MediaQuery.textScalerOf(context));
    final styleSheet = fallbackStyleSheet.merge(widget.styleSheet);
    _disposeRecognizers();
    final document = md.Document(
      blockSyntaxes: widget.blockSyntaxes,
      inlineSyntaxes: widget.inlineSyntaxes,
      extensionSet: widget.extensionSet ?? md.ExtensionSet.gitHubFlavored,
      encodeHtml: false,
    );
    final lines = const LineSplitter().convert(widget.data);
    _probe.recordParse(widget.data.length);
    final astNodes = document.parseLines(lines);
    final builder = MarkdownBuilder(
      delegate: this,
      selectable: widget.selectable,
      styleSheet: styleSheet,
      imageDirectory: widget.imageDirectory,
      imageBuilder: widget.imageBuilder,
      checkboxBuilder: widget.checkboxBuilder,
      bulletBuilder: widget.bulletBuilder,
      builders: widget.builders,
      paddingBuilders: widget.paddingBuilders,
      fitContent: widget.fitContent,
      listItemCrossAxisAlignment: widget.listItemCrossAxisAlignment,
      onSelectionChanged: widget.onSelectionChanged,
      onTapText: widget.onTapText,
      contextMenuBuilder: widget.contextMenuBuilder,
      softLineBreak: widget.softLineBreak,
    );
    _probe.recordBuild(widget.data.length, tail: false);
    _children = builder.build(astNodes);
  }

  void _disposeRecognizers() {
    if (_recognizers.isEmpty) return;
    final localRecognizers = List<GestureRecognizer>.from(_recognizers);
    _recognizers.clear();
    for (final GestureRecognizer recognizer in localRecognizers) {
      recognizer.dispose();
    }
  }

  @override
  GestureRecognizer createLink(String text, String? href, String title) {
    final TapGestureRecognizer recognizer = TapGestureRecognizer()
      ..onTap = () {
        widget.onTapLink?.call(text, href, title);
      };
    _recognizers.add(recognizer);
    return recognizer;
  }

  @override
  TextSpan formatText(MarkdownStyleSheet styleSheet, String code) {
    final normalized = code.replaceAll(RegExp(r'\n$'), '');
    final highlighter = widget.syntaxHighlighter;
    if (highlighter != null) {
      return highlighter.format(normalized);
    }
    return TextSpan(style: styleSheet.code, text: normalized);
  }

  @override
  Widget build(BuildContext context) {
    return (widget as _ProbedMarkdownBody).buildWithChildren(
      context,
      _children,
    );
  }
}
