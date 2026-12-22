import 'dart:collection';

import '../models/device_suspended_request.dart';

/// Per-session pending suspended requests keyed by `requestId`.
///
/// Deduplicates reconnect updates in place while preserving an earlier
/// `createdAt` timestamp when a follow-up omits it. Orders by UTC `createdAt`
/// ascending, timestamped before legacy, breaking ties by insertion order.
class PendingSuspendedRequestRegistry {
  final Map<String, LinkedHashMap<String, DeviceSuspendedRequest>> _bySession = {};

  Iterable<String> get sessionIds => _bySession.keys;

  void put(DeviceSuspendedRequest request, {String? sessionIdOverride}) {
    final sessionId = sessionIdOverride ?? request.sessionId;
    if (sessionId.isEmpty) return;
    final byId = _bySession.putIfAbsent(sessionId, LinkedHashMap<String, DeviceSuspendedRequest>.new);
    final existing = byId[request.requestId];
    byId[request.requestId] = request.createdAt == null && existing?.createdAt != null
        ? DeviceSuspendedRequest.fromJson({...request.toJson(), 'created_at': existing!.createdAt!.toIso8601String()})
        : request;
  }

  /// Removes all requests for [sessionId] when [requestId] is null, or just one.
  bool remove(String sessionId, {String? requestId}) {
    final byId = _bySession[sessionId];
    if (byId == null || byId.isEmpty) return false;
    if (requestId == null) {
      _bySession.remove(sessionId);
      return true;
    }
    if (byId.remove(requestId) == null) return false;
    if (byId.isEmpty) _bySession.remove(sessionId);
    return true;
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
