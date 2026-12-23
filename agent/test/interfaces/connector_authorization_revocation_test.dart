import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mcp_client/mcp_client.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_config_codec.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_oauth_service.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_secret_store.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/mcp/workspace_settings_home.dart';
import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:test/test.dart';

/// Task 546g — revoking a connector authorization clears its credentials and
/// drops its tools while its configuration stays.
void main() {
  late Directory tempDir;
  late McpSecretStore secrets;
  late String accessRef;
  late String refreshRef;
  late String clientSecretRef;

  setUp(() async {
    getIt.allowReassignment = true;
    tempDir = await Directory.systemTemp.createTemp('connector-revocation');
    setSanadHomeOverride(tempDir.path);
    SessionManager.resetForTesting();
    getIt.registerSingleton<AuthManager>(AuthManager());
    getIt.registerSingleton<SessionManager>(SessionManager());
    secrets = McpSecretStore(homeDirectoryPath: tempDir.path);
    accessRef = await secrets.put('access-token-value');
    refreshRef = await secrets.put('refresh-token-value');
    clientSecretRef = await secrets.put('client-secret-value');
  });

  tearDown(() async {
    SessionManager.resetForTesting();
    setSanadHomeOverride(null);
    await tempDir.delete(recursive: true);
    await getIt.reset();
  });

  void registerRuntime() {
    final oauthService = McpOAuthService(
      client: MockClient((request) async => http.Response('not found', 404)),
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

  /// A connector that already holds a complete authorized session.
  Future<void> seedConnectedConnector({bool withTokenUrl = true}) async {
    await File('${tempDir.path}/mcp_config.json').writeAsString(
      const JsonEncoder.withIndent('  ').convert({
        'mcpServers': {
          'azure-devops': {
            'description': 'Read work items.',
            'url': 'https://mcp.dev.azure.com/',
            'transport': 'streamableHttp',
            'authType': 'oauth',
            'oauth': {
              'clientId': 'app-1',
              'clientSecretRef': clientSecretRef,
              'accessTokenRef': accessRef,
              'refreshTokenRef': refreshRef,
              'authUrl': 'https://auth.example/authorize',
              if (withTokenUrl) 'tokenUrl': 'https://auth.example/token',
              'resourceUrl': 'https://mcp.dev.azure.com/',
              'grantedScopes': ['vso.work'],
              'resourceIndicatorsSupported': true,
              'tokenExpiry': '2027-01-01T00:00:00.000Z',
            },
            'toolSelection': {
              'include': ['wit_*'],
            },
            'disabledTools': ['wit_delete'],
          },
        },
      }),
    );
  }

  Future<Map<String, dynamic>> save(
    Map<String, dynamic> config, {
    Map<String, dynamic> secretMutations = const {},
  }) => send(CanonicalEventTypes.saveMcpServer, {
    'scope': 'global',
    'config': config,
    if (secretMutations.isNotEmpty) 'secrets': secretMutations,
  });

  Future<Map<String, dynamic>> storedServer([
    String name = 'azure-devops',
  ]) async {
    final document =
        jsonDecode(
              await File('${tempDir.path}/mcp_config.json').readAsString(),
            )
            as Map<String, dynamic>;
    return Map<String, dynamic>.from(
      (document['mcpServers'] as Map)[name] as Map,
    );
  }

  McpRuntimeManager toolCatalog() {
    final manager = _OAuthGatedRuntimeManager(
      store: SanadSettingsStore(homeDirectoryPath: tempDir.path),
      oauthService: McpOAuthService(
        client: MockClient((request) async => http.Response('not found', 404)),
      ),
    );
    addTearDown(manager.dispose);
    return manager;
  }

  Map<String, dynamic> entryFor(Map<String, dynamic> envelope, String id) =>
      (envelope['payload']['entries'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((entry) => entry['id'] == id);

  test('revocation clears credentials, drops tools, and keeps configuration '
      'without exposing a secret', () async {
    registerRuntime();
    await seedConnectedConnector();
    final catalog = toolCatalog();

    // Before revocation the connector contributes its tools.
    expect(
      (await catalog.listToolSpecs()).map((spec) => spec.name),
      ['mcp__azure-devops__wit_query'],
    );

    final before = await send(CanonicalEventTypes.listConnectorCatalog, {});
    final connected = entryFor(before, 'azure-devops');
    expect(connected['connection_state'], 'connected');
    expect(connected['granted_scopes'], ['vso.work']);
    // The exact redirect a provider with an exact-match requirement demands is
    // declared with the entry, so the surface can show it before sign-in.
    expect(connected['authorization']['redirect'], {
      'host': '127.0.0.1',
      'port': 27418,
      'uri': 'http://127.0.0.1:27418/callback',
    });

    final revoked = await send(
      CanonicalEventTypes.revokeConnectorAuthorization,
      {'request_id': 'revoke-1', 'entry_id': 'azure-devops', 'scope': 'global'},
    );

    expect(revoked['event'], CanonicalEventTypes.connectorAuthorizationRevoked);
    expect(revoked['payload']['request_id'], 'revoke-1');
    expect(revoked['payload']['entry_id'], 'azure-devops');
    expect(revoked['payload']['connection_state'], 'authorization_required');
    expect(
      (revoked['payload']['removed'] as List).toSet(),
      {'access_token', 'refresh_token', 'client_secret', 'granted_scopes'},
    );
    expect(
      jsonEncode(revoked),
      isNot(anyOf(
        contains('access-token-value'),
        contains('refresh-token-value'),
        contains('client-secret-value'),
        contains('mcp-secret://'),
      )),
      reason: 'a revocation response must not carry a credential',
    );

    // The three credentials are gone from the vault.
    expect(secrets.resolve(accessRef), isNull);
    expect(secrets.resolve(refreshRef), isNull);
    expect(secrets.resolve(clientSecretRef), isNull);

    // The configuration stays: one ordinary connector, same client identity,
    // endpoints, enablement, tool selection, and disabled tools.
    final document =
        jsonDecode(
              await File('${tempDir.path}/mcp_config.json').readAsString(),
            )
            as Map<String, dynamic>;
    final server = (document['mcpServers'] as Map)['azure-devops'] as Map;
    expect(server['url'], 'https://mcp.dev.azure.com/');
    expect(server['description'], 'Read work items.');
    expect(server['toolSelection'], {
      'include': ['wit_*'],
    });
    expect(server['disabledTools'], ['wit_delete']);
    final oauth = server['oauth'] as Map;
    expect(oauth['clientId'], 'app-1');
    expect(oauth['grantedScopes'], isNull);
    expect(oauth['tokenExpiry'], isNull);
    expect(
      server.keys.where(
        (key) => key.toString().toLowerCase().contains('ref'),
      ),
      isEmpty,
    );
    expect(oauth.keys.where((key) => key.toString().endsWith('Ref')), isEmpty);

    // The entry reads disconnected and its granted scopes are gone.
    final after = await send(CanonicalEventTypes.listConnectorCatalog, {});
    final disconnected = entryFor(after, 'azure-devops');
    expect(disconnected['connection_state'], 'authorization_required');
    expect(disconnected['granted_scopes'], isNull);
    expect(disconnected['installed_scope'], 'global');

    // And its tools left the model-facing catalog.
    expect(await catalog.listToolSpecs(), isEmpty);
  });

  test('revocation removes only the entry own references', () async {
    registerRuntime();
    await seedConnectedConnector();
    final keepRef = await secrets.put('keep-token-value');
    final unrelatedRef = await secrets.put('unrelated-token-value');
    final configFile = File('${tempDir.path}/mcp_config.json');
    final seeded =
        jsonDecode(await configFile.readAsString()) as Map<String, dynamic>;
    (seeded['mcpServers'] as Map)['github'] = {
      'url': 'https://api.github.test/mcp',
      'transport': 'streamableHttp',
      'authType': 'bearer',
      'bearerTokenRef': keepRef,
    };
    await configFile.writeAsString(jsonEncode(seeded));

    final revoked = await send(
      CanonicalEventTypes.revokeConnectorAuthorization,
      {'request_id': 'revoke-prune', 'entry_id': 'azure-devops', 'scope': 'global'},
    );

    expect(revoked['event'], CanonicalEventTypes.connectorAuthorizationRevoked);
    // The revoked entry's own references are gone ...
    expect(secrets.resolve(accessRef), isNull);
    expect(secrets.resolve(refreshRef), isNull);
    expect(secrets.resolve(clientSecretRef), isNull);
    // ... while another entry and an unreferenced leftover are untouched:
    // only the replaced entry's references were ever candidates.
    expect(secrets.resolve(keepRef), 'keep-token-value');
    expect(secrets.resolve(unrelatedRef), 'unrelated-token-value');
    final persisted =
        jsonDecode(await configFile.readAsString()) as Map<String, dynamic>;
    final servers = (persisted['mcpServers'] as Map).cast<String, dynamic>();
    expect(servers.keys, containsAll(['azure-devops', 'github']));
    expect(((servers['github'] as Map)['bearerTokenRef']), keepRef);
  });

  test('an unopened legacy project document keeps its reference and imports it '
      'later', () async {
    registerRuntime();
    await seedConnectedConnector();
    final pendingRef = await secrets.put('pending-workspace-token');

    // No Home document for this workspace yet: only the project folder holds
    // the legacy connector document that names [pendingRef]. Cleanup reads no
    // project folder, and that reference is not a candidate of the deleted
    // entry, so an unrelated deletion cannot reach it.
    final project = Directory('${tempDir.path}/project')..createSync();
    final legacy = File('${project.path}/.sanad/mcp_config.json')
      ..createSync(recursive: true);
    await legacy.writeAsString(
      jsonEncode({
        'mcpServers': {
          'old-workspace-server': {
            'url': 'https://old.test/mcp',
            'transport': 'streamableHttp',
            'authType': 'bearer',
            'bearerTokenRef': pendingRef,
          },
        },
      }),
    );

    final deleted = await send(CanonicalEventTypes.deleteMcpServer, {
      'request_id': 'delete-unrelated',
      'scope': 'global',
      'server_name': 'azure-devops',
    });

    expect(deleted['event'], CanonicalEventTypes.mcpServerDeleted);
    expect(secrets.resolve(pendingRef), 'pending-workspace-token');

    // The first read of that workspace imports the legacy document. The
    // reference still resolves, so the later import never finds it dangling.
    await WorkspaceSettingsHome(
      homeDirectoryPath: tempDir.path,
    ).migrate(project.path);
    final homeDocument = Directory('${tempDir.path}/workspaces')
        .listSync()
        .whereType<Directory>()
        .map((directory) => File('${directory.path}/mcp_config.json'))
        .firstWhere((file) => file.existsSync());
    expect(await homeDocument.readAsString(), contains(pendingRef));
    expect(secrets.resolve(pendingRef), 'pending-workspace-token');
  });

  test('deleting a connector keeps a reference another scope still names', () async {
    registerRuntime();
    await seedConnectedConnector();
    final keepRef = await secrets.put('keep-delete-token');
    final configFile = File('${tempDir.path}/mcp_config.json');
    final seeded =
        jsonDecode(await configFile.readAsString()) as Map<String, dynamic>;
    (seeded['mcpServers'] as Map)['github'] = {
      'url': 'https://api.github.test/mcp',
      'transport': 'streamableHttp',
      'authType': 'bearer',
      'bearerTokenRef': keepRef,
    };
    await configFile.writeAsString(jsonEncode(seeded));
    // A workspace entry names the same access-token reference, as a copied or
    // shared entry would: it is a candidate but is still owned.
    final workspaceDoc =
        File(
          '${tempDir.path}/workspaces/ws-shared/mcp_config.json',
        )..createSync(recursive: true);
    await workspaceDoc.writeAsString(
      jsonEncode({
        'mcpServers': {
          'copied': {
            'url': 'https://mcp.dev.azure.com/',
            'transport': 'streamableHttp',
            'authType': 'oauth',
            'oauth': {'accessTokenRef': accessRef},
          },
        },
      }),
    );

    final deleted = await send(CanonicalEventTypes.deleteMcpServer, {
      'request_id': 'delete-azure',
      'scope': 'global',
      'server_name': 'azure-devops',
    });

    expect(deleted['event'], CanonicalEventTypes.mcpServerDeleted);
    expect(
      secrets.resolve(accessRef),
      'access-token-value',
      reason: 'the workspace document still names it',
    );
    expect(secrets.resolve(refreshRef), isNull);
    expect(secrets.resolve(clientSecretRef), isNull);
    expect(secrets.resolve(keepRef), 'keep-delete-token');
    final persisted =
        jsonDecode(await configFile.readAsString()) as Map<String, dynamic>;
    final servers = (persisted['mcpServers'] as Map).cast<String, dynamic>();
    expect(servers.containsKey('azure-devops'), isFalse);
    expect(servers.containsKey('github'), isTrue);
  });

  test('deleting a stdio connector removes its own secret argument reference', () async {
    registerRuntime();
    await seedConnectedConnector();
    final secretArgRef = await secrets.put('stdio-secret-arg-value');
    final configFile = File('${tempDir.path}/mcp_config.json');
    final seeded =
        jsonDecode(await configFile.readAsString()) as Map<String, dynamic>;
    (seeded['mcpServers'] as Map)['local'] = {
      'command': 'node',
      'args': ['-e', 'placeholder'],
      'secretArgs': {'1': secretArgRef},
      'transport': 'stdio',
      'authType': 'none',
    };
    await configFile.writeAsString(jsonEncode(seeded));

    final deleted = await send(CanonicalEventTypes.deleteMcpServer, {
      'request_id': 'delete-local',
      'scope': 'global',
      'server_name': 'local',
    });

    expect(deleted['event'], CanonicalEventTypes.mcpServerDeleted);
    expect(secrets.resolve(secretArgRef), isNull);
  });

  test('cleanup reads workspace documents and never touches a managed '
      'workspace tree', () async {
    registerRuntime();
    await seedConnectedConnector();
    final workspaceRef = await secrets.put('workspace-doc-token');
    final workspaceDoc =
        File(
          '${tempDir.path}/workspaces/ws-settings/mcp_config.json',
        )..createSync(recursive: true);
    // No migration marker: the document is read exactly as stored.
    await workspaceDoc.writeAsString(
      jsonEncode({
        'mcpServers': {
          'docs': {
            'url': 'https://docs.test/mcp',
            'transport': 'streamableHttp',
            'authType': 'bearer',
            'bearerTokenRef': workspaceRef,
          },
          'copied': {
            'url': 'https://mcp.dev.azure.com/',
            'transport': 'streamableHttp',
            'authType': 'oauth',
            'oauth': {'accessTokenRef': accessRef},
          },
        },
      }),
    );
    final managedWorkspace = Directory(
      '${tempDir.path}/workspaces/managed-project',
    )..createSync(recursive: true);
    final notes = File('${managedWorkspace.path}/notes.txt')
      ..writeAsStringSync('managed workspace content');
    if (!Platform.isWindows) {
      Process.runSync('chmod', ['644', notes.path]);
      Link('${managedWorkspace.path}/linked.txt').createSync(workspaceDoc.path);
    }
    final notesModeBefore = notes.statSync().mode & 0x1ff;

    final revoked = await send(
      CanonicalEventTypes.revokeConnectorAuthorization,
      {'request_id': 'revoke-scan', 'entry_id': 'azure-devops', 'scope': 'global'},
    );

    expect(revoked['event'], CanonicalEventTypes.connectorAuthorizationRevoked);
    expect(secrets.resolve(workspaceRef), 'workspace-doc-token');
    expect(
      secrets.resolve(accessRef),
      'access-token-value',
      reason: 'the workspace document still names this candidate',
    );
    if (!Platform.isWindows) {
      expect(notes.statSync().mode & 0x1ff, notesModeBefore);
      expect(Link('${managedWorkspace.path}/linked.txt').existsSync(), isTrue);
    }
  });

  test('cleanup fails closed on a malformed or oversized workspace connector document', () async {
    registerRuntime();
    await seedConnectedConnector();
    // A second connector gives the second half its own candidates.
    final secondRef = await secrets.put('second-entry-token');
    final configFile = File('${tempDir.path}/mcp_config.json');
    final seeded =
        jsonDecode(await configFile.readAsString()) as Map<String, dynamic>;
    (seeded['mcpServers'] as Map)['github'] = {
      'url': 'https://api.github.test/mcp',
      'transport': 'streamableHttp',
      'authType': 'bearer',
      'bearerTokenRef': secondRef,
    };
    await configFile.writeAsString(jsonEncode(seeded));

    final malformed = File(
      '${tempDir.path}/workspaces/ws-bad/mcp_config.json',
    )..createSync(recursive: true);
    await malformed.writeAsString('{not valid json');

    final revoked = await send(
      CanonicalEventTypes.revokeConnectorAuthorization,
      {'request_id': 'revoke-bad-doc', 'entry_id': 'azure-devops', 'scope': 'global'},
    );

    expect(revoked['event'], CanonicalEventTypes.connectorAuthorizationRevoked);
    // An unreadable document means the surviving reference set is unknown, so
    // no candidate is deleted.
    expect(secrets.resolve(accessRef), 'access-token-value');
    expect(secrets.resolve(refreshRef), 'refresh-token-value');
    expect(secrets.resolve(clientSecretRef), 'client-secret-value');

    malformed.deleteSync();
    final oversized = File(
      '${tempDir.path}/workspaces/ws-big/mcp_config.json',
    )..createSync(recursive: true);
    await oversized.writeAsString(
      'x' * (SanadSettingsStore.maxReferencedDocumentBytes + 1),
    );

    final deleted = await send(CanonicalEventTypes.deleteMcpServer, {
      'request_id': 'delete-big-doc',
      'scope': 'global',
      'server_name': 'github',
    });

    expect(deleted['event'], CanonicalEventTypes.mcpServerDeleted);
    expect(secrets.resolve(secondRef), 'second-entry-token');
  });

  test('revocation is a typed failure for a connector with no stored '
      'authorization', () async {
    registerRuntime();

    final envelope = await send(
      CanonicalEventTypes.revokeConnectorAuthorization,
      {'request_id': 'revoke-2', 'entry_id': 'linear', 'scope': 'global'},
    );

    expect(envelope['event'], 'error');
    expect(envelope['payload']['request_id'], 'revoke-2');
    expect(envelope['payload']['code'], 'connector_authorization_missing');
    expect(File('${tempDir.path}/mcp_config.json').existsSync(), isFalse);
  });

  test('a tool save keeps the grant scopes and expiry the daemon recorded', () async {
    registerRuntime();
    await seedConnectedConnector();

    await send(CanonicalEventTypes.saveMcpServer, {
      'scope': 'global',
      'config': {
        'name': 'azure-devops',
        'url': 'https://mcp.dev.azure.com/',
        'transport': 'streamableHttp',
        'authType': 'oauth',
        'disabledTools': ['wit_delete', 'wit_create'],
      },
    });

    final document =
        jsonDecode(
              await File('${tempDir.path}/mcp_config.json').readAsString(),
            )
            as Map<String, dynamic>;
    final server = (document['mcpServers'] as Map)['azure-devops'] as Map;
    final oauth = server['oauth'] as Map;
    expect(oauth['grantedScopes'], ['vso.work']);
    expect(oauth['resourceIndicatorsSupported'], isTrue);
    expect(oauth['tokenExpiry'], '2027-01-01T00:00:00.000Z');
    expect(oauth['accessTokenRef'], accessRef);
    // The client identity and the endpoints are what makes a stored grant
    // renewable; a partial save that omits them must not erase them.
    expect(oauth['clientId'], 'app-1');
    expect(oauth['authUrl'], 'https://auth.example/authorize');
    expect(oauth['tokenUrl'], 'https://auth.example/token');
    expect(server['disabledTools'], ['wit_delete', 'wit_create']);
  });

  test('a save keeps stored credentials only while the connector identity '
      'is unchanged', () async {
    registerRuntime();
    const identity = {
      'name': 'azure-devops',
      'url': 'https://mcp.dev.azure.com/',
      'transport': 'streamableHttp',
      'authType': 'oauth',
    };
    final changes = <String, Map<String, dynamic>>{
      'resource address': {
        ...identity,
        'url': 'https://mcp.dev.azure.com/other',
      },
      'token address': {
        ...identity,
        'oauth': {'tokenUrl': 'https://auth.example/other-token'},
      },
      'transport': {...identity, 'transport': 'sse'},
      'sign-in kind': {...identity, 'authType': 'bearer'},
    };
    for (final change in changes.entries) {
      await seedConnectedConnector();
      final envelope = await save(
        change.value,
        secretMutations: change.key == 'sign-in kind'
            ? {'bearer_token': 'new-bearer'}
            : const {},
      );
      expect(envelope['event'], isNot('error'), reason: change.key);
      final oauth = (await storedServer())['oauth'] as Map? ?? const {};
      expect(oauth['accessTokenRef'], isNull, reason: change.key);
      expect(oauth['refreshTokenRef'], isNull, reason: change.key);
      expect(oauth['clientSecretRef'], isNull, reason: change.key);
      expect(oauth['clientId'], isNull, reason: change.key);
      expect(oauth['grantedScopes'], isNull, reason: change.key);
      expect(oauth['tokenExpiry'], isNull, reason: change.key);
      // A stated address is the draft's own; an omitted one is not inherited.
      expect(
        oauth['tokenUrl'],
        change.key == 'token address'
            ? 'https://auth.example/other-token'
            : isNull,
        reason: change.key,
      );
      // References no document names any more are removed from the vault.
      expect(secrets.resolve(accessRef), isNull, reason: change.key);
      expect(secrets.resolve(refreshRef), isNull, reason: change.key);
      expect(secrets.resolve(clientSecretRef), isNull, reason: change.key);
    }

    // A stored HTTPS connector is refused when the draft says HTTP.
    await seedConnectedConnector();
    final refused = await save({...identity, 'url': 'http://mcp.dev.azure.com/'});
    expect(refused['event'], 'error');
    final kept = await storedServer();
    expect(kept['url'], 'https://mcp.dev.azure.com/');
    expect((kept['oauth'] as Map)['accessTokenRef'], accessRef);
  });

  test('a new client ID and token address in the same save as a new address '
      'are kept', () async {
    registerRuntime();
    await seedConnectedConnector();
    final envelope = await save({
      'name': 'azure-devops',
      'url': 'https://mcp.dev.azure.com/other',
      'transport': 'streamableHttp',
      'authType': 'oauth',
      'oauth': {
        'clientId': 'app-2',
        'tokenUrl': 'https://auth.example/token-v2',
      },
    });
    expect(envelope['event'], isNot('error'));
    final oauth = (await storedServer())['oauth'] as Map;
    expect(oauth['clientId'], 'app-2');
    expect(oauth['tokenUrl'], 'https://auth.example/token-v2');
    expect(oauth['accessTokenRef'], isNull);
    expect(secrets.resolve(accessRef), isNull);
  });

  test('a completion with a newly discovered token address keeps the fresh '
      'grant', () async {
    registerRuntime();
    await seedConnectedConnector();
    final envelope = await save(
      {
        'name': 'azure-devops',
        'url': 'https://mcp.dev.azure.com/',
        'transport': 'streamableHttp',
        'authType': 'oauth',
        'oauth': {
          'clientId': 'app-1',
          'authUrl': 'https://auth.example/authorize',
          'tokenUrl': 'https://auth.example/token-v2',
          'grantedScopes': ['vso.work', 'vso.build'],
          'tokenEndpointAuthMethod': 'client_secret_post',
          'resourceIndicatorsSupported': true,
          'tokenExpiry': '2027-02-01T00:00:00.000Z',
        },
      },
      secretMutations: {
        'oauth': {
          'access_token': 'fresh-access',
          'refresh_token': 'fresh-refresh',
        },
      },
    );
    expect(envelope['event'], isNot('error'));
    final oauth = (await storedServer())['oauth'] as Map;
    expect(oauth['tokenUrl'], 'https://auth.example/token-v2');
    expect(oauth['grantedScopes'], ['vso.work', 'vso.build']);
    expect(oauth['tokenExpiry'], '2027-02-01T00:00:00.000Z');
    expect(oauth['accessTokenRef'], isNot(accessRef));
    expect(secrets.resolve(oauth['accessTokenRef'] as String), 'fresh-access');
  });

  test('a save refuses a pasted vault reference on an existing and a new '
      'name', () async {
    registerRuntime();
    await seedConnectedConnector();
    final drafts = {
      'azure-devops': {
        'oauth': {'accessTokenRef': accessRef},
      },
      'pasted-ref': {'oauthAccessTokenRef': accessRef},
    };
    for (final draft in drafts.entries) {
      final envelope = await save({
        'name': draft.key,
        'url': 'https://example.test/mcp',
        'transport': 'streamableHttp',
        'authType': 'oauth',
        ...draft.value,
      });
      expect(envelope['event'], 'error', reason: draft.key);
    }
    // Neither the stored connector nor its secret changed.
    final stored = (await storedServer())['oauth'] as Map;
    expect(stored['accessTokenRef'], accessRef);
    expect(secrets.resolve(accessRef), 'access-token-value');
    final document =
        jsonDecode(
              await File('${tempDir.path}/mcp_config.json').readAsString(),
            )
            as Map<String, dynamic>;
    expect((document['mcpServers'] as Map).containsKey('pasted-ref'), isFalse);
  });

  test('an explicitly null token address detaches the stored credentials',
      () async {
    registerRuntime();
    await seedConnectedConnector();
    final envelope = await save({
      'name': 'azure-devops',
      'url': 'https://mcp.dev.azure.com/',
      'transport': 'streamableHttp',
      'authType': 'oauth',
      'oauth': {'tokenUrl': null},
    });
    expect(envelope['event'], isNot('error'));
    final oauth = (await storedServer())['oauth'] as Map? ?? const {};
    expect(oauth['tokenUrl'], isNull);
    expect(oauth['accessTokenRef'], isNull);
    expect(oauth['grantedScopes'], isNull);
    expect(secrets.resolve(accessRef), isNull);
  });

  test('a parsed token endpoint change never inherits the old grant', () async {
    registerRuntime();
    await seedConnectedConnector(withTokenUrl: false);
    final envelope = await save({
      'name': 'azure-devops',
      'url': 'https://mcp.dev.azure.com/',
      'transport': 'streamableHttp',
      'authType': 'oauth',
      'oauthTokenUrl': null,
      'oauth': {'tokenUrl': 'https://auth.example/token'},
    });
    expect(envelope['event'], isNot('error'));
    final oauth = (await storedServer())['oauth'] as Map;
    expect(oauth['tokenUrl'], 'https://auth.example/token');
    expect(oauth['refreshTokenRef'], isNull);
    expect(oauth['clientSecretRef'], isNull);
    expect(oauth['accessTokenRef'], isNull);
  });

  test('stated legacy OAuth settings are not replaced by stored defaults', () async {
    registerRuntime();
    await seedConnectedConnector();
    final envelope = await save({
      'name': 'azure-devops',
      'url': 'https://mcp.dev.azure.com/',
      'transport': 'streamableHttp',
      'authType': 'oauth',
      'oauthClientId': 'app-2',
      'oauth': {'authorizationUrl': 'https://auth.example/authorize-v2'},
    });
    expect(envelope['event'], isNot('error'));
    final oauth = (await storedServer())['oauth'] as Map;
    expect(oauth['clientId'], 'app-2');
    expect(oauth['authUrl'], 'https://auth.example/authorize-v2');
  });

  test('an exported connector previews and saves back under the ref-free '
      'rule', () async {
    registerRuntime();
    await seedConnectedConnector();
    final store = SanadSettingsStore(homeDirectoryPath: tempDir.path);
    const codec = McpConfigCodec();
    final exported = codec.exportServers(await store.readUserMcpServers());
    expect(exported, isNot(contains('mcp-secret://')));
    final preview = codec.previewImport(exported);
    final envelope = await save({
      'name': 'azure-devops',
      ...preview.servers.single.toConfigJson(),
    });
    expect(envelope['event'], isNot('error'));
    final oauth = (await storedServer())['oauth'] as Map;
    expect(oauth['clientId'], 'app-1');
    expect(oauth['accessTokenRef'], accessRef);
  });

  test('reauthorizing a connected entry reuses the stored client instead of '
      'asking for it again', () async {
    registerRuntime();
    await seedConnectedConnector();
    // The authorization server is unreachable, so the connect reports a
    // bounded failure — but only after it resolved the stored identity without
    // a supplied client id, which is the behavior under test.
    final envelope = await send(CanonicalEventTypes.connectConnector, {
      'request_id': 'connect-reauth',
      'entry_id': 'azure-devops',
      'scope': 'global',
    });

    expect(envelope['event'], 'error');
    expect(
      envelope['payload']['code'],
      isNot('connector_client_required'),
      reason: 'the stored client identity is reused, so no prompt is needed',
    );
    // A failed reauthorization writes nothing.
    final document =
        jsonDecode(
              await File('${tempDir.path}/mcp_config.json').readAsString(),
            )
            as Map<String, dynamic>;
    expect(
      ((document['mcpServers'] as Map)['azure-devops'] as Map)['oauth']
          as Map,
      containsPair('accessTokenRef', accessRef),
    );
  });

  test('a partial save keeps the per-server protocolEra override', () async {
    registerRuntime();
    await send(CanonicalEventTypes.saveMcpServer, {
      'scope': 'global',
      'config': {
        'name': 'legacy-server',
        'url': 'https://mcp.dev.azure.com/',
        'transport': 'streamableHttp',
        'authType': 'none',
        'protocolEra': 'legacy',
      },
    });

    await send(CanonicalEventTypes.saveMcpServer, {
      'scope': 'global',
      'config': {
        'name': 'legacy-server',
        'url': 'https://mcp.dev.azure.com/',
        'transport': 'streamableHttp',
        'authType': 'none',
        'disabledTools': ['wit_delete'],
      },
    });

    final document =
        jsonDecode(
              await File('${tempDir.path}/mcp_config.json').readAsString(),
            )
            as Map<String, dynamic>;
    final server = (document['mcpServers'] as Map)['legacy-server'] as Map;
    expect(server['protocolEra'], 'legacy');
    expect(server['disabledTools'], ['wit_delete']);
  });

  test('a save rejects an unknown protocolEra without writing', () async {
    registerRuntime();

    final envelope = await send(CanonicalEventTypes.saveMcpServer, {
      'request_id': 'save-bad-era',
      'scope': 'global',
      'config': {
        'name': 'bad-era',
        'url': 'https://example.test/mcp',
        'transport': 'streamableHttp',
        'authType': 'none',
        'protocolEra': 'sometimes',
      },
    });

    expect(envelope['event'], 'error');
    expect(File('${tempDir.path}/mcp_config.json').existsSync(), isFalse);
  });

  test('revocation and deletion forget the connector on the runtime manager', () async {
    final manager = _RecordingForgetManager(
      settingsStore: SanadSettingsStore(homeDirectoryPath: tempDir.path),
    );
    addTearDown(manager.dispose);
    final oauthService = McpOAuthService(
      client: MockClient((request) async => http.Response('not found', 404)),
    );
    addTearDown(oauthService.dispose);
    getIt.registerSingleton<LocalWorkspaceRuntimeService>(
      LocalWorkspaceRuntimeService(
        sanadHomePath: tempDir.path,
        currentWorkingDirectory: tempDir.path,
        mcpOAuthService: oauthService,
        mcpRuntimeManager: manager,
      ),
    );
    await seedConnectedConnector();

    final revoked = await send(
      CanonicalEventTypes.revokeConnectorAuthorization,
      {'request_id': 'revoke-forget', 'entry_id': 'azure-devops', 'scope': 'global'},
    );
    expect(revoked['event'], CanonicalEventTypes.connectorAuthorizationRevoked);
    expect(manager.forgotten, ['azure-devops']);

    final deleted = await send(CanonicalEventTypes.deleteMcpServer, {
      'request_id': 'delete-forget',
      'scope': 'global',
      'server_name': 'azure-devops',
    });
    expect(deleted['event'], CanonicalEventTypes.mcpServerDeleted);
    expect(manager.forgotten, ['azure-devops', 'azure-devops']);
  });
}

/// A runtime manager whose connector can only connect while it holds an OAuth
/// session, like the daemon against a provider that revoked the grant.
class _OAuthGatedRuntimeManager extends McpRuntimeManager {
  _OAuthGatedRuntimeManager({
    required this.store,
    required super.oauthService,
  }) : super(settingsStore: store);

  final SanadSettingsStore store;

  @override
  Future<List<McpServerConfig>> listServers({String? workspacePath}) =>
      store.readEffectiveMcpServers();

  @override
  Future<({dynamic client, String? error})> connectToClient(
    McpServerConfig config, {
    Map<String, String>? resolvedHeaders,
    Map<String, String>? resolvedEnvironment,
  }) async {
    if (!config.hasConfiguredOAuth) {
      return (client: null, error: '401 Unauthorized');
    }
    return (client: _FakeMcpClient(), error: null);
  }

  @override
  Future<void> disconnectClient(dynamic client) async {}
}

class _FakeMcpClient {
  Future<List<Tool>> listTools() async => [
    Tool(
      name: 'wit_query',
      description: 'Query work items.',
      inputSchema: {'type': 'object'},
    ),
  ];
}

class _RecordingForgetManager extends McpRuntimeManager {
  _RecordingForgetManager({required super.settingsStore});

  final List<String> forgotten = [];

  @override
  Future<void> forgetServer(String serverName) async {
    forgotten.add(serverName);
    await super.forgetServer(serverName);
  }
}
