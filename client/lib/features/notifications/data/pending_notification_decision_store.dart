import 'dart:convert';

import 'package:logging/logging.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One Allow, Allow for this session, or Deny press kept until the Agent
/// confirms the ask ended.
///
/// The record is the notification's own presentation payload plus the action
/// id and the account that pressed it, so a restored decision can be answered
/// through the same ask path after the process that received it is gone.
class PendingNotificationDecision {
  const PendingNotificationDecision({
    required this.sessionId,
    required this.requestId,
    required this.actionId,
    required this.payload,
    this.deviceId = '',
    this.accountId,
  });

  final String sessionId;
  final String requestId;
  final String deviceId;
  final String actionId;
  final String? accountId;

  /// The presented notification payload, rebuilt on restore by
  /// `NotificationPayload.fromPresentationPayload`.
  final Map<String, dynamic> payload;
}

/// The durable record of decisions this device pressed but the Agent has not
/// confirmed ended.
abstract class PendingNotificationDecisionStore {
  Future<List<PendingNotificationDecision>> read();

  /// Records [decision], replacing any entry for the same session and request.
  Future<void> write(PendingNotificationDecision decision);

  /// Forgets the entry for the exact ask.
  Future<void> remove({required String sessionId, required String requestId});

  /// Forgets every entry, for sign-out and account switch.
  Future<void> clear();
}

/// The application-preferences implementation.
///
/// It uses the app-private store that already holds the account's refresh
/// token and pending token withdrawals, so it introduces no new trust
/// boundary. A corrupted entry is discarded instead of blocking the next
/// start; payloads carry only the presented notification identity and copy, and
/// nothing here is logged.
class PreferencesPendingNotificationDecisionStore
    implements PendingNotificationDecisionStore {
  PreferencesPendingNotificationDecisionStore(this._preferences);

  final SharedPreferences _preferences;

  /// The one key that holds the pending decisions.
  static const String storageKey = 'notifications_push_pending_decisions';

  /// Upper bound on remembered decisions; the oldest is dropped first.
  static const int maxRecords = 8;

  static final Logger _logger = Logger('notifications.push.decisions');

  @override
  Future<List<PendingNotificationDecision>> read() async {
    final raw = _preferences.getString(storageKey);
    if (raw == null || raw.isEmpty) return const <PendingNotificationDecision>[];
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      _logger.warning('discarded an unreadable pending decision store');
      return const <PendingNotificationDecision>[];
    }
    if (decoded is! List) return const <PendingNotificationDecision>[];
    final records = <PendingNotificationDecision>[];
    for (final entry in decoded) {
      final record = _decode(entry);
      if (record != null) records.add(record);
    }
    return records;
  }

  @override
  Future<void> write(PendingNotificationDecision decision) async {
    final existing = await read();
    final merged = <PendingNotificationDecision>[
      for (final item in existing)
        if (item.sessionId != decision.sessionId || item.requestId != decision.requestId)
          item,
      decision,
    ];
    final bounded = merged.length <= maxRecords
        ? merged
        : merged.sublist(merged.length - maxRecords);
    await _writeAll(bounded);
  }

  @override
  Future<void> remove({required String sessionId, required String requestId}) async {
    final existing = await read();
    final remaining = <PendingNotificationDecision>[
      for (final item in existing)
        if (item.sessionId != sessionId || item.requestId != requestId) item,
    ];
    if (remaining.length == existing.length) return;
    await _writeAll(remaining);
  }

  @override
  Future<void> clear() async {
    await _preferences.remove(storageKey);
  }

  Future<void> _writeAll(List<PendingNotificationDecision> records) async {
    if (records.isEmpty) {
      await _preferences.remove(storageKey);
      return;
    }
    await _preferences.setString(
      storageKey,
      jsonEncode(<Map<String, Object?>>[
        for (final record in records) _encode(record),
      ]),
    );
  }

  Map<String, Object?> _encode(PendingNotificationDecision record) => <String, Object?>{
    'session_id': record.sessionId,
    'request_id': record.requestId,
    'device_id': record.deviceId,
    'action_id': record.actionId,
    'account_id': record.accountId,
    'payload': record.payload,
  };

  PendingNotificationDecision? _decode(Object? entry) {
    if (entry is! Map) return null;
    final sessionId = _readString(entry['session_id']);
    final requestId = _readString(entry['request_id']);
    final actionId = _readString(entry['action_id']);
    final payload = entry['payload'];
    if (sessionId == null || requestId == null || actionId == null || payload is! Map) {
      return null;
    }
    return PendingNotificationDecision(
      sessionId: sessionId,
      requestId: requestId,
      deviceId: _readString(entry['device_id']) ?? '',
      actionId: actionId,
      accountId: _readString(entry['account_id']),
      payload: Map<String, dynamic>.from(payload),
    );
  }

  static String? _readString(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
