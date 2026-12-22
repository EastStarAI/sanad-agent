import 'dart:convert';

// ignore: depend_on_referenced_packages
import 'package:markdown/markdown.dart' as md;
import 'package:sanad_client/features/conversations/presentation/utils/markdown_block_splitter.dart';

import 'markdown_perf_fixture.dart';
import 'markdown_perf_metrics.dart';

/// Locked package parse matching the single-document `MarkdownBody` arm.
List<md.Node> parseLockedMarkdownBaseline(String source) {
  final document = md.Document(
    extensionSet: md.ExtensionSet.gitHubFlavored,
    encodeHtml: false,
  );
  return document.parseLines(const LineSplitter().convert(source));
}

/// Stable AST signature used by the every-prefix parity oracle.
String markdownAstSignature(List<md.Node> nodes) {
  final buffer = StringBuffer();
  void write(md.Node node) {
    if (node is md.Text) {
      buffer.write('T:${node.text}');
      return;
    }
    if (node is md.Element) {
      final attributes = node.attributes.entries
          .map((entry) => '${entry.key}=${entry.value}')
          .join(',');
      buffer.write('E:${node.tag}[$attributes](');
      final children = node.children;
      if (children != null) {
        for (final child in children) {
          write(child);
        }
      }
      buffer.write(')');
      return;
    }
    buffer.write('?');
  }

  for (final node in nodes) {
    write(node);
  }
  return buffer.toString();
}

/// Incremental arm signature: whole-document baseline on fallback, otherwise
/// committed block parse sources followed by the live tail parse source.
String incrementalMarkdownParitySignature(
  MarkdownSplitResult result,
  String source,
) {
  if (result.fallback) {
    return markdownAstSignature(parseLockedMarkdownBaseline(source));
  }
  final nodes = <md.Node>[];
  for (final block in result.blocks) {
    nodes.addAll(parseLockedMarkdownBaseline(block.parseSource));
  }
  if (result.tailParseSource.isNotEmpty) {
    nodes.addAll(parseLockedMarkdownBaseline(result.tailParseSource));
  }
  return markdownAstSignature(nodes);
}

/// Accumulates bounded prefix-parity observations without storing content.
class MarkdownParityTracker {
  int _prefixesChecked = 0;
  int _mismatchCount = 0;
  String? _firstMismatchWorkload;
  int? _firstMismatchWorkloadIndex;
  int? _firstMismatchChunkIndex;
  String? _firstMismatchReason;

  void recordComparison({
    required bool matches,
    required MarkdownPerfWorkload workload,
    required int workloadIndex,
    required int chunkIndex,
    required String mismatchReason,
  }) {
    _prefixesChecked += 1;
    if (matches) return;
    _mismatchCount += 1;
    if (_firstMismatchReason == null) {
      _firstMismatchWorkload = workload.id;
      _firstMismatchWorkloadIndex = workloadIndex;
      _firstMismatchChunkIndex = chunkIndex;
      _firstMismatchReason = mismatchReason;
    }
  }

  MarkdownParityResult toResult() {
    return MarkdownParityResult(
      prefixesChecked: _prefixesChecked,
      mismatchCount: _mismatchCount,
      firstMismatchWorkload: _firstMismatchWorkload,
      firstMismatchWorkloadIndex: _firstMismatchWorkloadIndex,
      firstMismatchChunkIndex: _firstMismatchChunkIndex,
      firstMismatchReason: _firstMismatchReason,
    );
  }
}

/// Compares incremental arm AST signatures with locked baseline AST signatures
/// for every workload and every contiguous chunk prefix.
MarkdownParityResult checkMarkdownFixtureParity(MarkdownPerfFixture fixture) {
  const mismatchReason = 'incremental_ast_mismatch';
  final tracker = MarkdownParityTracker();
  for (final answer in fixture.answers) {
    final splitter = MarkdownBlockSplitter();
    final accumulated = StringBuffer();
    for (var chunkIndex = 0; chunkIndex < answer.chunks.length; chunkIndex++) {
      accumulated.write(answer.chunks[chunkIndex]);
      final prefix = accumulated.toString();
      final split = splitter.consume(prefix, append: chunkIndex > 0);
      final incremental = incrementalMarkdownParitySignature(split, prefix);
      final locked = markdownAstSignature(parseLockedMarkdownBaseline(prefix));
      tracker.recordComparison(
        matches: incremental == locked,
        workload: answer.workload,
        workloadIndex: answer.workloadIndex,
        chunkIndex: chunkIndex,
        mismatchReason: mismatchReason,
      );
    }
  }
  return tracker.toResult();
}
