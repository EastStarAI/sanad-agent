import '../models/local_tool_spec.dart';
import '../skills/skill_identity.dart';
import 'tool_groups.dart';

/// One agent-level or workspace-level tool-control document.
///
/// The same versioned block is stored twice: once in the Agent Home's
/// agent-level settings (the global baseline) and once in each workspace's
/// settings document (the local narrowing). Effective state is the global
/// baseline narrowed by the workspace:
///
///     enabled = globally enabled AND not locally disabled
///
/// A workspace can therefore only take capability away. It can never turn on
/// something the agent-level document switched off, which is why there is no
/// tri-state override and no override badge.
///
/// The document is versioned so an older daemon reading a newer document never
/// widens access: an unversioned block or a version this build does not
/// implement is not guessed at, and every group it describes is treated as
/// switched off until the build that wrote it reads it again.
class ToolGroupPolicy {
  const ToolGroupPolicy._({
    required this.disabledGroups,
    required this.disabledTools,
    required this.disabledSkills,
    required this.disabledConnectors,
    required this.disabledConnectorTools,
    required this.failClosed,
  });

  /// Version of the persisted document this build writes and honours.
  ///
  /// Version 3 adds the per-connector-tool narrowing. An older build reading
  /// it fails closed instead of widening access, which is why the version is
  /// raised by every additive decision.
  static const int schemaVersion = 3;

  /// The previous document this build still reads (per-tool sets).
  static const int previousSchemaVersion = 2;

  /// The oldest document this build still reads.
  ///
  /// Version 1 stored only a group set. Reading it keeps every existing local
  /// decision valid; writing always produces [schemaVersion], so an older
  /// build that reads the result fails closed instead of ignoring the newer
  /// per-tool decisions.
  static const int legacySchemaVersion = 1;

  /// Key of the block this owner reads and writes in the settings document.
  static const String documentKey = 'tool_groups';

  /// The largest stored set this owner accepts before treating the document as
  /// unreadable, so a malformed file cannot turn into unbounded work.
  static const int maxStoredEntries = 4096;

  /// Nothing is switched off. The default posture of every scope.
  static const ToolGroupPolicy empty = ToolGroupPolicy._(
    disabledGroups: <String>{},
    disabledTools: <String>{},
    disabledSkills: <String>{},
    disabledConnectors: <String>{},
    disabledConnectorTools: <String, Set<String>>{},
    failClosed: false,
  );

  /// Stored ids, verbatim. An id this build cannot name is kept so a write
  /// never drops a decision a newer build made.
  final Set<String> disabledGroups;

  /// Individual tool keys this document switched off.
  ///
  /// A group switch never edits this set: switching a group off leaves each
  /// member's remembered state alone, so switching it back on restores exactly
  /// the members that were on.
  final Set<String> disabledTools;

  /// Individual skill keys this document switched off.
  final Set<String> disabledSkills;

  /// Connector names this document switched off.
  ///
  /// Connector configuration, credentials, and OAuth stay with the connector;
  /// this set only narrows whether its tools are offered and executable.
  final Set<String> disabledConnectors;

  /// Individual connector tools this document switched off, keyed by the
  /// connector's exact name and holding the server's exact raw tool names.
  ///
  /// A connector tool has two independent gates: its connector's own
  /// configuration (`enabled`, `disabledTools`, `toolSelection`, credentials,
  /// OAuth) and this narrowing. Switching the connector off leaves this map
  /// untouched, so switching it back on restores exactly the tools that were on.
  final Map<String, Set<String>> disabledConnectorTools;

  /// True when the stored document cannot be honoured: an unversioned block, a
  /// newer version, or a shape this build does not understand.
  final bool failClosed;

  bool get isEmpty =>
      disabledGroups.isEmpty &&
      disabledTools.isEmpty &&
      disabledSkills.isEmpty &&
      disabledConnectors.isEmpty &&
      disabledConnectorTools.isEmpty &&
      !failClosed;

  /// Whether [groupId] may run in this scope.
  bool isGroupEnabled(String groupId) =>
      !failClosed && !disabledGroups.contains(groupId.trim());

  /// Whether [toolName]'s own remembered key is on.
  ///
  /// This is the stored member state, not the effective one: a group that is
  /// off does not rewrite it. Use [allowsTool] for execution.
  bool isToolKeyEnabled(String toolName) {
    if (failClosed) return false;
    final key = toolName.trim();
    if (disabledTools.contains(key)) return false;
    // A stored document from before the one secret tool switched off all
    // three old names: the one tool keeps that decision.
    return !(key == ToolGroups.secretTool &&
        ToolGroups.legacySecretToolNames.every(disabledTools.contains));
  }

  /// Whether [skillName]'s own remembered key is on.
  ///
  /// Skills are stored and addressed as paths, so the stored keys and the
  /// requested name are compared by their canonical identity: `graphify/`
  /// switches off `graphify`, exactly as the loader resolves them.
  bool isSkillKeyEnabled(String skillName) {
    if (failClosed) return false;
    final key = SkillIdentity.canonical(skillName);
    if (key.isEmpty) return false;
    for (final disabled in disabledSkills) {
      if (SkillIdentity.canonical(disabled) == key) return false;
    }
    return true;
  }

  /// Whether [serverName]'s connector is enabled in this scope.
  ///
  /// A document this build cannot honour (a newer version or a malformed
  /// shape) reports every connector off, exactly as it reports every group and
  /// member off. Connector configuration is untouched; only offering and
  /// execution are narrowed.
  bool isConnectorEnabled(String serverName) =>
      !failClosed &&
      !disabledConnectors.any(
        (stored) => _compareName(stored) == _compareName(serverName),
      );

  /// Whether [toolName]'s own remembered key is on for [serverName].
  ///
  /// This is the stored member state, not the effective one: a connector that
  /// is switched off does not rewrite it, exactly as a group switch leaves its
  /// members alone. Use [isConnectorToolEnabled] for execution.
  bool isConnectorToolKeyEnabled(String serverName, String toolName) {
    if (failClosed) return false;
    final tool = toolName.trim();
    if (tool.isEmpty) return false;
    return !_storedConnectorTools(serverName).contains(tool);
  }

  /// Whether [toolName] of [serverName] may run in this scope.
  bool isConnectorToolEnabled(String serverName, String toolName) =>
      isConnectorEnabled(serverName) &&
      isConnectorToolKeyEnabled(serverName, toolName);

  /// The stored names switched off for [serverName], verbatim.
  Set<String> connectorToolKeys(String serverName) =>
      _storedConnectorTools(serverName);

  /// Every stored tool decision for [serverName], across spellings of its key.
  Set<String> _storedConnectorTools(String serverName) {
    final key = _compareName(serverName);
    return {
      for (final entry in disabledConnectorTools.entries)
        if (_compareName(entry.key) == key) ...entry.value,
    };
  }

  /// Whether a tool with [spec] may run.
  ///
  /// A connector tool belongs to the connector that owns it, so it is decided
  /// by the connector set. Every agent tool belongs to exactly one group; a
  /// per-tool group also honours the member's own key, while an all-together
  /// group is decided by the group alone.
  bool allowsSpec(LocalToolSpec spec) {
    if (failClosed) return false;
    final connector = ToolGroups.connectorName(spec);
    if (connector != null) {
      return isConnectorToolEnabled(connector, ToolGroups.connectorToolName(spec) ?? '');
    }
    final group = ToolGroups.groupForSpec(spec);
    if (group == null) return true;
    if (!isGroupEnabled(group.id)) return false;
    if (group.isAllTogether) return true;
    return isToolKeyEnabled(spec.name);
  }

  /// Whether an installed skill may be loaded.
  bool allowsSkill(String skillName) =>
      isGroupEnabled(ToolGroups.skills) && isSkillKeyEnabled(skillName);

  /// Whether a connector's tools may be offered and executed.
  bool allowsConnector(String serverName) =>
      isConnectorEnabled(serverName);

  /// This document narrowed by [local].
  ///
  /// Used to combine the global baseline with one workspace: the workspace can
  /// only add disabled entries, never remove them.
  ToolGroupPolicy narrowedBy(ToolGroupPolicy local) => ToolGroupPolicy._(
    disabledGroups: <String>{...disabledGroups, ...local.disabledGroups},
    disabledTools: <String>{...disabledTools, ...local.disabledTools},
    disabledSkills: <String>{...disabledSkills, ...local.disabledSkills},
    disabledConnectors: <String>{
      ...disabledConnectors,
      ...local.disabledConnectors,
    },
    disabledConnectorTools: _unionConnectorTools(
      disabledConnectorTools,
      local.disabledConnectorTools,
    ),
    failClosed: failClosed || local.failClosed,
  );

  /// The same policy with [groupId] switched on or off.
  ToolGroupPolicy withGroup(String groupId, {required bool enabled}) =>
      _copyWith(
        disabledGroups: _toggled(disabledGroups, groupId, enabled: enabled),
      );

  /// The same policy with one member key switched on or off.
  ToolGroupPolicy withTool(String toolName, {required bool enabled}) {
    final next = _toggled(disabledTools, toolName, enabled: enabled);
    // Turning the one secret tool on clears the old per-tool names that
    // would otherwise keep it off.
    if (enabled && toolName.trim() == ToolGroups.secretTool) {
      next.removeAll(ToolGroups.legacySecretToolNames);
    }
    return _copyWith(disabledTools: next);
  }

  /// The same policy with one skill key switched on or off.
  ToolGroupPolicy withSkill(String skillName, {required bool enabled}) =>
      _copyWith(
        disabledSkills: _toggled(disabledSkills, skillName, enabled: enabled),
      );

  /// The same policy with one connector switched on or off.
  ///
  /// The per-tool map is left exactly as it was: a master switch is not a bulk
  /// member edit, so remembered member state survives it.
  ToolGroupPolicy withConnector(String serverName, {required bool enabled}) {
    final name = serverName.trim();
    final key = _compareName(name);
    final next = <String>{
      for (final stored in disabledConnectors)
        if (_compareName(stored) != key) stored,
    };
    if (!enabled) next.add(name);
    return _copyWith(disabledConnectors: next);
  }

  /// The same policy with one connector tool switched on or off.
  ToolGroupPolicy withConnectorTool(
    String serverName,
    String toolName, {
    required bool enabled,
  }) {
    final connector = serverName.trim();
    final tool = toolName.trim();
    if (connector.isEmpty || tool.isEmpty) {
      throw ArgumentError('A connector tool needs both names.');
    }
    final key = _compareName(connector);
    final tools = _storedConnectorTools(connector);
    if (enabled) {
      tools.remove(tool);
    } else {
      tools.add(tool);
    }
    final next = <String, Set<String>>{
      for (final entry in disabledConnectorTools.entries)
        if (_compareName(entry.key) != key) entry.key: <String>{...entry.value},
    };
    if (tools.isNotEmpty) next[connector] = tools;
    return _copyWith(disabledConnectorTools: next);
  }

  /// Stored group ids that name no group this build knows.
  Set<String> get unresolvedGroupIds =>
      disabledGroups.where((id) => !ToolGroups.isKnownGroup(id)).toSet();

  /// The block this owner stores.
  Map<String, dynamic> toDocument() {
    final groups = disabledGroups.toList()..sort();
    final tools = disabledTools.toList()..sort();
    final skills = disabledSkills.toList()..sort();
    final connectors = disabledConnectors.toList()..sort();
    final connectorTools = <String, dynamic>{
      for (final connector in (disabledConnectorTools.keys.toList()..sort()))
        connector: (disabledConnectorTools[connector]!.toList()..sort()),
    };
    return <String, dynamic>{
      'version': schemaVersion,
      'disabled': groups,
      if (tools.isNotEmpty) 'disabled_tools': tools,
      if (skills.isNotEmpty) 'disabled_skills': skills,
      if (connectors.isNotEmpty) 'disabled_connectors': connectors,
      if (connectorTools.isNotEmpty)
        'disabled_connector_tools': connectorTools,
    };
  }

  /// [settings] with this block replaced, keeping every other setting.
  ///
  /// Refused for a document this build could not read: writing an empty set
  /// over a newer document would widen access instead of preserving its
  /// decision.
  Map<String, dynamic> writeInto(Map<String, dynamic> settings) {
    if (failClosed) {
      throw const ToolGroupDocumentException(
        'The stored tool settings were written by a newer Agent.',
      );
    }
    return <String, dynamic>{...settings, documentKey: toDocument()};
  }

  /// Reads the block of one settings document.
  static ToolGroupPolicy fromDocument(Map<String, dynamic> settings) {
    final raw = settings[documentKey];
    if (raw == null) return empty;
    if (raw is! Map) return _unreadable;
    final version = raw['version'];
    if (version is! int) return _unreadable;
    if (version != schemaVersion &&
        version != previousSchemaVersion &&
        version != legacySchemaVersion) {
      return _unreadable;
    }
    // Every version this build writes stores `disabled`, even when empty. A
    // document without it is truncated, not a document that disables nothing,
    // so it fails closed instead of re-enabling every group.
    if (!raw.containsKey('disabled')) return _unreadable;
    final groups = _readSet(raw['disabled']);
    if (groups == null) return _unreadable;
    if (version == legacySchemaVersion) {
      return ToolGroupPolicy._(
        disabledGroups: groups,
        disabledTools: const <String>{},
        disabledSkills: const <String>{},
        disabledConnectors: const <String>{},
        disabledConnectorTools: const <String, Set<String>>{},
        failClosed: false,
      );
    }
    final tools = _readSet(raw['disabled_tools']);
    final skills = _readSet(raw['disabled_skills']);
    final connectors = _readSet(raw['disabled_connectors']);
    if (tools == null || skills == null || connectors == null) {
      return _unreadable;
    }
    final connectorTools = version >= schemaVersion
        ? _readConnectorTools(raw['disabled_connector_tools'])
        : const <String, Set<String>>{};
    if (connectorTools == null) return _unreadable;
    return ToolGroupPolicy._(
      disabledGroups: groups,
      disabledTools: tools,
      disabledSkills: skills,
      disabledConnectors: connectors,
      disabledConnectorTools: connectorTools,
      failClosed: false,
    );
  }

  /// One optional stored map: absent is empty, malformed is unreadable.
  ///
  /// Bounded twice, once per connector tool list and once in total, so a
  /// malformed document cannot turn into unbounded work. An entry with an empty
  /// list carries no decision and is dropped; duplicate connector keys that
  /// differ only in surrounding whitespace are merged instead of losing one.
  static Map<String, Set<String>>? _readConnectorTools(Object? value) {
    if (value == null) return const <String, Set<String>>{};
    if (value is! Map || value.length > maxStoredEntries) return null;
    final result = <String, Set<String>>{};
    var total = 0;
    for (final entry in value.entries) {
      final connector = entry.key;
      if (connector is! String || connector.trim().isEmpty) return null;
      final raw = entry.value;
      if (raw is! List) return null;
      final tools = _readSet(raw);
      if (tools == null) return null;
      total += tools.length;
      if (total > maxStoredEntries) return null;
      if (tools.isEmpty) continue;
      (result[connector.trim()] ??= <String>{}).addAll(tools);
    }
    return result;
  }

  /// One stored map unioned key by key, never dropping a decision.
  static Map<String, Set<String>> _unionConnectorTools(
    Map<String, Set<String>> left,
    Map<String, Set<String>> right,
  ) {
    if (right.isEmpty) return left;
    final merged = <String, Set<String>>{
      for (final entry in left.entries) entry.key: <String>{...entry.value},
    };
    for (final entry in right.entries) {
      (merged[entry.key] ??= <String>{}).addAll(entry.value);
    }
    return merged;
  }

  /// One optional stored list: absent is empty, malformed is unreadable.
  static Set<String>? _readSet(Object? value) {
    if (value == null) return <String>{};
    if (value is! List || value.length > maxStoredEntries) return null;
    final ids = <String>{};
    for (final entry in value) {
      if (entry is! String) return null;
      final trimmed = entry.trim();
      if (trimmed.isEmpty) return null;
      ids.add(trimmed);
    }
    return ids;
  }

  /// One connector name in the form every comparison uses: trimmed and
  /// lower-cased, exactly as the effective server merge keys connectors.
  ///
  /// Stored names stay verbatim so a decision this build cannot name is never
  /// dropped; only the comparison is normalized.
  static String _compareName(String name) => name.trim().toLowerCase();

  static Set<String> _toggled(
    Set<String> current,
    String id, {
    required bool enabled,
  }) {
    final next = <String>{...current};
    final trimmed = id.trim();
    if (enabled) {
      next.remove(trimmed);
    } else {
      next.add(trimmed);
    }
    return next;
  }

  ToolGroupPolicy _copyWith({
    Set<String>? disabledGroups,
    Set<String>? disabledTools,
    Set<String>? disabledSkills,
    Set<String>? disabledConnectors,
    Map<String, Set<String>>? disabledConnectorTools,
  }) => ToolGroupPolicy._(
    disabledGroups: disabledGroups ?? this.disabledGroups,
    disabledTools: disabledTools ?? this.disabledTools,
    disabledSkills: disabledSkills ?? this.disabledSkills,
    disabledConnectors: disabledConnectors ?? this.disabledConnectors,
    disabledConnectorTools:
        disabledConnectorTools ?? this.disabledConnectorTools,
    failClosed: failClosed,
  );

  static const ToolGroupPolicy _unreadable = ToolGroupPolicy._(
    disabledGroups: <String>{},
    disabledTools: <String>{},
    disabledSkills: <String>{},
    disabledConnectors: <String>{},
    disabledConnectorTools: <String, Set<String>>{},
    failClosed: true,
  );

  @override
  String toString() =>
      'ToolGroupPolicy(groups: ${disabledGroups.toList()..sort()}, '
      'tools: ${disabledTools.toList()..sort()}, '
      'skills: ${disabledSkills.toList()..sort()}, '
      'connectors: ${disabledConnectors.toList()..sort()}, '
      'connectorTools: ${disabledConnectorTools.keys.toList()..sort()}, '
      'failClosed: $failClosed)';
}

/// A stored tool settings document this build refuses to read or overwrite.
class ToolGroupDocumentException implements Exception {
  const ToolGroupDocumentException(this.message);

  final String message;

  @override
  String toString() => 'ToolGroupDocumentException: $message';
}

/// A tool group id the daemon does not classify.
class UnknownToolGroupException implements Exception {
  const UnknownToolGroupException(this.groupId);

  final String groupId;

  @override
  String toString() => 'UnknownToolGroupException: $groupId';
}
