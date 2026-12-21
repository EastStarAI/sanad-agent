import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

void main() {
  testWidgets(
    'non-shell tool tile shows the envelope output phrase, never raw JSON',
    (tester) async {
      const envelope =
          '{"isError":true,"output":"Command cancelled by user.",'
          '"duration_ms":3400,"terminal_reason":"cancelled_by_user"}';
      final event = CanonicalEvent(
        id: 'tool-envelope-tile',
        kind: EventKind.toolCall,
        status: EventStatus.cancelled,
        timestamp: DateTime.utc(2026, 1, 1),
        tool: {
          'name': 'custom_tool',
          'input': const {'q': 'value'},
          'output': envelope,
          'isError': false,
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 700,
              child: EventTile(event: event, isExpanded: true),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(
        find.textContaining('Command cancelled by user.'),
        findsOneWidget,
      );
      expect(find.textContaining('duration_ms'), findsNothing);
      expect(find.textContaining('terminal_reason'), findsNothing);
    },
  );
}
