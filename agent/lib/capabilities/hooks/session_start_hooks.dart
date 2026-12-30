import 'dart:io';

import 'package:logging/logging.dart';
import 'package:uuid/uuid.dart';

import '../../core/models/message.dart';
import '../../engine/runtime/run_cancellation_scope.dart';
import '../../evolution/db/message_history_identity.dart';
import '../../interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import '../mcp/sanad_settings_store.dart';
import 'hook_command_runner.dart';
import 'hook_settings.dart';

/// Runner surface the hook seats need: the runner decides startup versus
/// resume from its loaded history and appends through its own machine entry
/// path, so hooks never write a second history timeline.
abstract interface class SessionStartHookHost {
  Future<void> runSessionStartTurnHooks({
    required bool priorHistory,
    required Message durableRoot,
  });
  Future<void> runSessionStartCompactionHooks({
    RunCancellationScope? cancellationScope,
  });
}

/// Runs configured SessionStart hooks and delivers non-empty output as one
/// machine-origin history entry through the runner's own append path.
class SessionStartHookService {
  SessionStartHookService({
    SanadSettingsStore? settingsStore,
    SessionStartHookLoader? loader,
    HookCommandRunner? commandRunner,
    String? Function(String sessionId)? workspacePathFor,
    String? userHomeDirectory,
    void Function(String sessionId, Message message)? onEntryAppended,
    Logger? logger,
  }) : _logger = logger ?? Logger('SessionStartHooks'),
       _loader =
           loader ??
           SessionStartHookLoader(
             settingsStore: settingsStore,
             logger: logger,
           ),
       _commandRunner =
           commandRunner ?? HookCommandRunner(logger: logger),
       _workspacePathFor = workspacePathFor,
       _userHomeDirectory = userHomeDirectory,
       _onEntryAppended = onEntryAppended;

  static const _uuid = Uuid();

  final Logger _logger;
  final SessionStartHookLoader _loader;
  final HookCommandRunner _commandRunner;
  final String? Function(String sessionId)? _workspacePathFor;
  final String? _userHomeDirectory;
  final void Function(String sessionId, Message message)? _onEntryAppended;
  final Set<String> _firedSessions = {};

  /// Runs startup/resume hooks at most once per conversation in this process.
  Future<void> runForTurn({
    required String sessionId,
    required HookSource source,
    required Future<void> Function(Message message) appendEntry,
    RunCancellationScope? cancellationScope,
  }) async {
    if (source == HookSource.compact) return;
    if (!_firedSessions.add(sessionId)) return;
    await _run(
      sessionId: sessionId,
      source: source,
      appendEntry: appendEntry,
      cancellationScope: cancellationScope,
    );
  }

  /// Runs compact hooks after every completed compaction.
  Future<void> runForCompaction({
    required String sessionId,
    required Future<void> Function(Message message) appendEntry,
    RunCancellationScope? cancellationScope,
  }) async {
    await _run(
      sessionId: sessionId,
      source: HookSource.compact,
      appendEntry: appendEntry,
      cancellationScope: cancellationScope,
    );
  }

  Future<void> _run({
    required String sessionId,
    required HookSource source,
    required Future<void> Function(Message message) appendEntry,
    RunCancellationScope? cancellationScope,
  }) async {
    if (cancellationScope != null && !cancellationScope.isPublicationOpen) {
      return;
    }
    try {
      final workspacePath = _workspacePathFor?.call(sessionId)?.trim() ?? '';
      final cwd = _workingDirectory(workspacePath);
      if (cwd == null || cwd.isEmpty) {
        _logger.warning(
          'SessionStart hook skipped: no working directory is available.',
        );
        return;
      }
      final groups = await _loader.load(
        workspacePath: workspacePath.isEmpty ? null : workspacePath,
      );
      final matching = [
        for (final group in groups)
          if (group.matches(source)) ...group.commands,
      ];
      if (matching.isEmpty) return;
      final stdinPayload = {
        'session_id': sessionId,
        'cwd': cwd,
        'hook_event_name': HookEvent.sessionStart.wireName,
        'source': source.name,
      };
      final texts = <String>[];
      for (final command in matching) {
        if (cancellationScope != null && !cancellationScope.isPublicationOpen) {
          return;
        }
        final result = await _commandRunner.run(
          command: command.command,
          workingDirectory: cwd,
          stdinPayload: stdinPayload,
          timeoutMs: command.timeoutMs,
          cancellationScope: cancellationScope,
          warningLabel: '${HookEvent.sessionStart.wireName} (${source.name})',
        );
        final text = result.text;
        if (text != null && text.isNotEmpty) texts.add(text);
      }
      if (texts.isEmpty) return;
      if (cancellationScope != null && !cancellationScope.isPublicationOpen) {
        return;
      }
      final content = _boundedOutput(texts.join('\n\n'));
      final message = Message(
        role: MessageRole.user,
        content: content,
        metadata: {
          'message_id': 'hook:${_uuid.v4()}',
          MessageHistoryIdentity.originKindKey:
              MessageHistoryIdentity.hookOriginKind,
          'hook_event': HookEvent.sessionStart.wireName,
          'hook_source': source.name,
          'received_at': DateTime.now().toUtc().toIso8601String(),
        },
      );
      await appendEntry(message);
      _onEntryAppended?.call(sessionId, message);
    } catch (_) {
      _logger.warning(
        'SessionStart hook skipped after an unexpected error.',
      );
    }
  }

  /// The live canonical copy of one committed hook entry, carrying the same
  /// id and metadata the history projection gives the persisted row.
  static CanonicalEvent entryEvent(String sessionId, Message message) {
    final metadata = message.metadata ?? const <String, dynamic>{};
    final messageId = metadata['message_id']?.toString() ?? '';
    final hookEvent =
        metadata['hook_event']?.toString() ?? HookEvent.sessionStart.wireName;
    final hookSource = metadata['hook_source']?.toString() ?? '';
    final timestamp =
        metadata['received_at']?.toString() ??
        DateTime.now().toUtc().toIso8601String();
    return CanonicalEvent(
      type: CanonicalEventTypes.hookOutput,
      sessionId: sessionId,
      payload: {
        'content': message.content ?? '',
        'timestamp': timestamp,
        'message_id': messageId,
        'history_status': MessageHistoryIdentity.active,
        'replay_eligible': false,
        'origin_kind': MessageHistoryIdentity.hookOriginKind,
        'hook_event': hookEvent,
        'hook_source': hookSource,
        'metadata': {
          'message_id': messageId,
          'origin_kind': MessageHistoryIdentity.hookOriginKind,
          'hook_event': hookEvent,
          'hook_source': hookSource,
          'received_at': timestamp,
        },
      },
    );
  }

  String? _workingDirectory(String workspacePath) {
    if (workspacePath.isNotEmpty && Directory(workspacePath).existsSync()) {
      return workspacePath;
    }
    final home = _userHomeDirectory?.trim();
    if (home != null && home.isNotEmpty) return home;
    final env = Platform.environment;
    final envHome = (env['HOME'] ?? env['USERPROFILE'] ?? '').trim();
    return envHome.isEmpty ? null : envHome;
  }

  static String _boundedOutput(String text) {
    const max = SessionStartHookConfig.maxOutputChars;
    if (text.length <= max) return text;
    final omitted = text.length - max;
    final cut = text.substring(0, max).trimRight();
    return '$cut\n\n... [hook output truncated: $omitted characters omitted] ...';
  }
}
