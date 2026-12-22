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
    required this.failClosed,
  });

  /// Version of the persisted document this build writes and honours.
  static const int schemaVersion = 2;

  /// The older document this build still reads.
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

  /// True when the stored document cannot be honoured: an unversioned block, a
  /// newer version, or a shape this build does not understand.
  final bool failClosed;

  bool get isEmpty =>
      disabledGroups.isEmpty &&
      disabledTools.isEmpty &&
      disabledSkills.isEmpty &&
      disabledConnectors.isEmpty &&
      !failClosed;

  /// Whether [groupId] may run in this scope.
  bool isGroupEnabled(String groupId) =>
      !failClosed && !disabledGroups.contains(groupId.trim());

  /// Whether [toolName]'s own remembered key is on.
  ///
  /// This is the stored member state, not the effective one: a group that is
  /// off does not rewrite it. Use [allowsTool] for execution.
  bool isToolKeyEnabled(String toolName) =>
      !failClosed && !disabledTools.contains(toolName.trim());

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
      !failClosed && !disabledConnectors.contains(serverName.trim());

  /// Whether a tool with [spec] may run.
  ///
  /// A connector tool belongs to the connector that owns it, so it is decided
  /// by the connector set. Every agent tool belongs to exactly one group; a
  /// per-tool group also honours the member's own key, while an all-together
  /// group is decided by the group alone.
  bool allowsSpec(LocalToolSpec spec) {
    if (failClosed) return false;
    final connector = ToolGroups.connectorName(spec);
    if (connector != null) return isConnectorEnabled(connector);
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
    failClosed: failClosed || local.failClosed,
  );

  /// The same policy with [groupId] switched on or off.
  ToolGroupPolicy withGroup(String groupId, {required bool enabled}) =>
      _copyWith(
        disabledGroups: _toggled(disabledGroups, groupId, enabled: enabled),
      );

  /// The same policy with one member key switched on or off.
  ToolGroupPolicy withTool(String toolName, {required bool enabled}) =>
      _copyWith(
        disabledTools: _toggled(disabledTools, toolName, enabled: enabled),
      );

  /// The same policy with one skill key switched on or off.
  ToolGroupPolicy withSkill(String skillName, {required bool enabled}) =>
      _copyWith(
        disabledSkills: _toggled(disabledSkills, skillName, enabled: enabled),
      );

  /// The same policy with one connector switched on or off.
  ToolGroupPolicy withConnector(String serverName, {required bool enabled}) =>
      _copyWith(
        disabledConnectors: _toggled(
          disabledConnectors,
          serverName,
          enabled: enabled,
        ),
      );

  /// Stored group ids that name no group this build knows.
  Set<String> get unresolvedGroupIds =>
      disabledGroups.where((id) => !ToolGroups.isKnownGroup(id)).toSet();

  /// The block this owner stores.
  Map<String, dynamic> toDocument() {
    final groups = disabledGroups.toList()..sort();
    final tools = disabledTools.toList()..sort();
    final skills = disabledSkills.toList()..sort();
    final connectors = disabledConnectors.toList()..sort();
    return <String, dynamic>{
      'version': schemaVersion,
      'disabled': groups,
      if (tools.isNotEmpty) 'disabled_tools': tools,
      if (skills.isNotEmpty) 'disabled_skills': skills,
      if (connectors.isNotEmpty) 'disabled_connectors': connectors,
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
    if (version != schemaVersion && version != legacySchemaVersion) {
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
        failClosed: false,
      );
    }
    final tools = _readSet(raw['disabled_tools']);
    final skills = _readSet(raw['disabled_skills']);
    final connectors = _readSet(raw['disabled_connectors']);
    if (tools == null || skills == null || connectors == null) {
      return _unreadable;
    }
    return ToolGroupPolicy._(
      disabledGroups: groups,
      disabledTools: tools,
      disabledSkills: skills,
      disabledConnectors: connectors,
      failClosed: false,
    );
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
  }) => ToolGroupPolicy._(
    disabledGroups: disabledGroups ?? this.disabledGroups,
    disabledTools: disabledTools ?? this.disabledTools,
    disabledSkills: disabledSkills ?? this.disabledSkills,
    disabledConnectors: disabledConnectors ?? this.disabledConnectors,
    failClosed: failClosed,
  );

  static const ToolGroupPolicy _unreadable = ToolGroupPolicy._(
    disabledGroups: <String>{},
    disabledTools: <String>{},
    disabledSkills: <String>{},
    disabledConnectors: <String>{},
    failClosed: true,
  );

  @override
  String toString() =>
      'ToolGroupPolicy(groups: ${disabledGroups.toList()..sort()}, '
      'tools: ${disabledTools.toList()..sort()}, '
      'skills: ${disabledSkills.toList()..sort()}, '
      'connectors: ${disabledConnectors.toList()..sort()}, '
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
