// Shared loopback `/health` route for the 639b admission probe and barrier
// tests: authenticated local control route on an ephemeral port, no content or
// filesystem path in output.
import 'dart:convert';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_daemon/http_control_routes.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_gateway_credentials.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_gateway_security.dart';

const String daemonAdmissionProbeToken = '639b-probe-token';

class DaemonAdmissionProbeConfig extends Config {
  DaemonAdmissionProbeConfig(this._port, String home)
    : super(environment: {'SANAD_HOME': home});

  final int _port;

  @override
  String get localGatewayHost => '127.0.0.1';

  @override
  int get localGatewayPort => _port;

  @override
  String get localGatewayUrl => 'http://127.0.0.1:$_port';
}

Future<HttpServer> startDaemonAdmissionHealthRoute(String home) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final config = DaemonAdmissionProbeConfig(server.port, home);
  final security = LocalGatewaySecurity(
    config: LocalGatewaySecurityConfig(allowedPort: server.port),
    expectedToken: const LocalGatewayCredential(daemonAdmissionProbeToken),
  );
  final routes = LocalDaemonHttpControlRoutes(
    config: config,
    platformId: 'local_gateway',
    logger: Logger('DaemonAdmissionProbe'),
    authManager: () => throw StateError('unused in health probe'),
    restartCoordinator: () => throw StateError('unused in health probe'),
    cloudRegistered: () => false,
    homeId: () => null,
    writeJsonResponse:
        (response, data, {int statusCode = HttpStatus.ok}) async {
          response.statusCode = statusCode;
          response.headers.contentType = ContentType.json;
          response.write(jsonEncode(data));
          await response.close();
        },
  );
  server.listen((request) async {
    try {
      final gate = security.verifyHttp(
        headers: request.headers,
        remoteAddress: request.connectionInfo?.remoteAddress,
      );
      if (!gate.isOk) {
        request.response.statusCode = HttpStatus.unauthorized;
        await request.response.close();
        return;
      }
      if (!await routes.handle(request)) {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      }
    } catch (_) {
      try {
        request.response.statusCode = HttpStatus.internalServerError;
        await request.response.close();
      } catch (_) {}
    }
  });
  await Future<void>.delayed(const Duration(milliseconds: 10));
  return server;
}
