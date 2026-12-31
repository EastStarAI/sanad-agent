import 'dart:io';

import 'package:sanad_agent/cli/client/gateway_transport.dart';
import 'package:sanad_agent/cli/client/local_gateway_cli_client.dart';
import 'package:test/test.dart';

import '../support/isolated_sanad_test_home.dart';

/// Task 720 Round 3: a `--settings` run connects directly — no environment
/// proxy, no followed redirect — so hook text cannot leave the machine
/// through a loopback-looking URL.
void main() {
  useIsolatedSanadTestHome();
  late HttpServer server;
  late int port;
  final sockets = <WebSocket>[];

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    port = server.port;
    server.listen((request) async {
      if (request.uri.path == '/redirect') {
        request.response
          ..statusCode = HttpStatus.temporaryRedirect
          ..headers.set('location', 'ws://127.0.0.1:$port/gateway');
        await request.response.close();
        return;
      }
      final socket = await WebSocketTransformer.upgrade(request);
      sockets.add(socket);
    });
  });

  tearDown(() async {
    for (final socket in sockets) {
      await socket.close();
    }
    await server.close(force: true);
  });

  test('direct connector ignores a proxy-configured HttpClient', () async {
    final connector = directGatewayConnector(
      httpClientFactory: () =>
          HttpClient()..findProxy = (_) => 'PROXY 127.0.0.1:9',
    );
    final socket = await connector(
      Uri.parse('ws://127.0.0.1:$port/gateway'),
      timeout: const Duration(seconds: 5),
    );
    sockets.add(socket);
    expect(socket.readyState, WebSocket.open);
  });

  test('direct connector does not follow a redirect', () async {
    final connector = directGatewayConnector();
    await expectLater(
      connector(
        Uri.parse('ws://127.0.0.1:$port/redirect'),
        timeout: const Duration(seconds: 5),
      ),
      throwsA(isA<WebSocketException>()),
    );
  });

  test('a force-direct client connects to the loopback server', () async {
    final client = LocalGatewayCliClient(
      gatewayUri: Uri.parse('ws://127.0.0.1:$port/gateway'),
      token: 'test-token',
      autoReconnect: false,
      forceDirectTransport: true,
    );
    addTearDown(client.dispose);
    await client.connect();
    expect(client.isConnected, isTrue);
  });
}
