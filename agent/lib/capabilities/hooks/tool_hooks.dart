import 'dart:io';

import 'package:logging/logging.dart';

import '../../core/secrets_redactor.dart';
import '../../engine/runtime/run_cancellation_scope.dart';
import '../mcp/sanad_settings_store.dart';
import 'hook_command_runner.dart';
import 'hook_settings.dart';

/// The outcome of the PreToolUse seat for one tool call.
class ToolPreHookOutcome {
  const ToolPreHookOutcome({
    this.denied = false,
    this.denyText,
    this.additionalContext,
  });

  /// A refusal never runs the tool nor shows its permission question;
  /// [denyText] is the failed result (hook name + stderr/reason).
  final bool denied;
  final String? denyText;

  /// Bounded combined `additionalContext` for the tool's own result.
  final String? additionalContext;
}

/// Owns the tool-event hooks, seated in `ToolCallRunner` (root and
/// sub-agent alike) with the same parser, runner, and output bound as the
/// other hooks. A tool hook can only refuse: exit 2 or JSON `deny` stops
/// the call before its permission question; `allow`/`ask` are ignored with
/// one warning (a hook never grants a permission); other failures/timeouts
/// never block. Post output goes back to the runner to append to the
/// tool's own result — never a history entry. Nothing configured: the
/// stat-cached load finds no commands, so no read and no process.
class ToolHookService {
  ToolHookService({
    SanadSettingsStore? settingsStore,
    HookSettingsLoader? loader,
    HookCommandRunner? commandRunner,
    String? Function(String sessionId)? workspacePathFor,
    String? userHomeDirectory,
    Logger? logger,
  }) : _logger = logger ?? Logger('SessionStartHooks'),
       _loader =
           loader ??
           HookSettingsLoader(settingsStore: settingsStore, logger: logger),
       _commandRunner = commandRunner ?? HookCommandRunner(logger: logger),
       _workspacePathFor = workspacePathFor,
       _userHomeDirectory = userHomeDirectory;

  static const String preToolLabel = '[PreToolUse hook output]';
  static const String postToolLabel = '[PostToolUse hook output]';
  static const String postToolFailureLabel = '[PostToolUseFailure hook output]';

  static const _redactor = SecretsRedactor();

  final Logger _logger;
  final HookSettingsLoader _loader;
  final HookCommandRunner _commandRunner;
  final String? Function(String sessionId)? _workspacePathFor;
  final String? _userHomeDirectory;

  /// Runs the matching PreToolUse commands in order before the tool (and
  /// before its permission question). The first refusal stops the seat.
  /// Never throws.
  Future<ToolPreHookOutcome> runPreToolUse({
    required String sessionId,
    required String toolName,
    required Map<String, dynamic> toolInput,
    RunCancellationScope? cancellationScope,
  }) async {
    try {
      final commands = await _matchingCommands(
        HookEvent.preToolUse,
        sessionId: sessionId,
        toolName: toolName,
      );
      if (commands.isEmpty) return const ToolPreHookOutcome();
      final cwd = _cwd(sessionId);
      if (cwd == null) return const ToolPreHookOutcome();
      final contexts = <String>[];
      for (final command in commands) {
        if (!_open(cancellationScope)) return const ToolPreHookOutcome();
        final result = await _commandRunner.run(
          command: command.command,
          workingDirectory: cwd,
          stdinPayload: _payload(
            HookEvent.preToolUse,
            sessionId,
            cwd,
            toolName,
            toolInput,
          ),
          timeoutMs: command.timeoutMs,
          cancellationScope: cancellationScope,
          warningLabel: '${HookEvent.preToolUse.wireName} ($toolName)',
        );
        if (result.exitCode == 2) {
          return ToolPreHookOutcome(
            denied: true,
            denyText: _denyText(toolName, result.stderr),
          );
        }
        if (result.failed) continue;
        final decision = result.permissionDecision;
        if (decision == 'deny') {
          return ToolPreHookOutcome(
            denied: true,
            denyText: _denyText(toolName, result.permissionDecisionReason),
          );
        }
        if (decision == 'allow' || decision == 'ask') {
          _logger.warning(
            'PreToolUse hook returned permissionDecision "$decision" for '
            '$toolName; a hook never grants a permission, so it is ignored.',
          );
        }
        final context = result.additionalContext;
        if (context != null && context.isNotEmpty) contexts.add(context);
      }
      if (contexts.isEmpty || !_open(cancellationScope)) {
        return const ToolPreHookOutcome();
      }
      return ToolPreHookOutcome(
        additionalContext: _bounded(contexts.join('\n\n')),
      );
    } catch (_) {
      _logger.warning('PreToolUse hook skipped after an unexpected error.');
      return const ToolPreHookOutcome();
    }
  }

  /// Runs the matching PostToolUse (or, when [failed], PostToolUseFailure)
  /// commands in order after the tool finished, and returns their bounded
  /// combined output, or null when no hook produced output. Never throws.
  Future<String?> runPostToolUse({
    required bool failed,
    required String sessionId,
    required String toolName,
    required Map<String, dynamic> toolInput,
    required String toolResponse,
    RunCancellationScope? cancellationScope,
  }) async {
    final event = failed ? HookEvent.postToolUseFailure : HookEvent.postToolUse;
    try {
      final commands = await _matchingCommands(
        event,
        sessionId: sessionId,
        toolName: toolName,
      );
      if (commands.isEmpty) return null;
      final cwd = _cwd(sessionId);
      if (cwd == null) return null;
      final texts = <String>[];
      for (final command in commands) {
        if (!_open(cancellationScope)) return null;
        final result = await _commandRunner.run(
          command: command.command,
          workingDirectory: cwd,
          stdinPayload: _payload(
            event,
            sessionId,
            cwd,
            toolName,
            toolInput,
            toolResponse: toolResponse,
          ),
          timeoutMs: command.timeoutMs,
          cancellationScope: cancellationScope,
          warningLabel: '${event.wireName} ($toolName)',
        );
        final text = result.text;
        if (!result.failed && text != null && text.isNotEmpty) {
          texts.add(text);
        }
      }
      if (texts.isEmpty || !_open(cancellationScope)) return null;
      return _bounded(texts.join('\n\n'));
    } catch (_) {
      _logger.warning(
        '${event.wireName} hook skipped after an unexpected error.',
      );
      return null;
    }
  }

  String _denyText(String toolName, String? reason) {
    final bounded = reason == null || reason.trim().isEmpty
        ? 'the hook refused this tool call.'
        : _bounded(reason.trim());
    return 'Error: PreToolUse hook denied $toolName. $bounded';
  }

  Future<List<HookCommand>> _matchingCommands(
    HookEvent event, {
    required String sessionId,
    required String toolName,
  }) async {
    final workspacePath = _workspacePathFor?.call(sessionId)?.trim() ?? '';
    // Stat-cached: an unconfigured tool call costs stamps, never a read,
    // and never a process.
    final groups = await _loader.loadCached(
      event,
      workspacePath: workspacePath.isEmpty ? null : workspacePath,
    );
    return [
      for (final group in groups)
        if (group.matchesTool(toolName)) ...group.commands,
    ];
  }

  Map<String, dynamic> _payload(
    HookEvent event,
    String sessionId,
    String cwd,
    String toolName,
    Map<String, dynamic> toolInput, {
    String? toolResponse,
  }) => {
    'session_id': sessionId,
    'cwd': cwd,
    'hook_event_name': event.wireName,
    'tool_name': toolName,
    'tool_input': _sanitized(toolInput),
    if (toolResponse != null)
      'tool_response': _bounded(_redactor.redact(toolResponse)),
  };

  /// Deep-copies tool input with secret-shaped strings redacted (the
  /// runner already hides the `view_image` path).
  static Map<String, dynamic> _sanitized(Map<String, dynamic> input) => {
    for (final entry in input.entries) entry.key: _sanitizedValue(entry.value),
  };

  static Object? _sanitizedValue(Object? value) {
    if (value is String) return _redactor.redact(value);
    if (value is Map) {
      return {
        for (final e in value.entries)
          e.key.toString(): _sanitizedValue(e.value),
      };
    }
    if (value is List) return [for (final item in value) _sanitizedValue(item)];
    return value;
  }

  String? _cwd(String sessionId) {
    final workspacePath = _workspacePathFor?.call(sessionId)?.trim() ?? '';
    if (workspacePath.isNotEmpty && Directory(workspacePath).existsSync()) {
      return workspacePath;
    }
    final home = _userHomeDirectory?.trim();
    if (home != null && home.isNotEmpty) return home;
    final envHome =
        (Platform.environment['HOME'] ??
                Platform.environment['USERPROFILE'] ??
                '')
            .trim();
    return envHome.isEmpty ? null : envHome;
  }

  static bool _open(RunCancellationScope? scope) =>
      scope?.isPublicationOpen ?? true;

  static String _bounded(String text) {
    const max = HooksConfig.maxOutputChars;
    if (text.length <= max) return text;
    final omitted = text.length - max;
    final cut = text.substring(0, max).trimRight();
    return '$cut\n\n... [hook output truncated: $omitted characters omitted] ...';
  }
}
