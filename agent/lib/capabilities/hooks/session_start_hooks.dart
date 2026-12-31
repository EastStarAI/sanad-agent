import 'dart:io';

import 'package:logging/logging.dart';
import 'package:uuid/uuid.dart';

import '../../core/models/llm_finish_reason.dart';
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

/// Runner surface for the ContextThreshold seat, kept separate so existing
/// SessionStart-only hosts are untouched.
abstract interface class ContextThresholdHookHost {
  Future<void> runContextThresholdHooks({required double usedPercent});
}

/// Runner surface for the turn-boundary seats (UserPromptSubmit, Stop,
/// SubagentStop), kept separate so existing hosts are untouched. The runner
/// appends through its own machine-entry path and owns the per-turn Stop
/// continuation counter via the turn hook service.
abstract interface class TurnHookHost {
  /// True only for a sub-agent runner (delegate_task), whose final-answer
  /// seat runs SubagentStop instead of Stop and whose task never runs
  /// UserPromptSubmit.
  bool get isSubAgentRunner;

  /// Runs UserPromptSubmit hooks for the turn's root message (marking it
  /// done so the pending scan never repeats it).
  Future<void> runUserPromptSubmitHooksForMessage(Message message);

  /// Drains the UserPromptSubmit queue fed by actual deliveries during
  /// this turn (steers at tool and compaction boundaries), after all tool
  /// results and before the next model projection, once per message.
  /// Stored history is never scanned, so an earlier prompt in a continued
  /// conversation never re-fires.
  Future<void> runPendingUserPromptSubmitHooks();

  /// Runs the Stop/SubagentStop seat at a normal final answer. Returns the
  /// continuation reason (already appended as a hook entry) when the turn
  /// must go on in the same turn, else null. Only a normally completed
  /// answer (`stop`/`unknown` finish) may continue.
  Future<String?> claimStopContinuationHooks({
    required LLMFinishReason finishReason,
  });

  /// Re-arms the per-turn Stop continuation limit at a turn start.
  void resetStopHookContinuations();
}

/// Runs configured hooks and delivers non-empty output as machine-origin
/// history entries through the runner's own append path. PreCompact output
/// is the exception: it is returned to the compaction coordinator as extra
/// summary instructions and never becomes a conversation entry.
class SessionStartHookService {
  SessionStartHookService({
    SanadSettingsStore? settingsStore,
    SessionStartHookLoader? loader,
    HookCommandRunner? commandRunner,
    String? Function(String sessionId)? workspacePathFor,
    Map<String, dynamic>? Function(String sessionId)? conversationHooksFor,
    String? userHomeDirectory,
    void Function(String sessionId, Message message)? onEntryAppended,
    Logger? logger,
  }) : _logger = logger ?? Logger('SessionStartHooks'),
       _loader =
           loader ??
           SessionStartHookLoader(settingsStore: settingsStore, logger: logger),
       _commandRunner = commandRunner ?? HookCommandRunner(logger: logger),
       _workspacePathFor = workspacePathFor,
       _conversationHooksFor = conversationHooksFor,
       _userHomeDirectory = userHomeDirectory,
       _onEntryAppended = onEntryAppended;

  static const _uuid = Uuid();

  final Logger _logger;
  final SessionStartHookLoader _loader;
  final HookCommandRunner _commandRunner;
  final String? Function(String sessionId)? _workspacePathFor;
  final Map<String, dynamic>? Function(String sessionId)? _conversationHooksFor;
  final String? _userHomeDirectory;
  final void Function(String sessionId, Message message)? _onEntryAppended;
  final Set<String> _firedSessions = {};
  final Set<String> _claimedThresholds = {};
  final Map<String, String?> _preCompactResults = {};

  /// Runs startup/resume hooks at most once per conversation in this process.
  Future<void> runForTurn({
    required String sessionId,
    required HookSource source,
    required Future<void> Function(Message message) appendEntry,
    RunCancellationScope? cancellationScope,
  }) async {
    if (source == HookSource.compact) return;
    if (!_firedSessions.add(sessionId)) return;
    await _runSessionStart(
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
    await _runSessionStart(
      sessionId: sessionId,
      source: HookSource.compact,
      appendEntry: appendEntry,
      cancellationScope: cancellationScope,
    );
  }

  /// Runs PreCompact hooks for one compaction and returns their bounded
  /// combined output as additional summary instructions, or null when no
  /// hook produced output. A retry of the same compaction (same
  /// [compactionId]) returns the first result without running commands
  /// again. Failures, timeouts, empty output, and Stop behave exactly as
  /// for SessionStart: they yield null and never throw.
  Future<String?> runForPreCompact({
    required String sessionId,
    required PreCompactTrigger trigger,
    required String compactionId,
    RunCancellationScope? cancellationScope,
  }) async {
    final key = compactionId.isNotEmpty
        ? compactionId
        : '$sessionId:${trigger.name}:${_uuid.v4()}';
    if (_preCompactResults.containsKey(key)) return _preCompactResults[key];
    final result = await _collect(
      sessionId: sessionId,
      event: HookEvent.preCompact,
      extraPayload: {'trigger': trigger.name},
      warningLabel: '${HookEvent.preCompact.wireName} (${trigger.name})',
      selectCommands: (groups) => [
        for (final group in groups)
          if (group.matchesTrigger(trigger)) ...group.commands,
      ],
      cancellationScope: cancellationScope,
    );
    _rememberPreCompact(key, result);
    return result;
  }

  void _rememberPreCompact(String key, String? result) {
    _preCompactResults[key] = result;
    // Bound the retry memory to recent compactions.
    while (_preCompactResults.length > 64) {
      _preCompactResults.remove(_preCompactResults.keys.first);
    }
  }

  /// Runs ContextThreshold hooks whose whole-percent threshold the measured
  /// context use has reached. Each threshold fires at most once until the
  /// next completed compaction (the [lastCompactionCompletedAt] resolver
  /// re-arms it; it is invoked at most once, and only after the cached
  /// settings show a reached threshold, so a model step with nothing
  /// configured or reached performs no database read); the claim is derived
  /// from the stored [history] hook entries so it also survives an Agent
  /// restart without a schema change, with an in-process claim as the
  /// backstop for a hook that produced no entry.
  Future<void> runForContextThreshold({
    required String sessionId,
    required double usedPercent,
    required List<Message> history,
    DateTime? Function()? lastCompactionCompletedAt,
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
          'ContextThreshold hook skipped: no working directory is '
          'available.',
        );
        return;
      }
      final groups = await _loader.loadCached(
        HookEvent.contextThreshold,
        workspacePath: workspacePath.isEmpty ? null : workspacePath,
        conversationDocument: _conversationHooksFor?.call(sessionId),
      );
      DateTime? boundary;
      var boundaryResolved = false;
      DateTime? resolveBoundary() {
        if (!boundaryResolved) {
          boundaryResolved = true;
          boundary = lastCompactionCompletedAt?.call();
        }
        return boundary;
      }

      final thresholds = <int>{
        for (final group in groups)
          if (group.thresholdPercent != null &&
              usedPercent >= group.thresholdPercent! &&
              !_thresholdFired(
                sessionId,
                group.thresholdPercent!,
                history,
                resolveBoundary(),
              ))
            group.thresholdPercent!,
      }.toList()..sort();
      for (final threshold in thresholds) {
        if (cancellationScope != null && !cancellationScope.isPublicationOpen) {
          return;
        }
        // Claim before running: a failing or empty hook must not re-run on
        // every following model step of this process.
        final claim =
            '$sessionId|$threshold|'
            '${resolveBoundary()?.toIso8601String() ?? 'none'}';
        if (!_claimedThresholds.add(claim)) continue;
        final commands = [
          for (final group in groups)
            if (group.thresholdPercent == threshold) ...group.commands,
        ];
        if (commands.isEmpty) continue;
        final texts = await _runCommands(
          commands: commands,
          cwd: cwd,
          stdinPayload: {
            'session_id': sessionId,
            'cwd': cwd,
            'hook_event_name': HookEvent.contextThreshold.wireName,
            'threshold': threshold,
            'used_percent': usedPercent.round(),
          },
          warningLabel: '${HookEvent.contextThreshold.wireName} ($threshold)',
          cancellationScope: cancellationScope,
        );
        if (texts.isEmpty) continue;
        if (cancellationScope != null && !cancellationScope.isPublicationOpen) {
          return;
        }
        final message = Message(
          role: MessageRole.user,
          content: _boundedOutput(texts.join('\n\n')),
          metadata: {
            'message_id': 'hook:${_uuid.v4()}',
            MessageHistoryIdentity.originKindKey:
                MessageHistoryIdentity.hookOriginKind,
            'hook_event': HookEvent.contextThreshold.wireName,
            'hook_source': '$threshold',
            'hook_threshold': threshold,
            'received_at': DateTime.now().toUtc().toIso8601String(),
          },
        );
        await appendEntry(message);
        _onEntryAppended?.call(sessionId, message);
      }
    } catch (_) {
      _logger.warning(
        'ContextThreshold hook skipped after an unexpected error.',
      );
    }
  }

  bool _thresholdFired(
    String sessionId,
    int threshold,
    List<Message> history,
    DateTime? lastCompactionCompletedAt,
  ) {
    final claim =
        '$sessionId|$threshold|'
        '${lastCompactionCompletedAt?.toIso8601String() ?? 'none'}';
    if (_claimedThresholds.contains(claim)) return true;
    return thresholdAlreadyFired(
      history,
      threshold,
      lastCompactionCompletedAt: lastCompactionCompletedAt,
    );
  }

  /// Whether [history] already holds a ContextThreshold hook entry for
  /// [threshold] at or after [lastCompactionCompletedAt] (or ever, when no
  /// compaction has completed). The stored `received_at` is compared with
  /// the boundary's completion time, so no schema change is needed.
  static bool thresholdAlreadyFired(
    List<Message> history,
    int threshold, {
    DateTime? lastCompactionCompletedAt,
  }) {
    for (final message in history) {
      final metadata = message.metadata;
      if (metadata?[MessageHistoryIdentity.originKindKey]?.toString() !=
          MessageHistoryIdentity.hookOriginKind) {
        continue;
      }
      if (metadata?['hook_event']?.toString() !=
          HookEvent.contextThreshold.wireName) {
        continue;
      }
      final recorded = metadata?['hook_threshold'];
      final recordedThreshold = recorded is int
          ? recorded
          : int.tryParse(
              recorded?.toString() ??
                  metadata?['hook_source']?.toString() ??
                  '',
            );
      if (recordedThreshold != threshold) continue;
      if (lastCompactionCompletedAt == null) return true;
      final receivedAt = DateTime.tryParse(
        metadata?['received_at']?.toString() ?? '',
      );
      // An entry without a usable timestamp is treated as already fired:
      // firing twice is the failure this derivation exists to prevent.
      if (receivedAt == null) return true;
      if (!receivedAt.isBefore(lastCompactionCompletedAt)) return true;
    }
    return false;
  }

  Future<void> _runSessionStart({
    required String sessionId,
    required HookSource source,
    required Future<void> Function(Message message) appendEntry,
    RunCancellationScope? cancellationScope,
  }) async {
    if (cancellationScope != null && !cancellationScope.isPublicationOpen) {
      return;
    }
    final content = await _collect(
      sessionId: sessionId,
      event: HookEvent.sessionStart,
      extraPayload: {'source': source.name},
      warningLabel: '${HookEvent.sessionStart.wireName} (${source.name})',
      selectCommands: (groups) => [
        for (final group in groups)
          if (group.matches(source)) ...group.commands,
      ],
      cancellationScope: cancellationScope,
    );
    if (content == null) return;
    if (cancellationScope != null && !cancellationScope.isPublicationOpen) {
      return;
    }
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
    try {
      await appendEntry(message);
    } catch (_) {
      _logger.warning('SessionStart hook skipped after an unexpected error.');
      return;
    }
    _onEntryAppended?.call(sessionId, message);
  }

  /// Loads one event's groups, runs the selected commands in order, and
  /// returns their bounded combined output, or null when nothing usable
  /// was produced. Never throws.
  Future<String?> _collect({
    required String sessionId,
    required HookEvent event,
    required Map<String, dynamic> extraPayload,
    required String warningLabel,
    required List<HookCommand> Function(List<HookGroup> groups) selectCommands,
    RunCancellationScope? cancellationScope,
  }) async {
    if (cancellationScope != null && !cancellationScope.isPublicationOpen) {
      return null;
    }
    try {
      final workspacePath = _workspacePathFor?.call(sessionId)?.trim() ?? '';
      final cwd = _workingDirectory(workspacePath);
      if (cwd == null || cwd.isEmpty) {
        _logger.warning(
          '${event.wireName} hook skipped: no working directory is '
          'available.',
        );
        return null;
      }
      final groups = await _loader.load(
        workspacePath: workspacePath.isEmpty ? null : workspacePath,
        event: event,
        conversationDocument: _conversationHooksFor?.call(sessionId),
      );
      final commands = selectCommands(groups);
      if (commands.isEmpty) return null;
      final texts = await _runCommands(
        commands: commands,
        cwd: cwd,
        stdinPayload: {
          'session_id': sessionId,
          'cwd': cwd,
          'hook_event_name': event.wireName,
          ...extraPayload,
        },
        warningLabel: warningLabel,
        cancellationScope: cancellationScope,
      );
      if (texts.isEmpty) return null;
      return _boundedOutput(texts.join('\n\n'));
    } catch (_) {
      _logger.warning(
        '${event.wireName} hook skipped after an unexpected error.',
      );
      return null;
    }
  }

  Future<List<String>> _runCommands({
    required List<HookCommand> commands,
    required String cwd,
    required Map<String, dynamic> stdinPayload,
    required String warningLabel,
    RunCancellationScope? cancellationScope,
  }) async {
    final texts = <String>[];
    for (final command in commands) {
      if (cancellationScope != null && !cancellationScope.isPublicationOpen) {
        return const [];
      }
      final result = await _commandRunner.run(
        command: command.command,
        workingDirectory: cwd,
        stdinPayload: stdinPayload,
        timeoutMs: command.timeoutMs,
        cancellationScope: cancellationScope,
        warningLabel: warningLabel,
      );
      final text = result.text;
      if (text != null && text.isNotEmpty) texts.add(text);
    }
    if (cancellationScope != null && !cancellationScope.isPublicationOpen) {
      return const [];
    }
    return texts;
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
          if (metadata['hook_threshold'] != null)
            'hook_threshold': metadata['hook_threshold'],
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
    const max = HooksConfig.maxOutputChars;
    if (text.length <= max) return text;
    final omitted = text.length - max;
    final cut = text.substring(0, max).trimRight();
    return '$cut\n\n... [hook output truncated: $omitted characters omitted] ...';
  }
}
