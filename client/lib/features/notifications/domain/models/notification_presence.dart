import 'package:equatable/equatable.dart';

/// What the Client is currently putting in front of the user.
///
/// Presence is the only reason a notification is ever withheld from the
/// operating system: an ask the user is already looking at does not need a
/// banner, while an open window on another session is not evidence that a human
/// is watching this one.
///
/// A hidden window is never presence, even when the same session is still the
/// selected one, because tray background mode keeps the whole widget tree
/// alive.
class NotificationPresence extends Equatable {
  const NotificationPresence({
    this.windowVisible = false,
    this.deviceId,
    this.sessionId,
    this.requestId,
    this.atEnd,
    this.visibleAskRequestIds = const <String>{},
  });

  /// The window is on screen (not hidden behind tray background mode).
  final bool windowVisible;

  /// The conversation surface currently mounted, when there is one.
  final String? deviceId;
  final String? sessionId;

  /// The pending ask projected by that surface, when one is pending.
  final String? requestId;

  /// Whether the conversation timeline is at its end (or has no scroll extent).
  ///
  /// `null` means the timeline has not reported its real position yet, which
  /// is treated as "not at the end" so an unreported surface never hides an
  /// alert.
  final bool? atEnd;

  /// Ask cards currently on screen inside the visible conversation.
  final Set<String> visibleAskRequestIds;

  /// Nothing is on screen.
  static const NotificationPresence none = NotificationPresence();

  /// Whether this presence already shows the ask a notification would carry.
  ///
  /// The session must match, and the window must be visible. The request only
  /// refines that: a session on screen with no projected request yet still
  /// counts, because the in-app prompt for the arriving ask is exactly what the
  /// user is about to see, and a second banner would duplicate it. A session
  /// that is showing a *different* pending request does not count, because the
  /// ask in the notification is not the one in front of the user.
  bool showsAsk({required String sessionId, String? requestId}) {
    if (!showsConversation(sessionId)) return false;
    if (requestId == null || requestId.isEmpty) return true;
    final projected = this.requestId;
    if (projected == null || projected.isEmpty) return true;
    return projected == requestId;
  }

  /// Whether the user is looking at [sessionId] right now.
  ///
  /// Unlike [showsAsk], a result notification has no request to refine this:
  /// the visible conversation alone is enough to suppress the banner.
  bool showsConversation(String sessionId) {
    if (!windowVisible) return false;
    if (this.sessionId == null || this.sessionId != sessionId) return false;
    return atEnd == true;
  }

  NotificationPresence copyWith({
    bool? windowVisible,
    String? deviceId,
    String? sessionId,
    String? requestId,
    bool? atEnd,
    Set<String>? visibleAskRequestIds,
    bool clearSurface = false,
  }) {
    if (clearSurface) {
      return NotificationPresence(
        windowVisible: windowVisible ?? this.windowVisible,
        atEnd: null,
      );
    }
    return NotificationPresence(
      windowVisible: windowVisible ?? this.windowVisible,
      deviceId: deviceId ?? this.deviceId,
      sessionId: sessionId ?? this.sessionId,
      requestId: requestId ?? this.requestId,
      atEnd: atEnd ?? this.atEnd,
      visibleAskRequestIds:
          visibleAskRequestIds ?? this.visibleAskRequestIds,
    );
  }

  @override
  List<Object?> get props => [
        windowVisible,
        deviceId,
        sessionId,
        requestId,
        atEnd,
        visibleAskRequestIds,
      ];
}
