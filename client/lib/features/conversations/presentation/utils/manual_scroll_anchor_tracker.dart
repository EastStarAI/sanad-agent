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

  void clearOnProgrammaticStart() {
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

  ManualScrollAnchorToken? consumeEnd({
    required String? sessionId,
    required int generation,
  }) {
    final token = _active;
    _active = null;
    if (token == null ||
        token.sessionId != sessionId ||
        token.generation != generation) {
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
