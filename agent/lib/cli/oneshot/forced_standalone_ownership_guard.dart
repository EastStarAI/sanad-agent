import '../discovery/local_gateway_discovery.dart';

/// Decides whether a forced `--standalone` run may proceed for this Home.
///
/// The pre-check owns the same evidence as the attach path: an explicitly
/// targeted endpoint keeps discovery's targeted bound, so a healthy but busy
/// daemon is not mistaken for an absent one. The ownership lease remains the
/// authoritative backstop.
class ForcedStandaloneOwnershipGuard {
  const ForcedStandaloneOwnershipGuard({
    required this.discovery,
    required this.gatewayUrl,
  });

  /// Shared run-scoped discovery; this guard never widens or narrows its
  /// probe deadline policy.
  final LocalGatewayDiscovery discovery;
  final String? gatewayUrl;

  /// Whether a healthy daemon is already serving this Home.
  ///
  /// A discovery failure means no healthy daemon was confirmed, which lets the
  /// standalone factory perform the authoritative ownership check.
  Future<bool> daemonIsActive() async {
    try {
      final owner = await discovery.discover(urlOverride: gatewayUrl);
      return owner.isDaemonRunning;
    } on GatewayDiscoveryException {
      return false;
    }
  }
}
