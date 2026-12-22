import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:logging/logging.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_oauth_service.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:test/test.dart';

/// The user-supplied client secret of a catalog connector.
///
/// A provider with no dynamic registration and no public-client mode (Google's
/// hosted MCP endpoints) cannot authorize without the secret issued beside the
/// client ID. These tests prove the whole path: the requirement is enforced
/// before any network call, the value reaches the Agent vault, and it appears
/// in no snapshot, export, advanced document, log line, or failure message.
void main() {
  /// A value that is unmistakable if it ever leaks into a projection.
  const secret = 'gocspx-CLIENT-SECRET-CANARY-1234';

  late Directory tempDir;
  late List<LogRecord> records;
  late Map<String, String> tokenBody;
  late bool issueRefreshToken;

  setUp(() async {
    getIt.allowReassignment = true;
    tempDir = await Directory.systemTemp.createTemp('connector-secret');
    setSanadHomeOverride(tempDir.path);
    SessionManager.resetForTesting();
    getIt.registerSingleton<AuthManager>(AuthManager());
    getIt.registerSingleton<SessionManager>(SessionManager());
    tokenBody = <String, String>{};
    issueRefreshToken = true;
    records = <LogRecord>[];
    Logger.root.level = Level.ALL;
    Logger.root.onRecord.listen(records.add);
  });

  tearDown(() async {
    SessionManager.resetForTesting();
    setSanadHomeOverride(null);
    await tempDir.delete(recursive: true);
    await getIt.reset();
  });

  /// Discovery for a provider that registers no clients dynamically.
  ///
  /// [advertisesResource] publishes the RFC 8707 resource identifier the way a
  /// server that implements resource indicators does; Google publishes none.
  void registerRuntime({bool advertisesResource = false}) {
    final oauthService = McpOAuthService(
      client: MockClient((request) async {
        if (request.url.path == '/.well-known/oauth-protected-resource') {
          return http.Response('{}', 404);
        }
        if (request.url.path == '/.well-known/oauth-authorization-server') {
          return http.Response(
            jsonEncode({
              'authorization_endpoint': 'https://auth.example/authorize',
              'token_endpoint': 'https://auth.example/token',
              'token_endpoint_auth_methods_supported': [
                'client_secret_post',
                'client_secret_basic',
              ],
              if (advertisesResource) 'resource': 'https://auth.example/mcp',
            }),
            200,
          );
        }
        if (request.url.path == '/token') {
          tokenBody = Uri.splitQueryString(request.body);
          return http.Response(
            jsonEncode({
              'access_token': 'access-token-value',
              if (issueRefreshToken)
                'refresh_token': 'refresh-token-value',
              'expires_in': 3600,
              'scope': 'https://www.googleapis.com/auth/drive.file',
            }),
            200,
          );
        }
        return http.Response('not found', 404);
      }),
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

  Map<String, dynamic> oauthOf(Map<String, dynamic> envelope) =>
      envelope['payload']['oauth'] as Map<String, dynamic>;

  /// Drives the loopback callback the way a browser would, then waits for the
  /// daemon to finish the token exchange.
  Future<void> approve(Map<String, dynamic> started) async {
    final authorization = Uri.parse(
      started['authorization_url'] as String,
    );
    final callback = Uri.parse(authorization.queryParameters['redirect_uri']!);
    final response = await HttpClient()
        .getUrl(
          callback.replace(
            queryParameters: {
              'code': 'approval-code',
              'state': authorization.queryParameters['state']!,
            },
          ),
        )
        .then((request) => request.close());
    await response.drain<void>();

    final flowId = started['flow_id'] as String;
    for (var attempt = 0; attempt < 100; attempt++) {
      final status = await send(CanonicalEventTypes.getMcpOAuthStatus, {
        'flow_id': flowId,
      });
      if (status['payload']['status'] == 'approved') return;
      if (status['payload']['status'] != 'pending') {
        fail('Authorization ended as ${status['payload']['status']}.');
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    fail('Authorization did not complete.');
  }

  test('a declared client secret is required before any network call', () async {
    registerRuntime();

    final envelope = await send(CanonicalEventTypes.connectConnector, {
      'request_id': 'connect-secret-1',
      'entry_id': 'googledrive',
      'scope': 'global',
      'client_id': 'client-1',
    });

    expect(envelope['event'], 'error');
    expect(envelope['payload']['code'], 'connector_client_secret_required');
    expect(envelope['payload']['message'], contains('client secret'));
    expect(File('${tempDir.path}/mcp_config.json').existsSync(), isFalse);
  });

  test('the secret is sent to the provider and never echoed back', () async {
    registerRuntime();

    final envelope = await send(CanonicalEventTypes.connectConnector, {
      'request_id': 'connect-secret-2',
      'entry_id': 'googledrive',
      'scope': 'global',
      'client_id': 'client-1',
      'client_secret': secret,
    });

    expect(envelope['event'], CanonicalEventTypes.connectorConnected);
    final oauth = oauthOf(envelope);
    expect(oauth['client_path'], 'user_supplied');
    expect(oauth['redirect_uri'], 'http://127.0.0.1:27419/callback');
    // The start result is a projection: it carries the redirect and the path,
    // never the identity material that produced them.
    expect(jsonEncode(envelope), isNot(contains(secret)));
    expect(jsonEncode(envelope), isNot(contains('client_secret')));
    // Google issues a refresh token only for an offline grant, and the Drive
    // entry is the one that declares the capability.
    expect(
      Uri.parse(oauth['authorization_url'] as String)
          .queryParameters['access_type'],
      'offline',
    );
  });

  test(
    'an approved flow stores the secret in the vault and only its reference in '
    'configuration',
    () async {
      registerRuntime();
      final connected = await send(CanonicalEventTypes.connectConnector, {
        'request_id': 'connect-secret-3',
        'entry_id': 'googledrive',
        'scope': 'global',
        'client_id': 'client-1',
        'client_secret': secret,
      });
      final started = oauthOf(connected);
      await approve(started);

      final completed = await send(CanonicalEventTypes.completeMcpOAuth, {
        'request_id': 'complete-secret-3',
        'flow_id': started['flow_id'],
        'scope': 'global',
        'config': {
          ...(connected['payload']['config'] as Map<String, dynamic>),
          'name': 'googledrive',
        },
      });
      expect(completed['event'], CanonicalEventTypes.mcpOAuthCompleted);

      // The provider received the secret exactly once, on the token exchange.
      expect(tokenBody['client_secret'], secret);
      expect(tokenBody.containsKey('resource'), isFalse);

      final stored = await File(
        '${tempDir.path}/mcp_config.json',
      ).readAsString();
      expect(stored, isNot(contains(secret)));
      expect(stored, contains('mcp-secret://'));

      final config = McpServerConfig.fromJson(
        (jsonDecode(stored) as Map)['mcpServers']['googledrive']
            as Map<String, dynamic>,
      );
      expect(config.oauthClientSecretRef, startsWith('mcp-secret://'));
      expect(
        SanadSettingsStore(
          homeDirectoryPath: tempDir.path,
        ).resolveOAuthClientSecret(config),
        secret,
        reason: 'the reference resolves to the stored value',
      );

      // A snapshot redacts the reference entirely and says a credential exists.
      final snapshot = await send(CanonicalEventTypes.listMcpServers, {});
      final snapshotJson = jsonEncode(snapshot);
      expect(snapshotJson, isNot(contains(secret)));
      expect(snapshotJson, isNot(contains('mcp-secret://')));
      final server = (snapshot['payload']['effective']['servers'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((entry) => entry['name'] == 'googledrive');
      expect(
        (server['config']['oauth'] as Map)['configured'],
        isTrue,
        reason: 'the snapshot states that credentials exist, not what they are',
      );

      // An export carries no credential either.
      final exported = await send(CanonicalEventTypes.exportMcpServers, {
        'server_names': ['googledrive'],
        'scope': 'effective',
      });
      expect(jsonEncode(exported), isNot(contains(secret)));
      expect(jsonEncode(exported), isNot(contains('mcp-secret://')));

      // The advanced editor is a projection of the same document: neither the
      // value, nor its reference, nor even a credential marker is rendered, so
      // nothing can be copied out of the editor.
      final advanced = await send(CanonicalEventTypes.readAdvancedMcpServer, {
        'server_name': 'googledrive',
        'scope': 'global',
      });
      final advancedJson = advanced['payload']['json'] as String;
      expect(advancedJson, contains('https://drivemcp.googleapis.com/mcp/v1'));
      expect(advancedJson, isNot(contains(secret)));
      expect(advancedJson, isNot(contains('mcp-secret://')));
      expect(advancedJson, isNot(contains('clientSecretRef')));
      expect(advancedJson, isNot(contains('configured')));

      // Nothing in the daemon log repeats it.
      expect(
        records.map((record) => '${record.message} ${record.error ?? ''}'),
        everyElement(isNot(contains(secret))),
      );
    },
  );

  test('a rejected secret is never repeated in the failure', () async {
    registerRuntime();

    final envelope = await send(CanonicalEventTypes.connectConnector, {
      'request_id': 'connect-secret-4',
      'entry_id': 'googledrive',
      'scope': 'global',
      'client_id': 'client-1',
      // A value no client identity could carry: it is refused before any
      // network call, and the refusal must not echo what was typed.
      'client_secret': 'not a usable secret value',
    });

    expect(envelope['event'], 'error');
    expect(envelope['payload']['code'], 'connector_client_invalid');
    expect(
      jsonEncode(envelope),
      isNot(contains('not a usable secret value')),
    );
    expect(File('${tempDir.path}/mcp_config.json').existsSync(), isFalse);
  });

  test(
    'an approved flow stores the refresh token the provider returned',
    () async {
      registerRuntime();
      final connected = await send(CanonicalEventTypes.connectConnector, {
        'request_id': 'connect-secret-5',
        'entry_id': 'googledrive',
        'scope': 'global',
        'client_id': 'client-1',
        'client_secret': secret,
      });
      final oauth = oauthOf(connected);
      await approve(oauth);

      final completed = await send(CanonicalEventTypes.completeMcpOAuth, {
        'request_id': 'complete-secret-5',
        'flow_id': oauth['flow_id'],
        'scope': 'global',
        'config': {
          ...(connected['payload']['config'] as Map<String, dynamic>),
          'name': 'googledrive',
        },
      });
      expect(completed['event'], CanonicalEventTypes.mcpOAuthCompleted);

      final store = SanadSettingsStore(homeDirectoryPath: tempDir.path);
      final saved = (await store.readUserMcpServers()).single;
      expect(saved.oauthRefreshTokenRef, isNotNull);
      // The offline grant is only useful if what came back is readable later,
      // so the stored reference must resolve to the provider's token.
      expect(
        store.resolveOAuthRefreshToken(saved),
        'refresh-token-value',
      );
    },
  );

  test(
    'a completion is bound to the approved flow resource and replaces the '
    'token set',
    () async {
      registerRuntime();
      final store = SanadSettingsStore(homeDirectoryPath: tempDir.path);
      Future<McpServerConfig> stored() async =>
          (await store.readUserMcpServers()).single;

      Future<({String flowId, Map<String, dynamic> config})> signIn() async {
        final connected = await send(CanonicalEventTypes.connectConnector, {
          'entry_id': 'googledrive',
          'scope': 'global',
          'client_id': 'client-1',
          'client_secret': secret,
        });
        final started = oauthOf(connected);
        await approve(started);
        return (
          flowId: started['flow_id'] as String,
          config: connected['payload']['config'] as Map<String, dynamic>,
        );
      }

      Future<Map<String, dynamic>> complete(
        String flowId,
        Map<String, dynamic> config,
      ) => send(CanonicalEventTypes.completeMcpOAuth, {
        'flow_id': flowId,
        'scope': 'global',
        'config': {...config, 'name': 'googledrive'},
      });

      final first = await signIn();
      final approvedUrl = McpServerConfig.fromJson(first.config).serverUrl;
      expect(approvedUrl, 'https://drivemcp.googleapis.com/mcp/v1');

      // The parsed address wins over the raw alias: `serverUrl` names another
      // server, so the approved grant is refused and nothing is written.
      final refused = await complete(first.flowId, {
        ...first.config,
        'serverUrl': 'https://other.example/mcp',
        'url': approvedUrl,
      });
      expect(refused['event'], 'error');
      expect(File('${tempDir.path}/mcp_config.json').existsSync(), isFalse);

      // The flow's own address is what the saved binding records.
      final second = await signIn();
      final completed = await complete(second.flowId, {
        ...second.config,
        'oauthTokenUrl': 'https://other.example/token',
      });
      expect(completed['event'], CanonicalEventTypes.mcpOAuthCompleted);
      var saved = await stored();
      expect(saved.oauthResourceUrl, approvedUrl);
      expect(saved.oauthTokenUrl, 'https://auth.example/token');
      expect(saved.oauthRefreshTokenRef, isNotNull);
      expect(saved.tokenExpiry, isNotNull);

      // A fresh completion that returns no refresh token clears the old one
      // instead of inheriting it.
      issueRefreshToken = false;
      final third = await signIn();
      final replaced = await complete(third.flowId, third.config);
      expect(replaced['event'], CanonicalEventTypes.mcpOAuthCompleted);
      saved = await stored();
      expect(saved.oauthResourceUrl, approvedUrl);
      expect(saved.oauthAccessTokenRef, isNotNull);
      expect(saved.oauthRefreshTokenRef, isNull);
    },
  );

  test(
    'the resource indicator follows the advertisement, not the entry',
    () async {
      // Google publishes no resource identifier, so the indicator is omitted
      // from both requests: a strict provider is never handed an unknown
      // parameter.
      registerRuntime();
      final silent = await send(CanonicalEventTypes.connectConnector, {
        'entry_id': 'googledrive',
        'scope': 'global',
        'client_id': 'client-1',
        'client_secret': secret,
      });
      final silentAuth = Uri.parse(oauthOf(silent)['authorization_url'] as String);
      expect(silentAuth.queryParameters.containsKey('resource'), isFalse);
      await approve(oauthOf(silent));
      expect(tokenBody.containsKey('resource'), isFalse);

      // A provider that publishes the resource identifier keeps RFC 8707.
      registerRuntime(advertisesResource: true);
      final advertised = await send(CanonicalEventTypes.connectConnector, {
        'entry_id': 'googledrive',
        'scope': 'global',
        'client_id': 'client-1',
        'client_secret': secret,
      });
      final advertisedAuth = Uri.parse(
        oauthOf(advertised)['authorization_url'] as String,
      );
      expect(
        advertisedAuth.queryParameters['resource'],
        'https://drivemcp.googleapis.com/mcp/v1',
      );
      await approve(oauthOf(advertised));
      expect(
        tokenBody['resource'],
        'https://drivemcp.googleapis.com/mcp/v1',
      );
    },
  );

  test(
    'the catalog states whether the required secret is stored, and a '
    'revocation is answerable by asking for it again',
    () async {
      registerRuntime();

      Future<Map<String, dynamic>> row() async {
        final listed = await send(CanonicalEventTypes.listConnectorCatalog, {});
        return (listed['payload']['entries'] as List)
            .cast<Map<String, dynamic>>()
            .firstWhere((entry) => entry['id'] == 'googledrive');
      }

      // Nothing stored yet: the surface has to collect the secret.
      expect((await row())['client_secret_configured'], isFalse);

      final connected = await send(CanonicalEventTypes.connectConnector, {
        'entry_id': 'googledrive',
        'scope': 'global',
        'client_id': 'client-1',
        'client_secret': secret,
      });
      final oauth = oauthOf(connected);
      await approve(oauth);
      await send(CanonicalEventTypes.completeMcpOAuth, {
        'flow_id': oauth['flow_id'],
        'scope': 'global',
        'config': {
          ...(connected['payload']['config'] as Map<String, dynamic>),
          'name': 'googledrive',
        },
      });
      expect((await row())['client_secret_configured'], isTrue);

      // Revocation deletes the secret and keeps the client ID, so the entry
      // stays installed while the requirement is unmet: the row says the secret
      // is gone, and the daemon refuses a connect that supplies none.
      await send(CanonicalEventTypes.revokeConnectorAuthorization, {
        'entry_id': 'googledrive',
        'scope': 'global',
      });
      final revoked = await row();
      expect(revoked['client_secret_configured'], isFalse);
      expect(revoked['connection_state'], 'authorization_required');

      final refused = await send(CanonicalEventTypes.connectConnector, {
        'entry_id': 'googledrive',
        'scope': 'global',
      });
      expect(refused['event'], 'error');
      expect(refused['payload']['code'], 'connector_client_secret_required');

      // The same connect succeeds once the surface can ask for the secret, and
      // the client ID it kept is reused instead of being collected again.
      final again = await send(CanonicalEventTypes.connectConnector, {
        'entry_id': 'googledrive',
        'scope': 'global',
        'client_secret': secret,
      });
      expect(again['event'], CanonicalEventTypes.connectorConnected);
      expect(oauthOf(again)['client_path'], 'configured');
    },
  );
}
