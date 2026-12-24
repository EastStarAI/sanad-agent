import 'dart:collection';
import '../models/device_suspended_request.dart';

/// Per-session pending suspended requests keyed by `requestId`.
/// Preserves earlier `createdAt` on reconnect; orders UTC ascending then legacy.
/// Tracks monotonic live arrival and clear sequence numbers so an older
/// snapshot reply never drops a newer arrival or revives a newer clear.
class PendingSuspendedRequestRegistry {
  final Map<String, LinkedHashMap<String, DeviceSuspendedRequest>> _bySession = {};
  final Map<String, Map<String, int>> _arrivalSeqBySession = {};
  final Map<String, Map<String, int>> _clearSeqBySession = {};
  final Map<String, int> _clearAllSeqBySession = {};
  final Set<String> _snapshotSessions = {};
  int _seq = 0;
  int _invalidationSeq = 0;

  Iterable<String> get sessionIds => _bySession.keys;
  int get mutationSeq => _seq;

  /// Whether a complete pending-ask snapshot has been reconciled for
  /// [sessionId]. An empty list is authoritative only after such a snapshot;
  /// a session merely present in the session list is not.
  bool hasAuthoritativeSnapshot(String sessionId) => _snapshotSessions.contains(sessionId);

  /// Forgets every complete pending snapshot, so the next reconciled snapshot
  /// is the only proof of what is open now.
  ///
  /// Called on resume and disconnect: a reply to a snapshot request issued
  /// before this boundary is not authoritative and must not restore proof.
  void invalidateSnapshots() {
    _snapshotSessions.clear();
    _invalidationSeq = ++_seq;
  }

  /// Request ids recorded live in [sessionId] after [seq] that are still open.
  Set<String> idsArrivedSince(String sessionId, int seq) {
    final recorded = _arrivalSeqBySession[sessionId];
    final byId = _bySession[sessionId];
    if (recorded == null || byId == null) return const {};
    return {
      for (final entry in recorded.entries)
        if (entry.value > seq && byId.containsKey(entry.key)) entry.key,
    };
  }

  void put(
    DeviceSuspendedRequest request, {
    String? sessionIdOverride,
    bool recordArrival = true,
  }) {
    final sessionId = sessionIdOverride ?? request.sessionId;
    if (sessionId.isEmpty) return;
    final byId = _bySession.putIfAbsent(sessionId, LinkedHashMap<String, DeviceSuspendedRequest>.new);
    final existing = byId[request.requestId];
    byId[request.requestId] = request.createdAt == null && existing?.createdAt != null
        ? DeviceSuspendedRequest.fromJson({...request.toJson(), 'created_at': existing!.createdAt!.toIso8601String()})
        : request;
    if (recordArrival) {
      _arrivalSeqBySession.putIfAbsent(sessionId, () => {})[request.requestId] = ++_seq;
    }
  }

  /// Removes all requests for [sessionId] when [requestId] is null, or just one.
  /// When [recordClear] is true (live clears), records the sequence even when
  /// nothing is currently stored so an older in-flight snapshot cannot revive it.
  bool remove(String sessionId, {String? requestId, bool recordClear = true}) {
    if (recordClear) {
      final seq = ++_seq;
      if (requestId == null) {
        _clearAllSeqBySession[sessionId] = seq;
        _clearSeqBySession.remove(sessionId);
      } else if (requestId.isNotEmpty) {
        _clearSeqBySession.putIfAbsent(sessionId, () => {})[requestId] = seq;
      }
    }
    final byId = _bySession[sessionId];
    if (byId == null || byId.isEmpty) return false;
    if (requestId == null) {
      _bySession.remove(sessionId);
      _arrivalSeqBySession.remove(sessionId);
      return true;
    }
    if (byId.remove(requestId) == null) return false;
    _arrivalSeqBySession[sessionId]?.remove(requestId);
    if (byId.isEmpty) {
      _bySession.remove(sessionId);
      _arrivalSeqBySession.remove(sessionId);
    }
    return true;
  }

  /// Reconciles a snapshot read captured at [sinceSeq] against live arrivals
  /// and live clears newer than that read. [protectedIds] are cards the Client
  /// knows are still owned by a live background task: a snapshot may omit them
  /// while the task waits, so they survive the retain like a live arrival - but
  /// only for a peer without the complete payload list, which is the whole
  /// waiting set by itself. [pendingRequests] is the additive complete payload
  /// list of the read; when present it supersedes the singleton field and
  /// carries every waiting card. Returns true if state changed.
  bool reconcileSnapshot(
    String sessionId, {
    required Set<String>? completeIds,
    required DeviceSuspendedRequest? singleton,
    required bool hasSingletonField,
    List<DeviceSuspendedRequest>? pendingRequests,
    int? sinceSeq,
    Set<String> protectedIds = const {},
  }) {
    // A reply to a read issued before the last invalidation describes state
    // from before that boundary and must not move pending asks or restore proof.
    if (sinceSeq != null && sinceSeq < _invalidationSeq) return false;
    var changed = false;
    if (pendingRequests != null) {
      final listed = <String>{};
      for (final request in pendingRequests) {
        listed.add(request.requestId);
        if (sinceSeq != null &&
            _isSuppressedOrOlderThanLive(sessionId, request.requestId, sinceSeq)) {
          continue;
        }
        put(request, sessionIdOverride: sessionId, recordArrival: false);
        changed = true;
      }
      completeIds = listed;
      // The list is the complete payload set; the legacy field adds nothing.
      hasSingletonField = false;
    }
    final preserved = sinceSeq == null ? const <String>{} : idsArrivedSince(sessionId, sinceSeq);
    // A retained row can still look live when the page that settled it is
    // outside the fetched window, so with the complete payload list only that
    // list (plus newer live arrivals) decides which cards stay.
    final protected = pendingRequests == null ? protectedIds : const <String>{};
    if (completeIds != null) {
      _snapshotSessions.add(sessionId);
      if (retainIds(sessionId, <String>{...completeIds, ...preserved, ...protected})) changed = true;
    }
    if (!hasSingletonField) return changed;
    if (singleton != null) {
      if (sinceSeq == null || !_isSuppressedOrOlderThanLive(sessionId, singleton.requestId, sinceSeq)) {
        put(singleton, sessionIdOverride: sessionId, recordArrival: false);
        changed = true;
      }
    } else if (completeIds == null) {
      final kept = <String>{...preserved, ...protected};
      if (kept.isEmpty) {
        if (remove(sessionId, recordClear: false)) changed = true;
      } else {
        if (retainIds(sessionId, kept)) changed = true;
      }
    }
    return changed;
  }

  bool _isSuppressedOrOlderThanLive(String sessionId, String requestId, int sinceSeq) {
    final arriveSeq = requestId.isEmpty ? 0 : (_arrivalSeqBySession[sessionId]?[requestId] ?? 0);
    if (arriveSeq > sinceSeq) return true;
    final clearAll = _clearAllSeqBySession[sessionId] ?? 0;
    final clearOne = requestId.isEmpty ? 0 : (_clearSeqBySession[sessionId]?[requestId] ?? 0);
    final clearSeq = clearAll > clearOne ? clearAll : clearOne;
    return clearSeq > sinceSeq && clearSeq > arriveSeq;
  }

  /// Clears every stored request of [sessionId] except [requestIds], recording
  /// a live clear per dropped id so an older in-flight snapshot cannot revive
  /// it. Kept ids stay untouched; returns true when any entry was removed.
  bool retainLive(String sessionId, Set<String> requestIds) {
    var changed = false;
    for (final request in sortedFor(sessionId)) {
      if (requestIds.contains(request.requestId)) continue;
      if (remove(sessionId, requestId: request.requestId)) changed = true;
    }
    return changed;
  }

  /// Keeps only [requestIds] for [sessionId]; returns true when any entry was removed.
  bool retainIds(String sessionId, Set<String> requestIds) {
    final byId = _bySession[sessionId];
    if (byId == null || byId.isEmpty) return false;
    if (requestIds.isEmpty) {
      _bySession.remove(sessionId);
      _arrivalSeqBySession.remove(sessionId);
      return true;
    }
    final before = byId.length;
    byId.removeWhere((id, _) => !requestIds.contains(id));
    _arrivalSeqBySession[sessionId]?.removeWhere((id, _) => !requestIds.contains(id));
    if (byId.isEmpty) {
      _bySession.remove(sessionId);
      _arrivalSeqBySession.remove(sessionId);
    }
    return byId.length != before;
  }

  List<DeviceSuspendedRequest> sortedFor(String sessionId) {
    final byId = _bySession[sessionId];
    if (byId == null || byId.isEmpty) return const [];
    final items = byId.values.toList(growable: false);
    if (items.length < 2) return List.unmodifiable(items);
    final order = [for (var i = 0; i < items.length; i++) i]..sort((ai, bi) {
      final a = items[ai].createdAt, b = items[bi].createdAt;
      if (a != null && b != null) return a.compareTo(b) != 0 ? a.compareTo(b) : ai.compareTo(bi);
      return a != null ? -1 : (b != null ? 1 : ai.compareTo(bi));
    });
    return List.unmodifiable([for (final i in order) items[i]]);
  }

  Map<String, DeviceSuspendedRequest> firstBySession() => Map.unmodifiable({
    for (final sessionId in _bySession.keys)
      if (sortedFor(sessionId).firstOrNull case final first?) sessionId: first,
  });
}
