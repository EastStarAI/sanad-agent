import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:test/test.dart';

void main() {
  late Directory source;
  late Directory scratchBase;

  setUp(() async {
    source = await Directory.systemTemp.createTemp('sanad-scratch-src-');
    scratchBase = await Directory.systemTemp.createTemp('sanad-scratch-base-');
  });

  tearDown(() async {
    if (await source.exists()) await source.delete(recursive: true);
    if (await scratchBase.exists()) await scratchBase.delete(recursive: true);
  });

  Future<void> write(String root, String relative, String content) async {
    final file = File(p.join(root, relative));
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
  }

  Future<TestShardScratch> prepare({
    List<String> relativeInputs = const ['client'],
    String? sourceRoot,
    String? base,
    int maxBytes = TestShardScratch.defaultMaxBytes,
    TestShardScratchCopyRunner? copyRunner,
  }) {
    return TestShardScratch.prepare(
      sourceRoot: sourceRoot ?? source.path,
      scratchBase: base ?? scratchBase.path,
      label: 'client shard 1/4',
      relativeInputs: relativeInputs,
      maxBytes: maxBytes,
      copyRunner: copyRunner,
    );
  }

  Future<List<String>> baseEntries() async {
    if (!await Directory(scratchBase.path).exists()) return const [];
    return [
      await for (final entity in Directory(scratchBase.path).list())
        p.basename(entity.path),
    ];
  }

  test('copies inputs into a marked root and records setup cost', () async {
    await write(source.path, 'client/a.txt', 'a');
    await write(source.path, 'shared/b.txt', 'bb');
    final scratch = await prepare(relativeInputs: const ['client', 'shared']);
    expect(
      await File(p.join(scratch.root, 'client', 'a.txt')).readAsString(),
      'a',
    );
    expect(
      await File(p.join(scratch.root, 'shared', 'b.txt')).readAsString(),
      'bb',
    );
    expect(
      await File(
        p.join(scratch.root, TestShardScratch.ownershipMarkerName),
      ).exists(),
      isTrue,
    );
    expect(scratch.diskBytes, greaterThan(0));
    expect(scratch.setupDuration.isNegative, isFalse);
    expect(scratch.usedCopyOnWrite, isTrue);
    expect(await scratch.dispose(), isTrue);
    expect(await Directory(scratch.root).exists(), isFalse);
    expect(await File(p.join(source.path, 'client', 'a.txt')).exists(), isTrue);
  });

  test('two prepared roots are disjoint and independently writable', () async {
    await write(source.path, 'client/a.txt', 'a');
    final first = await prepare();
    final second = await prepare();
    expect(first.root, isNot(second.root));
    await File(
      p.join(first.root, 'client', 'only-first.txt'),
    ).writeAsString('x');
    expect(
      await File(p.join(second.root, 'client', 'only-first.txt')).exists(),
      isFalse,
    );
    expect(
      await File(p.join(source.path, 'client', 'only-first.txt')).exists(),
      isFalse,
    );
    await first.dispose();
    await second.dispose();
  });

  test(
    'generated and runtime directories are excluded from the copy',
    () async {
      await write(source.path, 'client/lib/a.dart', 'a');
      await write(source.path, 'client/build/out.bin', 'b');
      await write(source.path, 'client/.dart_tool/package_config.json', '{}');
      await write(source.path, 'client/.git/HEAD', 'ref');
      await write(source.path, 'client/macos/Flutter/ephemeral/x', 'e');
      final scratch = await prepare();
      expect(
        await File(p.join(scratch.root, 'client', 'lib', 'a.dart')).exists(),
        isTrue,
      );
      for (final excluded in const [
        'build/out.bin',
        '.dart_tool/package_config.json',
        '.git/HEAD',
        'macos/Flutter/ephemeral/x',
      ]) {
        expect(
          await File(p.join(scratch.root, 'client', excluded)).exists(),
          isFalse,
          reason: excluded,
        );
        expect(
          await File(p.join(source.path, 'client', excluded)).exists(),
          isTrue,
          reason: 'source must be untouched: $excluded',
        );
      }
      await scratch.dispose();
    },
  );

  test('dispose never removes a root without the ownership marker', () async {
    await write(source.path, 'client/a.txt', 'a');
    final scratch = await prepare();
    await File(
      p.join(scratch.root, TestShardScratch.ownershipMarkerName),
    ).delete();
    expect(await scratch.dispose(), isFalse);
    expect(await Directory(scratch.root).exists(), isTrue);
  });

  test('dispose refuses a root replaced at its recorded path', () async {
    await write(source.path, 'client/a.txt', 'a');
    final scratch = await prepare();
    final moved = '${scratch.root}.moved';
    await Directory(scratch.root).rename(moved);
    await Link(scratch.root).create(moved);
    expect(await scratch.dispose(), isFalse);
    expect(await Link(scratch.root).exists(), isTrue);
    await Link(scratch.root).delete();
    await Directory(moved).delete(recursive: true);
  });

  test('a failed clone falls back to a real bounded copy', () async {
    await write(source.path, 'client/a.txt', 'original');
    final commands = <List<String>>[];
    final scratch = await prepare(
      copyRunner: (command) async {
        commands.add(command);
        if (commands.length == 1) return 1;
        final result = await Process.run(command.first, command.sublist(1));
        return result.exitCode;
      },
    );
    expect(commands, hasLength(2));
    expect(scratch.usedCopyOnWrite, isFalse);
    final copied = File(p.join(scratch.root, 'client', 'a.txt'));
    expect(await copied.readAsString(), 'original');
    await copied.writeAsString('scratch only');
    expect(
      await File(p.join(source.path, 'client', 'a.txt')).readAsString(),
      'original',
    );
    await scratch.dispose();
  });

  test('a successful clone is reported and runs once per input', () async {
    await write(source.path, 'client/a.txt', 'a');
    final commands = <List<String>>[];
    final scratch = await prepare(
      copyRunner: (command) async {
        commands.add(command);
        return 0;
      },
    );
    expect(
      commands.where(
        (command) =>
            command.any((part) => part == p.join(source.path, 'client')),
      ),
      hasLength(1),
    );
    expect(
      commands.where(
        (command) => command.any((part) => part.contains('.sanad-clone-probe')),
      ),
      hasLength(Platform.isMacOS ? 1 : 0),
    );
    expect(scratch.usedCopyOnWrite, isTrue);
    await scratch.dispose();
  });

  test(
    'a clone command that silently copies is not reported as copy-on-write',
    () async {
      await write(source.path, 'client/a.txt', 'a');
      final scratch = await prepare(
        copyRunner: (command) async {
          final result = await Process.run('cp', [
            '-R',
            command[command.length - 2],
            command.last,
          ]);
          return result.exitCode;
        },
      );
      expect(scratch.usedCopyOnWrite, isFalse);
      expect(
        await File(p.join(scratch.root, 'client', 'a.txt')).readAsString(),
        'a',
      );
      await scratch.dispose();
    },
    testOn: 'mac-os',
  );

  test(
    'an escaping symlink is rejected and the partial root removed',
    () async {
      await write(source.path, 'client/a.txt', 'a');
      final outside = await Directory.systemTemp.createTemp('sanad-outside-');
      addTearDown(() => outside.delete(recursive: true));
      await Link(p.join(source.path, 'client', 'escape')).create(outside.path);
      await expectLater(prepare(), throwsA(isA<TestQueueException>()));
      expect(await baseEntries(), isEmpty);
    },
  );

  test('a named input that crosses a symlink is rejected', () async {
    final outside = await Directory.systemTemp.createTemp('sanad-outside-');
    addTearDown(() => outside.delete(recursive: true));
    await File(p.join(outside.path, 'secret.txt')).writeAsString('secret');
    await Directory(p.join(source.path, 'client')).create();
    await Link(p.join(source.path, 'client', 'imported')).create(outside.path);
    await expectLater(
      prepare(relativeInputs: const ['client/imported/secret.txt']),
      throwsA(isA<TestQueueException>()),
    );
    expect(await baseEntries(), isEmpty);
  });

  test('a copied link is judged by its real resolution, not its lexical '
      'target', () async {
    await write(source.path, 'client/keep.txt', 'k');
    await Directory(p.join(source.path, 'client', 'sub')).create();
    await Link(
      p.join(source.path, 'client', 'sub', 'dir'),
    ).create('..');
    await Link(
      p.join(source.path, 'client', 'escape-link'),
    ).create(p.join('sub', 'dir', '..', '..', 'escape.txt'));
    // Lexically the link stays in client/; through the copied dir link it
    // resolves above the scratch root, so the outside target must exist.
    await File(p.join(scratchBase.path, 'escape.txt')).writeAsString('x');
    await expectLater(prepare(), throwsA(isA<TestQueueException>()));
    await File(p.join(scratchBase.path, 'escape.txt')).delete();
    expect(await baseEntries(), isEmpty);
  });

  test('an excluded child marks its parent partial so it is never cloned '
      'along', () async {
    await write(source.path, 'client/a.txt', 'a');
    await write(source.path, 'client/build/stale.bin', 'stale');
    final scratch = await prepare(maxBytes: 1);
    expect(scratch.diskBytes, 1);
    expect(
      await File(p.join(scratch.root, 'client', 'a.txt')).readAsString(),
      'a',
    );
    expect(
      await File(p.join(scratch.root, 'client', 'build', 'stale.bin')).exists(),
      isFalse,
    );
    await scratch.dispose();
  });

  test('a Git work tree with an unreadable inventory fails closed', () async {
    final repo = await Directory.systemTemp.createTemp('sanad-scratch-git-');
    addTearDown(() async {
      final index = p.join(repo.path, '.git', 'index');
      if (await File(index).exists()) {
        await Process.run('chmod', ['600', index]);
      }
      await repo.delete(recursive: true);
    });
    await Process.run('git', ['init', '-q'], workingDirectory: repo.path);
    await write(repo.path, 'client/lib/tracked.dart', 'tracked');
    await Process.run('git', [
      'add',
      'client/lib/tracked.dart',
    ], workingDirectory: repo.path);
    await Process.run('chmod', ['000', p.join(repo.path, '.git', 'index')]);
    await expectLater(
      prepare(sourceRoot: repo.path),
      throwsA(isA<TestQueueException>()),
    );
    expect(await baseEntries(), isEmpty);
  });

  test('a source with a broken Git marker fails closed instead of walking '
      'it', () async {
    for (final broken in const ['gitfile', 'directory']) {
      final repo = await Directory.systemTemp.createTemp(
        'sanad-scratch-broken-git-',
      );
      addTearDown(() => repo.delete(recursive: true));
      if (broken == 'gitfile') {
        await File(
          p.join(repo.path, '.git'),
        ).writeAsString('gitdir: /nonexistent/gitdir');
      } else {
        await Directory(p.join(repo.path, '.git')).create();
      }
      await write(repo.path, 'client/.env.local', 'secret');
      await expectLater(
        prepare(sourceRoot: repo.path),
        throwsA(isA<TestQueueException>()),
        reason: broken,
      );
      expect(await baseEntries(), isEmpty, reason: broken);
    }
  });

  test('absolute and parent-relative inputs are rejected', () async {
    for (final input in const ['/etc', '../outside', 'client/../..', '.']) {
      await expectLater(
        prepare(relativeInputs: [input]),
        throwsA(isA<TestQueueException>()),
        reason: input,
      );
    }
  });

  test('duplicate and nested inputs are rejected', () async {
    await write(source.path, 'client/lib/a.txt', 'a');
    for (final inputs in const [
      ['client', 'client'],
      ['client', 'client/lib'],
      ['client/lib', 'client'],
    ]) {
      await expectLater(
        prepare(relativeInputs: inputs),
        throwsA(isA<TestQueueException>()),
        reason: inputs.join(','),
      );
    }
  });

  test('a scratch base inside the source checkout is rejected', () async {
    await write(source.path, 'client/a.txt', 'a');
    await expectLater(
      prepare(base: p.join(source.path, 'scratch')),
      throwsA(isA<TestQueueException>()),
    );
  });

  test('a scratch base inside a Git worktree is rejected', () async {
    final repo = await Directory.systemTemp.createTemp('sanad-scratch-repo-');
    addTearDown(() => repo.delete(recursive: true));
    await Directory(p.join(repo.path, '.git')).create();
    await write(source.path, 'client/a.txt', 'a');
    await expectLater(
      prepare(base: p.join(repo.path, 'scratch')),
      throwsA(isA<TestQueueException>()),
    );
  });

  test('a foreign directory with a forged marker survives failure and '
      'disposal', () async {
    final foreign = Directory(p.join(scratchBase.path, 'foreign'));
    await foreign.create();
    final foreignMarker = File(
      p.join(foreign.path, TestShardScratch.ownershipMarkerName),
    );
    await foreignMarker.writeAsString(
      '${TestShardScratch.ownershipMarkerVersion}\nnonce=forged\n',
    );
    await File(p.join(foreign.path, 'keep.txt')).writeAsString('keep');
    await expectLater(
      prepare(relativeInputs: const ['missing']),
      throwsA(isA<TestQueueException>()),
    );
    expect(await File(p.join(foreign.path, 'keep.txt')).exists(), isTrue);
    await write(source.path, 'client/a.txt', 'a');
    final scratch = await prepare();
    expect(await scratch.dispose(), isTrue);
    expect(await File(p.join(foreign.path, 'keep.txt')).exists(), isTrue);
    expect(await foreignMarker.exists(), isTrue);
  });

  test('the byte limit is enforced before any copy', () async {
    await write(source.path, 'client/a.txt', '0123456789');
    await expectLater(prepare(maxBytes: 4), throwsA(isA<TestQueueException>()));
    expect(await baseEntries(), isEmpty);
  });

  test('a Git source copies only its tracked inventory', () async {
    final repo = await Directory.systemTemp.createTemp('sanad-scratch-git-');
    addTearDown(() => repo.delete(recursive: true));
    await Process.run('git', ['init', '-q'], workingDirectory: repo.path);
    await write(repo.path, 'client/lib/tracked.dart', 'tracked');
    await write(repo.path, 'client/.env.local', 'SECRET=1');
    await write(repo.path, 'client/build/stale.bin', 'stale');
    await Process.run('git', [
      'add',
      'client/lib/tracked.dart',
    ], workingDirectory: repo.path);
    final scratch = await prepare(sourceRoot: repo.path);
    expect(
      await File(
        p.join(scratch.root, 'client', 'lib', 'tracked.dart'),
      ).exists(),
      isTrue,
    );
    expect(
      await File(p.join(scratch.root, 'client', '.env.local')).exists(),
      isFalse,
    );
    expect(
      await File(p.join(scratch.root, 'client', 'build', 'stale.bin')).exists(),
      isFalse,
    );
    await scratch.dispose();
  });

  test(
    'an explicitly named file input is copied even when untracked',
    () async {
      final repo = await Directory.systemTemp.createTemp('sanad-scratch-git-');
      addTearDown(() => repo.delete(recursive: true));
      await Process.run('git', ['init', '-q'], workingDirectory: repo.path);
      await write(repo.path, '.fvmrc', '{"flutter":"3.47.0"}');
      final scratch = await prepare(
        sourceRoot: repo.path,
        relativeInputs: const ['.fvmrc'],
      );
      expect(
        await File(p.join(scratch.root, '.fvmrc')).readAsString(),
        contains('3.47.0'),
      );
      await scratch.dispose();
    },
  );
}
