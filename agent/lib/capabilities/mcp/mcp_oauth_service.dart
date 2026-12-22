import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import 'mcp_oauth_client_auth.dart';
import 'mcp_oauth_endpoint_trust.dart';
import 'mcp_oauth_failure.dart';
import 'mcp_oauth_metadata.dart';
import 'mcp_oauth_scope.dart';
import 'mcp_server_config.dart';

export 'mcp_oauth_client_auth.dart';
export 'mcp_oauth_failure.dart';

enum McpOAuthStatus {
  pending,
  authorizationRequired,
  approved,
  error,
  cancelled,
  expired,
}

class McpOAuthGrant {
  const McpOAuthGrant({
    required this.accessToken,
    this.refreshToken,
    this.expiresIn,
    required this.clientId,
    this.clientSecret,
    required this.authorizationUrl,
    required this.tokenUrl,
    this.resource,
    this.authMethod = McpOAuthTokenEndpointAuthMethod.none,
    this.resourceIndicatorsSupported = false,
    this.scopes = const <String>[],
  });

  final String accessToken;
  final String? refreshToken;
  final int? expiresIn;
  final String clientId;
  final String? clientSecret;
  final String authorizationUrl;
  final String tokenUrl;

  /// The exact resource address this grant was approved for, as a URI string.
  ///
  /// MCP Authorization and RFC 8707 name the resource, not the issuer, so the
  /// whole URI (scheme, host, port, path, query) is the identity of the grant.
  /// Null only when an older flow carried none.
  final String? resource;

  /// How this client authenticates to the token endpoint.
  ///
  /// Non-secret flow metadata: the chosen registration method (or the default
  /// for a configured or supplied client) lets the token exchange and every
  /// later refresh repeat the same authentication.
  final McpOAuthTokenEndpointAuthMethod authMethod;

  /// Whether this flow sent RFC 8707 resource indicators.
  ///
  /// Non-secret flow metadata: a refresh must make the same choice, because a
  /// provider that was never sent `resource` may reject it on the next call.
  final bool resourceIndicatorsSupported;

  /// The scopes the provider reported granting, when it reported any.
  ///
  /// An empty list means the provider said nothing, which is different from
  /// granting nothing; the surface falls back to the declared scopes and
  /// labels them as requested.
  final List<String> scopes;
}

class McpOAuthService {
  McpOAuthService({
    http.Client? client,
    this.flowLifetime = const Duration(minutes: 10),
    DateTime Function()? clock,
  }) : _client = client ?? http.Client(),
       _clock = clock ?? DateTime.now;

  final http.Client _client;
  final Duration flowLifetime;
  final DateTime Function() _clock;
  final Map<String, _McpOAuthFlow> _flows = {};

  /// Starts one authorization flow.
  ///
  /// [clientId] and [clientSecret] are the identity a user supplied for this
  /// connector. The three paths keep their locked order: a client id already
  /// stored on the configuration wins, then dynamic registration when the
  /// provider advertises it, then the supplied client. [scopes] are the
  /// non-secret scopes the connector declares, and [redirect] pins the exact
  /// loopback address a provider with an exact-match requirement demands.
  ///
  /// [resourceIndicator] opts in to RFC 8707 resource indicators for a reviewed
  /// provider that needs them without advertising them. Otherwise the
  /// indicator is sent only when the discovered metadata declares the resource
  /// model, because a strict authorization server rejects an unknown token
  /// parameter instead of ignoring it.
  ///
  /// [offlineAccess] is the entry-level capability that asks the provider for a
  /// grant the daemon can renew without a browser. It is off by default, so a
  /// connector that does not declare it sends exactly the request it sent
  /// before, and it never becomes a provider list: the caller decides from what
  /// the reviewed entry declares.
  Future<Map<String, dynamic>> start({
    required McpServerConfig config,
    String? clientId,
    String? clientSecret,
    List<String> scopes = const <String>[],
    McpOAuthRedirect? redirect,
    bool resourceIndicator = false,
    bool offlineAccess = false,
    String? registrationClientName,
    McpOAuthTokenEndpointAuthMethod? registrationTokenEndpointAuthMethod,
  }) async {
    if (config.authType != McpAuthType.oauth) {
      throw const FormatException('OAuth flow requires OAuth authentication.');
    }
    final resource = Uri.tryParse(config.serverUrl);
    if (resource == null ||
        (resource.scheme != 'http' && resource.scheme != 'https') ||
        resource.host.isEmpty ||
        resource.hasFragment) {
      throw const FormatException(
        'OAuth requires a valid HTTP or HTTPS server URL.',
      );
    }
    // A client identity is validated before any network call, and a rejected
    // value is never repeated: a user can paste a secret into this field.
    final suppliedClientId = McpOAuthClientResolution.validateClientId(
      clientId,
    );
    final suppliedClientSecret = McpOAuthClientResolution.validateClientSecret(
      clientSecret,
    );
    final target = redirect ?? McpOAuthRedirect.ephemeral;
    if (!target.isBindable) {
      throw const McpOAuthException(
        McpOAuthFailureCode.redirectMismatch,
        'The sign-in redirect must name the loopback interface of the machine '
        'the daemon runs on.',
      );
    }
    final declaredScopes = McpOAuthScopes.normalize(scopes);

    final server = await _bind(target);
    final redirectUri = target.uriFor(server.port);
    try {
      final metadata = await _discoverOrFail(config, resource);
      final requestedScopes = McpOAuthScopes.resolve(
        pinned: declaredScopes,
        advertised: metadata.resourceScopes,
      );
      final sendResource =
          metadata.resourceIndicatorsSupported || resourceIndicator;
      final path = McpOAuthClientResolution.resolvePath(
        configuredClientId: config.oauthClientId,
        suppliedClientId: suppliedClientId,
        dynamicRegistrationAdvertised: metadata.registrationEndpoint != null,
      );
      String? resolvedClientId;
      String? resolvedSecret;
      late McpOAuthTokenEndpointAuthMethod authMethod;
      switch (path) {
        case McpOAuthClientPath.configured:
          resolvedClientId = config.oauthClientId!.trim();
          resolvedSecret = suppliedClientSecret;
          authMethod =
              config.oauthTokenEndpointAuthMethod ??
              McpOAuthClientAuth.defaultMethod(resolvedSecret);
        case McpOAuthClientPath.userSupplied:
          resolvedClientId = suppliedClientId;
          resolvedSecret = suppliedClientSecret;
          authMethod = McpOAuthClientAuth.defaultMethod(resolvedSecret);
        case McpOAuthClientPath.dynamicRegistration:
          final registered = await _registerOrFail(
            metadata,
            redirectUri,
            clientName: registrationClientName,
            authMethodOverride: registrationTokenEndpointAuthMethod,
          );
          resolvedClientId = registered.clientId;
          resolvedSecret = registered.clientSecret;
          authMethod = registered.authMethod;
      }
      if (resolvedClientId == null || resolvedClientId.trim().isEmpty) {
        throw const McpOAuthException(
          McpOAuthFailureCode.registrationUnavailable,
          'OAuth client ID is required when dynamic registration is '
          'unavailable.',
        );
      }

      final flowId = const Uuid().v4();
      final state = _randomUrlSafe(32);
      final verifier = _randomUrlSafe(64);
      final challenge = base64Url
          .encode(sha256.convert(ascii.encode(verifier)).bytes)
          .replaceAll('=', '');
      final authorizationUri = metadata.authorizationEndpoint.replace(
        queryParameters: {
          ...metadata.authorizationEndpoint.queryParameters,
          'response_type': 'code',
          'client_id': resolvedClientId,
          'redirect_uri': redirectUri.toString(),
          'code_challenge': challenge,
          'code_challenge_method': 'S256',
          'state': state,
          if (sendResource) 'resource': resource.toString(),
          // The one provider-neutral spelling of "issue a grant the daemon can
          // renew": RFC 6749 requires an authorization server to ignore a
          // request parameter it does not recognize, so a connector that never
          // declares the capability is the only one that does not send it.
          if (offlineAccess) 'access_type': 'offline',
          if (requestedScopes.isNotEmpty) 'scope': requestedScopes.join(' '),
        },
      );
      final flow = _McpOAuthFlow(
        id: flowId,
        resource: resource,
        server: server,
        redirectUri: redirectUri,
        verifier: verifier,
        state: state,
        clientId: resolvedClientId,
        clientSecret: resolvedSecret,
        authMethod: authMethod,
        clientPath: path,
        resourceIndicatorsSupported: sendResource,
        requestedScopes: requestedScopes,
        authorizationEndpoint: metadata.authorizationEndpoint,
        tokenEndpoint: metadata.tokenEndpoint,
        authorizationUri: authorizationUri,
        expiresAt: _clock().add(flowLifetime),
      );
      _flows[flowId] = flow;
      flow.expiryTimer = Timer(flowLifetime, () {
        if (!_terminal(flow.status)) {
          flow.status = McpOAuthStatus.expired;
          flow.errorCode = McpOAuthFailureCode.flowExpired;
          flow.error = 'Authorization expired. Start a new flow.';
          unawaited(flow.server.close(force: true));
        }
      });
      unawaited(_listen(flow));
      flow.status = McpOAuthStatus.authorizationRequired;
      return _snapshot(flow);
    } catch (_) {
      await server.close(force: true);
      rethrow;
    }
  }

  Map<String, dynamic> status(String flowId) {
    final flow = _required(flowId);
    _expireIfNeeded(flow);
    return _snapshot(flow);
  }

  Future<Map<String, dynamic>> cancel(String flowId) async {
    final flow = _required(flowId);
    if (!_terminal(flow.status)) {
      flow.status = McpOAuthStatus.cancelled;
      flow.error = 'Authorization was cancelled.';
      flow.expiryTimer?.cancel();
      await flow.server.close(force: true);
    }
    return _snapshot(flow);
  }

  McpOAuthGrant consumeApproved(String flowId) {
    final flow = _required(flowId);
    _expireIfNeeded(flow);
    if (flow.status != McpOAuthStatus.approved || flow.grant == null) {
      throw StateError('OAuth flow is not approved.');
    }
    _flows.remove(flowId);
    flow.expiryTimer?.cancel();
    return flow.grant!;
  }

  Future<McpOAuthGrant> refresh({
    required McpServerConfig config,
    required String refreshToken,
    String? clientSecret,
  }) async {
    final tokenEndpoint = Uri.tryParse(config.oauthTokenUrl ?? '');
    final clientId = config.oauthClientId;
    if (!isHttpOAuthUri(tokenEndpoint) || clientId?.trim().isEmpty != false) {
      throw const FormatException('OAuth refresh metadata is incomplete.');
    }
    final authMethod =
        config.oauthTokenEndpointAuthMethod ??
        McpOAuthClientAuth.defaultMethod(clientSecret);
    final auth = McpOAuthClientAuth.tokenRequestFields(
      method: authMethod,
      clientId: clientId!,
      clientSecret: clientSecret,
    );
    final response = await _send(
      http.Request('POST', tokenEndpoint!)
        ..headers.addAll(auth.headers)
        ..bodyFields = {
          ...auth.body,
          'grant_type': 'refresh_token',
          'refresh_token': refreshToken,
          // The stored decision from the flow that obtained this grant: a
          // provider that never accepted the indicator keeps not seeing it.
          // The exact approved resource is repeated, not the current server
          // address, so a moved connector never renews against a new one.
          if (config.oauthResourceIndicatorsSupported &&
              config.oauthResourceUrl != null)
            'resource': config.oauthResourceUrl!,
        },
    ).timeout(const Duration(seconds: 20));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      // A provider that withdrew the grant answers `invalid_grant`; that is a
      // revoked authorization, not a transient failure.
      if (response.body.contains('invalid_grant')) {
        throw const McpOAuthException(
          McpOAuthFailureCode.authorizationRevoked,
          'The provider revoked this authorization. Reconnect the connector.',
        );
      }
      throw StateError('OAuth refresh failed.');
    }
    final json = _jsonObject(response.body, 'OAuth refresh response');
    final accessToken = json['access_token']?.toString();
    if (accessToken == null || accessToken.isEmpty) {
      throw const FormatException(
        'OAuth refresh response omitted access_token.',
      );
    }
    return McpOAuthGrant(
      accessToken: accessToken,
      refreshToken: json['refresh_token']?.toString() ?? refreshToken,
      expiresIn: _int(json['expires_in']),
      clientId: clientId,
      clientSecret: clientSecret,
      authorizationUrl: config.oauthAuthUrl ?? '',
      tokenUrl: tokenEndpoint.toString(),
      resource: config.oauthResourceUrl,
      authMethod: authMethod,
      resourceIndicatorsSupported: config.oauthResourceIndicatorsSupported,
      scopes: McpOAuthScopes.normalize(
        json['scope']?.toString().split(' ') ?? const <String>[],
      ),
    );
  }

  Future<void> dispose() async {
    final flows = _flows.values.toList(growable: false);
    _flows.clear();
    for (final flow in flows) {
      flow.expiryTimer?.cancel();
    }
    await Future.wait(flows.map((flow) => flow.server.close(force: true)));
    _client.close();
  }

  Future<void> _listen(_McpOAuthFlow flow) async {
    try {
      await for (final request in flow.server) {
        if (request.uri.path != '/callback') {
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
          continue;
        }
        if (_terminal(flow.status)) {
          request.response.statusCode = HttpStatus.gone;
          await request.response.close();
          continue;
        }
        final error = request.uri.queryParameters['error'];
        final returnedState = request.uri.queryParameters['state'];
        final code = request.uri.queryParameters['code'];
        if (returnedState != flow.state) {
          // The state is this flow's identity: an answer carrying another
          // value is not this flow's refusal, whatever it says.
          flow.status = McpOAuthStatus.error;
          flow.errorCode = McpOAuthFailureCode.callbackInvalid;
          flow.error = 'OAuth callback validation failed.';
        } else if (error != null) {
          // A provider that refuses the scopes and a user who declines both
          // end here; the code keeps them distinguishable without echoing the
          // provider's error string.
          flow.status = McpOAuthStatus.error;
          flow.errorCode = error == 'access_denied' || error == 'invalid_scope'
              ? McpOAuthFailureCode.scopeDenied
              : McpOAuthFailureCode.callbackInvalid;
          flow.error = error == 'access_denied' || error == 'invalid_scope'
              ? 'The provider did not grant the requested permissions.'
              : 'Authorization server rejected the request.';
        } else if (code == null || code.isEmpty) {
          flow.status = McpOAuthStatus.error;
          flow.errorCode = McpOAuthFailureCode.callbackInvalid;
          flow.error = 'OAuth callback validation failed.';
        } else {
          flow.status = McpOAuthStatus.pending;
          try {
            flow.grant = await _exchange(flow, code);
            flow.status = McpOAuthStatus.approved;
          } catch (_) {
            flow.status = McpOAuthStatus.error;
            flow.errorCode = McpOAuthFailureCode.tokenExchangeFailed;
            flow.error = 'OAuth token exchange failed.';
          }
        }
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.html
          ..write(
            '<!doctype html><title>Sanad MCP authorization</title><p>You can return to Sanad.</p>',
          );
        await request.response.close();
        flow.expiryTimer?.cancel();
        await flow.server.close(force: true);
        break;
      }
    } catch (_) {
      if (!_terminal(flow.status)) {
        flow.status = McpOAuthStatus.error;
        flow.error = 'OAuth callback listener closed unexpectedly.';
      }
    }
  }

  Future<McpOAuthGrant> _exchange(_McpOAuthFlow flow, String code) async {
    final auth = McpOAuthClientAuth.tokenRequestFields(
      method: flow.authMethod,
      clientId: flow.clientId,
      clientSecret: flow.clientSecret,
    );
    final response = await _send(
      http.Request('POST', flow.tokenEndpoint)
        ..headers.addAll(auth.headers)
        ..bodyFields = {
          ...auth.body,
          'grant_type': 'authorization_code',
          'code': code,
          'redirect_uri': flow.redirectUri.toString(),
          'code_verifier': flow.verifier,
          // Only a flow that decided to send the indicator repeats it here:
          // a provider that never saw it in the authorization request must
          // not receive an unknown parameter in the token exchange.
          if (flow.resourceIndicatorsSupported)
            'resource': flow.resource.toString(),
        },
    ).timeout(const Duration(seconds: 20));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError('Token endpoint rejected the request.');
    }
    final json = _jsonObject(response.body, 'OAuth token response');
    final accessToken = json['access_token']?.toString();
    if (accessToken == null || accessToken.isEmpty) {
      throw const FormatException('OAuth token response omitted access_token.');
    }
    return McpOAuthGrant(
      accessToken: accessToken,
      refreshToken: json['refresh_token']?.toString(),
      expiresIn: _int(json['expires_in']),
      clientId: flow.clientId,
      clientSecret: flow.clientSecret,
      authMethod: flow.authMethod,
      authorizationUrl: flow.authorizationEndpoint.toString(),
      tokenUrl: flow.tokenEndpoint.toString(),
      resource: flow.resource.toString(),
      resourceIndicatorsSupported: flow.resourceIndicatorsSupported,
      scopes: McpOAuthScopes.normalize(
        json['scope']?.toString().split(' ') ?? const <String>[],
      ),
    );
  }

  /// Binds the loopback listener, reporting an exact-match failure in plain
  /// language with the address the provider will accept.
  Future<HttpServer> _bind(McpOAuthRedirect redirect) async {
    try {
      return await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        redirect.port ?? 0,
      );
    } on SocketException {
      throw McpOAuthException(
        McpOAuthFailureCode.redirectMismatch,
        redirect.isPinned
            ? 'Could not open the sign-in redirect ${redirect.pinnedUri} on '
                  'this machine. Free that port, register exactly that address '
                  'with the provider, and keep the browser on the machine that '
                  'runs the daemon.'
            : 'Could not open a loopback sign-in redirect on this machine. Keep '
                  'the browser on the machine that runs the daemon.',
      );
    }
  }

  /// Discovery, mapped to one typed failure without echoing provider content.
  Future<McpOAuthMetadata> _discoverOrFail(
    McpServerConfig config,
    Uri resource,
  ) async {
    try {
      return await _discover(config, resource);
    } on McpOAuthException {
      rethrow;
    } catch (error) {
      throw McpOAuthException(
        McpOAuthFailureCode.metadataUnavailable,
        _boundedReason(error),
      );
    }
  }

  /// Dynamic registration, mapped to one typed failure.
  Future<McpOAuthRegistration> _registerOrFail(
    McpOAuthMetadata metadata,
    Uri redirectUri, {
    String? clientName,
    McpOAuthTokenEndpointAuthMethod? authMethodOverride,
  }) async {
    try {
      return await _register(
        metadata,
        redirectUri,
        clientName: clientName,
        authMethodOverride: authMethodOverride,
      );
    } on McpOAuthException {
      rethrow;
    } catch (error) {
      throw McpOAuthException(
        McpOAuthFailureCode.metadataUnavailable,
        _boundedReason(error),
      );
    }
  }

  /// One bounded sentence from a failure, never a body or a token.
  static String _boundedReason(Object error) {
    final text = error
        .toString()
        .replaceAll('Bad state: ', '')
        .replaceAll('\n', ' ')
        .trim();
    return text.length <= 160 ? text : '${text.substring(0, 160)}...';
  }

  Future<McpOAuthMetadata> _discover(
    McpServerConfig config,
    Uri resource,
  ) async {
    final explicitAuthorization = Uri.tryParse(config.oauthAuthUrl ?? '');
    final explicitToken = Uri.tryParse(config.oauthTokenUrl ?? '');
    if (isHttpOAuthUri(explicitAuthorization) && isHttpOAuthUri(explicitToken)) {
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
    requireTrustedOAuthEndpoint(authorizationServer, resource, 'metadata endpoint');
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
    requireTrustedOAuthEndpoint(authorization, resource, 'authorization endpoint');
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
          isHttpOAuthUri(Uri.tryParse(metadata['resource']?.toString() ?? '')) ||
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
        http.Request('DELETE', resource)
          ..headers['mcp-session-id'] = sessionId,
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

  Future<McpOAuthRegistration> _register(
    McpOAuthMetadata metadata,
    Uri redirectUri, {
    String? clientName,
    McpOAuthTokenEndpointAuthMethod? authMethodOverride,
  }) async {
    final endpoint = metadata.registrationEndpoint;
    if (endpoint == null) {
      throw const FormatException(
        'OAuth client ID is required; dynamic registration is unavailable.',
      );
    }
    final authMethod =
        authMethodOverride ??
        McpOAuthClientAuth.selectRegistrationMethod(
          metadata.tokenEndpointAuthMethodsSupported,
        );
    if (authMethod == null) {
      throw const McpOAuthException(
        McpOAuthFailureCode.metadataUnavailable,
        'The authorization server supports no client authentication method '
        'this daemon can register.',
      );
    }
    final resolvedName = clientName?.trim();
    final response = await _send(
      http.Request('POST', endpoint)
        ..headers['content-type'] = 'application/json'
        ..body = jsonEncode({
          'client_name': resolvedName == null || resolvedName.isEmpty
              ? 'Sanad Agent'
              : resolvedName,
          'redirect_uris': [redirectUri.toString()],
          'grant_types': ['authorization_code', 'refresh_token'],
          'response_types': ['code'],
          'token_endpoint_auth_method': authMethod.wireName,
        }),
    ).timeout(const Duration(seconds: 20));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError('OAuth dynamic registration failed.');
    }
    final json = _jsonObject(response.body, 'OAuth registration response');
    final clientId = json['client_id']?.toString();
    if (clientId == null || clientId.isEmpty) {
      throw const FormatException('OAuth registration omitted client_id.');
    }
    final secret = json['client_secret']?.toString();
    return (
      clientId: clientId,
      clientSecret: secret == null || secret.isEmpty ? null : secret,
      authMethod: authMethod,
    );
  }

  /// Sends one OAuth request without following a redirect.
  ///
  /// A redirect would move a credential, or the metadata steering one, to a
  /// destination this daemon never checked, so a 3xx answer is a failure.
  Future<http.Response> _send(http.Request request) async {
    final response = await http.Response.fromStream(
      await _client.send(request..followRedirects = false),
    );
    if (response.statusCode >= 300 && response.statusCode < 400) {
      throw StateError('OAuth endpoint redirected; not followed.');
    }
    return response;
  }

  Future<Map<String, dynamic>?> _getOptionalJson(Uri uri) async {
    try {
      final response = await _send(
        http.Request('GET', uri),
      ).timeout(const Duration(seconds: 10));
      if (response.statusCode < 200 || response.statusCode >= 300) return null;
      return _jsonObject(response.body, 'OAuth metadata');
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
    return _jsonObject(response.body, label);
  }

  Map<String, dynamic> _snapshot(_McpOAuthFlow flow) => {
    'flow_id': flow.id,
    'status': _wireStatus(flow.status),
    if (flow.status == McpOAuthStatus.authorizationRequired)
      'authorization_url': flow.authorizationUri.toString(),
    if (flow.error != null) 'error': flow.error,
    if (flow.errorCode != null) 'error_code': flow.errorCode!.wireName,
    // Both are public: the redirect is what the provider must accept, and the
    // path says which identity decision authorized the flow. No token,
    // verifier, or client secret is ever part of a snapshot.
    'redirect_uri': flow.redirectUri.toString(),
    'client_path': flow.clientPath.wireName,
    if (flow.requestedScopes.isNotEmpty)
      'requested_scopes': flow.requestedScopes,
    if (flow.grant?.scopes case final granted? when granted.isNotEmpty)
      'granted_scopes': granted,
    'expires_at': flow.expiresAt.toUtc().toIso8601String(),
  };

  _McpOAuthFlow _required(String flowId) {
    final flow = _flows[flowId];
    if (flow == null) {
      throw StateError('OAuth flow not found or already consumed.');
    }
    return flow;
  }

  void _expireIfNeeded(_McpOAuthFlow flow) {
    if (!_terminal(flow.status) && !_clock().isBefore(flow.expiresAt)) {
      flow.status = McpOAuthStatus.expired;
      flow.errorCode = McpOAuthFailureCode.flowExpired;
      flow.error = 'Authorization expired. Start a new flow.';
      unawaited(flow.server.close(force: true));
    }
  }

  bool _terminal(McpOAuthStatus status) => const {
    McpOAuthStatus.approved,
    McpOAuthStatus.error,
    McpOAuthStatus.cancelled,
    McpOAuthStatus.expired,
  }.contains(status);

  String _wireStatus(McpOAuthStatus status) => switch (status) {
    McpOAuthStatus.authorizationRequired => 'authorization_required',
    _ => status.name,
  };

  String _randomUrlSafe(int bytes) {
    final random = Random.secure();
    return base64Url
        .encode(List<int>.generate(bytes, (_) => random.nextInt(256)))
        .replaceAll('=', '');
  }

  Map<String, dynamic> _jsonObject(String body, String label) {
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

  int? _int(Object? value) =>
      value is int ? value : int.tryParse(value?.toString() ?? '');
}

class _McpOAuthFlow {
  _McpOAuthFlow({
    required this.id,
    required this.resource,
    required this.server,
    required this.redirectUri,
    required this.verifier,
    required this.state,
    required this.clientId,
    required this.clientSecret,
    required this.authMethod,
    required this.clientPath,
    required this.resourceIndicatorsSupported,
    required this.requestedScopes,
    required this.authorizationEndpoint,
    required this.tokenEndpoint,
    required this.authorizationUri,
    required this.expiresAt,
  });

  final String id;
  final Uri resource;
  final HttpServer server;
  final Uri redirectUri;
  final String verifier;
  final String state;
  final String clientId;
  final String? clientSecret;
  final McpOAuthTokenEndpointAuthMethod authMethod;
  final McpOAuthClientPath clientPath;

  /// The single RFC 8707 decision this flow made at discovery time.
  final bool resourceIndicatorsSupported;
  final List<String> requestedScopes;
  final Uri authorizationEndpoint;
  final Uri tokenEndpoint;
  final Uri authorizationUri;
  final DateTime expiresAt;
  McpOAuthStatus status = McpOAuthStatus.pending;
  McpOAuthFailureCode? errorCode;
  String? error;
  McpOAuthGrant? grant;
  Timer? expiryTimer;
}
