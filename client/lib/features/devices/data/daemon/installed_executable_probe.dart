import 'dart:async';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:sanad_release_contract/release_contract.dart';

/// Probes the installed agent executable without starting its service.
///
/// Owns the bounded `--version`/help probes and the dedicated `Version:`
/// line parsing; [StandaloneDaemonController] supplies the executable path,
/// process runner, environment, and timeout policy.
class InstalledExecutableProbe {
  static final _logger = Logger('InstalledExecutableProbe');

  final String Function() executablePath;
  final Future<ProcessResult> Function(String executable, List<String> arguments)? processRunner;
  final Map<String, String> Function() environment;
  final List<String> serviceInstallArguments;
  final Duration timeout;
  final Duration Function(Duration fallback, DateTime? deadline) capped;

  const InstalledExecutableProbe({
    required this.executablePath,
    required this.processRunner,
    required this.environment,
    required this.serviceInstallArguments,
    required this.timeout,
    required this.capped,
  });

  static final RegExp _versionLine = RegExp(
    r'^\s*Version:\s*v?(\d+\.\d+\.\d+(?:-[0-9A-Za-z.]+)?)\s*$',
    multiLine: true,
  );

  /// Parses only the dedicated `Version:` line every released agent prints.
  /// Other numbers, such as an OS or kernel version, are never accepted.
  static String? parseAgentVersionOutput(String output) {
    final raw = _versionLine.firstMatch(output)?.group(1);
    if (raw == null) return null;
    try {
      return ReleaseVersion.parse(raw).toString();
    } catch (_) {
      return null;
    }
  }

  /// The version reported by the installed executable's `--version` output,
  /// including any prerelease suffix, or null when it is absent, unparseable,
  /// fails, or exceeds the probe timeout.
  Future<String?> installedVersion({DateTime? deadline}) async {
    final execPath = executablePath();
    if (!File(execPath).existsSync()) return null;
    final result = await probe(execPath, const ['--version'], deadline: deadline);
    if (result == null || result.exitCode != 0) return null;
    return parseAgentVersionOutput(result.stdout.toString());
  }

  /// Whether the installed executable accepts every option in
  /// [serviceInstallArguments].
  ///
  /// The probe is `sanad help service install`, which is read-only on every
  /// released agent. `service install --help` is never used: v1.0.0-v1.0.4
  /// ignored `--help` there and performed a real service installation.
  Future<bool> supportsServiceInstall() async {
    final requiredOptions = serviceInstallArguments.where((arg) => arg.startsWith('--')).toList();
    if (requiredOptions.isEmpty) return true;
    final execPath = executablePath();
    if (!File(execPath).existsSync()) return false;
    final subcommands = serviceInstallArguments.takeWhile((arg) => !arg.startsWith('-'));
    final usage = await probe(execPath, ['help', ...subcommands]);
    if (usage == null || usage.exitCode != 0) return false;
    final help = '${usage.stdout}\n${usage.stderr}';
    for (final option in requiredOptions) {
      final listed = RegExp('(?:^|[\\s,\\[])${RegExp.escape(option)}(?![\\w-])', multiLine: true);
      if (!listed.hasMatch(help)) {
        _logger.info('Installed agent does not support a required service option: $option');
        return false;
      }
    }
    return true;
  }

  Future<ProcessResult?> probe(String execPath, List<String> arguments, {DateTime? deadline}) async {
    final bounded = capped(timeout, deadline);
    if (bounded <= Duration.zero) return null;
    try {
      final runner = processRunner;
      if (runner != null) {
        return await runner(execPath, arguments).timeout(bounded);
      }
      return await runBoundedProcess(
        execPath,
        arguments,
        environment: environment(),
        timeout: bounded,
      );
    } catch (error) {
      _logger.info('Installed agent probe failed (${error.runtimeType}).');
      return null;
    }
  }

  static Future<ProcessResult> runBoundedProcess(
    String executable,
    List<String> arguments, {
    required Map<String, String> environment,
    required Duration timeout,
  }) async {
    final process = await Process.start(executable, arguments, environment: environment);
    // EOF on stdin ends any interactive fallback in an unexpected binary.
    unawaited(process.stdin.close().catchError((_) {}));
    final stdout = process.stdout.transform(systemEncoding.decoder).join();
    final stderr = process.stderr.transform(systemEncoding.decoder).join();
    try {
      return await process.exitCode
          .then((exitCode) async => ProcessResult(process.pid, exitCode, await stdout, await stderr))
          .timeout(timeout);
    } on TimeoutException {
      process.kill(ProcessSignal.sigkill);
      unawaited(stdout.then((_) {}, onError: (_) {}));
      unawaited(stderr.then((_) {}, onError: (_) {}));
      rethrow;
    }
  }
}
