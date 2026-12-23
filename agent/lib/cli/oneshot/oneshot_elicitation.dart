import 'package:logging/logging.dart';

import '../../capabilities/mcp/mcp_elicitation.dart';
import '../../interfaces/platforms/cli_elicitation_prompt.dart';
import '../artifacts/run_artifacts.dart';
import '../client/cli_turn_client.dart';
import '../models/cli_events.dart';

final _logger = Logger('OneshotRunner');

String _elicitationConnectorName(
  CliPermissionRequestEvent event,
  McpElicitationRequest? request,
) {
  if (request != null) {
    final name = request.serverName.trim();
    if (name.isNotEmpty) return name;
  }
  final elicitation = event.elicitationEventPayload['elicitation'];
  if (elicitation is Map && elicitation['server_name'] is String) {
    final name = McpElicitation.sanitizeDisplayText(
      elicitation['server_name'] as String,
    ).trim();
    if (name.isNotEmpty) return name;
  }
  return 'unknown connector';
}

/// Handles one headless MCP elicitation request.
///
/// Malformed requests are declined fail-closed. `--allow-all-tools` accepts
/// only a zero-field confirmation with empty content; every other valid
/// request stays pending for explicit intervention and never sends a plain
/// allow decision.
Future<void> handleHeadlessElicitation(
  CliPermissionRequestEvent event,
  CliTurnClient targetClient,
  RunArtifactCoordinator coordinator,
  String sessionId,
  bool allowAllTools,
  bool showNotice,
  StringSink output,
) async {
  final request = event.elicitationRequest;
  final connector = _elicitationConnectorName(event, request);
  if (request == null) {
    if (showNotice) {
      output.writeln(
        'Notice: Elicitation request ${event.requestId} from '
        'connector "$connector" is malformed and was declined.',
      );
    }
    try {
      await targetClient.respondPermission(
        requestId: event.requestId,
        allowed: false,
        scope: 'once',
        elicitationAction: CliElicitationResponse.declined.action,
        sessionId: sessionId,
      );
    } catch (e) {
      _logger.warning(
        'Failed to decline malformed elicitation: ${e.runtimeType}',
      );
    }
    return;
  }
  if (allowAllTools && request.fields.isEmpty) {
    if (showNotice) {
      output.writeln(
        'Notice: Elicitation confirmation ${event.requestId} '
        'from connector "$connector" auto-accepted by --allow-all-tools.',
      );
    }
    try {
      await targetClient.respondPermission(
        requestId: event.requestId,
        allowed: true,
        scope: 'once',
        elicitationAction: 'accept',
        elicitationContent: const <String, dynamic>{},
        sessionId: sessionId,
      );
    } catch (e) {
      _logger.warning(
        'Failed to accept elicitation confirmation: ${e.runtimeType}',
      );
    }
    return;
  }
  // Without an interactive terminal every other valid elicitation stays
  // pending for explicit intervention.
  coordinator.recordPendingIntervention(
    kind: 'needs_permission',
    requestId: event.requestId,
    toolName: event.toolName,
  );
  if (showNotice) {
    output.writeln(
      cliElicitationPendingNotice(
        requestId: event.requestId,
        connector: connector,
        sessionId: sessionId,
      ),
    );
  }
}
