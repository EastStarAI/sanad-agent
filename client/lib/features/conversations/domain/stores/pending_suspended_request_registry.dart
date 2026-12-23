import 'dart:collection';
import '../models/device_suspended_request.dart';

/// Per-session pending suspended requests keyed by `requestId`.
/// Preserves earlier `createdAt` on reconnect; orders UTC ascending then legacy.
class PendingSuspendedRequestRegistry {
  final Map<String, LinkedHashMap<String, DeviceSuspendedRequest>> _bySession = {};
  final Map<String, Map<String, int>> _arrivalSeqBySession = {};
  int _arrivalSeq = 0;

  Iterable<String> get sessionIds => _bySession.keys;
  int get arrivalSeq => _arrivalSeq;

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
      _arrivalSeqBySession.putIfAbsent(sessionId, () => {})[request.requestId] = ++_arrivalSeq;
    }
  }

  /// Removes all requests for [sessionId] when [requestId] is null, or just one.
  bool remove(String sessionId, {String? requestId}) {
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
