import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:socket_io_client/socket_io_client.dart' as socket_io;

import 'package:sanad_client/infrastructure/socket/socket_connection_controller.dart';

/// A cloud socket whose handshake outcome the test drives explicitly.
///
/// The controller only needs the event surface, so every other member resolves
/// through [noSuchMethod].
final class _FakeCloudSocket implements socket_io.Socket {
  final listeners = <String, List<Function>>{};
  final emitted = <(String, dynamic)>[];
  bool isConnected = false;

  @override
  Function() on(String event, Function fn) {
    listeners.putIfAbsent(event, () => []).add(fn);
    return () {};
  }

  @override
  socket_io.Socket onAny(dynamic Function(String, dynamic) handler) => this;

  @override
  socket_io.Socket off(String event, [Function? fn]) {
    if (fn == null) {
      listeners.remove(event);
    } else {
      listeners[event]?.remove(fn);
      if (listeners[event]?.isEmpty ?? false) listeners.remove(event);
    }
    return this;
  }

  @override
  void emit(String event, [dynamic data]) {
    emitted.add((event, data));
  }

  void receive(String event, dynamic data) {
    for (final listener in List<Function>.from(
      listeners[event] ?? const <Function>[],
    )) {
      Function.apply(listener, [data]);
    }
  }

  @override
  socket_io.Socket connect() {
    isConnected = true;
    scheduleMicrotask(() => receive('connect', null));
    return this;
  }

  @override
  socket_io.Socket disconnect() {
    if (!isConnected) return this;
    isConnected = false;
    receive('disconnect', 'io client disconnect');
    return this;
  }

  @override
  socket_io.Socket dispose() {
    disconnect();
    listeners.clear();
    return this;
  }

  @override
  bool get connected => isConnected;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Future<void> _pump() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

void main() {
  group('SocketConnectionController access-token revision', () {
    late List<_FakeCloudSocket> sockets;
    late SocketConnectionController controller;
    late List<Map<String, dynamic>> failures;

    setUp(() {
      sockets = <_FakeCloudSocket>[];
      failures = <Map<String, dynamic>>[];
      controller = SocketConnectionController(
        url: 'http://localhost:8000',
        hardwareId: 'hw-1',
        startToken: 'token-1',
        cloudSocketFactory: (url, options) {
          final socket = _FakeCloudSocket();
          sockets.add(socket);
          return socket;
        },
      );
      controller.onAuthFailure.listen(failures.add);
    });

    tearDown(() {
      controller.dispose();
    });

    test('replaces an in-flight handshake after the credential is rotated', () async {
      final first = controller.connect();
      await _pump();
      expect(sockets, hasLength(1));

      // The Portal rotated the access credential while the handshake was still
      // authenticating, so the attempt in flight can only be rejected.
      controller.setAccessToken('token-2');
      final reconnecting = controller.reconnect();
      await _pump();

      sockets.first.receive('auth_error', {'message': 'Invalid token'});
      await first;
      await _pump();

      expect(failures.single['stale'], isTrue);
      expect(controller.lifecycleState, isNot(SocketLifecycleState.authFailed));
      expect(sockets, hasLength(2), reason: 'the stale attempt is replaced');
      expect(controller.isReady, isFalse);

      sockets.last.receive('auth_success', <String, dynamic>{'status': 'ok'});
      await reconnecting;

      expect(controller.isReady, isTrue);
      expect(controller.lifecycleState, SocketLifecycleState.ready);
    });

    test(
      'reuses an in-flight attempt built from the current credential',
      () async {
        final first = controller.connect();
        await _pump();

        final resumed = controller.reconnect();
        await _pump();
        expect(sockets, hasLength(1));

        sockets.first.receive('auth_success', <String, dynamic>{
          'status': 'ok',
        });
        await Future.wait([first, resumed]);
        expect(await resumed, isFalse);

        expect(sockets, hasLength(1));
        expect(controller.isReady, isTrue);
      },
    );

    test(
      'keeps a live connection that already carries the current credential',
      () async {
        final first = controller.connect();
        await _pump();
        sockets.first.receive('auth_success', <String, dynamic>{
          'status': 'ok',
        });
        await first;

        expect(await controller.reconnect(), isTrue);

        expect(sockets, hasLength(1));
        expect(controller.isReady, isTrue);
      },
    );

    test(
      're-handshakes a live connection once the credential is rotated',
      () async {
        final first = controller.connect();
        await _pump();
        sockets.first.receive('auth_success', <String, dynamic>{
          'status': 'ok',
        });
        await first;

        controller.setAccessToken('token-2');
        final reconnecting = controller.reconnect();
        await _pump();
        expect(sockets, hasLength(2));

        sockets.last.receive('auth_success', <String, dynamic>{'status': 'ok'});
        expect(await reconnecting, isFalse);

        expect(controller.isReady, isTrue);
        expect(controller.lifecycleState, SocketLifecycleState.ready);
      },
    );

    test(
      'reports a rejection of the current credential as a real failure',
      () async {
        final first = controller.connect();
        await _pump();

        sockets.first.receive('auth_error', {'message': 'Invalid token'});

        await expectLater(first, throwsA(isA<StateError>()));
        expect(failures.single.containsKey('stale'), isFalse);
        expect(controller.lifecycleState, isNot(SocketLifecycleState.ready));
        expect(controller.isReady, isFalse);
      },
    );
  });
}
