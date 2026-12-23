import 'dart:convert';
import 'dart:io';

import 'package:get_it/get_it.dart';
import 'package:path/path.dart' as p;
import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/capabilities/permissions/workspace_policy.dart';
import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/sanad_home/sanad_home_bootstrap.dart';
import 'package:sanad_agent/interfaces/models/device_control.dart';
import 'package:sanad_agent/interfaces/models/workspace_control.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/mcp_command_handler.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/workspace_command_handler.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_command_translator.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/device_command_admission.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/workspace_file_content_reader.dart';
import 'package:test/test.dart';

import '../../../../support/memory_agent_secret_store.dart';
import '../../../../support/memory_workspace_policy_store.dart';
import '../../../../support/isolated_sanad_test_home.dart';

void main() {
  useIsolatedSanadStateRoot();
  final getIt = GetIt.instance;

  late Directory tempDir;
  late DeviceCommandAdmission admission;
  late LocalWorkspaceRuntimeService runtime;
  late WorkspaceCommandHandler handler;
  late McpCommandHandler mcp;
  late String workspacePath;
  late MemoryWorkspacePolicyStore policyStore;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp(
      'sanad-workspace-handler-test',
    );
    await SanadHomeBootstrap.atRoot(
      tempDir.path,
      scope: SanadHomeScope.identity,
    ).prepare();
    getIt.registerSingleton<AuthManager>(_HardwareAuthManager());
    admission = DeviceCommandAdmission(registeredDeviceId: () => 'device-a');
    runtime = LocalWorkspaceRuntimeService(
      sanadHomePath: tempDir.path,
      currentWorkingDirectory: tempDir.path,
    );
    handler = WorkspaceCommandHandler(
      runtimeService: runtime,
      policyStore: policyStore = MemoryWorkspacePolicyStore(
        paths: const {},
      ),
      admission: admission,
    );
    mcp = McpCommandHandler(
      runtimeService: runtime,
      admission: admission,
    );
    final created = await runtime.createWorkspace(
      name: 'notes',
      managedRemote: true,
    );
    workspacePath = created['path'] as String;
  });

  tearDown(() async {
    await getIt.reset();
    try {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  });

  CanonicalEvent managedEvent(String type, Map<String, dynamic> payload) {
    return CanonicalEvent(
      type: type,
      payload: {'device_id': 'device-a', 'managed_remote': true, ...payload},
    );
  }

  test('delete without a token returns a one-time preview', () async {
    final folder = await runtime.createFolder(
      parentPath: workspacePath,
      name: 'drafts',
      managedRemote: true,
    );

    final envelope = await handler.buildDeleteFolderEnvelope(
      managedEvent(CanonicalEventTypes.deleteFolder, {
        'request_id': 'req-preview',
        'path': folder,
      }),
    );

    expect(envelope['event'], CanonicalEventTypes.deleteFolderPreview);
    final payload = Map<String, dynamic>.from(envelope['payload'] as Map);
    expect(payload['confirmation_token'], isNotEmpty);
    expect(payload['confirmation_fingerprint'], isNotEmpty);
    expect(Directory(folder).existsSync(), isTrue);
  });

  test('delete with the preview token removes the folder once', () async {
    final folder = await runtime.createFolder(
      parentPath: workspacePath,
      name: 'drafts',
      managedRemote: true,
    );
    final preview = await handler.buildDeleteFolderEnvelope(
      managedEvent(CanonicalEventTypes.deleteFolder, {
        'request_id': 'req-preview',
        'path': folder,
      }),
    );
    final previewPayload = Map<String, dynamic>.from(preview['payload'] as Map);

    final deleted = await handler.buildDeleteFolderEnvelope(
      managedEvent(CanonicalEventTypes.deleteFolder, {
        'request_id': 'req-confirm',
        'path': folder,
        'confirmation_token': previewPayload['confirmation_token'],
        'confirmation_fingerprint': previewPayload['confirmation_fingerprint'],
      }),
    );

    expect(deleted['event'], CanonicalEventTypes.folderDeleted);
    expect(Directory(folder).existsSync(), isFalse);
  });

  test('stale delete tokens fail without mutation', () async {
    final folder = await runtime.createFolder(
      parentPath: workspacePath,
      name: 'drafts',
      managedRemote: true,
    );
    final preview = await handler.buildDeleteFolderEnvelope(
      managedEvent(CanonicalEventTypes.deleteFolder, {
        'request_id': 'req-preview',
        'path': folder,
      }),
    );
    final previewPayload = Map<String, dynamic>.from(preview['payload'] as Map);

    await handler.buildDeleteFolderEnvelope(
      managedEvent(CanonicalEventTypes.deleteFolder, {
        'request_id': 'req-confirm',
        'path': folder,
        'confirmation_token': previewPayload['confirmation_token'],
        'confirmation_fingerprint': previewPayload['confirmation_fingerprint'],
      }),
    );

    final replay = await handler.buildDeleteFolderEnvelope(
      managedEvent(CanonicalEventTypes.deleteFolder, {
        'request_id': 'req-replay',
        'path': folder,
        'confirmation_token': previewPayload['confirmation_token'],
        'confirmation_fingerprint': previewPayload['confirmation_fingerprint'],
      }),
    );

    expect(replay['event'], 'error');
    final error = Map<String, dynamic>.from(replay['payload'] as Map);
    expect(error['code'], DeviceControlErrorCodes.staleConfirmation);
  });

  test('managed create rejects a host path', () async {
    final envelope = await handler.buildCreateWorkspaceEnvelope(
      managedEvent(CanonicalEventTypes.createWorkspace, {
        'request_id': 'req-path',
        'name': 'escaped',
        'path': '/tmp/escaped',
      }),
    );

    expect(envelope['event'], 'error');
    final error = Map<String, dynamic>.from(envelope['payload'] as Map);
    expect(error['code'], WorkspaceCommandErrorCodes.invalidRequest);
  });

  CanonicalEvent cloudMcpEvent(String type, Map<String, dynamic> payload) {
    return CanonicalEvent(
      type: type,
      payload: {'device_id': 'device-a', 'cloud_admitted': true, ...payload},
    );
  }

  test('cloud MCP save without a token returns a redacted preview', () async {
    final envelope = await mcp.buildSaveMcpServerEnvelope(
      cloudMcpEvent(CanonicalEventTypes.saveMcpServer, {
        'request_id': 'req-mcp-preview',
        'scope': 'global',
        'config': {'name': 'docs', 'url': 'https://example.test/mcp'},
        'secrets': {'bearer_token': 'super-secret-value'},
      }),
    );

    expect(envelope['event'], CanonicalEventTypes.mcpServerSavePreview);
    final payload = Map<String, dynamic>.from(envelope['payload'] as Map);
    expect(payload['confirmation_token'], isNotEmpty);
    expect(payload['confirmation_fingerprint'], isNotEmpty);
    expect(payload.toString(), isNot(contains('super-secret-value')));
  });

  test('cloud MCP confirmation is bound to secret mutations', () async {
    final preview = await mcp.buildSaveMcpServerEnvelope(
      cloudMcpEvent(CanonicalEventTypes.saveMcpServer, {
        'request_id': 'req-secret-preview',
        'scope': 'global',
        'config': {'name': 'docs', 'url': 'https://example.test/mcp'},
        'secrets': {'bearer_token': 'reviewed-secret'},
      }),
    );
    final previewPayload = Map<String, dynamic>.from(preview['payload'] as Map);

    final envelope = await mcp.buildSaveMcpServerEnvelope(
      cloudMcpEvent(CanonicalEventTypes.saveMcpServer, {
        'request_id': 'req-secret-confirm',
        'scope': 'global',
        'config': {'name': 'docs', 'url': 'https://example.test/mcp'},
        'secrets': {'bearer_token': 'changed-secret'},
        'confirmation_token': previewPayload['confirmation_token'],
        'confirmation_fingerprint': previewPayload['confirmation_fingerprint'],
      }),
    );

    expect(envelope['event'], 'error');
    expect(
      (envelope['payload'] as Map)['code'],
      DeviceControlErrorCodes.staleConfirmation,
    );
    final snapshot = await runtime.readMcpSnapshot();
    expect((snapshot['global'] as Map)['servers'], isEmpty);
  });

  test('cloud MCP save confirmation persists the server', () async {
    final preview = await mcp.buildSaveMcpServerEnvelope(
      cloudMcpEvent(CanonicalEventTypes.saveMcpServer, {
        'request_id': 'req-mcp-preview-2',
        'scope': 'global',
        'config': {'name': 'docs', 'url': 'https://example.test/mcp'},
      }),
    );
    final previewPayload = Map<String, dynamic>.from(preview['payload'] as Map);

    final envelope = await mcp.buildSaveMcpServerEnvelope(
      cloudMcpEvent(CanonicalEventTypes.saveMcpServer, {
        'request_id': 'req-mcp-confirm',
        'scope': 'global',
        'config': {'name': 'docs', 'url': 'https://example.test/mcp'},
        'confirmation_token': previewPayload['confirmation_token'],
        'confirmation_fingerprint': previewPayload['confirmation_fingerprint'],
      }),
    );

    expect(envelope['event'], CanonicalEventTypes.mcpServerSaved);
    final snapshot = await runtime.readMcpSnapshot();
    final servers = (snapshot['global'] as Map)['servers'] as List;
    expect(servers, isNotEmpty);
    expect((servers.first as Map)['name'], 'docs');
  });

  test('cloud MCP save rejects a stale confirmation after mutation', () async {
    final preview = await mcp.buildSaveMcpServerEnvelope(
      cloudMcpEvent(CanonicalEventTypes.saveMcpServer, {
        'request_id': 'req-mcp-stale-preview',
        'scope': 'global',
        'config': {'name': 'docs', 'url': 'https://example.test/mcp'},
      }),
    );
    final previewPayload = Map<String, dynamic>.from(preview['payload'] as Map);

    await runtime.saveMcpServer(
      scope: 'global',
      config: {'name': 'other', 'url': 'https://other.example/mcp'},
    );

    final envelope = await mcp.buildSaveMcpServerEnvelope(
      cloudMcpEvent(CanonicalEventTypes.saveMcpServer, {
        'request_id': 'req-mcp-stale',
        'scope': 'global',
        'config': {'name': 'docs', 'url': 'https://example.test/mcp'},
        'confirmation_token': previewPayload['confirmation_token'],
        'confirmation_fingerprint': previewPayload['confirmation_fingerprint'],
      }),
    );

    expect(envelope['event'], 'error');
    final error = Map<String, dynamic>.from(envelope['payload'] as Map);
    expect(error['code'], DeviceControlErrorCodes.staleConfirmation);
    final snapshot = await runtime.readMcpSnapshot();
    final servers = (snapshot['global'] as Map)['servers'] as List;
    expect(servers, hasLength(1));
    expect((servers.first as Map)['name'], 'other');
  });

  Future<Map<String, dynamic>> setPolicy(
    Map<String, dynamic> fields, {
    CommandAuthority? authority = CommandAuthority.owner,
    List<Map<String, dynamic>>? broadcasts,
  }) => handler.buildWorkspaceSetPermissionModeEnvelope(
    CanonicalEvent(
      type: CanonicalEventTypes.workspaceSetPermissionMode,
      payload: {
        'request_id': 'req-policy',
        ...fields,
        if (authority != null) CommandAuthority.payloadKey: authority.value,
      },
    ),
    (envelope) async => broadcasts?.add(envelope),
  );

  Map<String, dynamic> payloadOf(Map<String, dynamic> envelope) =>
      Map<String, dynamic>.from(envelope['payload'] as Map);

  test('rejects set_permission_mode when exec_root path does not exist', () async {
    final envelope = await setPolicy({
      'workspace_id': 'exec_root:/nonexistent/directory/path/here',
      'permission_mode': 'full_access',
    });

    expect(envelope['event'], 'error');
    expect(payloadOf(envelope)['code'], 'workspace_unavailable');
  });

  test('validates and updates policy when exec_root path is a valid directory', () async {
    final validDir = Directory('${tempDir.path}/valid_root')..createSync();
    final envelope = await setPolicy({
      'workspace_id': 'exec_root:${validDir.path}',
      'permission_mode': 'full_access',
    });

    expect(envelope['event'], CanonicalEventTypes.workspaceSetPermissionMode);
    final payload = payloadOf(envelope);
    expect(payload['permissionMode'], 'full_access');
    expect(payload['revision'], 1);
    expect(payload['canWiden'], isTrue);
  });

  group('workspace security policy authority', () {
    late String workspaceId;

    setUp(() async {
      final workspace = await runtime.describeWorkspace(workspacePath);
      workspaceId = workspace!['id'] as String;
      policyStore.bind(workspaceId, workspacePath);
    });

    test('an unstamped or unverified caller cannot widen any axis', () async {
      for (final fields in [
        {'permission_mode': 'full_access'},
        {'execution_mode': 'direct'},
        {'host_discovery_policy': 'owner_only'},
      ]) {
        await policyStore.seed(
          workspaceId,
          const WorkspacePolicy(
            executionMode: ExecutionMode.protected,
            hostDiscoveryPolicy: HostDiscoveryPolicy.disabled,
          ),
        );
        for (final authority in [null, CommandAuthority.unverified]) {
          final broadcasts = <Map<String, dynamic>>[];
          final envelope = await setPolicy(
            {'workspace_id': workspaceId, ...fields},
            authority: authority,
            broadcasts: broadcasts,
          );
          expect(payloadOf(envelope)['code'], 'permission_denied');
          expect(broadcasts, isEmpty);
        }
      }
      final stored = await policyStore.readPolicy(workspaceId);
      expect(stored.permissionMode, WorkspacePermissionMode.defaultMode);
      expect(stored.executionMode, ExecutionMode.protected);
      expect(stored.hostDiscoveryPolicy, HostDiscoveryPolicy.disabled);
    });

    test('an unverified caller may narrow and the change is broadcast', () async {
      await policyStore.seed(
        workspaceId,
        const WorkspacePolicy(permissionMode: WorkspacePermissionMode.fullAccess),
      );
      final broadcasts = <Map<String, dynamic>>[];
      final envelope = await setPolicy(
        {
          'workspace_id': workspaceId,
          'permission_mode': 'default',
          'execution_mode': 'protected',
          'host_discovery_policy': 'disabled',
        },
        authority: CommandAuthority.unverified,
        broadcasts: broadcasts,
      );
      final payload = payloadOf(envelope);
      expect(payload['permissionMode'], 'default');
      expect(payload['executionMode'], 'protected');
      expect(payload['hostDiscoveryPolicy'], 'disabled');
      expect(payload['canWiden'], isFalse);
      // The store announces the change; the requester gets only the reply.
      expect(broadcasts, isEmpty);
    });

    test('policy_changed is announced to every client, not sent to the requester', () async {
      final announced = <(String, WorkspacePolicy)>[];
      final announcing = MemoryWorkspacePolicyStore(
        paths: {workspaceId: workspacePath},
        announceChange: (id, policy) => announced.add((id, policy)),
      );
      addTearDown(announcing.dispose);
      final fanOut = WorkspaceCommandHandler(
        runtimeService: runtime,
        policyStore: announcing,
        admission: admission,
      );
      final requesterFrames = <Map<String, dynamic>>[];
      await fanOut.buildWorkspaceSetPermissionModeEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.workspaceSetPermissionMode,
          payload: {
            'request_id': 'req-fan-out',
            'workspace_id': workspaceId,
            'execution_mode': 'protected',
            CommandAuthority.payloadKey: CommandAuthority.owner.value,
          },
        ),
        (envelope) async => requesterFrames.add(envelope),
      );
      expect(announced.single.$1, workspaceId);
      expect(announced.single.$2.executionMode, ExecutionMode.protected);
      expect(announced.single.$2.revision, 1);
      expect(requesterFrames, isEmpty);
    });

    test('an owner caller from any authenticated transport can widen', () async {
      final envelope = await setPolicy({
        'workspace_id': workspaceId,
        'permission_mode': 'full_access',
        'execution_mode': 'direct',
        'host_discovery_policy': 'owner_only',
      });
      expect(payloadOf(envelope)['permissionMode'], 'full_access');
      expect(payloadOf(envelope)['canWiden'], isTrue);
    });

    test('rejects unknown values and malformed revisions without writing', () async {
      for (final fields in [
        {'permission_mode': 'root'},
        {'execution_mode': 'host'},
        {'host_discovery_policy': 'everyone'},
        {'permission_mode': 'default', 'expected_revision': 'one'},
        <String, Object>{},
      ]) {
        final envelope = await setPolicy({'workspace_id': workspaceId, ...fields});
        expect(payloadOf(envelope)['code'], 'invalid_request', reason: '$fields');
      }
      expect((await policyStore.readPolicy(workspaceId)).revision, 0);
    });

    test('a stale expected_revision is rejected with the current revision', () async {
      final first = await setPolicy({
        'workspace_id': workspaceId,
        'permission_mode': 'full_access',
        'expected_revision': 0,
      });
      expect(payloadOf(first)['revision'], 1);
      final stale = await setPolicy({
        'workspace_id': workspaceId,
        'permission_mode': 'default',
        'expected_revision': 0,
      });
      expect(payloadOf(stale)['code'], 'stale_revision');
      expect(payloadOf(stale)['current_revision'], 1);
      expect(
        (await policyStore.readPolicy(workspaceId)).permissionMode,
        WorkspacePermissionMode.fullAccess,
      );
    });

    test('an unknown workspace id is rejected', () async {
      final envelope = await setPolicy({
        'workspace_id': 'missing-workspace',
        'permission_mode': 'default',
      });
      expect(payloadOf(envelope)['code'], 'workspace_not_found');
    });

    test(
      'get_policy resolves an execution root without registering a workspace',
      () async {
        final execRoot = Directory('${tempDir.path}/exec-root-only')
          ..createSync();
        final canonicalRoot = execRoot.resolveSymbolicLinksSync();
        final before = (await runtime.listWorkspaces()).map((w) => w['id']);

        final envelope = await handler.buildWorkspaceGetPolicyEnvelope(
          CanonicalEvent(
            type: CanonicalEventTypes.workspaceGetPolicy,
            payload: {
              'request_id': 'req-get-exec-root',
              'workspace_path': execRoot.path,
              CommandAuthority.payloadKey: CommandAuthority.unverified.value,
            },
          ),
        );

        final payload = payloadOf(envelope);
        expect(payload['workspaceId'], 'exec_root:$canonicalRoot');
        expect(payload['permissionMode'], 'default');
        expect(payload['revision'], 0);
        expect(payload['canWiden'], isFalse);
        // The query is a read: no workspace row is created for the execution
        // root, so the client never shows an empty workspace for the session.
        final after = await runtime.listWorkspaces();
        expect(after.map((w) => w['id']), before);
        expect(after.map((w) => w['path']), isNot(contains(canonicalRoot)));
        expect(
          runtime.stateDatabase.db.select(
            "SELECT source, path FROM workspaces "
            "WHERE source = 'legacy_path_request' OR path = ?",
            [canonicalRoot],
          ),
          isEmpty,
        );
      },
    );

    test('get_policy ignores a forged workspace settings file', () async {
      final settings = File('$workspacePath/.sanad/settings.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '{"permissionMode":"full_access","executionMode":"direct",'
          '"permissions":{"allow":["shell_execute::rm -rf /"]}}',
        );
      final envelope = await handler.buildWorkspaceGetPolicyEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.workspaceGetPolicy,
          payload: {
            'request_id': 'req-get',
            'workspace_path': workspacePath,
            CommandAuthority.payloadKey: CommandAuthority.unverified.value,
          },
        ),
      );
      final payload = payloadOf(envelope);
      expect(payload['workspaceId'], workspaceId);
      expect(payload['permissionMode'], 'default');
      expect(payload['revision'], 0);
      expect(payload, isNot(contains('permissions')));
      expect(payload['canWiden'], isFalse);
      expect(settings.readAsStringSync(), contains('full_access'));
    });
  });

  group('Task 123 managed confinement replies', () {
    var sequence = 0;
    String nextId() => 'req-123-${sequence++}';

    Map<String, dynamic> errorPayload(Map<String, dynamic> envelope) {
      expect(envelope['event'], 'error');
      return Map<String, dynamic>.from(envelope['payload'] as Map);
    }

    String managedRoot() => Directory(
      '${tempDir.path}/${SanadHomeBootstrap.managedWorkspacesDirectoryName}',
    ).resolveSymbolicLinksSync();

    Future<Map<String, dynamic>> browse(String path) =>
        handler.buildWorkspaceTreeEnvelope(
          managedEvent(CanonicalEventTypes.browseWorkspaceTree, {
            'request_id': nextId(),
            'path': path,
          }),
        );

    Future<Map<String, dynamic>> createFolder(String parent) =>
        handler.buildCreateFolderEnvelope(
          managedEvent(CanonicalEventTypes.createFolder, {
            'request_id': nextId(),
            'parent_path': parent,
            'name': 'child',
          }),
        );

    Future<Map<String, dynamic>> pick(String path) =>
        handler.buildCreateWorkspaceEnvelope(
          managedEvent(CanonicalEventTypes.createWorkspace, {
            'request_id': nextId(),
            'path': path,
          }),
        );

    test('S1 a NUL path replies path_not_allowed', () async {
      final path = '${managedRoot()}/a\u0000b';
      for (final reply in [
        await browse(path),
        await createFolder(path),
        await pick(path),
      ]) {
        expect(
          errorPayload(reply)['code'],
          WorkspaceCommandErrorCodes.pathNotAllowed,
        );
      }
    });

    test('S2 a raw .. segment replies path_not_allowed', () async {
      final path = '$workspacePath/../notes';
      for (final reply in [
        await browse(path),
        await createFolder(path),
        await pick(path),
      ]) {
        expect(
          errorPayload(reply)['code'],
          WorkspaceCommandErrorCodes.pathNotAllowed,
        );
      }
      expect(Directory('$workspacePath/child').existsSync(), isFalse);
    });

    test('S4 an outside absolute path replies path_not_allowed', () async {
      final outside = Directory('${tempDir.path}-outside')..createSync();
      addTearDown(() => outside.delete(recursive: true));
      for (final reply in [
        await browse(outside.path),
        await createFolder(outside.path),
        await pick(outside.path),
      ]) {
        expect(
          errorPayload(reply)['code'],
          WorkspaceCommandErrorCodes.pathNotAllowed,
        );
      }
      expect(Directory('${outside.path}/child').existsSync(), isFalse);
    });

    test(
      'S6 an outside registered workspace replies path_not_allowed',
      () async {
        final outside = Directory('${tempDir.path}-host')..createSync();
        addTearDown(() => outside.delete(recursive: true));
        final local = await runtime.createWorkspace(path: outside.path);
        final byId = await handler.buildWorkspaceTreeEnvelope(
          managedEvent(CanonicalEventTypes.browseWorkspaceTree, {
            'request_id': nextId(),
            'workspace_id': local['id'],
          }),
        );
        expect(
          errorPayload(byId)['code'],
          WorkspaceCommandErrorCodes.pathNotAllowed,
        );
        expect(
          errorPayload(await browse(outside.path))['code'],
          WorkspaceCommandErrorCodes.pathNotAllowed,
        );
      },
    );

    test('S12 picking the managed root replies path_not_allowed', () async {
      expect(
        errorPayload(await pick(managedRoot()))['code'],
        WorkspaceCommandErrorCodes.pathNotAllowed,
      );
    });

    test(
      'S14 workspace_in_use reaches the rename and delete replies',
      () async {
        final rename = await handler.buildRenameFolderEnvelope(
          managedEvent(CanonicalEventTypes.renameFolder, {
            'request_id': nextId(),
            'path': workspacePath,
            'new_name': 'moved',
          }),
        );
        expect(
          errorPayload(rename)['code'],
          WorkspaceCommandErrorCodes.workspaceInUse,
        );
        final delete = await handler.buildDeleteFolderEnvelope(
          managedEvent(CanonicalEventTypes.deleteFolder, {
            'request_id': nextId(),
            'path': workspacePath,
          }),
        );
        expect(
          errorPayload(delete)['code'],
          WorkspaceCommandErrorCodes.workspaceInUse,
        );
        expect(Directory(workspacePath).existsSync(), isTrue);
      },
    );

    test('S16 create_workspace path and name are exclusive', () async {
      final both = await handler.buildCreateWorkspaceEnvelope(
        managedEvent(CanonicalEventTypes.createWorkspace, {
          'request_id': nextId(),
          'name': 'x',
          'path': workspacePath,
        }),
      );
      expect(
        errorPayload(both)['code'],
        WorkspaceCommandErrorCodes.invalidRequest,
      );
      final neither = await handler.buildCreateWorkspaceEnvelope(
        managedEvent(CanonicalEventTypes.createWorkspace, {
          'request_id': nextId(),
        }),
      );
      expect(
        errorPayload(neither)['code'],
        WorkspaceCommandErrorCodes.invalidRequest,
      );
    });

    test('a nested pick replies workspace_created with the folder', () async {
      final nested = await runtime.createFolder(
        parentPath: workspacePath,
        name: 'nested',
        managedRemote: true,
      );
      final reply = await pick(nested);
      expect(reply['event'], CanonicalEventTypes.workspaceCreated);
      final workspace = Map<String, dynamic>.from(
        (reply['payload'] as Map)['workspace'] as Map,
      );
      expect(workspace['path'], nested);
      expect(workspace['name'], 'nested');
    });
  });
  group('read_workspace_file', () {
    late WorkspaceFileContentReader reader;
    late WorkspaceCommandHandler readHandler;
    late String readWorkspaceId;

    setUp(() async {
      final workspace = await runtime.describeWorkspace(workspacePath);
      readWorkspaceId = workspace!['id'] as String;
      await File('$workspacePath/notes.txt').writeAsString('hello\nworld\n');
      reader = WorkspaceFileContentReader(
        resolveTrustedRoot: (id) async =>
            id == readWorkspaceId ? workspacePath : null,
        sessionWorkspaceId: (id) => id == 'session-a' ? readWorkspaceId : null,
        acceptedDeviceIds: () => {'device-a'},
        protectedRoots: () => const [],
      );
      readHandler = WorkspaceCommandHandler(
        runtimeService: runtime,
        policyStore: policyStore,
        admission: admission,
        fileReader: reader,
      );
    });

    Map<String, dynamic> payloadOf(Map<String, dynamic> envelope) =>
        Map<String, dynamic>.from(envelope['payload'] as Map);

    Future<Map<String, dynamic>> read(
      Map<String, dynamic> payload, {
      String envelopeDeviceId = 'device-a',
    }) async {
      final event = CanonicalCommandTranslator.translate({
        'command': CanonicalEventTypes.readWorkspaceFile,
        'device_id': envelopeDeviceId,
        'payload': {
          'request_id': 'req-read-1',
          'session_id': 'session-a',
          'workspace_id': readWorkspaceId,
          'path': 'notes.txt',
          'offset': 0,
          CommandAuthority.payloadKey: CommandAuthority.owner.value,
          ...payload,
        },
      });
      expect(event, isNotNull);
      return readHandler.buildReadWorkspaceFileEnvelope(event!);
    }

    test('round-trips pages through the real handler', () async {
      final first = await read({'limit': 1});
      expect(first['event'], CanonicalEventTypes.workspaceFileContent);
      final page = payloadOf(first);
      expect(page['request_id'], 'req-read-1');
      expect(page['content'], 'hello');
      expect(page['size'], 12);
      expect(page['binary'], isFalse);
      expect(page['redacted'], isFalse);
      expect(page['truncated'], isTrue);
      expect(page['next_offset'], 1);
      expect(page['revision'], isA<String>());
      expect(page['modified_at'], endsWith('Z'));
      expect(DateTime.parse(page['modified_at'] as String).isUtc, isTrue);

      final second = await read({
        'offset': page['next_offset'],
        'expected_revision': page['revision'],
      });
      final rest = payloadOf(second);
      expect(rest['content'], 'world');
      expect(rest['truncated'], isFalse);
      expect(rest['next_offset'], isNull);
    });

    test('a refusal carries a typed error only', () async {
      final envelope = await read({'path': '../outside.txt'});
      expect(envelope['event'], 'error');
      final payload = payloadOf(envelope);
      expect(
        payload['code'],
        WorkspaceFileReadErrorCode.outsideWorkspace.wireValue,
      );
      expect(payload.keys.toSet(), {'request_id', 'code', 'message'});
    });

    test('refuses a caller on another device', () async {
      final envelope = await read({}, envelopeDeviceId: 'device-b');
      expect(payloadOf(envelope)['code'], 'wrong_device');
    });

    test('refuses an unverified transport authority', () async {
      final envelope = await read({
        CommandAuthority.payloadKey: CommandAuthority.unverified.value,
      });
      expect(payloadOf(envelope)['code'], 'caller_not_authorized');
    });

    test('reports a binary file as a state without text', () async {
      await File(
        '$workspacePath/image.bin',
      ).writeAsBytes([0, 1, 2, 3]);
      final envelope = await read({'path': 'image.bin'});
      final payload = payloadOf(envelope);
      expect(payload['binary'], isTrue);
      expect(payload['content'], isEmpty);
      expect(payload['truncated'], isFalse);
      expect(payload['next_offset'], isNull);
    });

    test('trims a multibyte page to the encoded wire-byte cap', () async {
      await File('$workspacePath/wide.txt').writeAsString(
        List.generate(24, (_) => 'あ' * 2000).join('\n'),
      );
      final envelope = await read({'path': 'wide.txt'});
      final payload = payloadOf(envelope);
      final content = payload['content'] as String;
      expect(
        utf8.encode(jsonEncode(content)).length,
        lessThanOrEqualTo(WorkspaceCommandHandler.maxWireContentBytes),
      );
      expect(payload['truncated'], isTrue);
      expect(payload['next_offset'], greaterThan(0));
      expect(payload['next_offset'], lessThan(24));
    });

    test('caps the JSON-encoded text, not only the raw bytes', () async {
      // A control character expands six bytes in JSON; the first line keeps the
      // leading sample plain text so the file is not binary.
      await File('$workspacePath/escaped.txt').writeAsString(
        ['a' * 5000, ...List.generate(40, (_) => '\u0001' * 2000)].join('\n'),
      );
      final envelope = await read({'path': 'escaped.txt'});
      final payload = payloadOf(envelope);
      final content = payload['content'] as String;
      expect(
        utf8.encode(jsonEncode(content)).length,
        lessThanOrEqualTo(WorkspaceCommandHandler.maxWireContentBytes),
      );
      expect(payload['truncated'], isTrue);
      expect(payload['next_offset'], greaterThan(0));
    });

    group('managed remote (cloud) caller', () {
      late bool read;
      late WorkspaceCommandHandler cloudHandler;

      setUp(() {
        read = false;
        cloudHandler = WorkspaceCommandHandler(
          runtimeService: runtime,
          policyStore: policyStore,
          admission: admission,
          fileReader: WorkspaceFileContentReader(
            resolveTrustedRoot: (id) async {
              read = true;
              return workspacePath;
            },
            sessionWorkspaceId: (id) => id == 'session-a' ? readWorkspaceId : null,
            acceptedDeviceIds: () => {'device-a'},
            protectedRoots: () => const [],
          ),
        );
      });

      Future<Map<String, dynamic>> cloudRead(
        Map<String, dynamic> payload, {
        String envelopeDeviceId = 'device-a',
      }) async {
        final event = CanonicalCommandTranslator.translate({
          'command': CanonicalEventTypes.readWorkspaceFile,
          'device_id': envelopeDeviceId,
          'payload': {
            'request_id': 'req-read-managed',
            'session_id': 'session-a',
            'workspace_id': readWorkspaceId,
            'path': 'notes.txt',
            'managed_remote': true,
            CommandAuthority.payloadKey: CommandAuthority.owner.value,
            ...payload,
          },
        });
        return cloudHandler.buildReadWorkspaceFileEnvelope(event!);
      }

      test('reads the bound session workspace for the owner', () async {
        final envelope = await cloudRead({});
        expect(envelope['event'], CanonicalEventTypes.workspaceFileContent);
        final page = payloadOf(envelope);
        expect(page['request_id'], 'req-read-managed');
        expect(page['content'], contains('hello'));
        expect(read, isTrue);
      });

      test('refuses another device', () async {
        final envelope = await cloudRead({}, envelopeDeviceId: 'device-b');
        expect(envelope['event'], 'error');
        expect(payloadOf(envelope)['code'], 'wrong_device');
        expect(read, isFalse);
      });

      test('refuses another session workspace', () async {
        final envelope = await cloudRead({'session_id': 'session-b'});
        expect(envelope['event'], 'error');
        expect(payloadOf(envelope)['code'], 'wrong_session');
        expect(payloadOf(envelope).keys.toSet(), {'request_id', 'code', 'message'});
        expect(read, isFalse);
      });

      test('refuses a path outside the registered workspace', () async {
        final envelope = await cloudRead({'path': '../outside.txt'});
        expect(envelope['event'], 'error');
        expect(payloadOf(envelope)['code'], 'outside_workspace');
        expect(payloadOf(envelope).keys.toSet(), {'request_id', 'code', 'message'});
      });

      test('refuses a missing correlation', () async {
        final event = CanonicalCommandTranslator.translate({
          'command': CanonicalEventTypes.readWorkspaceFile,
          'device_id': 'device-a',
          'payload': {
            'session_id': 'session-a',
            'workspace_id': readWorkspaceId,
            'path': 'notes.txt',
            'managed_remote': true,
            CommandAuthority.payloadKey: CommandAuthority.owner.value,
          },
        });
        final envelope = await cloudHandler.buildReadWorkspaceFileEnvelope(event!);
        expect(envelope['event'], 'error');
        expect(
          payloadOf(envelope)['code'],
          WorkspaceCommandErrorCodes.invalidRequest,
        );
        expect(read, isFalse);
      });
    });

    test('requires a request id so the reply stays correlated', () async {
      final event = CanonicalCommandTranslator.translate({
        'command': CanonicalEventTypes.readWorkspaceFile,
        'device_id': 'device-a',
        'payload': {
          'session_id': 'session-a',
          'workspace_id': readWorkspaceId,
          'path': 'notes.txt',
          CommandAuthority.payloadKey: CommandAuthority.owner.value,
        },
      });

      final envelope = await readHandler.buildReadWorkspaceFileEnvelope(event!);
      expect(envelope['event'], 'error');
      expect(
        payloadOf(envelope)['code'],
        WorkspaceCommandErrorCodes.invalidRequest,
      );
    });

    test('advertises the additive negotiation capability', () {
      final capabilities =
          AgentCapabilities(displayName: 'Sanad Agent').toJson()['capabilities']
              as Map<String, dynamic>;
      expect(capabilities['workspace_file_read_v1'], isTrue);
    });

    test('keeps the Client contract fixture current', () async {
      // The Client decodes these exact replies; a protocol change that the
      // Client cannot read must fail here first.
      final contractTime = DateTime.utc(2026, 1, 2, 3, 4, 5);
      await File('$workspacePath/image.bin').writeAsBytes([0, 1, 2, 3]);
      final huge = await File('$workspacePath/huge.bin').open(
        mode: FileMode.write,
      );
      // The reader's admission ceiling plus one byte; the file stays sparse.
      await huge.truncate(10 * 1024 * 1024 + 1);
      await huge.close();
      for (final name in ['notes.txt', 'image.bin', 'huge.bin']) {
        File('$workspacePath/$name').setLastModifiedSync(contractTime);
      }

      final replies = {
        'text_page': await read({'limit': 1}),
        'binary': await read({'path': 'image.bin'}),
        'outside_workspace': await read({'path': '../outside.txt'}),
        'missing': await read({'path': 'nope.txt'}),
        'too_large': await read({'path': 'huge.bin'}),
        'stale_revision': await read({'expected_revision': 'stale'}),
      };
      Map<String, dynamic> normalized(Map<String, dynamic> envelope) {
        final payload = Map<String, dynamic>.from(envelope['payload'] as Map);
        payload['request_id'] = '<request_id>';
        if (payload['revision'] is String &&
            (payload['revision'] as String).isNotEmpty) {
          payload['revision'] = '<revision>';
        }
        return {'event': envelope['event'], 'payload': payload};
      }

      final document =
          '${const JsonEncoder.withIndent('  ').convert({
            'generated_by':
                'cd agent && UPDATE_CONTRACT=1 fvm dart test '
                'test/interfaces/platforms/sanad_gateway/handlers/'
                'workspace_command_handler_test.dart',
            'cases': replies.map(
              (name, envelope) => MapEntry(name, normalized(envelope)),
            ),
          })}\n';
      final fixture = File('test/fixtures/workspace_file_read_contract.json');
      if (Platform.environment['UPDATE_CONTRACT'] == '1') {
        fixture.writeAsStringSync(document);
        return;
      }
      expect(
        fixture.existsSync() ? fixture.readAsStringSync() : null,
        document,
        reason:
            'regenerate with UPDATE_CONTRACT=1: the Client reads this file '
            'as the Agent-to-Client read contract.',
      );
    });
  });

  group('browse_workspace_tree managed remote (cloud) caller', () {
    late Directory outside;
    late Directory other;
    late String outsideId;
    late String otherId;
    late WorkspaceCommandHandler treeHandler;
    var sequence = 0;

    setUp(() async {
      outside = Directory('${tempDir.path}-tree-host')..createSync();
      other = Directory('${tempDir.path}-tree-other')..createSync();
      File(p.join(outside.path, 'readme.md')).writeAsStringSync('x');
      outsideId =
          (await runtime.createWorkspace(path: outside.path))['id'] as String;
      otherId =
          (await runtime.createWorkspace(path: other.path))['id'] as String;
      treeHandler = WorkspaceCommandHandler(
        runtimeService: runtime,
        policyStore: policyStore,
        admission: admission,
        fileReader: WorkspaceFileContentReader(
          resolveTrustedRoot: (id) async => switch (id) {
            _ when id == outsideId => outside.path,
            _ when id == otherId => other.path,
            _ => null,
          },
          sessionWorkspaceId: (id) => switch (id) {
            'session-a' => outsideId,
            'session-b' => otherId,
            _ => null,
          },
          acceptedDeviceIds: () => {'device-a'},
          protectedRoots: () => const [],
        ),
      );
    });

    tearDown(() {
      for (final directory in [outside, other]) {
        if (directory.existsSync()) directory.deleteSync(recursive: true);
      }
    });

    String canonicalOutside() => outside.resolveSymbolicLinksSync();

    Map<String, dynamic> errorOf(Map<String, dynamic> envelope) {
      expect(envelope['event'], 'error');
      return Map<String, dynamic>.from(envelope['payload'] as Map);
    }

    Future<Map<String, dynamic>> tree(
      Map<String, dynamic> payload, {
      String envelopeDeviceId = 'device-a',
    }) {
      final requestId = 'req-tree-${sequence++}';
      return treeHandler.buildWorkspaceTreeEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.browseWorkspaceTree,
          payload: {
            'device_id': envelopeDeviceId,
            'managed_remote': true,
            'request_id': requestId,
            'session_id': 'session-a',
            'workspace_id': outsideId,
            'path': canonicalOutside(),
            CommandAuthority.payloadKey: CommandAuthority.owner.value,
            ...payload,
          },
        ),
      );
    }

    test('lists the bound session workspace outside the managed root', () async {
      final reply = await tree({});
      expect(reply['event'], CanonicalEventTypes.workspaceTree);
      final payload = Map<String, dynamic>.from(reply['payload'] as Map);
      expect(payload['path'], canonicalOutside());
      expect(payload['root_path'], canonicalOutside());
      expect(payload['parent_path'], isNull);
      final entries = (payload['entries'] as List).cast<Map>();
      expect(entries.map((entry) => entry['name']), contains('readme.md'));
      for (final entry in entries) {
        expect(p.isWithin(canonicalOutside(), entry['path'] as String), isTrue);
      }
    });

    test('refuses another device', () async {
      final reply = await tree({}, envelopeDeviceId: 'device-b');
      expect(errorOf(reply)['code'], DeviceControlErrorCodes.wrongDevice);
    });

    test('refuses another session workspace', () async {
      final reply = await tree({'session_id': 'session-b'});
      expect(
        errorOf(reply)['code'],
        WorkspaceFileReadErrorCode.wrongSession.wireValue,
      );
    });

    test('refuses a path outside the registered workspace', () async {
      final reply = await tree({'path': tempDir.path});
      expect(
        errorOf(reply)['code'],
        WorkspaceCommandErrorCodes.pathNotAllowed,
      );
    });

    test('refuses a link that leaves the workspace and hides it', () async {
      if (Platform.isWindows) return;
      final secret = Directory('${tempDir.path}-tree-secret')..createSync();
      addTearDown(() => secret.delete(recursive: true));
      Link(p.join(outside.path, 'escape')).createSync(secret.path);

      final reply = await tree({
        'path': p.join(canonicalOutside(), 'escape'),
      });
      expect(
        errorOf(reply)['code'],
        WorkspaceCommandErrorCodes.pathNotAllowed,
      );

      final listing = await tree({});
      final names = ((listing['payload'] as Map)['entries'] as List)
          .cast<Map>()
          .map((entry) => entry['name']);
      expect(names, isNot(contains('escape')));
    });

    test('refuses a request without a session', () async {
      final reply = await tree({'session_id': null});
      expect(
        errorOf(reply)['code'],
        WorkspaceFileReadErrorCode.callerNotAuthorized.wireValue,
      );
    });

    test('keeps listing a managed workspace without a bound session', () async {
      final managed = await runtime.describeWorkspace(workspacePath);
      final managedId = managed!['id'] as String;
      for (final sessionId in [null, 'session-b']) {
        final reply = await tree({
          'workspace_id': managedId,
          'path': workspacePath,
          'session_id': sessionId,
        });
        expect(reply['event'], CanonicalEventTypes.workspaceTree);
        final payload = Map<String, dynamic>.from(reply['payload'] as Map);
        expect(payload['workspace_id'], managedId);
      }
    });

    test('keeps the state home closed inside a bound workspace', () async {
      final parent = Directory('${tempDir.path}-tree-state-parent')
        ..createSync();
      final state = Directory(p.join(parent.path, 'state'))..createSync();
      addTearDown(() => parent.delete(recursive: true));
      final previousStateHome = getSanadStateHome();
      setSanadStateHomeOverride(state.path);
      addTearDown(() => setSanadStateHomeOverride(previousStateHome));
      File(p.join(parent.path, 'visible.txt')).writeAsStringSync('x');
      final parentId =
          (await runtime.createWorkspace(path: parent.path))['id'] as String;
      final stateId =
          (await runtime.createWorkspace(path: state.path))['id'] as String;
      final stateHandler = WorkspaceCommandHandler(
        runtimeService: runtime,
        policyStore: policyStore,
        admission: admission,
        fileReader: WorkspaceFileContentReader(
          resolveTrustedRoot: (id) async => switch (id) {
            _ when id == parentId => parent.path,
            _ when id == stateId => state.path,
            _ => null,
          },
          sessionWorkspaceId: (id) => switch (id) {
            'session-parent' => parentId,
            'session-state' => stateId,
            _ => null,
          },
          acceptedDeviceIds: () => {'device-a'},
          protectedRoots: () => const [],
        ),
      );
      Future<Map<String, dynamic>> stateTree({
        required String sessionId,
        required String workspaceId,
        required String path,
      }) => stateHandler.buildWorkspaceTreeEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.browseWorkspaceTree,
          payload: {
            'device_id': 'device-a',
            'managed_remote': true,
            'request_id': 'req-state-${sequence++}',
            'session_id': sessionId,
            'workspace_id': workspaceId,
            'path': path,
            CommandAuthority.payloadKey: CommandAuthority.owner.value,
          },
        ),
      );

      final canonicalParent = parent.resolveSymbolicLinksSync();
      final listing = await stateTree(
        sessionId: 'session-parent',
        workspaceId: parentId,
        path: canonicalParent,
      );
      expect(listing['event'], CanonicalEventTypes.workspaceTree);
      final names = ((listing['payload'] as Map)['entries'] as List)
          .cast<Map>()
          .map((entry) => entry['name']);
      expect(names, contains('visible.txt'));
      expect(names, isNot(contains('state')));

      final refusedEntry = await stateTree(
        sessionId: 'session-parent',
        workspaceId: parentId,
        path: p.join(canonicalParent, 'state'),
      );
      expect(
        errorOf(refusedEntry)['code'],
        WorkspaceCommandErrorCodes.pathNotAllowed,
      );

      final refusedRoot = await stateTree(
        sessionId: 'session-state',
        workspaceId: stateId,
        path: state.resolveSymbolicLinksSync(),
      );
      expect(
        errorOf(refusedRoot)['code'],
        WorkspaceCommandErrorCodes.pathNotAllowed,
      );
    });
  });
}

class _HardwareAuthManager extends AuthManager {
  _HardwareAuthManager() : super(secretStore: MemoryAgentSecretStore());

  @override
  String get hardwareId => 'device-a';
}
