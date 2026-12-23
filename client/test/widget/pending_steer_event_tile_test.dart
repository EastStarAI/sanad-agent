import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

void main() {
  CanonicalEvent event(String state, {String? messageId = 'message-1'}) => CanonicalEvent(
    id: 'user_raw-1',
    kind: EventKind.userMessage,
    text: 'pending message',
    timestamp: DateTime.utc(2026, 7, 15),
    metadata: {
      'request_id': 'raw-1',
      'pending_steer_state': state,
      if (messageId != null) 'message_id': messageId,
    },
  );

  CanonicalEvent runningCompaction() => CanonicalEvent(
    id: 'compaction_cmp-running',
    kind: EventKind.informational,
    status: EventStatus.running,
    text: 'Context compacting',
    timestamp: DateTime.utc(2026, 7, 15),
    metadata: const {
      'compaction_event': true,
      'compaction_id': 'cmp-running',
      'compaction_status': 'running',
      'compaction_trigger': 'manual',
    },
  );

  testWidgets('Send now stays on the daemon pending row beside a running compaction tile', (tester) async {
    final sent = <String>[];
    final cancelled = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Column(
            children: [
              EventTile(event: runningCompaction()),
              EventTile(
                event: event('pending'),
                supportsPendingSteerSendNow: true,
                onSendPendingSteerNow: (messageId) async => sent.add(messageId),
                onCancelPendingSteer: (requestId) async => cancelled.add(requestId),
              ),
            ],
          ),
        ),
      ),
    );

    final sendNow = find.byKey(const Key('send_pending_steer_now_button'));
    expect(sendNow, findsOneWidget);
    expect(
      find.descendant(of: find.byType(EventTile).first, matching: sendNow),
      findsNothing,
    );
    expect(
      find.descendant(of: find.byType(EventTile).last, matching: sendNow),
      findsOneWidget,
    );

    await tester.tap(sendNow);
    await tester.pump();

    expect(sent, ['message-1']);
    expect(cancelled, isEmpty);
  });

  testWidgets('pending user bubble exposes authoritative cancel action', (tester) async {
    String? cancelled;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: EventTile(
            event: event('pending'),
            onCancelPendingSteer: (requestId) async => cancelled = requestId,
          ),
        ),
      ),
    );

    expect(find.text('Pending'), findsOneWidget);
    await tester.tap(find.byTooltip('Delete pending message'));
    expect(cancelled, 'raw-1');
    expect(find.text('pending message'), findsOneWidget);
  });

  testWidgets('delivered bubble keeps content without pending controls', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: EventTile(event: event('delivered'))),
      ),
    );
    expect(find.text('pending message'), findsOneWidget);
    expect(find.text('Pending'), findsNothing);
    expect(find.byTooltip('Delete pending message'), findsNothing);
  });

  testWidgets('send-now capability turns the waiting label into an intent action', (tester) async {
    final sent = <String>[];
    String? cancelled;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: EventTile(
            event: event('pending'),
            supportsPendingSteerSendNow: true,
            onSendPendingSteerNow: (messageId) async => sent.add(messageId),
            onCancelPendingSteer: (requestId) async => cancelled = requestId,
          ),
        ),
      ),
    );

    expect(find.text('Send now'), findsOneWidget);
    expect(find.text('Pending'), findsNothing);
    expect(find.byKey(const Key('send_pending_steer_now_button')), findsOneWidget);
    expect(find.byTooltip('Delete pending message'), findsOneWidget);

    await tester.tap(find.byKey(const Key('send_pending_steer_now_button')));
    await tester.pump();
    expect(sent, ['message-1']);

    await tester.tap(find.byTooltip('Delete pending message'));
    await tester.pump();
    expect(cancelled, 'raw-1');
  });

  testWidgets('send-now action is disabled while in flight', (tester) async {
    final sent = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: EventTile(
            event: event('pending'),
            supportsPendingSteerSendNow: true,
            isSendNowInFlight: true,
            onSendPendingSteerNow: (messageId) async => sent.add(messageId),
          ),
        ),
      ),
    );

    expect(find.text('Send now'), findsOneWidget);
    final button = tester.widget<TextButton>(
      find.byKey(const Key('send_pending_steer_now_button')),
    );
    expect(button.onPressed, isNull);
    await tester.tap(find.byKey(const Key('send_pending_steer_now_button')));
    await tester.pump();
    expect(sent, isEmpty);
  });

  testWidgets('capability-absent daemon renders the non-interactive pending label only', (tester) async {
    final sent = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: EventTile(
            event: event('pending'),
            onSendPendingSteerNow: (messageId) async => sent.add(messageId),
          ),
        ),
      ),
    );

    expect(find.text('Pending'), findsOneWidget);
    expect(find.text('Send now'), findsNothing);
    expect(find.byKey(const Key('send_pending_steer_now_button')), findsNothing);
    expect(find.byTooltip('Delete pending message'), findsOneWidget);
    await tester.tap(find.text('Pending'));
    await tester.pump();
    expect(sent, isEmpty);
  });

  testWidgets('send-now action uses the Arabic localized label', (tester) async {
    final ar = lookupAppLocalizations(const Locale('ar'));
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: EventTile(
            event: event('pending'),
            supportsPendingSteerSendNow: true,
            onSendPendingSteerNow: (_) async {},
          ),
        ),
      ),
    );

    expect(find.text(ar.sendNow), findsOneWidget);
    expect(find.text(ar.pendingLabel), findsNothing);
  });
}
