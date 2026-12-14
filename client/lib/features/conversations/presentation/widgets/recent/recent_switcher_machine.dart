/// Deterministic state machine behind the cross-device switcher.
///
/// It owns only the keyboard contract — reveal, cycling, commit, cancel — and
/// holds no Flutter state, so the VS Code-style semantics are testable without
/// a widget, a router, or a timer. The host drives it with real key events and
/// its own reveal timer.
///
/// Contract:
/// - The first `tabDown` highlights the neighbour and returns it for an
///   immediate jump (a quick tap switches conversations without a window).
/// - A second `tabDown` while the first is still pending reveals the window
///   with the highlight already advanced, matching the reference client.
/// - [revealIfHeld] is what the reveal timer calls after the hold delay.
/// - Releasing the modifier commits [highlighted]; when nothing is open it is a
///   no-op, so a key-up that never arrives cannot strand the overlay.
class RecentSwitcherMachine {
  /// How long the step key must stay held before the window appears.
  static const Duration revealDelay = Duration(milliseconds: 220);

  bool _open = false;
  bool _pending = false;
  int _highlighted = 0;
  int _count = 0;

  bool get isOpen => _open;
  bool get isPending => _pending;
  int get highlighted => _highlighted;

  /// Clears every transient state, e.g. when the surface loses focus.
  void reset() {
    _open = false;
    _pending = false;
  }

  /// Opens the window from a pointer affordance at [index].
  void openAt(int index, int count) {
    _count = count;
    _highlighted = count == 0 ? 0 : index.clamp(0, count - 1);
    _open = true;
    _pending = false;
  }

  /// Registers one step-key press.
  ///
  /// Returns the conversation index to open immediately for a quick tap, or
  /// null when the press only moved the highlight (already-open window or a
  /// second press while the first is pending).
  int? tabDown({required int direction, required int count, required int selectedIndex}) {
    _count = count;
    if (count < 2) return null;

    if (_open) {
      _highlighted = _wrap(_highlighted + direction, count);
      return null;
    }

    if (_pending) {
      _pending = false;
      _highlighted = _wrap(_highlighted + direction, count);
      _open = true;
      return null;
    }

    _pending = true;
    final start = selectedIndex < 0 ? (direction == 1 ? -1 : 0) : selectedIndex;
    _highlighted = _wrap(start + direction, count);
    return _highlighted;
  }

  /// Called by the reveal timer. Returns true exactly once, when the window
  /// should appear for the pending press.
  bool revealIfHeld() {
    if (_open || !_pending) return false;
    _pending = false;
    _open = true;
    return true;
  }

  /// Release of the modifier key.
  ///
  /// Returns the highlighted index when a window was open, or null when the
  /// release only cancels a pending press.
  int? releaseModifier() {
    final wasOpen = _open;
    final index = _highlighted;
    _open = false;
    _pending = false;
    return wasOpen ? index : null;
  }

  /// Explicit confirmation (Enter). Returns the highlighted index.
  int? confirm() {
    if (!_open) return null;
    final index = _highlighted;
    _open = false;
    _pending = false;
    return index;
  }

  /// Dismissal (Esc or a barrier tap) without committing.
  void cancel() {
    _open = false;
    _pending = false;
  }

  int clampIndex(int index) => _count == 0 ? 0 : index.clamp(0, _count - 1);

  static int _wrap(int index, int length) {
    if (length == 0) return 0;
    return ((index % length) + length) % length;
  }
}
