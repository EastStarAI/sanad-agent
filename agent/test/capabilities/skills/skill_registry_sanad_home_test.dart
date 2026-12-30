import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'package:sanad_agent/capabilities/skills/skill_registry.dart';

import '../../support/io_file_operation_counter.dart';

void main() {
  test('SANAD_HOME skills are user skills even when HOME differs', () async {
    final root = Directory.systemTemp.createTempSync('skill-registry-home-');
    final otherHome = Directory.systemTemp.createTempSync(
      'skill-registry-user-',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } catch (_) {}
      try {
        if (otherHome.existsSync()) otherHome.deleteSync(recursive: true);
      } catch (_) {}
    });
    final skill = Directory(p.join(root.path, 'skills', 'product-skill'))
      ..createSync(recursive: true);
    File(p.join(skill.path, 'SKILL.md')).writeAsStringSync(
      '---\nname: product-skill\ndescription: Product skill.\n---\n# Product\n',
    );

    final definition = await SkillRegistry(
      environment: {'SANAD_HOME': root.path, 'HOME': otherHome.path},
    ).resolve(skill: 'product-skill');

    expect(definition, isNotNull);
    expect(
      p.normalize(definition!.sourcePath),
      contains(p.normalize(p.join(root.path, 'skills', 'product-skill'))),
    );
    expect(definition.origin.rootKind.name, 'sanadSkills');
  });

  test('canonical identity folds aliases and rejects non-names', () {
    for (final alias in [
      'graphify',
      'graphify/',
      'graphify/.',
      './graphify',
      '/graphify',
      r'$graphify',
      'Graphify',
      r'graphify\',
      'graphify//',
    ]) {
      expect(
        SkillRegistry.canonicalSkillName(alias),
        'graphify',
        reason: alias,
      );
    }
    for (final none in ['', '   ', '.', '..', '../graphify', '/', r'$']) {
      expect(SkillRegistry.canonicalSkillName(none), isEmpty, reason: none);
    }
  });

  test('a disabled skill cannot be reached through an alias', () async {
    final root = Directory.systemTemp.createTempSync('skill-registry-alias-');
    addTearDown(() {
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } catch (_) {}
    });
    final skill = Directory(p.join(root.path, 'skills', 'product-skill'))
      ..createSync(recursive: true);
    File(p.join(skill.path, 'SKILL.md')).writeAsStringSync(
      '---\nname: product-skill\ndescription: Product skill.\n---\n# Product\n',
    );
    final registry = SkillRegistry(
      environment: {'SANAD_HOME': root.path, 'HOME': root.path},
    );

    expect(await registry.resolve(skill: 'product-skill'), isNotNull);
    // The switch is stored under one spelling; every alias of the skill obeys
    // it instead of resolving to the same skill by another name.
    for (final alias in ['Product-Skill', 'product-skill/', './product-skill']) {
      expect(
        await registry.resolve(
          skill: alias,
          disabledSkills: {'product-skill/'},
        ),
        isNull,
        reason: alias,
      );
    }
    final inventory = await registry.list(
      disabledSkills: {'/Product-Skill/.'},
    );
    expect(inventory.skills.single.available, isFalse);
  });

  test(
    'unchanged skills are not re-read and changed, added, removed are seen',
    () async {
      final root = Directory.systemTemp.createTempSync('skill-registry-cache-');
      addTearDown(() {
        try {
          if (root.existsSync()) root.deleteSync(recursive: true);
        } catch (_) {}
      });
      final alphaDir = Directory(p.join(root.path, 'skills', 'alpha'))
        ..createSync(recursive: true);
      final alphaFile = File(p.join(alphaDir.path, 'SKILL.md'))
        ..writeAsStringSync(
          '---\nname: alpha\ndescription: First description.\n---\n# Alpha\n',
        );
      final registry = SkillRegistry(
        environment: {'SANAD_HOME': root.path, 'HOME': root.path},
      );
      final counts = IoOperationCounts();

      final first = await countIoOperations(
        counts,
        () => registry.list(workspacePath: root.path),
      );
      expect(first.skills.map((skill) => skill.name), ['alpha']);
      expect(counts.reads, greaterThan(0));
      expect(
        counts.listedPaths.length,
        equals(counts.listedPaths.toSet().length),
        reason: 'one directory listing per directory per turn',
      );

      counts.reset();
      final second = await countIoOperations(
        counts,
        () => registry.list(workspacePath: root.path),
      );
      expect(counts.reads, 0);
      expect(second.skills.map((skill) => skill.name), ['alpha']);

      // Same size, changed modification time: the changed description is seen.
      final previousModified = alphaFile.lastModifiedSync();
      alphaFile.writeAsStringSync(
        '---\nname: alpha\ndescription: Second description\n---\n# Alpha\n',
      );
      alphaFile.setLastModifiedSync(
        previousModified.add(const Duration(seconds: 5)),
      );
      counts.reset();
      final changed = await countIoOperations(
        counts,
        () => registry.list(workspacePath: root.path),
      );
      expect(counts.reads, greaterThan(0));
      expect(changed.skills.single.description, 'Second description');

      // Added skill directory: seen on the next list.
      final betaDir = Directory(p.join(root.path, 'skills', 'beta'))
        ..createSync(recursive: true);
      File(p.join(betaDir.path, 'SKILL.md')).writeAsStringSync(
        '---\nname: beta\ndescription: Added skill.\n---\n# Beta\n',
      );
      counts.reset();
      final added = await countIoOperations(
        counts,
        () => registry.list(workspacePath: root.path),
      );
      expect(counts.reads, greaterThan(0));
      expect(added.skills.map((skill) => skill.name), ['alpha', 'beta']);

      // Removed skill directory: gone on the next list.
      alphaDir.deleteSync(recursive: true);
      counts.reset();
      final removed = await countIoOperations(
        counts,
        () => registry.list(workspacePath: root.path),
      );
      expect(removed.skills.map((skill) => skill.name), ['beta']);
    },
  );

  test(
    'invalidates cached skill on mode change and same-size replacement',
    () async {
      final root = Directory.systemTemp.createTempSync('skill-registry-fresh-');
      addTearDown(() {
        try {
          if (root.existsSync()) root.deleteSync(recursive: true);
        } catch (_) {}
      });
      final alphaDir = Directory(p.join(root.path, 'skills', 'alpha'))
        ..createSync(recursive: true);
      final alphaFile = File(p.join(alphaDir.path, 'SKILL.md'))
        ..writeAsStringSync(
          '---\nname: alpha\ndescription: First description.\n---\n# Alpha\n',
        );
      final registry = SkillRegistry(
        environment: {'SANAD_HOME': root.path, 'HOME': root.path},
      );

      final first = await registry.list(workspacePath: root.path);
      expect(first.skills.single.description, 'First description.');

      Process.runSync('chmod', ['000', alphaFile.path]);
      try {
        await expectLater(
          registry.list(workspacePath: root.path),
          throwsA(isA<FileSystemException>()),
        );
      } finally {
        Process.runSync('chmod', ['644', alphaFile.path]);
      }
      final restored = await registry.list(workspacePath: root.path);
      expect(restored.skills.single.description, 'First description.');

      final original = alphaFile.statSync();
      const replacement =
          '---\nname: alpha\ndescription: Other description.\n---\n# Alpha\n';
      expect(utf8.encode(replacement).length, equals(original.size));
      await Future<void>.delayed(const Duration(milliseconds: 5));
      final temp = File(p.join(alphaDir.path, 'SKILL.replacement'))
        ..writeAsStringSync(replacement)
        ..setLastModifiedSync(original.modified);
      alphaFile.deleteSync();
      temp.renameSync(alphaFile.path);
      alphaFile.setLastModifiedSync(original.modified);

      final replaced = await registry.list(workspacePath: root.path);
      expect(replaced.skills.single.description, 'Other description.');
    },
  );
}
