import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:sanad_client/features/notifications/application/notification_policy_constants.dart';
import 'package:sanad_client/features/notifications/application/notification_presence_store.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_kind.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_payload.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_presence.dart';

/// One notification item the user may be looking at.
class NotificationSeenItem extends Equatable {
  const NotificationSeenItem({
    required this.sessionId,
    required this.kind,
    this.requestId,
    this.eventId,
  });

  factory NotificationSeenItem.fromPayload(NotificationPayload payload) => NotificationSeenItem(
    sessionId: payload.sessionId,
    kind: payload.kind,
    requestId: payload.requestId,
    eventId: payload.eventId,
  );

  final String sessionId;
  final NotificationKind kind;
  final String? requestId;
  final String? eventId;

  String get identity => '$sessionId\u0000${kind.wire}\u0000${requestId ?? ''}\u0000${eventId ?? ''}';

  @override
  List<Object?> get props => [sessionId, kind, requestId, eventId];
}

/// The one Client owner of "is the user seeing this item right now?".
///
/// It reports only transitional answers: an item becoming seen, and a seen ask
/// ceasing to be seen (the user left its card or conversation, or desktop
/// presence expired). No pointer, scroll, key, or timing payload ever leaves
/// this class; the Agent only receives the item report or a last-used change.
class NotificationSeenOwner {
  NotificationSeenOwner({
    required NotificationPresenceStore presence,
    bool isPhone = false,
    DateTime Function()? clock,
    void Function(NotificationSeenItem item, bool seen)? onSeenChanged,
    void Function(String? deviceId)? onDeviceUsed,
  }) : _presence = presence,
       _isPhone = isPhone,
       _clock = clock ?? DateTime.now,
       _onSeenChanged = onSeenChanged,
       _onDeviceUsed = onDeviceUsed {
    _presenceSubscription = presence.changes.listen((_) => refresh());
    _deviceUsedSubscription = presence.deviceUsedRequests.listen(
      (deviceId) => recordDeviceUsed(deviceId: deviceId),
    );
  }

  final NotificationPresenceStore _presence;
  final bool _isPhone;
  final DateTime Function() _clock;
  final void Function(NotificationSeenItem item, bool seen)? _onSeenChanged;
  final void Function(String? deviceId)? _onDeviceUsed;

  StreamSubscription<NotificationPresence>? _presenceSubscription;
  StreamSubscription<void>? _deviceUsedSubscription;
  final List<void Function(NotificationSeenItem item, bool seen)> _seenListeners = [];
  final Map<String, NotificationSeenItem> _items = {};
  final Map<String, bool> _reportedSeen = {};
  DateTime? _lastInteractionAt;
  DateTime? _lastDeviceUsedAt;
  Timer? _presenceTimer;
  bool _disposed = false;

  /// Adds a listener notified after the primary seen callback on every
  /// transition. The mobile tray reconciler uses this so a delivered result
  /// that becomes seen later (scrolled to the end) still leaves the tray.
  void addSeenChangedListener(void Function(NotificationSeenItem item, bool seen) listener) {
    _seenListeners.add(listener);
  }

  void removeSeenChangedListener(void Function(NotificationSeenItem item, bool seen) listener) {
    _seenListeners.remove(listener);
  }

  /// The tracked item the strongest shared identity names, if any.
  ///
  /// A live copy carries the event id; an Android tray row only the request
  /// id. Either one alone, with session and kind, proves the same item.
  NotificationSeenItem? matchingItem({
    required String sessionId,
    required NotificationKind kind,
    String? requestId,
    String? eventId,
  }) {
    for (final item in _items.values) {
      if (item.sessionId != sessionId || item.kind != kind) continue;
      final sameRequest = requestId != null && requestId.isNotEmpty && item.requestId == requestId;
      final sameEvent = eventId != null && eventId.isNotEmpty && item.eventId == eventId;
      if (sameRequest || sameEvent) return item;
    }
    return null;
  }

  /// Registers one delivered notification item. Escalations of the same item
  /// keep one entry; a new identity gets its own.
  void registerItem(NotificationPayload payload) {
    if (_disposed) return;
    final item = NotificationSeenItem.fromPayload(payload);
    if (matchingItem(
          sessionId: item.sessionId,
          kind: item.kind,
          requestId: item.requestId,
          eventId: item.eventId,
        ) !=
        null) {
      _evaluate();
      return;
    }
    _items[item.identity] = item;
    _reportedSeen.putIfAbsent(item.identity, () => false);
    _evaluate();
  }

  /// Tracks one finished-work tray entry without evaluating yet.
  ///
  /// The caller wires its tray removal first, then calls [refresh], so an
  /// already-visible end reports seen exactly once with the tray entry
  /// already addressable. An item a live event already registered is reused
  /// instead of becoming a second sighting.
  NotificationSeenItem trackDeliveredItem({
    required String sessionId,
    required NotificationKind kind,
    String? requestId,
    String? eventId,
  }) {
    final existing = matchingItem(
      sessionId: sessionId,
      kind: kind,
      requestId: requestId,
      eventId: eventId,
    );
    if (existing != null) return existing;
    final item = NotificationSeenItem(
      sessionId: sessionId,
      kind: kind,
      requestId: requestId,
      eventId: eventId,
    );
    _items[item.identity] = item;
    _reportedSeen.putIfAbsent(item.identity, () => false);
    return item;
  }

  /// Registers an ask a silent visibility query confirmed on screen.
  ///
  /// The visibility answer already reported the seen state, so this keeps the
  /// item tracked for a later leaving report without repeating that transition.
  void registerQueryItem({
    required String sessionId,
    required NotificationKind kind,
    String? requestId,
    String? eventId,
  }) {
    if (_disposed) return;
    final existing = matchingItem(
      sessionId: sessionId,
      kind: kind,
      requestId: requestId,
      eventId: eventId,
    );
    if (existing != null) {
      _reportedSeen[existing.identity] = true;
      _evaluate();
      return;
    }
    final item = NotificationSeenItem(
      sessionId: sessionId,
      kind: kind,
      requestId: requestId,
      eventId: eventId,
    );
    _items[item.identity] = item;
    _reportedSeen[item.identity] = true;
    _evaluate();
  }

  /// Clears the reported mark after a stale seen report was dropped so that
  /// returning to the item reports again.
  void markUnreported(NotificationSeenItem item) {
    if (_disposed || !_items.containsKey(item.identity)) return;
    _reportedSeen[item.identity] = false;
    _evaluate();
  }

  /// Removes an item that ended (answered, cancelled, expired, withdrawn).
  void removeItem({
    required String sessionId,
    String? requestId,
    String? eventId,
    String? kind,
  }) {
    final normalizedKind = NotificationKind.fromWire(kind);
    final matches = _items.values
        .where(
          (item) =>
              item.sessionId == sessionId &&
              (requestId == null || requestId.isEmpty || item.requestId == requestId) &&
              (eventId == null || eventId.isEmpty || item.eventId == eventId) &&
              (normalizedKind == null || item.kind == normalizedKind),
        )
        .toList(growable: false);
    for (final item in matches) {
      _items.remove(item.identity);
      _reportedSeen.remove(item.identity);
    }
  }

  /// Removes matching asks only; a terminal session event never ends replies.
  void removeAskItem({
    required String sessionId,
    String? requestId,
    String? eventId,
    String? kind,
  }) {
    final normalizedKind = NotificationKind.fromWire(kind);
    final matches = _items.values
        .where(
          (item) =>
              item.kind.isAsk &&
              item.sessionId == sessionId &&
              (requestId == null || requestId.isEmpty || item.requestId == requestId) &&
              (eventId == null || eventId.isEmpty || item.eventId == eventId) &&
              (normalizedKind == null || item.kind == normalizedKind),
        )
        .toList(growable: false);
    for (final item in matches) {
      _items.remove(item.identity);
      _reportedSeen.remove(item.identity);
    }
  }

  /// Clears all local state on logout or account switch.
  void clear() {
    _items.clear();
    _reportedSeen.clear();
    _lastInteractionAt = null;
    _lastDeviceUsedAt = null;
    _presenceTimer?.cancel();
    _presenceTimer = null;
  }

  /// The current policy answer for one payload.
  bool sees(NotificationPayload payload) => _seesItem(NotificationSeenItem.fromPayload(payload), _clock());

  /// Whether the user can see one item right now, without registering it or
  /// reporting a transition. Silent Agent visibility questions use this.
  bool seesItem({
    required String sessionId,
    required NotificationKind kind,
    String? requestId,
    String? eventId,
  }) => _seesItem(
    NotificationSeenItem(
      sessionId: sessionId,
      kind: kind,
      requestId: requestId,
      eventId: eventId,
    ),
    _clock(),
  );

  /// Re-evaluates every active item against the current presence and clock.
  void refresh() {
    if (_disposed) return;
    _evaluate();
  }

  /// Explicit use: opening a conversation, sending a message, or returning via
  /// a notification. Always refreshes last-used and present state.
  void recordDeviceUsed({String? deviceId}) {
    if (_disposed) return;
    final now = _clock();
    _lastDeviceUsedAt = now;
    _lastInteractionAt = now;
    _onDeviceUsed?.call(deviceId);
    _schedulePresenceExpiry(now);
    _evaluate();
  }

  /// Another device may now be the last used one, so the next local
  /// interaction must report this device again even inside the throttle
  /// window. Only coarse "another device was used" knowledge arrives here;
  /// no remote activity detail is kept.
  void noteOtherDeviceUsed() {
    if (_disposed) return;
    _lastDeviceUsedAt = null;
  }

  /// A local pointer or key action. It refreshes presence locally without
  /// sending activity; last-used is reported only after being away or after
  /// another device may have become the last used one.
  void recordInteraction() {
    if (_disposed) return;
    final now = _clock();
    final lastUsed = _lastDeviceUsedAt;
    if (lastUsed == null || now.difference(lastUsed) >= NotificationPolicyConstants.presenceProof) {
      _lastDeviceUsedAt = now;
      _onDeviceUsed?.call(null);
    }
    if (!_isPhone) {
      _lastInteractionAt = now;
      _schedulePresenceExpiry(now);
    }
    _evaluate();
  }

  void _schedulePresenceExpiry(DateTime now) {
    _presenceTimer?.cancel();
    if (_isPhone) {
      _presenceTimer = null;
      return;
    }
    final elapsed = now.difference(_lastInteractionAt ?? now);
    final remaining = NotificationPolicyConstants.presenceProof - elapsed;
    _presenceTimer = Timer(
      remaining.isNegative ? Duration.zero : remaining,
      () {
        _presenceTimer = null;
        _evaluate();
      },
    );
  }

  bool _isPresent(DateTime now) {
    if (_isPhone) return true;
    final last = _lastInteractionAt;
    if (last == null) return false;
    return now.difference(last) < NotificationPolicyConstants.presenceProof;
  }

  bool _seesItem(NotificationSeenItem item, DateTime now) {
    final presence = _presence.presence;
    if (!presence.windowVisible) return false;
    if (presence.sessionId == null || presence.sessionId != item.sessionId) return false;
    if (!_isPresent(now)) return false;
    if (item.kind.isAsk) {
      final requestId = item.requestId;
      if (requestId == null || requestId.isEmpty) return false;
      return presence.visibleAskRequestIds.contains(requestId);
    }
    return presence.atEnd == true;
  }

  void _evaluate() {
    if (_disposed) return;
    final now = _clock();
    for (final item in _items.values.toList(growable: false)) {
      final seen = _seesItem(item, now);
      final reported = _reportedSeen[item.identity] ?? false;
      if (seen == reported) continue;
      if (seen) {
        _reportedSeen[item.identity] = true;
        _onSeenChanged?.call(item, true);
        for (final listener in List.of(_seenListeners)) {
          listener(item, true);
        }
      } else if (reported && !item.kind.isResult) {
        // A reply ends at seen and never reports no-longer-seen; the Agent's
        // withdrawal removes it. Keeping it until then lets an unsent seen
        // report check whether it is still true when the socket is ready.
        _reportedSeen[item.identity] = false;
        _onSeenChanged?.call(item, false);
        for (final listener in List.of(_seenListeners)) {
          listener(item, false);
        }
      }
    }
  }

  void dispose() {
    _disposed = true;
    _presenceTimer?.cancel();
    _presenceTimer = null;
    unawaited(_presenceSubscription?.cancel());
    _presenceSubscription = null;
    unawaited(_deviceUsedSubscription?.cancel());
    _deviceUsedSubscription = null;
    _items.clear();
    _reportedSeen.clear();
    _seenListeners.clear();
  }
}
