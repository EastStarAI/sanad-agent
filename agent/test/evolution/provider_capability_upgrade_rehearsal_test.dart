// Plan 746a G4: the two-way rehearsal on a real on-disk state database.
//
// Builds a pre-746a database (today's schema minus the one additive table),
// fills it with a real OpenCode Go connection and other durable state, opens
// it through the real migration path, then opens it the way an old Agent does
// (a raw connection that knows nothing about the new table) and upgrades again.

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/provider_runtime/provider_abilities.dart';
import 'package:sanad_agent/core/provider_runtime/provider_ability_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_capability_settings_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/secure_file_secret_store.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Directory root;
  late String dbPath;

  setUp(() {
    root = Directory.systemTemp.createTempSync('provider-capability-rehearsal-');
    setSanadHomeOverride(root.path);
    setSanadStateHomeOverride('${root.path}/state');
    dbPath = p.join(root.path, 'state.db');
  });

  tearDown(() {
    setSanadHomeOverride(null);
    setSanadStateHomeOverride(null);
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  test('upgrade keeps the Go UUID, key, cache, default, pinned session and settings', () async {
    // Other durable settings outside the database: dictation toggle and the
    // web-search provider the owner chose.
    final dictationPrefs = File(
      p.join(root.path, 'models', 'stt', 'runtime-preferences.json'),
    )..createSync(recursive: true);
    dictationPrefs.writeAsStringSync(jsonEncode({'enabled': true}));
    final envFile = File(p.join(root.path, '.env'))
      ..writeAsStringSync('WEB_SEARCH_PROVIDER=serper\n');

    // 1. The pre-746a database: the real schema with the additive table gone.
    final old = AgentStateDatabase.externalFile(dbPath);
    old.db.execute('DROP INDEX IF EXISTS idx_provider_capability_single_default');
    old.db.execute('DROP TABLE provider_capability_settings');
    final repo = ProviderInstanceRepository.fromDatabase(old.db);
    final store = SecureFileSecretStore(
      storePath: p.join(root.path, 'providers.json'),
    );
    final credentials = ProviderCredentialService(repo, store);
    final instances = ProviderInstanceService(repo);

    final created = instances.create(
      templateId: 'opencode-go',
      displayName: 'OpenCode Go',
      authMethod: ProviderAuthMethod.apiKey,
      defaultModel: 'kimi-k2.7-code',
      makeDefault: true,
    );
    expect(created.id, isNotEmpty);
    await credentials.applyApiKeyEdit(
      created.id,
      action: CredentialAction.replace,
      newApiKey: 'sk-rehearsal-placeholder',
    );
    final afterKey = repo.findById(created.id)!;
    repo.upsertModelCache(
      instanceId: created.id,
      cacheKey: 'models',
      models: const [
        {'value': 'kimi-k2.7-code'},
      ],
      fetchedAt: DateTime.utc(2026, 12, 1),
      source: 'live',
      configRevision: afterKey.configRevision,
      credentialRevision: afterKey.credentialRevision,
    );
    instances.markReadyIfComplete(created.id, credentialConfigured: true);

    final sessionDb = SessionDB.fromState(old);
    sessionDb.saveSession(
      SessionState(
        sessionId: 'sess-pinned',
        model: 'kimi-k2.7-code',
        providerId: created.id,
        title: 'Pinned to Go',
        createdAt: DateTime.utc(2026, 12, 1),
        updatedAt: DateTime.utc(2026, 12, 1),
      ),
    );
    sessionDb.replaceMessages('sess-pinned', [
      Message(role: MessageRole.user, content: 'hello'),
    ]);
    final goId = created.id;
    old.dispose();

    // 2. Upgrade through the real Agent migration path.
    final upgraded = AgentStateDatabase.externalFile(dbPath);
    final upgradedRepo = ProviderInstanceRepository.fromDatabase(upgraded.db);
    final upgradedCreds = ProviderCredentialService(
      upgradedRepo,
      SecureFileSecretStore(storePath: p.join(root.path, 'providers.json')),
    );

    final instance = upgradedRepo.findById(goId);
    expect(instance, isNotNull);
    expect(instance!.templateId, 'opencode-go');
    expect(instance.isDefault, isTrue);
    expect(instance.status, InstanceStatus.ready);
    expect(upgradedCreds.summary(goId).configured, isTrue);
    final cache = upgradedRepo.readModelCache(goId, 'models');
    expect((cache!['models'] as List).single['value'], 'kimi-k2.7-code');

    final upgradedSessions = SessionDB.fromState(upgraded);
    expect(upgradedSessions.getSession('sess-pinned')?.providerId, goId);

    // The additive table exists empty: no eager reconciliation write.
    expect(
      upgraded.db
          .select('SELECT * FROM provider_capability_settings')
          .isEmpty,
      isTrue,
    );
    // The owner's dictation and search settings are untouched bytes.
    expect(
      jsonDecode(dictationPrefs.readAsStringSync())['enabled'],
      isTrue,
    );
    expect(envFile.readAsStringSync(), 'WEB_SEARCH_PROVIDER=serper\n');
    upgraded.dispose();
  });

  test('downgrade lets an old Agent open it; its delete and edit leave no orphan or stale default', () {
    // Upgraded baseline with two connections and user ability choices.
    final first = AgentStateDatabase.externalFile(dbPath);
    var repo = ProviderInstanceRepository.fromDatabase(first.db);
    var instances = ProviderInstanceService(repo);
    final a = instances.create(
      templateId: 'opencode-go',
      displayName: 'Go A',
      authMethod: ProviderAuthMethod.apiKey,
      defaultModel: 'kimi-k2.7-code',
      makeDefault: true,
    );
    final b = instances.create(
      templateId: 'opencode-go',
      displayName: 'Go B',
      authMethod: ProviderAuthMethod.apiKey,
      defaultModel: 'glm-5.2',
    );
    final settings = ProviderCapabilitySettingsRepository(first.db);
    settings.upsert(
      instanceId: a.id,
      ability: ProviderAbility.chat,
      enabled: false,
    );
    settings.setAbilityDefault(
      instanceId: a.id,
      ability: ProviderAbility.transcription,
      model: 'whisper-large',
    );
    settings.setAbilityDefault(
      instanceId: b.id,
      ability: ProviderAbility.search,
      model: 'serper',
    );
    first.dispose();

    // An old Agent: a raw connection that has no idea the table exists.
    final oldConn = sqlite3.open(dbPath);
    oldConn.execute('PRAGMA foreign_keys = ON');
    expect(
      oldConn.select(
        'SELECT display_name FROM provider_instances WHERE id = ?',
        [a.id],
      ).single['display_name'],
      'Go A',
    );
    // It keeps its legacy chat default and settings...
    expect(
      oldConn.select(
        'SELECT id FROM provider_instances WHERE is_default = 1',
      ).single['id'],
      a.id,
    );
    // ...edits an instance, deletes the other, and can still mark a row default.
    oldConn.execute(
      'UPDATE provider_instances SET display_name = ? WHERE id = ?',
      ['Go A (old)', a.id],
    );
    oldConn.execute('DELETE FROM provider_instances WHERE id = ?', [b.id]);
    oldConn.dispose();

    // Re-upgrade: no orphan row, no stale default, the surviving choice intact.
    final upgraded = AgentStateDatabase.externalFile(dbPath);
    repo = ProviderInstanceRepository.fromDatabase(upgraded.db);
    final rows = upgraded.db.select('SELECT * FROM provider_capability_settings');
    final orphan = upgraded.db.select(
      'SELECT * FROM provider_capability_settings WHERE instance_id = ?',
      [b.id],
    );
    expect(orphan, isEmpty);
    expect(
      rows.where((r) => r['is_default'] == 1).length,
      1,
      reason: 'the old Agent delete must not leave a second default behind',
    );
    final surviving = ProviderCapabilitySettingsRepository(
      upgraded.db,
    ).readFor(a.id);
    expect(surviving[ProviderAbility.transcription]?.isDefault, isTrue);
    expect(repo.findById(a.id)!.displayName, 'Go A (old)');
    expect(repo.findDefault()?.id, a.id);
    // An older Agent re-marking a chat-off instance default does not make it
    // the chat default.
    expect(ProviderAbilityService(repo).chatDefault(), isNull);
    upgraded.dispose();
  });
}
