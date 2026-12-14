import 'dart:io';

import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/capabilities/registry/tool_group_store.dart';
import 'package:sanad_agent/capabilities/registry/tool_groups.dart';
import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/tool_groups_command_handler.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:test/test.dart';

import '../support/isolated_sanad_test_home.dart';

/// Task 546f — the protocol surface of the tool groups: a readable projection,
/// one single-group write, and the refusals that keep a switch honest.
void main() {
  useIsolatedSanadTestHome();

  late Directory tempDir;
  late Directory homeDir;
  late ToolGroupsCommandHandler handler;

  setUp(() async {
    homeDir = Directory(getSanadHome())..createSync(recursive: true);
    final raw = await Directory.systemTemp.createTemp('tool-groups-handler-');
    tempDir = Directory(raw.resolveSymbolicLinksSync());
    // The envelope builder stamps the device identity.
    getIt.registerSingleton<AuthManager>(AuthManager());
    handler = ToolGroupsCommandHandler(
      runtimeService: LocalWorkspaceRuntimeService(
        sanadHomePath: homeDir.path,
        currentWorkingDirectory: tempDir.path,
      ),
      store: ToolGroupStore(
        settings: SanadSettingsStore(homeDirectoryPath: homeDir.path),
      ),
    );
  });

  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  Map<String, dynamic> payloadOf(Map<String, dynamic> envelope) =>
      Map<String, dynamic>.from(envelope['payload'] as Map? ?? const {});

  group('tools.groups', () {
    test('reports the derived groups and their declared sizes', () async {
      final envelope = await handler.buildGroupsEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.toolsGroups,
          payload: {
            'request_id': 'req-1',
            CommandAuthority.payloadKey: CommandAuthority.owner.value,
          },
        ),
      );

      final payload = payloadOf(envelope);
      expect(payload['request_id'], 'req-1');
      expect(payload['version'], ToolGroupPolicy.schemaVersion);
      expect(payload['fail_closed'], isFalse);
      // No workspace was named, so there is nothing to write against and
      // nothing stored to read.
      expect(payload['can_write'], isFalse);
      final groups = (payload['groups'] as List).cast<Map<String, dynamic>>();
      expect(
        groups.map((group) => group['id']),
        containsAll(ToolGroups.coreGroupIds),
      );
      for (final group in groups) {
        expect(group['enabled'], isTrue);
        expect(group['tool_count'], greaterThan(0));
        expect(group['kind'], 'core');
      }
    });

    test('an unverified caller sees state it cannot widen', () async {
      final envelope = await handler.buildGroupsEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.toolsGroups,
          payload: {
            CommandAuthority.payloadKey: CommandAuthority.unverified.value,
          },
        ),
      );
      expect(payloadOf(envelope)['can_write'], isFalse);
    });
  });

  group('tools.set_group', () {
    Future<Map<String, dynamic>> setGroup({
      String? groupId,
      Object? enabled,
      bool owner = true,
      String? workspaceId,
    }) async => payloadOf(
      await handler.buildSetGroupEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.toolsSetGroup,
          payload: {
            'request_id': 'req-2',
            'group_id': ?groupId,
            'enabled': ?enabled,
            'workspace_id': ?workspaceId,
            CommandAuthority.payloadKey: owner
                ? CommandAuthority.owner.value
                : CommandAuthority.unverified.value,
          },
        ),
      ),
    );

    test('requires a known group and a boolean value', () async {
      expect((await setGroup(enabled: false))['code'], 'invalid_request');
      expect(
        (await setGroup(groupId: 'files', enabled: 'off'))['code'],
        'invalid_request',
      );
    });

    test('a non-owner cannot change a group', () async {
      final payload = await setGroup(
        groupId: ToolGroups.shell,
        enabled: false,
        owner: false,
      );
      expect(payload['code'], 'forbidden');
    });

    test('stores per workspace and reports the written state', () async {
      final workspaceDir = Directory('${tempDir.path}/ws-a')
        ..createSync(recursive: true);
      // The workspace path is enough to name the scope; the daemon resolves the
      // document folder from it.
      final firstTurn = await handler.buildSetGroupEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.toolsSetGroup,
          payload: {
            'request_id': 'req-3',
            'group_id': ToolGroups.shell,
            'enabled': false,
            'workspace_path': workspaceDir.path,
            CommandAuthority.payloadKey: CommandAuthority.owner.value,
          },
        ),
      );
      final payload = payloadOf(firstTurn);
      expect(payload['group_id'], ToolGroups.shell);
      expect(payload['enabled'], isFalse);
      final shell = (payload['groups'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((group) => group['id'] == ToolGroups.shell);
      expect(shell['enabled'], isFalse);
      expect(payload['unresolved_groups'], isEmpty);

      // Reading the same workspace back reports the stored decision.
      final read = payloadOf(
        await handler.buildGroupsEnvelope(
          CanonicalEvent(
            type: CanonicalEventTypes.toolsGroups,
            payload: {
              'workspace_path': workspaceDir.path,
              CommandAuthority.payloadKey: CommandAuthority.owner.value,
            },
          ),
        ),
      );
      final stored = (read['groups'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((group) => group['id'] == ToolGroups.shell);
      expect(stored['enabled'], isFalse);
    });

    test('a connector group is never stored in this document', () async {
      final workspaceDir = Directory('${tempDir.path}/ws-b')
        ..createSync(recursive: true);
      final payload = payloadOf(
        await handler.buildSetGroupEnvelope(
          CanonicalEvent(
            type: CanonicalEventTypes.toolsSetGroup,
            payload: {
              'request_id': 'req-4',
              'group_id': 'connector:demo-server',
              'enabled': false,
              'workspace_path': workspaceDir.path,
              CommandAuthority.payloadKey: CommandAuthority.owner.value,
            },
          ),
        ),
      );
      // Connector state stays with the connector's own per-server disable.
      expect(payload['code'], 'unsupported_group');
    });
  });
}
