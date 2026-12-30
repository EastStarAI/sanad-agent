import 'package:sanad_agent/capabilities/hooks/hook_settings.dart';
import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/engine/runtime/work_notification_attribution.dart';
import 'package:sanad_agent/evolution/models/pending_steer_send_now.dart';
import 'package:uuid/uuid.dart';
import '../../../../core/models/message.dart';
import '../../../models/gateway_event.dart';
import '../../../models/agent_turn_request.dart';

/// Translates raw gateway data (Canonical Protocol) to Sanad Agent GatewayEvents.
class CanonicalToAgent {
  /// Whether [data] is an explicit steer that carries attachment identity.
  ///
  /// A steer cannot carry files: only the attachment admission surface can own
  /// staged bytes, and a steer has no admission of its own. Both gateway
  /// ingresses refuse this shape with one correlated typed outcome before
  /// translation, so it is never silently dropped; [translate] keeps returning
  /// `null` for it as a last fail-closed guard. A text-only steer, including a
  /// queue promotion, is unaffected.
  static bool isAttachmentBearingSteer(Map<String, dynamic> data) {
    final command = data['command']?.toString();
    final rawPayload = data['payload'];
    final payload = rawPayload is Map<String, dynamic>
        ? rawPayload
        : rawPayload is Map
        ? Map<String, dynamic>.from(rawPayload)
        : <String, dynamic>{};
    final mode = payload['mode']?.toString();
    final isSteer =
        command == 'steer' ||
        command == 'session.steer' ||
        (command == 'think' && mode == 'steer');
    if (!isSteer) return false;
    final attachmentIds = _attachmentIds(payload);
    return attachmentIds == null || attachmentIds.isNotEmpty;
  }

  static GatewayEvent? translate(Map<String, dynamic> data, String platformId) {
    final command = data['command'] as String?;
    final rawPayload = data['payload'];
    final payload = rawPayload is Map<String, dynamic>
        ? rawPayload
        : rawPayload is Map
        ? Map<String, dynamic>.from(rawPayload)
        : <String, dynamic>{};

    // Default session_id logic
    var sessionId = payload['session_id'] as String?;
    if (sessionId == null || sessionId.isEmpty) {
      if (command == 'create_session') {
        sessionId = const Uuid().v4();
      } else {
        sessionId = 'default';
      }
    }
    final runId =
        payload['run_id'] as String? ??
        data['run_id'] as String? ??
        (command == 'create_session' ? payload['request_id'] as String? : null);

    final mode = payload['mode'] as String?;
    final providerInstanceId = payload['provider_instance_id'] as String?;
    final providerId = payload['provider_id'] as String?;
    final deliveryIntent = payload['delivery_intent'] == 'queue'
        ? MessageDeliveryIntent.queue
        : MessageDeliveryIntent.auto;
    final attachmentIds = _attachmentIds(payload);
    if (attachmentIds == null) return null;
    if (isAttachmentBearingSteer(data)) return null;
    if (command == 'steer' || (command == 'think' && mode == 'steer')) {
      final text = payload['message'] as String? ?? '';
      final turnRequest = AgentTurnRequest(
        sessionId: sessionId,
        message: text,
        workspaceId: _workspaceId(payload),
        providerInstanceId: providerInstanceId,
        providerId: providerId,
        model: payload['model'] as String?,
        thinkingMode: payload['thinking_mode'] as String?,
        requestId: payload['request_id'] as String?,
        deliveryIntent: deliveryIntent,
        metadata: _turnMetadata(payload, platformId),
      );
      return GatewayEvent(
        sessionId: sessionId,
        platformId: platformId,
        type: 'steer',
        message: Message(role: MessageRole.user, content: text),
        metadata: data,
        runId: runId,
        turnRequest: turnRequest,
      );
    }

    if (command == 'think') {
      final text = payload['message'] as String? ?? '';
      final turnRequest = AgentTurnRequest(
        sessionId: sessionId,
        message: text,
        workspaceId: _workspaceId(payload),
        providerInstanceId: providerInstanceId,
        providerId: providerId,
        model: payload['model'] as String?,
        thinkingMode: payload['thinking_mode'] as String?,
        requestId: payload['request_id'] as String?,
        deliveryIntent: deliveryIntent,
        metadata: {
          ..._turnMetadata(payload, platformId),
          if (attachmentIds.isNotEmpty) 'attachment_ids': attachmentIds,
        },
      );
      return GatewayEvent(
        sessionId: sessionId,
        platformId: platformId,
        message: Message(role: MessageRole.user, content: text),
        metadata: data,
        runId: runId,
        turnRequest: turnRequest,
      );
    }

    if (command == 'stop') {
      return GatewayEvent(
        sessionId: sessionId,
        platformId: platformId,
        type: 'stop',
        message: Message(role: MessageRole.user, content: ''),
        metadata: data,
        runId: runId,
      );
    }

    if (command == 'create_session') {
      final turnRequest = AgentTurnRequest(
        sessionId: sessionId,
        message: '',
        workspaceId: _workspaceId(payload),
        providerInstanceId: providerInstanceId,
        providerId: providerId,
        model: payload['model'] as String?,
        thinkingMode: payload['thinking_mode'] as String?,
        requestId: runId,
      );
      return GatewayEvent(
        sessionId: sessionId,
        platformId: platformId,
        type: command ?? 'create_session',
        message: Message(role: MessageRole.user, content: ''),
        metadata: data,
        runId: runId,
        turnRequest: turnRequest,
      );
    }

    // Reject unknown commands instead of translating them to a fallback message
    return null;
  }

  static String? _workspaceId(Map<String, dynamic> payload) {
    final raw = payload['workspace_id'];
    if (raw is! String) return null;
    final authority = CommandAuthority.fromStamped(
      payload[CommandAuthority.payloadKey],
    );
    if (!authority.isOwner && CommandAuthority.isRawWorkspacePathValue(raw)) {
      return null;
    }
    return raw;
  }

  static List<String>? _attachmentIds(Map<String, dynamic> payload) {
    final raw = payload['attachment_ids'];
    if (raw == null) return const [];
    if (raw is! List || raw.length > 4) return null;
    final ids = <String>[];
    for (final value in raw) {
      if (value is! String ||
          value.trim().isEmpty ||
          value.contains('/') ||
          value.contains(r'\') ||
          ids.contains(value)) {
        return null;
      }
      ids.add(value);
    }
    return List<String>.unmodifiable(ids);
  }

  static Map<String, dynamic> _turnMetadata(
    Map<String, dynamic> payload,
    String platformId,
  ) {
    final rawSessionMetadata = payload['session_metadata'];
    final sessionMetadata = rawSessionMetadata is Map
        ? Map<String, dynamic>.from(rawSessionMetadata)
        : <String, dynamic>{};
    final authority = CommandAuthority.fromStamped(
      payload[CommandAuthority.payloadKey],
    );
    // Conversation hooks are set only by an admitted local CLI run
    // (Task 720): the platform is assigned by the receiving transport and
    // the authority was overwritten at ingress, so a cloud payload cannot
    // pass by forging either the marker or the reserved key. The turn
    // orchestrator re-checks the same gate and re-validates the document.
    final admitted =
        platformId == 'local_gateway' &&
        authority.isOwner &&
        sessionMetadata[runCommandTurnMetadataKey] == true;
    if (!admitted) sessionMetadata.remove(conversationHooksMetadataKey);
    // The admitted (stored) key is written only by local admission; a
    // turn-carried copy is never trusted.
    sessionMetadata.remove(admittedConversationHooksMetadataKey);
    // The promoted-batch marker is daemon-owned; a client never sets it.
    return CommandAuthority.stampTurnMetadata({
        ...sessionMetadata,
        if (payload['platform_tools'] != null)
          'platform_tools': payload['platform_tools'],
    }, authority)..remove(compactionCancelPromotedKey);
  }
}
