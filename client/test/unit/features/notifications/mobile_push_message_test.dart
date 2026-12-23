import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/notifications/domain/models/mobile_push_message.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_kind.dart';

Map<String, dynamic> _envelope({
  String eventId = 'evt-1',
  String sessionId = 's1',
  String requestId = 'r1',
  String kind = 'permission_request',
  String? expiresAt,
}) {
  return <String, dynamic>{
    'event': 'notification.dispatch',
    'event_id': eventId,
    'session_id': sessionId,
    'request_id': requestId,
    'payload': <String, dynamic>{
      'kind': kind,
      'urgency': 'high',
      'title': 'Fix the login redirect',
      'body': 'Approve the command?',
      'deep_link': <String, dynamic>{'session_id': sessionId, 'request_id': requestId},
      if (expiresAt != null) 'expires_at': expiresAt,
      'actions': <Map<String, dynamic>>[
        <String, dynamic>{'id': 'allow_once'},
        <String, dynamic>{'id': 'deny'},
      ],
    },
  };
}

void main() {
  group('MobilePushMessage', () {
    test('rebuilds the canonical payload from a §7.11 provider data map', () {
      final message = MobilePushMessage.fromData(<String, Object?>{
        MobilePushMessage.envelopeKey: jsonEncode(<String, dynamic>{
          ..._envelope(),
          'payload': <String, dynamic>{
            ...(_envelope()['payload'] as Map<String, dynamic>),
            'platform_hints': <String, dynamic>{
              'android_channel_id': 'sanad_permission_request_high',
            },
          },
        }),
        'session_id': 's1',
      });

      final payload = message.payload;
      expect(payload, isNotNull);
      expect(payload!.eventId, 'evt-1');
      expect(payload.kind, NotificationKind.permissionRequest);
      expect(payload.sessionId, 's1');
      expect(payload.requestId, 'r1');
      expect(payload.title, 'Fix the login redirect');
      expect(payload.body, 'Approve the command?');
      expect(payload.androidChannelId, 'sanad_permission_request_high');
      expect(payload.actions.map((action) => action.id), containsAll(<String>['allow_once', 'deny']));
    });

    test('ignores flat FCM routing keys when sanad_envelope is absent', () {
      final message = MobilePushMessage.fromData(<String, Object?>{
        'event_id': 'evt-relay-1',
        'request_id': 'req-relay-1',
        'session_id': 'sess-relay-1',
        'kind': 'permission_request',
        'urgency': 'high',
        'title': 'Approval requested',
        'body': 'Approve the command?',
        'actions': 'allow_once,deny',
      });

      expect(message.canonicalEvent, isNull);
      expect(message.payload, isNull);
      expect(message.eventId, isNull);
    });

    test('drops a message with no kind or no session identity', () {
      expect(MobilePushMessage.fromData(<String, Object?>{'kind': 'permission_request'}).payload, isNull);
      expect(MobilePushMessage.fromData(<String, Object?>{'session_id': 's1'}).payload, isNull);
      expect(MobilePushMessage.fromData(<String, Object?>{'kind': 'unknown_kind', 'session_id': 's'}).payload, isNull);
      expect(MobilePushMessage.decode('not json'), isNull);
      expect(MobilePushMessage.decode(7), isNull);
    });

    test('reads the interaction action and treats an expiry as stale', () {
      final expired = MobilePushMessage.fromData(<String, Object?>{
        MobilePushMessage.envelopeKey: jsonEncode(
          _envelope(expiresAt: '2026-01-01T11:00:00.000Z'),
        ),
        MobilePushMessage.actionKey: 'allow_once',
      });

      expect(expired.actionId, 'allow_once');
      expect(expired.isInteraction, isTrue);
      expect(expired.isExpiredAt(DateTime.utc(2026, 1, 1, 12)), isTrue);

      final live = MobilePushMessage.fromData(<String, Object?>{
        MobilePushMessage.envelopeKey: jsonEncode(_envelope(expiresAt: '2026-01-01T13:00:00.000Z')),
      });
      expect(live.isExpiredAt(DateTime.utc(2026, 1, 1, 12)), isFalse);
      expect(live.isInteraction, isFalse);
    });

    test('a message without an envelope never parses into a guessed kind', () {
      final message = MobilePushMessage.fromData(<String, Object?>{'unrelated': 'value'});
      expect(message.payload, isNull);
      expect(message.eventId, isNull);
    });
  });
}
