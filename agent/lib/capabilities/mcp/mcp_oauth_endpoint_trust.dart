/// Owns which OAuth addresses this daemon is willing to contact.
///
/// Every rule here answers one question: may a request, or a credential, go to
/// this address in a flow for this resource? Keeping the answer in one owner
/// keeps discovery, registration, and the token exchange consistent.
library;

import 'mcp_oauth_failure.dart';

/// Whether [value] is an absolute plain-HTTP or HTTPS address with a host.
bool isHttpOAuthUri(Uri? value) =>
    value != null &&
    value.hasAuthority &&
    (value.scheme == 'http' || value.scheme == 'https');

/// Whether [value] may receive a request in a flow for [resource].
///
/// HTTPS is always trusted. Plain HTTP is trusted on the loopback interface,
/// or on the host of a connector the user typed as plain HTTP: the user's own
/// address is the trust anchor, so an HTTPS connector never falls back to
/// HTTP. User-typed OAuth endpoints do not go through this rule at all
/// (decision card 258 keeps plain HTTP sign-in working on any host).
bool isTrustedOAuthEndpoint(Uri? value, Uri resource) {
  if (!isHttpOAuthUri(value)) return false;
  if (value!.scheme == 'https') return true;
  return McpOAuthRedirect.isLoopbackHost(value.host) ||
      (resource.scheme == 'http' && value.host == resource.host);
}

/// [value] returned when trusted for [resource], refused otherwise.
///
/// The one bounded sentence names only the scheme, host, and port so no
/// provider path or query reaches an error.
Uri requireTrustedOAuthEndpoint(Uri? value, Uri resource, String label) {
  if (isTrustedOAuthEndpoint(value, resource)) return value!;
  throw McpOAuthException(
    McpOAuthFailureCode.metadataUnavailable,
    'The OAuth $label at ${describeOAuthAddress(value)} must use HTTPS.',
  );
}

/// Renders an address for a failure message without its path or query.
String describeOAuthAddress(Uri? value) {
  if (value == null || !value.hasAuthority) return '${value?.scheme ?? ''}:';
  final port = value.hasPort ? ':${value.port}' : '';
  return '${value.scheme}://${value.host}$port';
}
