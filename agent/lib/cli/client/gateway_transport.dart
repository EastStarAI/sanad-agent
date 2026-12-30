import 'dart:io';

import 'local_gateway_cli_client.dart' show WebSocketConnector;

/// Transport owners for the local gateway connection.
///
/// [defaultGatewayConnector] is the ordinary connector. [directGatewayConnector]
/// reaches its URI directly — no proxy from the environment (or from a
/// supplied client) and no followed redirect — for runs whose payload must
/// not leave this machine through a proxy or a redirect behind a
/// loopback-looking URL (a `--settings` hooks document, Task 720).
WebSocketConnector directGatewayConnector({
  HttpClient Function()? httpClientFactory,
}) {
  return (uri, {headers, timeout}) async {
    final inner = (httpClientFactory ?? HttpClient.new)();
    inner.findProxy = (_) => 'DIRECT';
    final future = WebSocket.connect(
      uri.toString(),
      headers: headers?.map((k, v) => MapEntry(k, v.toString())),
      customClient: _NoRedirectHttpClient(inner),
    );
    if (timeout != null && timeout > Duration.zero) {
      return future.timeout(timeout);
    }
    return future;
  };
}

/// The ordinary gateway connector: the SDK default transport.
Future<WebSocket> defaultGatewayConnector(
  Uri uri, {
  Map<String, dynamic>? headers,
  Duration? timeout,
}) async {
  final future = WebSocket.connect(
    uri.toString(),
    headers: headers?.map((k, v) => MapEntry(k, v.toString())),
  );
  if (timeout != null && timeout > Duration.zero) {
    return future.timeout(timeout);
  }
  return future;
}

/// Delegating [HttpClient] whose requests never follow a redirect:
/// `WebSocket.connect` issues its handshake through `openUrl`, and redirect
/// following is a per-request switch the SDK does not expose there. Only
/// `openUrl` is exercised by that path; every other member is unreachable
/// and fails loudly through [noSuchMethod].
class _NoRedirectHttpClient implements HttpClient {
  _NoRedirectHttpClient(this._inner);

  final HttpClient _inner;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    final request = await _inner.openUrl(method, url);
    request.followRedirects = false;
    request.maxRedirects = 0;
    return request;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}
