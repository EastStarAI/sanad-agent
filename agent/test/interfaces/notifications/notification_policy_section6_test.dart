import 'package:sanad_agent/interfaces/models/delivery/models.dart';
import 'package:sanad_agent/interfaces/notifications/client_instance_profiles.dart';
import 'package:sanad_agent/interfaces/notifications/notification_ask.dart';
import 'package:sanad_agent/interfaces/notifications/notification_dispatcher.dart';
import 'package:sanad_agent/interfaces/notifications/notification_kind.dart';
import 'package:sanad_agent/interfaces/notifications/notification_payload.dart';
import 'package:sanad_agent/interfaces/notifications/notification_policy_constants.dart';
import 'package:sanad_agent/interfaces/notifications/notification_presence.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:test/test.dart';

const _desktopId = '11111111-1111-4111-8111-111111111111';
const _phoneId = '22222222-2222-4222-8222-222222222222';

final class _Timer implements NotificationTimer {
  _Timer(this.delay, this.onFire);
  final Duration delay;
  final void Function() onFire;
  bool cancelled = false;
  bool fired = false;

  @override
  void cancel() => cancelled = true;
}

final class _Timers {
  final List<_Timer> started = [];

  NotificationTimer create(Duration delay, void Function() onFire) {
    final timer = _Timer(delay, onFire);
    started.add(timer);
    return timer;
  }

  void fireEscalation() {
    for (final timer in started.where(
      (t) => t.delay == NotificationPolicyConstants.escalationStep,
    )) {
      if (timer.cancelled || timer.fired) continue;
      timer.fired = true;
      timer.onFire();
    }
  }
}

/// One simulated Client device. Its local visibility rules mirror the Client
/// seen owner: in front, on screen, and present (desktop interaction / phone
/// unlock). It answers silent Agent visibility questions and reports seen
/// transitions like the real Client owner.
final class _Device {
  _Device({
    required this.id,
    required this.phone,
    required this.canNotify,
  });

  final String id;
  final bool phone;
  final bool canNotify;
  bool attached = true;
  bool windowVisible = true;
  String? sessionId = 'session-1';
  bool atEnd = true;
  bool present = true;
  Set<String> asks = <String>{};

  bool sees(NotificationKind kind, String? requestId) {
    if (!attached || !windowVisible || sessionId != 'session-1') return false;
    if (!phone && !present) return false;
    if (kind.isAsk) {
      return requestId != null && requestId.isNotEmpty && asks.contains(requestId);
    }
    return atEnd;
  }
}

final class _Presence implements NotificationTargetPresence {
  _Presence(this.devices);
  final List<_Device> devices;

  @override
  bool isInstanceAttached(String clientInstanceId) {
    final id = clientInstanceId.toLowerCase();
    return devices.any((device) => device.attached && device.id == id);
  }
}

final class _FlowHarness {
  _FlowHarness() {
    desktop = _Device(id: _desktopId, phone: false, canNotify: true);
    phone = _Device(id: _phoneId, phone: true, canNotify: true)
      ..windowVisible = false;
    devices = [desktop, phone];
    presence = _Presence(devices);
    dispatcher = NotificationDispatcher(
      sink: (instruction) {
        instructions.add(instruction);
        _autoAnswerVisibility(instruction);
      },
      presence: presence,
      profiles: profiles,
      sessionTitle: (_) => 'Fix the build',
      timerFactory: timers.create,
      now: () => DateTime.utc(2026, 12, 30, 10),
      notificationsEnabled: (_) => true,
    );
    for (final device in devices) {
      profiles.registerFromHello({
        'client_instance_id': device.id,
        'capabilities': device.canNotify ? const ['notification_policy_v1'] : const [],
        'metadata': {'platform_family': device.phone ? 'ios' : 'macos'},
      });
    }
  }

  late final _Device desktop;
  late final _Device phone;
  late final List<_Device> devices;
  late final _Presence presence;
  late final NotificationDispatcher dispatcher;
  final ClientInstanceProfiles profiles = ClientInstanceProfiles();
  final _Timers timers = _Timers();
  final List<NotificationInstructionMessage> instructions = [];

  List<NotificationInstructionMessage> get dispatches => instructions
      .where((item) => item.eventType == CanonicalEventTypes.notificationDispatch)
      .toList(growable: false);

  List<NotificationInstructionMessage> get withdrawals => instructions
      .where((item) => item.eventType == CanonicalEventTypes.notificationWithdraw)
      .toList(growable: false);

  List<String> get steps => [
    for (final dispatch in dispatches)
      (dispatch.payload[NotificationWire.payloadKey] as Map)['step'].toString(),
  ];

  List<String> get targets => [
    for (final dispatch in dispatches)
      ((dispatch.payload[NotificationWire.payloadKey] as Map)['target'] as Map)['scope'].toString(),
  ];

  OriginContext originOf(_Device device) => OriginContext(
    platformFamily: PlatformFamily.sanadClient,
    transport: device.phone ? PlatformTransport.cloud : PlatformTransport.local,
    platformId: device.phone ? 'cloud' : 'local-daemon',
    sessionId: 'session-1',
    clientInstanceId: device.id,
  );

  void _autoAnswerVisibility(NotificationInstructionMessage instruction) {
    if (instruction.eventType != CanonicalEventTypes.notificationVisibilityCheck) {
      return;
    }
    final queryId = instruction.payload['query_id']?.toString() ?? '';
    final kind = NotificationKind.tryParse(instruction.payload['kind']);
    final requestId = instruction.payload['request_id']?.toString();
    if (queryId.isEmpty || kind == null) return;
    for (final device in devices) {
      if (!device.attached) continue;
      dispatcher.onVisibilityAnswer(
        queryId: queryId,
        clientInstanceId: device.id,
        seen: device.sees(kind, requestId),
      );
    }
  }

  void fireEscalation() => timers.fireEscalation();
}

NotificationAsk _result() => const NotificationAsk(
  sessionId: 'session-1',
  requestId: 'result-1',
  eventId: 'evt-result-1',
  kind: NotificationKind.completed,
  excerpt: '',
);

NotificationAsk _ask() => const NotificationAsk(
  sessionId: 'session-1',
  requestId: 'ask-1',
  eventId: 'evt-ask-1',
  kind: NotificationKind.permissionRequest,
  excerpt: 'shell_execute: git status',
);

void main() {
  group('section 6 end-to-end table with two simulated devices', () {
    final rows = <
      ({
        String name,
        void Function(_FlowHarness h) run,
        List<String> steps,
        List<String> targets,
        int withdrawals,
      })
    >[
      (
        name: 'Watching the reply finish: nothing anywhere',
        run: (h) {
          h.dispatcher.onDeviceUsed(h.desktop.id);
          h.dispatcher.onResultCreated(
            result: _result(),
            origin: h.originOf(h.desktop),
          );
        },
        steps: const [],
        targets: const [],
        withdrawals: 0,
      ),
      (
        name: 'Window minimized or another conversation: first device at once, others after 90s',
        run: (h) {
          h.dispatcher.onDeviceUsed(h.desktop.id);
          h.desktop.windowVisible = false;
          h.dispatcher.onResultCreated(
            result: _result(),
            origin: h.originOf(h.desktop),
          );
        },
        steps: const ['origin', 'escalation'],
        targets: const ['client_instance', 'account'],
        withdrawals: 0,
      ),
      (
        name: 'Desktop open unattended over a minute: desktop at once, others after 90s',
        run: (h) {
          h.dispatcher.onDeviceUsed(h.desktop.id);
          h.desktop.present = false;
          h.dispatcher.onResultCreated(
            result: _result(),
            origin: h.originOf(h.desktop),
          );
        },
        steps: const ['origin', 'escalation'],
        targets: const ['client_instance', 'account'],
        withdrawals: 0,
      ),
      (
        name: 'Scrolled up: that device at once, seen when the end is reached',
        run: (h) {
          h.dispatcher.onDeviceUsed(h.desktop.id);
          h.desktop.atEnd = false;
          h.dispatcher.onResultCreated(
            result: _result(),
            origin: h.originOf(h.desktop),
          );
          h.desktop.atEnd = true;
          h.dispatcher.onItemSeen(
            sessionId: 'session-1',
            requestId: 'result-1',
            seen: true,
            clientInstanceId: h.desktop.id,
          );
        },
        steps: const ['origin'],
        targets: const ['client_instance'],
        withdrawals: 1,
      ),
      (
        name: 'Sent from phone while watching on desktop: nothing anywhere',
        run: (h) {
          h.dispatcher.onDeviceUsed(h.desktop.id);
          h.dispatcher.onResultCreated(
            result: _result(),
            origin: h.originOf(h.phone),
          );
        },
        steps: const [],
        targets: const [],
        withdrawals: 0,
      ),
      (
        name: 'Sent from phone while desktop uses another conversation: desktop at once, phone after 90s',
        run: (h) {
          h.dispatcher.onDeviceUsed(h.desktop.id);
          h.desktop.sessionId = 'other-session';
          h.dispatcher.onResultCreated(
            result: _result(),
            origin: h.originOf(h.phone),
          );
        },
        steps: const ['origin', 'escalation'],
        targets: const ['client_instance', 'account'],
        withdrawals: 0,
      ),
      (
        name: 'Sent from phone while sitting at idle desktop: phone first, desktop after 90s',
        run: (h) {
          h.dispatcher.onDeviceUsed(h.phone.id);
          h.desktop.present = false;
          h.dispatcher.onResultCreated(
            result: _result(),
            origin: h.originOf(h.phone),
          );
        },
        steps: const ['origin', 'escalation'],
        targets: const ['client_instance', 'client_instance'],
        withdrawals: 0,
      ),
      (
        name: 'Last used device closed or disconnected: all devices at once',
        run: (h) {
          h.dispatcher.onDeviceUsed(h.desktop.id);
          h.desktop.attached = false;
          h.dispatcher.onResultCreated(
            result: _result(),
            origin: h.originOf(h.phone),
          );
        },
        steps: const ['immediate'],
        targets: const ['account'],
        withdrawals: 0,
      ),
      (
        name: 'Question seen unanswered then user leaves: first device then others 90s later',
        run: (h) {
          h.dispatcher.onDeviceUsed(h.desktop.id);
          h.desktop.asks = {'ask-1'};
          h.dispatcher.onAskCreated(
            ask: _ask(),
            origin: h.originOf(h.desktop),
          );
          h.desktop.asks = <String>{};
          h.dispatcher.onItemSeen(
            sessionId: 'session-1',
            requestId: 'ask-1',
            seen: false,
            clientInstanceId: h.desktop.id,
          );
        },
        steps: const ['origin', 'escalation'],
        targets: const ['client_instance', 'account'],
        withdrawals: 0,
      ),
    ];

    for (final row in rows) {
      test(row.name, () {
        final h = _FlowHarness();
        addTearDown(h.dispatcher.dispose);

        row.run(h);
        h.fireEscalation();

        expect(h.steps, row.steps, reason: row.name);
        expect(h.targets, row.targets, reason: row.name);
        expect(h.withdrawals, hasLength(row.withdrawals), reason: row.name);
      });
    }
  });
}
