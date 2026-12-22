// Plan 174f — how this device's notification choices reach the Agent.
//
// The declaration rides the Client's own authenticated registration envelope,
// the same one that carries identity, platform family, and locale. These tests
// pin the envelope shape so the Agent-side parser and the Client-side writer
// cannot drift, and they pin that the payload carries no choice the relay would
// have to read.

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/auth/domain/client_instance_identity.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_kind.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_preferences.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_urgency.dart';
import 'package:sanad_client/infrastructure/socket/socket_connection_controller.dart';
import 'package:socket_io_client/socket_io_client.dart' as socket_io;

const String _instanceId = '3b0f3a52-5c6f-4a1c-8c14-2f2f0e6f9a10';

final class _FakeCloudSocket implements socket_io.Socket {
  final listeners = <String, List<Function>>{};
  final emitted = <(String, dynamic)>[];

  @override
  Function() on(String event, Function fn) {
    listeners.putIfAbsent(event, () => []).add(fn);
    return () {};
  }

  @override
  socket_io.Socket onAny(dynamic Function(String, dynamic) handler) => this;

  Function() onConnect(dynamic Function(dynamic) handler) => on('connect', handler);

  Function() onDisconnect(dynamic Function(dynamic) handler) => on('disconnect', handler);

  @override
  socket_io.Socket connect() {
    for (final fn in List<Function>.from(listeners['connect'] ?? const [])) {
      fn(null);
    }
    return this;
  }

  @override
  void emit(String event, [dynamic data]) {
    emitted.add((event, data));
  }

  void receive(String event, dynamic data) {
    for (final fn in List<Function>.from(listeners[event] ?? const [])) {
      fn(data);
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

SocketConnectionController _controller({
  Map<String, dynamic>? Function()? declaration,
  String? Function()? locale,
  bool Function()? notificationCapable,
}) {
  return SocketConnectionController.local(
    url: 'ws://127.0.0.1:58085/ws',
    hardwareId: 'hw-1',
    clientInstanceId: _instanceId,
    clientMetadata: const ClientDisplayMetadata(
      clientKind: 'desktop',
      platformFamily: 'macos',
      osFamily: 'macos',
      appVersion: '1.0.0',
    ),
    notificationDeclaration: declaration,
    notificationLocale: locale,
    notificationCapable: notificationCapable,
  );
}

void main() {
  test('the registration envelope carries this device declaration', () {
    final preferences = const NotificationPreferences()
        .withKind(NotificationKind.failed, false)
        .withKindUrgency(NotificationKind.completed, NotificationUrgency.normal);

    final envelope = _controller(
      declaration: preferences.toAgentDeclaration,
      locale: () => 'ar',
      notificationCapable: () => true,
    ).localHelloEnvelope();

    expect(envelope, isNotNull);
    expect(envelope!['type'], 'client.hello');
    expect(envelope['protocol'], 'sanad.identity_presence');
    expect(envelope['client_instance_id'], _instanceId);
    expect(envelope['locale'], 'ar');
    expect(envelope['notification_capable'], isTrue);
    expect(envelope['notifications'], <String, dynamic>{
      'enabled': true,
      'kinds': <String, String>{'failed': 'off', 'completed': 'normal'},
    });
  });

  test('an untouched device registers the product default', () {
    final envelope = _controller(
      declaration: const NotificationPreferences().toAgentDeclaration,
    ).localHelloEnvelope();

    expect(envelope!['notifications'], <String, dynamic>{
      'enabled': true,
      'kinds': <String, String>{},
    });
  });

  test('a Client with no declaration omits the field rather than inventing one', () {
    final envelope = _controller().localHelloEnvelope();

    expect(envelope, isNotNull);
    expect(envelope!.containsKey('notifications'), isFalse);
  });

  test('a Client with no instance identity registers nothing', () {
    final controller = SocketConnectionController.local(
      url: 'ws://127.0.0.1:58085/ws',
      hardwareId: 'hw-1',
      notificationDeclaration: const NotificationPreferences().toAgentDeclaration,
    );

    expect(controller.localHelloEnvelope(), isNull);
  });

  test('the declaration is read at registration time, not captured at boot', () {
    var preferences = const NotificationPreferences();
    final controller = _controller(declaration: () => preferences.toAgentDeclaration());

    expect(controller.localHelloEnvelope()!['notifications'], <String, dynamic>{
      'enabled': true,
      'kinds': <String, String>{},
    });

    preferences = preferences.withKind(NotificationKind.blocked, false);

    expect(controller.localHelloEnvelope()!['notifications'], <String, dynamic>{
      'enabled': true,
      'kinds': <String, String>{'blocked': 'off'},
    });
  });

  test('publishing while disconnected sends nothing and throws nothing', () {
    final controller = _controller(
      declaration: const NotificationPreferences().toAgentDeclaration,
    );

    expect(controller.publishNotificationPreferences, returnsNormally);
  });

  test('publishing while cloud-ready re-emits app_authenticate with updated preferences', () async {
    var preferences = const NotificationPreferences();
    final socket = _FakeCloudSocket();
    final controller = SocketConnectionController(
      url: 'https://example.invalid',
      hardwareId: 'hw-1',
      clientInstanceId: _instanceId,
      startToken: 'tok-1',
      notificationDeclaration: () => preferences.toAgentDeclaration(),
      notificationLocale: () => 'ar',
      notificationCapable: () => true,
      cloudSocketFactory: (_, _) => socket,
    );
    addTearDown(controller.dispose);

    final ready = controller.connect();
    socket.receive('auth_success', <String, dynamic>{'user_id': 'u1'});
    await ready;
    expect(socket.emitted.where((e) => e.$1 == 'app_authenticate'), hasLength(1));

    preferences = preferences.withKind(NotificationKind.failed, false);
    controller.publishNotificationPreferences();

    final auths = socket.emitted.where((e) => e.$1 == 'app_authenticate').toList();
    expect(auths, hasLength(2));
    final second = auths.last.$2 as Map<String, dynamic>;
    expect(second['locale'], 'ar');
    expect(second['notification_capable'], isTrue);
    expect(second['notifications'], <String, dynamic>{
      'enabled': true,
      'kinds': <String, String>{'failed': 'off'},
    });
  });
}
