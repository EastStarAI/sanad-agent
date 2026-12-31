import 'package:sqlite3/sqlite3.dart';

import '../../evolution/db/sqlite_transaction.dart';
import 'provider_abilities.dart';

/// One persisted per-ability choice for an instance (Plan 746a).
class ProviderCapabilitySetting {
  final String instanceId;
  final ProviderAbility ability;
  final bool enabled;
  final String? defaultModel;
  final bool isDefault;

  const ProviderCapabilitySetting({
    required this.instanceId,
    required this.ability,
    required this.enabled,
    this.defaultModel,
    this.isDefault = false,
  });
}

/// The single owner of `provider_capability_settings`.
///
/// Only user choices are stored: an absent row means enabled, so a re-enable
/// deletes the row instead of writing an enabled row. A row naming an ability
/// this build does not know is ignored on read and never rewritten.
class ProviderCapabilitySettingsRepository {
  final Database _db;

  ProviderCapabilitySettingsRepository(this._db);

  Map<ProviderAbility, ProviderCapabilitySetting> readFor(String instanceId) {
    final rows = _db.select(
      'SELECT instance_id, ability, enabled, default_model, is_default '
      'FROM provider_capability_settings WHERE instance_id = ?',
      [instanceId],
    );
    return _decodeRows(rows);
  }

  /// Every instance's stored choices keyed by instance id.
  Map<String, Map<ProviderAbility, ProviderCapabilitySetting>> readAll() {
    final rows = _db.select(
      'SELECT instance_id, ability, enabled, default_model, is_default '
      'FROM provider_capability_settings',
    );
    final byInstance = <String, Map<ProviderAbility, ProviderCapabilitySetting>>{};
    for (final row in rows) {
      final ability = ProviderAbility.tryParse(row['ability'] as String);
      if (ability == null) continue;
      final instanceId = row['instance_id'] as String;
      (byInstance[instanceId] ??= {})[ability] = _decode(row, ability);
    }
    return byInstance;
  }

  void upsert({
    required String instanceId,
    required ProviderAbility ability,
    required bool enabled,
    String? defaultModel,
    bool isDefault = false,
  }) {
    final stmt = _db.prepare('''
      INSERT INTO provider_capability_settings (
        instance_id, ability, enabled, default_model, is_default
      ) VALUES (?, ?, ?, ?, ?)
      ON CONFLICT(instance_id, ability) DO UPDATE SET
        enabled = excluded.enabled,
        default_model = excluded.default_model,
        is_default = excluded.is_default
    ''');
    try {
      stmt.execute([
        instanceId,
        ability.wireName,
        enabled ? 1 : 0,
        defaultModel,
        isDefault ? 1 : 0,
      ]);
    } finally {
      stmt.dispose();
    }
  }

  void delete(String instanceId, ProviderAbility ability) {
    _db.execute(
      'DELETE FROM provider_capability_settings '
      'WHERE instance_id = ? AND ability = ?',
      [instanceId, ability.wireName],
    );
  }

  /// Makes [model] the one default of the non-chat [ability] on [instanceId].
  void setAbilityDefault({
    required String instanceId,
    required ProviderAbility ability,
    required String model,
  }) {
    SqliteTransaction.runVoid(_db, () {
      _db.execute(
        'UPDATE provider_capability_settings SET is_default = 0 '
        'WHERE ability = ? AND is_default = 1',
        [ability.wireName],
      );
      upsert(
        instanceId: instanceId,
        ability: ability,
        enabled: true,
        defaultModel: model,
        isDefault: true,
      );
    });
  }

  Map<ProviderAbility, ProviderCapabilitySetting> _decodeRows(
    ResultSet rows,
  ) {
    final decoded = <ProviderAbility, ProviderCapabilitySetting>{};
    for (final row in rows) {
      final ability = ProviderAbility.tryParse(row['ability'] as String);
      if (ability == null) continue;
      decoded[ability] = _decode(row, ability);
    }
    return decoded;
  }

  ProviderCapabilitySetting _decode(
    Row row,
    ProviderAbility ability,
  ) => ProviderCapabilitySetting(
    instanceId: row['instance_id'] as String,
    ability: ability,
    enabled: (row['enabled'] as int) != 0,
    defaultModel: row['default_model'] as String?,
    isDefault: (row['is_default'] as int) != 0,
  );
}
