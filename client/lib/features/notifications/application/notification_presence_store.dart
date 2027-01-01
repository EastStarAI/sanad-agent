import 'dart:async';

import 'package:sanad_client/features/notifications/domain/models/notification_presence.dart';

/// The app-wide answer to "what is the user looking at right now?".
///
/// Two surfaces write it: the window lifecycle reports visibility, and the
/// mounted conversation surface reports the session (and the pending ask) it is
/// presenting. Nothing else reads conversation state for notifications, so a
/// background or other-session window stays notifyable no matter what the
/// conversation cache holds.
///
/// Every change is published on [changes], because a platform hook that runs
/// outside Dart (the iOS foreground delegate) needs the session that is on
/// screen mirrored to it, not polled.
class NotificationPresenceStore {
  NotificationPresence _presence = NotificationPresence.none;

  final StreamController<NotificationPresence> _changes =
      StreamController<NotificationPresence>.broadcast();
  final StreamController<String?> _deviceUsedRequests =
      StreamController<String?>.broadcast();

  NotificationPresence get presence => _presence;

  /// Presence changes, in order.
  Stream<NotificationPresence> get changes => _changes.stream;

  /// Explicit "the user used Sanad here" requests from real navigation and
  /// message sends. The seen owner listens here so every explicit action
  /// reports last-used at once, never behind the passive interaction throttle.
  Stream<String?> get deviceUsedRequests => _deviceUsedRequests.stream;

  void requestDeviceUsed({String? deviceId}) {
    if (!_deviceUsedRequests.isClosed) _deviceUsedRequests.add(deviceId);
  }

  /// Records window visibility. Hiding the window clears presence, because a
  /// hidden window keeps the widget tree alive but shows the user nothing.
  void setWindowVisible(bool visible) {
    if (_presence.windowVisible == visible) return;
    _publish(_presence.copyWith(windowVisible: visible));
  }

  /// Records the conversation surface currently on screen.
  ///
  /// Re-reporting the same session (a route re-present, a resolved
  /// workspace arriving) keeps its tail and visible-ask state: wiping them
  /// would make a visible question vanish for a frame and report seen, then
  /// not seen. A different session starts unreported, as before.
  void reportConversationSurface({
    required String deviceId,
    String? sessionId,
    String? requestId,
  }) {
    final sameSession = sessionId != null && _presence.sessionId == sessionId;
    _publish(
      NotificationPresence(
        windowVisible: _presence.windowVisible,
        deviceId: deviceId,
        sessionId: sessionId,
        requestId: requestId,
        atEnd: sameSession ? _presence.atEnd : null,
        visibleAskRequestIds: sameSession ? _presence.visibleAskRequestIds : const <String>{},
      ),
    );
  }

  /// Records whether the visible conversation timeline is at its end.
  void reportConversationTail(bool atEnd) {
    if (_presence.sessionId == null) return;
    if (_presence.atEnd == atEnd) return;
    _publish(_presence.copyWith(atEnd: atEnd));
  }

  int _askVisibilityGeneration = 0;

  /// Advances on every visibility report, even an unchanged one, so a
  /// disposing reporter can tell a replacement's report from silence.
  int get askVisibilityGeneration => _askVisibilityGeneration;

  /// Records which ask cards are currently visible on screen.
  void reportVisibleAskCards(Set<String> requestIds) {
    _askVisibilityGeneration++;
    if (_presence.sessionId == null) return;
    final next = Set<String>.unmodifiable(requestIds);
    if (_presence.visibleAskRequestIds.length == next.length &&
        _presence.visibleAskRequestIds.containsAll(next)) {
      return;
    }
    _publish(_presence.copyWith(visibleAskRequestIds: next));
  }

  /// Records the pending ask of the session already on screen.
  void reportPendingRequest(String? requestId) {
    final sessionId = _presence.sessionId;
    if (sessionId == null) return;
    if (_presence.requestId == requestId) return;
    _publish(_presence.copyWith(requestId: requestId));
  }

  /// Clears the conversation surface, leaving window visibility intact.
  void clearConversationSurface() {
    _publish(_presence.copyWith(clearSurface: true));
  }

  /// Clears everything. Used when the app tears the surface down entirely.
  void reset() {
    _publish(NotificationPresence.none);
  }

  void _publish(NotificationPresence next) {
    if (next == _presence) return;
    _presence = next;
    if (!_changes.isClosed) _changes.add(next);
  }

  Future<void> dispose() async {
    await _deviceUsedRequests.close();
    await _changes.close();
  }
}
