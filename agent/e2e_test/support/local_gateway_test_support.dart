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

/// Waits until the authenticated health endpoint on [port] reports `ok`.
///
/// Every request phase is bounded so a stalled listener cannot defeat the
/// readiness deadline; a timeout is recorded and the next poll still runs.
Future<void> waitForLocalGatewayHealth({
  required int port,
  required String sanadHomePath,
  Process? process,
  Duration timeout = const Duration(seconds: 20),
  Duration pollInterval = const Duration(milliseconds: 300),
  Duration requestTimeout = const Duration(seconds: 2),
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
        final request = await client
            .getUrl(Uri.parse('http://127.0.0.1:$port/health'))
            .timeout(requestTimeout);
        authorizeLocalGatewayTestRequest(request, sanadHomePath);
        final response = await request.close().timeout(requestTimeout);
        final body = await response
            .transform(utf8.decoder)
            .join()
            .timeout(requestTimeout);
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

/// Output observed from a daemon child during startup.
class _DaemonProcessOutput {
  _DaemonProcessOutput(this.port);

  final int port;
  final StringBuffer _buffer = StringBuffer();
  final Completer<void> _bindConflict = Completer<void>();
  final Completer<void> _stdoutDone = Completer<void>();
  final Completer<void> _stderrDone = Completer<void>();
  var _stdoutBindDiagnostic = false;
  var _stderrBindDiagnostic = false;

  bool get reportedBindConflict => _bindConflict.isCompleted;
  String get text => _buffer.toString();

  /// Completes as soon as the child itself reports a bind collision.
  Future<void> get bindConflict => _bindConflict.future;

  void addLine(String line, {bool stderr = false}) {
    _buffer
      ..write(stderr ? 'STDERR: ' : '')
      ..writeln(line);
    final bindDiagnostic = line.contains(
      'Failed to bind local gateway on http://127.0.0.1:$port.',
    );
    final followsBindDiagnostic = stderr
        ? _stderrBindDiagnostic
        : _stdoutBindDiagnostic;
    // The logger prints the SocketException on the next line of the same stream.
    if (!reportedBindConflict &&
        followsBindDiagnostic &&
        line.contains('Error Details:') &&
        line.contains('SocketException:') &&
        mentionsAddressInUse(line)) {
      _bindConflict.complete();
    }
    if (stderr) {
      _stderrBindDiagnostic = bindDiagnostic;
    } else {
      _stdoutBindDiagnostic = bindDiagnostic;
    }
  }

  void addError(Object error) => _buffer.writeln('STDERR: $error');

  void markStdoutDone() {
    if (!_stdoutDone.isCompleted) _stdoutDone.complete();
  }

  void markStderrDone() {
    if (!_stderrDone.isCompleted) _stderrDone.complete();
  }

  /// Lets already-written output reach the buffer without hanging on a stream
  /// that never closes.
  Future<void> drain(Duration timeout) async {
    try {
      await Future.wait<void>(<Future<void>>[
        _stdoutDone.future,
        _stderrDone.future,
      ]).timeout(timeout);
    } on TimeoutException {
      // Keep the output captured so far.
    }
  }
}

/// A child-reported bind collision, used only to interrupt the health wait.
class _LoopbackBindConflict implements Exception {
  const _LoopbackBindConflict();
}

/// Runs [spawn] on a freshly reserved ephemeral loopback port and waits for
/// health.
///
/// Retry only when the child's gateway bind diagnostic identifies this port
/// and its SocketException reports address-in-use.
/// Every other failure is thrown immediately, with the child's captured output.
Future<({int port, Process process})> startDaemonOnReservedLoopbackPort({
  required Future<Process> Function(int port) spawn,
  required Future<void> Function(int port, Process process) waitForHealth,
  Future<void> Function(Process process)? stopFailedAttempt,
  Future<int> Function() reserve = reserveFreeLoopbackPort,
  void Function(String line)? onStdoutLine,
  void Function(String line)? onStderrLine,
  int maxAttempts = defaultPortReservationAttempts,
}) async {
  assert(maxAttempts > 0, 'A port reservation needs at least one attempt.');
  Object? lastError;
  StackTrace? lastStackTrace;
  var lastPort = 0;
  var lastOutput = '';
  for (var attempt = 0; attempt < maxAttempts; attempt++) {
    final port = await reserve();
    final process = await spawn(port);
    final output = _DaemonProcessOutput(port);
    _forwardProcessOutputStreams(
      process,
      output,
      onStdoutLine: onStdoutLine,
      onStderrLine: onStderrLine,
    );
    final conflict = output.bindConflict.then<void>(
      (_) => throw const _LoopbackBindConflict(),
    )..ignore();
    try {
      await Future.any<void>([waitForHealth(port, process), conflict]);
      return (port: port, process: process);
    } catch (error, stackTrace) {
      lastError = error;
      lastStackTrace = stackTrace;
      lastPort = port;
      if (stopFailedAttempt != null) {
        try {
          await stopFailedAttempt(process);
        } catch (_) {}
      } else {
        await killDaemonProcess(process);
      }
      await output.drain(const Duration(seconds: 1));
      lastOutput = output.text;
      if (!output.reportedBindConflict) {
        _throwStartFailure(port, error, stackTrace, lastOutput);
      }
    }
  }
  if (lastError == null) {
    throw StateError('Daemon did not start on a reserved loopback port.');
  }
  _throwStartFailure(lastPort, lastError, lastStackTrace!, lastOutput);
}

void _forwardProcessOutputStreams(
  Process process,
  _DaemonProcessOutput output, {
  void Function(String line)? onStdoutLine,
  void Function(String line)? onStderrLine,
}) {
  process.stdout
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen(
        (line) {
          output.addLine(line);
          onStdoutLine?.call(line);
        },
        onError: output.addError,
        onDone: output.markStdoutDone,
      );
  process.stderr
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen(
        (line) {
          output.addLine(line, stderr: true);
          onStderrLine?.call(line);
        },
        onError: output.addError,
        onDone: output.markStderrDone,
      );
}

Never _throwStartFailure(
  int port,
  Object error,
  StackTrace stackTrace,
  String output,
) {
  final detail = output.trim();
  final message = detail.isEmpty
      ? 'Daemon start failed on port $port: $error'
      : 'Daemon start failed on port $port: $error\n'
            '--- child output ---\n$detail';
  Error.throwWithStackTrace(StateError(message), stackTrace);
}

/// Stops a daemon child after a failed start or at test teardown.
Future<void> killDaemonProcess(Process process) async {
  process.kill(ProcessSignal.sigkill);
  await process.exitCode.timeout(
    const Duration(seconds: 6),
    onTimeout: () => -1,
  );
}

/// Spawns the standard local-gateway daemon on a fresh ephemeral port and
/// waits for health, re-reserving only when the daemon itself reports a bind
/// collision.
Future<({int port, Process process})> startLocalGatewayDaemonOnReservedPort({
  required Directory sanadagentLocalDir,
  required Directory sanadHome,
  required Directory sanadStateHome,
  String llmBaseUrl = 'http://127.0.0.1/e2e',
  bool e2eTestMode = true,
  Map<String, String> extraEnvironment = const <String, String>{},
}) {
  return startDaemonOnReservedLoopbackPort(
    spawn: (port) => Process.start(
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
    ),
    waitForHealth: (port, process) => waitForLocalGatewayHealth(
      port: port,
      sanadHomePath: sanadHome.path,
      process: process,
    ),
    onStdoutLine: (line) => stdout.writeln('[daemon] $line'),
    onStderrLine: (line) => stderr.writeln('[daemon] $line'),
  );
}
