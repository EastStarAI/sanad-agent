import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:logging/logging.dart';

import '../../engine/runtime/run_cancellation_scope.dart';
import '../execution/shell_command_launch.dart';
import '../permissions/process_environment_policy.dart';
import '../tools/system/process_tree_controller.dart';

/// Outcome of one hook command. A failed command never carries output text.
class HookCommandResult {
  const HookCommandResult({
    this.text,
    this.failed = false,
    this.failureReason,
    this.exitCode,
    this.stderr,
    this.additionalContext,
    this.permissionDecision,
    this.permissionDecisionReason,
    this.decision,
    this.decisionReason,
  });

  final String? text;
  final bool failed;
  final String? failureReason;

  /// The natural exit code when the command completed; null on timeout,
  /// cancellation, or start failure.
  final int? exitCode;

  /// Bounded standard error of a completed nonzero command. Only the tool
  /// hook deny path surfaces it (as the refusal reason); it is never logged.
  final String? stderr;

  /// `hookSpecificOutput.additionalContext` when stdout was that JSON
  /// object; null for plain-text stdout.
  final String? additionalContext;

  /// `hookSpecificOutput.permissionDecision` (`deny`/`allow`/`ask`) when
  /// stdout was that JSON object.
  final String? permissionDecision;
  final String? permissionDecisionReason;

  /// Top-level JSON `decision` (`block`) and its `reason`, as the Stop
  /// events read them. Null for plain-text stdout.
  final String? decision;
  final String? decisionReason;
}

/// The working directory every hook command runs in: the conversation's
/// workspace folder when it exists, else the user home folder. Shared by
/// the turn/lifecycle hook services so the rule lives in one place.
String? hookWorkingDirectory(String workspacePath, String? userHomeDirectory) {
  if (workspacePath.isNotEmpty && Directory(workspacePath).existsSync()) {
    return workspacePath;
  }
  final home = userHomeDirectory?.trim();
  if (home != null && home.isNotEmpty) return home;
  final envHome =
      (Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '')
          .trim();
  return envHome.isEmpty ? null : envHome;
}

/// Runs one command hook with the shell tool's process rules: own process
/// group, bounded stdout capture, tree termination on timeout/cancellation,
/// and the Direct Developer environment without Sanad credentials.
class HookCommandRunner {
  HookCommandRunner({
    ProcessEnvironmentPolicy? environmentPolicy,
    Map<String, String> Function()? inheritedEnvironment,
    Logger? logger,
  }) : _environmentPolicy =
           environmentPolicy ?? const ProcessEnvironmentPolicy(),
       _inheritedEnvironment =
           inheritedEnvironment ?? (() => Platform.environment),
       _logger = logger ?? Logger('SessionStartHooks');

  static const int _maxStdoutChars = 1000000;
  static const int _maxStderrChars = 50000;
  static const Duration _terminationGrace = Duration(milliseconds: 500);

  final ProcessEnvironmentPolicy _environmentPolicy;
  final Map<String, String> Function() _inheritedEnvironment;
  final Logger _logger;

  Future<HookCommandResult> run({
    required String command,
    required String workingDirectory,
    required Map<String, dynamic> stdinPayload,
    required int timeoutMs,
    RunCancellationScope? cancellationScope,
    String warningLabel = 'SessionStart',
  }) async {
    ShellCommandLaunch? launch;
    Process? process;
    ProcessTreeHandle? tree;
    RunCancellationResourceHandle? cancellationHandle;
    try {
      launch = await buildShellCommandLaunch(command);
      final environment = _environmentPolicy.buildChildEnvironment(
        purpose: ChildProcessPurpose.hook,
        inheritedEnvironment: _inheritedEnvironment(),
      );
      environment.addAll({
        'GIT_TERMINAL_PROMPT': '0',
        'GCM_INTERACTIVE': 'false',
        'SSH_ASKPASS_REQUIRE': 'never',
      });
      process = await Process.start(
        launch.executable,
        launch.arguments,
        workingDirectory: workingDirectory,
        runInShell: false,
        environment: environment,
        includeParentEnvironment: false,
      );
      tree = ProcessTreeController.attach(
        process,
        usesProcessGroup: launch.usesProcessGroup,
      );
      cancellationHandle = cancellationScope?.register(
        'hook:${process.pid}',
        () async {
          await tree?.terminate(gracePeriod: _terminationGrace);
        },
      );
      if (cancellationScope != null && !cancellationScope.isPublicationOpen) {
        await tree.terminate(gracePeriod: _terminationGrace);
        return _failure(warningLabel, 'was cancelled');
      }
      try {
        process.stdin.write(jsonEncode(stdinPayload));
      } catch (_) {}
      unawaited(process.stdin.close().catchError((_) {}));
      await launch.startGate?.writeAsString('owned');

      final stdoutFuture = _collectStdout(process.stdout, _maxStdoutChars);
      final stderrFuture = _collectStdout(process.stderr, _maxStderrChars);
      final outcome = await _waitForOutcome(
        process: process,
        timeoutMs: timeoutMs,
        cancellationScope: cancellationScope,
      );
      switch (outcome) {
        case _HookWaitCompleted(:final exitCode):
          await tree.completeNaturally(gracePeriod: _terminationGrace);
          final stdout = await stdoutFuture;
          if (exitCode != 0) {
            final stderr = (await stderrFuture).text.trim();
            final failure = _failure(
              warningLabel,
              'exited with code $exitCode',
            );
            return HookCommandResult(
              failed: true,
              failureReason: failure.failureReason,
              exitCode: exitCode,
              stderr: stderr.isEmpty ? null : stderr,
            );
          }
          if (stdout.truncated && stdout.text.trimLeft().startsWith('{')) {
            return _failure(warningLabel, 'exceeded the output limit');
          }
          return _resultFromStdout(stdout.text);
        case _HookWaitTimedOut():
          await tree.terminate(gracePeriod: _terminationGrace);
          return _failure(warningLabel, 'timed out');
        case _HookWaitCancelled():
          await tree.terminate(gracePeriod: _terminationGrace);
          return _failure(warningLabel, 'was cancelled');
      }
    } catch (_) {
      if (tree != null) {
        try {
          await tree.terminate(gracePeriod: _terminationGrace);
        } catch (_) {}
      } else if (process != null) {
        try {
          process.kill(ProcessSignal.sigkill);
        } catch (_) {}
      }
      return _failure(warningLabel, 'failed to start');
    } finally {
      cancellationHandle?.release();
      final cleanupDirectory = launch?.cleanupDirectory;
      if (cleanupDirectory != null) {
        try {
          await cleanupDirectory.delete(recursive: true);
        } catch (_) {}
      }
    }
  }

  HookCommandResult _failure(String label, String reason) {
    _logger.warning('Hook command for $label $reason.');
    return HookCommandResult(failed: true, failureReason: reason);
  }

  HookCommandResult _resultFromStdout(String stdout) {
    final trimmed = stdout.trim();
    if (trimmed.isEmpty) return const HookCommandResult();
    if (trimmed.startsWith('{')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map) {
          final hookSpecific = decoded['hookSpecificOutput'];
          String? context;
          String? decision;
          String? reason;
          if (hookSpecific is Map) {
            final additional = hookSpecific['additionalContext'];
            if (additional is String && additional.trim().isNotEmpty) {
              context = additional.trim();
            }
            final rawDecision = hookSpecific['permissionDecision'];
            if (rawDecision is String) decision = rawDecision;
            final rawReason = hookSpecific['permissionDecisionReason'];
            if (rawReason is String && rawReason.trim().isNotEmpty) {
              reason = rawReason.trim();
            }
          }
          final rawTopDecision = decoded['decision'];
          final rawTopReason = decoded['reason'];
          return HookCommandResult(
            text: context,
            additionalContext: context,
            permissionDecision: decision,
            permissionDecisionReason: reason,
            decision: rawTopDecision is String ? rawTopDecision : null,
            decisionReason: rawTopReason is String && rawTopReason.trim().isNotEmpty
                ? rawTopReason.trim()
                : null,
          );
        }
      } on FormatException {
        // Invalid JSON is ordinary stdout text.
      }
    }
    return HookCommandResult(text: trimmed);
  }

  Future<_CapturedStdout> _collectStdout(
    Stream<List<int>> stream,
    int maxChars,
  ) async {
    final capture = _CapturedStdout();
    await for (final chunk in stream.transform(
      const Utf8Decoder(allowMalformed: true),
    )) {
      capture.totalChars += chunk.length;
      if (capture.buffer.length >= maxChars) {
        capture.truncated = capture.totalChars > maxChars;
        continue;
      }
      final remaining = maxChars - capture.buffer.length;
      if (chunk.length <= remaining) {
        capture.buffer.write(chunk);
      } else {
        capture.buffer.write(chunk.substring(0, remaining));
        capture.truncated = true;
      }
    }
    capture.truncated = capture.truncated || capture.totalChars > maxChars;
    return capture;
  }

  Future<_HookWaitOutcome> _waitForOutcome({
    required Process process,
    required int timeoutMs,
    required RunCancellationScope? cancellationScope,
  }) {
    final completer = Completer<_HookWaitOutcome>();
    Timer? timer;
    void complete(_HookWaitOutcome outcome) {
      if (completer.isCompleted) return;
      timer?.cancel();
      completer.complete(outcome);
    }

    timer = Timer(Duration(milliseconds: timeoutMs), () {
      complete(const _HookWaitTimedOut());
    });
    if (cancellationScope != null) {
      unawaited(
        cancellationScope.whenCancelled.then((_) {
          complete(const _HookWaitCancelled());
        }),
      );
    }
    unawaited(
      process.exitCode.then((exitCode) {
        complete(_HookWaitCompleted(exitCode));
      }),
    );
    return completer.future;
  }
}

class _CapturedStdout {
  final StringBuffer buffer = StringBuffer();
  int totalChars = 0;
  bool truncated = false;

  String get text => buffer.toString();
}

sealed class _HookWaitOutcome {
  const _HookWaitOutcome();
}

final class _HookWaitCompleted extends _HookWaitOutcome {
  const _HookWaitCompleted(this.exitCode);
  final int exitCode;
}

final class _HookWaitTimedOut extends _HookWaitOutcome {
  const _HookWaitTimedOut();
}

final class _HookWaitCancelled extends _HookWaitOutcome {
  const _HookWaitCancelled();
}
