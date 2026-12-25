import 'dart:async';

import 'package:fake_async/fake_async.dart';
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

  bool throwOnOpen = false;
  bool throwOnRespond = false;
  bool openResult = true;
  bool respondResult = true;

  late final NotificationActionRouter router = NotificationActionRouter(
    readPendingAsk: (sessionId, {deviceId}) => pending,
    openSession: (payload) async {
      if (throwOnOpen) throw StateError('no router context');
      opened.add(payload);
      return openResult;
    },
    respondToAsk: (request, intent, payload) async {
      if (throwOnRespond) throw StateError('offline');
      responses.add((request: request, intent: intent));
      return respondResult;
    },
    clock: () => _now,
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

    test('fails closed with no pending ask on the zero-wait path', () async {
      final recorder = _Recorder()..pending = null;

      final outcome = await recorder.router.handle(_payload(), NotificationAction.allowOnceId);

      expect(outcome, NotificationActionOutcome.stale);
      expect(recorder.opened, isEmpty);
      expect(recorder.responses, isEmpty);
    });

    test('fails closed for a different pending ask on the zero-wait path', () async {
      final recorder = _Recorder()..pending = _request(requestId: 'r2');

      final outcome = await recorder.router.handle(_payload(), NotificationAction.allowOnceId);

      expect(outcome, NotificationActionOutcome.stale);
      expect(recorder.opened, isEmpty);
      expect(recorder.responses, isEmpty);
    });

    test('reports dropped when the session could not be opened', () async {
      final recorder = _Recorder()..throwOnOpen = true;

      final outcome = await recorder.router.handle(_payload(), null);

      expect(outcome, NotificationActionOutcome.dropped);
      expect(recorder.opened, isEmpty);
    });

    test('reports dropped when the opener returns false', () async {
      final recorder = _Recorder()..openResult = false;

      final outcome = await recorder.router.handle(_payload(), null);

      expect(outcome, NotificationActionOutcome.dropped);
      expect(recorder.opened, hasLength(1));
    });

    test('reports dropped when the answer could not leave for the Agent', () async {
      final recorder = _Recorder()..throwOnRespond = true;

      final outcome = await recorder.router.handle(_payload(), NotificationAction.allowOnceId);

      expect(outcome, NotificationActionOutcome.dropped);
      expect(recorder.responses, isEmpty);
      expect(recorder.opened, isEmpty);
    });

    test('reports dropped when the responder returns false', () async {
      final recorder = _Recorder()..respondResult = false;

      final outcome = await recorder.router.handle(_payload(), NotificationAction.allowOnceId);

      expect(outcome, NotificationActionOutcome.dropped);
      expect(recorder.responses, hasLength(1));
      expect(recorder.opened, isEmpty);
    });

    test('retries an unresolved device inside the bound and sends once', () {
      fakeAsync((async) {
        final base = _now;
        var agentsKnown = false;
        var sends = 0;
        NotificationActionOutcome? outcome;
        final router = NotificationActionRouter(
          readPendingAsk: (sessionId, {deviceId}) => _request(),
          openSession: (payload) async => false,
          openVerifiedSession: (payload) async => false,
          respondToAsk: (request, intent, payload) async {
            if (!agentsKnown) return false;
            sends++;
            return true;
          },
          waitTimeout: const Duration(seconds: 15),
          clock: () => base.add(async.elapsed),
        );

        unawaited(
          router.handle(_payload(), NotificationAction.allowOnceId).then((value) => outcome = value),
        );
        async.flushMicrotasks();
        expect(outcome, isNull);

        async.elapse(const Duration(seconds: 10));
        agentsKnown = true;
        async.elapse(const Duration(milliseconds: 300));
        async.flushMicrotasks();

        expect(outcome, NotificationActionOutcome.responded);
        expect(sends, 1);
      });
    });

    test('retries a failed answer inside the bound and sends it once', () {
      fakeAsync((async) {
        final base = _now;
        var attempts = 0;
        var sends = 0;
        var opened = 0;
        Object? failure;
        NotificationActionOutcome? outcome;
        final router = NotificationActionRouter(
          readPendingAsk: (sessionId, {deviceId}) => _request(),
          openSession: (payload) async => opened++ > -1,
          openVerifiedSession: (payload) async => false,
          respondToAsk: (request, intent, payload) async {
            attempts++;
            if (attempts < 3) throw StateError('offline');
            sends++;
            return true;
          },
          waitTimeout: const Duration(seconds: 15),
          clock: () => base.add(async.elapsed),
        );

        unawaited(
          router
              .handle(_payload(), NotificationAction.allowOnceId)
              .then((value) => outcome = value)
              .catchError((Object error) {
                failure = error;
                return NotificationActionOutcome.dropped;
              }),
        );
        async.flushMicrotasks();
        expect(outcome, isNull);
        expect(failure, isNull);

        async.elapse(const Duration(milliseconds: 600));
        async.flushMicrotasks();

        expect(failure, isNull);
        expect(outcome, NotificationActionOutcome.responded);
        expect(attempts, 3);
        expect(sends, 1);
        expect(opened, 0);
      });
    });

    test('waits for the connection for up to the bound and then sends once', () {
      fakeAsync((async) {
        final base = _now;
        var connected = false;
        var sends = 0;
        Object? failure;
        NotificationActionOutcome? outcome;
        final router = NotificationActionRouter(
          readPendingAsk: (sessionId, {deviceId}) => _request(),
          openSession: (payload) async => false,
          openVerifiedSession: (payload) async => false,
          respondToAsk: (request, intent, payload) async {
            if (!connected) throw StateError('offline');
            sends++;
            return true;
          },
          waitTimeout: const Duration(seconds: 15),
          clock: () => base.add(async.elapsed),
        );

        unawaited(
          router
              .handle(_payload(), NotificationAction.allowOnceId)
              .then((value) => outcome = value)
              .catchError((Object error) {
                failure = error;
                return NotificationActionOutcome.dropped;
              }),
        );
        async.flushMicrotasks();
        expect(outcome, isNull);

        async.elapse(const Duration(seconds: 9));
        connected = true;
        async.elapse(const Duration(milliseconds: 300));
        async.flushMicrotasks();

        expect(failure, isNull);
        expect(outcome, NotificationActionOutcome.responded);
        expect(sends, 1);
      });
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
}
