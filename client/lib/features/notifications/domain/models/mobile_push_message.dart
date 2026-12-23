import 'dart:convert';

import 'package:equatable/equatable.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_payload.dart';

/// One push message as the operating system handed it to this Client.
///
/// A push is only a wake-up: it carries the same canonical notification payload
/// the socket would deliver, and nothing here decides whether it is shown. The
/// message rebuilds a canonical `device_event` from the provider data so that
/// [NotificationPayload.fromEvent] stays the single parser for every transport;
/// a second parser would drift from the socket path.
///
/// The payload is complete on its own, which is what lets a terminated Client
/// act on a notification without a socket: [payload] resolves the kind, the
/// deep link, the copy, the actions, and the expiry from the message alone.
class MobilePushMessage extends Equatable {
  const MobilePushMessage({required this.data});

  /// Reads a message from the provider data map.
  ///
  /// Per §7.11, the relay sends the canonical envelope as one JSON string under
  /// [envelopeKey] (plus top-level `session_id` for native foreground checks).
  /// Messages without [envelopeKey] are ignored rather than reconstructed from
  /// flat routing keys.
  factory MobilePushMessage.fromData(Map<String, Object?> data) {
    return MobilePushMessage(
      data: <String, String>{
        for (final entry in data.entries)
          if (entry.key.trim().isNotEmpty && entry.value != null)
            entry.key.trim(): entry.value.toString(),
      },
    );
  }

  /// Decodes the JSON string a platform channel delivered.
  ///
  /// Anything unreadable yields `null`, because a message this build cannot
  /// parse must not become a notification with a guessed identity.
  static MobilePushMessage? decode(Object? raw) {
    if (raw is Map) return MobilePushMessage.fromData(Map<String, Object?>.from(raw));
    if (raw is! String || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return MobilePushMessage.fromData(Map<String, Object?>.from(decoded));
    } on FormatException {
      return null;
    }
  }

  /// The key that carries the canonical envelope as JSON.
  static const String envelopeKey = 'sanad_envelope';

  /// The action the user pressed, when this message reports an interaction.
  static const String actionKey = 'action_id';

  /// Monotonic id assigned by the Android push bridge for FIFO acknowledgement.
  static const String tapIdKey = 'tap_id';

  final Map<String, String> data;

  /// The action the user pressed, or `null` for a display message.
  String? get actionId {
    final value = data[actionKey]?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  /// The bridge-assigned interaction id used for acknowledgement, or `null`.
  String? get tapId {
    final value = data[tapIdKey]?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  /// Whether this message reports an interaction rather than an arrival.
  bool get isInteraction => actionId != null;

  /// The canonical `event_id` of the notification identity, or `null`.
  String? get eventId {
    final envelope = _envelope;
    if (envelope == null) return null;
    final payload = envelope['payload'];
    final block = payload is Map ? payload['notification'] : null;
    final value = (block is Map ? block['event_id'] : null) ?? envelope['event_id'];
    final trimmed = value?.toString().trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  /// The canonical envelope this message represents, or `null` when
  /// [envelopeKey] is missing or malformed.
  Map<String, dynamic>? get canonicalEvent {
    final envelope = _envelope;
    if (envelope == null) return null;
    final normalized = <String, dynamic>{...envelope};
    normalized['event'] ??= data['event'] ?? 'notification.dispatch';
    return normalized;
  }

  /// The parsed notification, or `null` when this message is not one this
  /// build understands.
  NotificationPayload? get payload {
    final event = canonicalEvent;
    if (event == null) return null;
    return NotificationPayload.fromEvent(event);
  }

  /// Whether this message withdraws a notification instead of raising one.
  ///
  /// A withdrawal is answered natively (the delivered notification is removed);
  /// it must never become a banner if a platform forwards it anyway.
  bool get isWithdraw {
    final event = _envelope?['event'];
    return event is String &&
        event.trim() == NotificationPayload.withdrawEventName;
  }

  /// Whether this message is past its own expiry.
  bool isExpiredAt(DateTime now) => payload?.isExpiredAt(now) ?? true;

  Map<String, dynamic>? get _envelope {
    final raw = data[envelopeKey];
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return Map<String, dynamic>.from(decoded);
    } on FormatException {
      return null;
    }
  }

  @override
  String toString() => 'MobilePushMessage(${data.keys.join(',')})';

  @override
  List<Object?> get props => [data];
}
