import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_oauth_service.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_secret_store.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:test/test.dart';

/// Task 546 — the credential a connector stores at sign-in is the one the
/// daemon renews with, and the renewed pair replaces what it stored.
///
/// Asking the authorization server for an offline grant is only worth anything
/// if the refresh token that comes back is kept and then used, so this covers
/// the storage bridge the runtime manager composes: resolve the stored token,
/// refresh with it, write back what the provider returned, and serve the
/// renewed access token on the next connection.
void main() {
  late Directory tempDir;
  late McpSecretStore secrets;
  late SanadSettingsStore settings;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mcp-refresh');
    secrets = McpSecretStore(homeDirectoryPath: tempDir.path);
    settings = SanadSettingsStore(homeDirectoryPath: tempDir.path);
  });

  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  test(
    'refresh uses the stored refresh token and stores the rotated one',
    () async {
      // What a completed authorization leaves behind: an access token, a
      // refresh token, and the non-secret metadata beside them.
      final stored = McpServerConfig(
        name: 'googledrive',
        serverUrl: 'https://drivemcp.googleapis.com/mcp/v1',
        authType: McpAuthType.oauth,
        oauthClientId: 'client-1.apps.googleusercontent.com',
        // A saved, user-typed token URL keeps working over plain HTTP
        // (decision card 258).
        oauthTokenUrl: 'http://oauth2.googleapis.com/token',
        // The address the flow was approved for: renewal repeats it and the
        // stored sign-in counts only while the connector still has it.
        oauthResourceUrl: 'https://drivemcp.googleapis.com/mcp/v1',
        oauthResourceIndicatorsSupported: true,
        oauthAccessTokenRef: await secrets.put('first-access'),
        oauthRefreshTokenRef: await secrets.put('stored-refresh'),
        tokenExpiry: DateTime.now().subtract(const Duration(minutes: 1)),
      );

      late Map<String, String> body;
      final service = McpOAuthService(
        client: MockClient((request) async {
          body = Uri.splitQueryString(request.body);
          return http.Response(
            jsonEncode({
              'access_token': 'second-access',
              'refresh_token': 'rotated-refresh',
              'expires_in': 3600,
            }),
            200,
          );
        }),
      );
      addTearDown(service.dispose);

      // The three steps the runtime manager takes once the recorded expiry has
      // passed, in the same order and against the same owners.
      final refreshToken = settings.resolveOAuthRefreshToken(stored);
      expect(refreshToken, 'stored-refresh');
      final grant = await service.refresh(
        config: stored,
        refreshToken: refreshToken!,
      );
      final renewed = await settings.applySecretMutations(
        stored,
        {
          'oauth': {
            'access_token': grant.accessToken,
            if (grant.refreshToken != null) 'refresh_token': grant.refreshToken!,
          },
        },
        // Rotation keeps the references it has, exactly as the runtime manager
        // does; no cleanup runs on this path.
        reuseRefs: true,
      );

      expect(body['grant_type'], 'refresh_token');
      expect(body['refresh_token'], 'stored-refresh');
      expect(body['client_id'], 'client-1.apps.googleusercontent.com');
      expect(body['resource'], 'https://drivemcp.googleapis.com/mcp/v1');
      expect(renewed.oauthAccessTokenRef, stored.oauthAccessTokenRef);
      // The renewed pair is what the next connection presents.
      expect(
        settings.resolveHeaders(renewed)['Authorization'],
        'Bearer second-access',
      );
      expect(settings.resolveOAuthRefreshToken(renewed), 'rotated-refresh');
    },
  );

  test('only a grant bound to the exact address is renewed', () async {
    // A stored sign-in names the resource it was approved for. Renewal repeats
    // that value, and it happens only when the connector still has that exact
    // address: no origin, path, or issuer fallback decides it.
    const address = 'http://127.0.0.1:9/mcp';
    final accessRef = await secrets.put('expired-access');
    final refreshRef = await secrets.put('stored-refresh');
    McpServerConfig config({String? resource = address}) => McpServerConfig(
      name: 'bound74',
      serverUrl: address,
      transport: McpTransportType.streamableHttp,
      authType: McpAuthType.oauth,
      oauthClientId: 'client-74',
      oauthTokenUrl: 'https://auth.example/token',
      oauthResourceUrl: resource,
      oauthAccessTokenRef: accessRef,
      oauthRefreshTokenRef: refreshRef,
      oauthResourceIndicatorsSupported: true,
      tokenExpiry: DateTime.now().subtract(const Duration(minutes: 1)),
    );

    Map<String, String>? body;
    final service = McpOAuthService(
      client: MockClient((request) async {
        body = Uri.splitQueryString(request.body);
        return http.Response(
          jsonEncode({'access_token': 'renewed-access', 'expires_in': 3600}),
          200,
        );
      }),
    );
    addTearDown(service.dispose);
    final manager = McpRuntimeManager(
      settingsStore: settings,
      oauthService: service,
    );

    // A grant approved for another address is not this connector's sign-in.
    var connection = await manager.connectToClient(
      config(resource: 'https://other.test/mcp'),
    );
    expect(connection.client, isNull);
    expect(connection.error, contains('OAuth authorization is required'));
    expect(body, isNull);

    // Neither is a legacy grant that recorded no address at all.
    connection = await manager.connectToClient(config(resource: null));
    expect(connection.client, isNull);
    expect(connection.error, contains('OAuth authorization is required'));
    expect(body, isNull);

    // The bound grant renews, and the token request repeats the stored
    // address rather than anything derived from the current server URL.
    connection = await manager.connectToClient(config());
    expect(body?['grant_type'], 'refresh_token');
    expect(body?['refresh_token'], 'stored-refresh');
    expect(body?['resource'], address);
    // The unreachable test address still refuses the connection; the renewal
    // above is what this case observes.
    expect(connection.client, isNull);
  });

  /// Task 335: a sign-in server rotates the refresh token on every use, so two
  /// renewals of one stored grant cannot both succeed. One owner per connector
  /// must renew once and let later callers read the stored rotated result.
  group('one refresh owner per connector', () {
    late _RecordingMcpServer server;
    late _RotatingSignInServer signIn;
    late McpRuntimeManager manager;

    setUp(() async {
      server = await _RecordingMcpServer.start();
      signIn = _RotatingSignInServer();
      manager = McpRuntimeManager(
        settingsStore: settings,
        oauthService: signIn.service,
      );
    });

    tearDown(() async {
      manager.dispose();
      await server.close();
      await signIn.service.dispose();
    });

    Future<McpServerConfig> connector() async => McpServerConfig(
      name: 'rotating',
      enabled: true,
      serverUrl: server.url,
      transport: McpTransportType.streamableHttp,
      protocolEra: McpProtocolEra.legacy,
      authType: McpAuthType.oauth,
      oauthClientId: 'client-1',
      oauthTokenUrl: 'https://auth.example/token',
      oauthResourceUrl: server.url,
      oauthResourceIndicatorsSupported: true,
      oauthAccessTokenRef: await secrets.put('access-0'),
      oauthRefreshTokenRef: await secrets.put('stored-refresh'),
      tokenExpiry: DateTime.now().subtract(const Duration(minutes: 1)),
    );

    // Never throws: the old double refresh surfaces as one failed caller.
    Future<({dynamic client, String? error})> connect(
      McpServerConfig config, {
      Map<String, String>? headers,
    }) async {
      try {
        return await manager.connectToClient(config, resolvedHeaders: headers);
      } catch (error) {
        return (client: null, error: error.toString());
      }
    }

    void disconnectAll(List<({dynamic client, String? error})> results) {
      addTearDown(() async {
        for (final result in results) {
          if (result.client != null) {
            await manager.disconnectClient(result.client);
          }
        }
      });
    }

    test('concurrent callers renew the stored grant once', () async {
      final config = await connector();
      final results = await Future.wait([
        connect(config),
        connect(config),
      ]);
      disconnectAll(results);

      // The second caller must wait for the in-flight renewal, not spend the
      // already rotated refresh token again.
      expect(signIn.refreshTokens, ['stored-refresh']);
      expect(server.authorizations.toSet(), {'Bearer access-1'});
      expect(results.map((result) => result.error), everyElement(isNull));
    });

    test('a test carried stale headers uses the renewed token', () async {
      final config = await connector();
      // What the Edit form reads before the running connection renews.
      final staleHeaders = settings.resolveHeaders(config);
      expect(staleHeaders['Authorization'], 'Bearer access-0');

      final results = await Future.wait([
        connect(config),
        connect(config, headers: staleHeaders),
      ]);
      disconnectAll(results);

      expect(signIn.refreshTokens, ['stored-refresh']);
      expect(server.authorizations.toSet(), {'Bearer access-1'});
    });
  });
}

/// A loopback MCP endpoint that records the Authorization header of each
/// legacy initialize and answers the handshake.
class _RecordingMcpServer {
  _RecordingMcpServer._(this._server);

  final HttpServer _server;
  final List<String?> authorizations = [];

  static Future<_RecordingMcpServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final instance = _RecordingMcpServer._(server);
    server.listen(instance._handle);
    return instance;
  }

  String get url => 'http://127.0.0.1:${_server.port}/mcp';

  Future<void> _handle(HttpRequest request) async {
    if (request.method != 'POST') {
      request.response.statusCode = 405;
      await request.response.close();
      return;
    }
    final body = await utf8.decoder.bind(request).join();
    final message = jsonDecode(body) as Map<String, dynamic>;
    final id = message['id'];
    if (id == null) {
      request.response.statusCode = 202;
      await request.response.close();
      return;
    }
    final params = message['params'] as Map<String, dynamic>? ?? const {};
    if (message['method'] == 'initialize') {
      authorizations.add(request.headers.value('authorization'));
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': id,
          'result': {
            'protocolVersion': params['protocolVersion'],
            'capabilities': {'tools': <String, dynamic>{}},
            'serverInfo': {'name': 'recording', 'version': '1.0.0'},
          },
        }),
      );
    } else {
      request.response.statusCode = 202;
    }
    await request.response.close();
  }

  Future<void> close() => _server.close(force: true);
}

/// A sign-in server that rotates the refresh token on every use and refuses a
/// token it has already spent.
class _RotatingSignInServer {
  final List<String> refreshTokens = [];
  final Set<String> _spent = {};

  late final McpOAuthService service = McpOAuthService(
    client: MockClient((request) async {
      final body = Uri.splitQueryString(request.body);
      final token = body['refresh_token'] ?? '';
      refreshTokens.add(token);
      if (!_spent.add(token)) {
        return http.Response(jsonEncode({'error': 'invalid_grant'}), 400);
      }
      final generation = _spent.length;
      return http.Response(
        jsonEncode({
          'access_token': 'access-$generation',
          'refresh_token': 'refresh-$generation',
          'expires_in': 3600,
        }),
        200,
      );
    }),
  );
}
