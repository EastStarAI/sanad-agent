part of '../../sanad_dev_cli.dart';

/// Runs one external copy command for shard scratch preparation.
typedef TestShardScratchCopyRunner = Future<int> Function(List<String> command);

/// One scanned source entry of a shard scratch input.
///
/// The scan builds the candidate inventory before anything is written:
/// [includedCount] counts the files selected for the copy, [onDiskCount]
/// counts every file and link actually present below the entry. A directory
/// may be copied as one subtree only when the two counts match and every child
/// is fully included, so an excluded or unselected entry is never copied and
/// then pruned.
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
  bool fullyIncluded = false;
}

/// A disposable, job-owned scratch tree prepared for one test shard.
///
/// Ownership is established before any mutation: the root is allocated with an
/// exclusive private `mkdtemp` directory under a canonicalized scratch base
/// that is verified to be outside the source checkout and every Git worktree.
/// The marker records a random nonce, and [dispose] removes the root only when
/// that nonce and the recorded canonical path still match, so a pre-existing or
/// substituted directory is never adopted or deleted.
///
/// Inputs are copied from an explicit candidate inventory. When the source is
/// a Git work tree the inventory is its tracked file set, so untracked runtime
/// state, secrets and stale builds are filtered before any write; otherwise the
/// inventory is a walk that skips [excludedNames]. The logical byte total is
/// checked against [defaultMaxBytes] (or the caller's limit) and the free space
/// of the scratch volume before the first copy. APFS clone copies are used where
/// the platform supports them and a real recursive copy is the bounded
/// fallback; no hard link or symlink to a mutable output is kept.
class TestShardScratch {
  TestShardScratch._({
    required this.root,
    required this.label,
    required this.setupDuration,
    required this.diskBytes,
    required this.usedCopyOnWrite,
    required String nonce,
    required String canonicalRoot,
  }) : _nonce = nonce,
       _canonicalRoot = canonicalRoot;

  /// Marker file written into every owned scratch root.
  static const ownershipMarkerName = '.sanad-shard-scratch';
  static const ownershipMarkerVersion = 'sanad-shard-scratch v2';

  /// Upper bound for the logical bytes one shard scratch may copy.
  static const defaultMaxBytes = 4 * 1024 * 1024 * 1024;

  /// Generated or runtime state that is never part of the tested inputs.
  static const excludedNames = {
    '.git',
    '.dart_tool',
    '.fvm',
    'build',
    'ephemeral',
    '.DS_Store',
  };

  final String root;
  final String label;
  final Duration setupDuration;

  /// Logical bytes of the copied inputs. Copy-on-write clones share disk
  /// blocks, so this is an upper bound of the space the scratch can own.
  final int diskBytes;

  /// True only when every copied input used the platform clone command.
  final bool usedCopyOnWrite;

  final String _nonce;
  final String _canonicalRoot;

  /// Creates an owned scratch root under [scratchBase] and copies the
  /// candidate inventory of every relative input from [sourceRoot] into it.
  ///
  /// Throws [TestQueueException] for an unsafe or overlapping input path, a
  /// scratch base inside the source or a Git worktree, an escaping symlink, an
  /// inventory over [maxBytes] or over the free space of the scratch volume,
  /// or a failed copy. A failed preparation removes only its own root.
  static Future<TestShardScratch> prepare({
    required String sourceRoot,
    required String scratchBase,
    required String label,
    required List<String> relativeInputs,
    int maxBytes = defaultMaxBytes,
    TestShardScratchCopyRunner? copyRunner,
    DateTime Function()? now,
  }) async {
    if (relativeInputs.isEmpty) {
      throw const TestQueueException(
        'Shard scratch needs at least one input to copy.',
      );
    }
    final inputs = _normalizeTestShardScratchInputs(relativeInputs);
    final clock = now ?? DateTime.now;
    final started = clock();
    final canonicalSource = await _canonicalTestQueuePath(sourceRoot);
    final canonicalBase = await _verifyTestShardScratchBase(
      scratchBase,
      canonicalSource: canonicalSource,
    );
    final safeLabel = label.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '-');
    final created = await Directory(
      canonicalBase,
    ).createTemp('$safeLabel-');
    final canonicalRoot = await created.resolveSymbolicLinks();
    final nonce = _newTestShardScratchNonce();
    final runner = copyRunner ?? _runTestShardScratchCopy;
    try {
      final marker = File(p.join(canonicalRoot, ownershipMarkerName));
      await marker.create(exclusive: true);
      await marker.writeAsString(
        '$ownershipMarkerVersion\nnonce=$nonce\nlabel=$label\n',
      );
      final nodes = <_TestShardScratchNode>[];
      final inventoryFiles = await _testShardScratchTrackedInventory(
        canonicalSource,
        inputs,
      );
      for (final input in inputs) {
        nodes.add(
          await _scanTestShardScratchInput(
            sourceRoot: canonicalSource,
            relative: input,
            inventoryFiles: inventoryFiles,
          ),
        );
      }
      final logicalBytes = nodes.fold<int>(
        0,
        (total, node) => total + _testShardScratchIncludedBytes(node),
      );
      if (logicalBytes > maxBytes) {
        throw TestQueueException(
          'Shard scratch inputs exceed the byte limit: '
          '$logicalBytes > $maxBytes bytes.',
        );
      }
      final available = await defaultTestQueueFreeSpace(canonicalBase);
      if (available == null) {
        throw const TestQueueException(
          'Cannot read free disk space for the shard scratch base.',
        );
      }
      if (available < logicalBytes) {
        throw TestQueueException(
          'Insufficient free disk for shard scratch: '
          '$available < $logicalBytes bytes.',
        );
      }
      var usedCopyOnWrite = true;
      for (final node in nodes) {
        usedCopyOnWrite =
            await _copyTestShardScratchNode(
              root: canonicalRoot,
              sourceRoot: canonicalSource,
              node: node,
              runner: runner,
            ) &&
            usedCopyOnWrite;
      }
      await _rejectEscapingTestShardScratchLinks(canonicalRoot);
      return TestShardScratch._(
        root: canonicalRoot,
        label: label,
        setupDuration: clock().difference(started),
        diskBytes: logicalBytes,
        usedCopyOnWrite: usedCopyOnWrite,
        nonce: nonce,
        canonicalRoot: canonicalRoot,
      );
    } on Object {
      await _removeTestShardScratchRoot(
        root: canonicalRoot,
        nonce: nonce,
        canonicalRoot: canonicalRoot,
      );
      rethrow;
    }
  }

  /// Removes this scratch root only when it still carries this instance's
  /// ownership nonce at the recorded canonical path. Returns false for a root
  /// that is already gone, replaced, or not owned.
  Future<bool> dispose() {
    return _removeTestShardScratchRoot(
      root: root,
      nonce: _nonce,
      canonicalRoot: _canonicalRoot,
    );
  }
}

/// Rejects absolute, non-normalized, parent-traversing, duplicate and nested
/// inputs; a nested input could write through a symlink copied by its parent
/// before the post-copy link check.
List<String> _normalizeTestShardScratchInputs(List<String> relativeInputs) {
  final normalized = <String>[];
  for (final input in relativeInputs) {
    final candidate = p.normalize(input);
    if (p.isAbsolute(input) ||
        candidate != input ||
        candidate == '.' ||
        candidate == '..' ||
        candidate.startsWith('../')) {
      throw TestQueueException('Unsafe shard scratch input: $input');
    }
    normalized.add(candidate);
  }
  normalized.sort();
  for (var index = 1; index < normalized.length; index++) {
    final previous = normalized[index - 1];
    final current = normalized[index];
    if (p.equals(previous, current) || p.isWithin(previous, current)) {
      throw TestQueueException(
        'Overlapping shard scratch inputs: $previous and $current',
      );
    }
  }
  return normalized;
}

/// Ensures [scratchBase] exists and is outside [canonicalSource] and every
/// Git worktree, then returns its canonical path.
Future<String> _verifyTestShardScratchBase(
  String scratchBase, {
  required String canonicalSource,
}) async {
  final canonicalBase = await _canonicalTestQueuePath(scratchBase);
  if (p.equals(canonicalBase, canonicalSource) ||
      p.isWithin(canonicalSource, canonicalBase)) {
    throw TestQueueException(
      'Shard scratch base must be outside the source checkout: $scratchBase',
    );
  }
  final worktree = await _testShardScratchWorktreeRoot(canonicalBase);
  if (worktree != null) {
    throw TestQueueException(
      'Shard scratch base must be outside every Git worktree '
      '(found $worktree): $scratchBase',
    );
  }
  await Directory(canonicalBase).create(recursive: true);
  return canonicalBase;
}

/// Returns the closest ancestor of [path] that is a Git worktree root.
Future<String?> _testShardScratchWorktreeRoot(String path) async {
  var current = p.normalize(p.absolute(path));
  while (true) {
    final type = await FileSystemEntity.type(
      p.join(current, '.git'),
      followLinks: false,
    );
    if (type != FileSystemEntityType.notFound) return current;
    final parent = p.dirname(current);
    if (parent == current) return null;
    current = parent;
  }
}

String _newTestShardScratchNonce() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  final hex = bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
  return '$hex-$pid';
}

/// The tracked file set below [inputs] when [sourceRoot] is a Git work tree,
/// or null when Git cannot answer and the walk inventory applies.
Future<Set<String>?> _testShardScratchTrackedInventory(
  String sourceRoot,
  List<String> inputs,
) async {
  try {
    final inside = await Process.run(
      'git',
      ['rev-parse', '--is-inside-work-tree'],
      workingDirectory: sourceRoot,
    );
    if (inside.exitCode != 0 ||
        inside.stdout.toString().trim() != 'true') {
      return null;
    }
    final listed = await Process.run(
      'git',
      ['ls-files', '-z', '--', ...inputs],
      workingDirectory: sourceRoot,
      stdoutEncoding: null,
    );
    if (listed.exitCode != 0) return null;
    final output = listed.stdout;
    if (output is! List<int>) return null;
    return {
      for (final path in const Utf8Codec()
          .decode(output)
          .split('\u0000'))
        if (path.isNotEmpty) path,
    };
  } on Object {
    return null;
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
    final node = _TestShardScratchNode(
      relative: relative,
      type: type,
      size: 0,
    );
    await for (final child in Directory(path).list(followLinks: false)) {
      final name = p.basename(child.path);
      if (TestShardScratch.excludedNames.contains(name)) continue;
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
      namedFile ||
      inventoryFiles == null ||
      inventoryFiles.contains(relative);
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

/// Copies only the included inventory of [node]; returns false when any copy
/// fell back to a real recursive copy.
Future<bool> _copyTestShardScratchNode({
  required String root,
  required String sourceRoot,
  required _TestShardScratchNode node,
  required TestShardScratchCopyRunner runner,
}) async {
  if (node.type == FileSystemEntityType.directory) {
    if (!node.included) return true;
    if (node.fullyIncluded) {
      return _copyTestShardScratchEntity(
        root: root,
        sourceRoot: sourceRoot,
        relative: node.relative,
        runner: runner,
      );
    }
    await _assertTestShardScratchDestination(root, node.relative);
    await Directory(p.join(root, node.relative)).create();
    var usedCopyOnWrite = true;
    for (final child in node.children) {
      usedCopyOnWrite =
          await _copyTestShardScratchNode(
            root: root,
            sourceRoot: sourceRoot,
            node: child,
            runner: runner,
          ) &&
          usedCopyOnWrite;
    }
    return usedCopyOnWrite;
  }
  if (!node.included) return true;
  return _copyTestShardScratchEntity(
    root: root,
    sourceRoot: sourceRoot,
    relative: node.relative,
    runner: runner,
  );
}

Future<bool> _copyTestShardScratchEntity({
  required String root,
  required String sourceRoot,
  required String relative,
  required TestShardScratchCopyRunner runner,
}) async {
  await _assertTestShardScratchDestination(root, relative);
  final destination = p.join(root, relative);
  await Directory(p.dirname(destination)).create(recursive: true);
  final source = p.join(sourceRoot, relative);
  final commands = _testShardScratchCopyCommands(source, destination);
  for (var index = 0; index < commands.length; index++) {
    final code = await runner(commands[index]);
    if (code == 0) return index == 0;
    final partial = await FileSystemEntity.type(
      destination,
      followLinks: false,
    );
    if (partial == FileSystemEntityType.directory) {
      await Directory(destination).delete(recursive: true);
    } else if (partial == FileSystemEntityType.link) {
      await Link(destination).delete();
    } else if (partial != FileSystemEntityType.notFound) {
      await File(destination).delete();
    }
  }
  throw TestQueueException('Shard scratch copy failed for: $relative');
}

/// Fails when any ancestor of the destination below [root] is not a real
/// directory, so a copied symlink can never route a later write outside.
Future<void> _assertTestShardScratchDestination(
  String root,
  String relative,
) async {
  final normalizedRoot = p.normalize(root);
  final target = p.normalize(p.join(normalizedRoot, relative));
  if (!p.isWithin(normalizedRoot, target)) {
    throw TestQueueException('Shard scratch destination escapes: $relative');
  }
  var current = normalizedRoot;
  final components = p.split(relative);
  for (var index = 0; index < components.length - 1; index++) {
    current = p.join(current, components[index]);
    final type = await FileSystemEntity.type(current, followLinks: false);
    if (type == FileSystemEntityType.notFound) return;
    if (type != FileSystemEntityType.directory) {
      throw TestQueueException(
        'Shard scratch destination crosses a non-directory: $relative',
      );
    }
  }
}

Future<bool> _removeTestShardScratchRoot({
  required String root,
  required String nonce,
  required String canonicalRoot,
}) async {
  final marker = File(p.join(root, TestShardScratch.ownershipMarkerName));
  final String content;
  try {
    if (!await marker.exists()) return false;
    content = await marker.readAsString();
  } on FileSystemException {
    return false;
  }
  final lines = content.split('\n');
  if (!lines.contains(
        '${TestShardScratch.ownershipMarkerVersion}',
      ) ||
      !lines.contains('nonce=$nonce')) {
    return false;
  }
  final String actual;
  try {
    actual = await Directory(root).resolveSymbolicLinks();
  } on FileSystemException {
    return false;
  }
  if (p.normalize(actual) != p.normalize(canonicalRoot)) return false;
  await Directory(canonicalRoot).delete(recursive: true);
  return true;
}

Future<int> _runTestShardScratchCopy(List<String> command) async {
  try {
    final result = await Process.run(command.first, command.sublist(1));
    return result.exitCode;
  } on ProcessException {
    return 127;
  }
}

/// Copy commands for one input, from a strict clone to a real copy.
///
/// The first command is clone-only: macOS `cp -c` and Linux
/// `--reflink=always` fail instead of silently copying, so a success there is
/// real copy-on-write evidence (`--reflink=auto` would report a plain copy).
List<List<String>> _testShardScratchCopyCommands(
  String source,
  String destination,
) {
  if (Platform.isMacOS) {
    return [
      ['cp', '-c', '-R', source, destination],
      ['cp', '-R', source, destination],
    ];
  }
  return [
    ['cp', '-a', '--reflink=always', source, destination],
    ['cp', '-a', source, destination],
  ];
}

Future<void> _rejectEscapingTestShardScratchLinks(String root) async {
  final normalizedRoot = p.normalize(root);
  final directory = Directory(root);
  await for (final entity in directory.list(
    recursive: true,
    followLinks: false,
  )) {
    if (entity is! Link) continue;
    final target = await entity.target();
    final resolved = p.normalize(
      p.isAbsolute(target)
          ? target
          : p.join(p.dirname(entity.path), target),
    );
    if (!p.isWithin(normalizedRoot, resolved)) {
      throw TestQueueException(
        'Shard scratch symlink escapes its root: ${p.relative(entity.path, from: normalizedRoot)}',
      );
    }
  }
}
