import 'package:flutter/widgets.dart';

/// Tracks a real mobile/web background interval so returning to the app can
/// report how long it lasted. Only paused, detached, and hidden count as real
/// background; desktop never signals a background resume because its local
/// connection does not die while the window is hidden and a sleeping desktop
/// reconnects on ping timeout.
class BackgroundResumeGate {
  BackgroundResumeGate({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;
  bool _wasBackgrounded = false;
  DateTime? _backgroundedAt;

  /// Returns the elapsed absence on a mobile/web return from real background,
  /// otherwise null. [isMobile] and [isWeb] are supplied by the caller from
  /// the active platform.
  Duration? onLifecycleState(
    AppLifecycleState state, {
    required bool isMobile,
    required bool isWeb,
  }) {
    if (state == AppLifecycleState.resumed) {
      if (!_wasBackgrounded) return null;
      _wasBackgrounded = false;
      final backgroundedAt = _backgroundedAt;
      _backgroundedAt = null;
      if (!isMobile && !isWeb) return null;
      return backgroundedAt == null ? Duration.zero : _now().difference(backgroundedAt);
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden) {
      if (!_wasBackgrounded) {
        _wasBackgrounded = true;
        _backgroundedAt = _now();
      }
    }
    return null;
  }
}
