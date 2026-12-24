import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';

/// A suspended run kept in memory: the inbound event, the turn request it
/// produced, the runner that owns it, and the work item it is pinned to.
class SuspendedRun {
  final GatewayEvent event;
  final AgentTurnRequest request;
  final AgentRunner agentRunner;
  final String? workItemId;

  const SuspendedRun({
    required this.event,
    required this.request,
    required this.agentRunner,
    required this.workItemId,
  });
}
