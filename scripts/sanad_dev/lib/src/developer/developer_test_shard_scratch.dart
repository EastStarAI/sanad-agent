part of '../../sanad_dev_cli.dart';

/// Runs one external copy command for shard scratch preparation.
typedef TestShardScratchCopyRunner = Future<int> Function(List<String> command);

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
/// of the scratch volume before the first copy. APFS clone copies are used
/// where the platform supports them and a real recursive copy is the bounded
/// fallback; because macOS `cp -c` can silently fall back to a plain copy,
/// copy-on-write is reported only after a sentinel clone proves that blocks are
/// shared. No hard link or symlink to a mutable output is kept.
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

  /// True only when every copied input used the platform clone command and,
  /// on macOS, a sentinel clone proved that the command shares blocks.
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
    await _rejectTestShardScratchSourceAncestors(canonicalSource, inputs);
    final canonicalBase = await _verifyTestShardScratchBase(
      scratchBase,
      canonicalSource: canonicalSource,
    );
    final safeLabel = label.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '-');
    final created = await Directory(canonicalBase).createTemp('$safeLabel-');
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
      if (usedCopyOnWrite && Platform.isMacOS) {
        usedCopyOnWrite = await _probeTestShardScratchClone(
          root: canonicalRoot,
          runner: runner,
        );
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
  if (!lines.contains('${TestShardScratch.ownershipMarkerVersion}') ||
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

/// Bytes of the sentinel used to prove that cloning really shares blocks.
const _cloneProbeBytes = 8 * 1024 * 1024;

/// Proves that the platform clone command shares blocks on [root]'s volume.
///
/// macOS `cp -c` falls back to `copyfile(2)` on a destination it cannot clone,
/// so its zero exit code is not copy-on-write evidence. A sentinel of
/// [_cloneProbeBytes] is written, cloned through the same [runner], and removed
/// again: only a free-space change far below the sentinel size proves that the
/// clone shared its blocks. Returns false when the probe cannot run or measure,
/// when the clone command fails, or when the space was actually allocated.
Future<bool> _probeTestShardScratchClone({
  required String root,
  required TestShardScratchCopyRunner runner,
}) async {
  final sentinel = p.join(root, '.sanad-clone-probe');
  final clone = '$sentinel.clone';
  try {
    final file = File(sentinel);
    await file.create(exclusive: true);
    final sink = file.openWrite();
    final chunk = List<int>.filled(1024 * 1024, 0);
    for (var written = 0; written < _cloneProbeBytes; written += chunk.length) {
      sink.add(chunk);
    }
    await sink.flush();
    await sink.close();
    final before = await defaultTestQueueFreeSpace(root);
    final code = await runner(_testShardScratchCloneCommand(sentinel, clone));
    final after = await defaultTestQueueFreeSpace(root);
    if (code != 0 || before == null || after == null) return false;
    return before - after < _cloneProbeBytes ~/ 4;
  } finally {
    for (final path in [clone, sentinel]) {
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (type == FileSystemEntityType.directory) {
        await Directory(path).delete(recursive: true);
      } else if (type != FileSystemEntityType.notFound) {
        await File(path).delete();
      }
    }
  }
}

/// The platform's clone command, verified by the sentinel probe on macOS
/// because `cp -c` can fall back to a plain copy.
List<String> _testShardScratchCloneCommand(String source, String destination) {
  if (Platform.isMacOS) {
    return ['cp', '-c', '-R', source, destination];
  }
  return ['cp', '-a', '--reflink=always', source, destination];
}

/// Copy commands for one input, from a clone to a real copy.
///
/// The first command is clone-only on Linux (`--reflink=always` fails instead
/// of copying, where `--reflink=auto` would report a plain copy) and is verified
/// by the sentinel probe on macOS. The second command is the bounded real copy.
List<List<String>> _testShardScratchCopyCommands(
  String source,
  String destination,
) {
  return [
    _testShardScratchCloneCommand(source, destination),
    Platform.isMacOS
        ? ['cp', '-R', source, destination]
        : ['cp', '-a', source, destination],
  ];
}

/// Rejects every copied symlink whose real resolution is not contained in
/// [root].
///
/// The target is resolved through the copied tree, so a path that only looks
/// contained after lexical normalization is rejected. A link whose resolution
/// cannot be read fails closed.
Future<void> _rejectEscapingTestShardScratchLinks(String root) async {
  final normalizedRoot = p.normalize(root);
  final directory = Directory(root);
  await for (final entity in directory.list(
    recursive: true,
    followLinks: false,
  )) {
    if (entity is! Link) continue;
    final relative = p.relative(entity.path, from: normalizedRoot);
    final String resolved;
    try {
      resolved = p.normalize(await entity.resolveSymbolicLinks());
    } on FileSystemException {
      throw TestQueueException(
        'Shard scratch symlink cannot be proven contained: $relative',
      );
    }
    if (!p.isWithin(normalizedRoot, resolved)) {
      throw TestQueueException(
        'Shard scratch symlink escapes its root: $relative',
      );
    }
  }
}
