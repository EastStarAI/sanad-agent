part of '../../sanad_dev_cli.dart';

/// Runs one external copy command for shard scratch preparation.
typedef TestShardScratchCopyRunner = Future<int> Function(List<String> command);

/// A disposable, job-owned scratch tree prepared for one test shard.
///
/// Ownership is proven by [ownershipMarkerName] inside [root], so [dispose]
/// can never remove a directory this helper did not create. Inputs are copied
/// with an APFS copy-on-write clone where the platform supports it and fall
/// back to a bounded recursive copy; no hard link or symlink to a mutable
/// output is kept.
class TestShardScratch {
  TestShardScratch._({
    required this.root,
    required this.label,
    required this.setupDuration,
    required this.diskBytes,
    required this.usedCopyOnWrite,
  });

  /// Marker file written into every owned scratch root.
  static const ownershipMarkerName = '.sanad-shard-scratch';
  static int _sequence = 0;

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

  /// True only when every input was copied with the platform clone command.
  final bool usedCopyOnWrite;

  /// Creates an owned scratch root under [scratchBase] and copies every
  /// relative input from [sourceRoot] into it.
  ///
  /// Throws [TestQueueException] for an unsafe input path, an escaping
  /// symlink, or a failed copy; a failed preparation removes its own partial
  /// root and leaves [sourceRoot] untouched.
  static Future<TestShardScratch> prepare({
    required String sourceRoot,
    required String scratchBase,
    required String label,
    required List<String> relativeInputs,
    TestShardScratchCopyRunner? copyRunner,
    DateTime Function()? now,
  }) async {
    if (relativeInputs.isEmpty) {
      throw const TestQueueException(
        'Shard scratch needs at least one input to copy.',
      );
    }
    for (final input in relativeInputs) {
      if (p.isAbsolute(input) ||
          p.normalize(input) != input ||
          input == '..' ||
          input.startsWith('../')) {
        throw TestQueueException('Unsafe shard scratch input: $input');
      }
    }
    final clock = now ?? DateTime.now;
    final started = clock();
    await Directory(scratchBase).create(recursive: true);
    final safeLabel = label.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '-');
    final root = p.join(
      scratchBase,
      '$safeLabel-${started.microsecondsSinceEpoch}-${_sequence++}',
    );
    await Directory(root).create(recursive: false);
    await File(
      p.join(root, ownershipMarkerName),
    ).writeAsString('sanad-shard-scratch v1\nlabel=$label\n');
    final runner = copyRunner ?? _runTestShardScratchCopy;
    try {
      var usedCopyOnWrite = true;
      for (final input in relativeInputs) {
        final source = p.join(sourceRoot, input);
        if (await FileSystemEntity.type(source) ==
            FileSystemEntityType.notFound) {
          throw TestQueueException('Shard scratch input is missing: $input');
        }
        final destination = p.join(root, input);
        await Directory(p.dirname(destination)).create(recursive: true);
        final commands = _testShardScratchCopyCommands(source, destination);
        var copied = false;
        for (var index = 0; index < commands.length; index++) {
          final code = await runner(commands[index]);
          if (code == 0) {
            copied = true;
            if (index != 0) usedCopyOnWrite = false;
            break;
          }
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
        if (!copied) {
          throw TestQueueException('Shard scratch copy failed for: $input');
        }
      }
      await _pruneTestShardScratchExcluded(root);
      await _rejectEscapingTestShardScratchLinks(root);
      final diskBytes = await _testShardScratchLogicalBytes(root);
      return TestShardScratch._(
        root: root,
        label: label,
        setupDuration: clock().difference(started),
        diskBytes: diskBytes,
        usedCopyOnWrite: usedCopyOnWrite,
      );
    } on Object {
      await Directory(root).delete(recursive: true);
      rethrow;
    }
  }

  /// Removes this scratch root only when it still carries the ownership
  /// marker. Returns false for a root that is already gone or not owned.
  Future<bool> dispose() async {
    final marker = File(p.join(root, ownershipMarkerName));
    if (!await marker.exists()) return false;
    await Directory(root).delete(recursive: true);
    return true;
  }
}

Future<int> _runTestShardScratchCopy(List<String> command) async {
  try {
    final result = await Process.run(command.first, command.sublist(1));
    return result.exitCode;
  } on ProcessException {
    return 127;
  }
}

/// Copy commands for one input, from the cheapest clone to a real copy.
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
    ['cp', '-a', '--reflink=auto', source, destination],
    ['cp', '-a', source, destination],
  ];
}

Future<void> _pruneTestShardScratchExcluded(String root) async {
  final directory = Directory(root);
  if (!await directory.exists()) return;
  await for (final entity in directory.list(followLinks: false)) {
    if (TestShardScratch.excludedNames.contains(p.basename(entity.path))) {
      await entity.delete(recursive: true);
      continue;
    }
    if (entity is Directory) {
      await _pruneTestShardScratchExcluded(entity.path);
    }
  }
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

Future<int> _testShardScratchLogicalBytes(String root) async {
  var total = 0;
  final directory = Directory(root);
  if (!await directory.exists()) return total;
  await for (final entity in directory.list(
    recursive: true,
    followLinks: false,
  )) {
    if (entity is File) total += await entity.length();
  }
  return total;
}
