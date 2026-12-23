import 'dart:async';

/// Serializes connector directory reloads without losing follow-up intent.
///
/// Calls to [run] join an in-flight pass, so a burst of identical intents
/// collapses to one read. [runFollowUp] waits for the in-flight pass and then
/// runs once, so a mutation refresh is never dropped behind an older read.
class ConnectorReloadGate {
  Future<void>? _inFlight;

  /// Forgets the in-flight pass, used when the device scope changes.
  void reset() => _inFlight = null;

  Future<void> run(Future<void> Function() action) {
    final inFlight = _inFlight;
    if (inFlight != null) return inFlight;
    late final Future<void> future;
    future = action().whenComplete(() {
      if (identical(_inFlight, future)) _inFlight = null;
    });
    _inFlight = future;
    return future;
  }

  Future<void> runFollowUp(Future<void> Function() action) async {
    final inFlight = _inFlight;
    if (inFlight != null) {
      try {
        await inFlight;
      } catch (_) {
        // The follow-up still runs after a failed pass.
      }
    }
    await run(action);
  }
}
