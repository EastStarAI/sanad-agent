import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/mcp/workspace_settings_home.dart';
import 'package:sanad_agent/capabilities/registry/tool_group_store.dart';
import 'package:sanad_agent/capabilities/registry/tool_groups.dart';
import 'package:test/test.dart';

/// Task 546f — the disabled group set is one workspace-scoped document under the
/// Agent Home: it survives a daemon restart, each workspace keeps its own set,
/// and concurrent toggles cannot lose one another.
void main() {
  group('ToolGroupStore', () {
    late Directory tempDir;
    late Directory homeDir;
    late Directory workspaceA;
    late Directory workspaceB;

    ToolGroupStore storeAt(String home) =>
        ToolGroupStore(settings: SanadSettingsStore(homeDirectoryPath: home));

    /// The settings document the store wrote for [workspacePath].
    Future<File> documentFor(String workspacePath) async {
      final relative = await WorkspaceSettingsHome(
        homeDirectoryPath: homeDir.path,
      ).relativeDirectory(workspacePath);
      return File(
        p.join(
          homeDir.path,
          relative,
          WorkspaceSettingsHome.settingsDocumentName,
        ),
      );
    }

    setUp(() async {
      final raw = await Directory.systemTemp.createTemp('tool-group-store-');
      tempDir = Directory(raw.resolveSymbolicLinksSync());
      homeDir = Directory('${tempDir.path}/home')..createSync(recursive: true);
      workspaceA = Directory('${tempDir.path}/workspace-a')
        ..createSync(recursive: true);
      workspaceB = Directory('${tempDir.path}/workspace-b')
        ..createSync(recursive: true);
    });

    tearDown(() async {
      await tempDir.delete(recursive: true);
    });

    test('a workspace that never used the surface reads an empty policy', () async {
      final policy = await storeAt(homeDir.path).read(workspaceA.path);
      expect(policy.isEmpty, isTrue);
      expect(await (await documentFor(workspaceA.path)).exists(), isFalse);
    });

    test('a switch is stored under the Home, versioned, never in the project', () async {
      final store = storeAt(homeDir.path);
      await store.setGroup(
        workspaceA.path,
        groupId: ToolGroups.shell,
        enabled: false,
      );

      final file = await documentFor(workspaceA.path);
      expect(await file.exists(), isTrue);
      // Nothing is written inside the user's folder.
      expect(
        await Directory(
          p.join(workspaceA.path, WorkspaceSettingsHome.legacyDirectoryName),
        ).exists(),
        isFalse,
      );

      final document = Map<String, dynamic>.from(
        jsonDecode(await file.readAsString()) as Map,
      );
      final block = Map<String, dynamic>.from(
        document[ToolGroupPolicy.documentKey] as Map,
      );
      expect(block['version'], ToolGroupPolicy.schemaVersion);
      expect(block['disabled'], [ToolGroups.shell]);
    });

    test('the set survives a daemon restart', () async {
      await storeAt(homeDir.path).setGroup(
        workspaceA.path,
        groupId: ToolGroups.webSearch,
        enabled: false,
      );

      // A new store instance is what a restarted daemon has: no memory, only the
      // document under the Home.
      final restarted = storeAt(homeDir.path);
      final policy = await restarted.read(workspaceA.path);
      expect(policy.isGroupEnabled(ToolGroups.webSearch), isFalse);
      expect(policy.isGroupEnabled(ToolGroups.files), isTrue);

      // And a group can be turned back on across that restart.
      await restarted.setGroup(
        workspaceA.path,
        groupId: ToolGroups.webSearch,
        enabled: true,
      );
      expect(
        (await storeAt(homeDir.path).read(workspaceA.path))
            .isGroupEnabled(ToolGroups.webSearch),
        isTrue,
      );
    });

    test('each workspace keeps its own set across a switch', () async {
      final store = storeAt(homeDir.path);
      await store.setGroup(
        workspaceA.path,
        groupId: ToolGroups.shell,
        enabled: false,
      );
      await store.setGroup(
        workspaceB.path,
        groupId: ToolGroups.computerUse,
        enabled: false,
      );

      final a = await storeAt(homeDir.path).read(workspaceA.path);
      final b = await storeAt(homeDir.path).read(workspaceB.path);

      expect(a.isGroupEnabled(ToolGroups.shell), isFalse);
      expect(a.isGroupEnabled(ToolGroups.computerUse), isTrue);
      expect(b.isGroupEnabled(ToolGroups.computerUse), isFalse);
      expect(b.isGroupEnabled(ToolGroups.shell), isTrue);

      // Returning to the first workspace after working in the second keeps its
      // own decision.
      await storeAt(homeDir.path).setGroup(
        workspaceB.path,
        groupId: ToolGroups.files,
        enabled: false,
      );
      expect(
        (await storeAt(homeDir.path).read(workspaceA.path))
            .isGroupEnabled(ToolGroups.shell),
        isFalse,
      );
    });

    test('two toggles that arrive together are both written', () async {
      final store = storeAt(homeDir.path);
      await Future.wait([
        store.setGroup(
          workspaceA.path,
          groupId: ToolGroups.shell,
          enabled: false,
        ),
        store.setGroup(
          workspaceA.path,
          groupId: ToolGroups.files,
          enabled: false,
        ),
      ]);

      final policy = await storeAt(homeDir.path).read(workspaceA.path);
      expect(policy.isGroupEnabled(ToolGroups.shell), isFalse);
      expect(policy.isGroupEnabled(ToolGroups.files), isFalse);
    });

    test('an unknown group is refused instead of stored', () async {
      final store = storeAt(homeDir.path);
      expect(
        () =>
            store.setGroup(workspaceA.path, groupId: 'retired_group', enabled: false),
        throwsA(isA<UnknownToolGroupException>()),
      );
      expect(await (await documentFor(workspaceA.path)).exists(), isFalse);
    });

    test('a document from a newer Agent is neither read as empty nor overwritten', () async {
      final file = await documentFor(workspaceA.path);
      await file.parent.create(recursive: true);
      await file.writeAsString(
        jsonEncode({
          ToolGroupPolicy.documentKey: {
            'version': ToolGroupPolicy.schemaVersion + 1,
            'disabled': [ToolGroups.shell],
          },
        }),
      );

      final store = storeAt(homeDir.path);
      final policy = await store.read(workspaceA.path);
      expect(policy.failClosed, isTrue);
      // Reading it fails closed: nothing it describes is treated as enabled.
      expect(policy.isGroupEnabled(ToolGroups.shell), isFalse);

      // Overwriting it with an empty set would widen access, so the write is
      // refused and the newer document stays exactly as it was.
      await expectLater(
        store.setGroup(
          workspaceA.path,
          groupId: ToolGroups.files,
          enabled: false,
        ),
        throwsA(isA<ToolGroupDocumentException>()),
      );
      final unchanged = await file.readAsString();
      expect(
        (jsonDecode(unchanged) as Map)[ToolGroupPolicy.documentKey]['version'],
        ToolGroupPolicy.schemaVersion + 1,
      );
    });

    test('a write keeps the other workspace settings', () async {
      final settings = SanadSettingsStore(homeDirectoryPath: homeDir.path);
      await settings.saveWorkspaceSettingsDocument(workspaceA.path, {
        'some_other_setting': {'kept': true},
      });

      await storeAt(homeDir.path).setGroup(
        workspaceA.path,
        groupId: ToolGroups.files,
        enabled: false,
      );

      final document = await settings.readWorkspaceSettingsDocument(
        workspaceA.path,
      );
      expect(document['some_other_setting'], {'kept': true});
      expect(
        ToolGroupPolicy.fromDocument(document).isGroupEnabled(ToolGroups.files),
        isFalse,
      );
    });

    test('tool group toggles keep hooks in both settings documents', () async {
      final settings = SanadSettingsStore(homeDirectoryPath: homeDir.path);
      final hooks = {
        'SessionStart': [
          {
            'hooks': [
              {'type': 'command', 'command': 'echo keep-me'},
            ],
          },
        ],
      };
      await settings.saveAgentSettingsDocument({'hooks': hooks});
      await settings.saveWorkspaceSettingsDocument(workspaceA.path, {
        'hooks': hooks,
      });

      final store = storeAt(homeDir.path);
      await store.setGlobalGroup(ToolGroups.shell, enabled: false);
      await store.setGroup(
        workspaceA.path,
        groupId: ToolGroups.files,
        enabled: false,
      );

      expect((await settings.readAgentSettingsDocument())['hooks'], hooks);
      expect(
        (await settings.readWorkspaceSettingsDocument(workspaceA.path))['hooks'],
        hooks,
      );
    });

    test('the global baseline is the agent-level settings document', () async {
      final store = storeAt(homeDir.path);
      await store.setGlobalGroup(ToolGroups.shell, enabled: false);

      final file = File(p.join(homeDir.path, 'settings.json'));
      expect(await file.exists(), isTrue);
      final document = Map<String, dynamic>.from(
        jsonDecode(await file.readAsString()) as Map,
      );
      final block = Map<String, dynamic>.from(
        document[ToolGroupPolicy.documentKey] as Map,
      );
      expect(block['version'], ToolGroupPolicy.schemaVersion);
      expect(block['disabled'], [ToolGroups.shell]);

      // No workspace document was written by a global switch.
      expect(await (await documentFor(workspaceA.path)).exists(), isFalse);
    });

    test('a workspace can only narrow the global baseline', () async {
      final store = storeAt(homeDir.path);
      await store.setGroup(
        workspaceA.path,
        groupId: ToolGroups.files,
        enabled: false,
      );

      expect(
        (await store.read(workspaceA.path)).isGroupEnabled(ToolGroups.files),
        isFalse,
      );
      expect(
        (await store.readGlobalPolicy()).isGroupEnabled(ToolGroups.files),
        isTrue,
      );

      // A global switch reaches every workspace.
      await store.setGlobalGroup(ToolGroups.shell, enabled: false);
      expect(
        (await store.read(workspaceB.path)).isGroupEnabled(ToolGroups.shell),
        isFalse,
      );

      // A workspace cannot turn on what the baseline turned off.
      await expectLater(
        store.setGroup(
          workspaceA.path,
          groupId: ToolGroups.shell,
          enabled: true,
        ),
        throwsA(isA<ToolGroupLockedException>()),
      );
      expect(
        (await store.read(workspaceA.path)).isGroupEnabled(ToolGroups.shell),
        isFalse,
      );
    });

    test('a per-tool key is remembered across a group switch', () async {
      final store = storeAt(homeDir.path);
      await store.setControl(
        target: ToolControlTarget.tool,
        id: 'web_fetch',
        groupId: ToolGroups.webSearch,
        enabled: false,
        scope: ToolControlScope.workspace,
        workspacePath: workspaceA.path,
      );
      await store.setGroup(
        workspaceA.path,
        groupId: ToolGroups.webSearch,
        enabled: false,
      );
      await store.setGroup(
        workspaceA.path,
        groupId: ToolGroups.webSearch,
        enabled: true,
      );

      final policy = await store.readWorkspacePolicy(workspaceA.path);
      expect(policy.isToolKeyEnabled('web_fetch'), isFalse);
      expect(policy.isToolKeyEnabled('web_search'), isTrue);
    });

    test('an all-together group refuses per-tool writes', () async {
      final store = storeAt(homeDir.path);
      expect(
        () => store.setControl(
          target: ToolControlTarget.tool,
          id: 'tool_call',
          groupId: ToolGroups.discovery,
          enabled: false,
          scope: ToolControlScope.workspace,
          workspacePath: workspaceA.path,
        ),
        throwsA(isA<ToolGroupNotSplittableException>()),
      );
      expect(await (await documentFor(workspaceA.path)).exists(), isFalse);
    });

    test('a version-1 workspace document keeps its decisions', () async {
      final file = await documentFor(workspaceA.path);
      await file.parent.create(recursive: true);
      await file.writeAsString(
        jsonEncode({
          ToolGroupPolicy.documentKey: {
            'version': ToolGroupPolicy.legacySchemaVersion,
            'disabled': [ToolGroups.shell],
          },
        }),
      );

      final store = storeAt(homeDir.path);
      expect(
        (await store.read(workspaceA.path)).isGroupEnabled(ToolGroups.shell),
        isFalse,
      );
      await store.setGroup(
        workspaceA.path,
        groupId: ToolGroups.files,
        enabled: false,
      );
      final rewritten = Map<String, dynamic>.from(
        jsonDecode(await file.readAsString()) as Map,
      );
      final block = Map<String, dynamic>.from(
        rewritten[ToolGroupPolicy.documentKey] as Map,
      );
      expect(block['version'], ToolGroupPolicy.schemaVersion);
      expect((block['disabled'] as List).toSet(), {
        ToolGroups.shell,
        ToolGroups.files,
      });
    });

    test('connector tools narrow globally and per workspace', () async {
      final store = storeAt(homeDir.path);
      await store.setControl(
        target: ToolControlTarget.connectorTool,
        id: 'list_issues',
        connectorId: 'github',
        enabled: false,
        scope: ToolControlScope.global,
      );
      expect(
        (await store.readGlobalPolicy()).isConnectorToolEnabled(
          'github',
          'list_issues',
        ),
        isFalse,
      );
      // Turning a tool on in a workspace is refused while the baseline has it
      // off: a workspace only narrows.
      await expectLater(
        store.setControl(
          target: ToolControlTarget.connectorTool,
          id: 'list_issues',
          connectorId: 'github',
          enabled: true,
          scope: ToolControlScope.workspace,
          workspacePath: workspaceA.path,
        ),
        throwsA(isA<ToolGroupLockedException>()),
      );

      await store.setControl(
        target: ToolControlTarget.connectorTool,
        id: 'create_issue',
        connectorId: 'github',
        enabled: false,
        scope: ToolControlScope.workspace,
        workspacePath: workspaceA.path,
      );
      final effective = await store.read(workspaceA.path);
      expect(effective.connectorToolKeys('github'), {
        'list_issues',
        'create_issue',
      });
      // Another workspace keeps only the baseline decision.
      expect(
        (await store.read(workspaceB.path)).connectorToolKeys('github'),
        {'list_issues'},
      );

      final document = Map<String, dynamic>.from(
        jsonDecode(await (await documentFor(workspaceA.path)).readAsString())
            as Map,
      );
      final block = Map<String, dynamic>.from(
        document[ToolGroupPolicy.documentKey] as Map,
      );
      expect(block['version'], ToolGroupPolicy.schemaVersion);
      expect(block['disabled_connector_tools'], {
        'github': ['create_issue'],
      });
    });

    test('the connector master switch keeps each remembered tool key', () async {
      final store = storeAt(homeDir.path);
      await store.setControl(
        target: ToolControlTarget.connectorTool,
        id: 'list_issues',
        connectorId: 'github',
        enabled: false,
        scope: ToolControlScope.global,
      );
      await store.setControl(
        target: ToolControlTarget.connector,
        id: 'github',
        enabled: false,
        scope: ToolControlScope.global,
      );
      final off = await store.readGlobalPolicy();
      expect(off.isConnectorEnabled('github'), isFalse);
      expect(off.isConnectorToolKeyEnabled('github', 'list_issues'), isFalse);
      expect(off.isConnectorToolKeyEnabled('github', 'create_issue'), isTrue);

      await store.setControl(
        target: ToolControlTarget.connector,
        id: 'github',
        enabled: true,
        scope: ToolControlScope.global,
      );
      final on = await store.readGlobalPolicy();
      expect(on.isConnectorEnabled('github'), isTrue);
      expect(on.isConnectorToolKeyEnabled('github', 'list_issues'), isFalse);
    });

    test('a connector tool write needs its connector', () {
      // The pair is validated before any document is read, so the refusal is
      // immediate rather than a pending write.
      expect(
        () => storeAt(homeDir.path).setControl(
          target: ToolControlTarget.connectorTool,
          id: 'list_issues',
          enabled: false,
          scope: ToolControlScope.global,
        ),
        throwsA(isA<ArgumentError>()),
      );
    });
  });
}
