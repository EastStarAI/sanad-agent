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
  }) async {
    final client = LocalGatewayCliClient(
      gatewayUri: result.gatewayWsUri,
      token: result.token,
      deviceId: deviceId,
      connectTimeout: connectTimeout,
      requestTimeout: requestTimeout,
      autoReconnect: autoReconnect,
      connector: connector,
    );

    await client.connect();
    return client;
  }
}
