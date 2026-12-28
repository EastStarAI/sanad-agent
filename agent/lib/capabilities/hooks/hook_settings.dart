import 'package:logging/logging.dart';

import '../mcp/sanad_settings_store.dart';

/// The hook event supported by this phase.
enum HookEvent {
  sessionStart('SessionStart');

  const HookEvent(this.wireName);
  final String wireName;
}

/// Why a SessionStart hook is running.
enum HookSource { startup, resume, compact }

/// One command hook entry from a SessionStart group.
class HookCommand {
  const HookCommand({
    required this.command,
    this.timeoutMs = SessionStartHookConfig.defaultTimeoutSeconds * 1000,
  });

  final String command;
  final int timeoutMs;
}

/// One SessionStart group: an optional matcher and its command entries.
class HookGroup {
  const HookGroup({required this.matchers, required this.commands});

  /// Sources this group matches; `null` matches all sources.
  final Set<HookSource>? matchers;
  final List<HookCommand> commands;

  bool matches(HookSource source) => matchers == null || matchers!.contains(source);
}

abstract final class SessionStartHookConfig {
  static const int defaultTimeoutSeconds = 60;
  static const int maxOutputChars = 50000;
}

/// Parses the `hooks.SessionStart` settings shape and loads it from the two
/// Home-owned settings documents.
class SessionStartHookLoader {
  SessionStartHookLoader({
    SanadSettingsStore? settingsStore,
    Logger? logger,
  }) : _settingsStore = settingsStore ?? const SanadSettingsStore(),
       _logger = logger ?? Logger('SessionStartHooks');

  final SanadSettingsStore _settingsStore;
  final Logger _logger;

  /// Reads the Agent settings first, then the workspace settings when a
  /// workspace path is present. A malformed document is skipped with one
  /// warning; the other level still contributes hooks.
  Future<List<HookGroup>> load({String? workspacePath}) async {
    final groups = <HookGroup>[];
    try {
      final document = await _settingsStore.readAgentSettingsDocument();
      groups.addAll(parseDocument(document, logger: _logger));
    } catch (_) {
      _logger.warning(
        'Hook settings skipped: the general settings document is not valid '
        'JSON.',
      );
    }
    final path = workspacePath?.trim() ?? '';
    if (path.isNotEmpty) {
      try {
        final document = await _settingsStore.readWorkspaceSettingsDocument(
          path,
        );
        groups.addAll(parseDocument(document, logger: _logger));
      } catch (_) {
        _logger.warning(
          'Hook settings skipped: the workspace settings document is not '
          'valid JSON.',
        );
      }
    }
    return groups;
  }

  /// Parses `hooks.SessionStart` from one settings document.
  ///
  /// Unknown events, unknown fields, and malformed entries are skipped with
  /// one warning each; valid entries in the same document still run.
  static List<HookGroup> parseDocument(
    Map<String, dynamic> document, {
    Logger? logger,
  }) {
    final log = logger ?? Logger('SessionStartHooks');
    final rawHooks = document['hooks'];
    if (rawHooks == null) return const [];
    if (rawHooks is! Map) {
      log.warning('Hook settings skipped: "hooks" must be an object.');
      return const [];
    }
    final groups = <HookGroup>[];
    for (final eventEntry in rawHooks.entries) {
      final eventName = eventEntry.key.toString();
      if (eventName != HookEvent.sessionStart.wireName) {
        log.warning('Hook settings skipped an unsupported hook event.');
        continue;
      }
      final rawGroups = eventEntry.value;
      if (rawGroups is! List) {
        log.warning(
          'Hook settings skipped SessionStart: the event value must be a '
          'list.',
        );
        continue;
      }
      for (final rawGroup in rawGroups) {
        final group = _parseGroup(rawGroup, log);
        if (group != null) groups.add(group);
      }
    }
    return groups;
  }

  static HookGroup? _parseGroup(Object? rawGroup, Logger log) {
    if (rawGroup is! Map) {
      log.warning('Hook settings skipped a malformed SessionStart group.');
      return null;
    }
    const allowed = {'matcher', 'hooks'};
    if (rawGroup.keys.any((key) => !allowed.contains(key.toString()))) {
      log.warning('Hook settings skipped a SessionStart group with an '
          'unknown field.');
      return null;
    }
    Set<HookSource>? matchers;
    if (rawGroup.containsKey('matcher')) {
      final rawMatcher = rawGroup['matcher'];
      if (rawMatcher is! String) {
        log.warning('Hook settings skipped a SessionStart group with a '
            'malformed matcher.');
        return null;
      }
      final tokens = rawMatcher
          .split('|')
          .map((token) => token.trim())
          .where((token) => token.isNotEmpty)
          .toList(growable: false);
      if (tokens.isNotEmpty && !tokens.contains('*')) {
        final matched = <HookSource>{};
        for (final token in tokens) {
          for (final source in HookSource.values) {
            if (source.name == token) matched.add(source);
          }
        }
        matchers = matched;
      }
    }
    final rawHooks = rawGroup['hooks'];
    if (rawHooks is! List || rawHooks.isEmpty) {
      log.warning('Hook settings skipped a SessionStart group without hooks.');
      return null;
    }
    final commands = <HookCommand>[];
    for (final rawHook in rawHooks) {
      final command = _parseCommand(rawHook, log);
      if (command != null) commands.add(command);
    }
    if (commands.isEmpty) return null;
    return HookGroup(matchers: matchers, commands: commands);
  }

  static HookCommand? _parseCommand(Object? rawHook, Logger log) {
    if (rawHook is! Map) {
      log.warning('Hook settings skipped a malformed hook entry.');
      return null;
    }
    const allowed = {'type', 'command', 'timeout'};
    if (rawHook.keys.any((key) => !allowed.contains(key.toString()))) {
      log.warning('Hook settings skipped a hook entry with an unknown field.');
      return null;
    }
    if (rawHook['type'] != 'command') {
      log.warning('Hook settings skipped a hook entry with an unsupported '
          'type.');
      return null;
    }
    final rawCommand = rawHook['command'];
    if (rawCommand is! String || rawCommand.trim().isEmpty) {
      log.warning('Hook settings skipped a hook entry without a command.');
      return null;
    }
    var timeoutMs = SessionStartHookConfig.defaultTimeoutSeconds * 1000;
    if (rawHook.containsKey('timeout')) {
      final rawTimeout = rawHook['timeout'];
      if (rawTimeout is! num || !rawTimeout.isFinite || rawTimeout <= 0) {
        log.warning('Hook settings skipped a hook entry with a malformed '
            'timeout.');
        return null;
      }
      timeoutMs = (rawTimeout * 1000).round();
      if (timeoutMs <= 0) {
        log.warning('Hook settings skipped a hook entry with a malformed '
            'timeout.');
        return null;
      }
    }
    return HookCommand(command: rawCommand, timeoutMs: timeoutMs);
  }
}
