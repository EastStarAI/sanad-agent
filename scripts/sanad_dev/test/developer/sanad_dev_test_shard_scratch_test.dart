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
    TestShardScratchCopyRunner? copyRunner,
  }) {
    return TestShardScratch.prepare(
      sourceRoot: source.path,
      scratchBase: scratchBase.path,
      label: 'client shard 1/4',
      relativeInputs: relativeInputs,
      copyRunner: copyRunner,
    );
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
    await File(p.join(first.root, 'client', 'only-first.txt')).writeAsString(
      'x',
    );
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

  test('generated and runtime directories are excluded from the copy', () async {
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
  });

  test('dispose never removes a root without the ownership marker', () async {
    await write(source.path, 'client/a.txt', 'a');
    final scratch = await prepare();
    await File(
      p.join(scratch.root, TestShardScratch.ownershipMarkerName),
    ).delete();
    expect(await scratch.dispose(), isFalse);
    expect(await Directory(scratch.root).exists(), isTrue);
  });

  test('a failed clone falls back to a bounded copy', () async {
    await write(source.path, 'client/a.txt', 'a');
    final commands = <List<String>>[];
    final scratch = await prepare(
      copyRunner: (command) async {
        commands.add(command);
        return commands.length == 1 ? 1 : 0;
      },
    );
    expect(commands, hasLength(2));
    expect(scratch.usedCopyOnWrite, isFalse);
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
    expect(commands, hasLength(1));
    expect(scratch.usedCopyOnWrite, isTrue);
    await scratch.dispose();
  });

  test('an escaping symlink is rejected and the partial root removed', () async {
    await write(source.path, 'client/a.txt', 'a');
    final outside = await Directory.systemTemp.createTemp('sanad-outside-');
    addTearDown(() => outside.delete(recursive: true));
    await Link(p.join(source.path, 'client', 'escape')).create(outside.path);
    await expectLater(prepare(), throwsA(isA<TestQueueException>()));
    final roots = await scratchBase.list().toList();
    expect(roots, isEmpty);
  });

  test('absolute and parent-relative inputs are rejected', () async {
    for (final input in const ['/etc', '../outside', 'client/../..']) {
      await expectLater(
        prepare(relativeInputs: [input]),
        throwsA(isA<TestQueueException>()),
        reason: input,
      );
    }
  });
}
