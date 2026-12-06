/// Admission, cancellation, deadline, and refusal-outcome coverage for
/// [HostedMediaRelayClient], the single lifetime-owned owner of hosted
/// conversation media.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:sanad_client/infrastructure/socket/hosted_conversation_media.dart';
import 'package:sanad_client/infrastructure/socket/sanad_socket_service.dart';

import '../../mocks/relay_socket.dart';

const _sessionId = 'session-a';
const _deviceId = 'remote-device';

final Uint8List _bytes = Uint8List.fromList([1, 2, 3, 4]);

/// One fetch whose outcome is captured as soon as it happens, so a test never
/// leaves a failing future without a listener.
final class _Tracked {
  _Tracked(Future<HostedConversationMedia> source) {
    source.then(
      (value) {
        media = value;
        done = true;
      },
      onError: (Object error) {
        failure = error;
        done = true;
      },
    ).ignore();
  }

  HostedConversationMedia? media;
  Object? failure;
  bool done = false;

  HostedMediaFailureKind? get kind => failure is HostedMediaFailure ? (failure! as HostedMediaFailure).kind : null;
}

Future<void> _until(bool Function() predicate) async {
  final limit = DateTime.now().add(const Duration(seconds: 3));
  while (!predicate()) {
    if (DateTime.now().isAfter(limit)) fail('condition was never reached');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

/// Advances zero fake time so queued microtasks run without moving the clock.
Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

void main() {
  late _Relay relay;

  tearDown(() => relay.dispose());

  String routeIdAt(int index) =>
      (relay.socket.emittedAll('conversation_media_fetch')[index] as Map)['route_id'] as String;

  List<String> fetchedMediaIds() => [
    for (final envelope in relay.socket.emittedAll('conversation_media_fetch'))
      (envelope as Map)['media_id'] as String,
  ];

  List<String> cancelledRouteIds() => [
    for (final envelope in relay.socket.emittedAll('conversation_media_cancel'))
      (envelope as Map)['route_id'] as String,
  ];

  _Tracked fetch(String mediaId, {String purpose = 'view', void Function(void Function())? registerCancel}) =>
      _Tracked(
        relay.client.fetchHostedConversationMedia(
          deviceId: _deviceId,
          sessionId: _sessionId,
          mediaId: mediaId,
          purpose: purpose,
          registerCancel: registerCancel,
        ),
      );

  Future<void> deliverRoute(String routeId) async {
    await relay.socket.receive('conversation_media_start', {
      'version': 'v1',
      'route_id': routeId,
      'session_id': _sessionId,
      'size_bytes': _bytes.length,
      'sha256': sha256.convert(_bytes).toString(),
      'mime_type': 'image/png',
      'chunk_count': 1,
    });
    await relay.socket.receive('conversation_media_chunk', {
      'version': 'v1',
      'route_id': routeId,
      'index': 0,
      'sha256': sha256.convert(_bytes).toString(),
      'data': _bytes,
    });
    await relay.socket.receive('conversation_media_complete', {
      'version': 'v1',
      'route_id': routeId,
    });
    await pumpEventQueue();
  }

  Future<void> refuseRoute(String routeId, String code) async {
    await relay.socket.receive('conversation_media_error', {
      'version': 'v1',
      'route_id': routeId,
      'error_code': code,
    });
    await pumpEventQueue();
  }

  group('bounded admission', () {
    test('five mixed requests keep at most two routes open and complete in FIFO order', () async {
      relay = _Relay();
      await relay.controller.connect();

      final loads = [
        fetch('media-1'),
        fetch('media-2', purpose: 'thumbnail'),
        fetch('media-3'),
        fetch('media-4', purpose: 'save'),
        fetch('media-5'),
      ];
      await pumpEventQueue();

      expect(
        relay.socket.emittedAll('conversation_media_fetch'),
        hasLength(2),
        reason: 'the relay admits two media streams; the rest wait',
      );

      for (var completed = 0; completed < loads.length; completed += 1) {
        await deliverRoute(routeIdAt(completed));
        final remaining = loads.length - completed - 1;
        expect(
          relay.socket.emittedAll('conversation_media_fetch').length,
          completed + 1 + remaining.clamp(0, 2),
          reason: 'each completed route admits at most one waiter',
        );
      }

      await _until(() => loads.every((load) => load.done));
      expect(loads.map((load) => load.failure), everyElement(isNull));
      expect([for (final load in loads) load.media!.bytes], everyElement(_bytes));
      expect(
        fetchedMediaIds(),
        ['media-1', 'media-2', 'media-3', 'media-4', 'media-5'],
        reason: 'permits are handed out in arrival order',
      );
      expect(relay.socket.emittedAll('conversation_media_cancel'), isEmpty);
    });

    testWidgets('a queued waiter is not charged for the time it spends waiting', (tester) async {
      relay = _Relay(routeTimeout: const Duration(milliseconds: 100));
      await relay.controller.connect();

      final holders = [fetch('media-1'), fetch('media-2')];
      final waiter = fetch('media-3');
      await _flush(tester);
      expect(fetchedMediaIds(), ['media-1', 'media-2']);

      // Both holders expire on their own deadline, which admits the waiter then.
      await tester.pump(const Duration(milliseconds: 101));
      await _flush(tester);
      expect(holders.map((holder) => holder.kind), everyElement(HostedMediaFailureKind.deadlineExceeded));
      expect(fetchedMediaIds(), ['media-1', 'media-2', 'media-3']);

      // Past the enqueue-time deadline but before the waiter's own deadline.
      await tester.pump(const Duration(milliseconds: 40));
      await _flush(tester);
      expect(waiter.done, isFalse, reason: 'queue time never counts against the route');

      await tester.pump(const Duration(milliseconds: 70));
      await _flush(tester);
      expect(waiter.kind, HostedMediaFailureKind.deadlineExceeded);
    });

    testWidgets('an admitted route without an answer ends at its deadline and cancels itself once', (tester) async {
      relay = _Relay(routeTimeout: const Duration(milliseconds: 30));
      await relay.controller.connect();

      final pending = fetch('media-1');
      await _flush(tester);
      final routeId = routeIdAt(0);

      await tester.pump(const Duration(milliseconds: 29));
      expect(pending.done, isFalse);

      await tester.pump(const Duration(milliseconds: 2));
      await _flush(tester);
      expect(pending.kind, HostedMediaFailureKind.deadlineExceeded);
      expect(cancelledRouteIds(), [routeId], reason: 'an abandoned open route asks the sender to stop');
    });
  });

  group('cancellation', () {
    test('a waiter cancelled while queued never emits and never leaks its permit', () async {
      relay = _Relay();
      await relay.controller.connect();

      final first = fetch('media-1');
      final second = fetch('media-2');
      late void Function() cancelThird;
      final third = fetch('media-3', registerCancel: (callback) => cancelThird = callback);
      await pumpEventQueue();
      expect(relay.socket.emittedAll('conversation_media_fetch'), hasLength(2));

      cancelThird();
      await pumpEventQueue();
      expect(third.kind, HostedMediaFailureKind.cancelled);
      expect(fetchedMediaIds(), ['media-1', 'media-2'], reason: 'an unsent waiter never emits');

      await deliverRoute(routeIdAt(0));
      await deliverRoute(routeIdAt(1));
      await _until(() => first.done && second.done);
      expect(relay.socket.emittedAll('conversation_media_cancel'), isEmpty);

      // Both permits are free again, so a later request is admitted and served.
      final fourth = fetch('media-4');
      await pumpEventQueue();
      expect(fetchedMediaIds(), ['media-1', 'media-2', 'media-4']);
      await deliverRoute(routeIdAt(2));
      await _until(() => fourth.done);
      expect(fourth.media!.bytes, _bytes);
    });

    test('an active route cancels exactly once even when cancelled twice', () async {
      relay = _Relay();
      await relay.controller.connect();

      late void Function() cancel;
      final pending = fetch('media-1', registerCancel: (callback) => cancel = callback);
      await pumpEventQueue();
      final routeId = routeIdAt(0);

      cancel();
      cancel();
      await pumpEventQueue();
      expect(pending.kind, HostedMediaFailureKind.cancelled);
      expect(cancelledRouteIds(), [routeId]);

      // A late frame for the cancelled route is ignored instead of reviving it.
      await relay.socket.receive('conversation_media_start', {
        'version': 'v1',
        'route_id': routeId,
        'session_id': _sessionId,
        'size_bytes': _bytes.length,
        'sha256': sha256.convert(_bytes).toString(),
        'mime_type': 'image/png',
        'chunk_count': 1,
      });
      await pumpEventQueue();
      expect(cancelledRouteIds(), [routeId]);
      expect(relay.socket.emittedAll('conversation_media_fetch'), hasLength(1));
    });

    test('an integrity failure cancels the open route it abandons', () async {
      relay = _Relay();
      await relay.controller.connect();

      final pending = fetch('media-1');
      await pumpEventQueue();
      final routeId = routeIdAt(0);

      await relay.socket.receive('conversation_media_start', {
        'version': 'v1',
        'route_id': routeId,
        'session_id': _sessionId,
        'size_bytes': 1,
        'sha256': sha256.convert([1]).toString(),
        'mime_type': 'image/png',
        'chunk_count': 1,
      });
      await relay.socket.receive('conversation_media_chunk', {
        'version': 'v1',
        'route_id': routeId,
        'index': 0,
        'sha256': sha256.convert([2]).toString(),
        'data': Uint8List.fromList([1]),
      });
      await pumpEventQueue();

      expect(pending.failure, isA<FormatException>());
      expect(cancelledRouteIds(), [routeId]);
      expect(relay.socket.emittedAll('conversation_media_fetch'), hasLength(1));
    });
  });

  group('refusal outcomes', () {
    test('a rate-limited refusal retries once through the queue and then succeeds', () async {
      relay = _Relay();
      await relay.controller.connect();

      final pending = fetch('media-1');
      await pumpEventQueue();
      await refuseRoute(routeIdAt(0), 'rate_limited');

      expect(
        relay.socket.emittedAll('conversation_media_fetch'),
        hasLength(2),
        reason: 'the documented transient refusal gets exactly one retry',
      );
      expect(routeIdAt(1), isNot(routeIdAt(0)), reason: 'a retry is a new route');
      expect(relay.socket.emittedAll('conversation_media_cancel'), isEmpty);

      await deliverRoute(routeIdAt(1));
      await _until(() => pending.done);
      expect(pending.media!.bytes, _bytes);
    });

    test('a refused retry ends as a temporary typed failure with no third attempt', () async {
      relay = _Relay();
      await relay.controller.connect();

      final pending = fetch('media-1');
      await pumpEventQueue();
      await refuseRoute(routeIdAt(0), 'rate_limited');
      await refuseRoute(routeIdAt(1), 'rate_limited');

      expect(pending.kind, HostedMediaFailureKind.rateLimited);
      expect(relay.socket.emittedAll('conversation_media_fetch'), hasLength(2));
    });

    test('the retry re-queues behind the waiters already waiting', () async {
      relay = _Relay();
      await relay.controller.connect();

      final first = fetch('media-1');
      final second = fetch('media-2');
      final third = fetch('media-3');
      await pumpEventQueue();
      expect(fetchedMediaIds(), ['media-1', 'media-2']);

      await refuseRoute(routeIdAt(0), 'rate_limited');
      expect(
        fetchedMediaIds(),
        ['media-1', 'media-2', 'media-3'],
        reason: 'the retry waits its turn instead of amplifying',
      );

      await deliverRoute(routeIdAt(1));
      await deliverRoute(routeIdAt(2));
      expect(fetchedMediaIds(), ['media-1', 'media-2', 'media-3', 'media-1']);
      await deliverRoute(routeIdAt(3));

      await _until(() => first.done && second.done && third.done);
      expect([first.failure, second.failure, third.failure], everyElement(isNull));
    });

    test('every non-transient refusal surfaces once with its own typed outcome', () async {
      const cases = <String, HostedMediaFailureKind>{
        'unavailable': HostedMediaFailureKind.unavailable,
        'size_limit': HostedMediaFailureKind.tooLarge,
        'invalid_request': HostedMediaFailureKind.invalidRequest,
        'a_code_this_build_does_not_know': HostedMediaFailureKind.unknown,
      };

      for (final entry in cases.entries) {
        final instance = _Relay();
        await instance.controller.connect();
        final pending = _Tracked(
          instance.client.fetchHostedConversationMedia(
            deviceId: _deviceId,
            sessionId: _sessionId,
            mediaId: 'media-1',
            purpose: 'view',
          ),
        );
        await pumpEventQueue();
        final routeId = (instance.socket.emittedAll('conversation_media_fetch').single as Map)['route_id'] as String;
        await instance.socket.receive('conversation_media_error', {
          'version': 'v1',
          'route_id': routeId,
          'error_code': entry.key,
        });
        await pumpEventQueue();

        expect(pending.kind, entry.value, reason: '${entry.key} must not be retried or reclassified');
        expect(
          instance.socket.emittedAll('conversation_media_fetch'),
          hasLength(1),
          reason: '${entry.key} must not be retried',
        );
        instance.dispose();
      }

      relay = _Relay();
    });
  });

  group('disposal', () {
    test('disposal settles queued and active requests and starts no new work', () async {
      relay = _Relay(routeTimeout: const Duration(milliseconds: 20));
      await relay.controller.connect();

      final active = [fetch('media-1'), fetch('media-2')];
      final queued = fetch('media-3');
      await pumpEventQueue();
      expect(relay.socket.emittedAll('conversation_media_fetch'), hasLength(2));

      relay.client.dispose();
      await pumpEventQueue();

      expect(
        active.map((load) => load.kind),
        everyElement(HostedMediaFailureKind.disconnected),
        reason: 'an in-flight route cannot outlive its owner',
      );
      expect(
        queued.kind,
        HostedMediaFailureKind.disconnected,
        reason: 'a queued waiter cannot outlive its owner',
      );
      expect(
        relay.socket.emittedAll('conversation_media_fetch'),
        hasLength(2),
        reason: 'disposal sends nothing',
      );
      expect(relay.socket.emittedAll('conversation_media_cancel'), isEmpty);

      // The routes' own deadlines were cancelled with them, so nothing fires later.
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(relay.socket.emittedAll('conversation_media_fetch'), hasLength(2));
      expect(relay.socket.emittedAll('conversation_media_cancel'), isEmpty);

      // A late frame for a route the owner held open changes nothing.
      await relay.socket.receive('conversation_media_start', {
        'version': 'v1',
        'route_id': routeIdAt(0),
        'session_id': _sessionId,
        'size_bytes': _bytes.length,
        'sha256': sha256.convert(_bytes).toString(),
        'mime_type': 'image/png',
        'chunk_count': 1,
      });
      await pumpEventQueue();
      expect(active.map((load) => load.kind), everyElement(HostedMediaFailureKind.disconnected));

      // New work after disposal is refused without touching the socket.
      final afterDispose = fetch('media-4');
      await pumpEventQueue();
      expect(afterDispose.kind, HostedMediaFailureKind.unroutable);
      expect(relay.socket.emittedAll('conversation_media_fetch'), hasLength(2));

      // Disposal is idempotent: a second call neither throws nor resends.
      relay.client.dispose();
      await pumpEventQueue();
      expect(relay.socket.emittedAll('conversation_media_fetch'), hasLength(2));
      expect(relay.socket.emittedAll('conversation_media_cancel'), isEmpty);
    });
  });

  group('transport loss and readiness', () {
    test('a dropped transport ends queued and active routes and admits again after reconnect', () async {
      relay = _Relay();
      await relay.controller.connect();

      final first = fetch('media-1');
      final second = fetch('media-2');
      final third = fetch('media-3');
      await pumpEventQueue();
      expect(relay.socket.emittedAll('conversation_media_fetch'), hasLength(2));

      relay.controller.disconnect();
      await pumpEventQueue();
      expect(first.kind, HostedMediaFailureKind.disconnected);
      expect(second.kind, HostedMediaFailureKind.disconnected);
      expect(third.kind, HostedMediaFailureKind.disconnected);
      expect(
        relay.socket.emittedAll('conversation_media_cancel'),
        isEmpty,
        reason: 'a dropped socket cannot carry a cancel, and none is claimed',
      );

      await relay.controller.connect();
      expect(relay.controller.isConnected, isTrue, reason: 'reconnect must reach readiness');
      final fourth = fetch('media-4');
      await pumpEventQueue();
      expect(fourth.failure, isNull);
      expect(fetchedMediaIds().last, 'media-4');
      await deliverRoute(routeIdAt(2));
      await _until(() => fourth.done);
      expect(fourth.media, isNotNull, reason: 'fourth ended with ${fourth.failure}');
      expect(fourth.media!.bytes, _bytes);
    });

    test('an event from the previous connection never revives a route', () async {
      relay = _Relay();
      await relay.controller.connect();

      final stale = fetch('media-1');
      await pumpEventQueue();
      final staleRouteId = routeIdAt(0);

      relay.controller.disconnect();
      await pumpEventQueue();
      expect(stale.kind, HostedMediaFailureKind.disconnected);

      await relay.controller.connect();
      final fresh = fetch('media-2');
      await pumpEventQueue();

      // A frame naming the route of the previous generation changes nothing.
      await relay.socket.receive('conversation_media_start', {
        'version': 'v1',
        'route_id': staleRouteId,
        'session_id': _sessionId,
        'size_bytes': _bytes.length,
        'sha256': sha256.convert(_bytes).toString(),
        'mime_type': 'image/png',
        'chunk_count': 0,
      });
      await relay.socket.receive('conversation_media_complete', {
        'version': 'v1',
        'route_id': staleRouteId,
      });
      await pumpEventQueue();
      expect(fresh.done, isFalse);

      await deliverRoute(routeIdAt(1));
      await _until(() => fresh.done);
      expect(fresh.media!.bytes, _bytes);
    });

    test('an unready or local transport emits no route at all', () async {
      relay = _Relay();
      final unready = fetch('media-1');
      await pumpEventQueue();
      expect(unready.kind, HostedMediaFailureKind.disconnected);

      final localRelay = _Relay(localTransport: true);
      await localRelay.controller.connect();
      final unroutable = _Tracked(
        localRelay.client.fetchHostedConversationMedia(
          deviceId: _deviceId,
          sessionId: _sessionId,
          mediaId: 'media-1',
          purpose: 'view',
        ),
      );
      await pumpEventQueue();
      expect(unroutable.kind, HostedMediaFailureKind.unroutable);
      localRelay.dispose();

      expect(relay.socket.emittedAll('conversation_media_fetch'), isEmpty);
      expect(localRelay.socket.emittedAll('conversation_media_fetch'), isEmpty);
    });
  });
}

/// One connection controller, one hosted media relay, and its socket double.
final class _Relay {
  _Relay({
    int admissionLimit = HostedMediaRelayClient.hostedMediaAdmissionLimit,
    Duration routeTimeout = HostedMediaRelayClient.mediaRouteTimeout,
    bool localTransport = false,
  }) {
    controller = SocketConnectionController(
      url: localTransport ? 'ws://127.0.0.1:65531' : 'https://gateway.invalid',
      hardwareId: 'client-hardware',
      startToken: localTransport ? null : 'test-token',
      transportMode: localTransport ? SocketTransportMode.localWebSocket : SocketTransportMode.cloudSocketIo,
      localTransportEnabled: !localTransport,
      cloudSocketFactory: (_, _) => socket,
    );
    client = HostedMediaRelayClient(
      connection: controller,
      mediaAdmissionLimit: admissionLimit,
      routeTimeout: routeTimeout,
    );
    controller.onRelayEvent = client.handleRelayEvent;
  }

  final RelaySocket socket = RelaySocket();
  late final SocketConnectionController controller;
  late final HostedMediaRelayClient client;
  bool _disposed = false;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    client.dispose();
    controller.dispose();
  }
}
