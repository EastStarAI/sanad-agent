import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:sanad_client/features/conversations/domain/models/slash_command_entry.dart';
import 'package:sanad_client/features/conversations/presentation/controllers/slash_command_text_controller.dart';
import 'package:sanad_client/features/conversations/presentation/utils/skill_composer_utils.dart';

void main() {
  group('SlashCommandTextController', () {
    test('exports selected slash command tokens back to plain text', () {
      final controller = SlashCommandTextController();
      const originalValue = TextEditingValue(
        text: 'please /tes help',
        selection: TextSelection.collapsed(offset: 12),
      );
      final query = SkillComposerUtils.detectSlashQuery(originalValue)!;

      controller.value = controller.applySlashCommandSelection(
        value: originalValue,
        query: query,
        entry: const SlashCommandEntry(
          sourceId: 'skills',
          command: 'test sanad plugin',
          insertText: 'test sanad plugin',
        ),
      );

      expect(controller.exportPlainText(), 'please test sanad plugin help');
    });

    test('exports selected slash command token metadata for dispatch rewriting', () {
      final controller = SlashCommandTextController();
      const originalValue = TextEditingValue(
        text: 'tell me about /sanad',
        selection: TextSelection.collapsed(offset: 20),
      );
      final query = SkillComposerUtils.detectSlashQuery(originalValue)!;

      controller.value = controller.applySlashCommandSelection(
        value: originalValue,
        query: query,
        entry: const SlashCommandEntry(
          sourceId: 'skills',
          command: 'Sanad Agentic Developer',
          insertText: 'Sanad Agentic Developer',
        ),
      );

      final exported = controller.exportForDispatch();

      expect(exported.plainText, 'tell me about Sanad Agentic Developer ');
      expect(exported.tokens, hasLength(1));
      expect(exported.tokens.single.entry.command, 'Sanad Agentic Developer');
      expect(exported.tokens.single.start, 'tell me about '.length);
    });

    test('removes the whole token when the marker is deleted', () {
      final controller = SlashCommandTextController();
      const originalValue = TextEditingValue(
        text: 'please /review',
        selection: TextSelection.collapsed(offset: 14),
      );
      final query = SkillComposerUtils.detectSlashQuery(originalValue)!;

      controller.value = controller.applySlashCommandSelection(
        value: originalValue,
        query: query,
        entry: const SlashCommandEntry(sourceId: 'skills', command: 'review', insertText: 'review'),
      );

      final markerIndex = controller.text.indexOf(RegExp(r'[\uE000-\uF8FF]'));
      controller.value = TextEditingValue(
        text: controller.text.replaceRange(markerIndex, markerIndex + 1, ''),
        selection: TextSelection.collapsed(offset: markerIndex),
      );

      expect(controller.exportPlainText().trim(), 'please');
    });

    test('inserts file path token and exports as [name](file:///...)', () {
      final controller = SlashCommandTextController();
      controller.value = const TextEditingValue(
        text: 'look at this file: ',
        selection: TextSelection.collapsed(offset: 19),
      );

      controller.insertFileToken('/Users/user/documents/report.pdf');

      expect(controller.text, startsWith('look at this file: '));
      // In the editor text, the file path is NOT visible as plain text; only the marker exists
      expect(controller.text.contains('/Users/user/documents/report.pdf'), isFalse);
      expect(controller.fileTokensByMarker, hasLength(1));

      final exported = controller.exportPlainText();
      expect(exported, 'look at this file: [report.pdf](file:///Users/user/documents/report.pdf) ');
    });

    test('prunes file token when marker is removed from text', () {
      final controller = SlashCommandTextController();
      controller.insertFileToken('/tmp/test.txt');
      expect(controller.fileTokensByMarker, hasLength(1));

      // Remove the marker
      controller.text = '';
      expect(controller.fileTokensByMarker, isEmpty);
      expect(controller.exportPlainText(), '');
    });

    test('setDraftText restores known file links into tokens and preserves non-file text', () {
      final controller = SlashCommandTextController();
      const draft = 'Check [report.pdf](file:///Users/user/report.pdf) and [web](https://example.com) for details';

      controller.setDraftText(draft);

      expect(controller.fileTokensByMarker, hasLength(1));
      // The markdown file link is re-tokenized into a marker
      expect(controller.text.contains('file:///Users/user/report.pdf'), isFalse);
      // The http link remains unchanged
      expect(controller.text.contains('[web](https://example.com)'), isTrue);

      // Exporting reproduces the markdown file link exactly
      expect(controller.exportPlainText(), draft);
    });

    test('setDraftText with empty string clears all tokens', () {
      final controller = SlashCommandTextController();
      controller.insertFileToken('/tmp/one.txt');
      expect(controller.fileTokensByMarker, hasLength(1));

      controller.setDraftText('');
      expect(controller.fileTokensByMarker, isEmpty);
      expect(controller.text, isEmpty);
    });

    test('marker allocation wraps around and reuses freed markers without limit', () {
      final controller = SlashCommandTextController();
      for (int i = 0; i < 20; i++) {
        controller.insertFileToken('/tmp/file_$i.txt');
      }
      expect(controller.fileTokensByMarker, hasLength(20));

      // Clear controller, freeing all markers
      controller.text = '';
      expect(controller.fileTokensByMarker, isEmpty);

      // Inserting again should successfully allocate without throwing StateError
      expect(() => controller.insertFileToken('/tmp/new_file.txt'), returnsNormally);
    });
  });

  group('dictation word fade', () {
    final born = DateTime(2026, 1, 1, 12);

    double alphaAt(Duration elapsed, {int index = 0, int count = 3, bool reduceMotion = false}) {
      return SlashCommandTextController.dictationWordAlpha(
        bornAt: born,
        now: born.add(elapsed),
        index: index,
        count: count,
        reduceMotion: reduceMotion,
      );
    }

    test('rise is 200ms and stagger is 35ms per word', () {
      expect(alphaAt(Duration.zero), 0);
      expect(alphaAt(const Duration(milliseconds: 100)), closeTo(0.5, 1e-9));
      expect(alphaAt(const Duration(milliseconds: 200)), 1);
      // Word 1 has not started at 34ms and starts at 35ms.
      expect(alphaAt(const Duration(milliseconds: 34), index: 1), 0);
      expect(alphaAt(const Duration(milliseconds: 35 + 200), index: 1), 1);
      expect(alphaAt(const Duration(milliseconds: 70 + 200), index: 2), 1);
      expect(SlashCommandTextController.wordFadeRise, const Duration(milliseconds: 200));
      expect(SlashCommandTextController.wordFadeStagger, const Duration(milliseconds: 35));
      expect(SlashCommandTextController.wordFadeMaxTotal, const Duration(milliseconds: 600));
    });

    test('a long final result still finishes within 600ms in total', () {
      const count = 50;
      final lastStart = SlashCommandTextController.wordFadeMaxTotal - SlashCommandTextController.wordFadeRise;
      expect(alphaAt(lastStart, index: count - 1, count: count), closeTo(0, 1e-6));
      expect(alphaAt(lastStart + const Duration(milliseconds: 199), index: count - 1, count: count), lessThan(1));
      expect(alphaAt(SlashCommandTextController.wordFadeMaxTotal, index: count - 1, count: count), 1);
      // Stagger compresses instead of dropping: word 1 still starts at t0.
      expect(alphaAt(Duration.zero, index: 1, count: count), 0);
      expect(alphaAt(const Duration(milliseconds: 100), index: 1, count: count), greaterThan(0));
    });

    test('reduced motion shows every word at once', () {
      expect(alphaAt(Duration.zero, index: 2, reduceMotion: true), 1);
    });

    Future<BuildContext> pumpContext(WidgetTester tester) async {
      late BuildContext captured;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              captured = context;
              return const SizedBox();
            },
          ),
        ),
      );
      return captured;
    }

    // Flattens a span tree to (text, color) leaves; WidgetSpans report as null text.
    List<(String?, Color?)> leaves(InlineSpan span) {
      final out = <(String?, Color?)>[];
      void walk(InlineSpan s) {
        if (s is TextSpan) {
          if (s.text != null) out.add((s.text, s.style?.color));
          s.children?.forEach(walk);
        } else if (s is WidgetSpan) {
          out.add((null, null));
        }
      }

      walk(span);
      return out;
    }

    testWidgets('changed suffix words rise one by one; the prefix stays solid', (tester) async {
      final context = await pumpContext(tester);
      final controller = SlashCommandTextController();
      addTearDown(controller.dispose);
      const base = Color(0xFF112233);
      const style = TextStyle(color: base);
      controller.value = const TextEditingValue(
        text: 'keep one two three',
        selection: TextSelection.collapsed(offset: 18),
      );
      controller.noteDictationWordFade(
        start: 5,
        end: 'keep one two three'.length,
        bornAt: DateTime.now(),
      );

      final flat = leaves(controller.buildTextSpan(context: context, style: style, withComposing: false));
      expect(flat.map((e) => e.$1).join(), 'keep one two three');
      final words = flat.where((e) => e.$1 != null && e.$1!.trim().isNotEmpty).toList();
      expect(words.map((e) => e.$1!.trim()), ['keep', 'one', 'two', 'three']);
      expect(words[0].$2, base, reason: 'unchanged prefix keeps the base colour');
      for (final word in words.skip(1)) {
        expect(word.$2, isNotNull);
        expect(word.$2!.a, lessThan(0.01), reason: 'dictated words are born invisible and rise');
      }
    });

    testWidgets('no word is split inside itself (Arabic shaping stays intact)', (tester) async {
      final context = await pumpContext(tester);
      final controller = SlashCommandTextController();
      addTearDown(controller.dispose);
      const text = 'أهلًا بالعالَم 123 اليوم';
      controller.value = const TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      controller.noteDictationWordFade(
        start: 'أهلًا '.length,
        end: text.length,
        bornAt: DateTime.now(),
      );

      const style = TextStyle(color: Colors.white, fontSize: 16);
      final span = controller.buildTextSpan(context: context, style: style, withComposing: false);
      final flat = leaves(span);
      expect(flat.map((e) => e.$1).join(), text);
      final wordTexts = flat.map((e) => e.$1!.trim()).where((word) => word.isNotEmpty);
      expect(wordTexts, ['أهلًا', 'بالعالَم', '123', 'اليوم']);
      expect(flat.last.$2!.a, lessThan(1));

      final plain = TextPainter(text: const TextSpan(text: text, style: style), textDirection: TextDirection.rtl)
        ..layout();
      final faded = TextPainter(text: span, textDirection: TextDirection.rtl)..layout();
      addTearDown(plain.dispose);
      addTearDown(faded.dispose);
      for (final word in RegExp(r'\S+').allMatches(text)) {
        final selection = TextSelection(baseOffset: word.start, extentOffset: word.end);
        expect(faded.getBoxesForSelection(selection), plain.getBoxesForSelection(selection));
      }
      for (var i = 0; i <= text.length; i++) {
        final position = TextPosition(offset: i);
        expect(faded.getOffsetForCaret(position, Rect.zero), plain.getOffsetForCaret(position, Rect.zero));
      }
      expect(controller.selection.extentOffset, text.length);
    });

    testWidgets('reduced motion renders one plain span with no fading words', (tester) async {
      final context = await pumpContext(tester);
      final controller = SlashCommandTextController();
      addTearDown(controller.dispose);
      controller.value = const TextEditingValue(
        text: 'one two three',
        selection: TextSelection.collapsed(offset: 13),
      );
      controller.noteDictationWordFade(
        start: 0,
        end: 13,
        bornAt: DateTime.now(),
        reduceMotion: true,
      );
      expect(controller.isDictationWordFadeActive, isFalse);

      final flat = leaves(
        controller.buildTextSpan(
          context: context,
          style: const TextStyle(color: Colors.white),
          withComposing: false,
        ),
      );
      expect(flat, hasLength(1));
      expect(flat.single.$1, 'one two three');
    });

    testWidgets('file and slash tokens survive alongside fading dictated words', (tester) async {
      final context = await pumpContext(tester);
      final controller = SlashCommandTextController();
      addTearDown(controller.dispose);
      const queryValue = TextEditingValue(text: 'please /tes help', selection: TextSelection.collapsed(offset: 12));
      controller.value = controller.applySlashCommandSelection(
        value: queryValue,
        query: SkillComposerUtils.detectSlashQuery(queryValue)!,
        entry: const SlashCommandEntry(sourceId: 'skills', command: 'test', insertText: 'test'),
      );
      controller.insertFileToken('/tmp/report.pdf', fileName: 'report.pdf');
      final start = controller.text.length;
      controller.value = TextEditingValue(
        text: '${controller.text} spoken words here',
        selection: TextSelection.collapsed(offset: start + ' spoken words here'.length),
      );
      controller.noteDictationWordFade(start: start, end: controller.text.length, bornAt: DateTime.now());

      final span = controller.buildTextSpan(
        context: context,
        style: const TextStyle(color: Colors.white),
        withComposing: false,
      );
      expect(span.children!.whereType<WidgetSpan>(), hasLength(2));
      expect(controller.exportPlainText(), contains('test'));
      expect(controller.exportPlainText(), contains('[report.pdf](file:///tmp/report.pdf)'));
      final flat = leaves(span);
      expect(
        flat.map((e) => e.$1).whereType<String>().join(),
        controller.text.replaceAll(RegExp(r'[\uE000-\uF8FF]'), ''),
      );
      expect(
        flat.where((e) => e.$1 == 'spoken').single.$2!.a,
        lessThan(0.01),
        reason: 'neighbouring dictated words still fade',
      );
    });

    testWidgets('a live IME composition is never split by the fade', (tester) async {
      final context = await pumpContext(tester);
      final controller = SlashCommandTextController();
      addTearDown(controller.dispose);
      controller.value = const TextEditingValue(
        text: 'one two',
        selection: TextSelection.collapsed(offset: 7),
        composing: TextRange(start: 0, end: 7),
      );
      controller.noteDictationWordFade(start: 0, end: 7, bornAt: DateTime.now());

      final flat = leaves(
        controller.buildTextSpan(
          context: context,
          style: const TextStyle(color: Colors.white),
          withComposing: false,
        ),
      );
      expect(flat, hasLength(1));
      expect(flat.single.$1, 'one two');
    });

    test('refreshing the fade notifies without touching value, selection or composing', () {
      final controller = SlashCommandTextController();
      addTearDown(controller.dispose);
      controller.value = const TextEditingValue(
        text: 'one two three',
        selection: TextSelection.collapsed(offset: 8),
        composing: TextRange(start: 4, end: 7),
      );
      controller.noteDictationWordFade(start: 0, end: 13, bornAt: DateTime.now());
      final before = controller.value;
      var notifications = 0;
      controller.addListener(() => notifications++);

      expect(controller.refreshDictationWordFade(), isTrue);
      expect(notifications, 1);
      expect(controller.value, before);
      expect(controller.value.selection, before.selection);
      expect(controller.value.composing, before.composing);
    });

    test('an expired fade refreshes one final time, then stops', () {
      final controller = SlashCommandTextController();
      addTearDown(controller.dispose);
      controller.value = const TextEditingValue(
        text: 'one two',
        selection: TextSelection.collapsed(offset: 7),
      );
      controller.noteDictationWordFade(
        start: 0,
        end: 7,
        bornAt: DateTime.now().subtract(const Duration(milliseconds: 601)),
      );
      expect(controller.isDictationWordFadeActive, isFalse);
      var notifications = 0;
      controller.addListener(() => notifications++);

      expect(controller.refreshDictationWordFade(), isFalse);
      expect(notifications, 1, reason: 'one last paint at full opacity');
      expect(controller.refreshDictationWordFade(), isFalse);
      expect(notifications, 1, reason: 'nothing left to repaint');
    });

    test('a user edit inside the fading range clears the fade', () {
      final controller = SlashCommandTextController();
      addTearDown(controller.dispose);
      controller.value = const TextEditingValue(
        text: 'one two three',
        selection: TextSelection.collapsed(offset: 13),
      );
      controller.noteDictationWordFade(start: 0, end: 13, bornAt: DateTime.now());
      expect(controller.isDictationWordFadeActive, isTrue);

      controller.value = const TextEditingValue(
        text: 'one TWO three',
        selection: TextSelection.collapsed(offset: 7),
      );
      expect(controller.isDictationWordFadeActive, isFalse);
    });
  });
}
