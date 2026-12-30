import '../discovery/local_gateway_discovery.dart';
import 'local_gateway_cli_client.dart';

/// Constructs and connects a [LocalGatewayCliClient] from discovery.
///
/// Discovery is the single owner of endpoint verification and probe policy;
/// this connector turns a verified result into an authenticated connection
/// without probing `/health` a second time.
class LocalGatewayClientConnector {
  const LocalGatewayClientConnector._();

  /// Discover the active daemon and connect to it.
  ///
  /// This is the first discovery for every gateway-backed CLI command
  /// (`sanad session …`, `sanad providers usage`, workspace, `sanad chat`), so
  /// it selects [GatewayDiscoveryIntent.startupAttach]: a healthy daemon whose
  /// event loop is busy is retried within the bounded startup budget instead
  /// of being reported as absent. Only timeouts are retried; a closed port
  /// refuses immediately.
  static Future<LocalGatewayCliClient> discoverAndConnect({
    String? urlOverride,
    int? portOverride,
    String? tokenOverride,
    String? sanadHomeOverride,
    String deviceId = 'cli_client',
    Duration connectTimeout = const Duration(seconds: 5),
    Duration requestTimeout = const Duration(seconds: 15),
    bool autoReconnect = true,
    WebSocketConnector? connector,
  }) async {
    final discovery = LocalGatewayDiscovery(
      sanadHomeOverride: sanadHomeOverride,
    );
    final result = await discovery.discover(
      urlOverride: urlOverride,
      portOverride: portOverride,
      tokenOverride: tokenOverride,
      intent: GatewayDiscoveryIntent.startupAttach,
    );

    return connectVerified(
      result,
      deviceId: deviceId,
      connectTimeout: connectTimeout,
      requestTimeout: requestTimeout,
      autoReconnect: autoReconnect,
      connector: connector,
    );
  }

  /// Connect to an endpoint that discovery already verified, without probing
  /// `/health` again.
  static Future<LocalGatewayCliClient> connectVerified(
    GatewayDiscoveryResult result, {
    String deviceId = 'cli_client',
    Duration connectTimeout = const Duration(seconds: 5),
    Duration requestTimeout = const Duration(seconds: 15),
    bool autoReconnect = true,
    WebSocketConnector? connector,
    bool forceDirectTransport = false,
  }) async {
    final client = LocalGatewayCliClient(
      gatewayUri: result.gatewayWsUri,
      token: result.token,
      deviceId: deviceId,
      connectTimeout: connectTimeout,
      requestTimeout: requestTimeout,
      autoReconnect: autoReconnect,
      connector: connector,
      forceDirectTransport: forceDirectTransport,
    );

    await client.connect();
    return client;
  }
}
