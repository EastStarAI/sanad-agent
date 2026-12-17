import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/queued_messages_box.dart';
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
}
