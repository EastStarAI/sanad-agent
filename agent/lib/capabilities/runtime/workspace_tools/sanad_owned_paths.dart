import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/sanad_home/sanad_home_bootstrap.dart';

/// Paths Sanad owns: a workspace's `.sanad` folder and the Sanad state home.
///
/// A workspace file reader and a secret value-file source refuse them even when
/// they resolve inside the workspace or come from outside it, so Sanad's own
/// state never becomes workspace or secret data.
abstract final class SanadOwnedPaths {
  /// Whether [target] lies inside the workspace `.sanad` folder or one of
  /// [protectedRoots] (the Sanad state home by default).
  ///
  /// Both sides are folded, so a case-insensitive volume cannot bypass the
  /// rule by case alone.
  static Future<bool> isProtected({
    required String workspaceRoot,
    required String target,
    Iterable<String>? protectedRoots,
  }) async {
    final foldedTarget = target.toLowerCase();
    if (workspaceRoot.trim().isNotEmpty &&
        _isWithin(
          p.join(workspaceRoot, '.sanad').toLowerCase(),
          foldedTarget,
        )) {
      return true;
    }
    for (final root in protectedRoots ?? <String>[getSanadStateHome()]) {
      final trimmed = root.trim();
      if (trimmed.isEmpty) continue;
      final canonical = await _canonicalRoot(trimmed);
      if (_isWithin(canonical.toLowerCase(), foldedTarget) &&
          !_allowsManagedFile(canonical, workspaceRoot, target)) {
        return true;
      }
    }
    return false;
  }

  /// A workspace managed under the state home stays reachable except for its
  /// own `.sanad` folder. Creation uses the identity Home, so no case fold.
  static bool _allowsManagedFile(String protected, String root, String target) {
    try {
      if (protected != SanadHomeBootstrap.state().canonicalRoot()) return false;
      final managed = SanadHomeBootstrap.identity().child(
        SanadHomeBootstrap.managedWorkspacesDirectoryName,
      );
      if (p.dirname(managed) != protected) return false;
      final prefix = '$managed${p.separator}';
      return root.startsWith(prefix) &&
          target.startsWith('$root${p.separator}') &&
          !p
              .split(target.substring(prefix.length).toLowerCase())
              .contains('.sanad');
    } catch (_) {
      return false;
    }
  }

  static Future<String> _canonicalRoot(String path) async {
    try {
      return await Directory(path).resolveSymbolicLinks();
    } on FileSystemException {
      return p.normalize(p.absolute(path));
    }
  }

  static bool _isWithin(String root, String target) =>
      p.equals(root, target) || p.isWithin(root, target);
}
