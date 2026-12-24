import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sanad_agent/capabilities/mcp/catalog/connector_catalog.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_oauth_service.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/workspace_connector_coordinator.dart';
import 'package:test/test.dart';

/// OAuth discovery and dynamic registration for a remote connector.
///
/// [calls] records the provider endpoints the daemon reached, so a test can
/// prove a path was taken without reading the flow snapshot alone.
http.Client _oauthClient({
  bool discoveryFails = false,
  bool advertisesRegistration = true,
  List<String>? calls,
}) => MockClient((request) async {
      calls?.add(request.url.path);
      if (discoveryFails) return http.Response('unavailable', 500);
      if (request.url.path == '/.well-known/oauth-authorization-server') {
        return http.Response(
          jsonEncode({
            'authorization_endpoint': 'https://auth.example/authorize',
            'token_endpoint': 'https://auth.example/token',
            if (advertisesRegistration)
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

  void registerRuntime({
    bool oauthDiscoveryFails = false,
    bool advertisesRegistration = true,
    List<String>? oauthCalls,
  }) {
    final oauthService = McpOAuthService(
      client: _oauthClient(
        discoveryFails: oauthDiscoveryFails,
        advertisesRegistration: advertisesRegistration,
        calls: oauthCalls,
      ),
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
    expect(envelope['payload']['catalog_size'], 67);
    final catalogIds = (envelope['payload']['entries'] as List)
        .map((entry) => entry['id'])
        .cast<String>()
        .toList();
    expect(catalogIds, hasLength(67));
    expect(catalogIds.toSet(), hasLength(67));
    expect(catalogIds.first, 'airtable');
    expect(catalogIds.last, 'wordpress-com');
    expect(
      catalogIds,
      containsAll(['linear', 'deepwiki', 'figma', 'asana', 'notion']),
    );
    expect(catalogIds, isNot(contains('n8n-official')));
    expect(catalogIds, isNot(contains('unreal-engine')));
    expect(entryNamed(envelope, 'notion')['rank'], 1);

    final figma = entryNamed(envelope, 'figma');
    expect(figma['connection_state'], 'not_connected');
    expect(figma['transport']['url'], 'https://mcp.figma.com/mcp');
    expect(figma['authorization']['kind'], 'oauth_dynamic_registration');
    expect(figma['authorization']['registration'], {
      'client_name': 'Claude Code',
      'token_endpoint_auth_method': 'client_secret_post',
    });
    expect(figma['scopes'], ['mcp:connect']);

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
    // The only place the word "secret" may appear is the requirement flag, and
    // a flag is a boolean: no row carries a value or a reference.
    for (final entry
        in (envelope['payload']['entries'] as List).cast<Map<String, dynamic>>()) {
      final authorization = entry['authorization'] as Map;
      expect(authorization.containsKey('client_secret'), isFalse);
      if (authorization['requires_client_secret'] case final value?) {
        expect(value, isA<bool>());
      }
    }
  });

  test('a user-supplied-required entry declares the exact redirect it accepts', () async {
    registerRuntime();

    final listed = await send(CanonicalEventTypes.listConnectorCatalog, {});
    final azure = entryNamed(listed, 'azure-devops');
    expect(azure['authorization']['kind'], 'oauth_user_client');
    // The surface can show the exact value a user must register, before any
    // sign-in is attempted.
    expect(azure['authorization']['redirect'], {
      'host': '127.0.0.1',
      'port': 27418,
      'uri': 'http://127.0.0.1:27418/callback',
    });
    final linear = entryNamed(listed, 'linear');
    expect(
      (linear['authorization'] as Map).containsKey('redirect'),
      isFalse,
      reason: 'a provider that registers dynamically pins no redirect',
    );
  });

  test('a secret-requiring entry declares the requirement in its row', () async {
    registerRuntime();

    final listed = await send(CanonicalEventTypes.listConnectorCatalog, {});
    final drive = entryNamed(listed, 'googledrive');
    expect(drive['authorization']['kind'], 'oauth_user_client');
    expect(drive['authorization']['requires_client_secret'], isTrue);
    expect(
      (drive['authorization'] as Map).containsKey('client_secret'),
      isFalse,
      reason: 'the row carries the requirement, never a value',
    );
    expect(drive['authorization']['redirect'], {
      'host': '127.0.0.1',
      'port': 27419,
      'uri': 'http://127.0.0.1:27419/callback',
    });

    final gmail = entryNamed(listed, 'gmail');
    expect(gmail['authorization']['kind'], 'oauth_user_client');
    expect(gmail['authorization']['requires_client_secret'], isTrue);
    expect(gmail['authorization']['redirect'], {
      'host': '127.0.0.1',
      'port': 27420,
      'uri': 'http://127.0.0.1:27420/callback',
    });
  });

  test('connecting with a supplied client starts the flow on that path', () async {
    // Azure DevOps advertises no dynamic registration, so the supplied client
    // is the identity that authorizes the flow.
    registerRuntime(advertisesRegistration: false);

    // The declared 27418 port is what the provider accepts; a connect on a
    // free machine reports that exact address in the flow.
    final envelope = await send(CanonicalEventTypes.connectConnector, {
      'request_id': 'connect-supplied',
      'entry_id': 'azure-devops',
      'scope': 'global',
      'client_id': 'app-1',
    });

    expect(envelope['event'], CanonicalEventTypes.connectorConnected);
    expect(envelope['payload']['authorization'], 'oauth_user_client');
    final oauth = envelope['payload']['oauth'] as Map<String, dynamic>;
    expect(oauth['client_path'], 'user_supplied');
    expect(oauth['redirect_uri'], 'http://127.0.0.1:27418/callback');
    expect(
      Uri.parse(oauth['authorization_url'] as String)
          .queryParameters['client_id'],
      'app-1',
    );
    // The draft configuration the client returns to `complete_mcp_oauth`
    // carries no client identity: the completion stores the one the daemon
    // authorized with.
    final draft = envelope['payload']['config'] as Map<String, dynamic>;
    expect(draft.containsKey('oauth'), isFalse);
  });

  test('a pinned redirect the machine cannot open is reported with the exact '
      'expected address', () async {
    final occupied = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final coordinator = _pinnedConnectorCoordinator(
      tempDir: tempDir,
      port: occupied.port,
    );
    addTearDown(occupied.close);

    await expectLater(
      coordinator.connect(
        entryId: 'pinned-provider',
        scope: 'global',
        clientId: 'app-1',
      ),
      throwsA(
        isA<ConnectorCommandException>()
            .having(
              (error) => error.code,
              'code',
              ConnectorCommandErrorCodes.redirectMismatch,
            )
            .having(
              (error) => error.message,
              'message',
              contains('http://127.0.0.1:${occupied.port}/callback'),
            ),
      ),
    );
    expect(File('${tempDir.path}/mcp_config.json').existsSync(), isFalse);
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
    // Linear's entry declares no offline capability, so its authorization
    // request gains no parameter it did not have before.
    expect(
      Uri.parse(
        oauth['authorization_url'] as String,
      ).queryParameters.containsKey('access_type'),
      isFalse,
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

  test('a stored client wins over an advertised registration', () async {
    // Linear advertises dynamic registration, so a stored client is the case
    // that proves the locked order: the configuration already names an
    // identity, and registering a new one would silently discard it.
    final oauthCalls = <String>[];
    registerRuntime(oauthCalls: oauthCalls);
    await File('${tempDir.path}/mcp_config.json').writeAsString('''
{
  "mcpServers": {
    "linear": {
      "url": "https://mcp.linear.app/mcp",
      "transport": "streamableHttp",
      "authType": "oauth",
      "oauth": {"clientId": "stored-client"}
    }
  }
}
''');

    final envelope = await send(CanonicalEventTypes.connectConnector, {
      'request_id': 'connect-reauth-registration',
      'entry_id': 'linear',
      'scope': 'global',
    });

    expect(envelope['event'], CanonicalEventTypes.connectorConnected);
    final oauth = envelope['payload']['oauth'] as Map<String, dynamic>;
    expect(oauth['client_path'], 'configured');
    expect(oauthCalls, isNot(contains('/register')));
    expect(
      Uri.parse(oauth['authorization_url'] as String)
          .queryParameters['client_id'],
      'stored-client',
    );
    // The draft the client returns to `complete_mcp_oauth` repeats the identity
    // the stored configuration already holds.
    expect(
      ((envelope['payload']['config'] as Map<String, dynamic>)['oauth']
          as Map)['clientId'],
      'stored-client',
    );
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

/// A connector coordinator whose catalog declares a provider that accepts one
/// exact loopback redirect, for the pinned-port failure path.
WorkspaceConnectorCoordinator _pinnedConnectorCoordinator({
  required Directory tempDir,
  required int port,
}) {
  final oauthService = McpOAuthService(
    client: MockClient((request) async => http.Response('not found', 404)),
  );
  addTearDown(oauthService.dispose);
  final settingsStore = SanadSettingsStore(homeDirectoryPath: tempDir.path);
  final mcpCoordinator = WorkspaceMcpCoordinator(
    getSanadHome: () => tempDir.path,
    getCurrentWorkspacePath: () => tempDir.path,
    getWorkspaceRecordById: (_) => null,
    resolveWorkspacePathById: (_) async => null,
    resolveWorkspacePath: (_) async => null,
    readStoredWorkspaces: () async => const [],
    mcpRuntimeManager: McpRuntimeManager(
      settingsStore: settingsStore,
      oauthService: oauthService,
    ),
    mcpOAuthService: oauthService,
  );
  final catalog = ConnectorCatalog.fromDocuments([
    ConnectorCatalogDocument(
      name: 'pinned-provider.json',
      contents: jsonEncode({
        'schema_version': 1,
        'id': 'pinned-provider',
        'name': 'Pinned provider',
        'description': 'A provider that accepts one exact redirect.',
        'category': 'developer_tools',
        'transport': {'kind': 'streamable_http', 'url': 'https://mcp.pinned.test/'},
        'authorization': {
          'kind': 'oauth_user_client',
          'setup_note': 'Create an app and register the redirect shown here.',
          'redirect': {'host': '127.0.0.1', 'port': port},
        },
        'source': 'https://pinned.test/docs',
      }),
    ),
  ]);
  expect(catalog.skips, isEmpty);
  return WorkspaceConnectorCoordinator(
    getSanadHome: () => tempDir.path,
    getCurrentWorkspacePath: () => tempDir.path,
    getWorkspaceRecordById: (_) => null,
    resolveWorkspacePathById: (_) async => null,
    resolveWorkspacePath: (_) async => null,
    mcpCoordinator: mcpCoordinator,
    catalog: catalog,
  );
}
