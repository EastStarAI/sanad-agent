import 'package:sqlite3/sqlite3.dart';

/// Durable dispatch hold per provider instance.
///
/// A closed provider usage window belongs to the account behind an instance,
/// not to any one session: every session sharing that instance must wait until
/// the held UTC instant, including after the session that learned the reset is
/// stopped or its recovery notice is gone, and after a daemon restart. The
/// hold therefore lives beside the provider tables in the shared agent-state
/// database and never in a session notice.
class ProviderDispatchHoldRepository {
  final Database _db;
  final DateTime Function() _now;

  ProviderDispatchHoldRepository(this._db, {DateTime Function()? now})
    : _now = now ?? DateTime.now;

  /// Holds [providerInstanceId] until [until], never shortening a later hold.
  void holdUntil(String providerInstanceId, DateTime until) {
    final existing = activeHoldUntil(providerInstanceId);
    final target = until.toUtc();
    if (existing != null && !target.isAfter(existing)) return;
    _db.execute(
      'INSERT INTO provider_dispatch_holds (provider_instance_id, hold_until) '
      'VALUES (?, ?) '
      'ON CONFLICT(provider_instance_id) DO UPDATE SET hold_until = excluded.hold_until',
      [providerInstanceId, target.toIso8601String()],
    );
  }

  /// The active hold instant in UTC, or null when absent or expired.
  ///
  /// An expired row is pruned on read so the table never accumulates dead
  /// holds and an expired window can never come back.
  DateTime? activeHoldUntil(String providerInstanceId) {
    final rows = _db.select(
      'SELECT hold_until FROM provider_dispatch_holds '
      'WHERE provider_instance_id = ?',
      [providerInstanceId],
    );
    if (rows.isEmpty) return null;
    final raw = rows.first['hold_until'];
    final parsed = raw is String ? DateTime.tryParse(raw) : null;
    if (parsed == null) {
      _db.execute(
        'DELETE FROM provider_dispatch_holds WHERE provider_instance_id = ?',
        [providerInstanceId],
      );
      return null;
    }
    final until = parsed.toUtc();
    if (!until.isAfter(_now().toUtc())) {
      _db.execute(
        'DELETE FROM provider_dispatch_holds WHERE provider_instance_id = ?',
        [providerInstanceId],
      );
      return null;
    }
    return until;
  }

  /// Drops the hold for one instance. Reserved for an explicit operator
  /// clear; a stop or route change never clears a provider hold.
  void clear(String providerInstanceId) {
    _db.execute(
      'DELETE FROM provider_dispatch_holds WHERE provider_instance_id = ?',
      [providerInstanceId],
    );
  }
}
