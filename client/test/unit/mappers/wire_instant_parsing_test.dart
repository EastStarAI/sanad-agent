import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/mappers/unified_device_mapper.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/utils/format_utils.dart';
import 'package:sanad_client/utils/wire_instant.dart';

void main() {
  const zoneLess = '2026-11-13T14:50:20.123';
  final utcInstant = DateTime.utc(2026, 11, 13, 14, 50, 20, 123);

  group('reply footer wire instant', () {
    test('maps a zone-less final_answer timestamp as UTC', () {
      final event = UnifiedDeviceMapper().mapLiveEvent({
        'event': 'final_answer',
        'payload': {
          'session_id': 'session-1',
          'content': 'Done',
          'status': 'done',
          'timestamp': zoneLess,
        },
      });

      expect(event, isNotNull);
      expect(event!.kind, EventKind.finalAnswer);
      expect(event.timestamp.isUtc, isTrue);
      expect(
        event.timestamp.millisecondsSinceEpoch,
        utcInstant.millisecondsSinceEpoch,
      );
    });

    testWidgets('renders the reply footer at the correct local time', (
      tester,
    ) async {
      final event = UnifiedDeviceMapper().mapLiveEvent({
        'event': 'final_answer',
        'payload': {
          'session_id': 'session-1',
          'content': 'Done',
          'status': 'done',
          'timestamp': zoneLess,
        },
      })!;

      late String rendered;
      late String expected;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              rendered = EventMetadataFormatter.timestampText(
                event.timestamp,
                context,
              );
              expected = EventMetadataFormatter.timestampText(
                utcInstant.toLocal(),
                context,
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      expect(rendered, expected);
    });
  });

  group('explicit wire zones', () {
    test('keeps Z and numeric offset instants unchanged', () {
      for (final text in const [
        '2026-11-13T14:50:20.123Z',
        '2026-11-13T17:50:20.123+03:00',
      ]) {
        final event = UnifiedDeviceMapper().mapLiveEvent({
          'event': 'final_answer',
          'payload': {
            'session_id': 'session-1',
            'content': 'Done',
            'timestamp': text,
          },
        });

        expect(event, isNotNull, reason: text);
        expect(event!.timestamp.isUtc, isTrue, reason: text);
        expect(
          event.timestamp.millisecondsSinceEpoch,
          utcInstant.millisecondsSinceEpoch,
          reason: text,
        );
      }
    });
  });

  group('canonical event mapper tool timing', () {
    test('history tool rows normalize zone-less timestamps and runtime', () {
      final events = UnifiedDeviceMapper().mapHistory([
        {
          'id': 1,
          'type': 'tool_use',
          'tool': 'shell_execute',
          'input': '{}',
          'status': 'done',
          'started_at': '2026-11-13T14:50:01.000',
          'created_at': '2026-11-13T14:50:00.000',
          'tool_call_id': 'call-1',
        },
        {
          'id': 2,
          'type': 'tool_result',
          'tool': 'shell_execute',
          'output': 'ok',
          'status': 'done',
          'started_at': '2026-11-13T14:50:01.000',
          'terminal_at': '2026-11-13T14:50:06.000',
          'created_at': '2026-11-13T14:50:06.000',
          'tool_call_id': 'call-1',
        },
      ]);

      expect(events, hasLength(2));
      final started = DateTime.utc(2026, 11, 13, 14, 50, 1);
      final terminal = DateTime.utc(2026, 11, 13, 14, 50, 6);
      expect(events[0].timestamp.isUtc, isTrue);
      expect(
        events[0].timestamp.millisecondsSinceEpoch,
        started.millisecondsSinceEpoch,
      );
      expect(events[1].timestamp.isUtc, isTrue);
      expect(
        events[1].timestamp.millisecondsSinceEpoch,
        terminal.millisecondsSinceEpoch,
      );
      expect(events[1].metadata?['started_at'], endsWith('Z'));
      expect(events[1].metadata?['terminal_at'], endsWith('Z'));
      expect(events[1].runtimeMs, 5000);
    });

    test('live tool metadata preserves explicit UTC Z text exactly', () {
      final event = UnifiedDeviceMapper().mapLiveEvent({
        'event': 'tool_result',
        'payload': {
          'session_id': 'session-1',
          'tool': 'shell_execute',
          'tool_call_id': 'call-1',
          'status': 'cancelled',
          'output': 'Command cancelled by user.',
          'started_at': '2026-08-29T00:00:00Z',
          'terminal_at': '2026-08-29T00:00:01Z',
        },
      });

      expect(event, isNotNull);
      expect(
        event!.metadata?['started_at'],
        '2026-08-29T00:00:00Z',
      );
      expect(
        event.metadata?['terminal_at'],
        '2026-08-29T00:00:01Z',
      );
    });

    test('live tool metadata normalizes zone-less timing fields', () {
      final event = UnifiedDeviceMapper().mapLiveEvent({
        'event': 'tool_result',
        'payload': {
          'session_id': 'session-1',
          'tool': 'shell_execute',
          'tool_call_id': 'call-1',
          'status': 'done',
          'output': 'ok',
          'started_at': '2026-11-13T14:50:01.000',
          'terminal_at': '2026-11-13T14:50:06.000',
          'metadata': {
            'started_at': '2026-11-13T14:50:01.000',
            'terminal_at': '2026-11-13T14:50:06.000',
          },
        },
      });

      expect(event, isNotNull);
      expect(event!.metadata?['started_at'], endsWith('Z'));
      expect(event.metadata?['terminal_at'], endsWith('Z'));
      expect(event.runtimeMs, 5000);
    });
  });

  group('Session.fromJson wire instants', () {
    test('reads zone-less created_at, updated_at, and last_user_message_at as UTC', () {
      final session = Session.fromJson({
        'id': 'session-1',
        'title': 'Session',
        'created_at': '2026-11-13T14:50:20.123',
        'updated_at': '2026-11-13T14:51:20.123',
        'last_user_message_at': '2026-11-13T14:50:30.123',
      });

      expect(session.createdAt.isUtc, isTrue);
      expect(
        session.createdAt.millisecondsSinceEpoch,
        DateTime.utc(2026, 11, 13, 14, 50, 20, 123).millisecondsSinceEpoch,
      );
      expect(session.updatedAt.isUtc, isTrue);
      expect(
        session.updatedAt.millisecondsSinceEpoch,
        DateTime.utc(2026, 11, 13, 14, 51, 20, 123).millisecondsSinceEpoch,
      );
      expect(session.lastMessageAt?.isUtc, isTrue);
      expect(
        session.lastMessageAt?.millisecondsSinceEpoch,
        DateTime.utc(2026, 11, 13, 14, 50, 30, 123).millisecondsSinceEpoch,
      );
    });

    test('reads zone-less last_message_at fallback as UTC', () {
      final session = Session.fromJson({
        'id': 'session-1',
        'created_at': zoneLess,
        'updated_at': zoneLess,
        'last_message_at': '2026-11-13T14:50:30.123',
      });

      expect(session.lastMessageAt?.isUtc, isTrue);
      expect(
        session.lastMessageAt?.millisecondsSinceEpoch,
        DateTime.utc(2026, 11, 13, 14, 50, 30, 123).millisecondsSinceEpoch,
      );
    });
  });

  group('WireInstant.tryParse', () {
    test('parse variants resolve the same absolute instant', () {
      final cases = <Object?, int>{
        zoneLess: utcInstant.millisecondsSinceEpoch,
        '2026-11-13T14:50:20.123Z': utcInstant.millisecondsSinceEpoch,
        '2026-11-13T17:50:20.123+03:00': utcInstant.millisecondsSinceEpoch,
        '2026-11-13T17:50:20.123+0300': utcInstant.millisecondsSinceEpoch,
        utcInstant.millisecondsSinceEpoch: utcInstant.millisecondsSinceEpoch,
      };
      for (final entry in cases.entries) {
        final parsed = WireInstant.tryParse(entry.key);
        expect(parsed, isNotNull, reason: '${entry.key}');
        expect(parsed!.isUtc, isTrue, reason: '${entry.key}');
        expect(parsed.millisecondsSinceEpoch, entry.value, reason: '${entry.key}');
      }
    });

    test('returns null for empty, null, and unparseable values', () {
      expect(WireInstant.tryParse(null), isNull);
      expect(WireInstant.tryParse(''), isNull);
      expect(WireInstant.tryParse('   '), isNull);
      expect(WireInstant.tryParse('not-a-date'), isNull);
      expect(WireInstant.tryParse(const {'key': 'value'}), isNull);
    });

    test('encodes a zone-less value as UTC with Z', () {
      expect(WireInstant.encode(zoneLess), '2026-11-13T14:50:20.123Z');
      expect(WireInstant.encode(utcInstant), '2026-11-13T14:50:20.123Z');
    });

    test('normalize preserves explicit-zone text and appends Z when absent', () {
      expect(
        WireInstant.normalize('2026-08-29T00:00:00Z'),
        '2026-08-29T00:00:00Z',
      );
      expect(
        WireInstant.normalize('2026-11-13T17:50:20.123+03:00'),
        '2026-11-13T17:50:20.123+03:00',
      );
      expect(
        WireInstant.normalize(zoneLess),
        '2026-11-13T14:50:20.123Z',
      );
      expect(
        WireInstant.normalize(utcInstant),
        '2026-11-13T14:50:20.123Z',
      );
    });
  });
}
