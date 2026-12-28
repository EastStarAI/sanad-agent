import 'dart:convert';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:sanad_agent/capabilities/hooks/hook_settings.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/mcp/workspace_settings_home.dart';
import 'package:sanad_agent/capabilities/permissions/workspace_policy.dart';
import 'package:sanad_agent/capabilities/permissions/workspace_security_policy_repository.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/core/sanad_home/sanad_home_bootstrap.dart';
import 'package:test/test.dart';

void main() {
  group('SanadSettingsStore', () {
    late Directory tempDir;
    late Directory homeDir;
    late Directory workspaceDir;
    late SanadSettingsStore store;

    setUp(() async {
      Logger.root.level = Level.ALL;
      tempDir = await Directory.systemTemp.createTemp(
        'sanad-settings-store-test',
      );
      homeDir = Directory('${tempDir.path}/home')..createSync(recursive: true);
      workspaceDir = Directory('${tempDir.path}/workspace')
        ..createSync(recursive: true);
      store = SanadSettingsStore(homeDirectoryPath: homeDir.path);
    });

    tearDown(() async {
      await tempDir.delete(recursive: true);
    });

    /// The Home-owned directory of [workspaceDir]'s documents.
    Future<Directory> workspaceDocuments(String workspacePath) async {
      final relative = await WorkspaceSettingsHome(
        homeDirectoryPath: homeDir.path,
      ).relativeDirectory(workspacePath);
      return Directory(p.join(homeDir.path, relative));
    }

    Future<File> legacyDocument(String name) async {
      final directory = Directory('${workspaceDir.path}/.sanad');
      await directory.create(recursive: true);
      return File(p.join(directory.path, name));
    }

    test(
      'merges user and workspace MCP configs with workspace precedence',
      () async {
        final userConfig = File('${homeDir.path}/mcp_config.json');
        await userConfig.parent.create(recursive: true);
        await userConfig.writeAsString('''
{
  "mcpServers": {
    "filesystem": {
      "command": "npx",
      "args": ["-y", "@modelcontextprotocol/server-filesystem"]
    },
    "shared": {
      "url": "https://user.example.com/mcp"
    }
  }
}
''');
        await store.saveWorkspaceMcpConfigDocument(workspaceDir.path, {
          'mcpServers': {
            'shared': {'url': 'https://workspace.example.com/mcp'},
            'workspace-only': {
              'command': 'python',
              'args': ['server.py'],
            },
          },
        });

        final servers = await store.readEffectiveMcpServers(
          workspacePath: workspaceDir.path,
        );
        expect(servers.map((server) => server.name).toSet(), {
          'filesystem',
          'shared',
          'workspace-only',
        });

        final shared = servers.firstWhere((server) => server.name == 'shared');
        expect(shared.serverUrl, equals('https://workspace.example.com/mcp'));
      },
    );

    test('migrates both previous documents into the Agent Home once', () async {
      final legacySettings = await legacyDocument(
        WorkspaceSettingsHome.settingsDocumentName,
      );
      await legacySettings.writeAsString('{"permission_mode":"ignored"}');
      final legacyConnectors = await legacyDocument(
        WorkspaceSettingsHome.connectorDocumentName,
      );
      await legacyConnectors.writeAsString('''
{
  "mcpServers": {
    "legacy-server": {
      "command": "python",
      "args": ["legacy.py"]
    }
  }
}
''');

      final connectors = await store.readWorkspaceMcpConfigDocument(
        workspaceDir.path,
      );
      expect(
        store.parseMcpServersDocument(connectors).single.name,
        equals('legacy-server'),
      );
      expect(
        await store.readWorkspaceSettingsDocument(workspaceDir.path),
        equals({'permission_mode': 'ignored'}),
      );

      // The effective configuration equals the legacy content, and the Home
      // copy exists beside a completed-migration marker.
      final documents = await workspaceDocuments(workspaceDir.path);
      expect(documents.existsSync(), isTrue);
      expect(
        jsonDecode(
          await File(
            p.join(documents.path, WorkspaceSettingsHome.connectorDocumentName),
          ).readAsString(),
        ),
        equals(connectors),
      );
      final marker = File(
        p.join(documents.path, WorkspaceSettingsHome.migrationMarkerName),
      );
      expect(marker.existsSync(), isTrue);
      final markerText = await marker.readAsString();
      expect(markerText, isNot(contains(tempDir.path)));
      expect(
        jsonDecode(markerText)['source'],
        equals('legacy_workspace_folder'),
      );

      // The previous folder is never deleted and keeps its exact content.
      expect(
        jsonDecode(await legacyConnectors.readAsString()),
        equals(connectors),
      );
      expect(await legacySettings.readAsString(), contains('ignored'));

      if (!Platform.isWindows) {
        for (final name in WorkspaceSettingsHome.documentNames) {
          final file = File(p.join(documents.path, name));
          expect(
            file.statSync().mode & 0x1ff,
            SanadHomeBootstrap.secretFileMode,
            reason: 'workspace documents must be owner-only',
          );
        }
        expect(
          marker.statSync().mode & 0x1ff,
          SanadHomeBootstrap.secretFileMode,
        );
        expect(
          documents.statSync().mode & 0x1ff,
          SanadHomeBootstrap.secretDirMode,
        );
      }
    });

    test('no write lands in the project folder once migrated', () async {
      final legacyConnectors = await legacyDocument(
        WorkspaceSettingsHome.connectorDocumentName,
      );
      final legacyContent = '{"mcpServers":{"legacy":{"command":"node"}}}';
      await legacyConnectors.writeAsString(legacyContent);

      await store.saveWorkspaceMcpConfigDocument(workspaceDir.path, {
        'mcpServers': {
          'replacement': {'command': 'node'},
        },
      });

      expect(await legacyConnectors.readAsString(), equals(legacyContent));
      expect(
        store
            .parseMcpServersDocument(
              await store.readWorkspaceMcpConfigDocument(workspaceDir.path),
            )
            .single
            .name,
        equals('replacement'),
      );
      expect(
        SanadSettingsStore.mcpConfigFileForWorkspace(
          workspaceDir.path,
        ).existsSync(),
        isTrue,
      );
    });

    test(
      'a workspace without previous files writes only the Home copy',
      () async {
        await store.saveWorkspaceSettingsDocument(workspaceDir.path, {
          'theme': 'dark',
        });

        final documents = await workspaceDocuments(workspaceDir.path);
        expect(
          File(
            p.join(documents.path, WorkspaceSettingsHome.settingsDocumentName),
          ).existsSync(),
          isTrue,
        );
        expect(Directory('${workspaceDir.path}/.sanad').existsSync(), isFalse);
        expect(
          File(
            p.join(documents.path, WorkspaceSettingsHome.migrationMarkerName),
          ).existsSync(),
          isFalse,
          reason: 'nothing was migrated, so there is no marker to write',
        );
      },
    );

    test(
      'a conflicting pair keeps the Home copy and warns without a path',
      () async {
        final warnings = <LogRecord>[];
        final subscription = Logger.root.onRecord.listen(warnings.add);
        addTearDown(subscription.cancel);

        await store.saveWorkspaceMcpConfigDocument(workspaceDir.path, {
          'mcpServers': {
            'home': {'command': 'node'},
          },
        });
        final legacy = await legacyDocument(
          WorkspaceSettingsHome.connectorDocumentName,
        );
        await legacy.writeAsString(
          '{"mcpServers":{"legacy":{"command":"go"}}}',
        );

        final connectors = await store.readWorkspaceMcpConfigDocument(
          workspaceDir.path,
        );
        expect(
          store.parseMcpServersDocument(connectors).single.name,
          equals('home'),
        );

        final conflict = warnings.where(
          (record) => record.level == Level.WARNING,
        );
        expect(conflict, hasLength(1));
        final message = conflict.single.message;
        expect(message, contains('Agent Home copy is kept'));
        expect(message, isNot(contains(tempDir.path)));
        expect(message, isNot(contains(workspaceDir.path)));
        expect(message.length, lessThanOrEqualTo(160));
      },
    );

    test('migration is idempotent and resumes after an interruption', () async {
      final warnings = <LogRecord>[];
      final subscription = Logger.root.onRecord.listen(warnings.add);
      addTearDown(subscription.cancel);

      final legacy = await legacyDocument(
        WorkspaceSettingsHome.settingsDocumentName,
      );
      await legacy.writeAsString('{"theme":"dark"}');

      expect(await store.readWorkspaceSettingsDocument(workspaceDir.path), {
        'theme': 'dark',
      });
      final documents = await workspaceDocuments(workspaceDir.path);
      final marker = File(
        p.join(documents.path, WorkspaceSettingsHome.migrationMarkerName),
      );
      expect(marker.existsSync(), isTrue);
      final completedMarker = await marker.readAsString();

      // A second pass is a no-op: the marker short-circuits it.
      await store.readWorkspaceSettingsDocument(workspaceDir.path);
      expect(await marker.readAsString(), equals(completedMarker));

      // An interruption between the document write and the marker write is
      // resumed by the next call: the imported copy is kept and the marker is
      // written again without a conflict.
      await marker.delete();
      expect(await store.readWorkspaceSettingsDocument(workspaceDir.path), {
        'theme': 'dark',
      });
      expect(marker.existsSync(), isTrue);
      expect(
        warnings.where((record) => record.level == Level.WARNING),
        isEmpty,
        reason: 'a resumed import of identical content is not a conflict',
      );
    });

    test(
      'a registered workspace id keys the directory across a move',
      () async {
        final home = WorkspaceSettingsHome(
          homeDirectoryPath: homeDir.path,
          registeredWorkspaceId: (_) => '7e1c4a6f-5b9d-4c58-9d0f-2c1f5f4e1a01',
        );
        final before = await home.relativeDirectory(workspaceDir.path);

        final moved = Directory('${tempDir.path}/moved')..createSync();
        await workspaceDir.delete(recursive: true);
        workspaceDir = moved;

        expect(await home.relativeDirectory(workspaceDir.path), equals(before));
        expect(
          before,
          equals(
            p.join(
              WorkspaceSettingsHome.documentsDirectoryName,
              '7e1c4a6f-5b9d-4c58-9d0f-2c1f5f4e1a01',
            ),
          ),
        );
      },
    );

    test('an unregistered workspace is keyed by its path digest', () async {
      final home = WorkspaceSettingsHome(homeDirectoryPath: homeDir.path);
      final relative = await home.relativeDirectory(workspaceDir.path);
      expect(
        p.dirname(relative),
        equals(WorkspaceSettingsHome.documentsDirectoryName),
      );
      expect(p.basename(relative), matches(r'^unregistered-[0-9a-f]{24}$'));
      expect(
        await home.relativeDirectory('${workspaceDir.path}${p.separator}'),
        equals(relative),
      );
      expect(
        await home.relativeDirectory('${tempDir.path}/other'),
        isNot(equals(relative)),
      );
    });

    test('a blank workspace path is rejected', () async {
      expect(
        () => store.readWorkspaceSettingsDocument('  '),
        throwsFormatException,
      );
      expect(
        await workspaceDocuments(
          workspaceDir.path,
        ).then((dir) => dir.existsSync()),
        isFalse,
      );
    });

    test('legacy workspace settings import drops hooks and never reads them '
        'from the project folder', () async {
      final legacy = await legacyDocument(
        WorkspaceSettingsHome.settingsDocumentName,
      );
      await legacy.writeAsString(
        jsonEncode({
          'theme': 'dark',
          'hooks': {
            'SessionStart': [
              {
                'hooks': [
                  {'type': 'command', 'command': 'echo project-hook'},
                ],
              },
            ],
          },
        }),
      );

      expect(await store.readWorkspaceSettingsDocument(workspaceDir.path), {
        'theme': 'dark',
      });
      final homeDocument = File(
        p.join(
          (await workspaceDocuments(workspaceDir.path)).path,
          WorkspaceSettingsHome.settingsDocumentName,
        ),
      );
      expect(jsonDecode(await homeDocument.readAsString()), {'theme': 'dark'});
      final legacyJson = jsonDecode(await legacy.readAsString()) as Map;
      expect(legacyJson['hooks'], isNotNull);

      final loaded = await SessionStartHookLoader(
        settingsStore: SanadSettingsStore(homeDirectoryPath: homeDir.path),
        logger: Logger('SessionStartHooks'),
      ).load(workspacePath: workspaceDir.path);
      expect(loaded, isEmpty);
    });

    test('legacy hooks-only workspace settings do not create a Home document', () async {
      final legacy = await legacyDocument(
        WorkspaceSettingsHome.settingsDocumentName,
      );
      await legacy.writeAsString(
        jsonEncode({
          'hooks': {
            'SessionStart': [
              {
                'hooks': [
                  {'type': 'command', 'command': 'echo project-hook'},
                ],
              },
            ],
          },
        }),
      );

      expect(await store.readWorkspaceSettingsDocument(workspaceDir.path), isEmpty);
      final homeDocument = File(
        p.join(
          (await workspaceDocuments(workspaceDir.path)).path,
          WorkspaceSettingsHome.settingsDocumentName,
        ),
      );
      expect(await homeDocument.exists(), isFalse);
    });

    test('MCP config saves keep hooks in both settings documents', () async {
      final hooks = {
        'SessionStart': [
          {
            'hooks': [
              {'type': 'command', 'command': 'echo keep-me'},
            ],
          },
        ],
      };
      await store.saveAgentSettingsDocument({'hooks': hooks});
      await store.saveWorkspaceSettingsDocument(workspaceDir.path, {
        'hooks': hooks,
      });

      await store.saveUserMcpConfigDocument({
        'mcpServers': {
          'user-server': {'command': 'echo'},
        },
      });
      await store.saveWorkspaceMcpConfigDocument(workspaceDir.path, {
        'mcpServers': {
          'workspace-server': {'command': 'echo'},
        },
      });

      expect((await store.readAgentSettingsDocument())['hooks'], hooks);
      expect(
        (await store.readWorkspaceSettingsDocument(workspaceDir.path))['hooks'],
        hooks,
      );
    });

    test('permission policy updates leave hooks untouched', () async {
      final hooks = {
        'SessionStart': [
          {
            'hooks': [
              {'type': 'command', 'command': 'echo keep-me'},
            ],
          },
        ],
      };
      await store.saveAgentSettingsDocument({'hooks': hooks});
      await store.saveWorkspaceSettingsDocument(workspaceDir.path, {
        'hooks': hooks,
      });

      final state = AgentStateDatabase.inMemory();
      addTearDown(state.dispose);
      WorkspaceSecurityPolicyRepository(state).update(
        WorkspacePolicyBinding(
          workspaceId: 'ws-hooks',
          canonicalPath: workspaceDir.path,
        ),
        expectedRevision: 0,
        mutate: (policy) =>
            policy.copyWith(permissionMode: WorkspacePermissionMode.fullAccess),
      );

      expect((await store.readAgentSettingsDocument())['hooks'], hooks);
      expect(
        (await store.readWorkspaceSettingsDocument(workspaceDir.path))['hooks'],
        hooks,
      );
    });
  });
}
