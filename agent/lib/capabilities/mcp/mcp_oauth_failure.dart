/// The bounded failure states an OAuth authorization can end in.
///
/// A code is stable protocol data: the Client maps it to localized copy and
/// never renders an error message verbatim. Each code names one cause the user
/// can act on, so a failure is never an unbounded string.
enum McpOAuthFailureCode {
  /// The provider advertised no dynamic registration and no client was
  /// supplied, so there is no client identity to authorize with.
  registrationUnavailable('registration_unavailable'),

  /// The pinned redirect the provider requires could not be opened on this
  /// machine, or the flow was started on a redirect the provider will not
  /// accept.
  redirectMismatch('redirect_mismatch'),

  /// The provider refused the requested permissions.
  scopeDenied('scope_denied'),

  /// The flow outlived its lifetime before the provider answered.
  flowExpired('flow_expired'),

  /// The provider no longer honors the stored grant (revoked or invalidated).
  authorizationRevoked('authorization_revoked'),

  /// The supplied client identity cannot be used, rejected before any network
  /// call.
  invalidClient('invalid_client'),

  /// The browser returned a callback this flow cannot validate.
  callbackInvalid('callback_invalid'),

  /// The token endpoint refused the authorization code.
  tokenExchangeFailed('token_exchange_failed'),

  /// Discovery or registration could not reach a usable metadata document.
  metadataUnavailable('metadata_unavailable');

  const McpOAuthFailureCode(this.wireName);

  /// Stable, locale-independent identity used by protocol and automation.
  final String wireName;

  static McpOAuthFailureCode? fromWire(Object? value) {
    final wire = value?.toString();
    for (final code in values) {
      if (code.wireName == wire) return code;
    }
    return null;
  }
}

/// A typed OAuth failure that never carries token or client material.
///
/// The message is one bounded sentence; [toString] returns only that sentence,
/// so a log line, a protocol error, or an exception string can never leak a
/// value the caller passed in.
class McpOAuthException implements Exception {
  const McpOAuthException(this.code, this.message);

  final McpOAuthFailureCode code;
  final String message;

  @override
  String toString() => message;
}

/// Which identity authorized a connector, in the locked priority order.
enum McpOAuthClientPath {
  /// The client already stored on the connector configuration.
  configured('configured'),

  /// A client this daemon registered with the provider just now.
  dynamicRegistration('dynamic_registration'),

  /// A client the user created with the provider and supplied here.
  userSupplied('user_supplied');

  const McpOAuthClientPath(this.wireName);

  final String wireName;
}

/// The locked authorization identity order for one connector.
///
/// An existing user configuration always wins, because the user already chose
/// that client and must not be asked again. Dynamic registration comes next,
/// because it needs no user action at all. A user-supplied client is the last
/// resort, and its absence is a typed failure rather than an unbounded error.
class McpOAuthClientResolution {
  const McpOAuthClientResolution._();

  static McpOAuthClientPath resolvePath({
    required String? configuredClientId,
    required String? suppliedClientId,
    required bool dynamicRegistrationAdvertised,
  }) {
    if (_hasText(configuredClientId)) return McpOAuthClientPath.configured;
    if (dynamicRegistrationAdvertised) {
      return McpOAuthClientPath.dynamicRegistration;
    }
    if (_hasText(suppliedClientId)) return McpOAuthClientPath.userSupplied;
    throw const McpOAuthException(
      McpOAuthFailureCode.registrationUnavailable,
      'This provider offers no automatic client registration and no client '
      'was supplied. Create an application with the provider and connect '
      'again with its application ID.',
    );
  }

  /// The bounded form of a client identifier, or `null` when unusable.
  ///
  /// The value is never echoed: a user can paste a secret into this field, so
  /// a rejection must not repeat it.
  static String? validateClientId(String? value) {
    if (value == null) return null;
    final trimmed = value.trim();
    if (trimmed.isEmpty) return null;
    if (!_clientValuePattern.hasMatch(trimmed)) {
      throw const McpOAuthException(
        McpOAuthFailureCode.invalidClient,
        'The application ID is not a usable client identifier.',
      );
    }
    return trimmed;
  }

  /// The bounded form of an optional client secret, or `null` when absent.
  static String? validateClientSecret(String? value) {
    if (value == null) return null;
    if (value.isEmpty) return null;
    if (!_secretValuePattern.hasMatch(value)) {
      throw const McpOAuthException(
        McpOAuthFailureCode.invalidClient,
        'The client secret is not usable.',
      );
    }
    return value;
  }

  /// Printable ASCII without spaces: enough for a GUID or an opaque id and
  /// nothing a header or a form body would have to escape.
  static final RegExp _clientValuePattern = RegExp(r'^[\x21-\x7e]{1,512}$');

  static final RegExp _secretValuePattern = RegExp(r'^[\x21-\x7e]{1,2048}$');

  static bool _hasText(String? value) => value != null && value.trim().isNotEmpty;
}

/// The loopback redirect an authorization flow listens on.
///
/// A provider that requires an exact redirect match needs one fixed address, so
/// the catalog declares it and the daemon binds exactly that port. When [port]
/// is `null` the operating system chooses one, which is the behavior for a
/// provider that accepts any loopback address.
class McpOAuthRedirect {
  const McpOAuthRedirect({
    this.host = loopbackHost,
    this.port,
    this.path = defaultPath,
  });

  /// The loopback IPv4 literal a flow listens on.
  static const String loopbackHost = '127.0.0.1';

  /// The alternate loopback hostname a provider may require verbatim.
  static const String localhostHost = 'localhost';

  /// Whether [host] names the loopback interface of the daemon's machine.
  ///
  /// Both loopback literals are accepted because a provider may match its
  /// redirect URI exactly and treat `localhost` and `127.0.0.1` as distinct.
  static bool isLoopbackHost(String host) =>
      host == loopbackHost || host == localhostHost;

  /// The callback path every flow listens on.
  static const String defaultPath = '/callback';

  /// An OS-assigned loopback port.
  static const McpOAuthRedirect ephemeral = McpOAuthRedirect();

  final String host;

  /// The pinned port, or `null` when the operating system chooses it.
  final int? port;

  final String path;

  bool get isPinned => port != null;

  /// Whether this redirect is one the daemon can bind.
  ///
  /// Only a loopback literal of the machine the daemon runs on is accepted, so
  /// a catalog entry can never point a sign-in at another machine while the UI
  /// states the browser must run beside the daemon.
  bool get isBindable =>
      isLoopbackHost(host) && (port == null || _validPort);

  bool get _validPort => port != null && port! >= 1024 && port! <= 65535;

  /// The exact redirect address for a bound port.
  Uri uriFor(int boundPort) => Uri.parse('http://$host:$boundPort$path');

  /// The address a user must register when [port] is pinned.
  Uri get pinnedUri => uriFor(port!);
}
