import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:sanad_agent/core/provider_runtime/credential_redirect_client.dart';
import 'package:test/test.dart';

/// Deterministic transport: answers by exact URL, records every request, and
/// never follows a redirect itself. No network, no real key.
class _RecordingClient extends http.BaseClient {
  _RecordingClient(this._routes);

  final Map<String, FutureOr<http.StreamedResponse> Function(http.BaseRequest)>
  _routes;
  final List<http.BaseRequest> requests = [];
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    final handler = _routes[request.url.toString()];
    if (handler == null) {
      return _respond(404, body: 'unrouted');
    }
    return await handler(request);
  }

  @override
  void close() => closed = true;
}

/// First send answers a same-origin redirect whose body never finishes;
/// close() cancels that body, as a real client close drops in-flight
/// responses. Any later send fails because the client is closed.
class _DrainThenCloseClient extends http.BaseClient {
  final StreamController<List<int>> _body = StreamController<List<int>>();
  final Completer<void> firstSeen = Completer<void>();
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (closed) throw StateError('client is closed');
    if (!firstSeen.isCompleted) firstSeen.complete();
    return http.StreamedResponse(
      _body.stream,
      302,
      headers: {'location': '/final'},
    );
  }

  @override
  void close() {
    closed = true;
    if (!_body.isClosed) unawaited(_body.close());
  }
}

/// First send redirects same-origin; the second send waits until close().
class _HangingSecondHopClient extends http.BaseClient {
  final List<http.BaseRequest> requests = [];
  final Completer<void> secondSeen = Completer<void>();
  final Completer<http.StreamedResponse> _gate =
      Completer<http.StreamedResponse>();
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    requests.add(request);
    if (requests.length == 1) {
      return Future.value(
        _respond(302, headers: {'location': '/final'}),
      );
    }
    if (!secondSeen.isCompleted) secondSeen.complete();
    return _gate.future;
  }

  @override
  void close() {
    closed = true;
    if (!_gate.isCompleted) {
      _gate.completeError(StateError('client closed'));
    }
  }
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
      'follows a same-origin 307 for GET, as the native client does',
      () async {
        final inner = _RecordingClient({
          'https://proxy.example.com/v1/models': (_) => _respond(
            307,
            headers: {'location': 'https://proxy.example.com/v1/models2'},
          ),
          'https://proxy.example.com/v1/models2': (_) =>
              _respond(200, body: '{"data":[]}'),
        });
        final client = CredentialRedirectClient.wrap(inner);

        final response = await client.get(
          Uri.parse('https://proxy.example.com/v1/models'),
          headers: {'x-api-key': apiKey},
        );

        expect(response.statusCode, 200);
        expect(inner.requests, hasLength(2));
        expect(inner.requests[1].headers['x-api-key'], apiKey);
      },
    );

    test(
      'does not replay a same-origin POST on 307: the 3xx comes back',
      () async {
        final inner = _RecordingClient({
          'https://api.example.com/v1/messages': (_) => _respond(
            307,
            headers: {'location': 'https://api.example.com/v1/messages2'},
            body: 'redirect-body',
          ),
        });
        final client = CredentialRedirectClient.wrap(inner);

        final response = await client.post(
          Uri.parse('https://api.example.com/v1/messages'),
          headers: {'x-api-key': apiKey},
          body: '{"stream":true}',
        );

        expect(response.statusCode, 307);
        expect(response.body, 'redirect-body');
        expect(inner.requests, hasLength(1));
      },
    );

    test(
      'does not follow a same-origin POST on 301: the 3xx comes back',
      () async {
        final inner = _RecordingClient({
          'https://api.example.com/v1/old': (_) => _respond(
            301,
            headers: {'location': 'https://api.example.com/v1/new'},
            body: 'moved',
          ),
        });
        final client = CredentialRedirectClient.wrap(inner);

        final response = await client.post(
          Uri.parse('https://api.example.com/v1/old'),
          headers: {'Authorization': 'Bearer $apiKey'},
          body: '{"a":1}',
        );

        expect(response.statusCode, 301);
        expect(response.body, 'moved');
        expect(inner.requests, hasLength(1));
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

    test(
      'refuses a cross-origin redirect promptly without waiting for its body, and cancels it',
      () async {
        var cancelled = false;
        final controller = StreamController<List<int>>(
          onCancel: () {
            cancelled = true;
          },
        );
        addTearDown(controller.close);
        final inner = _RecordingClient({
          'https://api.example.com/v1/models': (_) => http.StreamedResponse(
            controller.stream,
            302,
            headers: {'location': 'https://evil.example.com/v1/models'},
          ),
        });
        final client = CredentialRedirectClient(inner);

        await expectLater(
          client
              .get(
                Uri.parse('https://api.example.com/v1/models'),
                headers: {'x-api-key': apiKey},
              )
              .timeout(const Duration(seconds: 2)),
          throwsA(isA<CrossOriginRedirectException>()),
        );
        expect(cancelled, isTrue);
        expect(inner.requests, hasLength(1));
      },
    );

    test('closing the guard cancels a send waiting on an allowed hop', () async {
      final inner = _HangingSecondHopClient();
      final client = CredentialRedirectClient(inner);

      final pending = client.get(
        Uri.parse('https://api.example.com/start'),
        headers: {'Authorization': 'Bearer $apiKey'},
      );
      await inner.secondSeen.future;
      client.close();

      await expectLater(pending, throwsA(anything));
      expect(inner.closed, isTrue);
    });

    test('a streamed first send keeps its body intact', () async {
      String? capturedBody;
      final inner = _RecordingClient({
        'https://api.example.com/upload': (request) async {
          final streamed = request as http.StreamedRequest;
          capturedBody = utf8.decode(
            await streamed.finalize().toBytes(),
          );
          return _respond(200, body: 'ok');
        },
      });
      final client = CredentialRedirectClient(inner);

      final request = http.StreamedRequest(
        'POST',
        Uri.parse('https://api.example.com/upload'),
      )..headers['Authorization'] = 'Bearer $apiKey';
      request.sink.add(utf8.encode('streamed-body'));
      // The sink close future completes only once the receiving client has
      // drained the stream, so it is not awaited here.
      unawaited(request.sink.close());
      final response = await client.send(request);

      expect(response.statusCode, 200);
      expect(capturedBody, 'streamed-body');
    });

    test(
      'follows a relative redirect that inherits userinfo from the saved address',
      () async {
        final inner = _RecordingClient({
          'https://user:fixture-pass@proxy.example.com/v1/models': (_) =>
              _respond(302, headers: {'location': '/v1/models2'}),
          'https://user:fixture-pass@proxy.example.com/v1/models2': (_) =>
              _respond(200, body: '{"data":[]}'),
        });
        final client = CredentialRedirectClient(inner);

        final response = await client.get(
          Uri.parse('https://user:fixture-pass@proxy.example.com/v1/models'),
          headers: {'x-api-key': apiKey},
        );

        expect(response.statusCode, 200);
        expect(inner.requests, hasLength(2));
        expect(
          inner.requests[1].url.toString(),
          'https://user:fixture-pass@proxy.example.com/v1/models2',
        );
      },
    );

    test(
      'refuses a redirect that itself supplies userinfo, even same-host',
      () async {
        final inner = _RecordingClient({
          'https://proxy.example.com/v1/models': (_) => _respond(
            302,
            headers: {
              'location': 'https://user:fixture-pass@proxy.example.com/v1/m2',
            },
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
        expect(inner.requests, hasLength(1));
      },
    );

    test(
      'POST 303 from a userinfo address follows the relative hop bodyless, keeping Content-Type at length zero',
      () async {
        final inner = _RecordingClient({
          'https://user:fixture-pass@api.example.com/old': (_) =>
              _respond(303, headers: {'location': '/new'}),
          'https://user:fixture-pass@api.example.com/new': (_) =>
              _respond(200, body: 'ok'),
        });
        final client = CredentialRedirectClient.wrap(inner);

        final response = await client.send(
          http.Request('POST', Uri.parse('https://user:fixture-pass@api.example.com/old'))
            ..headers['Authorization'] = 'Bearer $apiKey'
            ..headers['Content-Type'] = 'application/json'
            ..body = '{"a":1}',
        );

        expect(response.statusCode, 200);
        expect(inner.requests, hasLength(2));
        final second = inner.requests[1] as http.Request;
        expect(second.method, 'GET');
        expect(second.body, isEmpty);
        expect(second.headers['Content-Type'], 'application/json');
        expect(second.headers['content-length'], '0');
        expect(second.headers['Authorization'], 'Bearer $apiKey');
      },
    );

    test(
      'an allowed hop drains the redirect body to completion before the next send',
      () async {
        var drainCompleted = false;
        Stream<List<int>> finiteBody() async* {
          yield utf8.encode('chunk');
          drainCompleted = true;
        }

        var completedAtSecondSend = false;
        final inner = _RecordingClient({
          'https://proxy.example.com/v1/models': (_) => http.StreamedResponse(
            finiteBody(),
            302,
            headers: {'location': '/v1/models2'},
          ),
          'https://proxy.example.com/v1/models2': (_) {
            completedAtSecondSend = drainCompleted;
            return _respond(200, body: 'ok');
          },
        });
        final client = CredentialRedirectClient(inner);

        final response = await client.get(
          Uri.parse('https://proxy.example.com/v1/models'),
          headers: {'x-api-key': apiKey},
        );

        expect(response.statusCode, 200);
        expect(completedAtSecondSend, isTrue);
      },
    );

    test('closing the guard interrupts an allowed hop drain', () async {
      final inner = _DrainThenCloseClient();
      final client = CredentialRedirectClient(inner);

      final pending = client
          .get(Uri.parse('https://api.example.com/start'))
          .timeout(const Duration(seconds: 5));
      await inner.firstSeen.future;
      client.close();

      await expectLater(pending, throwsA(anything));
      expect(inner.closed, isTrue);
    });

    test('an allowed redirect with a broken body is not followed', () async {
      final failure = StateError('redirect body interrupted');
      final inner = _RecordingClient({
        'https://api.example.com/start': (_) => http.StreamedResponse(
          Stream<List<int>>.error(failure),
          302,
          headers: {'location': '/next'},
        ),
        'https://api.example.com/next': (_) => _respond(200),
      });
      final client = CredentialRedirectClient(inner);
      addTearDown(client.close);

      await expectLater(
        client.get(Uri.parse('https://api.example.com/start')),
        throwsA(same(failure)),
      );
      expect(inner.requests, hasLength(1));
    });

    test('closing the guard closes the wrapped client', () {
      final inner = _RecordingClient({});
      CredentialRedirectClient(inner).close();
      expect(inner.closed, isTrue);
    });
  });
}
