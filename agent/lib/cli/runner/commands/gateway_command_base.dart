import 'dart:async';

import '../../client/local_gateway_cli_client.dart';
import '../../client/local_gateway_client_connector.dart';
import '../../discovery/local_gateway_discovery.dart';
import '../../oneshot/oneshot_runner.dart';
import '../sanad_command.dart';

/// Fields a command family exposes so its subcommands can inherit the same
/// gateway client resolution without duplicating it.
abstract class GatewayClientHost {
  ClientFactory? get clientFactory;
  LocalGatewayCliClient? get clientOverride;
}

/// Shared gateway-backed CLI command base.
///
/// Owns common option registration, client resolution (explicit override,
/// parent family, injected factory, discovery), lifecycle disposal, and
/// endpoint-failure forwarding so every gateway-backed command family resolves
/// its client identically.
abstract class GatewayCommandBase extends SanadCommand {
  final ClientFactory? clientFactory;
  final LocalGatewayCliClient? clientOverride;

  GatewayCommandBase({
    this.clientFactory,
    this.clientOverride,
    super.customAction,
  }) {
    addCommonOptions(argParser);
  }

  Future<({LocalGatewayCliClient client, bool shouldDispose})>
  getClient() async {
    if (clientOverride != null) {
      return (client: clientOverride!, shouldDispose: false);
    }
    if (parent case final GatewayClientHost host) {
      if (host.clientOverride != null) {
        return (client: host.clientOverride!, shouldDispose: false);
      }
      if (host.clientFactory != null) {
        final c = await host.clientFactory!(
          urlOverride: gatewayUrl,
          sanadHomeOverride: sanadHome,
        );
        return (client: c, shouldDispose: true);
      }
    }
    if (clientFactory != null) {
      final c = await clientFactory!(
        urlOverride: gatewayUrl,
        sanadHomeOverride: sanadHome,
      );
      return (client: c, shouldDispose: true);
    }
    final c = await LocalGatewayClientConnector.discoverAndConnect(
      urlOverride: gatewayUrl,
      sanadHomeOverride: sanadHome,
    );
    return (client: c, shouldDispose: true);
  }

  Future<T> withClient<T>(
    Future<T> Function(LocalGatewayCliClient client) action,
  ) async {
    final handle = await getClient();
    try {
      return await action(handle.client);
    } finally {
      if (handle.shouldDispose) {
        try {
          await handle.client.dispose();
        } catch (_) {}
      }
    }
  }

  /// Lets endpoint resolution failures reach the top-level runner.
  ///
  /// Those failures are environment answers (no live runtime for the selected
  /// Home, a foreign record, an unreachable recorded endpoint), so the runner
  /// reports the actionable message and the configuration exit code instead of
  /// a command-specific "failed to …" wrapper.
  void rethrowEndpointFailure(Object error) {
    if (error is GatewayDiscoveryException) throw error;
  }
}
