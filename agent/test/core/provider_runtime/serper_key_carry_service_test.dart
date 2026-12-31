// Plan 746d G1/G4: the legacy Serper key carries once into one Serper
// connection, the one key owner answers the table for dispatch/page/settings,
// and a pending carry resumes safely across restarts and vault refusals.

import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:logging/logging.dart';
import 'package:sanad_agent/capabilities/runtime/web_search/web_search_service.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/provider_runtime/env_file_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_ability_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_page_projection.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/secret_record.dart';
import 'package:sanad_agent/core/provider_runtime/secret_store.dart';
import 'package:sanad_agent/core/provider_runtime/serper_key_carry_service.dart';
import 'package:sanad_agent/core/provider_runtime/serper_search_key.dart';
import 'package:test/test.dart';

import '../../../bin/daemon.dart' as daemon_entry;
import '../../support/memory_provider_secret_store.dart';

/// A secret owner whose write refuses with text that names a fake key, so the
/// negative fixture proves no error content reaches a log line.
class _RefusingSecretStore implements SecretStore {
  _RefusingSecretStore(this.refusedText);

  final String refusedText;

  @override
  SecretRecord? read(String instanceId) => null;

  @override
  Future<void> write(String instanceId, SecretRecord record) async {
    throw StateError('secret owner refused $refusedText');
  }

  @override
  SecretSummary summary(String instanceId) =>
      SecretSummary.fromRecord(null, instanceId);

  @override
  Future<void> remove(String instanceId) async {}

  @override
  List<String> listIds() => const [];

  @override
  Future<void> pruneOrphans(Set<String> validInstanceIds) async {}
}

/// A secret owner that refuses while locked, then behaves normally.
class _FlakySecretStore extends MemoryProviderSecretStore {
  _FlakySecretStore(this.refusedText);

  final String refusedText;
  bool locked = true;

  @override
  Future<void> write(String instanceId, SecretRecord record) async {
    if (locked) throw StateError('vault locked while holding $refusedText');
    await super.write(instanceId, record);
  }
}

/// A secret owner that accepts a write but never reads the value back.
class _AmnesiacSecretStore extends MemoryProviderSecretStore {
  @override
  SecretRecord? read(String instanceId) => null;
}

/// A secret owner that pauses its first write until the test releases it, so an
/// interleaved user action starts during the carry's first awaited vault step.
class _GatedSecretStore extends MemoryProviderSecretStore {
  final Completer<void> writeStarted = Completer<void>();
  final Completer<void> releaseWrite = Completer<void>();
  bool _gated = false;

  @override
  Future<void> write(String instanceId, SecretRecord record) async {
    if (!_gated) {
      _gated = true;
      writeStarted.complete();
      await releaseWrite.future;
    }
    await super.write(instanceId, record);
  }
}

class _InterruptedRemovalStore extends MemoryProviderSecretStore {
  @override
  Future<void> remove(String id) async => throw StateError('Removal interrupted');
}

/// Stops right before the row is deleted after the `removed` state is written.
class _ThrowingDeleteService extends ProviderInstanceService {
  _ThrowingDeleteService(super.repository);

  @override
  void delete(String id) {
    throw StateError('stopped before row deletion');
  }
}

/// A carry service whose run throws an error naming a fake key, so the startup
/// wrapper fixture proves the caught error content never reaches a log.
class _ThrowingCarry extends SerperKeyCarryService {
  _ThrowingCarry(SerperCredentialOwner owner, this.payload)
    : super(owner: owner);

  final String payload;

  @override
  Future<SerperKeyCarryOutcome> run() async {
    throw StateError('carry refused $payload');
  }
}

void main() {
  late Directory tempHome;
  late EnvFileService envFile;
  late ProviderInstanceRepository repo;
  late ProviderInstanceService instances;
  late MemoryProviderSecretStore secrets;
  late ProviderCredentialService credentials;
  late List<String> logLines;

  const legacyKey = 'word-like-legacy-serper-key';
  const storedKey = 'word-like-stored-serper-key';
  const overrideKey = 'word-like-override-serper-key';
  const replacementKey = 'word-like-replacement-serper-key';
  const freshKey = 'word-like-fresh-serper-key';

  setUp(() {
    tempHome = Directory.systemTemp.createTempSync('sanad-serper-carry-');
    setSanadHomeOverride(tempHome.path);
    setSanadStateHomeOverride(tempHome.path);
    envFile = EnvFileService();
    repo = ProviderInstanceRepository.inMemory();
    instances = ProviderInstanceService(repo);
    secrets = MemoryProviderSecretStore();
    credentials = ProviderCredentialService(repo, secrets);
    logLines = <String>[];
    Logger.root.level = Level.ALL;
    final subscription = Logger.root.onRecord.listen((record) {
      logLines.add('${record.message} ${record.error ?? ''} ${record.stackTrace ?? ''}');
    });
    addTearDown(subscription.cancel);
  });

  tearDown(() {
    setSanadHomeOverride(null);
    setSanadStateHomeOverride(null);
    if (tempHome.existsSync()) tempHome.deleteSync(recursive: true);
  });

  SerperCredentialOwner owner({
    Config? config,
    SecretStore? store,
    ProviderCredentialService? credentialService,
    ProviderInstanceService? instanceService,
  }) {
    final effectiveStore = store ?? secrets;
    return SerperCredentialOwner(
      config: config ?? Config(environment: const {}),
      envFile: envFile,
      repository: repo,
      secrets: effectiveStore,
      instances: instanceService ?? instances,
      credentials:
          credentialService ?? ProviderCredentialService(repo, effectiveStore),
    );
  }

  SerperKeyCarryService carry({SerperCredentialOwner? ownerOverride}) =>
      SerperKeyCarryService(owner: ownerOverride ?? owner());

  Future<void> seedLegacyEnv({String provider = 'serper'}) => envFile.upsert({
    'WEB_SEARCH_PROVIDER': provider,
    serperLegacyApiKeyName: legacyKey,
  });

  List<ProviderInstance> serperRows() => repo
      .findAll()
      .where((instance) => instance.templateId == serperSearchTemplateId)
      .toList();

  String markerPath() =>
      '${tempHome.path}/${SerperCarryStateStore.markerFileName}';

  String markerText() => File(markerPath()).readAsStringSync();

  Future<List<String>> dispatch(
    SerperCredentialOwner keyOwner, {
    String preferred = 'serper',
  }) async {
    final calls = <String>[];
    final client = MockClient((request) async {
      if (request.url.host == 'google.serper.dev') {
        String? key;
        for (final entry in request.headers.entries) {
          if (entry.key.toLowerCase() == 'x-api-key') key = entry.value;
        }
        calls.add('serper:${key ?? ''}');
      } else {
        calls.add('ddg');
      }
      return http.Response('', 500);
    });
    final service = WebSearchService(
      client: client,
      serperApiKeyResolver: () => keyOwner.effectiveKey,
      preferredProviderResolver: () => preferred,
    );
    await service.search('query');
    return calls;
  }

  Map<String, dynamic> page(SerperCredentialOwner keyOwner, {Config? config}) =>
      ProviderPageProjection(
        repository: repo,
        abilities: ProviderAbilityService(repo),
        config:
            config ??
            Config(environment: const {'WEB_SEARCH_PROVIDER': 'serper'}),
        serperOwner: keyOwner,
      ).build();

  group('effective key table', () {
    test('a nonempty process override is used and never copied', () async {
      await seedLegacyEnv();
      final config = Config(
        environment: const {serperLegacyApiKeyName: overrideKey},
      );
      final keyOwner = owner(config: config);

      final outcome = await carry(ownerOverride: keyOwner).run();

      expect(outcome, SerperKeyCarryOutcome.externallyManaged);
      expect(serperRows(), isEmpty);
      expect(File(markerPath()).existsSync(), isFalse);
      final resolution = keyOwner.resolve();
      expect(resolution.source, SerperKeySource.processOverride);
      expect(resolution.key, overrideKey);
      expect(await dispatch(keyOwner), ['serper:$overrideKey', 'ddg']);
      expect(envFile.get(serperLegacyApiKeyName), legacyKey);
      expect(logLines.join('\n'), isNot(contains(overrideKey)));
    });

    test('a process override keeps precedence over a carried connection', () async {
      await seedLegacyEnv();
      expect(await carry().run(), SerperKeyCarryOutcome.carried);
      final connection = serperRows().single;
      final config = Config(
        environment: const {serperLegacyApiKeyName: overrideKey},
      );
      final keyOwner = owner(config: config);

      final outcome = await carry(ownerOverride: keyOwner).run();

      expect(outcome, SerperKeyCarryOutcome.alreadyComplete);
      expect(secrets.read(connection.id)?.apiKey, legacyKey);
      expect(keyOwner.resolve().source, SerperKeySource.processOverride);
      expect(await dispatch(keyOwner), ['serper:$overrideKey', 'ddg']);
      expect(page(keyOwner)['search']['has_key'], isTrue);
      expect(page(keyOwner)['search']['connection_id'], isNull);
    });

    test('the connection stored key is used before the legacy .env key', () async {
      await seedLegacyEnv();
      await carry().run();
      final connection = serperRows().single;
      await credentials.applyApiKeyEdit(
        connection.id,
        action: CredentialAction.replace,
        newApiKey: storedKey,
      );
      final keyOwner = owner();

      final resolution = keyOwner.resolve();
      expect(resolution.source, SerperKeySource.connection);
      expect(resolution.key, storedKey);
      expect(resolution.connectionId, connection.id);
      expect(await dispatch(keyOwner), ['serper:$storedKey', 'ddg']);
      expect(page(keyOwner)['search']['has_key'], isTrue);
      expect(page(keyOwner)['search']['connection_id'], connection.id);
    });

    test('the carried connection is hidden while pending and the legacy key stays effective', () async {
      await seedLegacyEnv();
      final refusing = _RefusingSecretStore(legacyKey);
      final lockedOwner = owner(
        store: refusing,
        credentialService: ProviderCredentialService(repo, refusing),
      );

      final outcome = await carry(ownerOverride: lockedOwner).run();

      expect(outcome, SerperKeyCarryOutcome.failed);
      final state = lockedOwner.carryState;
      expect(state.phase, SerperCarryPhase.pending);
      final pending = serperRows().single;
      expect(pending.id, state.instanceId);
      expect(lockedOwner.isHiddenCarryInstance(pending.id), isTrue);
      expect(lockedOwner.userConnections(), isEmpty);
      expect(lockedOwner.resolve().source, SerperKeySource.legacyEnv);
      expect(lockedOwner.effectiveKey, legacyKey);
      expect(await dispatch(lockedOwner), ['serper:$legacyKey', 'ddg']);
      final projection = page(lockedOwner);
      expect(projection['search']['has_key'], isTrue);
      expect(projection['search']['connection_id'], isNull);
      final providers = (projection['providers'] as List).cast<Map>();
      expect(providers.where((row) => row['id'] == pending.id), isEmpty);
    });

    test('a Home without a key stays on DuckDuckGo', () async {
      await envFile.upsert({'WEB_SEARCH_PROVIDER': 'ddg'});
      final keyOwner = owner();

      expect(await carry(ownerOverride: keyOwner).run(), SerperKeyCarryOutcome.nothingToCarry);
      expect(serperRows(), isEmpty);
      expect(File(markerPath()).existsSync(), isFalse);
      expect(keyOwner.resolve().source, SerperKeySource.none);
      expect(await dispatch(keyOwner, preferred: 'ddg'), ['ddg']);
      expect(page(keyOwner)['search']['has_key'], isFalse);
    });

    test('after a finished carry a deleted connection leaves no key and never revives .env', () async {
      await seedLegacyEnv();
      expect(await carry().run(), SerperKeyCarryOutcome.carried);
      final carriedId = serperRows().single.id;

      instances.delete(carriedId);
      await credentials.deleteSecret(carriedId);
      final keyOwner = owner();

      expect(await carry(ownerOverride: keyOwner).run(), SerperKeyCarryOutcome.alreadyComplete);
      expect(serperRows(), isEmpty);
      expect(keyOwner.resolve().source, SerperKeySource.none);
      expect(keyOwner.effectiveKey, isEmpty);
      expect(await dispatch(keyOwner), ['ddg']);
      expect(page(keyOwner)['search']['has_key'], isFalse);
      expect(envFile.get(serperLegacyApiKeyName), legacyKey);
      expect(markerText(), isNot(contains(legacyKey)));
    });

    test('removing the key from the carried connection leaves no key and no legacy revival', () async {
      await seedLegacyEnv();
      expect(await carry().run(), SerperKeyCarryOutcome.carried);
      final connection = serperRows().single;
      await credentials.applyApiKeyEdit(
        connection.id,
        action: CredentialAction.remove,
      );
      instances.reconcileStatus(connection.id, credentialConfigured: false);
      final keyOwner = owner();

      expect(keyOwner.resolve().source, SerperKeySource.none);
      expect(await dispatch(keyOwner), ['ddg']);
      expect(page(keyOwner)['search']['has_key'], isFalse);
      expect(envFile.get(serperLegacyApiKeyName), legacyKey);
    });

    test('a user removal retires the legacy key even when .env keeps its text', () async {
      await seedLegacyEnv();
      final keyOwner = owner();

      await keyOwner.clearLegacyKey();

      expect(keyOwner.carryState.phase, SerperCarryPhase.removed);
      expect(keyOwner.resolve().source, SerperKeySource.none);
      expect(await dispatch(keyOwner), ['ddg']);
      expect(await carry(ownerOverride: keyOwner).run(), SerperKeyCarryOutcome.alreadyComplete);
      expect(serperRows(), isEmpty);
      expect(envFile.get(serperLegacyApiKeyName), legacyKey);
    });

    test('a keyless user connection keeps the legacy path working while the carry is not finished', () async {
      await seedLegacyEnv();
      final user = instances.create(
        templateId: serperSearchTemplateId,
        displayName: 'Serper',
        authMethod: ProviderAuthMethod.apiKey,
      );
      final keyOwner = owner();

      expect(await carry(ownerOverride: keyOwner).run(), SerperKeyCarryOutcome.failed);
      expect(serperRows(), hasLength(1));
      expect(keyOwner.carryState.phase, SerperCarryPhase.none);
      expect(keyOwner.resolve().source, SerperKeySource.legacyEnv);
      expect(await dispatch(keyOwner), ['serper:$legacyKey', 'ddg']);
      expect(keyOwner.currentConnection()?.id, user.id);
    });

    test('a keyed user connection wins and the carry writes nothing', () async {
      await seedLegacyEnv();
      final user = instances.create(
        templateId: serperSearchTemplateId,
        displayName: 'Serper',
        authMethod: ProviderAuthMethod.apiKey,
      );
      await credentials.applyApiKeyEdit(
        user.id,
        action: CredentialAction.replace,
        newApiKey: storedKey,
      );
      final keyOwner = owner();

      expect(await carry(ownerOverride: keyOwner).run(), SerperKeyCarryOutcome.alreadyComplete);
      expect(serperRows().single.id, user.id);
      expect(secrets.read(user.id)?.apiKey, storedKey);
      expect(keyOwner.carryState.phase, SerperCarryPhase.none);
      expect(File(markerPath()).existsSync(), isFalse);
      expect(keyOwner.effectiveKey, storedKey);
      expect(envFile.get(serperLegacyApiKeyName), legacyKey);
    });
  });

  group('carry state machine', () {
    test('stores the key once, marks done, and a second start makes no duplicate', () async {
      await seedLegacyEnv();

      final outcome = await carry().run();

      expect(outcome, SerperKeyCarryOutcome.carried);
      final connection = serperRows().single;
      expect(connection.status, InstanceStatus.ready);
      expect(secrets.read(connection.id)?.apiKey, legacyKey);
      final state = owner().carryState;
      expect(state.phase, SerperCarryPhase.done);
      expect(state.instanceId, connection.id);
      expect(envFile.get(serperLegacyApiKeyName), legacyKey);
      expect(markerText(), isNot(contains(legacyKey)));
      expect(logLines.join('\n'), isNot(contains(legacyKey)));
      expect(
        credentials.summary(connection.id).toMap().toString(),
        isNot(contains(legacyKey)),
      );

      expect(await carry().run(), SerperKeyCarryOutcome.alreadyComplete);
      expect(serperRows(), hasLength(1));
      expect(secrets.listIds(), [connection.id]);
    });

    test('restart after the pending marker with no row creates the same connection id', () async {
      await seedLegacyEnv();
      const pendingId = 'word-like-pending-id-1';
      await SerperCarryStateStore().write(
        const SerperCarryState(
          SerperCarryPhase.pending,
          pendingId,
          credentialRevision: 1,
        ),
      );

      expect(await carry().run(), SerperKeyCarryOutcome.carried);

      expect(serperRows().single.id, pendingId);
      expect(secrets.read(pendingId)?.apiKey, legacyKey);
      expect(owner().carryState.phase, SerperCarryPhase.done);
      expect(owner().carryState.instanceId, pendingId);
    });

    test('restart after the row exists without a key resumes the same connection', () async {
      await seedLegacyEnv();
      final refusing = _RefusingSecretStore(legacyKey);
      final lockedOwner = owner(
        store: refusing,
        credentialService: ProviderCredentialService(repo, refusing),
      );
      expect(await carry(ownerOverride: lockedOwner).run(), SerperKeyCarryOutcome.failed);
      final pendingId = serperRows().single.id;

      expect(await carry(ownerOverride: owner()).run(), SerperKeyCarryOutcome.carried);

      expect(serperRows(), hasLength(1));
      expect(serperRows().single.id, pendingId);
      expect(secrets.read(pendingId)?.apiKey, legacyKey);
      expect(serperRows().single.status, InstanceStatus.ready);
      expect(owner().carryState.phase, SerperCarryPhase.done);
      expect(await carry().run(), SerperKeyCarryOutcome.alreadyComplete);
    });

    test('restart after the credential write completes the same connection without a second copy', () async {
      await seedLegacyEnv();
      const pendingId = 'word-like-pending-id-2';
      instances.create(
        templateId: serperSearchTemplateId,
        displayName: 'Serper',
        authMethod: ProviderAuthMethod.apiKey,
        id: pendingId,
      );
      await credentials.applyApiKeyEdit(
        pendingId,
        action: CredentialAction.replace,
        newApiKey: legacyKey,
      );
      await SerperCarryStateStore().write(
        const SerperCarryState(
          SerperCarryPhase.pending,
          pendingId,
          credentialRevision: 1,
        ),
      );

      expect(await carry().run(), SerperKeyCarryOutcome.carried);

      expect(serperRows().single.id, pendingId);
      expect(secrets.listIds(), [pendingId]);
      expect(secrets.read(pendingId)?.apiKey, legacyKey);
      expect(serperRows().single.status, InstanceStatus.ready);
      expect(owner().carryState.phase, SerperCarryPhase.done);
    });

    test('a stored credential that does not read back keeps pending and resumes when healthy', () async {
      await seedLegacyEnv();
      final amnesiac = _AmnesiacSecretStore();
      final brokenOwner = owner(
        store: amnesiac,
        credentialService: ProviderCredentialService(repo, amnesiac),
      );
      expect(await carry(ownerOverride: brokenOwner).run(), SerperKeyCarryOutcome.failed);
      final pending = serperRows().single;
      expect(brokenOwner.carryState.phase, SerperCarryPhase.pending);
      expect(brokenOwner.isHiddenCarryInstance(pending.id), isTrue);
      expect(brokenOwner.resolve().source, SerperKeySource.legacyEnv);
      expect(await dispatch(brokenOwner), ['serper:$legacyKey', 'ddg']);
      expect(logLines.join('\n'), isNot(contains(legacyKey)));

      final healthyOwner = owner();
      expect(await carry(ownerOverride: healthyOwner).run(), SerperKeyCarryOutcome.carried);
      expect(serperRows(), hasLength(1));
      expect(serperRows().single.id, pending.id);
      expect(secrets.read(pending.id)?.apiKey, legacyKey);
      expect(healthyOwner.carryState.phase, SerperCarryPhase.done);
    });

    test('locked vault then unlocked resumes the same connection and never logs the refusal', () async {
      await seedLegacyEnv();
      final flaky = _FlakySecretStore(legacyKey);
      final lockedOwner = owner(
        store: flaky,
        credentialService: ProviderCredentialService(repo, flaky),
      );
      expect(await carry(ownerOverride: lockedOwner).run(), SerperKeyCarryOutcome.failed);
      final pendingId = serperRows().single.id;
      expect(lockedOwner.resolve().source, SerperKeySource.legacyEnv);
      expect(await dispatch(lockedOwner), ['serper:$legacyKey', 'ddg']);
      expect(logLines.join('\n'), isNot(contains(legacyKey)));

      flaky.locked = false;
      expect(await carry(ownerOverride: lockedOwner).run(), SerperKeyCarryOutcome.carried);

      expect(serperRows(), hasLength(1));
      expect(serperRows().single.id, pendingId);
      expect(flaky.read(pendingId)?.apiKey, legacyKey);
      expect(lockedOwner.carryState.phase, SerperCarryPhase.done);
      expect(logLines.join('\n'), isNot(contains(legacyKey)));
    });

    test('one connection only: creating a second Serper connection is refused', () async {
      final first = instances.create(
        templateId: serperSearchTemplateId,
        displayName: 'Serper',
        authMethod: ProviderAuthMethod.apiKey,
      );

      expect(
        () => instances.create(
          templateId: serperSearchTemplateId,
          displayName: 'Serper 2',
          authMethod: ProviderAuthMethod.apiKey,
        ),
        throwsA(isA<ArgumentError>()),
      );
      expect(serperRows().single.id, first.id);
    });

    test('a user edit of the pending connection wins over the carry and is not overwritten', () async {
      await seedLegacyEnv();
      final refusing = _RefusingSecretStore(legacyKey);
      final lockedOwner = owner(
        store: refusing,
        credentialService: ProviderCredentialService(repo, refusing),
      );
      expect(await carry(ownerOverride: lockedOwner).run(), SerperKeyCarryOutcome.failed);
      final pendingId = serperRows().single.id;
      final workingOwner = owner();

      await workingOwner.setLegacyKey(replacementKey);

      expect(serperRows().single.id, pendingId);
      expect(secrets.read(pendingId)?.apiKey, replacementKey);
      expect(workingOwner.carryState.phase, SerperCarryPhase.done);
      expect(await carry(ownerOverride: workingOwner).run(), SerperKeyCarryOutcome.alreadyComplete);
      expect(secrets.read(pendingId)?.apiKey, replacementKey);
      expect(workingOwner.effectiveKey, replacementKey);
    });

    test('a user clearing the pending connection removes it and retires the legacy key', () async {
      await seedLegacyEnv();
      final refusing = _RefusingSecretStore(legacyKey);
      final lockedOwner = owner(
        store: refusing,
        credentialService: ProviderCredentialService(repo, refusing),
      );
      expect(await carry(ownerOverride: lockedOwner).run(), SerperKeyCarryOutcome.failed);
      final workingOwner = owner();

      await workingOwner.clearLegacyKey();

      expect(serperRows(), isEmpty);
      expect(workingOwner.carryState.phase, SerperCarryPhase.removed);
      expect(workingOwner.resolve().source, SerperKeySource.none);
      expect(await dispatch(workingOwner), ['ddg']);
      expect(await carry(ownerOverride: workingOwner).run(), SerperKeyCarryOutcome.alreadyComplete);
    });

    test('a credential revision change with no key makes the carry stop without writing', () async {
      await seedLegacyEnv();
      const pendingId = 'word-like-pending-id-3';
      instances.create(
        templateId: serperSearchTemplateId,
        displayName: 'Serper',
        authMethod: ProviderAuthMethod.apiKey,
        id: pendingId,
      );
      await credentials.applyApiKeyEdit(
        pendingId,
        action: CredentialAction.remove,
      );
      await SerperCarryStateStore().write(
        const SerperCarryState(
          SerperCarryPhase.pending,
          pendingId,
          credentialRevision: 1,
        ),
      );

      expect(await carry().run(), SerperKeyCarryOutcome.alreadyComplete);
      final state = owner().carryState;
      expect(state.phase, SerperCarryPhase.pending);
      expect(state.instanceId, pendingId);
      expect(serperRows().single.id, pendingId);
      expect(secrets.listIds(), isEmpty);
      expect(markerText(), isNot(contains('removed')));
      expect(envFile.get(serperLegacyApiKeyName), legacyKey);
    });

    test('a keyed user connection created while pending wins and the carry writes nothing', () async {
      await seedLegacyEnv();
      const pendingId = 'word-like-pending-id-4';
      await SerperCarryStateStore().write(
        const SerperCarryState(
          SerperCarryPhase.pending,
          pendingId,
          credentialRevision: 1,
        ),
      );
      final user = instances.create(
        templateId: serperSearchTemplateId,
        displayName: 'Serper',
        authMethod: ProviderAuthMethod.apiKey,
      );
      await credentials.applyApiKeyEdit(
        user.id,
        action: CredentialAction.replace,
        newApiKey: storedKey,
      );

      expect(await carry().run(), SerperKeyCarryOutcome.alreadyComplete);
      expect(serperRows().single.id, user.id);
      expect(secrets.listIds(), [user.id]);
      expect(secrets.read(user.id)?.apiKey, storedKey);
      final state = owner().carryState;
      expect(state.phase, SerperCarryPhase.pending);
      expect(state.instanceId, pendingId);
      expect(markerText(), contains('"state":"pending"'));
    });

    test('the legacy settings key calls act on the single connection and keep no .env copy', () async {
      final keyOwner = owner();

      await keyOwner.setLegacyKey(freshKey);
      final created = serperRows().single;
      expect(secrets.read(created.id)?.apiKey, freshKey);
      expect(await dispatch(keyOwner), ['serper:$freshKey', 'ddg']);

      await keyOwner.setLegacyKey(replacementKey);
      expect(serperRows(), hasLength(1));
      expect(serperRows().single.id, created.id);
      expect(secrets.read(created.id)?.apiKey, replacementKey);
      expect(await dispatch(keyOwner), ['serper:$replacementKey', 'ddg']);
      expect(keyOwner.carryState.phase, SerperCarryPhase.done);
      expect(envFile.get(serperLegacyApiKeyName), isEmpty);

      await keyOwner.clearLegacyKey();
      expect(serperRows(), hasLength(1));
      expect(keyOwner.carryState.phase, SerperCarryPhase.removed);
      expect(await dispatch(keyOwner), ['ddg']);

      await keyOwner.setLegacyKey(freshKey);
      expect(serperRows().single.id, created.id);
      expect(keyOwner.carryState.phase, SerperCarryPhase.done);
      expect(await dispatch(keyOwner), ['serper:$freshKey', 'ddg']);
    });

    test('a replacement during the first held vault write wins under the owner lock', () async {
      await seedLegacyEnv();
      final gated = _GatedSecretStore();
      addTearDown(() {
        if (!gated.releaseWrite.isCompleted) gated.releaseWrite.complete();
      });
      final keyOwner = owner(
        store: gated,
        credentialService: ProviderCredentialService(repo, gated),
      );

      final carryFuture = carry(ownerOverride: keyOwner).run();
      await gated.writeStarted.future;
      final replaceFuture = keyOwner.applyLegacyKeySetting(replacementKey);
      gated.releaseWrite.complete();

      expect(await carryFuture, SerperKeyCarryOutcome.carried);
      await replaceFuture;
      expect(serperRows(), hasLength(1));
      expect(keyOwner.effectiveKey, replacementKey);
      expect(await dispatch(keyOwner), ['serper:$replacementKey', 'ddg']);
      expect(keyOwner.carryState.phase, SerperCarryPhase.done);
      expect(envFile.get(serperLegacyApiKeyName), legacyKey);
    });

    test('a clear during the first held vault write wins under the owner lock', () async {
      await seedLegacyEnv();
      final gated = _GatedSecretStore();
      addTearDown(() {
        if (!gated.releaseWrite.isCompleted) gated.releaseWrite.complete();
      });
      final keyOwner = owner(
        store: gated,
        credentialService: ProviderCredentialService(repo, gated),
      );

      final carryFuture = carry(ownerOverride: keyOwner).run();
      await gated.writeStarted.future;
      final clearFuture = keyOwner.applyLegacyKeySetting('');
      gated.releaseWrite.complete();

      expect(await carryFuture, SerperKeyCarryOutcome.carried);
      await clearFuture;
      expect(serperRows(), hasLength(1));
      expect(secrets.listIds(), isEmpty);
      expect(keyOwner.effectiveKey, isEmpty);
      expect(await dispatch(keyOwner), ['ddg']);
      expect(keyOwner.carryState.phase, SerperCarryPhase.removed);
      expect(envFile.get(serperLegacyApiKeyName), legacyKey);
    });

    test('a stop between removed and row deletion retires the legacy key durably', () async {
      await seedLegacyEnv();
      final keyOwner = owner();
      await keyOwner.setLegacyKey(storedKey);
      final created = serperRows().single;
      final stoppingOwner = owner(instanceService: _ThrowingDeleteService(repo));

      await expectLater(
        stoppingOwner.deleteConnection(created.id),
        throwsA(isA<StateError>()),
      );

      expect(stoppingOwner.carryState.phase, SerperCarryPhase.removed);
      expect(serperRows().single.id, created.id);
      expect(secrets.listIds(), isEmpty);
      expect(stoppingOwner.effectiveKey, isEmpty);
      expect(await dispatch(stoppingOwner), ['ddg']);
      expect(envFile.get(serperLegacyApiKeyName), legacyKey);
      expect(
        await carry(ownerOverride: stoppingOwner).run(),
        SerperKeyCarryOutcome.alreadyComplete,
      );
      expect(serperRows(), hasLength(1));
      expect(envFile.get(serperLegacyApiKeyName), legacyKey);
    });

    for (final clear in [false, true]) {
      test('retirement blocks dispatch before vault ${clear ? 'clear' : 'delete'} completes', () async {
        await seedLegacyEnv();
        final store = _InterruptedRemovalStore();
        final keyOwner = owner(store: store);
        await keyOwner.setLegacyKey(storedKey);
        final id = serperRows().single.id;

        await expectLater(
          clear
              ? keyOwner.updateConnectionCredential(id, action: CredentialAction.remove)
              : keyOwner.deleteConnection(id),
          throwsStateError,
        );
        final restarted = owner(store: store);
        expect(restarted.carryState.phase, SerperCarryPhase.removed);
        expect(store.listIds(), [id]);
        expect((await dispatch(restarted)).map((call) => call.split(':').first), ['ddg']);
        expect(await carry(ownerOverride: restarted).run(), SerperKeyCarryOutcome.alreadyComplete);
        expect(restarted.configured, isFalse);

        await restarted.updateConnectionCredential(id, action: CredentialAction.replace, newApiKey: replacementKey);
        expect(restarted.effectiveKey == replacementKey, isTrue);
      });
    }

    test('a startup carry error logs only its type, never the error content', () async {
      final keyOwner = owner();
      final logger = Logger('SerperCarryStartupTest');
      final messages = <String>[];
      final subscription = logger.onRecord.listen((record) {
        messages.add('${record.message} ${record.error ?? ''} ${record.stackTrace ?? ''}');
      });
      addTearDown(subscription.cancel);

      await daemon_entry.runSerperKeyCarrySafely(
        logger: logger,
        service: _ThrowingCarry(keyOwner, legacyKey),
        vaultReady: Future<void>.value(),
      );

      expect(messages, isNotEmpty);
      expect(messages.join('\n'), isNot(contains(legacyKey)));
      expect(messages.join('\n'), contains('StateError'));
    });
  });
}
