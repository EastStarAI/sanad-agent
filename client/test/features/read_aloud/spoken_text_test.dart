import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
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

String _sourceAtRanges(String source, SpokenSentence sentence) =>
    sentence.ranges.map((r) => source.substring(r.start, r.end)).join(' ');

String _normalizedCut(String source, SpokenSentence sentence) {
  final cut = _sourceAtRanges(
    source,
    sentence,
  ).replaceAll(RegExp(r'[*`#\[\]()_~|>]'), '').replaceAll(RegExp(r'\s+'), ' ').trim();
  return cut;
}

void main() {
  group('spokenSentencesFromMarkdown', () {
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
      final sentences = spokenSentencesFromMarkdown(source);
      expect(_texts(sentences), [
        'Release notes',
        'Check the documentation for details.',
        'Open now.',
        'Name, Value',
      ]);
      expect(sentences.first.pauseAfter, isTrue);
      expect(sentences[1].pauseAfter, isFalse);
      // The code block and the table body are never read.
      expect(_texts(sentences).join(' '), isNot(contains('secret')));
      expect(_texts(sentences).join(' '), isNot(contains('alpha')));
    });

    test('ranges cut the source into the words of each sentence', () {
      const source =
          '# Release notes 🎉\n'
          'Check the **[documentation](https://example.com/docs)** for details. '
          'Open client/lib/features/read_aloud/domain/spoken_text.dart now.\n';
      final sentences = spokenSentencesFromMarkdown(source);
      expect(sentences, hasLength(3));
      for (final sentence in sentences) {
        expect(sentence.rangesAreExact, isTrue, reason: sentence.text);
      }
      expect(_sourceAtRanges(source, sentences[0]), 'Release notes');
      expect(_normalizedCut(source, sentences[1]), 'Check the documentation for details.');
      expect(_normalizedCut(source, sentences[2]), 'Open now.');
      // Web addresses and the dropped path stay out of every range.
      final everything = sentences.map((s) => _sourceAtRanges(source, s)).join(' ');
      expect(everything, isNot(contains('example.com')));
      expect(everything, isNot(contains('spoken_text.dart')));
    });

    test('Arabic text, Arabic question mark, and Arabic table comma', () {
      final source =
          '# ${_ar(_arabicHeading)}\n'
          '${_ar(_arabicSentence1)} ${_ar(_arabicSentence2)}\n'
          '\n'
          '| ${_ar(_arabicName)} | ${_ar(_arabicValue)} |\n'
          '| --- | --- |\n'
          '| x | 9 |\n';
      final sentences = spokenSentencesFromMarkdown(source);
      expect(_texts(sentences), [
        _ar(_arabicHeading),
        _ar(_arabicSentence1),
        _ar(_arabicSentence2),
        '${_ar(_arabicName)}، ${_ar(_arabicValue)}',
      ]);
      expect(sentences.first.pauseAfter, isTrue);
      for (final sentence in sentences) {
        expect(sentence.rangesAreExact, isTrue, reason: sentence.text);
        expect(
          _sourceAtRanges(source, sentence).replaceAll(RegExp(r'\s+'), ' ').trim(),
          contains(sentence.text.split('،').first.split(',').first.trim()),
        );
      }
    });

    test('mixed Arabic sentence with a file name inside stays one sentence', () {
      final source = '${_ar(_arabicMixedFile)} Next step follows.\n';
      final sentences = spokenSentencesFromMarkdown(source);
      expect(_texts(sentences), [_ar(_arabicMixedFile), 'Next step follows.']);
      expect(_normalizedCut(source, sentences.first), _ar(_arabicMixedFile));
    });

    test('protected dots: decimal, version, time, abbreviation, file name', () {
      const source = 'The value is 3.5 in v2.0.1 at 12:30, e.g. see notes.txt today. Done now!\n';
      final sentences = spokenSentencesFromMarkdown(source);
      expect(_texts(sentences), [
        'The value is 3.5 in v2.0.1 at 12:30, e.g. see notes.txt today.',
        'Done now!',
      ]);
    });

    test('ellipsis and question marks end sentences', () {
      const source = 'Wait... it moved. Really? Yes!\n';
      expect(_texts(spokenSentencesFromMarkdown(source)), ['Wait...', 'it moved.', 'Really?', 'Yes!']);
    });

    test('numbers, percent and currency stay as they are', () {
      const source = 'It rose 12% to \$5.50 today. Plain 42 next.\n';
      expect(_texts(spokenSentencesFromMarkdown(source)), ['It rose 12% to \$5.50 today.', 'Plain 42 next.']);
    });

    test('quotes and list items are read, one sentence each at the block end', () {
      const source = '> quoted words here.\n\n- first item\n- second item!\n';
      expect(_texts(spokenSentencesFromMarkdown(source)), ['quoted words here.', 'first item', 'second item!']);
    });

    test('inline code, bare addresses and formatting marks are dropped cleanly', () {
      const source =
          'Use `x.py` and **bold** now. See https://example.com/x and '
          'www.example.com/y plus [Guide](https://g.example.com) today.\n';
      final sentences = spokenSentencesFromMarkdown(source);
      expect(_texts(sentences), [
        'Use and bold now.',
        'See and plus Guide today.',
      ]);
      for (final text in _texts(sentences)) {
        expect(text, isNot(contains('  ')));
        expect(text, isNot(contains('[]')));
      }
    });

    test('stray empty brackets left by a removal disappear', () {
      const source = 'Empty () brackets and (https://example.com) disappear.\n';
      expect(_texts(spokenSentencesFromMarkdown(source)), ['Empty brackets and disappear.']);
    });

    test('raw HTML blocks and inline tags are not read', () {
      const source = '<div>hidden words</div>\n\nVisible <b>bold</b> words.\n';
      expect(_texts(spokenSentencesFromMarkdown(source)), ['Visible bold words.']);
    });

    test('images and horizontal rules are not read', () {
      const source = 'Before.\n\n---\n\n![alt words](x.png) After image.\n';
      expect(_texts(spokenSentencesFromMarkdown(source)), ['Before.', 'After image.']);
    });

    test('a very long sentence is cut at a comma or a space', () {
      final withCommas = '${List.filled(30, 'alpha beta,').join(' ')} gamma.\n';
      expect(withCommas.length, greaterThan(250));
      final commaSentences = spokenSentencesFromMarkdown(withCommas);
      expect(commaSentences.length, greaterThan(1));
      expect(commaSentences.first.text.endsWith(','), isTrue);
      for (final s in commaSentences) {
        expect(s.text.length, lessThanOrEqualTo(252));
      }
      expect(commaSentences.map((s) => s.text).join(' '), withCommas.trim());

      final noCommas = '${List.filled(80, 'word').join(' ')}.\n';
      final spaceSentences = spokenSentencesFromMarkdown(noCommas);
      expect(spaceSentences.length, greaterThan(1));
      for (final s in spaceSentences) {
        expect(s.text.length, lessThanOrEqualTo(252));
      }
    });

    test('entities decode and keep exact ranges', () {
      const source = 'Fish &amp; chips &lt;3 today.\n';
      final sentences = spokenSentencesFromMarkdown(source);
      expect(_texts(sentences), ['Fish & chips <3 today.']);
      expect(sentences.single.rangesAreExact, isTrue);
      expect(
        sentences.single.ranges.map((r) => source.substring(r.start, r.end)).join(' '),
        contains('&amp;'),
      );
    });

    test('empty reply and reply that is only code or emoji', () {
      expect(spokenSentencesFromMarkdown(''), isEmpty);
      expect(spokenSentencesFromMarkdown('  \n\n'), isEmpty);
      expect(spokenSentencesFromMarkdown('```dart\nfinal x = 1;\n```\n'), isEmpty);
      expect(spokenSentencesFromMarkdown('`only code` 🎉\n'), isEmpty);
      expect(spokenSentencesFromMarkdown('!!! ...\n'), isEmpty);
    });

    test('untrusted input stays fast and never throws', () {
      final big = List.filled(7000, 'Some sentence with details.').join(' ');
      expect(big.length, lessThanOrEqualTo(200000));
      final stopwatch = Stopwatch()..start();
      final sentences = spokenSentencesFromMarkdown(big);
      expect(sentences.length, 7000);
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 10)));

      final deep = "${'> ' * 500}deep text here.\n";
      expect(spokenSentencesFromMarkdown(deep), isNotEmpty);

      final unclosed = '${'**[' * 2000} dangling text\n';
      expect(() => spokenSentencesFromMarkdown(unclosed), returnsNormally);

      final longToken = '${'a' * 5000} word.\n';
      final cut = spokenSentencesFromMarkdown(longToken);
      expect(cut, isNotEmpty);
      expect(cut.first.text.length, lessThanOrEqualTo(252));
    }, timeout: const Timeout(Duration(seconds: 30)));
  });
}
