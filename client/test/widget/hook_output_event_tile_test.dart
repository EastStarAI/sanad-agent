import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/mappers/unified_device_mapper.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

void main() {
  final mapper = UnifiedDeviceMapper();
  const content = 'Remember the notes from the hook';
  const messageId = 'hook:test-1';
  const metadata = {
    'message_id': messageId,
    'origin_kind': 'hook',
    'hook_event': 'SessionStart',
    'hook_source': 'compact',
    'received_at': '2026-12-28T10:00:00.000Z',
  };

  test('live and reloaded hook entries share one collapsed canonical entry', () {
    final live = mapper.mapLiveEvent({
      'event': 'hook_output',
      'payload': {
        'session_id': 's1',
        'content': content,
        'timestamp': '2026-12-28T10:00:00.000Z',
        'message_id': messageId,
        'origin_kind': 'hook',
        'hook_event': 'SessionStart',
        'hook_source': 'compact',
        'metadata': metadata,
      },
    });
    final history = mapper.mapHistory([
      {
        'id': 'row-1',
        'event_id': 'row-1',
        'session_id': 's1',
        'type': 'hook_output',
        'content': content,
        'created_at': '2026-12-28T10:00:00.000Z',
        'message_id': messageId,
        'metadata': metadata,
      },
    ]).single;

    for (final event in [live!, history]) {
      expect(event.id, messageId);
      expect(event.kind, EventKind.informational);
      expect(event.status, EventStatus.done);
      expect(event.text, content);
      expect(event.isHookOutput, isTrue);
      expect(event.isBackgroundResult, isFalse);
      expect(event.hookEvent, 'SessionStart');
      expect(event.hookSource, 'compact');
    }
  });

  testWidgets('hook output starts collapsed and expands on tap', (tester) async {
    final event = mapper.mapLiveEvent({
      'event': 'hook_output',
      'payload': {
        'session_id': 's1',
        'content': content,
        'timestamp': '2026-12-28T10:00:00.000Z',
        'message_id': messageId,
        'origin_kind': 'hook',
        'hook_event': 'SessionStart',
        'hook_source': 'compact',
        'metadata': metadata,
      },
    })!;

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: EventTile(event: event)),
      ),
    );

    expect(find.text('SessionStart hook output'), findsOneWidget);
    expect(find.text('compact'), findsOneWidget);
    expect(find.text(content), findsNothing);

    await tester.tap(find.byKey(const Key('hook-output-event-$messageId')));
    await tester.pumpAndSettle();

    expect(find.text(content), findsOneWidget);
  });
}
