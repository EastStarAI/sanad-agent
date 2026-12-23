import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'package:sanad_agent/capabilities/skills/skill_registry.dart';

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
}
