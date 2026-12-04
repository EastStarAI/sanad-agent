import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/attachment_source_sheet.dart';

import '../helpers/pump_app.dart';

/// Records the sheet's awaited result so a test can assert it after dismissal.
class _SheetChoice {
  AttachmentSource? value;
  bool resolved = false;
}

Future<_SheetChoice> _pumpSheet(WidgetTester tester, {Locale locale = const Locale('en')}) async {
  final choice = _SheetChoice();
  await pumpTestApp(
    tester,
    locale: locale,
    child: Builder(
      builder: (context) => TextButton(
        onPressed: () async {
          choice.value = await showAttachmentSourceSheet(context);
          choice.resolved = true;
        },
        child: const Text('open'),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return choice;
}

void main() {
  testWidgets('offers camera, photo library, and files with stable keys', (tester) async {
    final choice = await _pumpSheet(tester);

    expect(find.byKey(const Key('attachment_source_camera')), findsOneWidget);
    expect(find.byKey(const Key('attachment_source_gallery')), findsOneWidget);
    expect(find.byKey(const Key('attachment_source_files')), findsOneWidget);
    expect(find.text('Camera'), findsOneWidget);
    expect(find.text('Photo library'), findsOneWidget);
    expect(find.text('Files'), findsOneWidget);
    expect(choice.resolved, isFalse);
  });

  testWidgets('returns the chosen source', (tester) async {
    final choice = await _pumpSheet(tester);

    await tester.tap(find.byKey(const Key('attachment_source_camera')));
    await tester.pumpAndSettle();

    expect(choice.resolved, isTrue);
    expect(choice.value, AttachmentSource.camera);
  });

  testWidgets('dismissing the sheet returns no source', (tester) async {
    final choice = await _pumpSheet(tester);

    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    expect(choice.resolved, isTrue);
    expect(choice.value, isNull);
  });

  testWidgets('localizes every option in Arabic', (tester) async {
    await _pumpSheet(tester, locale: const Locale('ar'));

    expect(find.text('الكاميرا'), findsOneWidget);
    expect(find.text('مكتبة الصور'), findsOneWidget);
    expect(find.text('الملفات'), findsOneWidget);
  });
}
