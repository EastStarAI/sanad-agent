import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_oauth_service.dart';
import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:test/test.dart';

/// OAuth discovery and dynamic registration for a remote connector.
http.Client _oauthClient({bool discoveryFails = false}) =>
    MockClient((request) async {
      if (discoveryFails) return http.Response('unavailable', 500);
      if (request.url.path == '/.well-known/oauth-authorization-server') {
        return http.Response(
          jsonEncode({
            'authorization_endpoint': 'https://auth.example/authorize',
            'token_endpoint': 'https://auth.example/token',
            'registration_endpoint': 'https://auth.example/register',
          }),
          200,
        );
      }
      if (request.url.path == '/register') {
        return http.Response(jsonEncode({'client_id': 'registered-client'}), 200);
      }
      return http.Response('not found', 404);
    });

void main() {
  late Directory tempDir;

  setUp(() async {
    getIt.allowReassignment = true;
    tempDir = await Directory.systemTemp.createTemp('connector-commands');
    setSanadHomeOverride(tempDir.path);
    SessionManager.resetForTesting();
    getIt.registerSingleton<AuthManager>(AuthManager());
    getIt.registerSingleton<SessionManager>(SessionManager());
  });

  tearDown(() async {
    SessionManager.resetForTesting();
    setSanadHomeOverride(null);
    await tempDir.delete(recursive: true);
    await getIt.reset();
  });

  void registerRuntime({bool oauthDiscoveryFails = false}) {
    final oauthService = McpOAuthService(
      client: _oauthClient(discoveryFails: oauthDiscoveryFails),
    );
    addTearDown(oauthService.dispose);
    getIt.registerSingleton<LocalWorkspaceRuntimeService>(
      LocalWorkspaceRuntimeService(
        sanadHomePath: tempDir.path,
        currentWorkingDirectory: tempDir.path,
        mcpOAuthService: oauthService,
      ),
    );
  }

  Future<Map<String, dynamic>> send(
    String command,
    Map<String, dynamic> payload,
  ) async {
    final bridge = SanadProtocolBridge();
    Map<String, dynamic>? emitted;
    await bridge.handleCommand({
      'command': command,
      'payload': payload,
    }, (envelope) async => emitted = envelope);
    return emitted!;
  }

  Map<String, dynamic> entryNamed(
    Map<String, dynamic> envelope,
    String id,
  ) => (envelope['payload']['entries'] as List)
      .cast<Map<String, dynamic>>()
      .firstWhere((entry) => entry['id'] == id);

  test('lists the catalog with connection state and no secret material', () async {
    registerRuntime();

    final envelope = await send(CanonicalEventTypes.listConnectorCatalog, {
      'request_id': 'catalog-1',
    });

    expect(envelope['event'], CanonicalEventTypes.connectorCatalogList);
    expect(envelope['payload']['request_id'], 'catalog-1');
    expect(envelope['payload']['catalog_size'], 3);
    expect(envelope['payload']['skipped_entries'], 0);
    expect(
      (envelope['payload']['entries'] as List).map((entry) => entry['id']),
      ['azure-devops', 'deepwiki', 'linear'],
    );

    final linear = entryNamed(envelope, 'linear');
    expect(linear['connection_state'], 'not_connected');
    expect(linear['transport']['url'], 'https://mcp.linear.app/mcp');
    expect(linear['authorization']['kind'], 'oauth_dynamic_registration');
    expect(linear['source'], 'https://linear.app/docs/mcp');
    expect(linear['tool_selection_source'], 'all');
    expect(linear['tool_selection'], isEmpty);

    final deepwiki = entryNamed(envelope, 'deepwiki');
    expect(deepwiki['tool_selection'], {
      'include': ['read_wiki_*', 'ask_wiki_*'],
    });
    expect(deepwiki['tool_selection_source'], 'catalog');

    final serialized = jsonEncode(envelope);
    for (final forbidden in [
      'secret',
      'accessTokenRef',
      'refreshTokenRef',
      'Bearer',
      'mcp-secret://',
      '"config"',
    ]) {
      expect(
        serialized,
        isNot(contains(forbidden)),
        reason: 'the catalog list must not carry $forbidden',
      );
    }
  });

  test('connects a no-auth entry as one ordinary configuration under '
      'the Home', () async {
    registerRuntime();

    final envelope = await send(CanonicalEventTypes.connectConnector, {
      'request_id': 'connect-1',
      'entry_id': 'deepwiki',
      'scope': 'global',
    });

    expect(envelope['event'], CanonicalEventTypes.connectorConnected);
    expect(envelope['payload']['request_id'], 'connect-1');
    expect(envelope['payload']['entry_id'], 'deepwiki');
    expect(envelope['payload']['connector_name'], 'deepwiki');
    expect(envelope['payload']['connection_state'], 'connected');
    expect(envelope['payload']['authorization'], 'none');
    expect(envelope['payload']['tool_selection_source'], 'catalog');
    expect(envelope['payload']['tool_selection'], {
      'include': ['read_wiki_*', 'ask_wiki_*'],
    });
    // The response also carries the ordinary configuration the client can send
    // back through the existing MCP save path.
    final draft = envelope['payload']['config'] as Map<String, dynamic>;
    expect(draft['url'], 'https://mcp.deepwiki.com/mcp');
    expect(draft['authType'], 'none');

    // The configuration is an ordinary connector document in the Agent Home,
    // and the catalog default became its tool selection.
    final document = jsonDecode(
      await File('${tempDir.path}/mcp_config.json').readAsString(),
    ) as Map<String, dynamic>;
    final server = (document['mcpServers'] as Map)['deepwiki'] as Map;
    expect(server['url'], 'https://mcp.deepwiki.com/mcp');
    expect(server['transport'], 'streamableHttp');
    expect(server['authType'], 'none');
    expect(server['toolSelection'], {
      'include': ['read_wiki_*', 'ask_wiki_*'],
    });
    expect(
      server.keys.where(
        (key) => key.toString().toLowerCase().contains('secret'),
      ),
      isEmpty,
    );

    final listed = await send(CanonicalEventTypes.listConnectorCatalog, {});
    final deepwiki = entryNamed(listed, 'deepwiki');
    expect(deepwiki['connection_state'], 'connected');
    expect(deepwiki['installed_scope'], 'global');
    expect(deepwiki['tool_selection_source'], 'user');
  });

  test('a workspace-scoped connect stays under the Agent Home', () async {
    registerRuntime();

    final againstFolder = File('${tempDir.path}/mcp_config.json');
    final envelope = await send(CanonicalEventTypes.connectConnector, {
      'entry_id': 'deepwiki',
      'scope': 'workspace',
    });

    expect(envelope['event'], CanonicalEventTypes.connectorConnected);
    expect(envelope['payload']['connection_state'], 'connected');
    expect(againstFolder.existsSync(), isFalse);
    expect(Directory('${tempDir.path}/.sanad').existsSync(), isFalse);
    expect(
      Directory('${tempDir.path}/workspaces')
          .listSync()
          .whereType<Directory>(),
      isNotEmpty,
    );
  });

  test('connect needs a client for an entry the user must register', () async {
    registerRuntime();

    final envelope = await send(CanonicalEventTypes.connectConnector, {
      'request_id': 'connect-2',
      'entry_id': 'azure-devops',
      'scope': 'global',
    });

    expect(envelope['event'], 'error');
    expect(envelope['payload']['request_id'], 'connect-2');
    expect(
      envelope['payload']['code'],
      ConnectorCommandErrorCodes.clientRequired,
    );
    expect(envelope['payload']['message'], contains('client ID'));
    expect(File('${tempDir.path}/mcp_config.json').existsSync(), isFalse);
  });

  test('an unknown entry is refused without writing anything', () async {
    registerRuntime();

    final envelope = await send(CanonicalEventTypes.connectConnector, {
      'entry_id': 'not-a-connector',
      'scope': 'global',
    });

    expect(envelope['event'], 'error');
    expect(envelope['payload']['code'], ConnectorCommandErrorCodes.notFound);
    expect(File('${tempDir.path}/mcp_config.json').existsSync(), isFalse);
  });

  test('an OAuth entry starts the existing authorization flow', () async {
    registerRuntime();

    final envelope = await send(CanonicalEventTypes.connectConnector, {
      'request_id': 'connect-3',
      'entry_id': 'linear',
      'scope': 'global',
    });

    expect(envelope['event'], CanonicalEventTypes.connectorConnected);
    expect(envelope['payload']['connection_state'], 'authorization_required');
    expect(envelope['payload']['authorization'], 'oauth_dynamic_registration');
    final oauth = envelope['payload']['oauth'] as Map<String, dynamic>;
    expect(oauth['status'], 'authorization_required');
    expect(oauth['flow_id'], isNotEmpty);
    expect(
      Uri.parse(oauth['authorization_url'] as String).host,
      'auth.example',
    );
    expect(jsonEncode(oauth), isNot(contains('access_token')));
    // The authorization start carries the ordinary configuration that
    // `complete_mcp_oauth` expects, so no second model exists.
    final draft = envelope['payload']['config'] as Map<String, dynamic>;
    expect(draft['url'], 'https://mcp.linear.app/mcp');
    expect(draft['authType'], 'oauth');
    expect(
      draft.toString(),
      isNot(contains('accessTokenRef')),
      reason: 'a draft configuration never carries a secret reference',
    );
    // Authorization is not persisted before consent.
    expect(File('${tempDir.path}/mcp_config.json').existsSync(), isFalse);
  });

  test('a refused authorization start keeps the previous tool selection', () async {
    registerRuntime(oauthDiscoveryFails: true);
    await File('${tempDir.path}/mcp_config.json').writeAsString('''
{
  "mcpServers": {
    "linear": {
      "url": "https://mcp.linear.app/mcp",
      "transport": "streamableHttp",
      "authType": "oauth",
      "toolSelection": {"include": ["read_*"]}
    }
  }
}
''');
    final before = await File(
      '${tempDir.path}/mcp_config.json',
    ).readAsString();

    final envelope = await send(CanonicalEventTypes.connectConnector, {
      'entry_id': 'linear',
      'scope': 'global',
    });

    expect(envelope['event'], 'error');
    expect(
      envelope['payload']['code'],
      ConnectorCommandErrorCodes.authorizationUnavailable,
    );
    expect(
      await File('${tempDir.path}/mcp_config.json').readAsString(),
      before,
    );

    final listed = await send(CanonicalEventTypes.listConnectorCatalog, {});
    expect(entryNamed(listed, 'linear')['tool_selection'], {
      'include': ['read_*'],
    });
  });

  test('connect accepts device and workspace scope only', () async {
    registerRuntime();

    final envelope = await send(CanonicalEventTypes.connectConnector, {
      'entry_id': 'deepwiki',
      'scope': 'effective',
    });

    expect(envelope['event'], 'error');
    expect(
      envelope['payload']['code'],
      ConnectorCommandErrorCodes.scopeUnsupported,
    );
  });
}
