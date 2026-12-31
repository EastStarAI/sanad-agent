import 'package:sqlite3/sqlite3.dart';

import '../../../core/provider_runtime/provider_abilities.dart';

/// Plan 746a: the additive per-ability state record.
///
/// Appended last in `AgentStateDatabase`'s ordered schema list, so no earlier
/// module moves. One row holds one user choice: an absent row means the
/// ability is enabled, so no shipped definition and no backfill is written.
/// `provider_instances.is_default` stays the only chat default, and the CHECK
/// keeps a chat default flag out of this table; the partial unique index keeps
/// at most one default per non-chat ability.
class ProviderCapabilitySchema {
  const ProviderCapabilitySchema._();

  static void apply(Database db) {
    db.execute('''
      CREATE TABLE IF NOT EXISTS provider_capability_settings (
        instance_id TEXT NOT NULL,
        ability TEXT NOT NULL,
        enabled INTEGER NOT NULL DEFAULT 1,
        default_model TEXT,
        is_default INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (instance_id, ability),
        FOREIGN KEY (instance_id) REFERENCES provider_instances (id) ON DELETE CASCADE,
        CHECK (ability <> '${ProviderAbility.chat.wireName}' OR is_default = 0)
      );
    ''');
    db.execute(
      'CREATE UNIQUE INDEX IF NOT EXISTS idx_provider_capability_single_default '
      'ON provider_capability_settings(ability) WHERE is_default = 1;',
    );
  }
}
