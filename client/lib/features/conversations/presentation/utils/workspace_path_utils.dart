/// Maps [path] onto the Agent's workspace path model.
///
/// A tool row carries whatever the model wrote: a workspace-relative path, an
/// absolute path inside the workspace, or an absolute path outside it. Only a
/// path that lies inside [workspacePath] - the registered workspace root the
/// Agent reported - is made relative, and only on a path-segment boundary so
/// `/repo2` is never read as inside `/repo`. Everything else is returned
/// unchanged: an outside path belongs to the Agent to refuse, never to the
/// Client to rebase into the workspace.
String workspaceRelativePath(String path, String? workspacePath) {
  if (path.isEmpty || workspacePath == null || workspacePath.isEmpty) return path;
  var root = workspacePath;
  while (root.length > 1 && (root.endsWith('/') || root.endsWith('\\'))) {
    root = root.substring(0, root.length - 1);
  }
  if (path == root) return '.';
  if (!path.startsWith(root)) return path;
  final rest = path.substring(root.length);
  if (!rest.startsWith('/') && !rest.startsWith('\\')) return path;
  final relative = rest.substring(1);
  return relative.isEmpty ? '.' : relative;
}
