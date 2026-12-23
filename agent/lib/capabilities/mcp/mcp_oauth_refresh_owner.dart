import 'mcp_oauth_service.dart';
import 'mcp_server_config.dart';
import 'sanad_settings_store.dart';

/// The one owner of a connector's OAuth renewal.
///
/// A rotating refresh token is spent once, so concurrent callers coalesce on a
/// single renewal and every later caller reads its stored result. The running
/// connection and a connector inspection/test both resolve headers here.
class McpOAuthRefreshOwner {
  McpOAuthRefreshOwner({
    required SanadSettingsStore settingsStore,
    required McpOAuthService oauthService,
  }) : _settingsStore = settingsStore,
       _oauthService = oauthService;

  final SanadSettingsStore _settingsStore;
  final McpOAuthService _oauthService;

  /// Expiry of a grant this owner renewed, newer than what configuration
  /// recorded, by connector name.
  final Map<String, DateTime> _refreshedExpiry = {};

  // One renewal in flight per connector.
  final Map<String, Future<String?>> _renewalsInFlight = {};

  void clear() {
    _refreshedExpiry.clear();
    _renewalsInFlight.clear();
  }

  /// Headers for [config], renewing its stored sign-in when that has expired.
  ///
  /// [suppliedHeaders] come from a draft inspection: an ephemeral credential is
  /// used as given, while a copy of the stored sign-in renews exactly like the
  /// running connection's.
  Future<Map<String, String>> resolveHeaders(
    McpServerConfig config, {
    Map<String, String>? suppliedHeaders,
  }) async {
    if (config.authType != McpAuthType.oauth) {
      return suppliedHeaders ?? _settingsStore.resolveHeaders(config);
    }
    final storedHeaders = _settingsStore.resolveHeaders(config);
    final headers = suppliedHeaders ?? storedHeaders;
    // A sign-in saved for another address is not renewed for this one.
    if (!config.oauthSignInMatchesServer) return headers;
    // An ephemeral credential (a draft's bearer override or explicit header)
    // is used as given; only the stored sign-in is renewed.
    if (suppliedHeaders != null &&
        suppliedHeaders['Authorization'] != storedHeaders['Authorization']) {
      return headers;
    }
    final expiresAt = _refreshedExpiry[config.name] ?? config.tokenExpiry;
    if (expiresAt == null || expiresAt.isAfter(DateTime.now())) return headers;

    final authorization = await _renewedAuthorization(config);
    if (authorization == null) return headers;
    return {...headers, 'Authorization': authorization};
  }

  /// A caller that arrives while a renewal runs waits for it instead of
  /// spending the rotated refresh token again.
  Future<String?> _renewedAuthorization(McpServerConfig config) {
    final active = _renewalsInFlight[config.name];
    if (active != null) return active;
    final renewal = _trackedRenewal(config);
    _renewalsInFlight[config.name] = renewal;
    return renewal;
  }

  Future<String?> _trackedRenewal(McpServerConfig config) async {
    try {
      return await _performRenewal(config);
    } finally {
      _renewalsInFlight.remove(config.name);
    }
  }

  Future<String?> _performRenewal(McpServerConfig config) async {
    final refreshToken = _settingsStore.resolveOAuthRefreshToken(config);
    if (refreshToken == null) return null;
    final grant = await _oauthService.refresh(
      config: config,
      refreshToken: refreshToken,
      clientSecret: _settingsStore.resolveOAuthClientSecret(config),
    );
    final renewed = await _settingsStore.applySecretMutations(
      config,
      {
        'oauth': {
          'access_token': grant.accessToken,
          if (grant.refreshToken != null) 'refresh_token': grant.refreshToken!,
        },
      },
      reuseRefs: true,
    );
    _refreshedExpiry[config.name] = DateTime.now().add(
      Duration(seconds: grant.expiresIn ?? 3600),
    );
    return _settingsStore.resolveHeaders(renewed)['Authorization'] ??
        'Bearer ${grant.accessToken}';
  }
}
