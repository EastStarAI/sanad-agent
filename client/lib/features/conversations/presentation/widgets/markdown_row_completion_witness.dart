import 'dart:collection';

/// Tracks live assistant Markdown rows observed while mounted in one render
/// scope so a terminal row with a distinct event identity can be qualified as
/// a real distinct-ID settle instead of a completed-history mount.
///
/// The registry keeps only bounded comparison keys in memory and never emits or
/// logs row identities. Instances are owned by the render-scope handle and are
/// dropped when the scope, cache, or probe is replaced.
class MarkdownRowCompletionWitness {
  static const int _maxLiveRows = 16;
  final LinkedHashMap<String, _LiveMarkdownRowIdentity> _liveRows =
      LinkedHashMap<String, _LiveMarkdownRowIdentity>();

  /// Notes a running assistant row that is currently mounted with probe
  /// collection enabled. Re-noting the same event keeps it newest.
  void noteLiveRow({
    required String eventId,
    String? sessionId,
    String? runId,
    String? modelStepId,
  }) {
    _liveRows.remove(eventId);
    _liveRows[eventId] = _LiveMarkdownRowIdentity(
      eventId: eventId,
      sessionId: sessionId,
      runId: runId,
      modelStepId: modelStepId,
    );
    while (_liveRows.length > _maxLiveRows) {
      _liveRows.remove(_liveRows.keys.first);
    }
  }

  /// Removes a live row once its same-ID transition settled it.
  void forgetLiveRow(String eventId) {
    _liveRows.remove(eventId);
  }

  /// Consumes a live streaming row that is superseded by a distinct-ID
  /// terminal final answer for the same model step/run/session identity.
  bool consumeDistinctIdSettle({
    required String eventId,
    required bool isTerminalFinalAnswer,
    String? sessionId,
    String? runId,
    String? modelStepId,
  }) {
    if (!isTerminalFinalAnswer) return false;
    String? matchedKey;
    for (final entry in _liveRows.entries) {
      final live = entry.value;
      if (live.eventId == eventId) continue;
      if (!live.matchesTerminal(
        sessionId: sessionId,
        runId: runId,
        modelStepId: modelStepId,
      )) {
        continue;
      }
      matchedKey = entry.key;
      break;
    }
    if (matchedKey == null) return false;
    _liveRows.remove(matchedKey);
    return true;
  }
}

class _LiveMarkdownRowIdentity {
  const _LiveMarkdownRowIdentity({
    required this.eventId,
    required this.sessionId,
    required this.runId,
    required this.modelStepId,
  });

  final String eventId;
  final String? sessionId;
  final String? runId;
  final String? modelStepId;

  bool matchesTerminal({
    required String? sessionId,
    required String? runId,
    required String? modelStepId,
  }) {
    if (this.sessionId != null &&
        sessionId != null &&
        this.sessionId != sessionId) {
      return false;
    }
    if (modelStepId != null) {
      if (this.modelStepId != modelStepId) return false;
      if (this.runId != null && runId != null && this.runId != runId) {
        return false;
      }
      return true;
    }
    if (runId != null) {
      return this.runId == runId;
    }
    return false;
  }
}
