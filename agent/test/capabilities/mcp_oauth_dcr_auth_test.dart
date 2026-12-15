import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_oauth_service.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:test/test.dart';

/// Task 546 — dynamic registration follows the authorization server metadata
/// for token endpoint authentication and keeps a confidential client secret.
void main() {
  Future<void> approve(String authorizationUrl) async {
    final authorization = Uri.parse(authorizationUrl);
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
  }

  /// `client:id` + `s3cr3t+a&b=c`, form-encoded per RFC 6749 section 2.3.1.
  const basicHeaderValue =
      'Basic Y2xpZW50JTNBaWQ6czNjcjN0JTJCYSUyNmIlM0Rj';

  ({
    http.Client client,
    Map<String, dynamic> registration,
    Map<String, String> tokenBody,
    Map<String, String> tokenHeaders,
  })
  provider({
    List<String>? supportedMethods,
    Map<String, Object>? registrationResponse,
    String? registrationRawBody,
  }) {
    final registration = <String, dynamic>{};
    final tokenBody = <String, String>{};
    final tokenHeaders = <String, String>{};
    final client = MockClient((request) async {
      if (request.url.path.endsWith('oauth-protected-resource')) {
        return http.Response('{}', 404);
      }
      if (request.url.path.endsWith('oauth-authorization-server')) {
        return http.Response(
          jsonEncode({
            'authorization_endpoint': 'https://auth.example/authorize',
            'token_endpoint': 'https://auth.example/token',
            'registration_endpoint': 'https://auth.example/register',
            'token_endpoint_auth_methods_supported': ?supportedMethods,
          }),
          200,
        );
      }
      if (request.url.path == '/register') {
        registration.addAll(
          Map<String, dynamic>.from(jsonDecode(request.body) as Map),
        );
        if (registrationRawBody != null) {
          return http.Response(registrationRawBody, 200);
        }
        return http.Response(
          jsonEncode({
            'client_id': 'registered-client',
            'client_secret': 'client-secret-value',
            ...?registrationResponse,
          }),
          200,
        );
      }
      if (request.url.path == '/token') {
        tokenBody
          ..clear()
          ..addAll(Uri.splitQueryString(request.body));
        tokenHeaders
          ..clear()
          ..addAll(request.headers);
        return http.Response(
          jsonEncode({
            'access_token': 'access-token-value',
            'refresh_token': 'refresh-token-value',
            'expires_in': 3600,
          }),
          200,
        );
      }
      return http.Response('not found', 404);
    });
    return (
      client: client,
      registration: registration,
      tokenBody: tokenBody,
      tokenHeaders: tokenHeaders,
    );
  }

  McpServerConfig dynamicConfig() => McpServerConfig(
    name: 'dynamic',
    serverUrl: 'https://auth.example/mcp',
    authType: McpAuthType.oauth,
  );

  test('metadata advertising basic and post selects client_secret_post', () async {
    final providerClient = provider(
      supportedMethods: const ['client_secret_basic', 'client_secret_post'],
    );
    final service = McpOAuthService(client: providerClient.client);
    addTearDown(service.dispose);

    final started = await service.start(config: dynamicConfig());
    expect(started['client_path'], 'dynamic_registration');
    expect(providerClient.registration['client_name'], 'Sanad Agent');
    expect(
      providerClient.registration['token_endpoint_auth_method'],
      'client_secret_post',
    );

    await approve(started['authorization_url'] as String);
    final grant = service.consumeApproved(started['flow_id'] as String);
    expect(providerClient.tokenBody['client_secret'], 'client-secret-value');
    expect(providerClient.tokenBody['client_id'], 'registered-client');
    expect(providerClient.tokenHeaders.containsKey('authorization'), isFalse);
    expect(grant.clientSecret, 'client-secret-value');
    expect(grant.authMethod, McpOAuthTokenEndpointAuthMethod.clientSecretPost);

    await service.refresh(
      config: McpServerConfig(
        name: 'dynamic',
        serverUrl: 'https://auth.example/mcp',
        authType: McpAuthType.oauth,
        oauthClientId: 'registered-client',
        oauthTokenUrl: 'https://auth.example/token',
        oauthTokenEndpointAuthMethod:
            McpOAuthTokenEndpointAuthMethod.clientSecretPost,
      ),
      refreshToken: 'refresh-token-value',
      clientSecret: 'client-secret-value',
    );
    expect(providerClient.tokenBody['client_secret'], 'client-secret-value');
    expect(providerClient.tokenBody['client_id'], 'registered-client');
    expect(providerClient.tokenHeaders.containsKey('authorization'), isFalse);
  });

  test('metadata advertising none keeps the public client method', () async {
    final providerClient = provider(
      supportedMethods: const ['client_secret_post', 'none'],
    );
    final service = McpOAuthService(client: providerClient.client);
    addTearDown(service.dispose);

    final started = await service.start(config: dynamicConfig());

    expect(
      providerClient.registration['token_endpoint_auth_method'],
      'none',
    );
    await approve(started['authorization_url'] as String);
    final grant = service.consumeApproved(started['flow_id'] as String);
    expect(grant.authMethod, McpOAuthTokenEndpointAuthMethod.none);
    expect(providerClient.tokenBody['client_id'], 'registered-client');
    expect(providerClient.tokenBody.containsKey('client_secret'), isFalse);
    expect(providerClient.tokenHeaders.containsKey('authorization'), isFalse);
  });

  test('absent metadata applies the RFC 8414 default and uses HTTP Basic',
      () async {
    final providerClient = provider(
      registrationResponse: const {
        'client_id': 'client:id',
        'client_secret': 's3cr3t+a&b=c',
      },
    );
    final service = McpOAuthService(client: providerClient.client);
    addTearDown(service.dispose);

    final started = await service.start(config: dynamicConfig());
    expect(
      providerClient.registration['token_endpoint_auth_method'],
      'client_secret_basic',
    );

    await approve(started['authorization_url'] as String);
    final grant = service.consumeApproved(started['flow_id'] as String);
    expect(grant.authMethod, McpOAuthTokenEndpointAuthMethod.clientSecretBasic);
    expect(
      providerClient.tokenHeaders['authorization'],
      basicHeaderValue,
    );
    expect(providerClient.tokenBody.containsKey('client_id'), isFalse);
    expect(providerClient.tokenBody.containsKey('client_secret'), isFalse);

    await service.refresh(
      config: McpServerConfig(
        name: 'dynamic',
        serverUrl: 'https://auth.example/mcp',
        authType: McpAuthType.oauth,
        oauthClientId: 'client:id',
        oauthTokenUrl: 'https://auth.example/token',
        oauthTokenEndpointAuthMethod:
            McpOAuthTokenEndpointAuthMethod.clientSecretBasic,
      ),
      refreshToken: 'refresh-token-value',
      clientSecret: 's3cr3t+a&b=c',
    );
    expect(
      providerClient.tokenHeaders['authorization'],
      basicHeaderValue,
    );
    expect(providerClient.tokenBody['grant_type'], 'refresh_token');
    expect(providerClient.tokenBody.containsKey('client_id'), isFalse);
    expect(providerClient.tokenBody.containsKey('client_secret'), isFalse);
  });

  test('a reviewed entry declaration overrides the advertised method and name',
      () async {
    final providerClient = provider(supportedMethods: const ['none']);
    final service = McpOAuthService(client: providerClient.client);
    addTearDown(service.dispose);

    final started = await service.start(
      config: dynamicConfig(),
      registrationClientName: 'Claude Code',
      registrationTokenEndpointAuthMethod:
          McpOAuthTokenEndpointAuthMethod.clientSecretPost,
    );

    expect(providerClient.registration['client_name'], 'Claude Code');
    expect(
      providerClient.registration['token_endpoint_auth_method'],
      'client_secret_post',
    );
    await approve(started['authorization_url'] as String);
    final grant = service.consumeApproved(started['flow_id'] as String);
    expect(grant.authMethod, McpOAuthTokenEndpointAuthMethod.clientSecretPost);
    expect(providerClient.tokenBody['client_secret'], 'client-secret-value');
  });

  test('metadata with no usable method fails with a bounded typed error',
      () async {
    final providerClient = provider(
      supportedMethods: const ['private_key_jwt'],
    );
    final service = McpOAuthService(client: providerClient.client);
    addTearDown(service.dispose);

    await expectLater(
      service.start(config: dynamicConfig()),
      throwsA(
        isA<McpOAuthException>()
            .having(
              (error) => error.code,
              'code',
              McpOAuthFailureCode.metadataUnavailable,
            )
            .having(
              (error) => error.toString(),
              'message',
              isNot(contains('private_key_jwt')),
            ),
      ),
    );
  });

  test('a malformed registration response never echoes the issued secret',
      () async {
    const canary = 'registration-secret-CANARY-1234';
    final providerClient = provider(
      supportedMethods: const ['client_secret_post'],
      registrationRawBody:
          '{"client_id":"registered-client","client_secret":"$canary", broken',
    );
    final service = McpOAuthService(client: providerClient.client);
    addTearDown(service.dispose);

    await expectLater(
      service.start(config: dynamicConfig()),
      throwsA(
        isA<McpOAuthException>()
            .having(
              (error) => error.code,
              'code',
              McpOAuthFailureCode.metadataUnavailable,
            )
            .having(
              (error) => error.toString(),
              'failure text',
              isNot(anyOf(contains(canary), contains('client_secret'))),
            ),
      ),
    );
  });
}
