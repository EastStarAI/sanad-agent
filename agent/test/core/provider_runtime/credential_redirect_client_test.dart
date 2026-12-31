import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:sanad_agent/core/provider_runtime/credential_redirect_client.dart';
import 'package:test/test.dart';

/// Deterministic transport: answers by exact URL, records every request, and
/// never follows a redirect itself. No network, no real key.
class _RecordingClient extends http.BaseClient {
  _RecordingClient(this._routes);

  final Map<String, http.StreamedResponse Function(http.BaseRequest)> _routes;
  final List<http.BaseRequest> requests = [];
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    final handler = _routes[request.url.toString()];
    if (handler == null) {
      return _respond(404, body: 'unrouted');
    }
    return handler(request);
  }

  @override
  void close() => closed = true;
}

http.StreamedResponse _respond(
  int status, {
  Map<String, String> headers = const {},
  String body = '',
}) => http.StreamedResponse(
  Stream.value(utf8.encode(body)),
  status,
  headers: headers,
);

void main() {
  const apiKey = 'sk-test-fixture-key';

  group('CredentialRedirectClient', () {
    test(
      'refuses a cross-host redirect carrying x-api-key (discovery style)',
      () async {
        final inner = _RecordingClient({
          'https://proxy.example.com/v1/models': (_) => _respond(
            302,
            headers: {'location': 'https://evil.example.com/v1/models'},
          ),
        });
        final client = CredentialRedirectClient(inner);

        await expectLater(
          client.get(
            Uri.parse('https://proxy.example.com/v1/models'),
            headers: {'x-api-key': apiKey},
          ),
          throwsA(isA<CrossOriginRedirectException>()),
        );
        // The credential reached the configured origin exactly once and was
        // never sent anywhere else.
        expect(inner.requests, hasLength(1));
        expect(inner.requests.single.headers['x-api-key'], apiKey);
      },
    );

    test(
      'refuses a POST 303 that downgrades scheme on the same host',
      () async {
        final inner = _RecordingClient({
          'https://api.example.com/v1/chat/completions': (_) => _respond(
            303,
            headers: {'location': 'http://api.example.com/v1/chat/completions'},
          ),
        });
        final client = CredentialRedirectClient(inner);

        await expectLater(
          client.post(
            Uri.parse('https://api.example.com/v1/chat/completions'),
            headers: {'Authorization': 'Bearer $apiKey'},
            body: '{"model":"m"}',
          ),
          throwsA(isA<CrossOriginRedirectException>()),
        );
        expect(inner.requests, hasLength(1));
        expect(inner.requests.single.method, 'POST');
      },
    );

    test('refuses a redirect that only changes the port', () async {
      final inner = _RecordingClient({
        'https://api.example.com:8443/v1/models': (_) => _respond(
          302,
          headers: {'location': 'https://api.example.com:9999/v1/models'},
        ),
      });
      final client = CredentialRedirectClient(inner);

      await expectLater(
        client.get(
          Uri.parse('https://api.example.com:8443/v1/models'),
          headers: {'Authorization': 'Bearer $apiKey'},
        ),
        throwsA(isA<CrossOriginRedirectException>()),
      );
      expect(inner.requests, hasLength(1));
    });

    test(
      'follows a same-origin relative redirect and keeps the credential',
      () async {
        final inner = _RecordingClient({
          'https://proxy.example.com/v1/models': (_) =>
              _respond(302, headers: {'location': '/v1/models-canonical'}),
          'https://proxy.example.com/v1/models-canonical': (_) =>
              _respond(200, body: '{"data":[]}'),
        });
        final client = CredentialRedirectClient(inner);

        final response = await client.get(
          Uri.parse('https://proxy.example.com/v1/models'),
          headers: {'x-api-key': apiKey},
        );

        expect(response.statusCode, 200);
        expect(response.body, '{"data":[]}');
        expect(inner.requests, hasLength(2));
        expect(
          inner.requests[1].url.toString(),
          'https://proxy.example.com/v1/models-canonical',
        );
        expect(inner.requests[1].headers['x-api-key'], apiKey);
      },
    );

    test(
      'preserves method and body for a same-origin 307 POST (streaming chat shape)',
      () async {
        final inner = _RecordingClient({
          'https://api.example.com/v1/messages': (_) => _respond(
            307,
            headers: {'location': 'https://api.example.com/v1/messagesorous'},
          ),
          'https://api.example.com/v1/messagesorous': (_) =>
              _respond(200, body: 'event: done'),
        });
        final client = CredentialRedirectClient.wrap(inner);

        final response = await client.send(
          http.Request('POST', Uri.parse('https://api.example.com/v1/messages'))
            ..headers['x-api-key'] = apiKey
            ..body = '{"stream":true}',
        );

        expect(response.statusCode, 200);
        expect(inner.requests, hasLength(2));
        final second = inner.requests[1] as http.Request;
        expect(second.method, 'POST');
        expect(second.body, '{"stream":true}');
        expect(second.headers['x-api-key'], apiKey);
      },
    );

    test(
      'rewrites a same-origin POST 303 to a bodyless GET (today\'s behaviour)',
      () async {
        final inner = _RecordingClient({
          'https://api.example.com/v1/old': (_) =>
              _respond(303, headers: {'location': '/v1/new'}),
          'https://api.example.com/v1/new': (_) => _respond(200, body: 'ok'),
        });
        final client = CredentialRedirectClient.wrap(inner);

        final response = await client.post(
          Uri.parse('https://api.example.com/v1/old'),
          headers: {'Authorization': 'Bearer $apiKey'},
          body: '{"a":1}',
        );

        expect(response.statusCode, 200);
        final second = inner.requests[1] as http.Request;
        expect(second.method, 'GET');
        expect(second.body, isEmpty);
      },
    );

    test('returns a redirect without Location untouched', () async {
      final inner = _RecordingClient({
        'https://api.example.com/v1/models': (_) => _respond(302),
      });
      final client = CredentialRedirectClient(inner);

      final response = await client.get(
        Uri.parse('https://api.example.com/v1/models'),
        headers: {'Authorization': 'Bearer $apiKey'},
      );

      expect(response.statusCode, 302);
      expect(inner.requests, hasLength(1));
    });

    test('closing the guard closes the wrapped client', () {
      final inner = _RecordingClient({});
      CredentialRedirectClient(inner).close();
      expect(inner.closed, isTrue);
    });
  });
}
