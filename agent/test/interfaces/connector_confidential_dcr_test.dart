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

/// Task 546 — connecting the reviewed Figma entry registers with the declared
/// client name and confidential method, stores the issued client secret behind
/// a vault reference, and clears it on revocation.
void main() {
  const secret = 'figma-confidential-secret-CANARY-1234';

  late Directory tempDir;
  late List<LogRecord> records;
  late Map<String, dynamic> registrationBody;
  late int registrationCalls;
  late Map<String, String> tokenBody;
  late Map<String, String> tokenHeaders;

  setUp(() async {
    getIt.allowReassignment = true;
    tempDir = await Directory.systemTemp.createTemp('connector-dcr');
    setSanadHomeOverride(tempDir.path);
    SessionManager.resetForTesting();
    getIt.registerSingleton<AuthManager>(AuthManager());
    getIt.registerSingleton<SessionManager>(SessionManager());
    registrationBody = <String, dynamic>{};
    registrationCalls = 0;
    tokenBody = <String, String>{};
    tokenHeaders = <String, String>{};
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

  void registerRuntime() {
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
              'registration_endpoint': 'https://auth.example/register',
              // The provider advertises only Basic; the reviewed entry
              // declaration still forces the confidential body method Figma
              // requires.
              'token_endpoint_auth_methods_supported': ['client_secret_basic'],
            }),
            200,
          );
        }
        if (request.url.path == '/register') {
          registrationCalls += 1;
          registrationBody = Map<String, dynamic>.from(
            jsonDecode(request.body) as Map,
          );
          return http.Response(
            jsonEncode({
              'client_id': 'figma-client',
              'client_secret': secret,
            }),
            200,
          );
        }
        if (request.url.path == '/token') {
          tokenBody = Uri.splitQueryString(request.body);
          tokenHeaders = Map<String, String>.from(request.headers);
          return http.Response(
            jsonEncode({
              'access_token': 'figma-access-token',
              'refresh_token': 'figma-refresh-token',
              'expires_in': 3600,
              'scope': 'mcp:connect',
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

  test(
    'Figma registers with the reviewed name and post method, stores the '
    'secret, and clears it on revocation',
    () async {
      registerRuntime();

      final connected = await send(CanonicalEventTypes.connectConnector, {
        'request_id': 'connect-figma-1',
        'entry_id': 'figma',
        'scope': 'global',
      });
      expect(connected['event'], CanonicalEventTypes.connectorConnected);
      final payload = connected['payload'] as Map<String, dynamic>;
      expect(payload['authorization'], 'oauth_dynamic_registration');
      final oauth = payload['oauth'] as Map<String, dynamic>;
      expect(oauth['client_path'], 'dynamic_registration');
      expect(
        Uri.parse(
          oauth['authorization_url'] as String,
        ).queryParameters['scope'],
        'mcp:connect',
      );
      expect(registrationBody['client_name'], 'Claude Code');
      expect(
        registrationBody['token_endpoint_auth_method'],
        'client_secret_post',
      );
      expect(jsonEncode(connected), isNot(contains(secret)));

      await approve(oauth);
      final completed = await send(CanonicalEventTypes.completeMcpOAuth, {
        'request_id': 'complete-figma-1',
        'flow_id': oauth['flow_id'],
        'scope': 'global',
        'config': {
          ...(payload['config'] as Map<String, dynamic>),
          'name': 'figma',
        },
      });
      expect(completed['event'], CanonicalEventTypes.mcpOAuthCompleted);

      // The confidential body method carried the secret on the token exchange.
      expect(tokenBody['client_secret'], secret);
      expect(tokenBody['client_id'], 'figma-client');
      expect(tokenHeaders.containsKey('authorization'), isFalse);

      final stored = await File(
        '${tempDir.path}/mcp_config.json',
      ).readAsString();
      expect(stored, isNot(contains(secret)));
      expect(stored, contains('mcp-secret://'));
      final store = SanadSettingsStore(homeDirectoryPath: tempDir.path);
      final config = McpServerConfig.fromJson(
        (jsonDecode(stored) as Map)['mcpServers']['figma']
            as Map<String, dynamic>,
      );
      expect(config.oauthClientSecretRef, startsWith('mcp-secret://'));
      expect(
        config.oauthTokenEndpointAuthMethod,
        McpOAuthTokenEndpointAuthMethod.clientSecretPost,
      );
      expect(store.resolveOAuthClientSecret(config), secret);

      final snapshot = await send(CanonicalEventTypes.listMcpServers, {});
      expect(jsonEncode(snapshot), isNot(contains(secret)));
      expect(jsonEncode(snapshot), isNot(contains('mcp-secret://')));
      expect(
        records.map((record) => '${record.message} ${record.error ?? ''}'),
        everyElement(isNot(contains(secret))),
      );

      final revoked = await send(
        CanonicalEventTypes.revokeConnectorAuthorization,
        {'entry_id': 'figma', 'scope': 'global'},
      );
      expect(
        revoked['event'],
        CanonicalEventTypes.connectorAuthorizationRevoked,
      );
      final afterRevoke = McpServerConfig.fromJson(
        (jsonDecode(
                  await File('${tempDir.path}/mcp_config.json').readAsString(),
                )
                as Map)['mcpServers']['figma']
            as Map<String, dynamic>,
      );
      expect(afterRevoke.oauthClientSecretRef, isNull);
      expect(afterRevoke.oauthClientId, 'figma-client');
      expect(store.resolveOAuthClientSecret(afterRevoke), isNull);
      expect(
        afterRevoke.oauthTokenEndpointAuthMethod,
        McpOAuthTokenEndpointAuthMethod.clientSecretPost,
      );
    },
  );

  test(
    'reauthorizing a basic-auth registration keeps the stored method and secret',
    () async {
      registerRuntime();

      final connected = await send(CanonicalEventTypes.connectConnector, {
        'request_id': 'connect-basic-1',
        'entry_id': 'linear',
        'scope': 'global',
      });
      expect(connected['event'], CanonicalEventTypes.connectorConnected);
      final payload = connected['payload'] as Map<String, dynamic>;
      final oauth = payload['oauth'] as Map<String, dynamic>;
      expect(oauth['client_path'], 'dynamic_registration');
      expect(registrationBody['token_endpoint_auth_method'], 'client_secret_basic');

      await approve(oauth);
      final completed = await send(CanonicalEventTypes.completeMcpOAuth, {
        'request_id': 'complete-basic-1',
        'flow_id': oauth['flow_id'],
        'scope': 'global',
        'config': {
          ...(payload['config'] as Map<String, dynamic>),
          'name': 'linear',
        },
      });
      expect(completed['event'], CanonicalEventTypes.mcpOAuthCompleted);

      final store = SanadSettingsStore(homeDirectoryPath: tempDir.path);
      McpServerConfig storedConfig() => McpServerConfig.fromJson(
        (jsonDecode(
                  File('${tempDir.path}/mcp_config.json').readAsStringSync(),
                )
                as Map)['mcpServers']['linear']
            as Map<String, dynamic>,
      );
      expect(
        store.resolveOAuthClientSecret(storedConfig()),
        secret,
      );
      expect(
        storedConfig().oauthTokenEndpointAuthMethod,
        McpOAuthTokenEndpointAuthMethod.clientSecretBasic,
      );

      // A partial save that never mentions the daemon-owned method keeps it.
      await send(CanonicalEventTypes.saveMcpServer, {
        'scope': 'global',
        'config': {
          'name': 'linear',
          'url': 'https://mcp.linear.app/mcp',
          'transport': 'streamableHttp',
          'authType': 'oauth',
          'oauth': {'clientId': 'figma-client'},
          'disabledTools': ['get_issue'],
        },
      });
      expect(
        storedConfig().oauthTokenEndpointAuthMethod,
        McpOAuthTokenEndpointAuthMethod.clientSecretBasic,
      );

      final reauthorized = await send(CanonicalEventTypes.connectConnector, {
        'request_id': 'connect-basic-2',
        'entry_id': 'linear',
        'scope': 'global',
      });
      expect(reauthorized['event'], CanonicalEventTypes.connectorConnected);
      final reauthPayload = reauthorized['payload'] as Map<String, dynamic>;
      final reauthOauth = reauthPayload['oauth'] as Map<String, dynamic>;
      expect(reauthOauth['client_path'], 'configured');
      expect(registrationCalls, 1, reason: 'the stored client is reused');

      await approve(reauthOauth);
      final reauthorizedComplete = await send(
        CanonicalEventTypes.completeMcpOAuth,
        {
          'request_id': 'complete-basic-2',
          'flow_id': reauthOauth['flow_id'],
          'scope': 'global',
          'config': {
            ...(reauthPayload['config'] as Map<String, dynamic>),
            'name': 'linear',
          },
        },
      );
      expect(
        reauthorizedComplete['event'],
        CanonicalEventTypes.mcpOAuthCompleted,
      );
      expect(
        tokenHeaders['authorization'],
        'Basic ZmlnbWEtY2xpZW50OmZpZ21hLWNvbmZpZGVudGlhbC1zZWNyZXQtQ0FOQVJZLTEyMzQ=',
      );
      expect(tokenBody.containsKey('client_id'), isFalse);
      expect(tokenBody.containsKey('client_secret'), isFalse);
      expect(
        storedConfig().oauthTokenEndpointAuthMethod,
        McpOAuthTokenEndpointAuthMethod.clientSecretBasic,
      );
      expect(store.resolveOAuthClientSecret(storedConfig()), secret);
      expect(
        records.map((record) => '${record.message} ${record.error ?? ''}'),
        everyElement(isNot(contains(secret))),
      );
    },
  );
}
