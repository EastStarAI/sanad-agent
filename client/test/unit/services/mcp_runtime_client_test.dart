import 'dart:async';

import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/mcp/data/mcp_runtime_client.dart';
import 'package:sanad_client/features/mcp/domain/models/connector_catalog_models.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_runtime_models.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_server_config.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../mocks/mock_socket_service.dart';

void main() {
  late FakeSanadSocketService socket;
  late FakeSanadSocketService cloudSocket;
  late DeviceConnectionCoordinator coordinator;
  late McpRuntimeClient client;

  setUp(() {
    socket = FakeSanadSocketService()..setConnected(true);
    cloudSocket = FakeSanadSocketService();
    coordinator = DeviceConnectionCoordinator(
      cloudSocketService: cloudSocket,
      localSocketService: socket,
      currentDeviceId: 'test-device-id',
    );
    client = McpRuntimeClient(
      connectionCoordinator: coordinator,
      defaultDevice: () => DeviceConfig(
        id: 'test-agent',
        name: 'Test agent',
        hardwareId: 'test-device-id',
        isOnline: true,
      ),
    );
  });

  tearDown(() {
    coordinator.dispose();
    cloudSocket.dispose();
    socket.dispose();
  });

  test('listServers requests MCP snapshot from local runtime', () async {
    final future = client.listServers(workspaceId: '/repo');
    await Future<void>.delayed(Duration.zero);

    expect(socket.capturedCommands.single['command'], 'list_mcp_servers');
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    expect(payload['workspace_id'], '/repo');

    socket.debugEmitEvent({
      'type': 'device_event',
      'event': 'mcp_servers_list',
      'payload': {
        'request_id': payload['request_id'],
        'workspace_id': '/repo',
        'global': {
          'scope': 'global',
          'document': {
            'mcpServers': {
              'github': {'url': 'https://example.com/mcp'},
            },
          },
          'servers': [
            {
              'name': 'github',
              'source': 'global',
              'config': {'name': 'github', 'url': 'https://example.com/mcp'},
            },
          ],
        },
        'workspace': {
          'scope': 'workspace',
          'document': {'mcpServers': {}},
          'servers': [],
        },
        'effective': {
          'scope': 'effective',
          'document': {
            'mcpServers': {
              'github': {'url': 'https://example.com/mcp'},
            },
          },
          'servers': [
            {
              'name': 'github',
              'source': 'global',
              'config': {'name': 'github', 'url': 'https://example.com/mcp'},
            },
          ],
        },
      },
    });

    final snapshot = await future;
    expect(snapshot.workspaceId, '/repo');
    expect(snapshot.effective.servers.single.name, 'github');
    expect(snapshot.effective.servers.single.config.serverUrl, 'https://example.com/mcp');
  });

  test('requires a real selected device instead of fabricating a local target', () async {
    final unresolvedClient = McpRuntimeClient(
      connectionCoordinator: coordinator,
    );

    await expectLater(
      unresolvedClient.listServers(),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          'Select a device before managing MCP servers.',
        ),
      ),
    );
    expect(socket.capturedCommands, isEmpty);
    expect(cloudSocket.capturedCommands, isEmpty);
  });

  test('saveServer sends runtime mutation command', () async {
    final future = client.saveServer(
      scope: McpConfigScope.workspace,
      workspaceId: '/repo',
      config: McpServerConfig(
        name: 'filesystem',
        authType: McpAuthType.none,
        command: 'npx',
        args: ['-y', '@modelcontextprotocol/server-filesystem'],
      ),
    );
    await Future<void>.delayed(Duration.zero);

    expect(socket.capturedCommands.single['command'], 'save_mcp_server');
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    expect(payload['scope'], 'workspace');
    expect((payload['config'] as Map<String, dynamic>)['name'], 'filesystem');

    socket.debugEmitEvent({
      'type': 'device_event',
      'event': 'mcp_server_saved',
      'payload': {
        'request_id': payload['request_id'],
        'workspace_id': '/repo',
        'global': {
          'scope': 'global',
          'document': {'mcpServers': {}},
          'servers': [],
        },
        'workspace': {
          'scope': 'workspace',
          'document': {
            'mcpServers': {
              'filesystem': {
                'command': 'npx',
              },
            },
          },
          'servers': [
            {
              'name': 'filesystem',
              'source': 'workspace',
              'config': {'name': 'filesystem', 'command': 'npx'},
            },
          ],
        },
        'effective': {
          'scope': 'effective',
          'document': {
            'mcpServers': {
              'filesystem': {
                'command': 'npx',
              },
            },
          },
          'servers': [
            {
              'name': 'filesystem',
              'source': 'workspace',
              'config': {'name': 'filesystem', 'command': 'npx'},
            },
          ],
        },
      },
    });

    final snapshot = await future;
    expect(snapshot.workspace.servers.single.name, 'filesystem');
  });


  test('lists the connector catalog as catalog metadata only', () async {
    final future = client.listConnectorCatalog();
    await Future<void>.delayed(Duration.zero);

    expect(socket.capturedCommands.single['command'], 'list_connector_catalog');
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    socket.debugEmitEvent({
      'type': 'device_event',
      'event': 'connector_catalog_list',
      'payload': {
        'request_id': payload['request_id'],
        'catalog_size': 1,
        'skipped_entries': 0,
        'entries': [
          {
            'id': 'linear',
            'name': 'Linear',
            'description': 'Search and update issues.',
            'category': 'project_management',
            'transport': {'kind': 'streamable_http', 'url': 'https://mcp.linear.app/mcp'},
            'authorization': {'kind': 'oauth_dynamic_registration'},
            'connection_state': 'connected',
            'tool_selection': {'include': ['read_*']},
            'tool_selection_source': 'catalog',
          },
        ],
      },
    });

    final catalog = await future;
    final entry = catalog.entries.single;
    expect(catalog.catalogSize, 1);
    expect(entry.outcomeGroup, ConnectorOutcomeGroup.workTracking);
    expect(entry.connectionState, ConnectorConnectionState.connected);
    expect(entry.authorization, ConnectorAuthorizationKind.dynamicRegistration);
    expect(entry.toolSelection.includes('read_issues'), isTrue);
    expect(entry.toolSelection.includes('create_issue'), isFalse);
  });

  test('connectConnector sends the entry and the public client id only', () async {
    final future = client.connectConnector(
      entryId: 'azure-devops',
      clientId: ' app-123 ',
    );
    await Future<void>.delayed(Duration.zero);

    final command = socket.capturedCommands.single;
    expect(command['command'], 'connect_connector');
    final payload = command['payload'] as Map<String, dynamic>;
    expect(payload['entry_id'], 'azure-devops');
    expect(payload['scope'], 'global');
    expect(payload['client_id'], 'app-123');
    expect(payload.containsKey('client_secret'), isFalse);

    socket.debugEmitEvent({
      'type': 'device_event',
      'event': 'connector_connected',
      'payload': {
        'request_id': payload['request_id'],
        'entry_id': 'azure-devops',
        'connection_state': 'authorization_required',
        'authorization': 'oauth_user_client',
        'oauth': {
          'flow_id': 'flow-1',
          'status': 'authorization_required',
          'authorization_url': 'https://login.example/authorize',
        },
        'config': {'name': 'azure-devops', 'url': 'https://mcp.dev.azure.com/'},
      },
    });

    final result = await future;
    expect(result.connectionState, ConnectorConnectionState.authorizationRequired);
    expect(result.oauth?['flow_id'], 'flow-1');
    expect(result.config['name'], 'azure-devops');
  });

  test('revokeConnectorAuthorization sends the entry only and reads the '
      'state after the write', () async {
    final future = client.revokeConnectorAuthorization(entryId: 'azure-devops');
    await Future<void>.delayed(Duration.zero);

    final command = socket.capturedCommands.single;
    expect(command['command'], 'revoke_connector_authorization');
    final payload = command['payload'] as Map<String, dynamic>;
    expect(payload['entry_id'], 'azure-devops');
    expect(payload['scope'], 'global');
    // Nothing about a credential travels with a revocation.
    expect(
      payload.keys.where(
        (key) => key.toString().contains('secret') || key.toString().contains('token'),
      ),
      isEmpty,
    );

    socket.debugEmitEvent({
      'type': 'device_event',
      'event': 'connector_authorization_revoked',
      'payload': {
        'request_id': payload['request_id'],
        'entry_id': 'azure-devops',
        'connection_state': 'authorization_required',
        'removed': ['access_token', 'refresh_token'],
        'snapshot': {'effective': {'servers': []}},
      },
    });

    final result = await future;
    expect(result.connectionState, ConnectorConnectionState.authorizationRequired);
    expect(result.removed, ['access_token', 'refresh_token']);
    expect(result.snapshot, isNotNull);
  });

  test('saveServer carries an explicit tool selection when one is given', () async {
    unawaited(
      client.saveServer(
        scope: McpConfigScope.global,
        config: McpServerConfig(
          name: 'linear',
          serverUrl: 'https://mcp.linear.app/mcp',
          disabledTools: const ['create_issue'],
        ),
        toolSelection: const ConnectorToolSelection(include: ['read_issues']),
      ),
    );
    await Future<void>.delayed(Duration.zero);

    final command = socket.capturedCommands.single;
    expect(command['command'], 'save_mcp_server');
    final payload = command['payload'] as Map<String, dynamic>;
    final config = payload['config'] as Map<String, dynamic>;
    expect(config['disabledTools'], ['create_issue']);
    expect(config['toolSelection'], {'include': ['read_issues']});
  });

  test('completeOAuth returns the resolved selection with the configuration', () async {
    unawaited(
      client.completeOAuth(
        flowId: 'flow-1',
        config: McpServerConfig(
          name: 'linear',
          serverUrl: 'https://mcp.linear.app/mcp',
        ),
        scope: McpConfigScope.global,
        toolSelection: const ConnectorToolSelection(include: ['read_issues']),
      ),
    );
    await Future<void>.delayed(Duration.zero);

    final command = socket.capturedCommands.single;
    expect(command['command'], 'complete_mcp_oauth');
    final payload = command['payload'] as Map<String, dynamic>;
    expect(payload['flow_id'], 'flow-1');
    expect(payload['scope'], 'global');
    final config = payload['config'] as Map<String, dynamic>;
    expect(config['name'], 'linear');
    expect(config['toolSelection'], {'include': ['read_issues']});
  });

  test('previewImport maps daemon response to typed draft models', () async {
    final future = client.previewImport(
      input: '{"mcpServers":{"demo":{"url":"https://example.test/mcp"}}}',
    );
    await Future<void>.delayed(Duration.zero);

    expect(socket.capturedCommands.single['command'], 'preview_mcp_import');
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    socket.debugEmitEvent({
      'type': 'device_event',
      'event': 'mcp_import_previewed',
      'payload': {
        'request_id': payload['request_id'],
        'servers': [
          {
            'name': 'demo',
            'config': {
              'url': 'https://example.test/mcp',
              'transport': 'auto',
              'authType': 'none',
            },
          },
        ],
        'warnings': ['normalized'],
        'unsupported_fields': ['demo.vendor'],
        'revision': 'abc123',
      },
    });

    final preview = await future;
    expect(preview.servers.single.config.serverUrl, 'https://example.test/mcp');
    expect(preview.warnings, ['normalized']);
    expect(preview.unsupportedFields, ['demo.vendor']);
    expect(preview.revision, 'abc123');
  });

  test('OAuth start returns only typed flow metadata', () async {
    final future = client.startOAuth(
      draft: McpServerConfig(
        name: 'oauth',
        serverUrl: 'https://example.test/mcp',
        authType: McpAuthType.oauth,
      ),
    );
    await Future<void>.delayed(Duration.zero);

    expect(socket.capturedCommands.single['command'], 'start_mcp_oauth');
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    socket.debugEmitEvent({
      'type': 'device_event',
      'event': 'mcp_oauth_started',
      'payload': {
        'request_id': payload['request_id'],
        'flow_id': 'flow-1',
        'status': 'authorization_required',
        'authorization_url': 'https://auth.example/authorize',
        'expires_at': '2026-08-09T12:00:00Z',
      },
    });

    final flow = await future;
    expect(flow.flowId, 'flow-1');
    expect(flow.status, McpOAuthStatus.authorizationRequired);
    expect(flow.authorizationUrl.toString(), 'https://auth.example/authorize');
  });

  test('inspectServer reads tool metadata from local runtime', () async {
    final future = client.inspectServer(serverName: 'github', scope: McpConfigScope.effective, workspaceId: '/repo');
    await Future<void>.delayed(Duration.zero);

    expect(socket.capturedCommands.single['command'], 'inspect_mcp_server');
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    expect(payload['server_name'], 'github');

    socket.debugEmitEvent({
      'type': 'device_event',
      'event': 'mcp_server_inspected',
      'payload': {
        'request_id': payload['request_id'],
        'name': 'github',
        'scope': 'effective',
        'workspace_id': '/repo',
        'success': true,
        'tools': [
          {
            'name': 'create_issue',
            'description': 'Create a GitHub issue',
            'input_schema': {'type': 'object'},
          },
        ],
      },
    });

    final inspection = await future;
    expect(inspection.success, isTrue);
    expect(inspection.tools.single.name, 'create_issue');
  });

  test('saveServer auto-confirms a cloud preview ticket', () async {
    cloudSocket.setConnected(true);
    final future = client.saveServer(
      device: DeviceConfig(
        id: 'cloud-device',
        name: 'Remote agent',
        hardwareId: 'other-hardware',
        isOnline: true,
      ),
      scope: McpConfigScope.global,
      config: McpServerConfig(
        name: 'docs',
        serverUrl: 'https://example.test/mcp',
      ),
    );
    await Future<void>.delayed(Duration.zero);

    var saveCommands = cloudSocket.capturedCommands.where((entry) => entry['command'] == 'save_mcp_server').toList();
    expect(saveCommands, hasLength(1));
    final previewPayload = saveCommands.single['payload'] as Map<String, dynamic>;
    cloudSocket.debugEmitEvent({
      'type': 'device_event',
      'event': 'mcp.server.save.preview',
      'payload': {
        'request_id': previewPayload['request_id'],
        'confirmation_token': 'ticket-1',
        'confirmation_fingerprint': 'fp-1',
      },
    });
    await Future<void>.delayed(Duration.zero);

    saveCommands = cloudSocket.capturedCommands.where((entry) => entry['command'] == 'save_mcp_server').toList();
    expect(saveCommands, hasLength(2));
    final confirmPayload = saveCommands.last['payload'] as Map<String, dynamic>;
    expect(confirmPayload['confirmation_token'], 'ticket-1');
    expect(confirmPayload['confirmation_fingerprint'], 'fp-1');
    cloudSocket.debugEmitEvent({
      'type': 'device_event',
      'event': 'mcp_server_saved',
      'payload': {
        'request_id': confirmPayload['request_id'],
        'global': {
          'scope': 'global',
          'document': {
            'mcpServers': {
              'docs': {'url': 'https://example.test/mcp'},
            },
          },
          'servers': [
            {
              'name': 'docs',
              'source': 'global',
              'config': {'name': 'docs', 'url': 'https://example.test/mcp'},
            },
          ],
        },
        'workspace': {
          'scope': 'workspace',
          'document': {'mcpServers': {}},
          'servers': [],
        },
        'effective': {
          'scope': 'effective',
          'document': {
            'mcpServers': {
              'docs': {'url': 'https://example.test/mcp'},
            },
          },
          'servers': [
            {
              'name': 'docs',
              'source': 'global',
              'config': {'name': 'docs', 'url': 'https://example.test/mcp'},
            },
          ],
        },
      },
    });

    final snapshot = await future;
    expect(snapshot.effective.servers.single.name, 'docs');
  });
}
