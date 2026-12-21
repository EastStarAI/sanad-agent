import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';

import 'mcp_command_handler.dart';
import 'tool_groups_command_handler.dart';

/// Routes the capability-family commands to the handler that owns each family.
///
/// The gateway bridge only routes: it asks this owner for the envelope of an
/// event and emits it. Connector commands stay with [McpCommandHandler] and
/// tool-group commands with [ToolGroupsCommandHandler], so neither family grows
/// the bridge's own switch.
///
/// Both handlers are resolved only for the event family that needs them, so
/// routing an unrelated command never constructs them or their dependencies.
final class CapabilityCommandHandler {
  CapabilityCommandHandler({
    required McpCommandHandler Function() mcpHandler,
    required ToolGroupsCommandHandler Function() toolGroupsHandler,
  }) : _mcpHandler = mcpHandler,
       _toolGroupsHandler = toolGroupsHandler;

  final McpCommandHandler Function() _mcpHandler;
  final ToolGroupsCommandHandler Function() _toolGroupsHandler;

  /// The envelope for one capability command, or `null` when [event] is not one.
  Future<Map<String, dynamic>?> buildEnvelope(CanonicalEvent event) async {
    switch (event.type) {
      case CanonicalEventTypes.listConnectorCatalog:
        return _mcpHandler().buildConnectorCatalogEnvelope(event);
      case CanonicalEventTypes.connectConnector:
        return _mcpHandler().buildConnectConnectorEnvelope(event);
      case CanonicalEventTypes.revokeConnectorAuthorization:
        return _mcpHandler().buildRevokeConnectorAuthorizationEnvelope(event);
      case CanonicalEventTypes.toolsGroups:
        return _toolGroupsHandler().buildGroupsEnvelope(event);
      case CanonicalEventTypes.toolsSetGroup:
        return _toolGroupsHandler().buildSetGroupEnvelope(event);
    }
    return null;
  }
}
