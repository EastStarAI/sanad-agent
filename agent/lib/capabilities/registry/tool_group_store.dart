import 'dart:async';

import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';

import 'tool_groups.dart';

/// Owns the workspace-scoped set of switched-off tool groups.
///
/// The set lives in the workspace settings document the Agent Home already owns
/// (`<SANAD_HOME>/workspaces/<workspace-id>/settings.json`), beside the other
/// workspace settings. There is no second document and nothing is written into
/// the user's project folder.
///
/// Every mutation is a read-modify-write of that one document, so mutations are
/// serialized here: two toggles that arrive together can never interleave and
/// lose one decision.
class ToolGroupStore {
  ToolGroupStore({SanadSettingsStore? settings})
    : _settings = settings ?? const SanadSettingsStore();

  final SanadSettingsStore _settings;

  /// Tail of the mutation queue. Reads never wait on it.
  Future<void> _tail = Future<void>.value();

  /// The stored policy of [workspacePath], or the empty policy when the
  /// workspace has no stored decision (or there is no workspace at all).
  Future<ToolGroupPolicy> read(String? workspacePath) async {
    final path = workspacePath?.trim() ?? '';
    if (path.isEmpty) return ToolGroupPolicy.empty;
    final document = await _settings.readWorkspaceSettingsDocument(path);
    return ToolGroupPolicy.fromDocument(document);
  }

  /// Switches one core group on or off and returns the written policy.
  ///
  /// Throws [UnknownToolGroupException] for an id the daemon does not classify
  /// — a switch that cannot name its members is never stored — and
  /// [ToolGroupDocumentException] when the stored document came from a build
  /// this one cannot read.
  Future<ToolGroupPolicy> setGroup(
    String workspacePath, {
    required String groupId,
    required bool enabled,
  }) {
    final id = groupId.trim();
    if (!ToolGroups.coreGroupIds.contains(id)) {
      throw UnknownToolGroupException(id);
    }
    final path = workspacePath.trim();
    if (path.isEmpty) {
      throw ArgumentError.value(workspacePath, 'workspacePath', 'required');
    }
    return _serialize(() async {
      final document = await _settings.readWorkspaceSettingsDocument(path);
      final next = ToolGroupPolicy.fromDocument(
        document,
      ).withGroup(id, enabled: enabled);
      await _settings.saveWorkspaceSettingsDocument(
        path,
        next.writeInto(document),
      );
      return next;
    });
  }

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
