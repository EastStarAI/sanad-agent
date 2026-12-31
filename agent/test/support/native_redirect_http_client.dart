import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// Emulates dart:io's native redirect following closely enough for guard
/// tests: when [http.BaseRequest.followRedirects] is true (the default), a
/// redirect status with a Location is followed (POST 303 becomes a bodyless
/// GET), `Authorization` is stripped on a host change, and every other
/// header — the custom API-key headers the guard exists to contain — is
/// carried to the target. A correctly guarded caller sets followRedirects
/// off, so exactly one request is ever recorded.
class NativeRedirectClient extends http.BaseClient {
  NativeRedirectClient(this._handler);

  final FutureOr<http.StreamedResponse> Function(http.BaseRequest request)
  _handler;
  final List<http.BaseRequest> requests = [];
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    final response = await _handler(request);
    const redirectStatuses = {301, 302, 303, 307, 308};
    final location = response.headers['location'];
    if (!request.followRedirects ||
        !redirectStatuses.contains(response.statusCode) ||
        location == null ||
        location.isEmpty) {
      return response;
    }
    await response.stream.drain<void>();
    final target = request.url.resolve(location);
    final becomesGet = request.method == 'POST' && response.statusCode == 303;
    final headers = Map<String, String>.from(request.headers);
    if (target.host != request.url.host) {
      headers.remove('Authorization');
    }
    if (becomesGet) {
      headers.removeWhere(
        (key, _) =>
            key.toLowerCase() == 'content-type' ||
            key.toLowerCase() == 'content-length',
      );
    }
    final next = http.Request(becomesGet ? 'GET' : request.method, target)
      ..headers.addAll(headers);
    final originalBody = request is http.Request ? request.bodyBytes : null;
    if (!becomesGet && originalBody != null && originalBody.isNotEmpty) {
      next.bodyBytes = Uint8List.fromList(originalBody);
    }
    return send(next);
  }

  @override
  void close() => closed = true;
}
