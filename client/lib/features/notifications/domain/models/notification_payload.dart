import 'package:equatable/equatable.dart';

import 'notification_action.dart';
import 'notification_collapse_key.dart';
import 'notification_deep_link.dart';
import 'notification_kind.dart';
import 'notification_urgency.dart';

/// Who the Agent addressed a dispatch step to.
///
/// Read from the instruction's own `target` and never derived from local
/// state: the Agent owns the decision, and a Client only asks whether the step
/// names it.
enum NotificationTargetScope {
  clientInstance,
  account;

  /// The scope this build understands, or `null` for an unknown token.
  static NotificationTargetScope? fromWire(String? value) {
    return switch (value?.trim().toLowerCase()) {
      'client_instance' => clientInstance,
      'account' => account,
      _ => null,
    };
  }
}

/// Which step of the Agent's delivery policy produced an instruction.
enum NotificationDeliveryStep {
  origin,
  escalation,
  immediate;

  /// The step this build understands, or `null` for an unknown or absent one.
  static NotificationDeliveryStep? fromWire(String? value) {
    return switch (value?.trim().toLowerCase()) {
      'origin' => origin,
      'escalation' => escalation,
      'immediate' => immediate,
      _ => null,
    };
  }

  /// Whether the Agent sends this step once, in real time.
  ///
  /// The origin step can be redelivered when a Client reconnects, so it keeps
  /// the replay window; the escalation and the immediate fan-out are one-shot
  /// and would be lost forever if a replay suppression swallowed them.
  bool get isOneShot => this == escalation || this == immediate;
}

/// One Agent-owned notification, parsed from a canonical `device_event`.
///
/// The Agent renders the copy; the Client never invents a title from
/// conversation content it happens to hold. [title] or [body] may be empty when
/// a producer has not filled them, and the display pipeline then supplies the
/// localized copy for the kind instead of showing a blank banner.
///
/// Parsing is total and additive: an unknown field is ignored, but a payload
/// without a recognizable kind or session is rejected so that nothing is
/// displayed without an identity to deduplicate, collapse, and open.
class NotificationPayload extends Equatable {
  const NotificationPayload({
    required this.eventId,
    required this.kind,
    required this.urgency,
    required this.deepLink,
    required this.collapseKey,
    required this.notificationId,
    this.relayCollapseKey,
    this.title = '',
    this.body = '',
    this.actions = const <NotificationAction>[],
    this.deviceId,
    this.hardwareId,
    this.expiresAt,
    this.androidChannelId,
    this.iosCategory,
    this.targetScope,
    this.targetClientInstanceId,
    this.step,
  });

  /// Canonical `event_id` minted once by the Agent and preserved across the
  /// local and cloud copies. Dedupe is by this value alone.
  final String eventId;

  final NotificationKind kind;
  final NotificationUrgency urgency;
  final NotificationDeepLink deepLink;

  /// Derived from `session_id + kind`; see [NotificationCollapseKey].
  final String collapseKey;

  /// The stable OS notification id for [collapseKey].
  final int notificationId;

  /// The Agent's `collapse_key` as the relay received it (or `session:kind`),
  /// or `null` when it contains control characters a provider header rejects.
  final String? relayCollapseKey;

  /// Agent-rendered, redacted copy. Empty means "use the Client fallback".
  final String title;
  final String body;

  /// Actions the Agent offered, already localized by the Agent.
  final List<NotificationAction> actions;

  /// Envelope identity of the Agent that raised the event, when present.
  final String? deviceId;
  final String? hardwareId;

  /// A notification that outlived this instant must not be raised.
  final DateTime? expiresAt;

  /// The Android channel the Agent named, when it named one.
  ///
  /// It is a hint, not an instruction: the Client owns its channel inventory and
  /// honours this value only when it matches the channel it owns for [kind].
  final String? androidChannelId;

  /// The iOS category the Agent named, with the same hint semantics.
  final String? iosCategory;

  /// The Agent's target instruction, when it sent one this build understands.
  ///
  /// A `null` scope means the step names no device, which is what an older
  /// Agent sends, so it reaches everyone.
  final NotificationTargetScope? targetScope;

  /// The Client instance a `client_instance` step names, lower-cased.
  final String? targetClientInstanceId;

  /// The Agent's delivery step, when it sent one this build understands.
  final NotificationDeliveryStep? step;

  /// Whether this instruction is addressed to the Client instance
  /// [clientInstanceId].
  ///
  /// Only a `client_instance` step can exclude a device, and everything
  /// unreadable is kept: an older Agent sends no target, a newer one may send a
  /// scope this build does not know, and a device without an instance id
  /// cannot prove the step belongs to another. A notification is never lost to
  /// a field this build cannot read; the trade is a possible extra banner, not
  /// a silent ask.
  bool isAddressedTo(String? clientInstanceId) {
    if (targetScope != NotificationTargetScope.clientInstance) return true;
    final target = targetClientInstanceId;
    final mine = clientInstanceId?.trim().toLowerCase();
    if (target == null || mine == null || mine.isEmpty) return true;
    return target == mine;
  }

  /// The event names this Client treats as a notification dispatch.
  static const Set<String> eventNames = <String>{
    'notification.dispatch',
  };

  /// The canonical event name withdrawing a previously dispatched ask.
  static const String withdrawEventName = 'notification.withdraw';

  String get sessionId => deepLink.sessionId;
  String? get requestId => deepLink.requestId;

  bool isExpiredAt(DateTime now) {
    final expiry = expiresAt;
    return expiry != null && !expiry.isAfter(now);
  }

  /// Parses a canonical envelope, or `null` when the event is not a
  /// notification this Client can act on.
  static NotificationPayload? fromEvent(Map<String, dynamic> event) {
    final eventName = _readString(event['event']);
    if (!eventNames.contains(eventName)) return null;

    final payload = event['payload'];
    final payloadMap = payload is Map
        ? Map<String, dynamic>.from(payload)
        : const <String, dynamic>{};
    final block = _notificationBlock(payloadMap);

    final kind = NotificationKind.fromWire(
      block['kind'] ?? block['notification_kind'] ?? payloadMap['kind'],
    );
    if (kind == null) return null;

    final deepLinkMap = block['deep_link'];
    final deepLink = deepLinkMap is Map
        ? Map<String, dynamic>.from(deepLinkMap)
        : const <String, dynamic>{};
    final sessionId = _firstNonEmpty(<Object?>[
      deepLink['session_id'],
      block['session_id'],
      event['session_id'],
      payloadMap['session_id'],
    ]);
    if (sessionId == null) return null;

    final requestId = _firstNonEmpty(<Object?>[
      deepLink['request_id'],
      block['request_id'],
      event['request_id'],
      payloadMap['request_id'],
    ]);

    final agentCollapseKey = _readString(block['collapse_key']);
    final collapseKey = NotificationCollapseKey.agreesWith(
      candidate: agentCollapseKey,
      sessionId: sessionId,
      kind: kind,
    )
        ? agentCollapseKey!
        : NotificationCollapseKey.forAsk(sessionId: sessionId, kind: kind);
    final target = _target(block);

    return NotificationPayload(
      // The notification block carries the ask's canonical identity across
      // origin, escalation, socket, and push; the envelope id changes per step.
      eventId: _firstNonEmpty(<Object?>[block['event_id'], event['event_id']]) ?? '',
      kind: kind,
      urgency: NotificationUrgency.fromWire(block['urgency']),
      deepLink: NotificationDeepLink(sessionId: sessionId, requestId: requestId),
      collapseKey: collapseKey,
      notificationId: NotificationCollapseKey.notificationId(collapseKey),
      relayCollapseKey: _relayCollapseKey(agentCollapseKey, sessionId: sessionId, kind: kind),
      title: _readString(block['title']) ?? '',
      body: _readString(block['body']) ?? '',
      actions: _parseActions(block['actions'], kind: kind),
      deviceId: _firstNonEmpty(<Object?>[event['device_id'], block['device_id']]),
      hardwareId: _firstNonEmpty(<Object?>[event['hardware_id'], block['hardware_id']]),
      expiresAt: _parseTimestamp(block['expires_at']),
      androidChannelId: _readString(_platformHints(block)['android_channel_id']),
      iosCategory: _readString(_platformHints(block)['ios_category']),
      targetScope: target.scope,
      targetClientInstanceId: target.clientInstanceId,
      step: NotificationDeliveryStep.fromWire(_readString(block['step'])),
    );
  }

  /// Reads the Agent's target instruction.
  ///
  /// An absent or malformed one is kept as "no target", so the instruction
  /// still reaches this device instead of being dropped by a parse failure.
  static ({NotificationTargetScope? scope, String? clientInstanceId}) _target(
    Map<String, dynamic> block,
  ) {
    final raw = block['target'];
    if (raw is! Map) return (scope: null, clientInstanceId: null);
    return (
      scope: NotificationTargetScope.fromWire(_readString(raw['scope'])),
      clientInstanceId: _readString(raw['client_instance_id'])?.toLowerCase(),
    );
  }

  /// The identifier the relay's copy of this notification receives.
  static String? _relayCollapseKey(
    String? agentCollapseKey, {
    required String sessionId,
    required NotificationKind kind,
  }) {
    final raw = agentCollapseKey?.trim() ?? '';
    if (raw.isEmpty) return '$sessionId:${kind.wire}';
    if (raw.codeUnits.any((unit) => unit < 0x20 || unit == 0x7F)) return null;
    return raw;
  }

  /// Platform hints are optional and advisory; an absent or malformed block
  /// yields an empty map so parsing stays total.
  static Map<String, dynamic> _platformHints(Map<String, dynamic> block) {
    final hints = block['platform_hints'];
    if (hints is! Map) return const <String, dynamic>{};
    return Map<String, dynamic>.from(hints);
  }

  /// Supports both a flat payload and an explicit `notification` block, so a
  /// producer can attach the notification to an existing event without
  /// changing every sibling field.
  static Map<String, dynamic> _notificationBlock(Map<String, dynamic> payload) {
    final nested = payload['notification'];
    if (nested is Map) return Map<String, dynamic>.from(nested);
    return payload;
  }

  static List<NotificationAction> _parseActions(Object? raw, {required NotificationKind kind}) {
    final parsed = <NotificationAction>[];
    if (raw is Iterable) {
      for (final entry in raw) {
        if (entry is String) {
          final intent = NotificationAction.intentForWireId(entry);
          if (intent == null) continue;
          parsed.add(NotificationAction(id: entry.trim(), intent: intent));
          continue;
        }
        if (entry is Map) {
          final id = _readString(entry['id']);
          final intent = NotificationAction.intentForWireId(id);
          if (id == null || intent == null) continue;
          parsed.add(
            NotificationAction(id: id, intent: intent, label: _readString(entry['label'])),
          );
        }
      }
    }
    if (parsed.isNotEmpty) return List<NotificationAction>.unmodifiable(parsed);
    if (kind.supportsApprovalActions) {
      return NotificationAction.approvalActions;
    }
    return const <NotificationAction>[];
  }

  static String? _readString(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static String? _firstNonEmpty(Iterable<Object?> values) {
    for (final value in values) {
      final read = _readString(value);
      if (read != null) return read;
    }
    return null;
  }

  /// Accepts an ISO-8601 string or an epoch timestamp in seconds or
  /// milliseconds. A value this build cannot read yields `null` rather than an
  /// expiry in the past, because dropping a live ask is worse than showing it.
  static DateTime? _parseTimestamp(Object? value) {
    if (value is int) {
      final millis = value > 100000000000 ? value : value * 1000;
      return DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true);
    }
    if (value is String) {
      return DateTime.tryParse(value.trim())?.toUtc();
    }
    return null;
  }

  /// The opaque string stored in a presented notification and echoed back when
  /// the user interacts with it.
  ///
  /// It carries only what opening the surface needs: identity, the copy the
  /// platform already shows, and the expiry that makes a late interaction fail
  /// closed. No transcript, command text, or credential is ever included.
  Map<String, dynamic> toPresentationPayload() => <String, dynamic>{
        'v': 1,
        'event_id': eventId,
        'kind': kind.wire,
        'urgency': urgency.wire,
        'session_id': sessionId,
        if (requestId != null) 'request_id': requestId,
        'collapse_key': collapseKey,
        'title': title,
        'body': body,
        if (deviceId != null) 'device_id': deviceId,
        if (hardwareId != null) 'hardware_id': hardwareId,
        if (expiresAt != null) 'expires_at': expiresAt!.toUtc().toIso8601String(),
        if (androidChannelId != null || iosCategory != null)
          'platform_hints': <String, dynamic>{
            if (androidChannelId != null) 'android_channel_id': androidChannelId,
            if (iosCategory != null) 'ios_category': iosCategory,
          },
        'actions': <Map<String, dynamic>>[
          for (final action in actions)
            <String, dynamic>{
              'id': action.id,
              if (action.label != null) 'label': action.label,
            },
        ],
      };

  /// Rebuilds the payload a presented notification returns.
  ///
  /// Anything unreadable yields `null` so an interaction with a stale or
  /// corrupted payload is dropped instead of guessing a session or a decision.
  static NotificationPayload? fromPresentationPayload(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final kind = NotificationKind.fromWire(map['kind']);
    final sessionId = _readString(map['session_id']);
    if (kind == null || sessionId == null) return null;
    final requestId = _readString(map['request_id']);
    final collapseKey = _readString(map['collapse_key']) ??
        NotificationCollapseKey.forAsk(sessionId: sessionId, kind: kind);
    return NotificationPayload(
      eventId: _readString(map['event_id']) ?? '',
      kind: kind,
      urgency: NotificationUrgency.fromWire(map['urgency']),
      deepLink: NotificationDeepLink(sessionId: sessionId, requestId: requestId),
      collapseKey: collapseKey,
      notificationId: NotificationCollapseKey.notificationId(collapseKey),
      title: _readString(map['title']) ?? '',
      body: _readString(map['body']) ?? '',
      actions: _parseActions(map['actions'], kind: kind),
      deviceId: _readString(map['device_id']),
      hardwareId: _readString(map['hardware_id']),
      expiresAt: _parseTimestamp(map['expires_at']),
      androidChannelId: _readString(_platformHints(map)['android_channel_id']),
      iosCategory: _readString(_platformHints(map)['ios_category']),
    );
  }

  @override
  List<Object?> get props => [
        eventId,
        kind,
        urgency,
        deepLink,
        collapseKey,
        notificationId,
        relayCollapseKey,
        title,
        body,
        actions,
        deviceId,
        hardwareId,
        expiresAt,
        androidChannelId,
        iosCategory,
        targetScope,
        targetClientInstanceId,
        step,
      ];
}
