import 'dart:async';
import 'dart:io';

import 'package:args/command_runner.dart';

import '../../../capabilities/runtime/workspace_path_resolver.dart';
import '../../artifacts/run_artifacts.dart';
import '../../client/cli_turn_client.dart';
import '../../oneshot/conversation_hooks_settings.dart';
import '../../oneshot/oneshot_runner.dart';
import '../sanad_command.dart';

/// Command to execute a one-shot task or instruction without entering interactive chat.
class RunCommand extends SanadCommand {
  final OneshotRunner? runnerOverride;
  final StdinReader? stdinReader;
  final ClientFactory? clientFactory;
  final CliTurnClient? clientOverride;
  final Stream<ProcessSignal>? signalStream;
  final void Function(RunLifecycleEvent event)? eventSink;

  RunCommand({
    super.customAction,
    this.runnerOverride,
    this.stdinReader,
    this.clientFactory,
    this.clientOverride,
    this.signalStream,
    this.eventSink,
  }) {
    addCommonOptions(argParser);
    argParser
      ..addOption(
        'prompt',
        abbr: 'p',
        help: 'One-shot prompt or instruction to execute',
      )
      ..addOption(
        'brief-file',
        abbr: 'b',
        help: 'Path to brief file containing task prompt instructions',
      )
      ..addOption(
        'execution-root',
        help:
            'Filesystem execution context; may accompany --workspace to target an isolated worktree',
      )
      ..addOption(
        'settings',
        help:
            'JSON file whose "hooks" document is stored with this conversation '
            'and run beside the general and workspace hooks; {"hooks": {}} '
            'clears the conversation hooks',
        valueHelp: 'file',
      )
      ..addOption(
        'thinking-mode',
        help:
            'Explicit thinking option id for the route (for example: high, off)',
        allowed: cliThinkingModes,
      )
      ..addOption(
        'out-dir',
        abbr: 'o',
        help:
            'Output directory where result.json and timeline events are written',
      )
      ..addFlag(
        'events',
        help:
            'Stream machine-readable NDJSON lifecycle events during execution',
        negatable: false,
      )
      ..addFlag(
        'allow-all-tools',
        help: 'DANGER: automatically approve every gated tool for this one run',
        negatable: false,
      )
      ..addOption(
        'reconnect-timeout',
        help:
            'Maximum seconds to wait for daemon reconnect across restart (1-86400, default 60)',
        valueHelp: 'seconds',
      )
      ..addFlag(
        'no-stdin',
        help:
            'Ignore piped stdin instead of appending it to the prompt; use it inside shell read loops so the loop input is not consumed',
        negatable: false,
      );
  }

  @override
  String get name => 'run';

  @override
  String get description =>
      'Execute a one-shot task or instruction without entering interactive chat';

  @override
  String get invocation => 'sanad run <prompt> [options]';

  String? get promptOption => getOption('prompt');
  bool get allowAllTools => getFlag('allow-all-tools');

  @override
  Future<int> execute() async {
    final briefFile = getOption('brief-file');
    final restArgs = argResults?.rest ?? const [];
    final restPrompt = restArgs.join(' ').trim();
    final optPrompt = promptOption?.trim() ?? '';

    String effectivePrompt = '';
    if (briefFile != null && briefFile.trim().isNotEmpty) {
      if (optPrompt.isNotEmpty || restPrompt.isNotEmpty) {
        final extras = [
          if (optPrompt.isNotEmpty) '--prompt',
          for (final arg in restArgs) '"$arg"',
        ].join(', ');
        stderrSink.writeln(
          'Error: --brief-file cannot be combined with a prompt; unexpected '
          'argument(s): $extras. Check that every option value follows its '
          'option (for example --thinking-mode off).',
        );
        return 2;
      }
      final file = File(briefFile.trim());
      if (!file.existsSync()) {
        stderrSink.writeln('Error: Brief file "$briefFile" does not exist.');
        return 2;
      }
      final content = file.readAsStringSync().trim();
      if (content.isEmpty) {
        stderrSink.writeln('Error: Brief file "$briefFile" is empty.');
        return 2;
      }
      effectivePrompt = content;
    } else {
      if (optPrompt.isNotEmpty && restPrompt.isNotEmpty) {
        effectivePrompt = '$optPrompt $restPrompt';
      } else if (optPrompt.isNotEmpty) {
        effectivePrompt = optPrompt;
      } else if (restPrompt.isNotEmpty) {
        effectivePrompt = restPrompt;
      }
    }

    final timeout = _parseTimeout(timeoutSeconds);
    final reconnectTimeout = _parseOptionalTimeout(
      getOption('reconnect-timeout'),
      '--reconnect-timeout',
    );
    final requestedWorkspace = workspace?.trim();
    final effectiveWorkspace = requestedWorkspace?.isNotEmpty == true
        ? requestedWorkspace
        : null;
    final cdPath = getOption('execution-root');
    final hasExecutionRoot = cdPath?.trim().isNotEmpty == true;
    if (effectiveWorkspace == null && !hasExecutionRoot) {
      stderrSink.writeln(
        'Error: One of --workspace or --execution-root is required.',
      );
      return 2;
    }
    String? normalizedExecutionRoot;
    if (hasExecutionRoot) {
      try {
        normalizedExecutionRoot = const WorkspacePathResolver()
            .validateAndNormalizeExecutionRoot(cdPath!);
      } on FileSystemException catch (e) {
        stderrSink.writeln(
          'Error: Invalid execution root: ${e.message} (${e.path})',
        );
        return 2;
      }
    }
    final outDir = getOption('out-dir');
    if (outDir != null && outDir.trim().isNotEmpty) {
      try {
        Directory(outDir.trim()).createSync(recursive: true);
      } catch (e) {
        stderrSink.writeln(
          'Error: Failed to create output directory "$outDir": $e',
        );
        return 2;
      }
    }

    // Conversation hooks are validated locally before any dispatch; the
    // document (never the path) travels in the turn metadata (Task 720).
    // An empty/blank --settings value is a present-but-unreadable path and
    // refuses the same way — it never silently runs without hooks.
    Map<String, dynamic>? conversationHooks;
    final settingsPath = getOption('settings');
    if (settingsPath != null) {
      try {
        conversationHooks = loadConversationHooksSettingsFile(settingsPath);
      } on FormatException catch (e) {
        stderrSink.writeln('Error: Invalid --settings file: ${e.message}');
        return 2;
      } on FileSystemException catch (e) {
        stderrSink.writeln(
          'Error: Invalid --settings file "$settingsPath": ${e.message}',
        );
        return 2;
      }
    }

    final streamEvents = getFlag('events');
    final runner =
        runnerOverride ??
        OneshotRunner(stdinReader: stdinReader, clientFactory: clientFactory);

    return await runner.run(
      prompt: effectivePrompt,
      workspace: effectiveWorkspace,
      session: session,
      model: model,
      provider: provider,
      thinking: thinking,
      thinkingMode: thinkingMode,
      quiet: quiet,
      json: json,
      standalone: standalone,
      gatewayUrl: gatewayUrl,
      sanadHome: sanadHome,
      allowAllTools: allowAllTools,
      timeout: timeout,
      stdoutSink: stdoutSink,
      stderrSink: stderrSink,
      client: clientOverride,
      signalStream: signalStream,
      outDir: outDir?.trim(),
      streamEvents: streamEvents,
      executionRoot: normalizedExecutionRoot,
      eventSink: eventSink,
      readStdin: !getFlag('no-stdin'),
      reconnectTimeout: reconnectTimeout,
      conversationHooks: conversationHooks,
    );
  }

  Duration? _parseOptionalTimeout(String? raw, String optionName) {
    if (raw == null) return null;
    final seconds = int.tryParse(raw);
    if (seconds == null || seconds < 1 || seconds > 86400) {
      throw UsageException(
        '$optionName must be a whole number of seconds from 1 to 86400.',
        usage,
      );
    }
    return Duration(seconds: seconds);
  }

  Duration _parseTimeout(String? raw) {
    if (raw == null) return const Duration(minutes: 5);
    final seconds = int.tryParse(raw);
    if (seconds == null || seconds < 1 || seconds > 86400) {
      throw UsageException(
        '--timeout must be a whole number of seconds from 1 to 86400.',
        usage,
      );
    }
    return Duration(seconds: seconds);
  }
}
