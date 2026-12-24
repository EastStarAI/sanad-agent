import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/notifications/application/notification_action_router.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_action.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_collapse_key.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_deep_link.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_kind.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_payload.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_urgency.dart';

final DateTime _now = DateTime.utc(2026, 1, 1, 12);

DeviceSuspendedRequest _request({String sessionId = 's1', String requestId = 'r1'}) {
  return DeviceSuspendedRequest(
    requestId: requestId,
    sessionId: sessionId,
    toolName: 'shell',
    permissionClass: 'execute',
    scope: 'once',
    workspaceId: 'w1',
    workspaceName: 'repo',
    workspacePath: '/repo',
    toolInput: const <String, dynamic>{'command': 'ls'},
    tool: const <String, dynamic>{'name': 'shell'},
  );
}

NotificationPayload _payload({
  String sessionId = 's1',
  String? requestId = 'r1',
  NotificationKind kind = NotificationKind.permissionRequest,
  DateTime? expiresAt,
}) {
  final collapseKey = NotificationCollapseKey.forAsk(sessionId: sessionId, kind: kind);
  return NotificationPayload(
    eventId: 'evt-1',
    kind: kind,
    urgency: NotificationUrgency.high,
    deepLink: NotificationDeepLink(sessionId: sessionId, requestId: requestId),
    collapseKey: collapseKey,
    notificationId: NotificationCollapseKey.notificationId(collapseKey),
    expiresAt: expiresAt,
  );
}

class _Recorder {
  final List<NotificationPayload> opened = <NotificationPayload>[];
  final List<({DeviceSuspendedRequest request, NotificationActionIntent intent})> responses = [];

  /// The wait a cold-start decision would use; null keeps the pre-841 routing.
  PendingAskWaiter? awaitPendingAsk;

  /// The clock a decision is checked against, mutable so a test can advance it
  /// while the wait runs.
  DateTime now = _now;

  late final NotificationActionRouter router = NotificationActionRouter(
    readPendingAsk: (sessionId, {deviceId}) => pending,
    awaitPendingAsk: (sessionId, {deviceId, requestId}) async {
      final waiter = awaitPendingAsk;
      if (waiter == null) return PendingAskResolution.provenResolved;
      return waiter(sessionId, deviceId: deviceId, requestId: requestId);
    },
    openSession: (payload) async => opened.add(payload),
    respondToAsk: (request, intent, payload) async => responses.add((request: request, intent: intent)),
    clock: () => now,
  );

  DeviceSuspendedRequest? pending = _request();
}

void main() {
  group('NotificationActionRouter', () {
    test('a click opens the session and sends nothing', () async {
      final recorder = _Recorder();

      final outcome = await recorder.router.handle(_payload(), null);

      expect(outcome, NotificationActionOutcome.opened);
      expect(recorder.opened.single.sessionId, 's1');
      expect(recorder.responses, isEmpty);
    });

    test('an unmappable action id falls back to opening the session', () async {
      final recorder = _Recorder();

      final outcome = await recorder.router.handle(_payload(), '{"session_id":"s1"}');

      expect(outcome, NotificationActionOutcome.opened);
      expect(recorder.responses, isEmpty);
    });

    test('an approval for the pending request is sent through the ask', () async {
      final recorder = _Recorder();

      final outcome = await recorder.router.handle(
        _payload(),
        NotificationAction.allowSessionId,
      );

      expect(outcome, NotificationActionOutcome.responded);
      expect(recorder.responses.single.intent, NotificationActionIntent.allowSession);
      expect(recorder.responses.single.request.requestId, 'r1');
      expect(recorder.opened, isEmpty);
    });

    test('a decision without a request id only opens the conversation', () async {
      final recorder = _Recorder();

      final outcome = await recorder.router.handle(_payload(requestId: null), NotificationAction.allowOnceId);

      expect(outcome, NotificationActionOutcome.opened);
      expect(recorder.opened.single.sessionId, 's1');
      expect(recorder.responses, isEmpty);
    });

    test('a denial is sent as a denial intent', () async {
      final recorder = _Recorder();

      await recorder.router.handle(_payload(), NotificationAction.denyId);

      expect(recorder.responses.single.intent, NotificationActionIntent.deny);
    });

    test('fails closed when no ask is pending any more', () async {
      final recorder = _Recorder()..pending = null;

      final outcome = await recorder.router.handle(_payload(), NotificationAction.allowOnceId);

      expect(outcome, NotificationActionOutcome.stale);
      expect(recorder.responses, isEmpty);
    });

    test('fails closed when the pending ask is a different request', () async {
      final recorder = _Recorder()..pending = _request(requestId: 'r2');

      final outcome = await recorder.router.handle(_payload(), NotificationAction.allowOnceId);

      expect(outcome, NotificationActionOutcome.stale);
      expect(recorder.responses, isEmpty);
    });

    test('fails closed after the payload expiry', () async {
      final recorder = _Recorder();
      final expired = _payload(expiresAt: _now.subtract(const Duration(seconds: 1)));

      final outcome = await recorder.router.handle(expired, NotificationAction.allowOnceId);

      expect(outcome, NotificationActionOutcome.stale);
      expect(recorder.responses, isEmpty);
    });

    test('never turns an approval into a decision for a non-approval kind', () async {
      final recorder = _Recorder();
      final completed = _payload(kind: NotificationKind.completed, requestId: null);

      final outcome = await recorder.router.handle(completed, NotificationAction.allowOnceId);

      expect(outcome, NotificationActionOutcome.dropped);
      expect(recorder.responses, isEmpty);
      expect(recorder.opened, isEmpty);
    });
  });

  group('NotificationActionRouter cold start (841)', () {
    test('a tap opens immediately and never waits', () async {
      var waited = false;
      final recorder = _Recorder()
        ..awaitPendingAsk = (sessionId, {deviceId, requestId}) async {
          waited = true;
          return PendingAskResolution.unknown;
        };

      final outcome = await recorder.router.handle(_payload(), null);

      expect(outcome, NotificationActionOutcome.opened);
      expect(recorder.opened.single.sessionId, 's1');
      expect(waited, isFalse, reason: 'a plain open has no decision to resolve');
    });

    test('an Allow once that cold-started the app answers the replayed request once', () async {
      final recorder = _Recorder()..pending = null;
      recorder.awaitPendingAsk = (sessionId, {deviceId, requestId}) async {
        expect(requestId, 'r1');
        // The replay lands while the decision waits.
        recorder.pending = _request();
        return PendingAskResolution.matching;
      };

      final outcome = await recorder.router.handle(_payload(), NotificationAction.allowOnceId);

      expect(outcome, NotificationActionOutcome.responded);
      expect(recorder.responses.single.request.requestId, 'r1');
      expect(recorder.responses.single.intent, NotificationActionIntent.allowOnce);
      expect(recorder.opened, isEmpty);
    });

    test('a Deny that cold-started the app answers the same request with a denial', () async {
      final recorder = _Recorder()..pending = null;
      recorder.awaitPendingAsk = (sessionId, {deviceId, requestId}) async {
        recorder.pending = _request();
        return PendingAskResolution.matching;
      };

      final outcome = await recorder.router.handle(_payload(), NotificationAction.denyId);

      expect(outcome, NotificationActionOutcome.responded);
      expect(recorder.responses.single.intent, NotificationActionIntent.deny);
    });

    test('an ask answered elsewhere stays stale after the wait', () async {
      final recorder = _Recorder()
        ..pending = null
        ..awaitPendingAsk = (sessionId, {deviceId, requestId}) async =>
            PendingAskResolution.provenResolved;

      final outcome = await recorder.router.handle(_payload(), NotificationAction.allowOnceId);

      expect(outcome, NotificationActionOutcome.stale);
      expect(recorder.responses, isEmpty);
      expect(recorder.opened, isEmpty);
    });

    test('another ask pending in the same session is never answered', () async {
      final recorder = _Recorder()
        ..pending = _request(requestId: 'r2')
        ..awaitPendingAsk = (sessionId, {deviceId, requestId}) async =>
            PendingAskResolution.unknown;

      final outcome = await recorder.router.handle(_payload(), NotificationAction.allowOnceId);

      expect(outcome, NotificationActionOutcome.opened);
      expect(recorder.responses, isEmpty, reason: 'r2 is not the request the tap named');
      expect(recorder.opened.single.sessionId, 's1');
    });

    test('an ask still unknown at the bound opens its conversation', () async {
      final recorder = _Recorder()
        ..pending = null
        ..awaitPendingAsk = (sessionId, {deviceId, requestId}) async =>
            PendingAskResolution.unknown;

      final outcome = await recorder.router.handle(_payload(), NotificationAction.allowOnceId);

      expect(outcome, NotificationActionOutcome.opened);
      expect(recorder.opened.single.sessionId, 's1');
      expect(recorder.responses, isEmpty);
    });

    test('an offline origin device opens its conversation', () async {
      final recorder = _Recorder()
        ..pending = null
        ..awaitPendingAsk = (sessionId, {deviceId, requestId}) async =>
            PendingAskResolution.unknown;

      final outcome = await recorder.router.handle(_payload(), NotificationAction.denyId);

      expect(outcome, NotificationActionOutcome.opened);
      expect(recorder.responses, isEmpty);
    });

    test('a sign-out during the wait answers nothing', () async {
      final recorder = _Recorder()
        ..pending = null
        ..awaitPendingAsk = (sessionId, {deviceId, requestId}) async {
          return PendingAskResolution.dropped;
        };

      final outcome = await recorder.router.handle(_payload(), NotificationAction.allowOnceId);

      expect(outcome, NotificationActionOutcome.dropped);
      expect(recorder.responses, isEmpty);
      expect(recorder.opened, isEmpty);
    });

    test('an ask that expires during the wait is not answered', () async {
      final recorder = _Recorder()..pending = null;
      recorder.awaitPendingAsk = (sessionId, {deviceId, requestId}) async {
        recorder.now = _now.add(const Duration(minutes: 1));
        recorder.pending = _request();
        return PendingAskResolution.matching;
      };
      final payload = _payload(expiresAt: _now.add(const Duration(seconds: 10)));

      final outcome = await recorder.router.handle(payload, NotificationAction.allowOnceId);

      expect(outcome, NotificationActionOutcome.stale);
      expect(recorder.responses, isEmpty);
    });
  });
}
