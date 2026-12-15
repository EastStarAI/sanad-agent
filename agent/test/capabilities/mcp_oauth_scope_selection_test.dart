import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_oauth_service.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:test/test.dart';

/// The scope parameter of an MCP authorization request.
///
/// Task 546 — Atlassian's protected-resource metadata advertises classic
/// resource scopes while sending no `scope` parameter let the provider grant
/// its agent-interface default set, which its Jira tools reject. The request
/// now uses the catalog's pinned scopes when an entry has them, otherwise the
/// bounded RFC 9728 protected-resource `scopes_supported` list.
void main() {
  const atlassianResourceScopes = <String>[
    'read:me',
    'read:account',
    'offline_access',
    'email',
    'read:jira-work',
    'write:jira-work',
    'search:confluence',
    'read:confluence-user',
    'read:page:confluence',
    'write:page:confluence',
    'read:comment:confluence',
    'write:comment:confluence',
    'read:space:confluence',
    'read:hierarchical-content:confluence',
    'write:component:compass',
    'read:component:compass',
    'read:scorecard:compass',
    'write:scorecard:compass',
    'read:event:compass',
    'read:metric:compass',
    'read:all:twg',
    'write:all:twg',
  ];

  McpServerConfig config() => McpServerConfig(
    name: 'scoped',
    serverUrl: 'https://mcp.example/mcp',
    authType: McpAuthType.oauth,
    oauthClientId: 'client-1',
  );

  http.Response json(Object body) => http.Response(jsonEncode(body), 200);

  http.Client metadataClient({
    bool includeResourceScopes = true,
    Object? resourceScopes,
    Object? serverScopes,
  }) => MockClient((request) async {
    if (request.url.path == '/.well-known/oauth-protected-resource/mcp') {
      return json({
        'resource': 'https://mcp.example/mcp',
        'authorization_servers': ['https://as.example'],
        if (includeResourceScopes) 'scopes_supported': resourceScopes,
      });
    }
    if (request.url.path == '/.well-known/oauth-authorization-server') {
      return json({
        'authorization_endpoint': 'https://as.example/authorize',
        'token_endpoint': 'https://as.example/token',
        'scopes_supported': ?serverScopes,
      });
    }
    return http.Response('not found', 404);
  });

  Future<Map<String, dynamic>> startWith({
    List<String> pinned = const <String>[],
    bool includeResourceScopes = true,
    Object? resourceScopes,
    Object? serverScopes,
  }) async {
    final service = McpOAuthService(
      client: metadataClient(
        includeResourceScopes: includeResourceScopes,
        resourceScopes: resourceScopes,
        serverScopes: serverScopes,
      ),
    );
    addTearDown(service.dispose);
    return service.start(config: config(), scopes: pinned);
  }

  Map<String, String> query(Map<String, dynamic> started) =>
      Uri.parse(started['authorization_url'] as String).queryParameters;

  group('scope selection', () {
    test(
      'advertised resource scopes are requested when nothing is pinned',
      () async {
        final started = await startWith(
          resourceScopes: atlassianResourceScopes,
        );

        expect(query(started)['scope'], atlassianResourceScopes.join(' '));
        expect(started['requested_scopes'], atlassianResourceScopes);
      },
    );

    test('pinned catalog scopes win over advertised resource scopes', () async {
      final started = await startWith(
        pinned: const <String>['mcp:connect'],
        resourceScopes: atlassianResourceScopes,
      );

      expect(query(started)['scope'], 'mcp:connect');
      expect(started['requested_scopes'], const <String>['mcp:connect']);
    });

    test(
      'pinned catalog scopes still win over a malformed advertised list',
      () async {
        final started = await startWith(
          pinned: const <String>['mcp:connect'],
          resourceScopes: const <Object?>['read:jira-work', 7],
        );

        expect(query(started)['scope'], 'mcp:connect');
        expect(started['requested_scopes'], const <String>['mcp:connect']);
      },
    );

    test(
      'no advertised scopes keeps the previous request with no scope',
      () async {
        final omitted = await startWith(includeResourceScopes: false);
        expect(query(omitted).containsKey('scope'), isFalse);
        expect(omitted.containsKey('requested_scopes'), isFalse);

        final empty = await startWith(resourceScopes: const <String>[]);
        expect(query(empty).containsKey('scope'), isFalse);
        expect(empty.containsKey('requested_scopes'), isFalse);
      },
    );

    test(
      'authorization-server scopes_supported alone is not requested',
      () async {
        final started = await startWith(
          resourceScopes: const <String>[],
          serverScopes: const <String>['server-wide-scope'],
        );

        expect(query(started).containsKey('scope'), isFalse);
        expect(started.containsKey('requested_scopes'), isFalse);
      },
    );

    test('normalizes trimmed advertised scopes and drops duplicates', () async {
      final started = await startWith(
        resourceScopes: const <Object?>[
          ' read:jira-work ',
          'read:jira-work',
          'write:jira-work',
        ],
      );

      expect(query(started)['scope'], 'read:jira-work write:jira-work');
      expect(started['requested_scopes'], const <String>[
        'read:jira-work',
        'write:jira-work',
      ]);
    });
  });

  group('malformed or oversized advertised scopes are rejected', () {
    final cases = <String, Object?>{
      'not a list': 'read:jira-work',
      'null': null,
      'non-string item': const <Object?>['read:jira-work', 7],
      'empty token': const <String>[''],
      'whitespace inside token': const <String>['read jira'],
      'malformed token after a valid one': const <String>[
        'read:jira-work',
        'write jira',
      ],
      'control character': const <String>['read\njira'],
      'overlong token': <String>[List.filled(65, 'a').join()],
      'too many scopes': List<String>.generate(65, (index) => 'scope$index'),
      'joined request too long': List<String>.generate(
        33,
        (index) => 'scope$index'.padRight(64, 'x'),
      ),
    };

    for (final entry in cases.entries) {
      test('rejects ${entry.key}', () async {
        final started = await startWith(resourceScopes: entry.value);

        expect(query(started).containsKey('scope'), isFalse);
        expect(started.containsKey('requested_scopes'), isFalse);
      });
    }
  });
}
