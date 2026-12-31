import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/notifications/application/notification_policy_reporter.dart';
import 'package:sanad_client/features/notifications/application/notification_seen_owner.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_kind.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_presence.dart';
import '../../../helpers/fake_conversation_repository.dart';

class _FakeCoordinator extends Fake implements DeviceConnectionCoordinator {
  final changesController = StreamController<void>.broadcast();
  bool ready = false;

  @override
  Stream<void> get changes => changesController.stream;

  @override
  bool isTransportReadyForAgent(DeviceConfig agent) => ready;

  void emitChange() => changesController.add(null);
}

class _FakeCapabilities extends Fake implements DeviceCapabilitiesStore {
  final controller = StreamController<Map<String, Capability>>.broadcast();
  final Map<String, Capability> cached = {};

  @override
  Map<String, Capability> get capabilitiesByAgentId => Map.unmodifiable(cached);

  @override
  Capability getForAgent(String deviceId) => cached[deviceId] ?? const Capability();

  @override
  Future<Capability> ensureFreshForAgent(DeviceConfig agent, {bool force = false}) async =>
      cached[agent.id] ?? const Capability();

  @override
  Stream<Map<String, Capability>> get onUpdate => controller.stream;
}

void main() {
  late _FakeCoordinator coordinator;
  late _FakeCapabilities capabilities;
  late FakeConversationRepository conversations;
  late NotificationPolicyReporter reporter;
  final agent = DeviceConfig(id: 'agent-1', name: 'Agent');
  final item = const NotificationSeenItem(
    sessionId: 's1',
    kind: NotificationKind.permissionRequest,
    requestId: 'r1',
    eventId: 'e1',
  );

  void build() {
    coordinator = _FakeCoordinator();
    capabilities = _FakeCapabilities();
    conversations = FakeConversationRepository();
    reporter = NotificationPolicyReporter(
      conversations: conversations,
      readDevices: () => [agent],
      activeDeviceId: () => agent.id,
      sessionIdsForDevice: (deviceId) => deviceId == agent.id ? {'s1'} : const {},
      coordinator: coordinator,
      readPresence: () => const NotificationPresence(),
      isMounted: () => true,
      capabilities: capabilities,
    );
  }

  tearDown(() {
    reporter.dispose();
    unawaited(coordinator.changesController.close());
    unawaited(capabilities.controller.close());
  });

  test('a seen report waits for the socket and is sent once when ready', () {
    fakeAsync((async) {
      build();
      capabilities.cached[agent.id] = const Capability(supportsNotificationPolicy: true);
      reporter.isStillSeen = (_) => true;

      unawaited(reporter.reportItemSeen(item, true));
      async.flushMicrotasks();
      expect(conversations.reportedSeenItems, isEmpty);

      coordinator.ready = true;
      coordinator.emitChange();
      async.flushMicrotasks();
      expect(conversations.reportedSeenItems, hasLength(1));
      expect(conversations.reportedSeenItems.single.seen, isTrue);

      coordinator.emitChange();
      async.flushMicrotasks();
      expect(conversations.reportedSeenItems, hasLength(1), reason: 'sent once');
    });
  });

  test('a seen report waits for capability readiness and drops when no longer seen', () {
    fakeAsync((async) {
      build();
      coordinator.ready = true;
      reporter.isStillSeen = (_) => true;

      unawaited(reporter.reportItemSeen(item, true));
      async.flushMicrotasks();
      expect(conversations.reportedSeenItems, isEmpty);

      capabilities.cached[agent.id] = const Capability(supportsNotificationPolicy: true);
      capabilities.controller.add(Map.unmodifiable(capabilities.cached));
      async.flushMicrotasks();
      expect(conversations.reportedSeenItems, hasLength(1));

      coordinator.ready = false;
      unawaited(
        reporter.reportItemSeen(
          const NotificationSeenItem(
            sessionId: 's1',
            kind: NotificationKind.permissionRequest,
            requestId: 'r2',
            eventId: 'e2',
          ),
          true,
        ),
      );
      async.flushMicrotasks();
      reporter.isStillSeen = (_) => false;
      coordinator.ready = true;
      coordinator.emitChange();
      async.flushMicrotasks();
      expect(conversations.reportedSeenItems, hasLength(1), reason: 'no longer seen');
    });
  });
}
