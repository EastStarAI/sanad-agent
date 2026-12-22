import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

import 'package:sanad_agent/capabilities/skills/bundled_skill_manager.dart';
import 'package:sanad_agent/capabilities/skills/generated_bundled_skills.dart';
import 'package:sanad_agent/core/sanad_home/sanad_home_bootstrap.dart';
import 'package:sanad_agent/core/sanad_home/sanad_home_boundary.dart';

void main() {
  late Directory home;
  late SanadHomeBootstrap boundary;

  setUp(() {
    home = Directory.systemTemp.createTempSync('sanad-bundled-skills-test-');
    boundary = SanadHomeBootstrap.atRoot(
      home.path,
      scope: SanadHomeScope.identity,
    );
  });

  tearDown(() {
    try {
      if (home.existsSync()) home.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('fresh install writes complete packages and state', () {
    final result = _manager(boundary, 'v1', [
      _skill('alpha', {'SKILL.md': '# Alpha', 'references/guide.md': 'Guide'}),
    ]).reconcileSync();

    expect(result.fastPath, isFalse);
    expect(result.installed, 1);
    expect(
      File('${home.path}/skills/alpha/references/guide.md').readAsStringSync(),
      'Guide',
    );
    expect(
      File('${home.path}/skills/.sanad-managed.json').existsSync(),
      isTrue,
    );
  });

  test('matching revision takes fast path without inspecting skill tree', () {
    final manager = _manager(boundary, 'v1', [
      _skill('alpha', {'SKILL.md': '# Alpha'}),
    ]);
    manager.reconcileSync();
    Directory('${home.path}/skills/alpha').deleteSync(recursive: true);
    Link('${home.path}/skills/alpha').createSync(home.parent.path);

    final result = manager.reconcileSync();

    expect(result.fastPath, isTrue);
    expect(Link('${home.path}/skills/alpha').existsSync(), isTrue);
  });

  test(
    'matching legacy revision restores generation without scanning skills',
    () {
      final alpha = _skill('alpha', {'SKILL.md': '# Alpha'});
      final current = _manager(boundary, 'v2', [alpha], generation: 2);
      current.reconcileSync();
      final stateFile = File('${home.path}/${BundledSkillManager.statePath}');
      final legacy = jsonDecode(stateFile.readAsStringSync()) as Map;
      legacy.remove('bundle_generation');
      stateFile.writeAsStringSync(jsonEncode(legacy));
      Directory('${home.path}/skills/alpha').deleteSync(recursive: true);
      Link('${home.path}/skills/alpha').createSync(home.parent.path);

      expect(current.reconcileSync().fastPath, isTrue);
      expect(Link('${home.path}/skills/alpha').existsSync(), isTrue);
      expect(jsonDecode(stateFile.readAsStringSync()), {
        ...legacy,
        'bundle_generation': 2,
      });
      expect(_manager(boundary, 'v1', []).reconcileSync().newerGeneration, 2);
    },
  );

  test('interrupted upgrade leaves the older build fenced out', () {
    final oldAlpha = _skill('alpha', {'SKILL.md': '# Alpha v1'});
    final old = _manager(boundary, 'v1', [oldAlpha]);
    old.reconcileSync();
    Link('${home.path}/skills/beta').createSync(home.parent.path);
    final current = _manager(boundary, 'v2', [
      _skill('alpha', {'SKILL.md': '# Alpha v2'}),
      _skill('beta', {'SKILL.md': '# Beta'}),
    ], generation: 2);

    expect(current.reconcileSync, throwsA(isA<SanadHomeBoundaryViolation>()));
    final stateFile = File('${home.path}/${BundledSkillManager.statePath}');
    final progress = stateFile.readAsStringSync();
    expect(jsonDecode(progress)['bundle_revision'], isEmpty);
    expect(old.reconcileSync().newerGeneration, 2);
    expect(stateFile.readAsStringSync(), progress);
    expect(
      File('${home.path}/skills/alpha/SKILL.md').readAsStringSync(),
      '# Alpha v2',
    );
  });

  test('new revision updates unchanged skill and installs new skill', () {
    _manager(boundary, 'v1', [
      _skill('alpha', {'SKILL.md': '# Alpha v1'}),
    ], generation: 1).reconcileSync();

    final result = _manager(boundary, 'v2', [
      _skill('alpha', {'SKILL.md': '# Alpha v2', 'script.sh': 'echo ok'}),
      _skill('beta', {'SKILL.md': '# Beta'}),
    ], generation: 2).reconcileSync();

    expect(result.updated, 1);
    expect(result.installed, 1);
    expect(
      File('${home.path}/skills/alpha/SKILL.md').readAsStringSync(),
      '# Alpha v2',
    );
    expect(File('${home.path}/skills/beta/SKILL.md').existsSync(), isTrue);
  });

  test('older generation never removes or downgrades newer skills', () {
    _manager(boundary, 'v2', [
      _skill('alpha', {'SKILL.md': '# Alpha v2'}),
      _skill('beta', {'SKILL.md': '# Beta'}),
    ], generation: 2).reconcileSync();

    final stateFile = File('${home.path}/${BundledSkillManager.statePath}');
    final before = stateFile.readAsBytesSync();
    final result = _manager(boundary, 'v1', [
      _skill('alpha', {'SKILL.md': '# Alpha v1'}),
    ], generation: 1).reconcileSync();

    expect(stateFile.readAsBytesSync(), before);
    expect(result.newerGeneration, 2);
    expect(
      File('${home.path}/skills/alpha/SKILL.md').readAsStringSync(),
      '# Alpha v2',
    );
    expect(Directory('${home.path}/skills/beta').existsSync(), isTrue);
    final state =
        jsonDecode(
              File(
                '${home.path}/skills/.sanad-managed.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    expect(state['schema_version'], 1);
    expect(state['bundle_revision'], 'v2');
    expect(state['bundle_generation'], 2);
  });

  test('explicit downgrade keeps user changes and deletions', () {
    final old = _manager(boundary, 'v1', [
      _skill('alpha', {'SKILL.md': '# Alpha v1'}),
      _skill('edited', {'SKILL.md': '# Edited v1'}),
      _skill('deleted', {'SKILL.md': '# Deleted v1'}),
    ]);
    _manager(boundary, 'v2', [
      _skill('alpha', {'SKILL.md': '# Alpha v2'}),
      _skill('edited', {'SKILL.md': '# Edited v2'}),
      _skill('deleted', {'SKILL.md': '# Deleted v2'}),
      _skill('newer-only', {'SKILL.md': '# New'}),
    ], generation: 2).reconcileSync();
    final edited = File('${home.path}/skills/edited/SKILL.md');
    edited.writeAsStringSync('# User copy');
    final deleted = Directory('${home.path}/skills/deleted')
      ..deleteSync(recursive: true);

    final stateFile = File('${home.path}/${BundledSkillManager.statePath}');
    final state = jsonDecode(stateFile.readAsStringSync()) as Map;
    state.remove('bundle_generation');
    stateFile.writeAsStringSync(jsonEncode(state));

    final result = old.reconcileSync();
    expect(result.updated, 1);
    expect(result.removed, 1);
    expect(edited.readAsStringSync(), '# User copy');
    expect(deleted.existsSync(), isFalse);
    expect(Directory('${home.path}/skills/newer-only').existsSync(), isFalse);
  });

  test('new revision preserves user-modified managed skill', () {
    _manager(boundary, 'v1', [
      _skill('alpha', {'SKILL.md': '# Alpha v1'}),
    ]).reconcileSync();
    File('${home.path}/skills/alpha/SKILL.md').writeAsStringSync('# User copy');

    final result = _manager(boundary, 'v2', [
      _skill('alpha', {'SKILL.md': '# Alpha v2'}),
    ]).reconcileSync();

    expect(result.preserved, 1);
    expect(
      File('${home.path}/skills/alpha/SKILL.md').readAsStringSync(),
      '# User copy',
    );
    final state =
        jsonDecode(
              File(
                '${home.path}/skills/.sanad-managed.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    expect(
      (state['skills'] as Map<String, dynamic>).containsKey('alpha'),
      isFalse,
    );
  });

  test('interrupted state advance re-baselines exact new bundle content', () {
    final v1 = _skill('alpha', {'SKILL.md': '# Alpha v1'});
    final v2 = _skill('alpha', {'SKILL.md': '# Alpha v2'});
    _manager(boundary, 'v1', [v1]).reconcileSync();

    boundary.replaceDirectoryBytesSync('skills/alpha', {
      for (final file in v2.files) file.path: file.decode(),
    });

    final result = _manager(boundary, 'v2', [v2]).reconcileSync();

    expect(result.preserved, 0);
    expect(result.updated, 0);
    expect(
      File('${home.path}/skills/alpha/SKILL.md').readAsStringSync(),
      '# Alpha v2',
    );
  });

  test('removed unchanged skill is deleted', () {
    _manager(boundary, 'v1', [
      _skill('alpha', {'SKILL.md': '# Alpha'}),
      _skill('beta', {'SKILL.md': '# Beta'}),
    ]).reconcileSync();

    final result = _manager(boundary, 'v2', [
      _skill('alpha', {'SKILL.md': '# Alpha'}),
    ]).reconcileSync();

    expect(result.removed, 1);
    expect(Directory('${home.path}/skills/beta').existsSync(), isFalse);
  });

  test('removed modified skill survives and becomes user-owned', () {
    _manager(boundary, 'v1', [
      _skill('alpha', {'SKILL.md': '# Alpha'}),
      _skill('beta', {'SKILL.md': '# Beta'}),
    ]).reconcileSync();
    File('${home.path}/skills/beta/SKILL.md').writeAsStringSync('# Customized');

    final result = _manager(boundary, 'v2', [
      _skill('alpha', {'SKILL.md': '# Alpha'}),
    ]).reconcileSync();

    expect(result.preserved, 1);
    expect(
      File('${home.path}/skills/beta/SKILL.md').readAsStringSync(),
      '# Customized',
    );
  });

  test(
    'user deletion is recorded on next bundle revision and not restored',
    () {
      _manager(boundary, 'v1', [
        _skill('alpha', {'SKILL.md': '# Alpha v1'}),
      ]).reconcileSync();
      Directory('${home.path}/skills/alpha').deleteSync(recursive: true);

      final result = _manager(boundary, 'v2', [
        _skill('alpha', {'SKILL.md': '# Alpha v2'}),
      ]).reconcileSync();

      expect(result.preserved, 1);
      expect(Directory('${home.path}/skills/alpha').existsSync(), isFalse);
    },
  );

  test('pre-existing collision is preserved and never claimed', () {
    Directory('${home.path}/skills/alpha').createSync(recursive: true);
    File('${home.path}/skills/alpha/SKILL.md').writeAsStringSync('# Local');

    final result = _manager(boundary, 'v1', [
      _skill('alpha', {'SKILL.md': '# Bundled'}),
    ]).reconcileSync();

    expect(result.preserved, 1);
    expect(
      File('${home.path}/skills/alpha/SKILL.md').readAsStringSync(),
      '# Local',
    );
  });

  test('corrupt state never overwrites a pre-existing skill', () {
    Directory('${home.path}/skills/alpha').createSync(recursive: true);
    File('${home.path}/skills/alpha/SKILL.md').writeAsStringSync('# Local');
    File(
      '${home.path}/skills/.sanad-managed.json',
    ).writeAsStringSync('{broken');

    final result = _manager(boundary, 'v2', [
      _skill('alpha', {'SKILL.md': '# Bundled'}),
    ]).reconcileSync();

    expect(result.preserved, 1);
    expect(
      File('${home.path}/skills/alpha/SKILL.md').readAsStringSync(),
      '# Local',
    );
  });

  test('generated product bundle contains the selected skills', () {
    expect(
      bundledSkills.map((skill) => skill.id),
      containsAllInOrder([
        'skill-creator',
        'find-skills',
        'agent-browser',
        'sanad-orchestrator',
        'sanad-planner',
        'sanad-delegate',
        'delegate-task-supervisor',
        'sanad-setup',
      ]),
    );
    expect(bundledSkills, hasLength(8));
    for (final skill in bundledSkills) {
      expect(skill.files.any((file) => file.path == 'SKILL.md'), isTrue);
      expect(
        skill.files.any(
          (file) => file.path == 'LICENSE.txt' || file.path == 'LICENSE',
        ),
        isTrue,
      );
      for (final file in skill.files) {
        expect(sha256.convert(file.decode()).toString(), file.sha256);
      }
    }
  });
}

BundledSkillManager _manager(
  SanadHomeBootstrap home,
  String revision,
  List<BundledSkill> skills, {
  int generation = 1,
}) => BundledSkillManager(
  home: home,
  bundleRevision: revision,
  bundleGeneration: generation,
  skills: skills,
);

BundledSkill _skill(String id, Map<String, String> files) {
  return BundledSkill(
    id: id,
    upstream: 'https://example.invalid/$id',
    upstreamRevision: 'revision',
    license: 'test',
    files: [
      for (final entry in files.entries)
        BundledSkillFile(
          path: entry.key,
          sha256: sha256.convert(utf8.encode(entry.value)).toString(),
          executable: entry.key.endsWith('.sh'),
          compressedBase64: base64Encode(
            ZLibCodec(level: 9).encode(utf8.encode(entry.value)),
          ),
        ),
    ],
  );
}
