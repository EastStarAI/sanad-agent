/// Bounded scope selection for one MCP OAuth authorization request.
///
/// RFC 9728 section 2 lets a protected resource publish the scope values it
/// uses in its `scopes_supported` list. A catalog entry that pins its own
/// scopes still wins; otherwise the protected resource's advertised list is
/// what the authorization request asks for. Anything malformed or beyond the
/// bounds is rejected as a whole so a hostile or broken document can never
/// inflate the authorization request or inject an arbitrary scope token.
class McpOAuthScopes {
  const McpOAuthScopes._();

  /// The largest advertised scope list this client will request.
  static const int maxAdvertisedScopes = 64;

  /// The largest single scope token this client will accept.
  static const int maxAdvertisedScopeLength = 64;

  /// The largest space-joined `scope` parameter this client will send.
  static const int maxRequestedScopeLength = 2048;

  /// One scope token: the same bounded character set the connector catalog
  /// accepts, so a provider value can never add whitespace, separators, or
  /// control characters to the request.
  static final RegExp _tokenPattern = RegExp(
    r'^[A-Za-z0-9][A-Za-z0-9._:/-]{0,63}$',
  );

  /// Normalizes a caller-declared scope list, preserving order.
  static List<String> normalize(Iterable<Object?> values) => List.unmodifiable(
    values
        .map((value) => value.toString().trim())
        .where((value) => value.isNotEmpty),
  );

  /// The resource-advertised scopes from a protected-resource document.
  ///
  /// Returns an empty list when the field is absent, empty, malformed, or
  /// over any bound; the flow then keeps its previous behavior and sends no
  /// `scope` parameter.
  static List<String> advertised(Object? raw) {
    if (raw is! List || raw.isEmpty || raw.length > maxAdvertisedScopes) {
      return const <String>[];
    }
    final scopes = <String>[];
    final seen = <String>{};
    for (final item in raw) {
      if (item is! String) return const <String>[];
      final scope = item.trim();
      if (scope.isEmpty ||
          scope.length > maxAdvertisedScopeLength ||
          !_tokenPattern.hasMatch(scope)) {
        return const <String>[];
      }
      if (seen.add(scope)) scopes.add(scope);
    }
    if (scopes.join(' ').length > maxRequestedScopeLength) {
      return const <String>[];
    }
    return List.unmodifiable(scopes);
  }

  /// Pinned entry scopes win; otherwise the resource's advertised scopes;
  /// otherwise no scope parameter is sent.
  static List<String> resolve({
    required List<String> pinned,
    required List<String> advertised,
  }) => pinned.isNotEmpty ? pinned : advertised;
}
