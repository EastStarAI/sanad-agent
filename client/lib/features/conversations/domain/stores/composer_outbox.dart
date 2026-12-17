import 'dart:async';

import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/optimistic_user_row.dart';
import 'package:sanad_client/features/conversations/domain/models/stop_draft_recovery.dart';

/// Lifecycle of a locally sent composer turn.
enum ComposerOutboxState { sending, sent, failed }

/// One persisted local turn awaiting daemon confirmation.
class ComposerOutboxEntry {
  const ComposerOutboxEntry({
    required this.deviceId,
    required this.sessionId,
    required this.requestId,
    required this.text,
    required this.state,
    required this.shownAt,
  });

  final String deviceId;
  final String sessionId;
  final String requestId;
  final String text;
  final ComposerOutboxState state;
  final DateTime shownAt;

  ComposerOutboxEntry copyWith({ComposerOutboxState? state}) => ComposerOutboxEntry(
    deviceId: deviceId,
    sessionId: sessionId,
    requestId: requestId,
    text: text,
    state: state ?? this.state,
    shownAt: shownAt,
  );

  Map<String, dynamic> toJson() => {
    'device_id': deviceId,
    'session_id': sessionId,
    'request_id': requestId,
    'text': text,
    'state': state.name,
    'shown_at': shownAt.toUtc().toIso8601String(),
  };

  static ComposerOutboxEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final deviceId = raw['device_id']?.toString();
    final sessionId = raw['session_id']?.toString();
    final requestId = raw['request_id']?.toString();
    final text = raw['text']?.toString();
    final shownAt = DateTime.tryParse(raw['shown_at']?.toString() ?? '');
    if (deviceId == null ||
        sessionId == null ||
        requestId == null ||
        requestId.isEmpty ||
        text == null ||
        shownAt == null) {
      return null;
    }
    final state = ComposerOutboxState.values.firstWhere(
      (value) => value.name == raw['state']?.toString(),
      orElse: () => ComposerOutboxState.sending,
    );
    return ComposerOutboxEntry(
      deviceId: deviceId,
      sessionId: sessionId,
      requestId: requestId,
      text: text,
      state: state,
      shownAt: shownAt.toUtc(),
    );
  }
}

abstract class ComposerOutboxPersistence {
  Future<List<ComposerOutboxEntry>> load();
  Future<void> save(List<ComposerOutboxEntry> entries);
}

/// Two-layer owner of local sends: a synchronous in-memory journal that paints
/// immediately and an ordered durable write that survives restart.
class ComposerOutbox {
  ComposerOutbox({required this.persistence});

  /// Entries kept across sessions so a long-running app never grows unbounded.
  static const int globalCap = 200;

  /// Entries kept per session; eviction drops the oldest first.
  static const int perSessionBound = 20;

  /// Clock skew allowed between the client's shownAt and daemon timestamps
  /// when proving absence from an exhausted history page.
  static const Duration completenessSkewMargin = Duration(minutes: 10);

  final ComposerOutboxPersistence persistence;
  final Map<String, ComposerOutboxEntry> _entries = {};
  final StreamController<ComposerOutboxEntry?> _changes = StreamController<ComposerOutboxEntry?>.broadcast();
  Future<void> _writeQueue = Future<void>.value();

  /// Invoked synchronously at send time so the draft holds a pending marker.
  void Function(String deviceId, String sessionId, String requestId)? onDraftPendingMarker;

  Stream<ComposerOutboxEntry?> get changes => _changes.stream;

  List<ComposerOutboxEntry> get entries => List.unmodifiable(_entries.values);

  static String _key(String deviceId, String sessionId, String requestId) => '$deviceId|$sessionId|$requestId';

  /// Loads the persisted journal. Tolerant: corrupt or partial data is ignored
  /// entry-by-entry, never throwing into startup.
  Future<void> hydrate() async {
    try {
      final loaded = await persistence.load();
      for (final entry in loaded) {
        _entries.putIfAbsent(_key(entry.deviceId, entry.sessionId, entry.requestId), () => entry);
      }
    } catch (_) {
      // Discovery evidence only: a broken store never blocks startup.
    }
    _notify(null);
  }

  ComposerOutboxEntry? beginLocalSend({
    required String deviceId,
    required String sessionId,
    required String requestId,
    required String text,
    DateTime? now,
  }) {
    if (requestId.isEmpty) return null;
    final entry = ComposerOutboxEntry(
      deviceId: deviceId,
      sessionId: sessionId,
      requestId: requestId,
      text: text,
      state: ComposerOutboxState.sending,
      shownAt: (now ?? DateTime.now()).toUtc(),
    );
    _entries[_key(deviceId, sessionId, requestId)] = entry;
    _enforceBounds();
    onDraftPendingMarker?.call(deviceId, sessionId, requestId);
    _notify(entry);
    return entry;
  }

  ComposerOutboxEntry? entryFor(String requestId) {
    for (final entry in _entries.values) {
      if (entry.requestId == requestId) return entry;
    }
    return null;
  }

  bool hasLocalSend({required String deviceId, required String sessionId, required String requestId}) {
    final entry = _entries[_key(deviceId, sessionId, requestId)];
    return entry != null && entry.state == ComposerOutboxState.sending;
  }

  bool hasLocalSendForSession({required String deviceId, required String sessionId}) {
    return _entries.values.any(
      (entry) =>
          entry.deviceId == deviceId &&
          entry.sessionId == sessionId &&
          entry.state == ComposerOutboxState.sending,
    );
  }

  List<ComposerOutboxEntry> entriesForSession(String deviceId, String sessionId) => _entries.values
      .where((entry) => entry.deviceId == deviceId && entry.sessionId == sessionId)
      .toList(growable: false);

  List<ComposerOutboxEntry> sendingEntriesFor(String deviceId, String sessionId) => entriesForSession(
    deviceId,
    sessionId,
  ).where((entry) => entry.state == ComposerOutboxState.sending).toList(growable: false);

  /// Journals a proven pre-accept refusal: the entry survives as `failed` only
  /// while the draft holds the text. Scoped by device and session when given;
  /// an unscoped call is kept only for whole-store tests.
  ComposerOutboxEntry? markFailed(String requestId, {String? deviceId, String? sessionId}) {
    for (final entry in _entries.entries.toList()) {
      final value = entry.value;
      if (value.requestId != requestId) continue;
      if (deviceId != null && value.deviceId != deviceId) continue;
      if (sessionId != null && value.sessionId != sessionId) continue;
      final failed = value.copyWith(state: ComposerOutboxState.failed);
      _entries[entry.key] = failed;
      _notify(failed);
      return failed;
    }
    return null;
  }

  /// Marks the turn confirmed and drops the entry. Scoped by device and
  /// session when given so a same request id in another scope is untouched.
  void retire({
    required String requestId,
    String? deviceId,
    String? sessionId,
    ComposerOutboxState finalState = ComposerOutboxState.sent,
  }) {
    final matches = _entries.entries.where((entry) {
      final value = entry.value;
      if (value.requestId != requestId) return false;
      if (deviceId != null && value.deviceId != deviceId) return false;
      if (sessionId != null && value.sessionId != sessionId) return false;
      return true;
    }).toList();
    if (matches.isEmpty) return;
    final last = matches.last.value.copyWith(state: finalState);
    for (final match in matches) {
      _entries.remove(match.key);
    }
    _notify(last);
  }

  /// Drops a failed entry once the draft again holds its text.
  void retireFailedHoldingDraft({required String deviceId, required String sessionId, required String draftText}) {
    final matches = _entries.entries.where((entry) {
      final value = entry.value;
      return value.deviceId == deviceId &&
          value.sessionId == sessionId &&
          value.state == ComposerOutboxState.failed &&
          value.text == draftText;
    }).toList();
    if (matches.isEmpty) return;
    final last = matches.last.value;
    for (final match in matches) {
      _entries.remove(match.key);
    }
    _notify(last);
  }

  /// Authoritative session deletion only: a navigation switch or transient
  /// transport blip never retires an entry.
  void retireSession(String deviceId, String sessionId) {
    final matches = _entries.entries
        .where((entry) => entry.value.deviceId == deviceId && entry.value.sessionId == sessionId)
        .toList();
    if (matches.isEmpty) return;
    for (final match in matches) {
      _entries.remove(match.key);
    }
    _notify(null);
  }

  ComposerOutboxEntry? _scopedEntry({required String requestId, String? deviceId, String? sessionId}) {
    for (final entry in _entries.values) {
      if (entry.requestId != requestId) continue;
      if (deviceId != null && entry.deviceId != deviceId) continue;
      if (sessionId != null && entry.sessionId != sessionId) continue;
      return entry;
    }
    return null;
  }

  /// Settles the outbox against one daemon-owned canonical event.
  ///
  /// Returns the request id of the local row that must be withdrawn (a
  /// same-request non-root event, a proven pre-accept refusal, or the sole
  /// sending entry of the session for an unattributed refusal), or null when
  /// the ordinary-root echo upgrades the row in place or nothing settles.
  /// Every lookup is scoped by the event's session (and device when given).
  String? settleCanonicalEvent(CanonicalEvent event, {String? deviceId}) {
    if (OptimisticUserRow.isProjected(event)) return null;
    final sessionId = event.sessionId;
    final requestId = event.requestId;
    if (requestId != null) {
      final entry = _scopedEntry(requestId: requestId, deviceId: deviceId, sessionId: sessionId);
      if (entry == null || entry.state != ComposerOutboxState.sending) return null;
      if (OptimisticUserRow.isOrdinaryRoot(event)) {
        retire(requestId: entry.requestId, deviceId: entry.deviceId, sessionId: entry.sessionId);
        return null;
      }
      if (event.kind == EventKind.userMessage) {
        retire(requestId: entry.requestId, deviceId: entry.deviceId, sessionId: entry.sessionId);
        return entry.requestId;
      }
      if (isProvenPreAcceptRefusal(event)) {
        markFailed(entry.requestId, deviceId: entry.deviceId, sessionId: entry.sessionId);
        return entry.requestId;
      }
      return null;
    }
    if (sessionId == null || !isRefusalEvent(event)) return null;
    final candidates = _entries.values
        .where(
          (entry) =>
              entry.state == ComposerOutboxState.sending &&
              entry.sessionId == sessionId &&
              (deviceId == null || entry.deviceId == deviceId),
        )
        .toList(growable: false);
    if (candidates.length != 1) return null;
    final sole = candidates.single;
    markFailed(sole.requestId, deviceId: sole.deviceId, sessionId: sole.sessionId);
    return sole.requestId;
  }

  /// A pre-accept refusal classification. A post-accept failure answer
  /// (`failure_answer: true` and/or `origin_message_id`) is never a refusal.
  /// The real pre-dispatch rejection is a `final_answer` carrying an
  /// `error_code`; a terminal `error` event is the other refusal shape.
  static bool isRefusalEvent(CanonicalEvent event) {
    if (event.metadata?['failure_answer'] == true || event.metadata?['origin_message_id'] != null) {
      return false;
    }
    final errorCode = event.metadata?['error_code']?.toString();
    if (event.kind == EventKind.finalAnswer) return errorCode != null && errorCode.isNotEmpty;
    if (event.kind != EventKind.error) return false;
    return event.status == EventStatus.error || (errorCode != null && errorCode.isNotEmpty);
  }

  /// A refusal naming this event's own request id. Unattributed refusals are
  /// handled separately through [settleCanonicalEvent]'s sole-entry rule.
  static bool isProvenPreAcceptRefusal(CanonicalEvent event) =>
      event.requestId != null && isRefusalEvent(event);

  /// An attributed `blocked` notice proves the named request never started.
  String? settleBlockedNotice(String? requestId, {String? deviceId, String? sessionId}) {
    if (requestId == null) return null;
    final entry = _scopedEntry(requestId: requestId, deviceId: deviceId, sessionId: sessionId);
    if (entry == null || entry.state != ComposerOutboxState.sending) return null;
    markFailed(entry.requestId, deviceId: entry.deviceId, sessionId: entry.sessionId);
    return entry.requestId;
  }

  /// A pending-steer record for the same request owns the daemon surface:
  /// retire the local send and withdraw its row.
  String? settlePendingSteer({required String deviceId, required String sessionId, required String requestId}) {
    final entry = _scopedEntry(requestId: requestId, deviceId: deviceId, sessionId: sessionId);
    if (entry == null || entry.state != ComposerOutboxState.sending) return null;
    retire(requestId: entry.requestId, deviceId: entry.deviceId, sessionId: entry.sessionId);
    return entry.requestId;
  }

  /// Stop recovery retires every entry it names. Returns the request ids whose
  /// local rows must be withdrawn with it.
  List<String> settleStopRecovery(StopDraftRecovery recovery, {String? deviceId}) {
    final withDrawn = <String>[];
    for (final input in recovery.inputs) {
      final entry = _scopedEntry(
        requestId: input.requestId,
        deviceId: deviceId,
        sessionId: recovery.sessionId,
      );
      if (entry == null || entry.state != ComposerOutboxState.sending) continue;
      markFailed(entry.requestId, deviceId: entry.deviceId, sessionId: entry.sessionId);
      withDrawn.add(entry.requestId);
    }
    return withDrawn;
  }

  /// Settles the outbox against one authoritative history page and returns
  /// the request ids whose local rows must be withdrawn.
  ///
  /// - A durable row naming the same request retires the entry; an ordinary
  ///   root keeps its upgraded row, while a non-root durable row withdraws it.
  /// - Only an exhausted page (`hasMore == false && hasNewer == false`) whose
  ///   oldest durable row predates `shownAt - completenessSkewMargin` proves
  ///   absence: the entry fails and the row is withdrawn. Partial, newer-only,
  ///   or non-predating pages fail closed and leave the entry `sending`.
  List<String> settleHistoryPage({
    required String deviceId,
    required String sessionId,
    required List<CanonicalEvent> events,
    required bool hasMore,
    required bool hasNewer,
  }) {
    final withdrawn = <String>[];
    final entries = _entries.values
        .where(
          (entry) =>
              entry.deviceId == deviceId &&
              entry.sessionId == sessionId &&
              entry.state == ComposerOutboxState.sending,
        )
        .toList(growable: false);
    if (entries.isEmpty) return withdrawn;
    final durable = events.where((event) => !OptimisticUserRow.isProjected(event)).toList(growable: false);
    DateTime? oldest;
    for (final event in durable) {
      if (oldest == null || event.timestamp.isBefore(oldest)) oldest = event.timestamp;
    }
    for (final entry in entries) {
      final matching = durable.where((event) => event.requestId == entry.requestId).toList(growable: false);
      if (matching.isNotEmpty) {
        final ordinaryRoot = matching.any(OptimisticUserRow.isOrdinaryRoot);
        retire(requestId: entry.requestId, deviceId: entry.deviceId, sessionId: entry.sessionId);
        if (!ordinaryRoot) withdrawn.add(entry.requestId);
        continue;
      }
      if (hasMore || hasNewer || oldest == null) continue;
      if (!oldest.isBefore(entry.shownAt.subtract(completenessSkewMargin))) continue;
      markFailed(entry.requestId, deviceId: entry.deviceId, sessionId: entry.sessionId);
      withdrawn.add(entry.requestId);
    }
    return withdrawn;
  }

  /// Completes every enqueued durable write.
  Future<void> flush() => _writeQueue;

  Future<void> _persist() {
    final snapshot = List<ComposerOutboxEntry>.of(_entries.values);
    _writeQueue = _writeQueue.then((_) => persistence.save(snapshot)).catchError((_) {});
    return _writeQueue;
  }

  void _notify(ComposerOutboxEntry? entry) {
    if (!_changes.isClosed) _changes.add(entry);
    unawaited(_persist());
  }

  void _enforceBounds() {
    final bySession = <String, List<ComposerOutboxEntry>>{};
    for (final entry in _entries.values) {
      bySession.putIfAbsent('${entry.deviceId}|${entry.sessionId}', () => []).add(entry);
    }
    for (final group in bySession.values) {
      if (group.length <= perSessionBound) continue;
      group.sort((a, b) => a.shownAt.compareTo(b.shownAt));
      for (final entry in group.take(group.length - perSessionBound)) {
        _entries.remove(_key(entry.deviceId, entry.sessionId, entry.requestId));
      }
    }
    if (_entries.length <= globalCap) return;
    final ordered = _entries.values.toList()..sort((a, b) => a.shownAt.compareTo(b.shownAt));
    for (final entry in ordered.take(ordered.length - globalCap)) {
      _entries.remove(_key(entry.deviceId, entry.sessionId, entry.requestId));
    }
  }

  void dispose() {
    unawaited(_changes.close());
  }
}
