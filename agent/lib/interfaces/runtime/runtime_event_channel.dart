import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/interfaces/models/delivery/models.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/runtime/platform_session_channel.dart';

/// Delivers canonical events over whichever transport a session has.
///
/// The bridge owns session registration; this owner decides only where one
/// event goes: the attached response sink, the session's response emitter, or
/// the local platform channel.
class RuntimeEventChannel {
  RuntimeEventChannel({
    required this.sessionEmitters,
    required this.sessionChannels,
    required this.sessionDeviceIds,
  });

  /// Response emitters registered per session, keyed by session id.
  final Map<String, Future<void> Function(GatewayResponse response)>
  sessionEmitters;

  /// Local platform channels attached per session, keyed by session id.
  final Map<String, PlatformSessionChannel> sessionChannels;

  /// The device each session's channel belongs to.
  final Map<String, String> sessionDeviceIds;

  /// Where responses go when a host attached a sink instead of a channel.
  void Function(GatewayResponse response)? responseSink;

  /// The emitter for [sessionId], falling back to the attached response sink.
  Future<void> Function(GatewayResponse response)? emitterFor(String sessionId) {
    final emitter = sessionEmitters[sessionId];
    if (emitter != null) return emitter;
    final sink = responseSink;
    return sink == null ? null : (response) async => sink(response);
  }

  Future<void> emit({
    required String sessionId,
    required String eventType,
    required Map<String, dynamic> payload,
    required DeliveryPolicy delivery,
    required OriginContext? origin,
    String? eventId,
  }) async {
    final resolvedEventId = eventId ?? EventId.generate();
    final response = GatewayResponse(
      sessionId: sessionId,
      platformId: origin?.platformId,
      eventId: resolvedEventId,
      origin: origin,
      delivery: delivery,
      message: Message(
        role: MessageRole.assistant,
        metadata: {
          'canonical_event_type': eventType,
          'canonical_payload': payload,
        },
      ),
    );
    final sink = responseSink;
    if (sink != null) {
      sink(response);
      return;
    }
    final emitter = sessionEmitters[sessionId];
    if (emitter != null) {
      await emitter(response);
      return;
    }

    await sendProtocolEvent(
      sessionId: sessionId,
      eventType: eventType,
      payload: {
        ...payload,
        'event_id': resolvedEventId,
        'delivery': delivery.toJson(),
      },
    );
  }

  Future<void> sendProtocolEvent({
    required String sessionId,
    required String eventType,
    required Map<String, dynamic> payload,
  }) async {
    final channel = sessionChannels[sessionId];
    if (channel == null) {
      throw StateError(
        'No local platform client is attached to session $sessionId.',
      );
    }

    await channel.sendProtocolEvent(eventType, {
      ...payload,
      if (sessionDeviceIds[sessionId] != null)
        'device_id': sessionDeviceIds[sessionId],
      'session_id': sessionId,
    });
  }
}
