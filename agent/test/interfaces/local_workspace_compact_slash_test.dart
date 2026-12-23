import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/registry/tool_group_store.dart';
import 'package:sanad_agent/capabilities/skills/skill_registry.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:test/test.dart';

void main() {
  late Directory tempDir;
  late LocalWorkspaceRuntimeService service;
  late ToolGroupStore store;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('slash-command-test');
    store = ToolGroupStore(
      settings: SanadSettingsStore(homeDirectoryPath: tempDir.path),
    );
    service = LocalWorkspaceRuntimeService(
      sanadHomePath: tempDir.path,
      currentWorkingDirectory: tempDir.path,
      skillRegistry: SkillRegistry(environment: {'SANAD_HOME': tempDir.path}),
      toolGroupStore: store,
    );
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  List<String> commandNames(List<Map<String, dynamic>> commands) =>
      [for (final command in commands) command['command'] as String];

  test(
    'searchSlashCommands exposes only /compact runtime command by default',
    () async {
      final commands = await service.searchSlashCommands();
      expect(commands, hasLength(1));
      expect(commands.single['command'], 'compact');
      expect(commands.single['type'], 'runtime_action');
      expect(commands.single['source'], 'sanad-agent');
    },
  );

  test('a switched-off skill disappears from slash search', () async {
    final skill = Directory(p.join(tempDir.path, 'skills', 'product-skill'))
      ..createSync(recursive: true);
    File(p.join(skill.path, 'SKILL.md')).writeAsStringSync(
      '---\nname: product-skill\ndescription: Product skill.\n---\n# Product\n',
    );

    expect(
      commandNames(await service.searchSlashCommands()),
      contains('product-skill'),
    );

    await store.setControl(
      target: ToolControlTarget.skill,
      id: 'product-skill',
      enabled: false,
      scope: ToolControlScope.global,
    );
    expect(
      commandNames(await service.searchSlashCommands()),
      isNot(contains('product-skill')),
    );

    // An alias key names the same skill, so it hides the same command.
    await store.setControl(
      target: ToolControlTarget.skill,
      id: 'product-skill',
      enabled: true,
      scope: ToolControlScope.global,
    );
    await store.setControl(
      target: ToolControlTarget.skill,
      id: 'product-skill/',
      enabled: false,
      scope: ToolControlScope.global,
    );
    expect(
      commandNames(await service.searchSlashCommands()),
      isNot(contains('product-skill')),
    );

    // Switching the whole group off hides every skill command.
    await store.setControl(
      target: ToolControlTarget.group,
      id: 'skills',
      enabled: false,
      scope: ToolControlScope.global,
    );
    expect(
      commandNames(await service.searchSlashCommands()),
      isNot(contains('product-skill')),
    );
  });
}
