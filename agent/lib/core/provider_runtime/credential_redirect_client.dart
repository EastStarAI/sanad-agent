import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// Thrown when a credential-bearing request is redirected to another origin.
///
/// Carries origins only (scheme, host, effective port) — never a path, query,
/// userinfo, header, or credential — so it is safe to surface in a failure
/// projection or a log line.
class CrossOriginRedirectException implements Exception {
  const CrossOriginRedirectException({
    required this.fromOrigin,
    required this.toOrigin,
  });

  final String fromOrigin;
  final String toOrigin;

  @override
  String toString() =>
      'Refused credential redirect from $fromOrigin to $toOrigin.';
}

String _originOf(Uri uri) {
  final port = _effectivePort(uri);
  final isDefault =
      (uri.scheme == 'http' && port == 80) ||
      (uri.scheme == 'https' && port == 443);
  return '${uri.scheme}://${uri.host}${isDefault ? '' : ':$port'}';
}

int _effectivePort(Uri uri) {
  if (uri.hasPort && uri.port != 0) return uri.port;
  return switch (uri.scheme) {
    'https' => 443,
    'http' => 80,
    _ => uri.port,
  };
}

bool _isSameOrigin(Uri a, Uri b) =>
    a.scheme.toLowerCase() == b.scheme.toLowerCase() &&
    a.host.toLowerCase() == b.host.toLowerCase() &&
    _effectivePort(a) == _effectivePort(b);

/// The one redirect owner for every request that carries a provider
/// credential (discovery, test, and runtime chat).
///
/// The wrapped client never follows redirects itself (`followRedirects` is
/// forced off, the same fail-closed shape the cloud dictation transport
/// uses): each 3xx is inspected here. A redirect to another origin — scheme,
/// host, or port — is refused with [CrossOriginRedirectException] before the
/// credential header can reach it, for both `Authorization` and custom
/// API-key headers. A same-origin redirect is replayed exactly as the
/// underlying client would have followed it: method and body survive 307/308,
/// a POST becomes a bodyless GET on 301/302/303, and GET/HEAD are unchanged.
class CredentialRedirectClient extends http.BaseClient {
  CredentialRedirectClient(this._inner);

  /// Wraps [inner] unless it already carries the guard, so layered call
  /// sites (adapter field, then request transport) never double-guard.
  factory CredentialRedirectClient.wrap(http.Client inner) =>
      inner is CredentialRedirectClient
      ? inner
      : CredentialRedirectClient(inner);

  final http.Client _inner;

  static const _maxRedirects = 5;
  static const _redirectStatuses = {301, 302, 303, 307, 308};

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final headers = Map<String, String>.from(request.headers);
    // Only a plain Request can be replayed hop to hop; a streamed or
    // multipart body is single-use. No provider adapter sends those — if one
    // ever does, a same-origin redirect surfaces as its raw 3xx answer
    // instead of being followed blindly.
    final bodyBytes = request is http.Request
        ? Uint8List.fromList(request.bodyBytes)
        : null;
    var method = request.method;
    var url = request.url;
    var body = bodyBytes;

    for (var hop = 0; ; hop++) {
      final attempt = http.Request(method, url)
        ..followRedirects = false
        ..maxRedirects = 0
        ..headers.addAll(headers);
      if (body != null && body.isNotEmpty) {
        attempt.bodyBytes = body;
      }
      final response = await _inner.send(attempt);
      if (!_redirectStatuses.contains(response.statusCode)) {
        return response;
      }
      final location = response.headers['location'];
      if (location == null || location.isEmpty) {
        return response;
      }
      final Uri target;
      try {
        target = url.resolve(location);
      } on FormatException {
        return response;
      }
      try {
        await response.stream.drain<void>();
      } on Object {
        // A broken redirect body does not change the decision below.
      }
      if (!_isSameOrigin(url, target) ||
          target.userInfo.isNotEmpty ||
          (target.scheme != 'http' && target.scheme != 'https')) {
        throw CrossOriginRedirectException(
          fromOrigin: _originOf(url),
          toOrigin: _originOf(target),
        );
      }
      if (bodyBytes == null || hop >= _maxRedirects) {
        // Either the hop cannot be replayed, or the redirect budget is spent:
        // hand the 3xx back so the caller fails on status, never follows.
        // Rebuild a response because the drained stream is spent.
        return http.StreamedResponse(
          Stream<List<int>>.value(const []),
          response.statusCode,
          headers: response.headers,
          reasonPhrase: response.reasonPhrase,
        );
      }
      // Follow like the underlying client: 303 always rewrites to a bodyless
      // GET (except HEAD); 301/302 rewrite POST the same way; 307/308 and
      // GET/HEAD keep method and body.
      final rewriteToGet =
          method != 'HEAD' &&
          (response.statusCode == 303 ||
              ((response.statusCode == 301 || response.statusCode == 302) &&
                  method == 'POST'));
      url = target;
      if (rewriteToGet) {
        method = 'GET';
        body = null;
        headers.removeWhere(
          (key, _) =>
              key.toLowerCase() == 'content-type' ||
              key.toLowerCase() == 'content-length',
        );
      }
    }
  }

  @override
  void close() => _inner.close();
}
