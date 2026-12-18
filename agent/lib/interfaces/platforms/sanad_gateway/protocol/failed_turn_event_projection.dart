import '../../../../core/models/message.dart';
import '../../../../evolution/db/message_history_identity.dart';
import '../../../wire_instant.dart';
import 'canonical_events.dart';

/// Builds the additive canonical `failed_turn` payload from a durable
/// display-only failed-turn assistant row.
///
/// History projection and live translation share this owner so both wire
/// copies carry the same sanitized descriptor, committed identity, normalized
/// metadata, and UTC `created_at` without duplicating field rules.
class FailedTurnEventProjection {
  const FailedTurnEventProjection._();

  static Map<String, dynamic> payload({
    required Message message,
    required Object id,
    String? sessionId,
    String? requestId,
    String? runId,
    String? turnId,
    String? createdAt,
  }) {
    final normalized =
        WireInstant.normalizeMetadata(message.metadata) ??
        const <String, dynamic>{};
    final metadata = Map<String, dynamic>.from(normalized);
    if (metadata['created_at'] != null) {
      metadata['created_at'] = WireInstant.normalizeOrNull(
        metadata['created_at'],
      );
    }

    final content = _text(message.content) ?? _text(metadata['message']) ?? '';
    final title = _text(metadata['title']);
    final descriptorMessage = _text(metadata['message']) ?? content;
    final providerMessage = _text(metadata['provider_message']);
    final providerInstanceId = _text(metadata['provider_instance_id']);
    final providerDisplayName = _text(metadata['provider_display_name']);
    final model = _text(metadata['model']);
    final reason = _text(metadata['reason']);
    final repliesTo = _text(metadata['replies_to_message_id']);
    final resolvedRequestId =
        _text(requestId) ?? _text(metadata['request_id']);
    final resolvedTurnId = _text(turnId) ?? _text(metadata['turn_id']);
    final resolvedRunId = _text(runId) ?? _text(metadata['run_id']);
    final retryable = metadata['retryable'];
    final actionsRaw = metadata['actions'];
    final actions = actionsRaw is List
        ? actionsRaw
              .map((value) => value.toString().trim())
              .where((value) => value.isNotEmpty)
              .toList(growable: false)
        : const <String>[];
    final createdRaw =
        _text(createdAt) ?? _text(metadata['created_at']?.toString());
    final createdAtWire =
        WireInstant.normalizeOrNull(createdRaw)?.toString() ??
        WireInstant.encode(DateTime.now());

    return <String, dynamic>{
      'id': id,
      'sender': 'ai',
      'type': CanonicalEventTypes.failedTurn,
      'content': content,
      if (sessionId != null && sessionId.isNotEmpty) 'session_id': sessionId,
      'request_id': ?resolvedRequestId,
      'replies_to_message_id': ?repliesTo,
      'provider_instance_id': ?providerInstanceId,
      'provider_display_name': ?providerDisplayName,
      'model': ?model,
      'reason': ?reason,
      if (retryable is bool) 'retryable': retryable,
      'title': ?title,
      'message': descriptorMessage,
      'provider_message': ?providerMessage,
      'actions': actions,
      ...MessageHistoryIdentity.wireFields(message),
      'turn_id': ?resolvedTurnId,
      'run_id': ?resolvedRunId,
      'created_at': createdAtWire,
      'metadata': metadata,
    };
  }

  static String? _text(Object? value) {
    final trimmed = value?.toString().trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }
}
