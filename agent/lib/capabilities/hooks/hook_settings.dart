import 'dart:io';

import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

import '../../core/constants.dart';
import '../../engine/compaction/compaction_enums.dart';
import '../mcp/sanad_settings_store.dart';
import '../mcp/workspace_settings_home.dart';

/// The hook events supported by this phase. Later phases add their event
/// here; the parser, loader, and command runner are already event-generic.
enum HookEvent {
  sessionStart('SessionStart'),
  preCompact('PreCompact'),
  contextThreshold('ContextThreshold'),
  preToolUse('PreToolUse'),
  postToolUse('PostToolUse'),
  postToolUseFailure('PostToolUseFailure'),
  userPromptSubmit('UserPromptSubmit'),
  stop('Stop'),
  subagentStop('SubagentStop'),
  permissionRequest('PermissionRequest'),
  notification('Notification'),
  sessionEnd('SessionEnd');

  const HookEvent(this.wireName);
  final String wireName;

  static HookEvent? fromWireName(String name) {
    for (final event in HookEvent.values) {
      if (event.wireName == name) return event;
    }
    return null;
  }
}

/// Why a SessionStart hook is running.
enum HookSource { startup, resume, compact }

/// Why a compaction is running, as a PreCompact matcher sees it: a manual
/// compaction is `manual`; automatic and overflow-recovery compactions are
/// both `auto`.
enum PreCompactTrigger {
  manual,
  auto;

  static PreCompactTrigger fromCompaction(CompactionTrigger trigger) =>
      switch (trigger) {
        CompactionTrigger.manual => PreCompactTrigger.manual,
        CompactionTrigger.auto ||
        CompactionTrigger.overflow => PreCompactTrigger.auto,
      };
}

/// One command hook entry from a hook group.
class HookCommand {
  const HookCommand({
    required this.command,
    this.timeoutMs = HooksConfig.defaultTimeoutSeconds * 1000,
  });

  final String command;
  final int timeoutMs;
}

/// Claude Code tool names accepted as aliases for Sanad's own tool names,
/// so a copied Claude Code tool hook matches the same tool here.
const Map<String, String> hookToolAliases = {
  'Bash': 'shell_execute',
  'Read': 'file_read',
  'Write': 'file_write',
  'Edit': 'file_edit',
  'Glob': 'search_glob',
  'Grep': 'search_grep',
  'WebFetch': 'web_fetch',
  'WebSearch': 'web_search',
  'Task': 'delegate_task',
};

/// One hook group: the event it belongs to, its matcher, and its commands.
///
/// Exactly one matcher shape is set per event: [matchers] for SessionStart
/// sources, [triggerMatchers] for PreCompact triggers,
/// [thresholdPercent] for ContextThreshold, and [toolMatchers] for the tool
/// events. A null matcher matches everything for that event.
class HookGroup {
  const HookGroup({
    required this.commands,
    this.event = HookEvent.sessionStart,
    this.matchers,
    this.triggerMatchers,
    this.thresholdPercent,
    this.toolMatchers,
    this.kindMatchers,
  });

  final HookEvent event;
  final Set<HookSource>? matchers;
  final Set<PreCompactTrigger>? triggerMatchers;
  final int? thresholdPercent;

  /// Raw matcher tokens for the tool events (a trailing `*` is a prefix),
  /// or null to match every tool.
  final List<String>? toolMatchers;

  /// Raw matcher tokens for the kind events (`Notification`, `SessionEnd`):
  /// exact kinds (`permission`, `archive`, ...) or a trailing-`*` prefix,
  /// or null to match every kind. Ignored-matchers events
  /// (UserPromptSubmit, Stop, SubagentStop) leave this null.
  final List<String>? kindMatchers;
  final List<HookCommand> commands;

  bool matches(HookSource source) =>
      matchers == null || matchers!.contains(source);

  bool matchesTrigger(PreCompactTrigger trigger) =>
      triggerMatchers == null || triggerMatchers!.contains(trigger);

  /// Whether a tool-event matcher token matches [toolName]: the Sanad name
  /// exactly, its Claude Code alias, or either with a trailing-`*` prefix.
  /// MCP tools match by their full name.
  bool matchesTool(String toolName) {
    final patterns = toolMatchers;
    if (patterns == null) return true;
    for (final pattern in patterns) {
      final aliased = hookToolAliases[pattern] ?? pattern;
      final isPrefix = pattern.endsWith('*');
      final prefix = isPrefix
          ? pattern.substring(0, pattern.length - 1)
          : pattern;
      if (toolName == pattern ||
          toolName == aliased ||
          (isPrefix && toolName.startsWith(prefix))) {
        return true;
      }
    }
    return false;
  }

  /// Whether a kind-event matcher token matches [kind]: exact, or a
  /// trailing-`*` prefix. A null matcher matches every kind.
  bool matchesKind(String kind) {
    final patterns = kindMatchers;
    if (patterns == null) return true;
    for (final pattern in patterns) {
      if (pattern == kind) return true;
      if (pattern.endsWith('*') &&
          kind.startsWith(pattern.substring(0, pattern.length - 1))) {
        return true;
      }
    }
    return false;
  }
}

abstract final class HooksConfig {
  static const int defaultTimeoutSeconds = 60;
  static const int maxOutputChars = 50000;
}

/// The key an admitted local CLI run carries its validated `{"hooks": ...}`
/// document under (Task 720). It is an ingress-only key: the turn translator
/// and admission strip it from every incoming turn, and only this build's
/// local admission writes it into stored session metadata, so a value found
/// under it was provably written here.
const String conversationHooksMetadataKey = 'conversation_hooks';

/// The stored session-metadata key the hook loader reads (Task 720). Only
/// local admission writes it; generic metadata writes can plant the legacy
/// [conversationHooksMetadataKey] (kept for pre-upgrade rows) but never
/// this key, so provenance is the key itself.
const String admittedConversationHooksMetadataKey =
    'conversation_hooks_admitted_v1';

/// The one strict-validation failure shape: a value-free reason, never hook
/// command text and never the offending user-supplied name.
FormatException invalidConversationHooks(String reason) =>
    FormatException('Invalid conversation hooks document: $reason.');

/// Strictly validates a conversation hooks document: exactly the top-level
/// key `hooks`, supported events only, and every group and entry inside the
/// shapes [HookSettingsLoader.parseDocument] accepts. `{"hooks": {}}` is the
/// one valid empty document (it clears a conversation's hooks); any other
/// document that yields no hook entry is refused. Throws [FormatException]
/// with a value-free reason (never hook command text).
Map<String, dynamic> validateConversationHooksDocument(Object? value) {
  if (value is! Map) {
    throw invalidConversationHooks(
      'the top level must be a JSON object with only "hooks"',
    );
  }
  final document = <String, dynamic>{};
  for (final entry in value.entries) {
    if (entry.key is! String) {
      throw invalidConversationHooks('top-level keys must be strings');
    }
    document[entry.key as String] = entry.value;
  }
  if (document.keys.any((key) => key != 'hooks')) {
    throw invalidConversationHooks('only the top-level key "hooks" is accepted');
  }
  if (!document.containsKey('hooks')) {
    throw invalidConversationHooks('"hooks" is required');
  }
  final rawHooks = document['hooks'];
  if (rawHooks is! Map) throw invalidConversationHooks('"hooks" must be an object');
  if (rawHooks.isEmpty) return {'hooks': <String, dynamic>{}};

  // One strict parse through the shared parser: every malformed shape the
  // settings loader would skip with a warning is a refusal here. The
  // reasons never echo user-supplied names or command text.
  var hookCount = 0;
  for (final event in HookEvent.values) {
    for (final group in HookSettingsLoader.parseDocument(
      document,
      event: event,
      strict: true,
    )) {
      hookCount += group.commands.length;
    }
  }
  if (hookCount == 0) {
    throw invalidConversationHooks('it contains no hook entries');
  }
  return document;
}

/// The number of hook entries a validated conversation document carries,
/// across every supported event, through the one parser.
int countConversationHookCommands(Map<String, dynamic> document) {
  var count = 0;
  for (final event in HookEvent.values) {
    for (final group in HookSettingsLoader.parseDocument(
      document,
      event: event,
    )) {
      count += group.commands.length;
    }
  }
  return count;
}

/// Compatibility name for the existing config vocabulary.
typedef SessionStartHookConfig = HooksConfig;

/// Parses the `hooks.<Event>` settings shape and loads it from the two
/// Home-owned settings documents. One parser serves every supported event.
class HookSettingsLoader {
  HookSettingsLoader({SanadSettingsStore? settingsStore, Logger? logger})
    : _settingsStore = settingsStore ?? const SanadSettingsStore(),
      _logger = logger ?? Logger('SessionStartHooks');

  final SanadSettingsStore _settingsStore;
  final Logger _logger;
  final Map<String, _CachedGroups> _cache = {};

  /// Reads the Agent settings first, then the workspace settings when a
  /// workspace path is present, then the conversation document when one is
  /// stored for the session, for one event. A malformed document is skipped
  /// with one warning; the other levels still contribute hooks.
  Future<List<HookGroup>> load({
    String? workspacePath,
    HookEvent event = HookEvent.sessionStart,
    Map<String, dynamic>? conversationDocument,
  }) async {
    final groups = <HookGroup>[];
    try {
      final document = await _settingsStore.readAgentSettingsDocument();
      groups.addAll(parseDocument(document, logger: _logger, event: event));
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
        groups.addAll(parseDocument(document, logger: _logger, event: event));
      } catch (_) {
        _logger.warning(
          'Hook settings skipped: the workspace settings document is not '
          'valid JSON.',
        );
      }
    }
    if (conversationDocument != null) {
      groups.addAll(
        parseDocument(conversationDocument, logger: _logger, event: event),
      );
    }
    return groups;
  }

  /// A cached [load] for seats checked on every model step: the settings
  /// documents are re-read only when a cheap `stat` shows one changed (or
  /// appeared/disappeared), so an unconfigured turn costs two stats, never
  /// a read and parse per step.
  Future<List<HookGroup>> loadCached(
    HookEvent event, {
    String? workspacePath,
    Map<String, dynamic>? conversationDocument,
  }) async {
    final key = '${event.wireName}|${workspacePath?.trim() ?? ''}';
    final cached = _cache[key];
    final List<HookGroup> base;
    if (cached != null && _stampsUnchanged(cached.stamps)) {
      base = cached.groups;
    } else {
      base = await load(workspacePath: workspacePath, event: event);
    final paths = await _documentPaths(workspacePath);
    _cache[key] = _CachedGroups(
        groups: base,
      stamps: {for (final path in paths) path: _stamp(path)},
    );
    }
    // The stat-cached base keeps its key and stamps; conversation groups are
    // parsed fresh through the same parser, so a replaced document applies
    // at the next matching event with no new read and no invalidation.
    if (conversationDocument == null) return base;
    return [
      ...base,
      ...parseDocument(conversationDocument, logger: _logger, event: event),
    ];
  }

  /// Parses `hooks.<event>` from one settings document.
  ///
  /// Supported events other than [event] are ignored silently (they belong
  /// to another seat). Unknown events, unknown fields, and malformed
  /// entries are skipped with one warning each; valid entries in the same
  /// document still run. With [strict] (the conversation-document path),
  /// every one of those shapes throws [FormatException] instead: nothing
  /// is skipped, and no user-supplied name is echoed in the reason.
  static List<HookGroup> parseDocument(
    Map<String, dynamic> document, {
    Logger? logger,
    HookEvent event = HookEvent.sessionStart,
    bool strict = false,
  }) {
    final log = logger ?? Logger('SessionStartHooks');
    final rawHooks = document['hooks'];
    if (rawHooks == null) return const [];
    if (rawHooks is! Map) {
      if (strict) throw invalidConversationHooks('"hooks" must be an object');
      log.warning('Hook settings skipped: "hooks" must be an object.');
      return const [];
    }
    final groups = <HookGroup>[];
    for (final eventEntry in rawHooks.entries) {
      final eventName = eventEntry.key.toString();
      final parsedEvent = HookEvent.fromWireName(eventName);
      if (parsedEvent == null) {
        if (strict) throw invalidConversationHooks('unsupported hook event');
        log.warning('Hook settings skipped an unsupported hook event.');
        continue;
      }
      if (parsedEvent != event) continue;
      final rawGroups = eventEntry.value;
      if (rawGroups is! List || (strict && rawGroups.isEmpty)) {
        if (strict) {
          throw invalidConversationHooks(
            'the ${event.wireName} value must be a non-empty list',
          );
        }
        log.warning(
          'Hook settings skipped ${event.wireName}: the event value must be '
          'a list.',
        );
        continue;
      }
      for (final rawGroup in rawGroups) {
        final group = _parseGroup(rawGroup, log, event, strict: strict);
        if (group != null) groups.add(group);
      }
    }
    return groups;
  }

  static HookGroup? _parseGroup(
    Object? rawGroup,
    Logger log,
    HookEvent event, {
    bool strict = false,
  }) {
    // One strict-mode failure shape: throw instead of warn-and-skip.
    // [logged] marks sites whose matcher parser already warned, so the
    // non-strict path still emits exactly one warning per skipped group.
    HookGroup? reject(String reason, {bool logged = false}) {
      if (strict) throw invalidConversationHooks(reason);
      if (!logged) log.warning('Hook settings skipped $reason.');
      return null;
    }

    if (rawGroup is! Map) {
      return reject('a malformed ${event.wireName} group');
    }
    const allowed = {'matcher', 'hooks'};
    if (rawGroup.keys.any((key) => !allowed.contains(key.toString()))) {
      return reject('a ${event.wireName} group with an unknown field');
    }
    Set<HookSource>? matchers;
    Set<PreCompactTrigger>? triggerMatchers;
    int? thresholdPercent;
    List<String>? toolMatchers;
    List<String>? kindMatchers;
    switch (event) {
      case HookEvent.sessionStart:
        matchers = _parseSourceMatcher(rawGroup, log);
        // Strict: a non-string matcher, or tokens matching no source at
        // all (unknown token), would silently never run.
        if (rawGroup.containsKey('matcher') &&
            (matchers == _invalidMatcher ||
                (strict && matchers != null && matchers.isEmpty))) {
          return reject(
            'a SessionStart group with an unknown matcher',
            logged: matchers == _invalidMatcher,
          );
        }
      case HookEvent.preCompact:
        triggerMatchers = _parseTriggerMatcher(rawGroup, log);
        if (rawGroup.containsKey('matcher') &&
            (triggerMatchers == _invalidTriggers ||
                (strict &&
                    triggerMatchers != null &&
                    triggerMatchers.isEmpty))) {
          return reject(
            'a PreCompact group with an unknown matcher',
            logged: triggerMatchers == _invalidTriggers,
          );
        }
      case HookEvent.contextThreshold:
        thresholdPercent = _parseThresholdMatcher(rawGroup, log);
        if (thresholdPercent == null) {
          return reject(
            'a ContextThreshold group whose matcher is not one whole '
            'percentage from 1 to 99',
            logged: true,
          );
        }
      case HookEvent.preToolUse ||
          HookEvent.postToolUse ||
          HookEvent.postToolUseFailure ||
          HookEvent.permissionRequest:
        toolMatchers = _parseToolMatcher(rawGroup, log, event);
        if (rawGroup.containsKey('matcher') &&
            toolMatchers != null &&
            toolMatchers.isEmpty) {
          return reject(
            'a ${event.wireName} group with a malformed matcher',
            logged: true,
          );
        }
      case HookEvent.notification || HookEvent.sessionEnd:
        kindMatchers = _parseKindMatcher(rawGroup, log, event);
        if (rawGroup.containsKey('matcher') &&
            kindMatchers != null &&
            kindMatchers.isEmpty) {
          return reject(
            'a ${event.wireName} group with a malformed matcher',
            logged: true,
          );
        }
      case HookEvent.userPromptSubmit ||
          HookEvent.stop ||
          HookEvent.subagentStop:
        // The matcher is ignored for these events: every group runs.
        break;
    }
    final rawHooks = rawGroup['hooks'];
    if (rawHooks is! List || rawHooks.isEmpty) {
      return reject('a ${event.wireName} group without hooks');
    }
    final commands = <HookCommand>[];
    for (final rawHook in rawHooks) {
      final command = _parseCommand(rawHook, log, strict: strict);
      if (command != null) commands.add(command);
    }
    if (commands.isEmpty) return null;
    return HookGroup(
      event: event,
      matchers: matchers,
      triggerMatchers: triggerMatchers,
      thresholdPercent: thresholdPercent,
      toolMatchers: toolMatchers,
      kindMatchers: kindMatchers,
      commands: commands,
    );
  }

  static const _invalidMatcher = <HookSource>{};
  static const _invalidTriggers = <PreCompactTrigger>{};

  /// SessionStart matcher: omitted/empty/`*` matches every source; unknown
  /// tokens simply match no source.
  static Set<HookSource>? _parseSourceMatcher(Map rawGroup, Logger log) {
    if (!rawGroup.containsKey('matcher')) return null;
    final rawMatcher = rawGroup['matcher'];
    if (rawMatcher is! String) {
      log.warning(
        'Hook settings skipped a SessionStart group with a malformed '
        'matcher.',
      );
      return _invalidMatcher;
    }
    final tokens = _matcherTokens(rawMatcher);
    if (tokens.isEmpty || tokens.contains('*')) return null;
    final matched = <HookSource>{};
    for (final token in tokens) {
      for (final source in HookSource.values) {
        if (source.name == token) matched.add(source);
      }
    }
    return matched;
  }

  /// PreCompact matcher: omitted/empty/`*` matches every trigger; unknown
  /// tokens simply match no trigger.
  static Set<PreCompactTrigger>? _parseTriggerMatcher(
    Map rawGroup,
    Logger log,
  ) {
    if (!rawGroup.containsKey('matcher')) return null;
    final rawMatcher = rawGroup['matcher'];
    if (rawMatcher is! String) {
      log.warning(
        'Hook settings skipped a PreCompact group with a malformed matcher.',
      );
      return _invalidTriggers;
    }
    final tokens = _matcherTokens(rawMatcher);
    if (tokens.isEmpty || tokens.contains('*')) return null;
    final matched = <PreCompactTrigger>{};
    for (final token in tokens) {
      for (final trigger in PreCompactTrigger.values) {
        if (trigger.name == token) matched.add(trigger);
      }
    }
    return matched;
  }

  /// ContextThreshold matcher: exactly one whole percentage from 1 to 99.
  /// Anything else (omitted, empty, `*`, joined values, decimals, out of
  /// range, non-string) skips the group with one warning.
  static int? _parseThresholdMatcher(Map rawGroup, Logger log) {
    final rawMatcher = rawGroup['matcher'];
    final trimmed = rawMatcher is String ? rawMatcher.trim() : null;
    final value = trimmed == null || !RegExp(r'^\d+$').hasMatch(trimmed)
        ? null
        : int.tryParse(trimmed);
    if (value == null || value < 1 || value > 99) {
      log.warning(
        'Hook settings skipped a ContextThreshold group: its matcher must '
        'be one whole percentage from 1 to 99.',
      );
      return null;
    }
    return value;
  }

  /// Tool-event matcher: omitted/empty/`*` matches every tool; otherwise
  /// the `|`-joined tokens are kept verbatim (Sanad names, Claude Code
  /// aliases, MCP full names, trailing-`*` prefixes). A non-string matcher
  /// skips the group.
  static List<String>? _parseToolMatcher(
    Map rawGroup,
    Logger log,
    HookEvent event,
  ) {
    if (!rawGroup.containsKey('matcher')) return null;
    final rawMatcher = rawGroup['matcher'];
    if (rawMatcher is! String) {
      log.warning(
        'Hook settings skipped a ${event.wireName} group with a malformed '
        'matcher.',
      );
      return const [];
    }
    final tokens = _matcherTokens(rawMatcher);
    if (tokens.isEmpty || tokens.contains('*')) return null;
    return tokens;
  }

  /// Kind-event matcher: omitted/empty/`*` matches every kind; otherwise
  /// the `|`-joined tokens are kept verbatim (`permission`, `question`,
  /// `secret`, `archive`, `delete`, trailing-`*` prefixes). A non-string
  /// matcher skips the group with one warning (empty list sentinel).
  static List<String>? _parseKindMatcher(
    Map rawGroup,
    Logger log,
    HookEvent event,
  ) {
    if (!rawGroup.containsKey('matcher')) return null;
    final rawMatcher = rawGroup['matcher'];
    if (rawMatcher is! String) {
      log.warning(
        'Hook settings skipped a ${event.wireName} group with a malformed '
        'matcher.',
      );
      return const [];
    }
    final tokens = _matcherTokens(rawMatcher);
    if (tokens.isEmpty || tokens.contains('*')) return null;
    return tokens;
  }

  static List<String> _matcherTokens(String matcher) => matcher
      .split('|')
      .map((token) => token.trim())
      .where((token) => token.isNotEmpty)
      .toList(growable: false);

  static HookCommand? _parseCommand(
    Object? rawHook,
    Logger log, {
    bool strict = false,
  }) {
    HookCommand? reject(String reason) {
      if (strict) throw invalidConversationHooks(reason);
      log.warning('Hook settings skipped $reason.');
      return null;
    }

    if (rawHook is! Map) return reject('a malformed hook entry');
    const allowed = {'type', 'command', 'timeout'};
    if (rawHook.keys.any((key) => !allowed.contains(key.toString()))) {
      return reject('a hook entry with an unknown field');
    }
    if (rawHook['type'] != 'command') {
      return reject('a hook entry with an unsupported type');
    }
    final rawCommand = rawHook['command'];
    if (rawCommand is! String || rawCommand.trim().isEmpty) {
      return reject('a hook entry without a command');
    }
    var timeoutMs = HooksConfig.defaultTimeoutSeconds * 1000;
    if (rawHook.containsKey('timeout')) {
      final rawTimeout = rawHook['timeout'];
      if (rawTimeout is! num || !rawTimeout.isFinite || rawTimeout <= 0) {
        return reject('a hook entry with a malformed timeout');
      }
      timeoutMs = (rawTimeout * 1000).round();
      if (timeoutMs <= 0) {
        return reject('a hook entry with a malformed timeout');
      }
    }
    return HookCommand(command: rawCommand, timeoutMs: timeoutMs);
  }

  String _resolvedHome() {
    final configured = _settingsStore.homeDirectoryPath?.trim() ?? '';
    return configured.isNotEmpty ? configured : getSanadHome();
  }

  Future<List<String>> _documentPaths(String? workspacePath) async {
    final home = _resolvedHome();
    final paths = <String>[
      p.join(home, WorkspaceSettingsHome.settingsDocumentName),
    ];
    final path = workspacePath?.trim() ?? '';
    if (path.isNotEmpty) {
      try {
        final workspaceHome =
            _settingsStore.workspaceSettingsHome ??
            WorkspaceSettingsHome(homeDirectoryPath: home);
        final relative = await workspaceHome.relativeDirectory(path);
        paths.add(
          p.join(home, relative, WorkspaceSettingsHome.settingsDocumentName),
        );
      } catch (_) {
        // The cache stays conservative: an unresolvable workspace document
        // is simply always re-read through the general stamp below.
      }
    }
    return paths;
  }

  static String _stamp(String path) {
    try {
      final stat = File(path).statSync();
      if (stat.type == FileSystemEntityType.notFound) return 'missing';
      return '${stat.modified.microsecondsSinceEpoch}:${stat.size}';
    } catch (_) {
      return 'error';
    }
  }

  static bool _stampsUnchanged(Map<String, String> stamps) {
    for (final entry in stamps.entries) {
      if (_stamp(entry.key) != entry.value) return false;
    }
    return true;
  }
}

/// Compatibility name for the existing loader vocabulary.
typedef SessionStartHookLoader = HookSettingsLoader;

class _CachedGroups {
  const _CachedGroups({required this.groups, required this.stamps});

  final List<HookGroup> groups;
  final Map<String, String> stamps;
}
