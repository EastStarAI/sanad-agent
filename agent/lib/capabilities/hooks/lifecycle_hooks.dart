import 'package:logging/logging.dart';

import '../../core/secrets_redactor.dart';
import '../../engine/runtime/tool_call_runner.dart';
import '../mcp/sanad_settings_store.dart';
import 'hook_command_runner.dart';
import 'hook_settings.dart';

/// Owns the beside-the-conversation events (`PermissionRequest`,
/// `Notification`, `SessionEnd`). Their seats fire these runs without
/// awaiting them: output is ignored, they never delay or answer a pending
/// request, and `SessionEnd` never blocks an archive or deletion. The
/// workspace and working directory are resolved before the first await so a
/// fire-and-forget `SessionEnd` still reads the ending conversation's
/// workspace settings after its row is gone. Nothing configured: the
/// stat-cached load finds no commands, so no read and no process.
class LifecycleHookService {
  LifecycleHookService({
    SanadSettingsStore? settingsStore,
    HookSettingsLoader? loader,
    HookCommandRunner? commandRunner,
    String? Function(String sessionId)? workspacePathFor,
    Map<String, dynamic>? Function(String sessionId)? conversationHooksFor,
    String? userHomeDirectory,
    void Function(String sessionId)? onSessionEnd,
    Logger? logger,
  }) : _logger = logger ?? Logger('SessionStartHooks'),
       _loader =
           loader ??
           HookSettingsLoader(settingsStore: settingsStore, logger: logger),
       _commandRunner = commandRunner ?? HookCommandRunner(logger: logger),
       _workspacePathFor = workspacePathFor,
       _conversationHooksFor = conversationHooksFor,
       _userHomeDirectory = userHomeDirectory,
       _onSessionEnd = onSessionEnd;

  static const _redactor = SecretsRedactor();

  /// Notification kinds, as a `Notification` matcher sees them.
  static const kindPermission = 'permission';
  static const kindQuestion = 'question';
  static const kindSecret = 'secret';

  /// SessionEnd reasons, as a `SessionEnd` matcher sees them.
  static const reasonArchive = 'archive';
  static const reasonDelete = 'delete';

  final Logger _logger;
  final HookSettingsLoader _loader;
  final HookCommandRunner _commandRunner;
  final String? Function(String sessionId)? _workspacePathFor;
  final Map<String, dynamic>? Function(String sessionId)? _conversationHooksFor;
  final String? _userHomeDirectory;

  /// Clears per-session hook state (the turn continuation counters) when a
  /// conversation ends, so deleted sessions do not leak entries.
  final void Function(String sessionId)? _onSessionEnd;

  /// Runs the PermissionRequest commands matching [toolName] beside the
  /// pending permission request. Output ignored; never throws.
  Future<void> runPermissionRequest({
    required String sessionId,
    required String toolName,
    required Map<String, dynamic> toolInput,
  }) async {
    final workspacePath = _workspacePathFor?.call(sessionId)?.trim() ?? '';
    final cwd = hookWorkingDirectory(workspacePath, _userHomeDirectory);
    if (cwd == null) return;
    // A call routed through the tool_call bridge matches and is described
    // as its real target, exactly like the tool-event seats.
    final identity = ToolCallRunner.hookIdentityFor(toolName, toolInput);
    await _run(
      HookEvent.permissionRequest,
      sessionId,
      workspacePath,
      cwd,
      select: (groups) => [
        for (final group in groups)
          if (group.matchesTool(identity.name)) ...group.commands,
      ],
      payload: {
        'session_id': sessionId,
        'cwd': cwd,
        'hook_event_name': HookEvent.permissionRequest.wireName,
        'tool_name': identity.name,
        // Same rule as the tool events: redactMap hides values under
        // sensitive field names as well as secret-shaped strings.
        'tool_input': _redactor.redactMap(identity.arguments),
      },
    );
  }

  /// Runs the Notification commands matching [kind] (`permission`,
  /// `question`, or `secret`) beside the wait for the user. The message is
  /// redacted and bounded, so no secret content reaches the command.
  Future<void> runNotification({
    required String sessionId,
    required String kind,
    required String message,
  }) async {
    final workspacePath = _workspacePathFor?.call(sessionId)?.trim() ?? '';
    final cwd = hookWorkingDirectory(workspacePath, _userHomeDirectory);
    if (cwd == null) return;
    await _run(
      HookEvent.notification,
      sessionId,
      workspacePath,
      cwd,
      select: (groups) => [
        for (final group in groups)
          if (group.matchesKind(kind)) ...group.commands,
      ],
      payload: {
        'session_id': sessionId,
        'cwd': cwd,
        'hook_event_name': HookEvent.notification.wireName,
        'kind': kind,
        'message': _bounded(_redactor.redact(message)),
      },
    );
  }

  /// Runs the SessionEnd commands matching [reason] (`archive` or
  /// `delete`) beside the ending. Output ignored; never throws and never
  /// blocks the ending.
  Future<void> runSessionEnd({
    required String sessionId,
    required String reason,
  }) async {
    // Everything stays inside the try: this runs unawaited beside a
    // deletion, so even a filesystem error while resolving the working
    // directory must not escape. Resolution is still synchronous before
    // the first await, ahead of the row removal.
    try {
      _onSessionEnd?.call(sessionId);
      final workspacePath = _workspacePathFor?.call(sessionId)?.trim() ?? '';
      final cwd = hookWorkingDirectory(workspacePath, _userHomeDirectory);
      if (cwd == null) return;
      await _run(
        HookEvent.sessionEnd,
        sessionId,
        workspacePath,
        cwd,
        select: (groups) => [
          for (final group in groups)
            if (group.matchesKind(reason)) ...group.commands,
        ],
        payload: {
          'session_id': sessionId,
          'cwd': cwd,
          'hook_event_name': HookEvent.sessionEnd.wireName,
          'reason': reason,
        },
      );
    } catch (_) {
      _logger.warning('SessionEnd hook skipped after an unexpected error.');
    }
  }

  Future<void> _run(
    HookEvent event,
    String sessionId,
    String workspacePath,
    String cwd, {
    required List<HookCommand> Function(List<HookGroup> groups) select,
    required Map<String, dynamic> payload,
  }) async {
    try {
      final groups = await _loader.loadCached(
        event,
        workspacePath: workspacePath.isEmpty ? null : workspacePath,
        conversationDocument: _conversationHooksFor?.call(sessionId),
      );
      final commands = select(groups);
      if (commands.isEmpty) return;
      for (final command in commands) {
        await _commandRunner.run(
          command: command.command,
          workingDirectory: cwd,
          stdinPayload: payload,
          timeoutMs: command.timeoutMs,
          warningLabel: event.wireName,
        );
      }
    } catch (_) {
      _logger.warning(
        '${event.wireName} hook skipped after an unexpected error.',
      );
    }
  }

  static String _bounded(String text) {
    const max = HooksConfig.maxOutputChars;
    if (text.length <= max) return text;
    final omitted = text.length - max;
    final cut = text.substring(0, max).trimRight();
    return '$cut\n\n... [hook output truncated: $omitted characters omitted] ...';
  }
}
