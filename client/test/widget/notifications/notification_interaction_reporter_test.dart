import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/notifications/application/notification_presence_store.dart';
import 'package:sanad_client/features/notifications/application/notification_seen_owner.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_collapse_key.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_deep_link.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_kind.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_payload.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_urgency.dart';
import 'package:sanad_client/features/notifications/presentation/notification_interaction_reporter.dart';

NotificationPayload _reply() {
  final kind = NotificationKind.completed;
  final collapseKey = NotificationCollapseKey.forAsk(
    sessionId: 's1',
    kind: kind,
  );
  return NotificationPayload(
    eventId: 'e1',
    kind: kind,
    urgency: NotificationUrgency.normal,
    deepLink: const NotificationDeepLink(sessionId: 's1', requestId: 'r1'),
    collapseKey: collapseKey,
    notificationId: NotificationCollapseKey.notificationId(collapseKey),
    relayCollapseKey: collapseKey,
    targetScope: NotificationTargetScope.clientInstance,
    targetClientInstanceId: 'local',
  );
}

void main() {
  testWidgets('pointer hover counts as desktop presence interaction', (tester) async {
    final store = NotificationPresenceStore()..setWindowVisible(true);
    store.reportConversationSurface(deviceId: 'd1', sessionId: 's1');
    store.reportConversationTail(true);
    final owner = NotificationSeenOwner(presence: store);
    await tester.pumpWidget(
      NotificationInteractionReporter(
        owner: owner,
        child: const SizedBox(width: 300, height: 300),
      ),
    );
    final payload = _reply();
    owner.registerItem(payload);
    expect(owner.sees(payload), isFalse);

    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: const Offset(10, 10));
    addTearDown(gesture.removePointer);
    await gesture.moveTo(const Offset(40, 40));
    await tester.pump();

    expect(owner.sees(payload), isTrue);
    owner.dispose();
    unawaited(store.dispose());
  });
}
