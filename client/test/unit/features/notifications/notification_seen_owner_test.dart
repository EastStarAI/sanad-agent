import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/notifications/application/notification_seen_owner.dart';
import 'package:sanad_client/features/notifications/application/notification_presence_store.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_deep_link.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_kind.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_payload.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_permission_status.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_preferences.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_urgency.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_collapse_key.dart';
import 'package:sanad_client/features/notifications/domain/services/notification_display_policy.dart';

class _Clock {
  DateTime now = DateTime.utc(2026, 1, 1, 12);
  DateTime call() => now;
}

NotificationPayload _item({
  String sessionId = 's1',
  String? requestId = 'r1',
  String eventId = 'e1',
  String kind = 'completed',
}) {
  final parsedKind = NotificationKind.fromWire(kind)!;
  final collapseKey = NotificationCollapseKey.forAsk(
    sessionId: sessionId,
    kind: parsedKind,
  );
  return NotificationPayload(
    eventId: eventId,
    kind: parsedKind,
    urgency: NotificationUrgency.normal,
    deepLink: NotificationDeepLink(sessionId: sessionId, requestId: requestId),
    collapseKey: collapseKey,
    notificationId: NotificationCollapseKey.notificationId(collapseKey),
    relayCollapseKey: collapseKey,
    targetScope: NotificationTargetScope.clientInstance,
    targetClientInstanceId: 'local',
  );
}

void main() {
  group('NotificationSeenOwner', () {
    late NotificationPresenceStore store;
    late _Clock clock;
    late List<(NotificationSeenItem, bool)> seenReports;
    late int deviceUsedReports;
    late NotificationSeenOwner owner;

    void build({bool isPhone = false}) {
      store = NotificationPresenceStore();
      clock = _Clock();
      seenReports = [];
      deviceUsedReports = 0;
      owner = NotificationSeenOwner(
        presence: store,
        isPhone: isPhone,
        clock: clock.call,
        onSeenChanged: (item, seen) => seenReports.add((item, seen)),
        onDeviceUsed: (_) => deviceUsedReports += 1,
      );
    }

    void showConversation({bool atEnd = true, Set<String> asks = const {}}) {
      store.setWindowVisible(true);
      store.reportConversationSurface(deviceId: 'd1', sessionId: 's1');
      store.reportConversationTail(atEnd);
      store.reportVisibleAskCards(asks);
      owner.refresh();
    }

    tearDown(() {
      owner.dispose();
      unawaited(store.dispose());
    });

    test('section 6 table: which local states see a delivered item', () {
      // One row per client-observable state from the policy table.
      final cases = <({String name, bool phone, String session, bool visible, bool atEnd, bool interact, bool sees})>[
        (name: 'watching reply', phone: false, session: 's1', visible: true, atEnd: true, interact: true, sees: true),
        (name: 'phone locked', phone: true, session: 's1', visible: false, atEnd: true, interact: false, sees: false),
        (
          name: 'another conversation',
          phone: false,
          session: 's2',
          visible: true,
          atEnd: true,
          interact: true,
          sees: false,
        ),
        (
          name: 'desktop open unattended >1m',
          phone: false,
          session: 's1',
          visible: true,
          atEnd: true,
          interact: true,
          sees: false,
        ),
        (
          name: 'desktop scrolled up',
          phone: false,
          session: 's1',
          visible: true,
          atEnd: false,
          interact: true,
          sees: false,
        ),
        (
          name: 'phone watching conversation',
          phone: true,
          session: 's1',
          visible: true,
          atEnd: true,
          interact: false,
          sees: true,
        ),
      ];

      for (final entry in cases) {
        fakeAsync((async) {
          build(isPhone: entry.phone);
          if (entry.interact) owner.recordInteraction();
          if (entry.name == 'desktop open unattended >1m') {
            clock.now = clock.now.add(const Duration(minutes: 2));
            async.elapse(const Duration(minutes: 2));
          }
          store.setWindowVisible(entry.visible);
          store.reportConversationSurface(deviceId: 'd1', sessionId: entry.session);
          store.reportConversationTail(entry.atEnd);
          async.flushMicrotasks();

          owner.registerItem(_item());
          async.flushMicrotasks();

          expect(owner.sees(_item()), entry.sees, reason: entry.name);
          expect(
            seenReports,
            entry.sees ? hasLength(1) : isEmpty,
            reason: entry.name,
          );
          if (entry.sees) expect(seenReports.single.$2, isTrue, reason: entry.name);
          owner.dispose();
          unawaited(store.dispose());
        });
      }
    });

    test('restore without action does not count as seen by itself', () {
      fakeAsync((async) {
        build();
        showConversation();
        store.setWindowVisible(false);
        async.flushMicrotasks();
        owner.registerItem(_item());
        async.flushMicrotasks();

        // Restoring the window re-presents the old surface without an action.
        store.setWindowVisible(true);
        async.flushMicrotasks();
        owner.refresh();

        expect(owner.sees(_item()), isFalse);
        expect(seenReports, isEmpty);
        expect(deviceUsedReports, 0);
      });
    });

    test('scrolled-up reply becomes seen when the user returns to the end', () {
      fakeAsync((async) {
        build();
        owner.recordInteraction();
        showConversation(atEnd: false);
        owner.registerItem(_item());
        async.flushMicrotasks();
        expect(seenReports, isEmpty);

        store.reportConversationTail(true);
        async.flushMicrotasks();
        expect(seenReports, hasLength(1));
        expect(seenReports.single.$2, isTrue);
        expect(owner.sees(_item()), isTrue);
      });
    });

    test('desktop presence expires after one minute and reports no longer seen once', () {
      fakeAsync((async) {
        build();
        owner.recordInteraction();
        showConversation(asks: {'r1'});
        final ask = _item(kind: 'permission_request');
        owner.registerItem(ask);
        async.flushMicrotasks();
        expect(seenReports, hasLength(1));
        expect(deviceUsedReports, 1);

        clock.now = clock.now.add(const Duration(minutes: 1));
        async.elapse(const Duration(minutes: 1));
        owner.refresh();

        expect(owner.sees(ask), isFalse);
        expect(seenReports, hasLength(2));
        expect(seenReports.last.$2, isFalse);
        owner.refresh();
        expect(seenReports, hasLength(2), reason: 'reports only changes');
      });
    });

    test('a reply ends at seen and never reports no-longer-seen', () {
      fakeAsync((async) {
        build();
        owner.recordInteraction();
        showConversation();
        owner.registerItem(_item());
        async.flushMicrotasks();
        expect(seenReports.map((r) => r.$2), [true]);

        store.setWindowVisible(false);
        async.flushMicrotasks();
        store.setWindowVisible(true);
        async.flushMicrotasks();
        expect(seenReports.map((r) => r.$2), [true]);
      });
    });

    test('ask seen holds, leaving reports no longer seen, and returning reports seen again', () {
      fakeAsync((async) {
        build();
        owner.recordInteraction();
        showConversation(asks: {'r1'});
        final ask = _item(kind: 'permission_request');
        owner.registerItem(ask);
        async.flushMicrotasks();
        expect(seenReports.map((r) => r.$2), [true]);

        store.reportVisibleAskCards(const {});
        async.flushMicrotasks();
        expect(seenReports.map((r) => r.$2), [true, false]);

        store.reportVisibleAskCards({'r1'});
        async.flushMicrotasks();
        expect(seenReports.map((r) => r.$2), [true, false, true]);

        owner.removeItem(sessionId: 's1', requestId: 'r1', kind: 'permission_request');
        async.flushMicrotasks();
        store.reportVisibleAskCards(const {});
        async.flushMicrotasks();
        expect(seenReports, hasLength(3), reason: 'an ended ask reports nothing more');
      });
    });

    test('ask hidden behind a scroll position is not seen until its card is visible', () {
      fakeAsync((async) {
        build();
        owner.recordInteraction();
        showConversation(atEnd: true, asks: const {});
        final ask = _item(kind: 'permission_request');
        owner.registerItem(ask);
        async.flushMicrotasks();
        expect(owner.sees(ask), isFalse);
        expect(seenReports, isEmpty);
      });
    });

    test('phone presence is automatic while the app is visibly in front', () {
      fakeAsync((async) {
        build(isPhone: true);
        showConversation();
        owner.registerItem(_item());
        async.flushMicrotasks();
        expect(owner.sees(_item()), isTrue);
        expect(seenReports.single.$2, isTrue);

        clock.now = clock.now.add(const Duration(minutes: 5));
        async.elapse(const Duration(minutes: 5));
        expect(owner.sees(_item()), isTrue, reason: 'phones have no presence proof timer');
      });
    });

    test('device_used is reported for explicit actions and returning after a minute only', () {
      fakeAsync((async) {
        build();
        showConversation();
        expect(deviceUsedReports, 0);

        owner.recordDeviceUsed();
        expect(deviceUsedReports, 1);
        expect(owner.sees(_item()), isTrue, reason: 'opening or sending is present');

        owner.recordInteraction();
        expect(deviceUsedReports, 1, reason: 'no raw activity report while already present');

        clock.now = clock.now.add(const Duration(seconds: 61));
        async.elapse(const Duration(seconds: 61));
        owner.recordInteraction();
        expect(deviceUsedReports, 2, reason: 'interacting after being away reports device used');

        owner.recordInteraction();
        expect(deviceUsedReports, 2);
      });
    });

    test('explicit device-used reports always, even back to back', () {
      fakeAsync((async) {
        build();
        owner.recordDeviceUsed();
        owner.recordDeviceUsed();
        expect(deviceUsedReports, 2);
      });
    });

    test('plain interaction reports again after another device may have been used', () {
      fakeAsync((async) {
        build();
        owner.recordDeviceUsed();
        expect(deviceUsedReports, 1);

        // The phone used Sanad: the Agent tells this Client another device may
        // now be last used, so the local throttle must reset for the next
        // interaction even within the presence-proof minute.
        clock.now = clock.now.add(const Duration(seconds: 10));
        owner.noteOtherDeviceUsed();
        owner.recordInteraction();
        expect(deviceUsedReports, 2);
        owner.recordInteraction();
        expect(deviceUsedReports, 2, reason: 'still throttled after the fresh report');
      });
    });

    test('presence store explicit use signal reaches the owner and always reports', () {
      fakeAsync((async) {
        build();
        store.requestDeviceUsed();
        store.requestDeviceUsed();
        async.flushMicrotasks();
        expect(deviceUsedReports, 2);
      });
    });

    test('local display policy uses the owner answer instead of a second rule', () {
      for (final unattended in [false, true]) {
        build();
        showConversation();
        if (!unattended) owner.recordInteraction();
        if (unattended) owner.refresh();
        final payload = _item();
        owner.registerItem(payload);

        final decision = NotificationDisplayPolicy.decide(
          payload: payload,
          alreadyProcessed: false,
          preferences: const NotificationPreferences(),
          permission: NotificationPermissionStatus.granted,
          quietWindowOpen: false,
          presence: store.presence,
          now: clock.now,
          seenByUser: owner.sees(payload),
        );

        expect(
          decision.outcome,
          unattended ? NotificationDisplayOutcome.display : NotificationDisplayOutcome.suppressedOnScreen,
          reason: unattended ? 'unattended desktop still alerts' : 'watching conversation stays silent',
        );
        owner.dispose();
        unawaited(store.dispose());
      }
    });
  });
}
