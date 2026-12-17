import 'dart:convert';

// ignore: depend_on_referenced_packages
import 'package:markdown/markdown.dart' as md;
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/presentation/utils/markdown_block_splitter.dart';

import '../../support/synthetic_arabic_markdown.dart';

String _astSignature(List<md.Node> nodes) {
  final buffer = StringBuffer();
  void write(md.Node node) {
    if (node is md.Text) {
      buffer.write('T:${node.text}');
      return;
    }
    if (node is md.Element) {
      final attributes = node.attributes.entries.map((entry) => '${entry.key}=${entry.value}').join(',');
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

/// Locked package path, independent of the production parse helper.
List<md.Node> _baselineNodes(String source) {
  final document = md.Document(
    extensionSet: md.ExtensionSet.gitHubFlavored,
    encodeHtml: false,
  );
  return document.parseLines(const LineSplitter().convert(source));
}

String _incrementalSignature(MarkdownSplitResult result, String source) {
  if (result.fallback) {
    return _astSignature(_baselineNodes(source));
  }
  final nodes = <md.Node>[];
  for (final block in result.blocks) {
    nodes.addAll(_baselineNodes(block.parseSource));
  }
  if (result.tailParseSource.isNotEmpty) {
    nodes.addAll(_baselineNodes(result.tailParseSource));
  }
  return _astSignature(nodes);
}

void main() {
  group('finalized-line state machine promotes only proven boundaries', () {
    test('partial line and paragraph without blank line stay tail', () {
      final splitter = MarkdownBlockSplitter();
      var result = splitter.consume('Hello', append: false);
      expect(result.blocks, isEmpty);
      expect(result.tailSource, 'Hello');
      expect(result.fallback, isFalse);

      result = splitter.consume('Hello world', append: true);
      expect(result.blocks, isEmpty);
      expect(result.tailSource, 'Hello world');

      result = splitter.consume('Hello world\n', append: true);
      expect(result.blocks, isEmpty);
      expect(result.tailSource, 'Hello world\n');

      result = splitter.consume('Hello world\n\n', append: true);
      expect(result.blocks, hasLength(1));
      final block = result.blocks.single;
      expect(block.startLine, 0);
      expect(block.source, 'Hello world\n');
      expect(block.parseSource, 'Hello world');
      expect(block.separatorAfter, '\n');
      expect(result.tailSource, isEmpty);
      expect(block.source + block.separatorAfter + result.tailSource, 'Hello world\n\n');
    });

    test('split CRLF holds trailing CR until LF arrives', () {
      final splitter = MarkdownBlockSplitter();
      var result = splitter.consume('Line one\r', append: false);
      expect(result.blocks, isEmpty);
      expect(result.tailSource, 'Line one\r');

      result = splitter.consume('Line one\r\n', append: true);
      expect(result.blocks, isEmpty);
      expect(result.tailSource, 'Line one\r\n');

      result = splitter.consume('Line one\r\n\r\n', append: true);
      expect(result.blocks, hasLength(1));
      expect(result.blocks.single.parseSource, 'Line one');
      expect(result.blocks.single.separatorAfter, '\r\n');
      expect(
        result.blocks.single.source + result.blocks.single.separatorAfter + result.tailSource,
        'Line one\r\n\r\n',
      );
    });

    test('bare CR matches LineSplitter line semantics', () {
      final splitter = MarkdownBlockSplitter();
      var result = splitter.consume('A\rB\r\r', append: false);
      expect(result.blocks, isEmpty);
      expect(result.tailSource, 'A\rB\r\r');

      result = splitter.consume('A\rB\r\r\n', append: true);
      expect(result.blocks, hasLength(1));
      expect(result.blocks.single.parseSource, 'A\rB');
      expect(result.blocks.single.separatorAfter, '\r\n');
    });

    test('ATX heading stays tail until a finalized blank or next line boundary', () {
      final splitter = MarkdownBlockSplitter();
      var result = splitter.consume('# Title\n', append: false);
      expect(result.blocks, isEmpty);
      expect(result.tailSource, '# Title\n');

      result = splitter.consume('# Title\n\n', append: true);
      expect(result.blocks, hasLength(1));
      expect(result.blocks.single.parseSource, '# Title');
      expect(result.blocks.single.startLine, 0);

      final direct = MarkdownBlockSplitter();
      result = direct.consume('# Title\nBody\n', append: false);
      expect(result.fallback, isFalse);
      expect(result.blocks, hasLength(1));
      expect(result.blocks.single.parseSource, '# Title');
      expect(result.tailSource, 'Body\n');
    });

    test('unclosed fence stays tail; closing fence must be finalized and valid', () {
      final splitter = MarkdownBlockSplitter();
      var result = splitter.consume('````\ncode\n', append: false);
      expect(result.blocks, isEmpty);
      expect(result.tailSource, '````\ncode\n');
      expect(result.fallback, isFalse);

      // Shorter closing fence does not close.
      result = splitter.consume('````\ncode\n```\n', append: true);
      expect(result.blocks, isEmpty);

      // Wrong fence char does not close.
      result = splitter.consume('````\ncode\n```\n~~~\n', append: true);
      expect(result.blocks, isEmpty);

      // Four-space indented fence does not close.
      result = splitter.consume('````\ncode\n```\n~~~\n    ````\n', append: true);
      expect(result.blocks, isEmpty);

      // Valid longer closing fence finalized by newline closes the block.
      result = splitter.consume('````\ncode\n```\n~~~\n    ````\n`````\n', append: true);
      expect(result.blocks, hasLength(1));
      final block = result.blocks.single;
      expect(block.parseSource, '````\ncode\n```\n~~~\n    ````\n`````');
      expect(result.tailSource, isEmpty);
    });

    test('trailing EOF line without newline remains the tail', () {
      final splitter = MarkdownBlockSplitter();
      final result = splitter.consume('Paragraph\n\nFinal', append: false);
      expect(result.blocks, hasLength(1));
      expect(result.blocks.single.parseSource, 'Paragraph');
      expect(result.tailSource, 'Final');
      expect(result.tailStartLine, 2);
    });

    test('mixed block source slices reconstruct the input verbatim', () {
      const source = 'A\n\n# H\n\n```\nx\n```\n\nB';
      final splitter = MarkdownBlockSplitter();
      final result = splitter.consume(source, append: false);
      expect(result.fallback, isFalse);
      expect(result.blocks, hasLength(3));
      final rebuilt = StringBuffer();
      for (final block in result.blocks) {
        rebuilt
          ..write(block.source)
          ..write(block.separatorAfter);
      }
      rebuilt.write(result.tailSource);
      expect(rebuilt.toString(), source);
    });

    test('leading blank lines and blank-only source never commit blocks', () {
      final splitter = MarkdownBlockSplitter();
      final blank = splitter.consume('\n\n   \n', append: false);
      expect(blank.blocks, isEmpty);
      expect(blank.tailSource.trim(), isEmpty);
      expect(blank.fallback, isFalse);

      final splitter2 = MarkdownBlockSplitter();
      final leading = splitter2.consume('\n\nText\n\n', append: false);
      expect(leading.blocks, hasLength(1));
      expect(leading.blocks.single.parseSource, 'Text');
      expect(leading.blocks.single.startLine, 2);
    });

    test('tab-indented and four-space indented lines take fallback', () {
      for (final fixture in ['\tcode\n', '    code\n']) {
        final splitter = MarkdownBlockSplitter();
        final result = splitter.consume(fixture, append: false);
        expect(result.fallback, isTrue, reason: 'fixture: $fixture');
      }
    });

    test('single-hyphen underline stays in paragraph context instead of splitting a list marker', () {
      final splitter = MarkdownBlockSplitter();
      final streaming = splitter.consume('Title\n-\n', append: false);
      expect(streaming.fallback, isFalse);
      expect(streaming.blocks, isEmpty);
      expect(streaming.tailSource, 'Title\n-\n');

      final committed = splitter.consume('Title\n-\n\n', append: true);
      expect(committed.fallback, isFalse);
      expect(committed.blocks, hasLength(1));
      expect(committed.blocks.single.parseSource, 'Title\n-');
    });

    test('pipe table run commits as one blank-bounded block', () {
      final splitter = MarkdownBlockSplitter();
      final result = splitter.consume(
        '| A | B |\n| --- | --- |\n| 1 | 2 |\n\nNext.',
        append: false,
      );
      expect(result.fallback, isFalse);
      expect(result.blocks, hasLength(1));
      expect(result.blocks.single.parseSource, '| A | B |\n| --- | --- |\n| 1 | 2 |');
      expect(result.blocks.single.separatorAfter, '\n');
      expect(result.tailSource, 'Next.');
    });

    test('list-to-fenced transition with unproven ownership takes sticky fallback', () {
      final splitter = MarkdownBlockSplitter();
      final result = splitter.consume('- item\n```\n\nliteral\n```\n', append: false);
      expect(result.fallback, isTrue);
      expect(result.fallbackReason, 'list_container_transition');
      expect(result.blocks, isEmpty);
    });
  });

  group('differential oracle against locked parser baseline', () {
    const safeFixtures = <String>[
      'Plain paragraph one.\n\nPlain paragraph two.',
      '# Heading one\n\nBody text',
      'Intro.\n\n```dart\nvoid main() {}\n```\n\nOutro.',
      'Line one\r\n\r\nLine two',
      'Use `inline` code.\n\nSecond block.',
      'Bare\rCR\r\rSecond\rblock',
      'First line\nsecond line\n\nThird line',
      'Link [docs](https://example.com).\n\nNext.',
      '- item one\n- item two',
      '1. ordered\n2. next',
      '- item\n\n  continuation\n\nNext paragraph.',
      'Paragraph\n- item\n1. next\n\nAfter',
      '# Heading\nParagraph\n\n## Next\n- item',
      '- item\n\nParagraph',
      '- item\n\n```\ncode\n```\n\nAfter',
      '```\na\n```\u00a0\n```\nb\n\nc',
      '~~~\na\n~~~\u2028\nb\n\nc',
      'Title\n-\n',
      '---',
      'Heading\n===',
      'a | b\n--- | ---\n1 | 2',
      '| A | B |\n| --- | --- |\n| 1 | 2 |\n\nAfter table.',
      'Paragraph one\n\n---\n\n***\n\n___\n\nHeading\n===\n\nTitle\n-\n\nNext.',
      'Inline <br> tag and <https://example.com> link.\n\n- item <br> <mailto:a@b.com>\n\nAfter.',
      '```dart\nfinal values = <String>[]; // a | b\n---\n<https://example.com>\nTitle\n-\n```\n\nAfter.',
    ];

    const unsafeFixtures = <String>[
      '> quoted\n> lines',
      '<div>html</div>',
      'Paragraph\n\n<div>\nhtml\n</div>',
      '- item\n```\n\nliteral\n```\n',
      'Use [label][id] here.',
      'Use [label][] here.',
      'Use [label] here.',
      'Footnote[^1].',
      'See [x][late].\n\n[late]: https://example.com',
      'Paragraph\n\n[^1]: note',
      '- Use [label][id] here.',
      '- Footnote[^1].',
      '- item\n\n> quote',
      '    indented code',
      '\ttab code',
    ];

    List<String> boundedPartitions(String source) {
      final partitions = <String>[];
      // Single-unit appends exercise every prefix.
      partitions.add(source);
      // Every single split point where size permits.
      for (var i = 1; i < source.length; i++) {
        partitions.add('${source.substring(0, i)}|${source.substring(i)}');
      }
      // Fixed seeded multi-splits (never every partition).
      var seed = 17;
      for (var k = 0; k < 8; k++) {
        final chunks = <String>[];
        var cursor = 0;
        while (cursor < source.length) {
          seed = (seed * 1103515245 + 12345) & 0x7fffffff;
          final step = 1 + (seed % 7);
          final end = (cursor + step).clamp(0, source.length);
          chunks.add(source.substring(cursor, end));
          cursor = end;
        }
        partitions.add(chunks.join('|'));
      }
      return partitions;
    }

    test('safe fixtures match baseline at every prefix and bounded partition', () {
      for (final fixture in safeFixtures) {
        final splitter = MarkdownBlockSplitter();
        String? previousSource;
        for (var i = 1; i <= fixture.length; i++) {
          final prefix = fixture.substring(0, i);
          final result = splitter.consume(prefix, append: true);
          expect(result.fallback, isFalse, reason: 'prefix "$prefix"');
          expect(
            _incrementalSignature(result, prefix),
            _astSignature(_baselineNodes(prefix)),
            reason: 'prefix "$prefix" of "$fixture"',
          );
          previousSource = prefix;
        }
        expect(previousSource, fixture);

        for (final partition in boundedPartitions(fixture)) {
          final splitter = MarkdownBlockSplitter();
          final parts = partition.split('|');
          final accumulated = StringBuffer();
          MarkdownSplitResult? last;
          for (var i = 0; i < parts.length; i++) {
            accumulated.write(parts[i]);
            final source = accumulated.toString();
            last = splitter.consume(source, append: i > 0);
          }
          final source = accumulated.toString();
          expect(last!.fallback, isFalse, reason: 'partition "$partition"');
          expect(
            _incrementalSignature(last, source),
            _astSignature(_baselineNodes(source)),
            reason: 'partition "$partition" of "$fixture"',
          );
        }
      }
    });

    test('fence candidates accept only the pinned Unicode whitespace grammar', () {
      final separators = <int>[
        0x0009,
        0x000B,
        0x000C,
        0x0085,
        0x00A0,
        0x1680,
        for (var unit = 0x2000; unit <= 0x200A; unit++) unit,
        0x2028,
        0x2029,
        0x202F,
        0x205F,
        0x3000,
      ];
      for (final unit in separators) {
        final separator = String.fromCharCode(unit);
        for (final fence in const <String>['```', '~~~']) {
          for (final source in <String>[
            '$fence\na\n$fence$separator\nb\n\nc',
            '$fence$separator\na\n$fence\nb\n\nc',
          ]) {
            final splitter = MarkdownBlockSplitter();
            final result = splitter.consume(source, append: false);
            final reason = 'U+${unit.toRadixString(16).padLeft(4, '0')} in $source';
            expect(
              _incrementalSignature(result, source),
              _astSignature(_baselineNodes(source)),
              reason: reason,
            );
          }
        }
      }
    });

    test('committed safe blocks never re-promote or churn on append', () {
      final splitter = MarkdownBlockSplitter();
      var result = splitter.consume('First.\n\n# Head\n\n', append: false);
      expect(result.blocks, hasLength(2));
      final firstBlock = result.blocks[0];
      final secondBlock = result.blocks[1];

      result = splitter.consume('First.\n\n# Head\n\nBody text', append: true);
      expect(result.blocks, hasLength(2));
      expect(identical(result.blocks[0], firstBlock), isTrue);
      expect(identical(result.blocks[1], secondBlock), isTrue);

      result = splitter.consume('First.\n\n# Head\n\nBody text\n\n', append: true);
      expect(result.blocks, hasLength(3));
      expect(identical(result.blocks[0], firstBlock), isTrue);
      expect(result.blocks[2].parseSource, 'Body text');
      expect(result.blocks[2].startLine, 4);
    });

    test('unsafe fixtures switch to sticky whole-document fallback with baseline parity', () {
      for (final fixture in unsafeFixtures) {
        final splitter = MarkdownBlockSplitter();
        MarkdownSplitResult result = splitter.consume('', append: false);
        var fallbackSeen = false;
        for (var i = 1; i <= fixture.length; i++) {
          final prefix = fixture.substring(0, i);
          result = splitter.consume(prefix, append: true);
          if (result.fallback) {
            fallbackSeen = true;
          } else if (fallbackSeen) {
            fail('fallback must stay sticky for "$fixture"');
          }
          expect(
            _incrementalSignature(result, prefix),
            _astSignature(_baselineNodes(prefix)),
            reason: 'prefix "$prefix" of "$fixture"',
          );
        }
        expect(fallbackSeen, isTrue, reason: 'fixture "$fixture"');
        expect(result.fallback, isTrue);
        expect(result.blocks, isEmpty);
        expect(result.tailSource, fixture);
        expect(
          _incrementalSignature(result, fixture),
          _astSignature(_baselineNodes(fixture)),
        );
      }
    });

    test('synthetic Arabic headings, lists and fenced block stay incremental at 40-char chunks', () {
      final source = syntheticArabicMarkdown();
      final chunks = syntheticArabicMarkdownChunks(chunkSize: 40);
      expect(chunks.length, greaterThan(1));
      final splitter = MarkdownBlockSplitter();
      final accumulated = StringBuffer();
      MarkdownSplitResult? result;
      for (var index = 0; index < chunks.length; index++) {
        accumulated.write(chunks[index]);
        final prefix = accumulated.toString();
        result = splitter.consume(prefix, append: index > 0);
        expect(
          result.fallback,
          isFalse,
          reason: 'chunk $index fallback=${result.fallbackReason}',
        );
        expect(
          _incrementalSignature(result, prefix),
          _astSignature(_baselineNodes(prefix)),
          reason: 'prefix $index of synthetic Arabic document',
        );
      }
      expect(result!.fallback, isFalse);
      expect(result.blocks.length, greaterThanOrEqualTo(6));
      final rebuilt = StringBuffer();
      for (final block in result.blocks) {
        rebuilt
          ..write(block.source)
          ..write(block.separatorAfter);
      }
      rebuilt.write(result.tailSource);
      expect(rebuilt.toString(), source);
    });

    test('reference and footnote forms force fallback on their first unsafe revision', () {
      final cases = <String, String>{
        'Use [label][id] here.': 'Use [label][id]',
        'Use [label][] here.': 'Use [label][]',
        'Use [label] here.': 'Use [label] ',
        'See [^1].': 'See [^1]',
        'See [x][late].\n\n[late]: https://example.com': '[late]: https://example.com',
      };
      for (final entry in cases.entries) {
        final splitter = MarkdownBlockSplitter();
        var result = splitter.consume('', append: false);
        var fallbackAt = -1;
        for (var i = 1; i <= entry.key.length; i++) {
          result = splitter.consume(entry.key.substring(0, i), append: true);
          if (result.fallback && fallbackAt == -1) {
            fallbackAt = i;
          }
        }
        expect(fallbackAt, greaterThan(0), reason: entry.key);
        expect(
          entry.key.substring(0, fallbackAt).length,
          lessThanOrEqualTo(entry.key.length),
        );
        expect(entry.value, isNotEmpty);
      }
    });

    test('parser configuration fingerprint identifies parser options', () {
      const base = MarkdownParserConfig();
      const changed = MarkdownParserConfig(encodeHtml: true);
      expect(base.fingerprint, isNot(changed.fingerprint));
      expect(base == const MarkdownParserConfig(), isTrue);
      expect(parseMarkdownSource('**bold**'), isNotEmpty);
    });
  });
}
