import 'dart:convert';

/// How a client authenticates to an OAuth token endpoint.
enum McpOAuthTokenEndpointAuthMethod {
  none('none'),
  clientSecretPost('client_secret_post'),
  clientSecretBasic('client_secret_basic');

  const McpOAuthTokenEndpointAuthMethod(this.wireName);

  final String wireName;

  static McpOAuthTokenEndpointAuthMethod? fromWire(Object? value) {
    if (value is! String) return null;
    final normalized = value.trim();
    for (final method in values) {
      if (method.wireName == normalized) return method;
    }
    return null;
  }
}

/// One dynamic client registration result.
typedef McpOAuthRegistration = ({
  String clientId,
  String? clientSecret,
  McpOAuthTokenEndpointAuthMethod authMethod,
});

/// Token-endpoint client authentication metadata and request encoding.
///
/// The authorization-server metadata advertises
/// `token_endpoint_auth_methods_supported`; RFC 8414 makes
/// `client_secret_basic` its default when the field is absent. Registration
/// prefers a public client (`none`) when advertised, otherwise the confidential
/// body method and then the HTTP Basic method.
class McpOAuthClientAuth {
  const McpOAuthClientAuth._();

  /// RFC 8414 section 2 default when the metadata omits the field.
  static const List<String> rfc8414DefaultMethods = <String>[
    'client_secret_basic',
  ];

  /// The token authentication a non-registered client uses: the body method
  /// when a secret exists, otherwise the public-client method.
  static McpOAuthTokenEndpointAuthMethod defaultMethod(String? clientSecret) =>
      clientSecret == null || clientSecret.isEmpty
      ? McpOAuthTokenEndpointAuthMethod.none
      : McpOAuthTokenEndpointAuthMethod.clientSecretPost;

  /// Parses `token_endpoint_auth_methods_supported` with the RFC 8414 default.
  static List<String> supportedMethods(Object? raw) {
    if (raw is! List) return rfc8414DefaultMethods;
    final methods = <String>[];
    for (final item in raw) {
      if (item is! String) continue;
      final method = item.trim();
      if (method.isNotEmpty) methods.add(method);
    }
    return List<String>.unmodifiable(methods);
  }

  /// A method the server advertises and this daemon can register with.
  ///
  /// Preference is fixed: `none`, then `client_secret_post`, then
  /// `client_secret_basic`. Returns `null` when the server advertises none of
  /// them.
  static McpOAuthTokenEndpointAuthMethod? selectRegistrationMethod(
    Iterable<String> supported,
  ) {
    const preference = <McpOAuthTokenEndpointAuthMethod>[
      McpOAuthTokenEndpointAuthMethod.none,
      McpOAuthTokenEndpointAuthMethod.clientSecretPost,
      McpOAuthTokenEndpointAuthMethod.clientSecretBasic,
    ];
    for (final candidate in preference) {
      if (supported.contains(candidate.wireName)) return candidate;
    }
    return null;
  }

  /// The authentication headers and body fields for one token request.
  ///
  /// `client_secret_post` carries the client id and secret in the form body,
  /// `client_secret_basic` sends them as one HTTP Basic header and omits them
  /// from the body, and `none` sends only the public client id. A secret the
  /// chosen method does not use is never sent.
  static ({Map<String, String> headers, Map<String, String> body})
  tokenRequestFields({
    required McpOAuthTokenEndpointAuthMethod method,
    required String clientId,
    String? clientSecret,
  }) {
    if (method == McpOAuthTokenEndpointAuthMethod.clientSecretBasic) {
      return (
        headers: <String, String>{
          'content-type': 'application/x-www-form-urlencoded',
          'authorization': basicAuthorization(clientId, clientSecret ?? ''),
        },
        body: const <String, String>{},
      );
    }
    final includeSecret =
        method == McpOAuthTokenEndpointAuthMethod.clientSecretPost &&
        clientSecret != null &&
        clientSecret.isNotEmpty;
    return (
      headers: const <String, String>{
        'content-type': 'application/x-www-form-urlencoded',
      },
      body: <String, String>{
        'client_id': clientId,
        if (includeSecret) 'client_secret': clientSecret,
      },
    );
  }

  /// RFC 6749 section 2.3.1 HTTP Basic client authentication.
  ///
  /// Both values are form-urlencoded before the colon is joined and base64
  /// encoded, so any character the form encoding allows survives unchanged.
  static String basicAuthorization(String clientId, String clientSecret) {
    final credentials =
        '${Uri.encodeQueryComponent(clientId)}:'
        '${Uri.encodeQueryComponent(clientSecret)}';
    return 'Basic ${base64.encode(utf8.encode(credentials))}';
  }
}
