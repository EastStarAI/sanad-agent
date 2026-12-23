import 'mcp_oauth_client_auth.dart';

/// The discovered OAuth endpoints and advertisements for one flow.
class McpOAuthMetadata {
  const McpOAuthMetadata({
    required this.authorizationEndpoint,
    required this.tokenEndpoint,
    this.registrationEndpoint,
    this.tokenEndpointAuthMethodsSupported =
        McpOAuthClientAuth.rfc8414DefaultMethods,
    this.resourceIndicatorsSupported = false,
    this.resourceScopes = const <String>[],
  });

  final Uri authorizationEndpoint;
  final Uri tokenEndpoint;
  final Uri? registrationEndpoint;

  /// The token endpoint authentication methods the server advertises, with
  /// the RFC 8414 default applied when the metadata omits the field.
  final List<String> tokenEndpointAuthMethodsSupported;

  /// Whether the discovered metadata declares the RFC 8707 resource model.
  final bool resourceIndicatorsSupported;

  /// The bounded scope values the protected resource advertised.
  final List<String> resourceScopes;
}
