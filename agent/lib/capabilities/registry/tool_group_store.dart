import 'dart:async';

import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';

import 'tool_groups.dart';

/// Which control a write changes.
enum ToolControlTarget { group, tool, skill, connector, connectorTool }

/// Which document a read or write addresses.
enum ToolControlScope {
  /// The agent-level baseline, stored in the Agent Home.
  global,

  /// One workspace's narrowing, stored in that workspace's settings document.
  workspace;

  static ToolControlScope fromWire(Object? value) {
    for (final scope in values) {
      if (scope.name == value) return scope;
    }
    return workspace;
  }
}

/// A tool control a workspace tried to turn on while the global baseline has it
/// off.
///
/// A workspace may only narrow, so this is a refusal, not an override: the
/// caller must change the global baseline instead.
class ToolGroupLockedException implements Exception {
  const ToolGroupLockedException(this.target, this.id);

  final ToolControlTarget target;
  final String id;

  @override
  String toString() => 'ToolGroupLockedException: ${target.name} $id is off '
      'globally.';
}

/// A member write addressed an all-together group, which has no editable keys.
class ToolGroupNotSplittableException implements Exception {
  const ToolGroupNotSplittableException(this.groupId);

  final String groupId;

  @override
  String toString() =>
      'ToolGroupNotSplittableException: $groupId is controlled as one switch';
}

/// Owns the global tool baseline and each workspace's narrowing.
///
/// The global document is the Agent Home's agent-level `settings.json`. Each
/// workspace's document is `<SANAD_HOME>/workspaces/<workspace-id>/settings.json`,
/// beside the other workspace settings. Nothing is written into the user's
/// project folder and there is no third document.
///
/// Every mutation is a read-modify-write of one document, serialized here across
/// both scopes: two toggles that arrive together can never interleave and lose
/// one decision.
class ToolGroupStore {
  ToolGroupStore({SanadSettingsStore? settings})
    : _settings = settings ?? const SanadSettingsStore();

  final SanadSettingsStore _settings;

  /// Tail of the mutation queue. Reads never wait on it.
  Future<void> _tail = Future<void>.value();

  /// The agent-level baseline.
  Future<ToolGroupPolicy> readGlobalPolicy() async =>
      ToolGroupPolicy.fromDocument(
        await _settings.readAgentSettingsDocument(),
      );

  /// The narrowing stored for [workspacePath].
  ///
  /// A blank path is a scope with no workspace document, so it narrows nothing.
  /// That is what an agent-level surface sees when no workspace is selected.
  Future<ToolGroupPolicy> readWorkspacePolicy(String? workspacePath) async {
    final path = workspacePath?.trim() ?? '';
    if (path.isEmpty) return ToolGroupPolicy.empty;
    return ToolGroupPolicy.fromDocument(
      await _settings.readWorkspaceSettingsDocument(path),
    );
  }

  /// The effective policy of [workspacePath]: global baseline AND local
  /// narrowing.
  Future<ToolGroupPolicy> read(String? workspacePath) async =>
      (await readGlobalPolicy()).narrowedBy(
        await readWorkspacePolicy(workspacePath),
      );

  /// The policy of one scope, as that scope's own document stores it.
  Future<ToolGroupPolicy> readScope(
    ToolControlScope scope, {
    String? workspacePath,
  }) => scope == ToolControlScope.global
      ? readGlobalPolicy()
      : readWorkspacePolicy(workspacePath);

  /// Switches one control on or off and returns the written scope's policy.
  ///
  /// A workspace write that tries to turn something on while the global
  /// baseline has it off is refused with [ToolGroupLockedException]; a
  /// workspace write over a document this build cannot read is refused with
  /// [ToolGroupDocumentException].
  Future<ToolGroupPolicy> setControl({
    required ToolControlTarget target,
    required String id,
    required bool enabled,
    required ToolControlScope scope,
    String? workspacePath,
    String? groupId,
    String? connectorId,
  }) {
    final trimmed = id.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(id, 'id', 'required');
    }
    final connector = connectorId?.trim() ?? '';
    if (target == ToolControlTarget.connectorTool && connector.isEmpty) {
      throw ArgumentError.value(connectorId, 'connectorId', 'required');
    }
    if (target == ToolControlTarget.group && !ToolGroups.isKnownGroup(trimmed)) {
      throw UnknownToolGroupException(trimmed);
    }
    final group = groupId == null ? ToolGroups.byId(trimmed) : ToolGroups.byId(groupId);
    if (target == ToolControlTarget.tool && group?.isAllTogether == true) {
      throw ToolGroupNotSplittableException(group!.id);
    }
    final path = workspacePath?.trim() ?? '';
    if (scope == ToolControlScope.workspace && path.isEmpty) {
      throw ArgumentError.value(workspacePath, 'workspacePath', 'required');
    }

    return _serialize(() async {
      final globalDocument = await _settings.readAgentSettingsDocument();
      final global = ToolGroupPolicy.fromDocument(globalDocument);
      if (global.failClosed) {
        throw const ToolGroupDocumentException(
          'The stored tool settings were written by a newer Agent.',
        );
      }
      if (scope == ToolControlScope.workspace &&
          enabled &&
          !_globallyEnabled(
            global,
            target,
            trimmed,
            groupId: groupId,
            connectorId: connector,
          )) {
        throw ToolGroupLockedException(target, trimmed);
      }

      if (scope == ToolControlScope.global) {
        final next = _apply(
          global,
          target,
          trimmed,
          enabled: enabled,
          connectorId: connector,
        );
        await _settings.saveAgentSettingsDocument(next.writeInto(globalDocument));
        return next;
      }

      final workspaceDocument = await _settings.readWorkspaceSettingsDocument(
        path,
      );
      final local = ToolGroupPolicy.fromDocument(workspaceDocument);
      if (local.failClosed) {
        throw const ToolGroupDocumentException(
          'The stored tool settings were written by a newer Agent.',
        );
      }
      final next = _apply(
        local,
        target,
        trimmed,
        enabled: enabled,
        connectorId: connector,
      );
      await _settings.saveWorkspaceSettingsDocument(
        path,
        next.writeInto(workspaceDocument),
      );
      return next;
    });
  }

  /// Backward-compatible workspace group write used by the original surface.
  Future<ToolGroupPolicy> setGroup(
    String workspacePath, {
    required String groupId,
    required bool enabled,
  }) => setControl(
    target: ToolControlTarget.group,
    id: groupId,
    enabled: enabled,
    scope: ToolControlScope.workspace,
    workspacePath: workspacePath,
  );

  /// Backward-compatible agent-level group write.
  Future<ToolGroupPolicy> setGlobalGroup(
    String groupId, {
    required bool enabled,
  }) => setControl(
    target: ToolControlTarget.group,
    id: groupId,
    enabled: enabled,
    scope: ToolControlScope.global,
  );

  bool _globallyEnabled(
    ToolGroupPolicy global,
    ToolControlTarget target,
    String id, {
    String? groupId,
    String? connectorId,
  }) => switch (target) {
    ToolControlTarget.group => global.isGroupEnabled(id),
    ToolControlTarget.tool =>
      global.isGroupEnabled(groupId ?? ToolGroups.other) &&
          global.isToolKeyEnabled(id),
    ToolControlTarget.skill =>
      global.isGroupEnabled(ToolGroups.skills) && global.isSkillKeyEnabled(id),
    ToolControlTarget.connector => global.isConnectorEnabled(id),
    // Both connector gates decide: a workspace may not turn a tool on while
    // the master switch or the tool's own remembered key is off.
    ToolControlTarget.connectorTool => global.isConnectorToolEnabled(
      connectorId ?? '',
      id,
    ),
  };

  ToolGroupPolicy _apply(
    ToolGroupPolicy policy,
    ToolControlTarget target,
    String id, {
    required bool enabled,
    String? connectorId,
  }) => switch (target) {
    ToolControlTarget.group => policy.withGroup(id, enabled: enabled),
    ToolControlTarget.tool => policy.withTool(id, enabled: enabled),
    ToolControlTarget.skill => policy.withSkill(id, enabled: enabled),
    ToolControlTarget.connector => policy.withConnector(id, enabled: enabled),
    ToolControlTarget.connectorTool => policy.withConnectorTool(
      connectorId ?? '',
      id,
      enabled: enabled,
    ),
  };

  /// Runs [action] after every previously queued mutation has settled.
  Future<T> _serialize<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    final previous = _tail;
    _tail = completer.future.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    previous.whenComplete(() async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }
}
