/// User-facing workspace labels.
///
/// A workspace identity is never a name. The Agent can report a
/// `workspace_name` that is really the opaque id of a workspace it knows by key
/// only, and the Client itself synthesizes a workspace for a session whose
/// workspace is not registered. Rendering that value would print an internal
/// identifier into the conversation list, so every surface resolves its label
/// through [resolveWorkspaceDisplayName] instead of reading `workspace_name`
/// directly.
///
/// The order is fixed: a registered workspace's name, then the name the Agent
/// reported, then the folder the workspace points at. When none of them is human
/// readable the label is empty and the caller omits it.
library;

import '../models/session_workspace_scope.dart';

final RegExp _uuidPattern = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);
final RegExp _hexIdentifierPattern = RegExp(r'^[0-9a-fA-F][0-9a-fA-F-]*$');
final RegExp _pathSeparators = RegExp(r'[/\\]');

/// Whether [value] is an opaque identifier rather than a human name.
///
/// Matches a UUID, a long hex run, an `exec_root:` identity, or the workspace's
/// own id — the shapes that reach the Client as a "name" when a workspace was
/// never registered with one.
bool isOpaqueWorkspaceIdentifier(String? value, {String? workspaceId}) {
  final candidate = value?.trim();
  if (candidate == null || candidate.isEmpty) return true;
  final id = workspaceId?.trim();
  if (id != null && id.isNotEmpty && candidate.toLowerCase() == id.toLowerCase()) {
    return true;
  }
  if (candidate.startsWith(execRootWorkspacePrefix)) return true;
  if (_uuidPattern.hasMatch(candidate)) return true;
  return candidate.length >= 12 && _hexIdentifierPattern.hasMatch(candidate);
}

/// The last folder segment of [path], for use as a workspace label.
String? workspaceFolderName(String? path) {
  final candidate = path?.trim();
  if (candidate == null || candidate.isEmpty) return null;
  final segments = candidate
      .split(_pathSeparators)
      .where((segment) => segment.isNotEmpty)
      .toList(growable: false);
  if (segments.isEmpty) return null;
  return segments.last;
}

/// The label a workspace may show to a user, or null when nothing human is
/// known.
///
/// [registeredName] is the inventory name of the workspace, when the caller has
/// the device's workspace list. [name] is whatever the session reported,
/// [path] the workspace folder, and [workspaceId] the identity those values
/// belong to.
String? resolveWorkspaceDisplayName({
  String? registeredName,
  String? name,
  String? path,
  String? workspaceId,
}) {
  final registered = _humanName(registeredName, workspaceId);
  if (registered != null) {
    return _withoutPathShape(registered);
  }

  final reported = _humanName(name, workspaceId);
  if (reported != null) {
    return _withoutPathShape(reported);
  }

  final folder = workspaceFolderName(path) ??
      (isExecRootWorkspaceId(workspaceId)
          ? workspaceFolderName(
              workspaceId!.trim().substring(execRootWorkspacePrefix.length),
            )
          : null);
  return folder == null || folder.isEmpty ? null : folder;
}

String? _humanName(String? value, String? workspaceId) {
  final candidate = value?.trim();
  if (candidate == null || candidate.isEmpty) return null;
  return isOpaqueWorkspaceIdentifier(candidate, workspaceId: workspaceId)
      ? null
      : candidate;
}

/// A name that is really an absolute path is shown as its folder.
String _withoutPathShape(String value) {
  if (!value.contains('/') && !value.contains('\\')) return value;
  return workspaceFolderName(value) ?? value;
}
