import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_oauth_service.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:test/test.dart';

/// Task 546 — discovery reaches a document that is not published at the root.
///
/// Every case here answers the order RFC 9728 defines for a protected
/// resource: the path-suffixed well-known location of the exact endpoint, then
/// the root location, then the `resource_metadata` URL the endpoint advertises
/// in its 401 challenge. The authorization-server document is always read from
/// whatever `authorization_servers` names, so no case depends on a hostname.
void main() {
  McpServerConfig config(
    String serverUrl, {
    String? clientId = 'client-1',
    String? authorizationUrl,
    String? tokenUrl,
  }) => McpServerConfig(
    name: 'discovered',
    serverUrl: serverUrl,
    authType: McpAuthType.oauth,
    oauthClientId: clientId,
    oauthAuthUrl: authorizationUrl,
    oauthTokenUrl: tokenUrl,
  );

  http.Response json(Object body) =>
      http.Response(jsonEncode(body), 200, headers: const {});

  String requestLabel(http.BaseRequest request) =>
      '${request.method} ${request.url.host}${request.url.path}';

  http.Response authorizationServer({String host = 'auth.example'}) => json({
    'authorization_endpoint': 'https://$host/authorize',
    'token_endpoint': 'https://$host/token',
  });

  test('the path-suffixed document wins and the root is never read', () async {
    final requested = <String>[];
    final service = McpOAuthService(
      client: MockClient((request) async {
        requested.add(requestLabel(request));
        if (request.url.host == 'drivemcp.example' &&
            request.url.path ==
                '/.well-known/oauth-protected-resource/mcp/v1') {
          return json({
            'resource': 'https://drivemcp.example/mcp/v1',
            'authorization_servers': ['https://accounts.example/'],
          });
        }
        if (request.url.host == 'accounts.example' &&
            request.url.path ==
                '/.well-known/oauth-authorization-server') {
          return authorizationServer(host: 'accounts.example');
        }
        return http.Response('not found', 404);
      }),
    );
    addTearDown(service.dispose);

    final started = await service.start(
      config: config('https://drivemcp.example/mcp/v1'),
    );

    expect(
      Uri.parse(started['authorization_url'] as String).host,
      'accounts.example',
      reason: 'the advertised authorization server owns the sign-in',
    );
    expect(
      requested.first,
      'GET drivemcp.example/.well-known/oauth-protected-resource/mcp/v1',
    );
    expect(
      requested,
      isNot(
        contains('GET drivemcp.example/.well-known/oauth-protected-resource'),
      ),
      reason: 'a host that publishes per-endpoint documents never sees the '
          'root request',
    );
  });

  test('the root document is the fallback when no path-suffixed one '
      'exists', () async {
    final requested = <String>[];
    final service = McpOAuthService(
      client: MockClient((request) async {
        requested.add(requestLabel(request));
        if (request.url.host == 'mcp.example' &&
            request.url.path == '/.well-known/oauth-protected-resource') {
          return json({
            'authorization_servers': ['https://mcp.example'],
          });
        }
        if (request.url.path == '/.well-known/oauth-authorization-server') {
          return authorizationServer();
        }
        return http.Response('not found', 404);
      }),
    );
    addTearDown(service.dispose);

    final started = await service.start(
      config: config('https://mcp.example/mcp'),
    );

    expect(
      Uri.parse(started['authorization_url'] as String).host,
      'auth.example',
    );
    expect(requested, [
      'GET mcp.example/.well-known/oauth-protected-resource/mcp',
      'GET mcp.example/.well-known/oauth-protected-resource',
      'GET mcp.example/.well-known/oauth-authorization-server',
    ]);
    expect(
      requested,
      isNot(contains('POST mcp.example/mcp')),
      reason: 'the endpoint is only probed when neither well-known location '
          'answers',
    );
  });

  test('a 401 that advertises a resource_metadata link is followed', () async {
    final requested = <String>[];
    final service = McpOAuthService(
      client: MockClient((request) async {
        requested.add(requestLabel(request));
        if (request.url.host == 'mcp.example' && request.method == 'POST') {
          // The header name is not normalized by every transport, so the daemon
          // matches it without regard to case.
          return http.Response('', 401, headers: const {
            'WWW-Authenticate':
                'Bearer realm="OAuth", resource_metadata='
                '"https://mcp.example/metadata/protected-resource", '
                'scope="read write"',
          });
        }
        if (request.url.path == '/metadata/protected-resource') {
          return json({
            'resource': 'https://mcp.example/mcp',
            'authorization_servers': ['https://as.example'],
          });
        }
        if (request.url.path == '/.well-known/oauth-authorization-server') {
          return authorizationServer(host: 'as.example');
        }
        return http.Response('not found', 404);
      }),
    );
    addTearDown(service.dispose);

    final started = await service.start(
      config: config('https://mcp.example/mcp'),
    );

    expect(
      Uri.parse(started['authorization_url'] as String).host,
      'as.example',
    );
    expect(requested, contains('POST mcp.example/mcp'));
    expect(requested, contains('GET mcp.example/metadata/protected-resource'));
  });

  test('a 401 advertising plaintext metadata off-host is not followed', () async {
    final requested = <String>[];
    final service = McpOAuthService(
      client: MockClient((request) async {
        requested.add(requestLabel(request));
        if (request.url.host == 'mcp.example' && request.method == 'POST') {
          return http.Response('', 401, headers: const {
            'WWW-Authenticate':
                'Bearer resource_metadata='
                '"http://metadata.example/protected-resource"',
          });
        }
        if (request.url.host == 'mcp.example' &&
            request.url.path == '/.well-known/oauth-authorization-server') {
          return authorizationServer();
        }
        return http.Response('not found', 404);
      }),
    );
    addTearDown(service.dispose);

    final started = await service.start(
      config: config('https://mcp.example/mcp'),
    );

    expect(Uri.parse(started['authorization_url'] as String).host, 'auth.example');
    expect(requested, isNot(contains('GET metadata.example/protected-resource')));
    expect(requested, contains('GET mcp.example/.well-known/oauth-authorization-server'));
  });

  test('a document that names another resource is refused', () async {
    final service = McpOAuthService(
      client: MockClient((request) async {
        if (request.url.path ==
            '/.well-known/oauth-protected-resource/mcp') {
          // RFC 9728 section 3.3: a document whose `resource` is another
          // identifier is not this endpoint's metadata.
          return json({
            'resource': 'https://elsewhere.example/mcp',
            'authorization_servers': ['https://impostor.example'],
          });
        }
        if (request.url.path == '/.well-known/oauth-protected-resource') {
          return json({
            'resource': 'https://mcp.example/mcp',
            'authorization_servers': ['https://as.example'],
          });
        }
        if (request.url.path == '/.well-known/oauth-authorization-server') {
          return authorizationServer(host: 'as.example');
        }
        return http.Response('not found', 404);
      }),
    );
    addTearDown(service.dispose);

    final started = await service.start(
      config: config('https://mcp.example/mcp'),
    );

    expect(
      Uri.parse(started['authorization_url'] as String).host,
      'as.example',
      reason: 'the mismatched document is skipped, not trusted',
    );
  });

  Future<
    ({
      Map<String, dynamic>? started,
      McpOAuthFailureCode? code,
      List<String> requests,
    })
  >
  attempt({
    required String authorization,
    required String token,
    String serverUrl = 'https://mcp.example/mcp',
    String? clientId = 'client-1',
    String? typedAuthorization,
    String? typedToken,
    Map<String, dynamic> extra = const {},
  }) async {
    final requests = <String>[];
    final service = McpOAuthService(
      client: MockClient((request) async {
        requests.add('${request.method} ${request.url}');
        if (request.url.path == '/.well-known/oauth-authorization-server') {
          return json({
            'authorization_endpoint': authorization,
            'token_endpoint': token,
            ...extra,
          });
        }
        return http.Response('not found', 404);
      }),
    );
    addTearDown(service.dispose);
    try {
      final started = await service.start(
        config: config(
          serverUrl,
          clientId: clientId,
          authorizationUrl: typedAuthorization,
          tokenUrl: typedToken,
        ),
      );
      return (started: started, code: null, requests: requests);
    } on McpOAuthException catch (error) {
      return (started: null, code: error.code, requests: requests);
    }
  }

  test('a discovered plaintext endpoint is refused unless the connector is '
      'http on that host', () async {
    final offHost = await attempt(
      authorization: 'http://auth.example/authorize',
      token: 'https://auth.example/token',
    );
    expect(offHost.code, McpOAuthFailureCode.metadataUnavailable);
    expect(
      offHost.requests.where(
        (request) =>
            request.startsWith('POST') && request.contains('auth.example'),
      ),
      isEmpty,
      reason: 'nothing carrying a credential was sent to the untrusted host',
    );

    final tokenOnly = await attempt(
      authorization: 'https://auth.example/authorize',
      token: 'http://auth.example/token',
    );
    expect(
      tokenOnly.code,
      McpOAuthFailureCode.metadataUnavailable,
      reason: 'the code and verifier must not travel over plaintext',
    );

    // Same host as the connector, but the connector is HTTPS: no fallback.
    final sameHost = await attempt(
      authorization: 'http://mcp.example/authorize',
      token: 'http://mcp.example/token',
    );
    expect(sameHost.code, McpOAuthFailureCode.metadataUnavailable);

    // A connector the user typed as HTTP is the trust anchor for its host.
    final typedHttpConnector = await attempt(
      serverUrl: 'http://mcp.example/mcp',
      authorization: 'http://mcp.example/authorize',
      token: 'http://mcp.example/token',
    );
    expect(typedHttpConnector.code, isNull);
    expect(
      Uri.parse(
        typedHttpConnector.started!['authorization_url'] as String,
      ).host,
      'mcp.example',
    );
  });

  test('plaintext stays allowed on loopback', () async {
    final result = await attempt(
      authorization: 'http://127.0.0.1:8080/authorize',
      token: 'http://localhost:8080/token',
    );

    expect(result.code, isNull);
    expect(
      Uri.parse(result.started!['authorization_url'] as String).scheme,
      'http',
    );
  });

  test('a user-typed http endpoint pair is used as typed', () async {
    final service = McpOAuthService(
      client: MockClient((request) async => http.Response('not found', 404)),
    );
    addTearDown(service.dispose);

    final started = await service.start(
      config: config(
        'https://mcp.example/mcp',
        authorizationUrl: 'http://typed.example/authorize',
        tokenUrl: 'http://typed.example/token',
      ),
    );

    expect(
      Uri.parse(started['authorization_url'] as String).toString(),
      startsWith('http://typed.example/authorize'),
    );
  });

  test('issuer metadata off loopback is refused before it is requested', () async {
    final requests = <String>[];
    final service = McpOAuthService(
      client: MockClient((request) async {
        requests.add('${request.method} ${request.url}');
        if (request.url.path == '/.well-known/oauth-protected-resource/mcp') {
          return json({
            'authorization_servers': ['http://issuer.example'],
          });
        }
        return http.Response('not found', 404);
      }),
    );
    addTearDown(service.dispose);

    await expectLater(
      service.start(config: config('https://mcp.example/mcp')),
      throwsA(
        isA<McpOAuthException>().having(
          (error) => error.code,
          'code',
          McpOAuthFailureCode.metadataUnavailable,
        ),
      ),
    );
    expect(
      requests.where((request) => request.contains('issuer.example')),
      isEmpty,
    );
  });

  test('an untrusted registration endpoint is never used', () async {
    final result = await attempt(
      authorization: 'https://auth.example/authorize',
      token: 'https://auth.example/token',
      clientId: null,
      extra: const {'registration_endpoint': 'http://auth.example/register'},
    );

    expect(result.code, McpOAuthFailureCode.registrationUnavailable);
    expect(
      result.requests.where((request) => request.contains('/register')),
      isEmpty,
    );
  });

  test('an OAuth request never follows a redirect', () async {
    final followed = <bool>[];
    final service = McpOAuthService(
      client: MockClient((request) async {
        followed.add(request.followRedirects);
        return http.Response(
          '',
          HttpStatus.found,
          headers: const {'location': 'http://elsewhere.example/steal'},
        );
      }),
    );
    addTearDown(service.dispose);

    await expectLater(
      service.start(config: config('https://mcp.example/mcp')),
      throwsA(isA<McpOAuthException>()),
    );
    expect(followed, isNotEmpty);
    expect(followed, everyElement(isFalse));
  });

  test(
    'an entry without the offline capability sends no extra parameter',
    () async {
    final service = McpOAuthService(
      client: MockClient(
        (request) async => http.Response('not found', 404),
      ),
    );
    addTearDown(service.dispose);

    final started = await service.start(
      config: McpServerConfig(
        name: 'plain',
        serverUrl: 'https://plain.example/mcp',
        authType: McpAuthType.oauth,
        oauthClientId: 'client-1',
        oauthAuthUrl: 'https://plain.example/authorize',
        oauthTokenUrl: 'https://plain.example/token',
      ),
    );

    final query = Uri.parse(
      started['authorization_url'] as String,
    ).queryParameters;
    expect(query.containsKey('access_type'), isFalse);
  });

  test('a declared offline capability asks for a renewable grant', () async {
    final service = McpOAuthService(
      client: MockClient(
        (request) async => http.Response('not found', 404),
      ),
    );
    addTearDown(service.dispose);

    final started = await service.start(
      config: McpServerConfig(
        name: 'renewable',
        serverUrl: 'https://renewable.example/mcp',
        authType: McpAuthType.oauth,
        oauthClientId: 'client-1',
        oauthAuthUrl: 'https://renewable.example/authorize',
        oauthTokenUrl: 'https://renewable.example/token',
      ),
      offlineAccess: true,
    );

    final query = Uri.parse(
      started['authorization_url'] as String,
    ).queryParameters;
    expect(query['access_type'], 'offline');
  });
}
