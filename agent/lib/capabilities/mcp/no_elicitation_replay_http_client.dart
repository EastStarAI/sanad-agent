import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:mcp_client/mcp_client.dart';

/// HTTP client decorator that keeps a managed call from being replayed after
/// an elicitation exchange on the 2026-07-28 stateless path.
///
/// `mcp_client` 3.0.2 retries a stateless request once when its response
/// stream ends without a response (`errorNetwork`) and re-runs `tools/call`
/// from the start on `errorHeaderMismatch`. Either retry can land on the
/// follow-up request carrying `inputResponses`, replaying a non-idempotent
/// action the user already confirmed. This decorator replaces those two error
/// codes with `errorInternal` on such a request (and closes a response stream
/// that drops before answering with the same error), so the managed
/// no-replay-after-elicitation rule holds without changing the library.
class NoElicitationReplayHttpClient extends http.BaseClient {
  NoElicitationReplayHttpClient(this._inner);

  final http.Client _inner;

  @override
  void close() => _inner.close();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final requestId = _elicitationContinuationId(request);
    if (requestId == null) return _inner.send(request);

    final http.StreamedResponse response;
    try {
      response = await _inner.send(request);
    } catch (_) {
      return _jsonErrorResponse(request, requestId);
    }

    final contentType = response.headers['content-type']?.toLowerCase() ?? '';
    if (contentType.startsWith('text/event-stream')) {
      return _guardEventStream(response, request, requestId);
    }
    if (contentType.startsWith('application/json') ||
        response.statusCode >= 400) {
      return _guardJsonResponse(response, request, requestId);
    }
    return response;
  }

  /// The JSON-RPC id when [request] is an MRTR continuation (already carries
  /// the server's `inputResponses` or `requestState`).
  Object? _elicitationContinuationId(http.BaseRequest request) {
    if (request is! http.Request || request.method != 'POST') return null;
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(request.bodyBytes));
    } catch (_) {
      return null;
    }
    if (decoded is! Map) return null;
    final params = decoded['params'];
    if (params is! Map) return null;
    if (!params.containsKey('inputResponses') &&
        !params.containsKey('requestState')) {
      return null;
    }
    return decoded['id'];
  }

  Future<http.StreamedResponse> _guardJsonResponse(
    http.StreamedResponse response,
    http.BaseRequest request,
    Object? requestId,
  ) async {
    final List<int> bytes;
    try {
      bytes = await response.stream.toBytes();
    } catch (_) {
      return _jsonErrorResponse(request, requestId);
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      return _rebuild(response, request, bytes);
    }
    if (decoded is Map &&
        decoded['id'] == requestId &&
        _isRetriedCode(decoded['error'])) {
      return _jsonErrorResponse(request, requestId);
    }
    return _rebuild(response, request, bytes);
  }

  http.StreamedResponse _guardEventStream(
    http.StreamedResponse response,
    http.BaseRequest request,
    Object? requestId,
  ) => http.StreamedResponse(
    _guardSseStream(response.stream, requestId),
    response.statusCode,
    contentLength: response.contentLength,
    request: request,
    headers: response.headers,
    isRedirect: response.isRedirect,
    persistentConnection: response.persistentConnection,
    reasonPhrase: response.reasonPhrase,
  );

  Stream<List<int>> _guardSseStream(
    Stream<List<int>> input,
    Object? requestId,
  ) async* {
    var delivered = false;
    final eventLines = <String>[];
    final dataLines = <String>[];

    List<String> takeEvent() {
      final outgoing = <String>[];
      String? rewrittenData;
      if (dataLines.isNotEmpty) {
        Object? decoded;
        try {
          decoded = jsonDecode(dataLines.join('\n'));
        } catch (_) {
          decoded = null;
        }
        if (decoded is Map &&
            decoded['id'] == requestId &&
            decoded['method'] == null) {
          delivered = true;
          if (_isRetriedCode(decoded['error'])) {
            final error = Map<String, dynamic>.from(decoded['error'] as Map);
            final rewritten = <String, dynamic>{
              ...Map<String, dynamic>.from(decoded),
              'error': {
                ...error,
                'code': McpProtocol.errorInternal,
                'message': _retainedMessage,
              },
            };
            rewrittenData = jsonEncode(rewritten);
          }
        }
      }
      for (final line in eventLines) {
        if (rewrittenData != null && line.startsWith('data:')) continue;
        outgoing.add(line);
      }
      if (rewrittenData != null) outgoing.add('data: $rewrittenData');
      eventLines.clear();
      dataLines.clear();
      return outgoing;
    }

    try {
      await for (final line
          in input
              .transform(const Utf8Decoder(allowMalformed: true))
              .transform(const LineSplitter())) {
        if (line.isEmpty) {
          for (final out in takeEvent()) {
            yield utf8.encode('$out\n');
          }
          yield const [10];
          continue;
        }
        eventLines.add(line);
        if (line.startsWith('data:')) {
          var value = line.substring(5);
          if (value.startsWith(' ')) value = value.substring(1);
          dataLines.add(value);
        }
      }
    } catch (_) {
      // An interrupted response stream is treated like one that ended without
      // answering: the terminal error below is delivered instead of letting
      // the transport report `errorNetwork` and the client re-send the call.
    }
    for (final out in takeEvent()) {
      yield utf8.encode('$out\n');
    }
    yield const [10];
    if (!delivered) {
      final body = jsonEncode({
        'jsonrpc': '2.0',
        'id': requestId,
        'error': {
          'code': McpProtocol.errorInternal,
          'message': _retainedMessage,
        },
      });
      yield utf8.encode('data: $body\n\n');
    }
  }

  static const String _retainedMessage =
      'The call exchanged an elicitation and its response was not received; '
      'it was not replayed.';

  static bool _isRetriedCode(Object? error) {
    if (error is! Map) return false;
    final code = error['code'];
    return code == McpProtocol.errorNetwork ||
        code == McpProtocol.errorHeaderMismatch;
  }

  http.StreamedResponse _jsonErrorResponse(
    http.BaseRequest request,
    Object? requestId,
  ) {
    final bytes = utf8.encode(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': requestId,
        'error': {
          'code': McpProtocol.errorInternal,
          'message': _retainedMessage,
        },
      }),
    );
    return http.StreamedResponse(
      Stream.value(bytes),
      200,
      contentLength: bytes.length,
      request: request,
      headers: const {'content-type': 'application/json'},
    );
  }

  http.StreamedResponse _rebuild(
    http.StreamedResponse response,
    http.BaseRequest request,
    List<int> bytes,
  ) => http.StreamedResponse(
    Stream.value(bytes),
    response.statusCode,
    contentLength: bytes.length,
    request: request,
    headers: response.headers,
    isRedirect: response.isRedirect,
    persistentConnection: response.persistentConnection,
    reasonPhrase: response.reasonPhrase,
  );
}
