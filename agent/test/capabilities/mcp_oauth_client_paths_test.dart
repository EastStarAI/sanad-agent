import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:logging/logging.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_config_codec.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_oauth_service.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:test/test.dart';

/// Task 546g — the three authorization paths, the pinned redirect, and the
/// bounded failure states of a connector authorization.
void main() {
  const registrationUnavailableMessage =
      'This provider offers no automatic client registration and no client was '
      'supplied. Create an application with the provider and connect again with '
      'its application ID.';

  McpServerConfig config({String? clientId}) => McpServerConfig(
    name: 'user-supplied',
    serverUrl: 'https://mcp.example/mcp',
    authType: McpAuthType.oauth,
    oauthClientId: clientId,
  );

  Future<void> approve(
    String authorizationUrl, {
    Map<String, String> extra = const {'code': 'approval-code'},
  }) async {
    final authorization = Uri.parse(authorizationUrl);
    final callback = Uri.parse(authorization.queryParameters['redirect_uri']!);
    final response = await HttpClient()
        .getUrl(
          callback.replace(
            queryParameters: {
              ...extra,
              'state': authorization.queryParameters['state']!,
            },
          ),
        )
        .then((request) => request.close());
    await response.drain<void>();
  }

  group('three-path authorization priority', () {
    test('the resolution order is configured, then registration, then '
        'supplied', () {
      expect(
        McpOAuthClientResolution.resolvePath(
          configuredClientId: 'stored-client',
          suppliedClientId: 'supplied-client',
          dynamicRegistrationAdvertised: true,
        ),
        McpOAuthClientPath.configured,
      );
      expect(
        McpOAuthClientResolution.resolvePath(
          configuredClientId: null,
          suppliedClientId: 'supplied-client',
          dynamicRegistrationAdvertised: true,
        ),
        McpOAuthClientPath.dynamicRegistration,
      );
      expect(
        McpOAuthClientResolution.resolvePath(
          configuredClientId: null,
          suppliedClientId: 'supplied-client',
          dynamicRegistrationAdvertised: false,
        ),
        McpOAuthClientPath.userSupplied,
      );
      expect(
        () => McpOAuthClientResolution.resolvePath(
          configuredClientId: null,
          suppliedClientId: null,
          dynamicRegistrationAdvertised: false,
        ),
        throwsA(
          isA<McpOAuthException>().having(
            (error) => error.code,
            'code',
            McpOAuthFailureCode.registrationUnavailable,
          ),
        ),
      );
    });

    test('a configured client wins over an advertised registration and a '
        'supplied client', () async {
      final provider = selfRegistering();
      final service = McpOAuthService(client: provider.client);
      addTearDown(service.dispose);

      final started = await service.start(
        config: config(clientId: 'stored-client'),
        clientId: 'supplied-client',
      );

      expect(started['client_path'], 'configured');
      expect(provider.calls, isNot(contains('/register')));
      final authorization = Uri.parse(started['authorization_url'] as String);
      expect(authorization.queryParameters['client_id'], 'stored-client');
    });

    test('dynamic registration runs when no client is configured', () async {
      final provider = selfRegistering(advertisesRegistration: true);
      final service = McpOAuthService(client: provider.client);
      addTearDown(service.dispose);

      final started = await service.start(
        config: config(),
        clientId: 'supplied-client',
      );

      expect(started['client_path'], 'dynamic_registration');
      expect(provider.calls, contains('/register'));
      final authorization = Uri.parse(started['authorization_url'] as String);
      expect(authorization.queryParameters['client_id'], 'registered-client');
    });

    test('a supplied client is used when registration is unavailable', () async {
      final provider = selfRegistering();
      final service = McpOAuthService(client: provider.client);
      addTearDown(service.dispose);

      final started = await service.start(
        config: config(),
        clientId: 'supplied-client',
        scopes: const ['vso.work', 'vso.build'],
      );

      expect(started['client_path'], 'user_supplied');
      expect(provider.calls, isNot(contains('/register')));
      final authorization = Uri.parse(started['authorization_url'] as String);
      expect(authorization.queryParameters['client_id'], 'supplied-client');
      // The scopes the connector declares are actually requested.
      expect(
        authorization.queryParameters['scope'],
        'vso.work vso.build',
      );
      expect(started['requested_scopes'], ['vso.work', 'vso.build']);
    });

    test('no client and no registration is one bounded typed failure', () async {
      final provider = selfRegistering();
      final service = McpOAuthService(client: provider.client);
      addTearDown(service.dispose);

      await expectLater(
        service.start(config: config()),
        throwsA(
          isA<McpOAuthException>()
              .having(
                (error) => error.code,
                'code',
                McpOAuthFailureCode.registrationUnavailable,
              )
              .having(
                (error) => error.message,
                'message',
                registrationUnavailableMessage,
              ),
        ),
      );
      expect(provider.calls, isNot(contains('/register')));
    });

    test('a supplied identity is validated before any network call', () async {
      final provider = selfRegistering();
      final service = McpOAuthService(client: provider.client);
      addTearDown(service.dispose);

      await expectLater(
        service.start(config: config(), clientId: 'not a client id'),
        throwsA(
          isA<McpOAuthException>()
              .having(
                (error) => error.code,
                'code',
                McpOAuthFailureCode.invalidClient,
              )
              .having(
                (error) => error.toString(),
                'failure text',
                isNot(contains('not a client id')),
              ),
        ),
      );
      expect(provider.calls, isEmpty, reason: 'nothing was requested');
    });
  });

  group('pinned redirect', () {
    test('an unavailable pinned port names the exact expected address', () async {
      final occupied = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(occupied.close);
      final service = McpOAuthService(client: selfRegistering().client);
      addTearDown(service.dispose);

      await expectLater(
        service.start(
          config: config(clientId: 'stored-client'),
          redirect: McpOAuthRedirect(port: occupied.port),
        ),
        throwsA(
          isA<McpOAuthException>()
              .having(
                (error) => error.code,
                'code',
                McpOAuthFailureCode.redirectMismatch,
              )
              .having(
                (error) => error.message,
                'message',
                contains('http://127.0.0.1:${occupied.port}/callback'),
              ),
        ),
      );
    });

    test('a pinned flow drives the authorization URL and the callback on the '
        'declared address', () async {
      final reserved = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final pinnedPort = reserved.port;
      await reserved.close();
      final service = McpOAuthService(client: selfRegistering().client);
      addTearDown(service.dispose);

      final started = await service.start(
        config: config(clientId: 'stored-client'),
        redirect: McpOAuthRedirect(port: pinnedPort),
      );

      final authorization = Uri.parse(started['authorization_url'] as String);
      expect(
        authorization.queryParameters['redirect_uri'],
        'http://127.0.0.1:$pinnedPort/callback',
      );
      expect(started['redirect_uri'], 'http://127.0.0.1:$pinnedPort/callback');
      await approve(started['authorization_url'] as String);
      expect(
        service.status(started['flow_id'] as String)['status'],
        'approved',
      );
    });

    test('a localhost pinned redirect keeps the declared host literal', () async {
      final reserved = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final pinnedPort = reserved.port;
      await reserved.close();
      final service = McpOAuthService(client: selfRegistering().client);
      addTearDown(service.dispose);

      final started = await service.start(
        config: config(clientId: 'stored-client'),
        redirect: McpOAuthRedirect(
          host: McpOAuthRedirect.localhostHost,
          port: pinnedPort,
        ),
      );

      final expected = 'http://localhost:$pinnedPort/callback';
      final authorization = Uri.parse(started['authorization_url'] as String);
      expect(authorization.queryParameters['redirect_uri'], expected);
      expect(started['redirect_uri'], expected);
      await approve(started['authorization_url'] as String);
      expect(
        service.status(started['flow_id'] as String)['status'],
        'approved',
      );
    });

    test('both loopback literals are bindable and nothing else is', () {
      expect(const McpOAuthRedirect().isBindable, isTrue);
      expect(
        const McpOAuthRedirect(host: 'localhost', port: 27890).isBindable,
        isTrue,
      );
      expect(
        const McpOAuthRedirect(host: 'localhost', port: 80).isBindable,
        isFalse,
      );
      expect(
        const McpOAuthRedirect(host: 'example.com', port: 27890).isBindable,
        isFalse,
      );
    });

    test('a non-loopback redirect is refused instead of listened on', () async {
      final service = McpOAuthService(client: selfRegistering().client);
      addTearDown(service.dispose);

      await expectLater(
        service.start(
          config: config(clientId: 'stored-client'),
          redirect: const McpOAuthRedirect(host: 'example.com', port: 27418),
        ),
        throwsA(
          isA<McpOAuthException>().having(
            (error) => error.code,
            'code',
            McpOAuthFailureCode.redirectMismatch,
          ),
        ),
      );
    });
  });

  group('bounded failure states', () {
    test('a denied scope is typed and carries no token material', () async {
      final service = McpOAuthService(client: selfRegistering().client);
      addTearDown(service.dispose);

      final started = await service.start(
        config: config(clientId: 'stored-client'),
      );
      await approve(
        started['authorization_url'] as String,
        extra: const {'error': 'access_denied'},
      );

      final status = service.status(started['flow_id'] as String);
      expect(status['status'], 'error');
      expect(status['error_code'], 'scope_denied');
      expect(status['error'], 'The provider did not grant the requested '
          'permissions.');
    });

    test('an expired flow reports flow_expired', () async {
      var now = DateTime.utc(2026, 1, 1);
      final service = McpOAuthService(
        client: selfRegistering().client,
        flowLifetime: const Duration(minutes: 1),
        clock: () => now,
      );
      addTearDown(service.dispose);

      final started = await service.start(
        config: config(clientId: 'stored-client'),
      );
      now = now.add(const Duration(minutes: 2));

      final status = service.status(started['flow_id'] as String);
      expect(status['status'], 'expired');
      expect(status['error_code'], 'flow_expired');
    });

    test('a withdrawn grant reports a revoked authorization on refresh', () async {
      final service = McpOAuthService(
        client: MockClient(
          (request) async => http.Response(
            jsonEncode({'error': 'invalid_grant'}),
            400,
          ),
        ),
      );
      addTearDown(service.dispose);

      await expectLater(
        service.refresh(
          config: McpServerConfig(
            name: 'user-supplied',
            serverUrl: 'https://mcp.example/mcp',
            authType: McpAuthType.oauth,
            oauthClientId: 'stored-client',
            oauthAuthUrl: 'https://auth.example/authorize',
            oauthTokenUrl: 'https://auth.example/token',
          ),
          refreshToken: 'refresh-secret',
        ),
        throwsA(
          isA<McpOAuthException>().having(
            (error) => error.code,
            'code',
            McpOAuthFailureCode.authorizationRevoked,
          ),
        ),
      );
    });
  });

  group('secret projection', () {
    test('granted scopes travel while tokens stay out of every snapshot, log '
        'line, export, and advanced document', () async {
      final records = <LogRecord>[];
      final subscription = Logger.root.onRecord.listen(records.add);
      addTearDown(subscription.cancel);

      final service = McpOAuthService(client: selfRegistering().client);
      addTearDown(service.dispose);

      final started = await service.start(
        config: config(clientId: 'stored-client'),
        clientSecret: 'client-secret-value',
      );
      await approve(started['authorization_url'] as String);
      final status = service.status(started['flow_id'] as String);
      expect(status['status'], 'approved');
      // The provider reported the granted scopes, and they are non-secret.
      expect(status['granted_scopes'], ['vso.work', 'vso.build']);

      final grant = service.consumeApproved(started['flow_id'] as String);
      expect(grant.scopes, ['vso.work', 'vso.build']);

      final stored = McpServerConfig(
        name: 'user-supplied',
        serverUrl: 'https://mcp.example/mcp',
        authType: McpAuthType.oauth,
        oauthClientId: 'stored-client',
        oauthClientSecretRef: 'mcp-secret://client',
        oauthAccessTokenRef: 'mcp-secret://access',
        oauthRefreshTokenRef: 'mcp-secret://refresh',
        oauthGrantedScopes: grant.scopes,
      );
      const codec = McpConfigCodec();
      final surfaces = <String>[
        jsonEncode(started),
        jsonEncode(status),
        jsonEncode(stored.toSnapshotJson()),
        codec.exportServers([stored]),
        codec.advancedJson(stored),
        records.map((record) => record.message).join('\n'),
      ];
      for (final surface in surfaces) {
        for (final forbidden in [
          'access-secret',
          'refresh-secret',
          'client-secret-value',
          'mcp-secret://',
          'accessTokenRef',
          'refreshTokenRef',
          'clientSecretRef',
        ]) {
          expect(
            surface,
            isNot(contains(forbidden)),
            reason: 'a credential must not reach: $surface',
          );
        }
      }
      // The snapshot keeps the fact that a session exists, never the material.
      expect((stored.toSnapshotJson()['oauth'] as Map)['configured'], isTrue);
    });
  });
}

/// Discovery and registration for a provider whose registration is optional.
({http.Client client, List<String> calls}) selfRegistering({
  bool advertisesRegistration = false,
  Map<String, Object> tokenResponse = const {
    'access_token': 'access-secret',
    'refresh_token': 'refresh-secret',
    'expires_in': 3600,
    'scope': 'vso.work vso.build',
  },
}) {
  final calls = <String>[];
  final client = MockClient((request) async {
    calls.add(request.url.path);
    if (request.url.path.endsWith('oauth-protected-resource')) {
      return http.Response('{}', 404);
    }
    if (request.url.path.endsWith('oauth-authorization-server')) {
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
    if (request.url.path == '/token') {
      return http.Response(jsonEncode(tokenResponse), 200);
    }
    return http.Response('not found', 404);
  });
  return (client: client, calls: calls);
}
