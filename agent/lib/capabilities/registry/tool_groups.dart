import '../models/local_tool_spec.dart';

/// The core tool groups a workspace can switch off, and the classification that
/// derives their membership.
///
/// Membership is derived, never hand-maintained: a tool joins a core group only
/// through the category it declares on its [LocalToolSpec]. A category that
/// names no group leaves the tool ungrouped, so no group switch can claim it.
/// Connector tools are grouped by their server namespace instead, and their
/// state stays with the connector that owns them.
class ToolGroups {
  const ToolGroups._();

  static const String files = 'files';
  static const String shell = 'shell';
  static const String webSearch = 'web_search';
  static const String computerUse = 'computer_use';

  /// Every core group, in the order the Tools tab renders them.
  static const List<String> coreGroupIds = <String>[
    files,
    shell,
    webSearch,
    computerUse,
  ];

  /// Namespace prefix that identifies a connector group.
  static const String connectorPrefix = 'connector:';

  /// Declared category → core group.
  ///
  /// One group may own several categories (Files owns reads and searches), and
  /// a category appears here only when a group genuinely owns the whole family.
  static const Map<String, String> categoryGroups = <String, String>{
    'workspace_io': files,
    'workspace_search': files,
    'shell_execution': shell,
    'web': webSearch,
    'system_control': computerUse,
  };

  /// Categories the daemon classifies today and that belong to no core group.
  ///
  /// A category outside both this set and [categoryGroups] is unproven: while
  /// any group is switched off, such a tool is not trusted and does not run, so
  /// a tool family the build cannot place is never silently enabled by a group
  /// switch it does not appear under.
  static const Set<String> ungroupedCategories = <String>{
    'core',
    'system',
    'skills',
    'platform',
    'mcp',
    'host_discovery',
    'tool_discovery',
    'unknown',
  };

  /// The core tool inventory, by declared category.
  ///
  /// This is the only hand-written list in the group surface, and it exists for
  /// one purpose: the size of a group in a device that has not assembled a turn
  /// yet. Enforcement never reads it — it classifies the live [LocalToolSpec] —
  /// and `tool_group_policy_test.dart` asserts every entry's category belongs
  /// to a core group and every group has at least one entry, so a reported
  /// count is never taken from a family that belongs to no group.
  static const Map<String, String> declaredCoreTools = <String, String>{
    'file_read': 'workspace_io',
    'file_write': 'workspace_io',
    'file_edit': 'workspace_io',
    'view_image': 'workspace_io',
    'search_glob': 'workspace_search',
    'search_grep': 'workspace_search',
    'shell_execute': 'shell_execution',
    'web_search': 'web',
    'web_fetch': 'web',
    'system_screenshot': 'system_control',
    'system_mouse': 'system_control',
    'system_keyboard': 'system_control',
  };

  /// The core group [category] declares, or `null` when it declares none.
  static String? coreGroupForCategory(String? category) =>
      categoryGroups[category?.trim().toLowerCase() ?? ''];

  /// The connector namespace [spec] belongs to, or `null` for a core tool.
  static String? connectorName(LocalToolSpec spec) {
    final name = spec.serverName?.trim() ?? '';
    if (name.isEmpty) return null;
    if (spec.source['type']?.toString() != 'mcp_server' &&
        spec.category.trim().toLowerCase() != 'mcp') {
      return null;
    }
    return name;
  }

  /// How many tools the daemon declares for [groupId].
  static int declaredToolCount(String groupId) => declaredCoreTools.values
      .where((category) => coreGroupForCategory(category) == groupId)
      .length;
}

/// The workspace-scoped decision about which core tool groups run.
///
/// The document is versioned so an older daemon reading a newer document never
/// widens access: an unversioned or newer block is not guessed at, and every
/// core group it describes is treated as switched off until the stored document
/// can be read by the build that wrote it.
class ToolGroupPolicy {
  const ToolGroupPolicy._({
    required this.disabledGroups,
    required this.failClosed,
  });

  /// Version of the persisted document this build writes and honours.
  static const int schemaVersion = 1;

  /// Key of the block this owner reads and writes in the workspace settings
  /// document. There is no second document: the disabled set lives beside the
  /// other workspace settings under the Agent Home.
  static const String documentKey = 'tool_groups';

  /// The largest stored set this owner accepts before treating the document as
  /// unreadable, so a malformed file cannot turn into unbounded work.
  static const int maxStoredGroups = 64;

  /// Nothing is switched off. The default posture of every workspace.
  static const ToolGroupPolicy empty = ToolGroupPolicy._(
    disabledGroups: <String>{},
    failClosed: false,
  );

  /// The stored ids, verbatim. An id this build cannot name is kept so a write
  /// never drops a decision a newer build made.
  final Set<String> disabledGroups;

  /// True when the stored document cannot be honoured: an unversioned block, a
  /// newer version, or a shape this build does not understand.
  final bool failClosed;

  bool get isEmpty => disabledGroups.isEmpty && !failClosed;

  /// Whether [groupId] may run.
  bool isGroupEnabled(String groupId) =>
      !failClosed && !disabledGroups.contains(groupId);

  /// Stored ids that name no core group this build knows.
  Set<String> get unresolvedGroupIds => disabledGroups
      .where((id) => !ToolGroups.coreGroupIds.contains(id))
      .toSet();

  /// Whether a tool with [spec] may run in this workspace.
  ///
  /// A group decides only the tools it classifies. An ungrouped tool is left
  /// alone while nothing is switched off — the behaviour of a workspace that
  /// never used this surface — and once a group is off, a category the build
  /// cannot place does not run, so an unknown family is never enabled by
  /// omission.
  bool allows(LocalToolSpec spec) {
    if (isEmpty) return true;
    final group = ToolGroups.coreGroupForCategory(spec.category);
    if (group != null) return isGroupEnabled(group);
    if (ToolGroups.connectorName(spec) != null) return true;
    return ToolGroups.ungroupedCategories.contains(
      spec.category.trim().toLowerCase(),
    );
  }

  /// The same policy with [groupId] switched on or off.
  ToolGroupPolicy withGroup(String groupId, {required bool enabled}) {
    final next = <String>{...disabledGroups};
    if (enabled) {
      next.remove(groupId);
    } else {
      next.add(groupId);
    }
    return ToolGroupPolicy._(disabledGroups: next, failClosed: failClosed);
  }

  /// The block this owner stores.
  Map<String, dynamic> toDocument() => <String, dynamic>{
    'version': schemaVersion,
    'disabled': (disabledGroups.toList()..sort()),
  };

  /// [settings] with this block replaced, keeping every other workspace setting.
  ///
  /// Refused for a document this build could not read: writing an empty set over
  /// a newer document would widen access instead of preserving its decision.
  Map<String, dynamic> writeInto(Map<String, dynamic> settings) {
    if (failClosed) {
      throw const ToolGroupDocumentException(
        'The stored tool group settings were written by a newer Agent.',
      );
    }
    return <String, dynamic>{...settings, documentKey: toDocument()};
  }

  /// Reads the block of one workspace settings document.
  static ToolGroupPolicy fromDocument(Map<String, dynamic> settings) {
    final raw = settings[documentKey];
    if (raw == null) return empty;
    if (raw is! Map) return _unreadable;
    final version = raw['version'];
    if (version is! int || version != schemaVersion) return _unreadable;
    final disabled = raw['disabled'];
    if (disabled == null) return empty;
    if (disabled is! List || disabled.length > maxStoredGroups) {
      return _unreadable;
    }
    final ids = <String>{};
    for (final entry in disabled) {
      if (entry is! String) return _unreadable;
      final trimmed = entry.trim();
      if (trimmed.isEmpty) return _unreadable;
      ids.add(trimmed);
    }
    return ToolGroupPolicy._(disabledGroups: ids, failClosed: false);
  }

  static const ToolGroupPolicy _unreadable = ToolGroupPolicy._(
    disabledGroups: <String>{},
    failClosed: true,
  );

  @override
  String toString() =>
      'ToolGroupPolicy(disabled: ${disabledGroups.toList()..sort()}, '
      'failClosed: $failClosed)';
}

/// A stored tool group document this build refuses to read or overwrite.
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
