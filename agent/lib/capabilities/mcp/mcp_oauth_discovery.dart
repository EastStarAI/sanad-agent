import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'mcp_oauth_client_auth.dart';
import 'mcp_oauth_endpoint_trust.dart';
import 'mcp_oauth_metadata.dart';
import 'mcp_oauth_scope.dart';
import 'mcp_server_config.dart';

/// Resolves the OAuth endpoints of one MCP resource.
///
/// Owns RFC 9728 protected-resource metadata and RFC 8414 authorization-server
/// metadata, including the unauthenticated probe that follows a
/// `WWW-Authenticate` challenge. It knows nothing about flows, grants,
/// registration, or tokens.
class McpOAuthDiscovery {
  McpOAuthDiscovery(this._send);

  /// Sends one OAuth request; the caller refuses a redirect.
  final Future<http.Response> Function(http.Request) _send;

  Future<McpOAuthMetadata> discover(
    McpServerConfig config,
    Uri resource,
  ) async {
    final explicitAuthorization = Uri.tryParse(config.oauthAuthUrl ?? '');
    final explicitToken = Uri.tryParse(config.oauthTokenUrl ?? '');
    if (isHttpOAuthUri(explicitAuthorization) &&
        isHttpOAuthUri(explicitToken)) {
      return McpOAuthMetadata(
        authorizationEndpoint: explicitAuthorization!,
        tokenEndpoint: explicitToken!,
      );
    }

    var authorizationServer = _authorizationServerMetadataUri(
      // With no advertised authorization server the only identity available is
      // the resource's origin: an MCP endpoint path is not an issuer path, so
      // the document is requested at the host root, as before.
      resource.replace(path: '/', query: null, fragment: null),
    );
    final protected = await _protectedResourceMetadata(resource);
    final advertised = protected?['authorization_servers'];
    if (advertised is List && advertised.isNotEmpty) {
      final value = Uri.tryParse(advertised.first.toString());
      if (isHttpOAuthUri(value)) {
        authorizationServer = _authorizationServerMetadataUri(value!);
      }
    }
    requireTrustedOAuthEndpoint(
      authorizationServer,
      resource,
      'metadata endpoint',
    );
    final metadata = await _getRequiredJson(
      authorizationServer,
      'OAuth discovery',
    );
    final authorization = Uri.tryParse(
      metadata['authorization_endpoint']?.toString() ?? '',
    );
    final token = Uri.tryParse(metadata['token_endpoint']?.toString() ?? '');
    if (authorization == null || token == null) {
      throw const FormatException(
        'OAuth discovery omitted required endpoints.',
      );
    }
    // HTTP is a transport for a credential only where the user's own connector
    // already is, or on loopback; a connector typed as HTTPS never falls back.
    requireTrustedOAuthEndpoint(
      authorization,
      resource,
      'authorization endpoint',
    );
    requireTrustedOAuthEndpoint(token, resource, 'token endpoint');
    final registration = Uri.tryParse(
      metadata['registration_endpoint']?.toString() ?? '',
    );
    return McpOAuthMetadata(
      authorizationEndpoint: authorization,
      tokenEndpoint: token,
      // An untrusted registration address is not used: a registration over it
      // could hand a freshly issued client secret to an unverified host.
      registrationEndpoint: isTrustedOAuthEndpoint(registration, resource)
          ? registration
          : null,
      // The advertisement for RFC 8707 is the resource identifier itself: an
      // authorization server that publishes `resource` (as the MCP servers that
      // implement resource indicators do) is stating which audience its tokens
      // are bound to. The boolean spelling is accepted for a server that
      // advertises the capability without naming one resource.
      tokenEndpointAuthMethodsSupported: McpOAuthClientAuth.supportedMethods(
        metadata['token_endpoint_auth_methods_supported'],
      ),
      resourceIndicatorsSupported:
          isHttpOAuthUri(
            Uri.tryParse(metadata['resource']?.toString() ?? ''),
          ) ||
          metadata['resource_indicators_supported'] == true,
      // Only the protected resource's own scopes_supported describes the
      // permissions this endpoint needs; the authorization server's list is
      // server-wide and is intentionally not requested.
      resourceScopes: McpOAuthScopes.advertised(protected?['scopes_supported']),
    );
  }

  /// The RFC 9728 protected-resource metadata for [resource], in a fixed order.
  ///
  /// 1. The path-suffixed well-known location of this exact endpoint
  ///    (`/.well-known/oauth-protected-resource/mcp/v1`). A host that publishes
  ///    one document per resource — Google's hosted MCP endpoints are one —
  ///    answers only here.
  /// 2. The root well-known location, for a host that serves a single document
  ///    for every resource on it.
  /// 3. The `resource_metadata` URL the endpoint itself advertises, which is
  ///    the only way to reach a provider that publishes the document at an
  ///    address of its own choosing.
  ///
  /// The authorization-server document is read from whatever
  /// `authorization_servers` names, so nothing here depends on a hostname.
  Future<Map<String, dynamic>?> _protectedResourceMetadata(Uri resource) async {
    final candidates = <String, Uri>{};
    final suffixed = _wellKnown(
      resource,
      'oauth-protected-resource',
      pathSuffix: _pathSuffix(resource),
    );
    candidates[suffixed.toString()] = suffixed;
    final root = _wellKnown(resource, 'oauth-protected-resource');
    candidates[root.toString()] = root;
    for (final candidate in candidates.values) {
      final document = await _protectedResourceAt(candidate, resource);
      if (document != null) return document;
    }
    final advertised = await _advertisedResourceMetadata(resource);
    if (advertised == null) return null;
    return _protectedResourceAt(advertised, resource);
  }

  /// One protected-resource document, refused unless it names [resource].
  ///
  /// A document with no `authorization_servers` names nothing to continue with,
  /// and RFC 9728 section 3.3 requires the returned `resource` to be identical
  /// to the identifier this request used, so a document that names another
  /// resource is not trusted as this endpoint's metadata.
  Future<Map<String, dynamic>?> _protectedResourceAt(
    Uri uri,
    Uri resource,
  ) async {
    final document = await _getOptionalJson(uri);
    if (document == null) return null;
    final servers = document['authorization_servers'];
    if (servers is! List || servers.isEmpty) return null;
    final declared = document['resource'];
    if (declared != null) {
      final value = Uri.tryParse(declared.toString());
      if (value != null && !_sameResource(value, resource)) return null;
    }
    return document;
  }

  /// The `resource_metadata` URL a 401 from [resource] advertises.
  ///
  /// RFC 9728 section 5 lets the protected resource name its own metadata
  /// document in `WWW-Authenticate`. The probe is one bounded, unauthenticated
  /// `initialize`: a server that requires authorization answers 401 with the
  /// challenge, and any other answer means there is nothing to follow. A probe
  /// that does open a session closes it again, so discovery never leaves one
  /// behind on the provider.
  Future<Uri?> _advertisedResourceMetadata(Uri resource) async {
    final String? sessionId;
    try {
      final response = await _send(
        http.Request('POST', resource)
          ..headers.addAll(const {
            'content-type': 'application/json',
            'accept': 'application/json, text/event-stream',
          })
          ..body = jsonEncode({
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'initialize',
            'params': {
              'protocolVersion': '2025-06-18',
              'capabilities': <String, Object?>{},
              'clientInfo': {'name': 'Sanad Agent', 'version': '1'},
            },
          }),
      ).timeout(const Duration(seconds: 5));
      sessionId = _header(response.headers, 'mcp-session-id');
      if (response.statusCode == HttpStatus.unauthorized) {
        return _resourceMetadataUri(
          _header(response.headers, 'www-authenticate'),
          resource,
        );
      }
    } catch (_) {
      return null;
    }
    if (sessionId != null) await _closeProbeSession(resource, sessionId);
    return null;
  }

  Future<void> _closeProbeSession(Uri resource, String sessionId) async {
    try {
      await _send(
        http.Request('DELETE', resource)..headers['mcp-session-id'] = sessionId,
      ).timeout(const Duration(seconds: 5));
    } catch (_) {
      // A provider that refuses the close leaves one short-lived session; the
      // discovery result is what matters and stays unchanged.
    }
  }

  /// The `resource_metadata` parameter of a `WWW-Authenticate` challenge.
  ///
  /// The quoted and the bare token forms are both accepted, and only an
  /// http(s) address trusted for [resource] is used, so a challenge can never
  /// move discovery to another scheme, or off HTTPS onto plaintext HTTP.
  Uri? _resourceMetadataUri(String? challenge, Uri resource) {
    if (challenge == null) return null;
    final match = RegExp(
      r'resource_metadata\s*=\s*(?:"([^"]*)"|([^,\s]+))',
      caseSensitive: false,
    ).firstMatch(challenge);
    if (match == null) return null;
    final value = Uri.tryParse((match.group(1) ?? match.group(2) ?? '').trim());
    return isTrustedOAuthEndpoint(value, resource) ? value : null;
  }

  /// One response header, matched without regard to case.
  String? _header(Map<String, String> headers, String name) {
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == name) return entry.value;
    }
    return null;
  }

  /// A well-known document on the host of [base].
  ///
  /// [pathSuffix] is the RFC 9728 resource path that distinguishes one resource
  /// from another on the same host; it is empty for the root document.
  Uri _wellKnown(Uri base, String suffix, {String pathSuffix = ''}) {
    return base.replace(
      path: '/.well-known/$suffix$pathSuffix',
      query: null,
      fragment: null,
    );
  }

  /// The RFC 9728 path suffix of [resource], or nothing for a root URL.
  String _pathSuffix(Uri resource) =>
      resource.path.isEmpty || resource.path == '/' ? '' : resource.path;

  /// The RFC 8414 metadata location of the authorization server [issuer].
  ///
  /// The well-known suffix is inserted between the host and the issuer path,
  /// which is what makes a multi-tenant authorization server resolvable.
  Uri _authorizationServerMetadataUri(Uri issuer) => issuer.replace(
    path: '/.well-known/oauth-authorization-server${_pathSuffix(issuer)}',
    query: null,
    fragment: null,
  );

  /// Whether two identifiers name the same endpoint.
  ///
  /// RFC 9728 asks for identity between the document's `resource` and the
  /// identifier it was requested for; one trailing slash is tolerated because
  /// providers publish it inconsistently.
  bool _sameResource(Uri left, Uri right) {
    String normalize(Uri uri) {
      final path = uri.path.length > 1 && uri.path.endsWith('/')
          ? uri.path.substring(0, uri.path.length - 1)
          : uri.path;
      // Scheme and host are already lowercased by Uri; the path keeps its case
      // because two paths that differ by case are two resources.
      return uri.replace(path: path, query: null, fragment: null).toString();
    }

    return normalize(left) == normalize(right);
  }

  Future<Map<String, dynamic>?> _getOptionalJson(Uri uri) async {
    try {
      final response = await _send(
        http.Request('GET', uri),
      ).timeout(const Duration(seconds: 10));
      if (response.statusCode < 200 || response.statusCode >= 300) return null;
      return parseOAuthJsonObject(response.body, 'OAuth metadata');
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>> _getRequiredJson(Uri uri, String label) async {
    final response = await _send(
      http.Request('GET', uri),
    ).timeout(const Duration(seconds: 10));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError('$label failed.');
    }
    return parseOAuthJsonObject(response.body, label);
  }
}

Map<String, dynamic> parseOAuthJsonObject(String body, String label) {
  final Object? decoded;
  try {
    decoded = jsonDecode(body);
  } on FormatException {
    // jsonDecode embeds the response source in its exception text, and a
    // registration response carries the issued client secret: keep the
    // failure bounded to the label so no body fragment can reach an error.
    throw FormatException('$label must be valid JSON.');
  }
  if (decoded is! Map) throw FormatException('$label must be a JSON object.');
  return Map<String, dynamic>.from(decoded);
}
