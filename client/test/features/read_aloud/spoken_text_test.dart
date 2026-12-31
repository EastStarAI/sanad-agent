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

/// The sentence's slice of its block string: skipped ranges still occupy
/// offsets there, so the slice shows what was dropped from speech.
String _sliceOf(List<List<md.Node>> blocks, SpokenSentence sentence) =>
    spokenTextOfBlock(blocks[sentence.blockIndex]).text.substring(sentence.start, sentence.end);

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
      expect(_sliceOf(blocks, sentences.first), startsWith('Release notes'));
      expect(_sliceOf(blocks, sentences[1]), 'Check the documentation for details.');
      expect(_texts(sentences).join(' '), isNot(contains('secret')));
      expect(_texts(sentences).join(' '), isNot(contains('alpha')));
    });

    test('bold and link words stay intact, addresses stay out of speech', () {
      const source =
          'Check the **[documentation](https://example.com/docs)** for details. '
          'Open client/lib/x.dart now.\n';
      final sentences = _sentencesOf(source);
      expect(_texts(sentences), [
        'Check the documentation for details.',
        'Open now.',
      ]);
      final everything = _texts(sentences).join(' ');
      expect(everything, isNot(contains('example.com')));
      expect(everything, isNot(contains('x.dart')));
    });

    test('entity offsets slice the decoded block string', () {
      const source = 'Fish &amp; chips &lt;3 today.\n';
      final blocks = _blocksOf(source);
      final sentences = spokenSentencesFromBlocks(blocks);
      expect(_texts(sentences), ['Fish & chips <3 today.']);
      expect(sentences.single.start, 0);
      expect(sentences.single.end, 22);
      expect(_sliceOf(blocks, sentences.single), 'Fish & chips <3 today.');
    });

    test('sentences span two blocks of the splitter', () {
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
      final blockIndexes = sentences.map((s) => s.blockIndex).toSet();
      expect(blockIndexes.length, greaterThanOrEqualTo(2));
      expect(sentences[1].blockIndex, 1);
      expect(_sliceOf(blocks, sentences[1]), 'First para sentence.');
    });

    test('skipped code is a range inside the sentence slice', () {
      const source = 'Use `x.py` and **bold** now.\n';
      final blocks = _blocksOf(source);
      final sentences = spokenSentencesFromBlocks(blocks);
      expect(_texts(sentences), ['Use and bold now.']);
      expect(_sliceOf(blocks, sentences.single), 'Use x.py and bold now.');
    });

    test('an empty text node moves no offsets', () {
      final block = spokenTextOfBlock([
        md.Element.text('p', 'Column A'),
        md.Text(''),
        md.Element.text('blockquote', 'Last sentence.'),
      ]);
      final sentences = cutBlockText(0, block);
      final last = sentences.lastWhere((s) => s.text == 'Last sentence.');
      expect(block.text.substring(last.start, last.end), 'Last sentence.');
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
      expect(_sliceOf(blocks, sentences.last), contains(_ar(_arabicName)));
      expect(_sliceOf(blocks, sentences.last), contains(_ar(_arabicValue)));
    });

    test('mixed Arabic sentence with a file name inside stays one sentence', () {
      final source = '${_ar(_arabicMixedFile)} Next step follows.\n';
      expect(_texts(_sentencesOf(source)), [_ar(_arabicMixedFile), 'Next step follows.']);
    });

    test('protected dots: decimal, version, time, abbreviation, file name', () {
      const source = 'The value is 3.5 in v2.0.1 at 12:30, e.g. see notes.txt today. Done now!\n';
      expect(_texts(_sentencesOf(source)), [
        'The value is 3.5 in v2.0.1 at 12:30, e.g. see notes.txt today.',
        'Done now!',
      ]);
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
      expect(
        _texts(_sentencesOf('See [Example.de](https://redirect.example.com) today.\n')),
        ['See today.'],
      );
      expect(
        _texts(_sentencesOf('Visit example.co today. File.py and notes.md stay.\n')),
        ['Visit today.', 'File.py and notes.md stay.'],
      );
    });

    test('brackets holding only a removal disappear, intact ones stay', () {
      expect(
        _texts(_sentencesOf('Empty (https://example.com) brackets and (with `x`) disappear.\n')),
        ['Empty brackets and disappear.'],
      );
      expect(_texts(_sentencesOf('Do (not) enable it.\n')), ['Do (not) enable it.']);
    });

    test('removals glue once, formatting joins, underscores and keycaps', () {
      expect(_texts(_sentencesOf('Turn on`code`now and go.\n')), ['Turn on now and go.']);
      expect(_texts(_sentencesOf('Open (with `x`) before continuing.\n')), ['Open before continuing.']);
      expect(_texts(_sentencesOf('un**marked** word.\n')), ['unmarked word.']);
      expect(_texts(_sentencesOf('Use snake_case_names here.\n')), ['Use snake_case_names here.']);
      expect(_texts(_sentencesOf('Press 1️⃣ or 42 now.\n')), ['Press or 42 now.']);
    });

    test('only punctuation outside skipped text ends a sentence', () {
      const source = 'Run `npm test!` now. See https://example.com/?q=test for details. '
          'Read (with `a!`) before continuing. Great emoji 🎉!';
      expect(_texts(_sentencesOf(source)), [
        'Run now.', 'See for details.', 'Read before continuing.', 'Great emoji!',
      ]);
    });

    test('all joins in a mixed Arabic header use the Arabic comma', () {
      final source = '| Account | ${_ar(_arabicName)} | Total |\n| --- | --- | --- |\n| a | b | c |';
      expect(_texts(_sentencesOf(source)), ['Account، ${_ar(_arabicName)}، Total']);
    });

    test('comparisons survive HTML filtering and flag emoji are silent', () {
      expect(_texts(_sentencesOf('If x<3 and y>0, stop. Flag 🇪🇬 shown.')), [
        'If x<3 and y>0, stop.', 'Flag shown.',
      ]);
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

      final commaAtLimit = "${'word ' * 49}1,000 people attended the meeting today.\n";
      final commaSentences = _sentencesOf(commaAtLimit);
      expect(commaSentences.map((s) => s.text).join(' '), commaAtLimit.trim());
      expect(commaSentences[1].text, startsWith('1,000'));

      final spaceGrouped = "${'word ' * 49}1 000 people attended the meeting today.\n";
      final spaceSentences = _sentencesOf(spaceGrouped);
      expect(spaceSentences.map((s) => s.text).join(' '), spaceGrouped.trim());
      expect(spaceSentences[1].text, startsWith('1 000'));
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
      final bracketSentences = spokenSentencesFromBlocks(brackets);
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 1)), reason: 'brackets');
      expect(bracketSentences, isEmpty); // Punctuation alone is never spoken.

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

    test('trailing punctuation run and tag-like runs finish under one second', () {
      final dots = <List<md.Node>>[
        [md.Element.text('p', '${'.' * 199999}a')],
      ];
      var stopwatch = Stopwatch()..start();
      expect(_texts(spokenSentencesFromBlocks(dots)), ['a']);
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 1)), reason: 'dots');

      final tags = <List<md.Node>>[
        [md.Element.text('p', '<b ' * 40000)],
      ];
      stopwatch = Stopwatch()..start();
      final tagSentences = spokenSentencesFromBlocks(tags);
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 1)), reason: 'tags without closer');
      expect(tagSentences.first.text, startsWith('<b'));

      final tagWithCloser = <List<md.Node>>[
        [md.Element.text('p', '${'<b ' * 20000}x>y done.')],
      ];
      stopwatch = Stopwatch()..start();
      expect(_texts(spokenSentencesFromBlocks(tagWithCloser)), ['y done.']);
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 1)), reason: 'tag with closer');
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

    testWidgets('settled streamed reply: offsets address the drawn fallback block', (tester) async {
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
      expect(last.blockIndex, 0);
      final drawnText = spokenTextOfBlock(drawn[0]).text;
      expect(drawnText.substring(last.start, last.end), 'Last sentence.');
    });
  });
}
