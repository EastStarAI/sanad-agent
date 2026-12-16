import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';

/// Resolves the configured default model for a provider instance when present.
String? defaultModelForProvider(String providerInstanceId) {
  if (!getIt.isRegistered<ProviderInstanceRepository>()) {
    return null;
  }
  return getIt<ProviderInstanceRepository>()
      .findById(providerInstanceId)
      ?.defaultModel;
}

/// Builds the turn request for an inbound gateway event when the event does not
/// already carry a typed request.
AgentTurnRequest buildTurnRequestForEvent(
  GatewayEvent event, {
  String? requestedWorkspaceId,
}) {
  return event.turnRequest ??
      AgentTurnRequest(
        sessionId: event.sessionId,
        message: event.message.content ?? '',
        workspaceId: requestedWorkspaceId,
        model: event.metadata['payload']?['model'] as String?,
        providerInstanceId:
            event.metadata['payload']?['provider_instance_id'] as String?,
        providerId: event.metadata['payload']?['provider_id'] as String?,
        thinkingMode: event.metadata['payload']?['thinking_mode'] as String?,
        requestId: event.metadata['payload']?['request_id'] as String?,
        deliveryIntent: event.metadata['payload']?['delivery_intent'] == 'queue'
            ? MessageDeliveryIntent.queue
            : MessageDeliveryIntent.auto,
      );
}

/// Resolves the request identifier carried by either turn request shape.
String? requestIdForEvent(GatewayEvent event) {
  final turnRequestId = event.turnRequest?.requestId;
  if (turnRequestId != null && turnRequestId.isNotEmpty) {
    return turnRequestId;
  }

  final payload = event.metadata['payload'];
  if (payload is Map) {
    final requestId = payload['request_id']?.toString();
    if (requestId != null && requestId.isNotEmpty) {
      return requestId;
    }
  }

  return event.runId;
}

/// Applies a provider/model route without retaining orchestrator state.
AgentTurnRequest overrideTurnRoute(
  AgentTurnRequest request, {
  String? providerInstanceId,
  String? modelId,
  String? Function(String providerInstanceId)? defaultModelForProvider,
}) {
  if ((providerInstanceId == null || providerInstanceId.isEmpty) &&
      (modelId == null || modelId.isEmpty)) {
    return request;
  }

  final providerChanged =
      providerInstanceId != null &&
      providerInstanceId.isNotEmpty &&
      providerInstanceId != request.effectiveProviderInstanceId;

  String? resolvedModel = modelId;
  if (providerChanged && (modelId == null || modelId.isEmpty)) {
    resolvedModel = defaultModelForProvider?.call(providerInstanceId);
  } else if (modelId == null || modelId.isEmpty) {
    resolvedModel = request.model;
  }

  return request.copyWith(
    providerInstanceId: providerInstanceId,
    providerId: providerInstanceId,
    model: resolvedModel,
  );
}
