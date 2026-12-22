part of '../../sanad_dev_cli.dart';

/// One scanned source entry of a shard scratch input.
///
/// The scan builds the candidate inventory before anything is written:
/// [includedCount] counts the files selected for the copy, [onDiskCount]
/// counts every file and link actually present below the entry, and [omitted]
/// records an excluded entry that stays on disk but is never copied. A
/// directory may be copied as one subtree only when the two counts match, no
/// entry was omitted, and every child is fully included, so an excluded or
/// unselected entry is never copied and then pruned.
class _TestShardScratchNode {
  _TestShardScratchNode({
    required this.relative,
    required this.type,
    required this.size,
  });

  final String relative;
  final FileSystemEntityType type;
  final int size;
  final List<_TestShardScratchNode> children = [];
  int onDiskCount = 0;
  int includedCount = 0;
  bool included = false;
  bool omitted = false;
  bool fullyIncluded = false;
}
/// The tracked file set below [inputs] when [sourceRoot] is a Git work tree,
/// or null when the source is not a work tree and the walk inventory applies.
///
/// A work tree whose inventory cannot be read fails closed: falling back to
/// the walk would copy untracked runtime state and secrets that the Git
/// inventory exists to filter out. A source with a worktree marker counts as
/// a work tree even when Git cannot confirm it.
Future<Set<String>?> _testShardScratchTrackedInventory(
  String sourceRoot,
  List<String> inputs,
) async {
  final ProcessResult inside;
  try {
    inside = await Process.run('git', [
      'rev-parse',
      '--is-inside-work-tree',
    ], workingDirectory: sourceRoot);
  } on ProcessException {
    if (await _testShardScratchWorktreeRoot(sourceRoot) != null) {
      throw const TestQueueException(
        'Cannot read the Git inventory of a shard scratch source: git is '
        'unavailable.',
      );
    }
    return null;
  }
  if (inside.exitCode != 0 || inside.stdout.toString().trim() != 'true') {
    // A source carrying a worktree marker is a known work tree even when Git
    // cannot confirm it (a stale gitfile or a corrupt .git exits nonzero):
    // walking it would copy the untracked runtime state and secrets that the
    // Git inventory exists to filter.
    final worktree = await _testShardScratchWorktreeRoot(sourceRoot);
    if (worktree != null) {
      throw TestQueueException(
        'Cannot read the Git inventory of a shard scratch source: Git did '
        'not confirm the work tree at $worktree.',
      );
    }
    return null;
  }
  final listed = await Process.run(
    'git',
    ['ls-files', '-z', '--', ...inputs],
    workingDirectory: sourceRoot,
    stdoutEncoding: null,
  );
  if (listed.exitCode != 0) {
    throw TestQueueException(
      'Cannot list the Git inventory for shard scratch: '
              '${listed.stderr}'
          .trim(),
    );
  }
  final output = listed.stdout;
  if (output is! List<int>) {
    throw const TestQueueException(
      'Cannot decode the Git inventory for shard scratch.',
    );
  }
  final String decoded;
  try {
    decoded = const Utf8Codec().decode(output);
  } on FormatException {
    throw const TestQueueException(
      'Cannot decode the Git inventory for shard scratch.',
    );
  }
  return {
    for (final path in decoded.split('\u0000'))
      if (path.isNotEmpty) path,
  };
}

/// Rejects a named input whose ancestors below [sourceRoot] are not real
/// directories.
///
/// An intermediate symlink would make the scan read out-of-source files as if
/// they were ordinary scratch inputs, so the final-component type check alone
/// cannot establish containment.
Future<void> _rejectTestShardScratchSourceAncestors(
  String sourceRoot,
  List<String> inputs,
) async {
  for (final input in inputs) {
    final components = p.split(input);
    var current = sourceRoot;
    for (var index = 0; index < components.length - 1; index++) {
      current = p.join(current, components[index]);
      final type = await FileSystemEntity.type(current, followLinks: false);
      if (type == FileSystemEntityType.notFound) break;
      if (type == FileSystemEntityType.link) {
        throw TestQueueException(
          'Shard scratch input crosses a symlink: $input',
        );
      }
      if (type != FileSystemEntityType.directory) {
        throw TestQueueException(
          'Shard scratch input crosses a non-directory: $input',
        );
      }
    }
  }
}

/// Scans one input into the pre-copy inventory.
Future<_TestShardScratchNode> _scanTestShardScratchInput({
  required String sourceRoot,
  required String relative,
  required Set<String>? inventoryFiles,
  bool namedFile = true,
}) async {
  final path = p.join(sourceRoot, relative);
  final type = await FileSystemEntity.type(path, followLinks: false);
  if (type == FileSystemEntityType.notFound) {
    throw TestQueueException('Shard scratch input is missing: $relative');
  }
  if (type == FileSystemEntityType.directory) {
    final node = _TestShardScratchNode(relative: relative, type: type, size: 0);
    await for (final child in Directory(path).list(followLinks: false)) {
      final name = p.basename(child.path);
      if (TestShardScratch.excludedNames.contains(name)) {
        // The entry stays on disk but is never copied: a whole-subtree clone
        // of the parent would carry it along and bypass both the inventory and
        // the byte limit, so the parent is copied child by child instead.
        node.omitted = true;
        continue;
      }
      node.children.add(
        await _scanTestShardScratchInput(
          sourceRoot: sourceRoot,
          relative: p.relative(child.path, from: sourceRoot),
          inventoryFiles: inventoryFiles,
          namedFile: false,
        ),
      );
    }
    for (final child in node.children) {
      node.onDiskCount += child.onDiskCount;
      node.includedCount += child.includedCount;
    }
    node.included = node.includedCount > 0;
    node.fullyIncluded =
        node.included &&
        !node.omitted &&
        node.includedCount == node.onDiskCount &&
        node.children.every((child) => child.fullyIncluded);
    return node;
  }
  final size = type == FileSystemEntityType.file
      ? await File(path).length()
      : relative.length;
  final node = _TestShardScratchNode(
    relative: relative,
    type: type,
    size: size,
  );
  node.onDiskCount = 1;
  node.included =
      namedFile || inventoryFiles == null || inventoryFiles.contains(relative);
  node.includedCount = node.included ? 1 : 0;
  node.fullyIncluded = node.included;
  return node;
}

int _testShardScratchIncludedBytes(_TestShardScratchNode node) {
  if (node.type != FileSystemEntityType.directory) {
    return node.included ? node.size : 0;
  }
  return node.children.fold<int>(
    0,
    (total, child) => total + _testShardScratchIncludedBytes(child),
  );
}
