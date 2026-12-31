import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/queued_messages_box.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/user_message_link_builder.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/copy_button.dart';
import 'package:sanad_client/utils/toast_utils.dart';

void main() {
  testWidgets('queue actions use the raw request id and wait for confirmation', (tester) async {
    String? steeredRequestId;
    String? deletedRequestId;
    final event = CanonicalEvent(
      id: 'user_raw-request',
      kind: EventKind.userMessage,
      text: 'queued text',
      timestamp: DateTime.utc(2026, 7, 15),
      metadata: const {'request_id': 'raw-request', 'queued': true},
    );

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: QueuedMessagesBox(
            messages: [event],
            borderColor: Colors.grey,
            inputBgColor: Colors.white,
            dimTextColor: Colors.black54,
            onSteer: (_, {required requestId}) => steeredRequestId = requestId,
            onDelete: ({required requestId}) => deletedRequestId = requestId,
          ),
        ),
      ),
    );

    await tester.tap(find.text('Steer'));
    expect(steeredRequestId, 'raw-request');
    expect(find.text('queued text'), findsOneWidget);

    await tester.tap(find.byTooltip('Delete queued message'));
    expect(deletedRequestId, 'raw-request');
    expect(find.text('queued text'), findsOneWidget);
  });

  testWidgets('a file reference renders as the conversation file chip, not raw link text', (tester) async {
    final event = CanonicalEvent(
      id: 'user_raw-request',
      kind: EventKind.userMessage,
      text: 'see [name.pdf](file:///tmp/name.pdf) **literal**\nsecond line\nthird line\nfourth line',
      timestamp: DateTime.utc(2026, 7, 15),
      metadata: const {'request_id': 'raw-request', 'queued': true},
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: QueuedMessagesBox(
            messages: [event],
            borderColor: Colors.grey,
            inputBgColor: Colors.white,
            dimTextColor: Colors.black54,
            onSteer: (_, {required requestId}) {},
            onDelete: ({required requestId}) {},
          ),
        ),
      ),
    );

    final preview = tester.renderObject<RenderParagraph>(
      find.descendant(
        of: find.byType(QueuedMessageRow),
        matching: find.byWidgetPredicate(
          (widget) => widget is RichText && widget.text.toPlainText().startsWith('see '),
        ),
      ).first,
    );
    expect(preview.text.toPlainText(), contains('**literal**'));
    expect(preview.maxLines, 2);
    expect(preview.overflow, TextOverflow.ellipsis);
    expect(preview.didExceedMaxLines, isTrue);
    expect(find.byType(UserMessageFileChip), findsOneWidget);
    expect(find.text('name.pdf'), findsOneWidget);
    expect(find.textContaining('file://'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('pending queue mutation disables row actions and shows progress', (tester) async {
    final event = CanonicalEvent(
      id: 'user_raw-request',
      kind: EventKind.userMessage,
      text: 'queued text',
      timestamp: DateTime.utc(2026, 7, 15),
      metadata: const {'request_id': 'raw-request', 'queued': true},
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: QueuedMessagesBox(
            messages: [event],
            borderColor: Colors.grey,
            inputBgColor: Colors.white,
            dimTextColor: Colors.black54,
            pendingRequestIds: const {'raw-request'},
            onSteer: (_, {required requestId}) {},
            onDelete: ({required requestId}) {},
          ),
        ),
      ),
    );

    expect(find.byType(AppProgressIndicator), findsOneWidget);
    expect(find.text('Steer'), findsNothing);
    expect(find.byType(CopyButton), findsNothing);
    expect(find.text('queued text'), findsOneWidget);
  });

  testWidgets('every queued row shows Copy and copies that row exact text', (tester) async {
    final copiedTexts = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedTexts.add((call.arguments as Map)['text']?.toString() ?? '');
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

    const firstText = 'first queued\nmessage';
    const secondText = 'second queued message';
    final events = [
      CanonicalEvent(
        id: 'user_req-1',
        kind: EventKind.userMessage,
        text: firstText,
        timestamp: DateTime.utc(2026, 7, 15),
        metadata: const {'request_id': 'req-1', 'queued': true},
      ),
      CanonicalEvent(
        id: 'user_req-2',
        kind: EventKind.userMessage,
        text: secondText,
        timestamp: DateTime.utc(2026, 7, 15, 0, 1),
        metadata: const {'request_id': 'req-2', 'queued': true},
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: QueuedMessagesBox(
            messages: events,
            borderColor: Colors.grey,
            inputBgColor: Colors.white,
            dimTextColor: Colors.black54,
            onSteer: (_, {required requestId}) {},
            onDelete: ({required requestId}) {},
          ),
        ),
      ),
    );

    final copyButtons = find.byType(CopyButton);
    expect(copyButtons, findsNWidgets(2));
    expect(find.byTooltip('Copy'), findsNWidgets(2));
    expect(find.text('Steer'), findsNWidgets(2));
    expect(find.byTooltip('Delete queued message'), findsNWidgets(2));

    await tester.tap(copyButtons.at(0));
    await tester.pump();
    expect(copiedTexts, [firstText]);
    await tester.pump(ToastUtils.defaultDuration);
    await tester.pump(const Duration(milliseconds: 500));

    await tester.tap(copyButtons.at(1));
    await tester.pump();
    expect(copiedTexts, [firstText, secondText]);
    await tester.pump(ToastUtils.defaultDuration);
    await tester.pump(const Duration(milliseconds: 500));
  });

  for (final locale in const [Locale('en'), Locale('ar')]) {
    for (final width in const [175.0, 240.0]) {
      testWidgets('queued row actions fit at ${width.toInt()}px (${locale.languageCode})', (tester) async {
        String? steeredRequestId;
        String? deletedRequestId;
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

        const rawText = 'queued text';
        final event = CanonicalEvent(
          id: 'user_raw-request',
          kind: EventKind.userMessage,
          text: rawText,
          timestamp: DateTime.utc(2026, 7, 15),
          metadata: const {'request_id': 'raw-request', 'queued': true},
        );

        await tester.pumpWidget(
          MaterialApp(
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: width,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: QueuedMessageRow(
                      message: event,
                      isPending: false,
                      onSteer: (_, {required requestId}) => steeredRequestId = requestId,
                      onDelete: ({required requestId}) => deletedRequestId = requestId,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        expect(tester.takeException(), isNull);
        expect(find.byType(CopyButton).hitTestable(), findsOneWidget);
        expect(find.byType(TextButton).hitTestable(), findsOneWidget);
        expect(find.byIcon(Icons.delete_outline).hitTestable(), findsOneWidget);

        await tester.tap(find.byType(TextButton));
        expect(steeredRequestId, 'raw-request');

        await tester.tap(find.byType(CopyButton));
        await tester.pump();
        expect(copiedText, rawText);
        await tester.pump(ToastUtils.defaultDuration);
        await tester.pump(const Duration(milliseconds: 500));

        await tester.tap(find.byIcon(Icons.delete_outline));
        expect(deletedRequestId, 'raw-request');
      });
    }
  }

  testWidgets('queued row actions stay compact in RTL', (tester) async {
    final event = CanonicalEvent(
      id: 'user_req-ar',
      kind: EventKind.userMessage,
      text: 'queued text',
      timestamp: DateTime.utc(2026, 7, 15),
      metadata: const {'request_id': 'req-ar', 'queued': true},
    );
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: QueuedMessagesBox(
            messages: [event],
            borderColor: Colors.grey,
            inputBgColor: Colors.white,
            dimTextColor: Colors.black54,
            onSteer: (_, {required requestId}) {},
            onDelete: ({required requestId}) {},
          ),
        ),
      ),
    );

    expect(find.byType(CopyButton), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a parked conversation hides Steer and keeps Copy and Delete', (
    tester,
  ) async {
    final event = CanonicalEvent(
      id: 'user_raw-request',
      kind: EventKind.userMessage,
      text: 'queued text',
      timestamp: DateTime.utc(2026, 7, 15),
      metadata: const {'request_id': 'raw-request', 'queued': true},
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: QueuedMessagesBox(
            messages: [event],
            borderColor: Colors.grey,
            inputBgColor: Colors.white,
            dimTextColor: Colors.black54,
            canSteer: false,
            onSteer: (_, {required requestId}) {},
            onDelete: ({required requestId}) {},
          ),
        ),
      ),
    );

    expect(find.text('Steer'), findsNothing);
    expect(find.byType(CopyButton), findsOneWidget);
    expect(find.byTooltip('Delete queued message'), findsOneWidget);
  });

  testWidgets('an Arabic RTL parked conversation hides Steer too', (
    tester,
  ) async {
    final ar = lookupAppLocalizations(const Locale('ar'));
    final event = CanonicalEvent(
      id: 'user_req-ar',
      kind: EventKind.userMessage,
      text: 'queued text',
      timestamp: DateTime.utc(2026, 7, 15),
      metadata: const {'request_id': 'req-ar', 'queued': true},
    );
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: QueuedMessagesBox(
            messages: [event],
            borderColor: Colors.grey,
            inputBgColor: Colors.white,
            dimTextColor: Colors.black54,
            canSteer: false,
            onSteer: (_, {required requestId}) {},
            onDelete: ({required requestId}) {},
          ),
        ),
      ),
    );

    expect(find.text(ar.steer), findsNothing);
    expect(find.byType(CopyButton), findsOneWidget);
  });
}
