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
/// credential (discovery, test, runtime chat, token exchange).
///
/// The wrapped client never follows redirects itself (`followRedirects` is
/// forced off): each 3xx is inspected from its headers, before its body is
/// waited on. A redirect to another origin — scheme, host, or port — is
/// refused with [CrossOriginRedirectException] and the 3xx stream is
/// cancelled, before the credential header can reach it, for both
/// `Authorization` and custom API-key headers. Userinfo the redirect itself
/// supplies is refused the same way; userinfo merely inherited from the
/// saved address through a relative Location is part of that address and
/// follows the ordinary same-origin rule. Inside the same origin the guard
/// follows exactly what Dart's native client followed: GET and HEAD on any
/// redirect status, and POST only on 303 (as a bodyless GET that keeps the
/// copied headers, Content-Type included, at length zero). An allowed hop
/// drains the old response like the native client — connection reuse and
/// proxy sessions survive — and a close interrupts that drain. Every other
/// same-origin 3xx — POST on 301/302/307/308 included — comes back
/// untouched, exactly as the native client left it. With `followRedirects`
/// false (OpenCode Zen) a same-origin 3xx is never followed either.
class CredentialRedirectClient extends http.BaseClient {
  CredentialRedirectClient(this._inner, {bool followRedirects = true})
    : _followRedirects = followRedirects;

  /// Wraps [inner] unless it already carries the guard, so layered call
  /// sites (adapter field, then request transport) never double-guard.
  /// A following guard is replaced when the caller must not follow.
  factory CredentialRedirectClient.wrap(
    http.Client inner, {
    bool followRedirects = true,
  }) {
    if (inner is! CredentialRedirectClient) {
      return CredentialRedirectClient(inner, followRedirects: followRedirects);
    }
    return followRedirects || !inner._followRedirects
        ? inner
        : CredentialRedirectClient(inner._inner, followRedirects: false);
  }

  final http.Client _inner;
  final bool _followRedirects;

  static const _maxRedirects = 5;
  static const _redirectStatuses = {301, 302, 303, 307, 308};

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    var headers = Map<String, String>.from(request.headers);
    // Captured only so a same-origin GET/HEAD hop can be replayed. The first
    // send always passes the caller's request through untouched, streamed
    // body included.
    final bodyBytes = request is http.Request
        ? Uint8List.fromList(request.bodyBytes)
        : null;
    var method = request.method;
    var url = request.url;
    var dropBody = false;
    http.BaseRequest attempt = request
      ..followRedirects = false
      ..maxRedirects = 0;

    for (var hop = 0; ; hop++) {
      final response = await _inner.send(attempt);
      if (!_redirectStatuses.contains(response.statusCode)) {
        return response;
      }
      final location = response.headers['location'];
      if (location == null || location.isEmpty) {
        return response;
      }
      final Uri target;
      final Uri locationRef;
      try {
        locationRef = Uri.parse(location);
        target = url.resolve(location);
      } on FormatException {
        return response;
      }
      // Userinfo the redirect itself supplies (absolute or in an authority)
      // is refused; userinfo inherited from the saved address by a relative
      // Location stays part of that address and is not a refusal.
      final suppliesUserInfo =
          locationRef.hasAuthority && locationRef.userInfo.isNotEmpty;
      // The origin decision comes from the headers alone; a refused body's
      // stream is cancelled, never drained.
      if (!_isSameOrigin(url, target) ||
          suppliesUserInfo ||
          (target.scheme != 'http' && target.scheme != 'https')) {
        await _cancelRefused(response);
        throw CrossOriginRedirectException(
          fromOrigin: _originOf(url),
          toOrigin: _originOf(target),
        );
      }
      // Dart's native matrix: GET/HEAD follow every redirect status, POST
      // follows only 303. Anything else is handed back untouched, body
      // stream intact, exactly as the native client left it.
      final followsNatively =
          method == 'GET' ||
          method == 'HEAD' ||
          (method == 'POST' && response.statusCode == 303);
      // A POST 303 hop needs no body replay; a GET/HEAD hop replays the
      // captured bytes. A streamed GET/HEAD body cannot be replayed, so its
      // 3xx comes back untouched instead of losing the body.
      final canReplay = method == 'POST' || bodyBytes != null;
      if (!_followRedirects ||
          !followsNatively ||
          !canReplay ||
          hop >= _maxRedirects) {
        return response;
      }
      // Like Dart's native client, follow only after a successful drain.
      await response.stream.drain<void>();
      final becomesGet = method == 'POST' && response.statusCode == 303;
      if (becomesGet) {
        method = 'GET';
        dropBody = true;
        // Native parity: copied headers ride along (Content-Type included);
        // only the length goes to zero for the bodyless GET.
        headers = Map<String, String>.from(headers)
          ..removeWhere((key, _) => key.toLowerCase() == 'content-length');
        headers['content-length'] = '0';
      }
      url = target;
      attempt =
          http.Request(method, url)
            ..followRedirects = false
            ..maxRedirects = 0
            ..headers.addAll(headers);
      if (!dropBody && bodyBytes != null && bodyBytes.isNotEmpty) {
        (attempt as http.Request).bodyBytes = bodyBytes;
      }
    }
  }

  /// Releases a redirect answer we will not hand to the caller: cancel its
  /// stream instead of waiting for a body that may never finish.
  Future<void> _cancelRefused(http.StreamedResponse response) async {
    final subscription = response.stream.listen((_) {}, onError: (_) {});
    await subscription.cancel();
  }

  @override
  void close() => _inner.close();
}
