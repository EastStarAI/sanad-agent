import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_gateway_credentials.dart';

import '../../test/support/ephemeral_loopback_port.dart';

export '../../test/support/ephemeral_loopback_port.dart';

String? readLocalGatewayTestToken(String sanadHomePath) {
  final tokenFile = File(
    p.join(sanadHomePath, LocalGatewayCredentials.relativePath),
  );
  if (!tokenFile.existsSync()) return null;
  final token = tokenFile.readAsStringSync().trim();
  return token.isEmpty ? null : token;
}

void authorizeLocalGatewayTestRequest(
  HttpClientRequest request,
  String sanadHomePath,
) {
  final token = readLocalGatewayTestToken(sanadHomePath);
  if (token != null) {
    request.headers.set(LocalGatewayCredentials.headerName, token);
  }
}

Future<WebSocket> connectAuthenticatedLocalGateway({
  required int port,
  required String sanadHomePath,
}) {
  final token = readLocalGatewayTestToken(sanadHomePath);
  if (token == null) {
    throw StateError('Local Gateway credential is not ready.');
  }
  return WebSocket.connect(
    'ws://127.0.0.1:$port/ws',
    headers: {LocalGatewayCredentials.headerName: token},
  );
}

/// Forwards a daemon child's output to the test logs with a `[daemon]` prefix.
void forwardDaemonLogs(Process process) {
  unawaited(
    process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) => stdout.writeln('[daemon] $line'))
        .asFuture<void>(),
  );
  unawaited(
    process.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) => stderr.writeln('[daemon] $line'))
        .asFuture<void>(),
  );
}

/// Waits until the authenticated health endpoint on [port] reports `ok`.
Future<void> waitForLocalGatewayHealth({
  required int port,
  required String sanadHomePath,
  Process? process,
  Duration timeout = const Duration(seconds: 20),
  Duration pollInterval = const Duration(milliseconds: 300),
}) async {
  final client = HttpClient();
  final deadline = DateTime.now().add(timeout);
  Object? lastError;
  var exited = false;
  if (process != null) {
    unawaited(
      process.exitCode.then((code) {
        exited = true;
        lastError ??= StateError('daemon exited ($code) before health');
      }),
    );
  }
  try {
    while (DateTime.now().isBefore(deadline) && !exited) {
      try {
        final request = await client.getUrl(
          Uri.parse('http://127.0.0.1:$port/health'),
        );
        authorizeLocalGatewayTestRequest(request, sanadHomePath);
        final response = await request.close();
        final body = await response.transform(utf8.decoder).join();
        if (response.statusCode == HttpStatus.ok) {
          final decoded = jsonDecode(body) as Map<String, dynamic>;
          if (decoded['status'] == 'ok') return;
          lastError = StateError('Unexpected health response: $body');
        } else {
          lastError = StateError(
            'Health endpoint answered ${response.statusCode}: $body',
          );
        }
      } catch (error) {
        lastError = error;
      }
      await Future<void>.delayed(pollInterval);
    }
  } finally {
    client.close(force: true);
  }
  throw StateError(
    'Local daemon health endpoint on port $port did not become ready: '
    '$lastError',
  );
}

/// Runs [spawn] on a freshly reserved ephemeral loopback port and waits for
/// health.
///
/// A released probe port is never owned: if another process claims the
/// reserved port before the daemon binds it, the failed child is stopped, a
/// new ephemeral port is reserved, and the attempt runs again. Any failure
/// that is not a port collision is rethrown immediately, so a real startup
/// defect is never masked by a retry.
Future<({int port, Process process})> startDaemonOnReservedLoopbackPort({
  required Future<Process> Function(int port) spawn,
  required Future<void> Function(int port, Process process) waitForHealth,
  Future<void> Function(Process process)? stopFailedAttempt,
  int maxAttempts = defaultPortReservationAttempts,
}) async {
  assert(maxAttempts > 0, 'A port reservation needs at least one attempt.');
  Object? lastError;
  StackTrace? lastStackTrace;
  for (var attempt = 0; attempt < maxAttempts; attempt++) {
    final port = await reserveFreeLoopbackPort();
    final process = await spawn(port);
    try {
      await waitForHealth(port, process);
      return (port: port, process: process);
    } catch (error, stackTrace) {
      lastError = error;
      lastStackTrace = stackTrace;
      if (stopFailedAttempt != null) {
        await stopFailedAttempt(process);
      } else {
        await killDaemonProcess(process);
      }
      if (!await _loopbackPortIsTaken(port)) rethrow;
    }
  }
  Error.throwWithStackTrace(lastError!, lastStackTrace!);
}

/// Stops a daemon child after a failed start or at test teardown.
Future<void> killDaemonProcess(Process process) async {
  process.kill(ProcessSignal.sigkill);
  await process.exitCode.timeout(
    const Duration(seconds: 6),
    onTimeout: () => -1,
  );
}

Future<bool> _loopbackPortIsTaken(int port) async {
  try {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
    await socket.close();
    return false;
  } on SocketException {
    return true;
  }
}

/// Spawns the standard local-gateway daemon on a fresh ephemeral port and
/// waits for health, re-reserving on a port collision.
Future<({int port, Process process})> startLocalGatewayDaemonOnReservedPort({
  required Directory sanadagentLocalDir,
  required Directory sanadHome,
  required Directory sanadStateHome,
  String llmBaseUrl = 'http://127.0.0.1/e2e',
  bool e2eTestMode = true,
  Map<String, String> extraEnvironment = const <String, String>{},
}) {
  return startDaemonOnReservedLoopbackPort(
    spawn: (port) async {
      final process = await Process.start(
        Platform.resolvedExecutable,
        const ['bin/daemon.dart'],
        workingDirectory: sanadagentLocalDir.path,
        environment: <String, String>{
          ...Platform.environment,
          'SANAD_HOME': sanadHome.path,
          'SANAD_STATE_HOME': sanadStateHome.path,
          if (e2eTestMode) 'SANAD_E2E_TEST_MODE': 'true',
          'ENABLE_GATEWAY': 'false',
          'ENABLE_LOCAL_GATEWAY': 'true',
          'LOCAL_GATEWAY_PORT': '$port',
          'LLM_BASE_URL': llmBaseUrl,
          'LLM_MODEL': 'e2e-model',
          ...extraEnvironment,
        },
      );
      forwardDaemonLogs(process);
      return process;
    },
    waitForHealth: (port, process) => waitForLocalGatewayHealth(
      port: port,
      sanadHomePath: sanadHome.path,
      process: process,
    ),
  );
}
