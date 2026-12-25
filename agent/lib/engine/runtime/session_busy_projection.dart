import 'dart:collection';

/// The one busy projection for a daemon session set.
///
/// Two kinds of holders acquire it. Turns own plain entries exactly like the
/// [Set] they always used, and each live background task owns one counted
/// hold. Reads report the union, but a release only ever removes the releasing
/// holder's own hold: a stopped or completed turn's [remove] cannot erase a
/// task's hold, and a task's release cannot erase a turn's.
///
/// A session stays busy until the last hold ends. A turn release drains its
/// queue explicitly already, so [onLastRelease] is called only when a task
/// release ends the last hold, so the queued FIFO is not stranded by the hold
/// that just ended.
class SessionBusyProjection extends SetBase<String> {
  SessionBusyProjection({this.onLastRelease});

  /// Called with the session id when its last hold ends.
  final void Function(String sessionId)? onLastRelease;

  final Set<String> _turnHolds = <String>{};
  final Map<String, int> _taskHolds = <String, int>{};

  /// Whether a live background task holds [sessionId].
  bool hasTaskHold(String sessionId) => (_taskHolds[sessionId] ?? 0) > 0;

  /// Acquires one hold for a background task of [sessionId].
  void holdTask(String sessionId) =>
      _taskHolds.update(sessionId, (count) => count + 1, ifAbsent: () => 1);

  /// Releases one background task hold of [sessionId].
  ///
  /// Idempotent for a session with no task hold, so an unbalanced release can
  /// never erase another holder's entry.
  void releaseTask(String sessionId) {
    final count = _taskHolds[sessionId];
    if (count == null) return;
    if (count > 1) {
      _taskHolds[sessionId] = count - 1;
      return;
    }
    _taskHolds.remove(sessionId);
    if (!_turnHolds.contains(sessionId)) onLastRelease?.call(sessionId);
  }

  /// Adds a turn hold.
  @override
  bool add(String value) => _turnHolds.add(value);

  /// Removes a turn hold only; a task hold for the same session survives.
  @override
  bool remove(Object? value) => _turnHolds.remove(value);

  /// Clears turn holds only; every task keeps its own hold until it ends.
  @override
  void clear() => _turnHolds.clear();

  @override
  bool contains(Object? element) =>
      _turnHolds.contains(element) || _taskHolds.containsKey(element);

  @override
  String? lookup(Object? element) => contains(element) ? element as String : null;

  @override
  int get length =>
      _turnHolds.length +
      _taskHolds.keys.where((sessionId) => !_turnHolds.contains(sessionId)).length;

  @override
  Iterator<String> get iterator =>
      <String>{..._turnHolds, ..._taskHolds.keys}.iterator;

  @override
  Set<String> toSet() => <String>{..._turnHolds, ..._taskHolds.keys};
}
