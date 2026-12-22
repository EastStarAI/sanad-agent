part of '../../sanad_dev_cli.dart';

/// Outcome of inspecting `<worktree>/graphify-out` without following links.
class TestQueueGraphOutputTree {
  const TestQueueGraphOutputTree({
    this.hasGraph = false,
    this.refusal,
    this.markerOutside = false,
  });

  final bool hasGraph;
  final String? refusal;
  final bool markerOutside;

  bool get safe => refusal == null && !markerOutside;
}

/// Validates the complete output tree, under the rebuild lock, before invoking
/// Graphify. Any symlink, non-regular entry, redirected marker, missing
/// manifest, or partial bootstrap destination refuses the refresh.
Future<TestQueueGraphOutputTree> inspectTestQueueGraphOutputTree(
  String worktree,
) async {
  final graphDir = p.join(worktree, 'graphify-out');
  final dirType = FileSystemEntity.typeSync(graphDir, followLinks: false);
  if (dirType == FileSystemEntityType.notFound) {
    return const TestQueueGraphOutputTree();
  }
  if (dirType == FileSystemEntityType.link) {
    return const TestQueueGraphOutputTree(
      refusal: 'graphify-out is a symbolic link',
    );
  }
  if (dirType != FileSystemEntityType.directory) {
    return const TestQueueGraphOutputTree(
      refusal: 'graphify-out is not a real directory',
    );
  }
  final worktreeReal = await Directory(worktree).resolveSymbolicLinks();
  final stack = <String>[graphDir];
  var hasGraph = false;
  var hasManifest = false;
  while (stack.isNotEmpty) {
    final current = stack.removeLast();
    final List<FileSystemEntity> entries;
    try {
      entries = await Directory(current).list(followLinks: false).toList();
    } on FileSystemException catch (error) {
      return TestQueueGraphOutputTree(
        refusal: 'graphify-out cannot be listed: ${error.osError?.message}',
      );
    }
    if (entries.isEmpty && current == graphDir) continue;
    for (final entity in entries) {
      final type = FileSystemEntity.typeSync(entity.path, followLinks: false);
      if (type == FileSystemEntityType.link) {
        final rel = p.relative(entity.path, from: graphDir);
        return TestQueueGraphOutputTree(
          refusal: 'graphify-out/$rel is a symbolic link',
        );
      }
      if (type == FileSystemEntityType.directory) {
        stack.add(entity.path);
        continue;
      }
      if (type != FileSystemEntityType.file) {
        final rel = p.relative(entity.path, from: graphDir);
        return TestQueueGraphOutputTree(
          refusal: 'graphify-out/$rel is not a regular file or directory',
        );
      }
      final top = p.dirname(p.normalize(entity.path)) == p.normalize(graphDir);
      if (top) {
        final name = p.basename(entity.path);
        if (name == 'graph.json') hasGraph = true;
        if (name == 'manifest.json') hasManifest = true;
        if (name == '.graphify_root') {
          final outside = await _graphRootMarkerOutside(
            File(entity.path),
            worktreeReal,
          );
          if (outside) {
            return const TestQueueGraphOutputTree(markerOutside: true);
          }
        }
        if (name == 'graph.json' || name == 'manifest.json') {
          final resolved = await File(entity.path).resolveSymbolicLinks();
          if (!p.isWithin(worktreeReal, resolved)) {
            return const TestQueueGraphOutputTree(
              refusal: 'graphify-out metadata resolves outside the checkout',
            );
          }
        }
      }
    }
  }
  if (hasGraph && !hasManifest) {
    return const TestQueueGraphOutputTree(
      hasGraph: true,
      refusal: 'graphify-out has graph.json but no manifest.json',
    );
  }
  if (!hasGraph) {
    final existing = await Directory(
      graphDir,
    ).list(followLinks: false).toList();
    if (existing.isNotEmpty) {
      return const TestQueueGraphOutputTree(
        refusal:
            'partial bootstrap destination: graphify-out exists without '
            'graph.json',
      );
    }
  }
  return TestQueueGraphOutputTree(hasGraph: hasGraph);
}

/// True when an existing `.graphify_root` marker points outside [worktreeReal].
Future<bool> _graphRootMarkerOutside(File marker, String worktreeReal) async {
  String text;
  try {
    text = (await marker.readAsString()).trim();
  } on FileSystemException {
    return true;
  }
  if (text.isEmpty) return false;
  final target = p.isAbsolute(text)
      ? p.normalize(text)
      : p.normalize(p.join(worktreeReal, text));
  return !(target == worktreeReal || p.isWithin(worktreeReal, target));
}
