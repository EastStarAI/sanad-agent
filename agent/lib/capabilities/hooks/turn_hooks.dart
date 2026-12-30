import 'package:logging/logging.dart';
import 'package:uuid/uuid.dart';

import '../../core/models/llm_finish_reason.dart';
import '../../core/models/message.dart';
import '../../engine/runtime/run_cancellation_scope.dart';
import '../../evolution/db/message_history_identity.dart';
import '../mcp/sanad_settings_store.dart';
import 'hook_command_runner.dart';
import 'hook_settings.dart';

/// Owns the turn-boundary events (`UserPromptSubmit`, `Stop`,
/// `SubagentStop`) seated in the runner stream loop with the same parser,
/// runner, and output bound as the other hooks.
///
/// `UserPromptSubmit` output reaches the model with its message as one
/// machine-origin `hook_output` entry, like `SessionStart`; it cannot refuse
/// the message (exit code 2 is one warning and no entry). `Stop` /
/// `SubagentStop` can keep the agent going in the same turn: exit code 2
/// (stderr is the reason) or a JSON `decision` of `block` (with `reason`)
/// appends the reason as a `hook_output` entry and the caller continues the
/// turn. At most [maxStopContinuations] continuations per turn, then the
/// turn ends with one warning. Failures, timeouts, and a user Stop (closed
/// cancellation scope) never continue the turn.
class TurnHookService {
  TurnHookService({
    SanadSettingsStore? settingsStore,
    HookSettingsLoader? loader,
    HookCommandRunner? commandRunner,
    String? Function(String sessionId)? workspacePathFor,
    Map<String, dynamic>? Function(String sessionId)? conversationHooksFor,
    String? userHomeDirectory,
    void Function(String sessionId, Message message)? onEntryAppended,
    Logger? logger,
  }) : _logger = logger ?? Logger('SessionStartHooks'),
       _loader =
           loader ??
           HookSettingsLoader(settingsStore: settingsStore, logger: logger),
       _commandRunner = commandRunner ?? HookCommandRunner(logger: logger),
       _workspacePathFor = workspacePathFor,
       _conversationHooksFor = conversationHooksFor,
       _userHomeDirectory = userHomeDirectory,
       _onEntryAppended = onEntryAppended;

  static const int maxStopContinuations = 3;
  static const _uuid = Uuid();

  final Logger _logger;
  final HookSettingsLoader _loader;
  final HookCommandRunner _commandRunner;
  final String? Function(String sessionId)? _workspacePathFor;
  final Map<String, dynamic>? Function(String sessionId)? _conversationHooksFor;
  final String? _userHomeDirectory;

  /// Publishes each committed entry live, exactly like SessionStart
  /// (`hook_output` canonical event through the gateway family).
  final void Function(String sessionId, Message message)? _onEntryAppended;
  final Map<String, int> _stopContinuations = {};
  final Set<String> _limitWarnedSessions = {};

  /// Runs UserPromptSubmit hooks for one user message and appends their
  /// bounded combined output as one machine entry. Never throws and never
  /// refuses the message.
  Future<void> runUserPromptSubmit({
    required String sessionId,
    required String prompt,
    required Future<void> Function(Message message) appendEntry,
    RunCancellationScope? cancellationScope,
  }) async {
    final text = await _collect(
      sessionId: sessionId,
      event: HookEvent.userPromptSubmit,
      extraPayload: {'prompt': prompt},
      cancellationScope: cancellationScope,
    );
    if (text == null) return;
    if (!_open(cancellationScope)) return;
    final message = _entry(HookEvent.userPromptSubmit, text);
    try {
      await appendEntry(message);
      _onEntryAppended?.call(sessionId, message);
    } catch (_) {
      _logger.warning(
        'UserPromptSubmit hook skipped after an unexpected error.',
      );
    }
  }

  /// Runs the Stop (or SubagentStop) commands once and returns the
  /// continuation reason when a hook blocks the end, else null. The first
  /// blocking command wins. Never throws.
  Future<String?> runStop({
    required String sessionId,
    HookEvent event = HookEvent.stop,
    bool stopHookActive = false,
    RunCancellationScope? cancellationScope,
  }) async {
    if (event != HookEvent.stop && event != HookEvent.subagentStop) {
      return null;
    }
    try {
      final commands = await _commands(event, sessionId);
      if (commands.isEmpty) return null;
      final cwd = _cwd(sessionId);
      if (cwd == null) return null;
      for (final command in commands) {
        if (!_open(cancellationScope)) return null;
        final result = await _commandRunner.run(
          command: command.command,
          workingDirectory: cwd,
          stdinPayload: {
            'session_id': sessionId,
            'cwd': cwd,
            'hook_event_name': event.wireName,
            'stop_hook_active': stopHookActive,
          },
          timeoutMs: command.timeoutMs,
          cancellationScope: cancellationScope,
          warningLabel: event.wireName,
        );
        if (result.exitCode == 2) {
          return _reasonOrDefault(event, result.stderr);
        }
        if (!result.failed && result.decision == 'block') {
          return _reasonOrDefault(
            event,
            result.decisionReason ?? result.additionalContext,
          );
        }
      }
      return null;
    } catch (_) {
      _logger.warning(
        '${event.wireName} hook skipped after an unexpected error.',
      );
      return null;
    }
  }

  /// The Stop seat: when a hook blocks this turn's end, appends the reason
  /// as a hook entry and returns it so the caller continues the same turn.
  /// At most [maxStopContinuations] per turn (until [resetStopContinuations]
  /// at the next turn start); past the limit it warns once and returns null
  /// so the turn really ends. Never throws.
  Future<String?> claimStopContinuation({
    required String sessionId,
    required HookEvent event,
    required Future<void> Function(Message message) appendEntry,
    LLMFinishReason finishReason = LLMFinishReason.stop,
    RunCancellationScope? cancellationScope,
  }) async {
    // Only a normally completed answer can continue: a provider limit
    // (`length`), an exhausted incomplete reply, a failure, or a
    // cancellation ends the turn without asking the hook.
    if (finishReason != LLMFinishReason.stop &&
        finishReason != LLMFinishReason.unknown) {
      return null;
    }
    if (!_open(cancellationScope)) return null;
    final count = _stopContinuations[sessionId] ?? 0;
    if (count >= maxStopContinuations) {
      if (_limitWarnedSessions.add(sessionId)) {
        _logger.warning(
          '${event.wireName} hook continuation limit of '
          '$maxStopContinuations reached; the turn ends.',
        );
      }
      return null;
    }
    final reason = await runStop(
      sessionId: sessionId,
      event: event,
      stopHookActive: count > 0,
      cancellationScope: cancellationScope,
    );
    if (reason == null || !_open(cancellationScope)) return null;
    final message = _entry(event, reason);
    try {
      await appendEntry(message);
      _onEntryAppended?.call(sessionId, message);
    } catch (_) {
      _logger.warning(
        '${event.wireName} hook skipped after an unexpected error.',
      );
      return null;
    }
    _stopContinuations[sessionId] = count + 1;
    return reason;
  }

  /// Re-arms the continuation limit for a session's next turn.
  void resetStopContinuations(String sessionId) {
    _stopContinuations.remove(sessionId);
    _limitWarnedSessions.remove(sessionId);
  }

  Future<String?> _collect({
    required String sessionId,
    required HookEvent event,
    required Map<String, dynamic> extraPayload,
    RunCancellationScope? cancellationScope,
  }) async {
    if (!_open(cancellationScope)) return null;
    try {
      final commands = await _commands(event, sessionId);
      if (commands.isEmpty) return null;
      final cwd = _cwd(sessionId);
      if (cwd == null) return null;
      final texts = <String>[];
      for (final command in commands) {
        if (!_open(cancellationScope)) return null;
        final result = await _commandRunner.run(
          command: command.command,
          workingDirectory: cwd,
          stdinPayload: {
            'session_id': sessionId,
            'cwd': cwd,
            'hook_event_name': event.wireName,
            ...extraPayload,
          },
          timeoutMs: command.timeoutMs,
          cancellationScope: cancellationScope,
          warningLabel: event.wireName,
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

  /// Stat-cached load: nothing configured costs stamps, never a read, and
  /// never a process. Matchers are ignored for these events, so every
  /// group's commands run in general-then-workspace order.
  Future<List<HookCommand>> _commands(HookEvent event, String sessionId) async {
    final workspacePath = _workspacePathFor?.call(sessionId)?.trim() ?? '';
    final groups = await _loader.loadCached(
      event,
      workspacePath: workspacePath.isEmpty ? null : workspacePath,
      conversationDocument: _conversationHooksFor?.call(sessionId),
    );
    return [for (final group in groups) ...group.commands];
  }

  String? _cwd(String sessionId) {
    final workspacePath = _workspacePathFor?.call(sessionId)?.trim() ?? '';
    return hookWorkingDirectory(workspacePath, _userHomeDirectory);
  }

  Message _entry(HookEvent event, String text) => Message(
    role: MessageRole.user,
    content: text,
    metadata: {
      'message_id': 'hook:${_uuid.v4()}',
      MessageHistoryIdentity.originKindKey:
          MessageHistoryIdentity.hookOriginKind,
      'hook_event': event.wireName,
      'received_at': DateTime.now().toUtc().toIso8601String(),
    },
  );

  String _reasonOrDefault(HookEvent event, String? reason) {
    final trimmed = reason?.trim() ?? '';
    if (trimmed.isNotEmpty) return _bounded(trimmed);
    return 'The ${event.wireName} hook asked the agent to continue.';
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

