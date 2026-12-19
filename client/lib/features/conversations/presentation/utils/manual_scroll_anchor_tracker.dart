import 'package:flutter/foundation.dart';

typedef ManualScrollAnchorToken = ({int id, String? sessionId, int generation});

/// Tracks the active user-driven scroll gesture whose settled viewport anchor
/// may be persisted once the gesture ends.
class ManualScrollAnchorTracker {
  int _nextId = 0;
  ManualScrollAnchorToken? _active;

  void clear() {
    _active = null;
  }

  ManualScrollAnchorToken beginUserScroll({
    required String? sessionId,
    required int generation,
  }) {
    final token = (id: ++_nextId, sessionId: sessionId, generation: generation);
    _active = token;
    return token;
  }

  /// Consumes the active manual gesture at its end.
  ///
  /// Content growth can advance the timeline scroll generation while the user
  /// is still holding or returning; that must not lose the manual-return
  /// decision. The token keeps its originating generation so anchor
  /// persistence still rejects a stale generation, while session changes
  /// reject the gesture before this point. Desktop pointer scrolls (mouse
  /// wheel and trackpad pan-zoom) also emit UserScrollNotification, so their
  /// scroll ends reach this consume path even when ScrollStartNotification has
  /// no dragDetails.
  ManualScrollAnchorToken? consumeEnd({required String? sessionId}) {
    final token = _active;
    _active = null;
    if (token == null || token.sessionId != sessionId) {
      return null;
    }
    return token;
  }

  bool canPersist({
    required bool mounted,
    required ManualScrollAnchorToken token,
    required String? presentedSessionId,
    required int presentedGeneration,
    required ValueChanged<String>? presentedCallback,
    required ValueChanged<String>? currentCallback,
  }) {
    return mounted &&
        _active == null &&
        presentedSessionId == token.sessionId &&
        presentedGeneration == token.generation &&
        presentedCallback == currentCallback;
  }
}
