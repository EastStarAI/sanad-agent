import 'dart:collection';

import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';

/// The asks this Client has seen and has not yet seen resolved.
///
/// An action arriving from a notification must fail closed when the request it
/// answers is already gone. The authoritative in-app projection is the
/// conversation store, but that projection only exists while the conversation
/// surface is mounted, and a notification action is exactly the case where it
/// may not be. This registry is the Client's own bounded record of the asks its
/// event stream delivered, refreshed by the same replayed events a reconnect
/// re-delivers, so a late action can be rejected without asking a screen that
/// is not there.
class PendingAskMatch {
  const PendingAskMatch({required this.request, required this.deviceId});

  final DeviceSuspendedRequest request;

  /// The registered device scope the ask event named.
  final String deviceId;
}

class NotificationAskRegistry {
  NotificationAskRegistry({this.maxEntries = 128});

  /// Upper bound on remembered asks; the oldest is evicted first.
  final int maxEntries;

  final LinkedHashMap<String, DeviceSuspendedRequest> _asks = LinkedHashMap();
  final LinkedHashMap<String, bool> _resolved = LinkedHashMap();
  final LinkedHashMap<String, bool> _terminalSessions = LinkedHashMap();
  final Set<void Function()> _listeners = <void Function()>{};

  /// Registers [listener] to run after any ask state change.
  void addListener(void Function() listener) => _listeners.add(listener);

  void removeListener(void Function() listener) => _listeners.remove(listener);

  void _notify() {
    for (final listener in List<void Function()>.of(_listeners)) {
      listener();
    }
  }

  /// The pending ask whose session and request id match, with its device scope.
  ///
  /// An exact device scope wins; more than one remaining match is ambiguous and
  /// yields `null` rather than answering an ask the notification did not name.
  PendingAskMatch? findPending({
    required String sessionId,
    required String requestId,
    String? deviceId,
  }) {
    final session = sessionId.trim();
    final request = requestId.trim();
    if (session.isEmpty || request.isEmpty) return null;
    final exactDevice = deviceId?.trim() ?? '';
    PendingAskMatch? exact;
    PendingAskMatch? single;
    var matches = 0;
    _asks.forEach((key, ask) {
      if (ask.requestId != request) return;
      final separator = key.indexOf('\u0000');
      final askDevice = separator < 0 ? '' : key.substring(0, separator);
      final askSession = separator < 0 ? key : key.substring(separator + 1);
      if (askSession != session) return;
      final match = PendingAskMatch(request: ask, deviceId: askDevice);
      matches++;
      single = match;
      if (exactDevice.isNotEmpty && askDevice == exactDevice) exact = match;
    });
    if (exact != null) return exact;
    return matches == 1 ? single : null;
  }

  /// Events that name a pending ask.
  static const String requestEvent = 'tool_permission_request';

  /// A cold-start history reply that also names the session's pending asks.
  static const String historyEvent = 'session_history';

  /// Events that end one ask.
  static const String resolvedEvent = 'tool_permission_resolved';

  /// Events that end every ask in a session.
  static const Set<String> terminalSessionEvents = <String>{'stopped'};

  static String _scopeKey(String deviceId, String sessionId) =>
      deviceId.isEmpty ? sessionId : '$deviceId\u0000$sessionId';

  static String _resolvedKey(String deviceId, String sessionId, String requestId) =>
      '${_scopeKey(deviceId, sessionId)}\u0000$requestId';

  void _recordBounded(LinkedHashMap<String, bool> map, String key) {
    map.remove(key);
    map[key] = true;
    while (map.length > maxEntries) {
      map.remove(map.keys.first);
    }
  }

  /// Applies one canonical envelope.
  ///
  /// Returns the session whose ask ended, when this event ended one, so the
  /// caller can withdraw the OS notification it raised.
  String? observe(Map<String, dynamic> event) {
    final payload = event['payload'];
    final payloadMap = payload is Map
        ? Map<String, dynamic>.from(payload)
        : const <String, dynamic>{};
    final eventType = _readString(event['event']) ?? _readString(payloadMap['type']);
    if (eventType == null) return null;

    final sessionId = _readString(event['session_id']) ?? _readString(payloadMap['session_id']);
    if (sessionId == null) return null;
    final deviceId = _readString(event['device_id']) ?? _readString(payloadMap['device_id']) ?? '';
    final scopeKey = _scopeKey(deviceId, sessionId);

    if (eventType == requestEvent) {
      final request = DeviceSuspendedRequest.fromJson(<String, dynamic>{
        ...payloadMap,
        'session_id': sessionId,
      });
      if (request.requestId.isEmpty) return null;
      _terminalSessions.remove(scopeKey);
      _resolved.remove(_resolvedKey(deviceId, sessionId, request.requestId));
      _asks.remove(scopeKey);
      _asks[scopeKey] = request;
      while (_asks.length > maxEntries) {
        _asks.remove(_asks.keys.first);
      }
      _notify();
      return null;
    }

    if (eventType == historyEvent) {
      _observeHistorySnapshot(payloadMap, sessionId, deviceId);
      return null;
    }

    if (eventType == resolvedEvent) {
      final requestId = _readString(event['request_id']) ??
          _readString(payloadMap['request_id']) ??
          _readString(payloadMap['id']);
      if (requestId != null && requestId.isNotEmpty) {
        _recordBounded(_resolved, _resolvedKey(deviceId, sessionId, requestId));
      }
      final current = _asks[scopeKey];
      if (current == null) {
        if (requestId != null && requestId.isNotEmpty) _notify();
        return null;
      }
      // An id-less resolved event cannot prove it matches the current ask.
      if (requestId == null || requestId != current.requestId) {
        if (requestId != null && requestId.isNotEmpty) _notify();
        return null;
      }
      _asks.remove(scopeKey);
      _notify();
      return sessionId;
    }

    if (terminalSessionEvents.contains(eventType)) {
      final keptRequestIds = _keptRequestIds(payloadMap);
      if (keptRequestIds.isNotEmpty) {
        // A Stop that keeps background-owned cards names them. The session is
        // not terminal for those asks: keep a matching pending ask and never
        // record the session as proven resolved. A non-kept ask was cancelled
        // with the turn, so only that request is marked resolved.
        final current = _asks[scopeKey];
        if (current == null) return null;
        if (keptRequestIds.contains(current.requestId)) return null;
        _asks.remove(scopeKey);
        _recordBounded(
          _resolved,
          _resolvedKey(deviceId, sessionId, current.requestId),
        );
        _notify();
        return sessionId;
      }
      _recordBounded(_terminalSessions, scopeKey);
      final removed = _asks.remove(scopeKey) == null ? null : sessionId;
      _notify();
      return removed;
    }

    return null;
  }

  /// Records the pending asks a cold-start `session_history` reply names.
  ///
  /// The live request event is not replayed when a phone launches from a
  /// notification, but the authoritative reply carries the same ask payloads in
  /// `pending_permission_requests` and the legacy `pending_permission_request`.
  /// Existing asks and proven resolutions win so an older snapshot cannot
  /// revive or replace a live clear.
  void _observeHistorySnapshot(
    Map<String, dynamic> payload,
    String sessionId,
    String deviceId,
  ) {
    final candidates = <Map<String, dynamic>>[];
    final rawRequests = payload['pending_permission_requests'];
    if (rawRequests is List) {
      for (final raw in rawRequests) {
        if (raw is Map) candidates.add(Map<String, dynamic>.from(raw));
      }
    }
    final rawSingleton = payload['pending_permission_request'];
    if (rawSingleton is Map) {
      candidates.add(Map<String, dynamic>.from(rawSingleton));
    }
    if (candidates.isEmpty) return;
    final scopeKey = _scopeKey(deviceId, sessionId);
    var changed = false;
    for (final raw in candidates) {
      final request = DeviceSuspendedRequest.fromJson(<String, dynamic>{
        ...raw,
        'session_id': sessionId,
      });
      if (request.requestId.isEmpty) continue;
      if (_terminalSessions.containsKey(scopeKey) ||
          _resolved.containsKey(_resolvedKey(deviceId, sessionId, request.requestId)) ||
          _asks.containsKey(scopeKey)) {
        continue;
      }
      _asks[scopeKey] = request;
      changed = true;
    }
    if (!changed) return;
    while (_asks.length > maxEntries) {
      _asks.remove(_asks.keys.first);
    }
    _notify();
  }

  /// The ask still pending for [sessionId], or `null`.
  DeviceSuspendedRequest? pendingFor(String sessionId, {String? deviceId}) =>
      _asks[_scopeKey(deviceId?.trim() ?? '', sessionId)];

  /// Whether [requestId] (or any ask when it is null) is still pending.
  bool isPending({required String sessionId, String? deviceId, String? requestId}) {
    final ask = pendingFor(sessionId, deviceId: deviceId);
    if (ask == null) return false;
    if (requestId == null || requestId.isEmpty) return true;
    return ask.requestId == requestId;
  }

  /// Whether authoritative replay proved this ask is no longer pending.
  ///
  /// Absence from [_asks] is never proof: only an observed
  /// `tool_permission_resolved` for the same device/session/request or a
  /// terminal session event for the same device/session returns `true`.
  bool isProvenResolved({
    required String sessionId,
    String? deviceId,
    String? requestId,
  }) {
    final scopeKey = _scopeKey(deviceId?.trim() ?? '', sessionId);
    if (_terminalSessions.containsKey(scopeKey)) return true;
    final req = requestId?.trim() ?? '';
    if (req.isEmpty) return false;
    return _resolved.containsKey(_resolvedKey(deviceId?.trim() ?? '', sessionId, req));
  }

  void clear() {
    final hadAny = _asks.isNotEmpty || _resolved.isNotEmpty || _terminalSessions.isNotEmpty;
    _asks.clear();
    _resolved.clear();
    _terminalSessions.clear();
    if (hadAny) _notify();
  }

  int get size => _asks.length;

  static String? _readString(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static Set<String> _keptRequestIds(Map<String, dynamic> payload) {
    final raw = payload['kept_request_ids'];
    if (raw is! List) return const <String>{};
    return <String>{
      for (final id in raw)
        if (_readString(id) != null) _readString(id)!,
    };
  }
}
