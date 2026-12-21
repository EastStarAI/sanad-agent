import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/app_markdown_renderer.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_style_helper.dart';
import 'package:sanad_client/shared/widgets/copy_button.dart';
import 'package:sanad_client/utils/toast_utils.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

void main() {
  const codeColor = Colors.green;

  Widget host(String code, {String? language}) {
    return MaterialApp(
             localizationsDelegates: AppLocalizations.localizationsDelegates,
             supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SizedBox(
          width: 240,
          height: 120,
          child: AppCodeBlock(
            codeText: code,
            codeColor: codeColor,
            language: language,
          ),
        ),
      ),
    );
  }

  testWidgets('programming code starts at the left edge', (tester) async {
    const code = 'const veryLongVariableName = calculateSomethingUsefulForTheUser();';
    await tester.pumpWidget(host(code, language: 'javascript'));

    final position = tester.state<ScrollableState>(find.byType(Scrollable)).position;
    expect(position.axisDirection, AxisDirection.right);
    expect(position.pixels, position.minScrollExtent);
    expect(tester.widget<Text>(find.text(code)).textDirection, TextDirection.ltr);
  });

  testWidgets('untyped Code starts at the left edge even with Arabic content', (tester) async {
    const code = 'اطبع هذا النص ثم استخدم هذا السطر الطويل جدًا';
    await tester.pumpWidget(host(code));

    final position = tester.state<ScrollableState>(find.byType(Scrollable)).position;
    expect(position.axisDirection, AxisDirection.right);
    expect(tester.widget<Text>(find.text(code)).textDirection, TextDirection.ltr);
  });

  testWidgets('Arabic text starts at the right edge', (tester) async {
    const code = 'هذا نص عربي طويل جدًا لاختبار اتجاه التمرير الأفقي من الحافة اليمنى';
    await tester.pumpWidget(host(code, language: 'text'));

    final position = tester.state<ScrollableState>(find.byType(Scrollable)).position;
    expect(position.axisDirection, AxisDirection.left);
    expect(position.pixels, position.minScrollExtent);
    expect(tester.widget<Text>(find.text(code)).textDirection, TextDirection.rtl);
  });

  testWidgets('English text starts at the left edge', (tester) async {
    const code = 'This is a very long English text block used to verify the horizontal scroll origin.';
    await tester.pumpWidget(host(code, language: 'text'));

    final position = tester.state<ScrollableState>(find.byType(Scrollable)).position;
    expect(position.axisDirection, AxisDirection.right);
    expect(position.pixels, position.minScrollExtent);
    expect(tester.widget<Text>(find.text(code)).textDirection, TextDirection.ltr);
  });

  testWidgets('compact header keeps language left and copy right without stretching', (tester) async {
    const code = 'print(1);';
    await tester.binding.setSurfaceSize(const Size(800, 300));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(host(code, language: 'dart'));

    final blockRect = tester.getRect(find.byType(AppCodeBlock));
    final languageRect = tester.getRect(find.text('dart'));
    final copyRect = tester.getRect(find.byType(CopyButton));

    expect(blockRect.width, lessThan(400));
    expect(languageRect.left, lessThan(copyRect.left));
    // The one-pixel block border wraps the 12px/8px header insets.
    expect(languageRect.left, closeTo(blockRect.left + 13, 0.1));
    expect(copyRect.right, closeTo(blockRect.right - 9, 0.1));
  });

  testWidgets('inline code merges into one paragraph and flows with surrounding text', (tester) async {
    const data =
        'This is a resume of the cancelled `live-gmail-retry` session. Keep the same goal and boundaries from\n'
        'the original brief (`/path/to/briefs/live-gmail-retry.md`). Check what you\n'
        'already did and continue.';
    await tester.binding.setSurfaceSize(const Size(720, 400));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: AppMarkdownRenderer(data: data, isFinal: true),
        ),
      ),
    );

    final paragraphs = tester.widgetList<Wrap>(find.byType(Wrap));
    expect(paragraphs, hasLength(1));
    expect(paragraphs.single.children, hasLength(1));
    expect(
      find.text(
        'This is a resume of the cancelled \uFFFC session. Keep the same goal and boundaries from '
        'the original brief (\uFFFC). Check what you already did and continue.',
        findRichText: true,
      ),
      findsOneWidget,
    );
    expect(find.text('live-gmail-retry'), findsOneWidget);
    expect(find.text('/path/to/briefs/live-gmail-retry.md'), findsOneWidget);
  });

  testWidgets('RTL markdown keeps inline code in bidi order without WidgetSpan placeholders', (tester) async {
    const data =
        '- **`#557 — «تخفيف تسجيل تدفّق thought/reasoning المتناوب في سجل العميل»`**: **مدموج** في `main` '
        '(squash `09c25b41`)، الفرع البعيد حُذف تلقائيًا، ومساحة العمل نُظّفت.';
    await tester.binding.setSurfaceSize(const Size(1600, 400));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Directionality(
            textDirection: TextDirection.rtl,
            child: const AppMarkdownRenderer(data: data, isFinal: true),
          ),
        ),
      ),
    );

    final paragraphs = tester.widgetList<Wrap>(find.byType(Wrap));
    expect(paragraphs, hasLength(1));
    expect(paragraphs.single.children, hasLength(1));

    final richFinder = find.byWidgetPredicate(
      (widget) => widget is RichText && widget.text.toPlainText().contains('مدموج'),
    );
    expect(richFinder, findsOneWidget);
    final paragraph = tester.renderObject<RenderParagraph>(richFinder);
    final plain = paragraph.text.toPlainText();

    expect(plain, isNot(contains('\uFFFC')));
    expect(plain, isNot(contains('**')));
    expect(plain, contains('main'));
    expect(plain, contains('09c25b41'));

    double tokenLeft(String token) {
      final start = plain.indexOf(token);
      expect(start, greaterThanOrEqualTo(0), reason: 'missing "$token" in "$plain"');
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: start, extentOffset: start + token.length),
      );
      expect(boxes, isNotEmpty);
      return boxes.first.left;
    }

    // Reading order is right-to-left: the title code span and Arabic fragments
    // keep their logical order around the inline code spans.
    expect(tokenLeft('#557'), greaterThan(tokenLeft('مدموج')));
    expect(tokenLeft('مدموج'), greaterThan(tokenLeft('main')));
    expect(tokenLeft('main'), greaterThan(tokenLeft('09c25b41')));
    expect(tokenLeft('09c25b41'), greaterThan(tokenLeft('الفرع')));

    // Arabic-direction inline code follows the paragraph's RTL order instead
    // of being LTR-isolated, which would reverse the Arabic title phrase.
    expect(tokenLeft('#557'), greaterThan(tokenLeft('تخفيف')));
    expect(tokenLeft('تخفيف'), greaterThan(tokenLeft('تدفّق')));
    expect(tokenLeft('تدفّق'), greaterThan(tokenLeft('thought/reasoning')));
    expect(tokenLeft('المتناوب'), greaterThan(tokenLeft('العميل')));
  });

  testWidgets('long inline code paths stay single-line and do not overlap following text', (tester) async {
    const data =
        'Role: Study agent (READ-ONLY) for `EastStarAI/sanad-agent`. Worktree '
        '`/Volumes/Storage/development/projects/desktop-agent/sanad-agent/.agent/worktrees/study-merge-queue` '
        '(detached origin/main). Out-dir '
        '`/Users/ahmedattia/.sanad-delegate/runs/live-tooling/batch-20261215-p1/study-merge-queue`. '
        'STUDY ONLY: no edits, commits, PRs, comments, ruleset/setting/variable changes, no workflow dispatch. '
        'Read with `gh api` / `gh pr` / `gh run` only.';
    await tester.binding.setSurfaceSize(const Size(720, 412));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Directionality(
            textDirection: TextDirection.ltr,
            child: SizedBox(
              width: 690,
              child: Padding(
                padding: EdgeInsets.all(8),
                child: AppMarkdownRenderer(data: data, isFinal: true),
              ),
            ),
          ),
        ),
      ),
    );

    const firstPath =
        '/Volumes/Storage/development/projects/desktop-agent/sanad-agent/.agent/worktrees/study-merge-queue';
    const secondPath =
        '/Users/ahmedattia/.sanad-delegate/runs/live-tooling/batch-20261215-p1/study-merge-queue';
    final richFinder = find.byWidgetPredicate(
      (widget) => widget is RichText && widget.text.toPlainText().contains('detached origin/main'),
    );
    expect(richFinder, findsOneWidget);
    final paragraph = tester.renderObject<RenderParagraph>(richFinder);
    final plain = paragraph.text.toPlainText();
    expect(find.text('EastStarAI/sanad-agent'), findsOneWidget);
    expect(plain, contains('STUDY ONLY'));

    double tokenTop(String token) {
      final start = plain.indexOf(token);
      expect(start, greaterThanOrEqualTo(0), reason: 'missing "$token" in "$plain"');
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: start, extentOffset: start + token.length),
      );
      expect(boxes, isNotEmpty);
      return boxes.first.top;
    }

    for (final (path, following) in [
      (firstPath, '(detached origin/main)'),
      (secondPath, 'STUDY ONLY'),
    ]) {
      final chipFinder = find.text(path);
      if (chipFinder.evaluate().isNotEmpty) {
        final chipRect = tester.getRect(chipFinder.first);
        expect(chipRect.height, lessThan(30), reason: 'inline code chip "$path" must stay single-line');
        expect(
          tokenTop(following),
          greaterThanOrEqualTo(chipRect.bottom - 0.5),
          reason: 'following text overlaps inline code chip "$path"',
        );
      } else {
        // A span wider than the paragraph falls back to the inline TextSpan
        // flow instead of a multi-line WidgetSpan chip.
        expect(plain, contains(path));
      }
    }
  });

  testWidgets('very long inline code falls back to inline text flow', (tester) async {
    const longCode = '/very/long/path/with-several-segments/that-cannot-fit-on-one-line/even-in-a-narrow-column/study';
    await tester.binding.setSurfaceSize(const Size(320, 300));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Directionality(
            textDirection: TextDirection.ltr,
            child: SizedBox(
              width: 300,
              child: AppMarkdownRenderer(
                data: 'Before `$longCode` after.',
                isFinal: true,
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.text(longCode), findsNothing);
    final richFinder = find.byWidgetPredicate(
      (widget) => widget is RichText && widget.text.toPlainText().contains('Before'),
    );
    expect(richFinder, findsOneWidget);
    final plain = tester.renderObject<RenderParagraph>(richFinder).text.toPlainText();
    expect(plain, contains(longCode));
    expect(plain, contains('after'));
  });

  testWidgets('Markdown header extracts language and copies only block content', (tester) async {
    const code = 'const answer = 42;';
    String? copiedText;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedText = (call.arguments as Map)['text']?.toString();
        }
        return null;
      },
    );
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await tester.pumpWidget(
      const MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: AppMarkdownRenderer(
            data: '```javascript\n$code\n```',
            isFinal: true,
          ),
        ),
      ),
    );

    expect(find.text('javascript'), findsOneWidget);
    await tester.tap(find.byType(CopyButton));
    await tester.pump();

    expect(copiedText, code);
    await tester.pump(ToastUtils.defaultDuration);
    await tester.pump(const Duration(milliseconds: 500));
  });
}
