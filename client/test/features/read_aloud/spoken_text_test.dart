import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:markdown/markdown.dart' as md;
import 'package:sanad_client/features/conversations/domain/markdown_block_splitter.dart';
import 'package:sanad_client/features/conversations/domain/models/stream_text_accumulator.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/incremental_markdown_body.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_probe.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_scope.dart';
import 'package:sanad_client/features/read_aloud/domain/spoken_text.dart';

/// Arabic fixtures are base64-encoded, following
/// `test/support/synthetic_arabic_markdown.dart`, so no Arabic literal is
/// authored directly in test source.
String _ar(String encoded) => utf8.decode(base64.decode(encoded));

const _arabicHeading = '2KfZhNmG2KrZitis2Kkg2KfZhNmG2YfYp9im2YrYqQ==';
const _arabicSentence1 = '2YjYtdmE2Kog2KfZhNix2LPYp9mE2Kkg2KfZhNis2K/Zitiv2Kkg2KfZhNmK2YjZhS4=';
const _arabicSentence2 = '2YfZhCDZgtix2KPYqiDYp9mE2KrZgtix2YrYsSDYqNi52K/Ynw==';
const _arabicMixedFile = '2KfZgdiq2K0g2YXZhNmBINin2YTYqtmC2LHZitixIG5vdGVzLnR4dCDYq9mFINiq2KfYqNi5INin2YTYudmF2YQu';
const _arabicName = '2KfZhNin2LPZhQ==';
const _arabicValue = '2KfZhNmC2YrZhdip';

List<String> _texts(List<SpokenSentence> sentences) => sentences.map((s) => s.text).toList();

/// Blocks a caller would hand over for non-widget cases: the test-side
/// fresh splitter partition. Widget cases use the renderer's own
/// `drawnBlockAsts` instead.
List<List<md.Node>> _blocksOf(String markdown) {
  final split = MarkdownBlockSplitter().consume(markdown, append: false);
  final sources = <String>[
    for (final block in split.blocks) block.parseSource,
    if (split.tailSource.isNotEmpty) split.tailParseSource,
  ];
  return <List<md.Node>>[
    for (final source in sources) parseMarkdownSource(source),
  ];
}

List<SpokenSentence> _sentencesOf(String markdown) => spokenSentencesFromBlocks(_blocksOf(markdown));

List<String> _textNodesOf(List<md.Node> ast) {
  final texts = <String>[];
  final pending = <md.Node>[...ast.reversed];
  while (pending.isNotEmpty) {
    final node = pending.removeLast();
    if (node is md.Text) {
      texts.add(node.text);
    } else if (node is md.Element) {
      final children = node.children ?? const <md.Node>[];
      for (var i = children.length - 1; i >= 0; i--) {
        pending.add(children[i]);
      }
    }
  }
  return texts;
}

List<String> _pieceSlices(List<List<md.Node>> blocks, SpokenSentence sentence) {
  final nodes = blocks.map(_textNodesOf).toList();
  return <String>[
    for (final piece in sentence.pieces) nodes[piece.blockIndex][piece.textNodeIndex].substring(piece.start, piece.end),
  ];
}

/// The words of a sentence read back from the parsed tree through its
/// pieces, whitespace-collapsed for comparison with the spoken text.
String _wordsOf(List<List<md.Node>> blocks, SpokenSentence sentence) {
  return _pieceSlices(blocks, sentence).join('').replaceAll(RegExp(r'\s+'), ' ').trim();
}

void main() {
  group('spokenSentencesFromBlocks', () {
    test('picture example: heading, emoji, link address, code block, table, path', () {
      const source =
          '# Release notes 🎉\n'
          'Check the [documentation](https://example.com/docs/v2.0) for details. '
          'Open client/lib/features/read_aloud/domain/spoken_text.dart now.\n'
          '\n'
          '```dart\n'
          'final secret = 42;\n'
          '```\n'
          '\n'
          '| Name | Value |\n'
          '| --- | --- |\n'
          '| alpha | 1 |\n';
      final blocks = _blocksOf(source);
      final sentences = spokenSentencesFromBlocks(blocks);
      expect(_texts(sentences), [
        'Release notes',
        'Check the documentation for details.',
        'Open now.',
        'Name, Value',
      ]);
      expect(sentences.first.pauseAfter, isTrue);
      expect(sentences[1].pauseAfter, isFalse);
      expect(sentences.first.pieces, [
        (blockIndex: 0, textNodeIndex: 0, start: 0, end: 13),
      ]);
      for (final sentence in sentences.take(3)) {
        expect(_wordsOf(blocks, sentence), sentence.text);
      }
      expect(_pieceSlices(blocks, sentences.last), ['Name', 'Value']);
      expect(_texts(sentences).join(' '), isNot(contains('secret')));
      expect(_texts(sentences).join(' '), isNot(contains('alpha')));
    });

    test('pieces over bold and a link give the words of the sentence', () {
      const source =
          'Check the **[documentation](https://example.com/docs)** for details. '
          'Open client/lib/x.dart now.\n';
      final blocks = _blocksOf(source);
      final sentences = spokenSentencesFromBlocks(blocks);
      expect(_texts(sentences), [
        'Check the documentation for details.',
        'Open now.',
      ]);
      for (final sentence in sentences) {
        expect(_wordsOf(blocks, sentence), sentence.text);
      }
      final everything = sentences.expand((s) => _pieceSlices(blocks, s)).join(' ');
      expect(everything, isNot(contains('example.com')));
      expect(everything, isNot(contains('x.dart')));
    });

    test('pieces over an entity give the decoded spoken words', () {
      const source = 'Fish &amp; chips &lt;3 today.\n';
      final blocks = _blocksOf(source);
      final sentences = spokenSentencesFromBlocks(blocks);
      expect(_texts(sentences), ['Fish & chips <3 today.']);
      expect(_pieceSlices(blocks, sentences.single), ['Fish & chips <3 today.']);
      expect(sentences.single.pieces, [
        (blockIndex: 0, textNodeIndex: 0, start: 0, end: 22),
      ]);
    });

    test('pieces span two blocks of the splitter', () {
      const source =
          '# Head words\n'
          '\n'
          'First para sentence. Second one here.\n'
          '\n'
          '- item one\n'
          '- item two\n';
      final blocks = _blocksOf(source);
      final sentences = spokenSentencesFromBlocks(blocks);
      expect(_texts(sentences), [
        'Head words',
        'First para sentence.',
        'Second one here.',
        'item one',
        'item two',
      ]);
      final blockIndexes = sentences.expand((s) => s.pieces).map((p) => p.blockIndex).toSet();
      expect(blockIndexes.length, greaterThanOrEqualTo(2));
      for (final sentence in sentences) {
        expect(_wordsOf(blocks, sentence), sentence.text);
      }
      expect(sentences[1].pieces.first.blockIndex, 1);
    });

    test('skipped inline code still counts as a text node', () {
      const source = 'Use `x.py` and **bold** now.\n';
      final blocks = _blocksOf(source);
      final sentences = spokenSentencesFromBlocks(blocks);
      expect(_texts(sentences), ['Use and bold now.']);
      // Text nodes: "Use ", `x.py` code, " and ", "bold", " now.".
      expect(sentences.single.pieces.map((p) => p.textNodeIndex), containsAll(<int>[0, 2, 3, 4]));
      expect(_wordsOf(blocks, sentences.single), 'Use and bold now.');
    });

    test('Arabic text, Arabic question mark, and Arabic table comma', () {
      final source =
          '# ${_ar(_arabicHeading)}\n'
          '${_ar(_arabicSentence1)} ${_ar(_arabicSentence2)}\n'
          '\n'
          '| ${_ar(_arabicName)} | ${_ar(_arabicValue)} |\n'
          '| --- | --- |\n'
          '| x | 9 |\n';
      final blocks = _blocksOf(source);
      final sentences = spokenSentencesFromBlocks(blocks);
      expect(_texts(sentences), [
        _ar(_arabicHeading),
        _ar(_arabicSentence1),
        _ar(_arabicSentence2),
        '${_ar(_arabicName)}، ${_ar(_arabicValue)}',
      ]);
      expect(sentences.first.pauseAfter, isTrue);
      for (final sentence in sentences.take(3)) {
        expect(_wordsOf(blocks, sentence), sentence.text);
      }
      expect(_pieceSlices(blocks, sentences.last), [_ar(_arabicName), _ar(_arabicValue)]);
    });

    test('mixed Arabic sentence with a file name inside stays one sentence', () {
      final source = '${_ar(_arabicMixedFile)} Next step follows.\n';
      final blocks = _blocksOf(source);
      final sentences = spokenSentencesFromBlocks(blocks);
      expect(_texts(sentences), [_ar(_arabicMixedFile), 'Next step follows.']);
      expect(_wordsOf(blocks, sentences.first), _ar(_arabicMixedFile));
    });

    test('protected dots: decimal, version, time, abbreviation, file name', () {
      const source = 'The value is 3.5 in v2.0.1 at 12:30, e.g. see notes.txt today. Done now!\n';
      final blocks = _blocksOf(source);
      final sentences = spokenSentencesFromBlocks(blocks);
      expect(_texts(sentences), [
        'The value is 3.5 in v2.0.1 at 12:30, e.g. see notes.txt today.',
        'Done now!',
      ]);
      for (final sentence in sentences) {
        expect(_wordsOf(blocks, sentence), sentence.text);
      }
    });

    test('ellipsis and question marks end sentences', () {
      const source = 'Wait... it moved. Really? Yes!\n';
      expect(_texts(_sentencesOf(source)), ['Wait...', 'it moved.', 'Really?', 'Yes!']);
    });

    test('numbers, percent and currency stay as they are', () {
      const source = 'It rose 12% to \$5.50 today. Plain 42 next.\n';
      expect(_texts(_sentencesOf(source)), ['It rose 12% to \$5.50 today.', 'Plain 42 next.']);
    });

    test('quotes and list items are read, one sentence each at the block end', () {
      const source = '> quoted words here.\n\n- first item\n- second item!\n';
      expect(_texts(_sentencesOf(source)), ['quoted words here.', 'first item', 'second item!']);
    });

    test('inline code, bare addresses and formatting marks are dropped cleanly', () {
      const source =
          'Use `x.py` and **bold** now. See https://example.com/x and '
          'www.example.com/y plus [Guide](https://g.example.com) today.\n';
      final sentences = _sentencesOf(source);
      expect(_texts(sentences), [
        'Use and bold now.',
        'See and plus Guide today.',
      ]);
      for (final text in _texts(sentences)) {
        expect(text, isNot(contains('  ')));
        expect(text, isNot(contains('[]')));
      }
    });

    test('links are judged by their visible label alone', () {
      expect(
        _texts(
          _sentencesOf(
            'Use [https://docs.example.com](https://docs.example.com) or [Setup](#setup), '
            'then [Help](Help).\n',
          ),
        ),
        ['Use or Setup, then Help.'],
      );
      expect(
        _texts(_sentencesOf('See [docs.example.org](https://redirect.example.org) today.\n')),
        ['See today.'],
      );
      expect(
        _texts(_sentencesOf('The build/cache folder and/or 24/7 support, 3/4 done, by 12/31/2024 ok.\n')),
        ['The folder and/or 24/7 support, 3/4 done, by 12/31/2024 ok.'],
      );
      expect(
        _texts(_sentencesOf('[build/cache](https://example.com) folder.\n')),
        ['folder.'],
      );
    });

    test('stray empty brackets left by a removal disappear', () {
      const source = 'Empty () brackets and (https://example.com) disappear.\n';
      expect(_texts(_sentencesOf(source)), ['Empty brackets and disappear.']);
    });

    test('removal glue, short bracket remains and keycaps', () {
      expect(_texts(_sentencesOf('Turn on`code`now and go.\n')), ['Turn on now and go.']);
      expect(_texts(_sentencesOf('Open (with `x`) before continuing.\n')), ['Open before continuing.']);
      expect(_texts(_sentencesOf('Press 1️⃣ or 42 now.\n')), ['Press or 42 now.']);
    });

    test('raw HTML blocks and inline tags are not read', () {
      const source = '<div>hidden words</div>\n\nVisible <b>bold</b> words.\n';
      expect(_texts(_sentencesOf(source)), ['Visible bold words.']);
    });

    test('images and horizontal rules are not read', () {
      const source = 'Before.\n\n---\n\n![alt words](x.png) After image.\n';
      expect(_texts(_sentencesOf(source)), ['Before.', 'After image.']);
    });

    test('a very long sentence is cut at a comma or a space', () {
      final withCommas = '${List.filled(30, 'alpha beta,').join(' ')} gamma.\n';
      expect(withCommas.length, greaterThan(250));
      final commaSentences = _sentencesOf(withCommas);
      expect(commaSentences.length, greaterThan(1));
      expect(commaSentences.first.text.endsWith(','), isTrue);
      for (final s in commaSentences) {
        expect(s.text.length, lessThanOrEqualTo(252));
      }
      expect(commaSentences.map((s) => s.text).join(' '), withCommas.trim());

      final noCommas = '${List.filled(80, 'word').join(' ')}.\n';
      final spaceSentences = _sentencesOf(noCommas);
      expect(spaceSentences.length, greaterThan(1));
      for (final s in spaceSentences) {
        expect(s.text.length, lessThanOrEqualTo(252));
      }
    });

    test('long cut never splits a time or a grouped number', () {
      final timed = "${'word ' * 49}12:30 is the appointment time today.\n";
      final timedSentences = _sentencesOf(timed);
      expect(timedSentences.length, greaterThan(1));
      expect(timedSentences.map((s) => s.text).join(' '), timed.trim());
      expect(timedSentences[1].text, startsWith('12:30'));

      final grouped = "${'word ' * 48}1,000 people attended the meeting today.\n";
      final groupedSentences = _sentencesOf(grouped);
      expect(groupedSentences.map((s) => s.text).join(' '), grouped.trim());
      expect(groupedSentences.first.text, endsWith('1,000'));
    });

    test('empty reply and reply that is only code or emoji', () {
      expect(spokenSentencesFromBlocks(const <List<md.Node>>[]), isEmpty);
      expect(_sentencesOf(''), isEmpty);
      expect(_sentencesOf('  \n\n'), isEmpty);
      expect(_sentencesOf('```dart\nfinal x = 1;\n```\n'), isEmpty);
      expect(_sentencesOf('`only code` 🎉\n'), isEmpty);
      expect(_sentencesOf('!!! ...\n'), isEmpty);
    });

    test('pathological already-parsed trees finish under one second', () {
      final brackets = <List<md.Node>>[
        [md.Element.text('p', '() ' * 66666)],
      ];
      var stopwatch = Stopwatch()..start();
      expect(spokenSentencesFromBlocks(brackets), isEmpty);
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 1)), reason: 'brackets');

      final token = <List<md.Node>>[
        [md.Element.text('p', 'a' * 200000)],
      ];
      stopwatch = Stopwatch()..start();
      final tokenSentences = spokenSentencesFromBlocks(token);
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 1)), reason: 'single token');
      expect(tokenSentences.length, 800);
      for (final s in tokenSentences) {
        expect(s.text.length, lessThanOrEqualTo(252));
      }

      final spaces = <List<md.Node>>[
        [md.Element.text('p', 'a${' ' * 199996} b.')],
      ];
      stopwatch = Stopwatch()..start();
      expect(_texts(spokenSentencesFromBlocks(spaces)), ['a b.']);
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 1)), reason: 'spaces');
    });

    test('untrusted input stays fast and never throws', () {
      final big = List.filled(20000, 'Some sentence with details.').join(' ');
      final stopwatch = Stopwatch()..start();
      final sentences = _sentencesOf(big);
      expect(sentences.length, 20000);
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 10)));

      final deep = "${'> ' * 500}deep text here.\n";
      expect(_sentencesOf(deep), isNotEmpty);

      final unclosed = '${'**[' * 2000} dangling text\n';
      expect(() => _sentencesOf(unclosed), returnsNormally);

      final longToken = '${'a' * 5000} word.\n';
      final cut = _sentencesOf(longToken);
      expect(cut, isNotEmpty);
      expect(cut.first.text.length, lessThanOrEqualTo(252));
    }, timeout: const Timeout(Duration(seconds: 30)));

    testWidgets('settled streamed reply: pieces address the drawn fallback block', (tester) async {
      final key = GlobalKey<MarkdownBlockBodyState>();
      final probe = MarkdownRenderProbe();
      final accumulator = StreamTextAccumulator();

      Widget host({required bool isFinal}) => MaterialApp(
        themeAnimationDuration: Duration.zero,
        home: Directionality(
          textDirection: TextDirection.ltr,
          child: MarkdownRenderScope(
            scopeKey: 'spoken-settled-scope',
            probe: probe,
            child: Scaffold(
              body: MarkdownBlockBody(
                key: key,
                data: '',
                textView: accumulator.view,
                isFinal: isFinal,
              ),
            ),
          ),
        ),
      );

      accumulator.append('First sentence.\n\nUse `[ [');
      await tester.pumpWidget(host(isFinal: false));
      accumulator.append('`');
      await tester.pumpWidget(host(isFinal: false));
      accumulator.append(' then continue.\n\nLast sentence.');
      await tester.pumpWidget(host(isFinal: false));
      await tester.pumpWidget(host(isFinal: true));
      await tester.pump();

      final drawn = key.currentState!.drawnBlockAsts;
      final sentences = spokenSentencesFromBlocks(drawn);
      expect(_texts(sentences), contains('Last sentence.'));
      final last = sentences.lastWhere((s) => s.text == 'Last sentence.');
      expect(last.pieces.first.blockIndex, 0);
    });
  });
}
