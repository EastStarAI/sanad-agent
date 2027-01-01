// Plan 746a G2: the additive capability record and the chat off switch.

import 'package:sanad_agent/core/provider_runtime/provider_abilities.dart';
import 'package:sanad_agent/core/provider_runtime/provider_ability_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_capability_settings_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_readiness_service.dart';
import 'package:sanad_agent/engine/adapters/provider_profile.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../../support/memory_provider_secret_store.dart';

ProviderInstanceService _instances(ProviderInstanceRepository repo) =>
    ProviderInstanceService(repo);

ProviderInstance _createOpencodeGo(
  ProviderInstanceRepository repository,
  ProviderInstanceService service,
  String name, {
  bool makeDefault = false,
  bool ready = true,
}) {
  final created = service.create(
    templateId: 'opencode-go',
    displayName: name,
    authMethod: ProviderAuthMethod.apiKey,
    makeDefault: makeDefault,
  );
  if (ready) service.markReady(created.id);
  return repository.findById(created.id)!;
}

void main() {
  late ProviderInstanceRepository repo;
  late ProviderInstanceService instances;
  late ProviderAbilityService abilities;

  setUp(() {
    repo = ProviderInstanceRepository.inMemory();
    instances = _instances(repo);
    abilities = ProviderAbilityService(repo);
  });

  group('absent state derives from the declaration', () {
    test('every declared ability starts enabled with no persisted row', () {
      final instance = _createOpencodeGo(repo, instances, 'Go');
      final states = abilities.statesFor(instance);

      expect(states.map((s) => s.ability).toList(), [
        ProviderAbility.chat,
        ProviderAbility.decisions,
      ]);
      final chat = states.first;
      expect(chat.enabled, isTrue);
      expect(chat.isDefault, isFalse);
      expect(chat.defaultModel, isNull);
      expect(chat.wire, 'chat_completions');
      expect(chat.executable, isTrue);
      expect(states.last.executable, isFalse);

      final settings = ProviderCapabilitySettingsRepository(repo.db);
      expect(settings.readAll(), isEmpty);
    });

    test('a bound transcription template is executable on the wire', () {
      final created = instances.create(
        templateId: 'groq',
        displayName: 'Groq',
        authMethod: ProviderAuthMethod.apiKey,
      );
      instances.markReady(created.id);
      final instance = repo.findById(created.id)!;
      final states = abilities.statesFor(instance);
      final transcription = states.singleWhere(
        (s) => s.ability == ProviderAbility.transcription,
      );
      expect(transcription.executable, isTrue);
      expect(transcription.toMap()['executable'], isTrue);
      final chat = states.singleWhere((s) => s.ability == ProviderAbility.chat);
      expect(chat.executable, isTrue);
    });

    test('chat default comes only from provider_instances.is_default', () {
      final first = _createOpencodeGo(repo, instances, 'Go', makeDefault: true);
      expect(abilities.chatDefault()?.id, first.id);
    });
  });

  group('chat off switch', () {
    test('turning chat off on a non-default keeps the default untouched', () {
      final primary = _createOpencodeGo(repo, instances, 'Primary', makeDefault: true);
      final other = _createOpencodeGo(repo, instances, 'Other');

      final result = abilities.setAbilityEnabled(
        instance: repo.findById(other.id)!,
        ability: ProviderAbility.chat,
        enabled: false,
      );

      expect(result.chatUnassigned, isFalse);
      expect(abilities.chatEnabled(other.id), isFalse);
      expect(abilities.chatDefault()?.id, primary.id);
      expect(
        () => abilities.assertChatEnabled(repo.findById(other.id)!),
        throwsA(
          isA<ProviderAbilityException>().having(
            (e) => e.code,
            'code',
            'chat_disabled',
          ),
        ),
      );
    });

    test('turning off the chat default without a replacement leaves chat unassigned', () {
      final primary = _createOpencodeGo(repo, instances, 'Primary', makeDefault: true);
      final other = _createOpencodeGo(repo, instances, 'Other');

      final result = abilities.setAbilityEnabled(
        instance: repo.findById(primary.id)!,
        ability: ProviderAbility.chat,
        enabled: false,
      );

      expect(result.chatUnassigned, isTrue);
      expect(repo.findDefault(), isNull);
      expect(repo.findById(other.id)!.isDefault, isFalse);
      expect(abilities.chatEnabled(other.id), isTrue);
    });

    test('turning off the chat default with a replacement moves chat to it', () {
      final primary = _createOpencodeGo(repo, instances, 'Primary', makeDefault: true);
      final replacement = _createOpencodeGo(repo, instances, 'Replacement');

      final result = abilities.setAbilityEnabled(
        instance: repo.findById(primary.id)!,
        ability: ProviderAbility.chat,
        enabled: false,
        replacementInstanceId: replacement.id,
      );

      expect(result.chatUnassigned, isFalse);
      expect(abilities.chatEnabled(primary.id), isFalse);
      expect(repo.findDefault()?.id, replacement.id);
    });

    test('an unusable replacement is refused and changes nothing', () {
      final primary = _createOpencodeGo(repo, instances, 'Primary', makeDefault: true);
      final chatOff = _createOpencodeGo(repo, instances, 'Off');
      abilities.setAbilityEnabled(
        instance: repo.findById(chatOff.id)!,
        ability: ProviderAbility.chat,
        enabled: false,
      );

      for (final bad in [primary.id, chatOff.id, 'missing-id']) {
        expect(
          () => abilities.setAbilityEnabled(
            instance: repo.findById(primary.id)!,
            ability: ProviderAbility.chat,
            enabled: false,
            replacementInstanceId: bad,
          ),
          throwsA(isA<ProviderAbilityException>()),
          reason: bad,
        );
        expect(abilities.chatEnabled(primary.id), isTrue, reason: bad);
        expect(repo.findDefault()?.id, primary.id, reason: bad);
      }
    });

    test('a disconnected replacement is refused and keeps the old default', () {
      final primary = _createOpencodeGo(repo, instances, 'Primary', makeDefault: true);
      final replacement = _createOpencodeGo(repo, instances, 'Replacement', ready: false);
      expect(replacement.status, InstanceStatus.draft);

      expect(
        () => abilities.setAbilityEnabled(
          instance: repo.findById(primary.id)!,
          ability: ProviderAbility.chat,
          enabled: false,
          replacementInstanceId: replacement.id,
        ),
        throwsA(
          isA<ProviderAbilityException>().having(
            (e) => e.code,
            'code',
            'replacement_not_ready',
          ),
        ),
      );
      expect(abilities.chatEnabled(primary.id), isTrue);
      expect(repo.findDefault()?.id, primary.id);
      expect(repo.findById(replacement.id)!.isDefault, isFalse);
    });

    test('a ready-row replacement the runtime cannot run is refused', () {
      // Row says ready, runtime says no: no credential is stored for the
      // replacement, so the shared readiness decision rejects it even
      // though its stored status is ready.
      final readiness = ProviderReadinessService(
        repo,
        MemoryProviderSecretStore(),
      );
      final abilitiesWithReadiness = ProviderAbilityService(
        repo,
        chatRunnable: (instance) =>
            readiness.runtimeReadinessOf(instance).runtimeReady,
      );
      final primary = _createOpencodeGo(
        repo,
        instances,
        'Primary',
        makeDefault: true,
      );
      final replacement = _createOpencodeGo(repo, instances, 'Replacement');
      expect(replacement.status, InstanceStatus.ready);
      expect(
        readiness.runtimeReadinessOf(replacement).runtimeReady,
        isFalse,
      );

      expect(
        () => abilitiesWithReadiness.setAbilityEnabled(
          instance: repo.findById(primary.id)!,
          ability: ProviderAbility.chat,
          enabled: false,
          replacementInstanceId: replacement.id,
        ),
        throwsA(
          isA<ProviderAbilityException>().having(
            (e) => e.code,
            'code',
            'replacement_not_ready',
          ),
        ),
      );
      expect(abilitiesWithReadiness.chatEnabled(primary.id), isTrue);
      expect(repo.findDefault()?.id, primary.id);
      expect(repo.findById(replacement.id)!.isDefault, isFalse);
    });

    test('turning chat back on removes the opt-out row', () {
      final instance = _createOpencodeGo(repo, instances, 'Go', makeDefault: true);
      abilities.setAbilityEnabled(
        instance: repo.findById(instance.id)!,
        ability: ProviderAbility.chat,
        enabled: false,
      );
      expect(
        ProviderCapabilitySettingsRepository(repo.db)
            .readFor(instance.id)
            .containsKey(ProviderAbility.chat),
        isTrue,
      );

      abilities.setAbilityEnabled(
        instance: repo.findById(instance.id)!,
        ability: ProviderAbility.chat,
        enabled: true,
      );
      expect(abilities.chatEnabled(instance.id), isTrue);
      expect(
        ProviderCapabilitySettingsRepository(repo.db).readFor(instance.id),
        isEmpty,
      );
    });

    test('a chat-off connection keeps its other abilities and its row', () {
      final instance = _createOpencodeGo(repo, instances, 'Go', makeDefault: true);
      final settings = ProviderCapabilitySettingsRepository(repo.db);
      settings.upsert(
        instanceId: instance.id,
        ability: ProviderAbility.transcription,
        enabled: true,
        defaultModel: 'whisper-large',
        isDefault: true,
      );

      abilities.setAbilityEnabled(
        instance: repo.findById(instance.id)!,
        ability: ProviderAbility.chat,
        enabled: false,
      );

      final stored = settings.readFor(instance.id);
      expect(stored.containsKey(ProviderAbility.chat), isTrue);
      expect(stored[ProviderAbility.transcription]?.enabled, isTrue);
      expect(stored[ProviderAbility.transcription]?.isDefault, isTrue);
      expect(repo.findById(instance.id), isNotNull);
      expect(repo.findById(instance.id)!.status, InstanceStatus.ready);
    });
  });

  group('chat off is one atomic write', () {
    test('a failed default clear leaves no chat-off capability row', () {
      final instance = _createOpencodeGo(repo, instances, 'Go', makeDefault: true);
      repo.db.execute('''
        CREATE TRIGGER block_default_clear
        BEFORE UPDATE OF is_default ON provider_instances
        WHEN NEW.is_default = 0
        BEGIN
          SELECT RAISE(ABORT, 'default clear blocked');
        END;
      ''');

      expect(
        () => abilities.setAbilityEnabled(
          instance: repo.findById(instance.id)!,
          ability: ProviderAbility.chat,
          enabled: false,
        ),
        throwsA(isA<SqliteException>()),
      );

      expect(abilities.chatEnabled(instance.id), isTrue);
      expect(abilities.chatDefault()?.id, instance.id);
      expect(
        ProviderCapabilitySettingsRepository(repo.db).readFor(instance.id),
        isEmpty,
      );
    });
  });

  group('refusals and defaults', () {
    test('an invalid replacement is a typed refusal with no partial write', () {
      final instance = _createOpencodeGo(repo, instances, 'Go', makeDefault: true);
      expect(
        () => abilities.setAbilityEnabled(
          instance: repo.findById(instance.id)!,
          ability: ProviderAbility.chat,
          enabled: false,
          replacementInstanceId: instance.id,
        ),
        throwsA(
          isA<ProviderAbilityException>().having(
            (e) => e.code,
            'code',
            'invalid_replacement',
          ),
        ),
      );
      final before = ProviderCapabilitySettingsRepository(repo.db).readAll();
      expect(() => resolveRequestedAbility('telepathy'), throwsA(isA<ProviderAbilityException>()));
      expect(
        ProviderCapabilitySettingsRepository(repo.db).readAll(),
        before,
      );
      expect(repo.findDefault()?.id, instance.id);
    });

    test('an undeclared or unexecutable ability cannot be switched', () {
      final instance = _createOpencodeGo(repo, instances, 'Go');
      expect(
        () => abilities.setAbilityEnabled(
          instance: repo.findById(instance.id)!,
          ability: ProviderAbility.transcription,
          enabled: true,
        ),
        throwsA(
          isA<ProviderAbilityException>().having(
            (e) => e.code,
            'code',
            'ability_not_declared',
          ),
        ),
      );
      expect(
        () => abilities.setAbilityEnabled(
          instance: repo.findById(instance.id)!,
          ability: ProviderAbility.decisions,
          enabled: true,
        ),
        throwsA(
          isA<ProviderAbilityException>().having(
            (e) => e.code,
            'code',
            'ability_not_executable',
          ),
        ),
      );
    });

    test('one default per non-chat ability in the record and none stale', () {
      const declaration = ProviderProfile(
        name: 'probe',
        abilities: [ProviderAbility.chat, ProviderAbility.transcription],
      );
      final a = _createOpencodeGo(repo, instances, 'A').withRouteTemplate(declaration);
      final b = _createOpencodeGo(repo, instances, 'B').withRouteTemplate(declaration);
      final settings = ProviderCapabilitySettingsRepository(repo.db);

      // The service refuses a default for an ability with no execution path.
      expect(
        () => abilities.setAbilityDefault(
          instance: a,
          ability: ProviderAbility.transcription,
          model: 'whisper-large',
        ),
        throwsA(
          isA<ProviderAbilityException>().having(
            (e) => e.code,
            'code',
            'ability_not_executable',
          ),
        ),
      );
      expect(settings.readAll(), isEmpty);

      // The record's own partial unique index keeps one default per ability.
      settings.setAbilityDefault(
        instanceId: a.id,
        ability: ProviderAbility.transcription,
        model: 'whisper-large',
      );
      settings.setAbilityDefault(
        instanceId: b.id,
        ability: ProviderAbility.transcription,
        model: 'whisper-large',
      );
      final defaults = settings
          .readAll()
          .values
          .where((m) => m[ProviderAbility.transcription]?.isDefault ?? false)
          .length;
      expect(defaults, 1);
      expect(
        settings.readFor(b.id)[ProviderAbility.transcription]?.isDefault,
        isTrue,
      );
      expect(
        settings.readFor(a.id)[ProviderAbility.transcription]?.isDefault,
        isFalse,
      );
    });

    test('deleting an instance cascades its rows with no orphan', () {
      final a = _createOpencodeGo(repo, instances, 'A');
      final settings = ProviderCapabilitySettingsRepository(repo.db);
      abilities.setAbilityEnabled(
        instance: a,
        ability: ProviderAbility.chat,
        enabled: false,
      );
      settings.setAbilityDefault(
        instanceId: a.id,
        ability: ProviderAbility.transcription,
        model: 'whisper-large',
      );

      repo.delete(a.id);

      final rows = repo.db.select(
        'SELECT * FROM provider_capability_settings WHERE instance_id = ?',
        [a.id],
      );
      expect(rows, isEmpty);
    });

    test('a database row naming a newer unknown ability is ignored on read', () {
      final instance = _createOpencodeGo(repo, instances, 'Go');
      repo.db.execute(
        'INSERT INTO provider_capability_settings '
        '(instance_id, ability, enabled, default_model, is_default) '
        'VALUES (?, ?, 0, NULL, 0)',
        [instance.id, 'future_ability'],
      );
      expect(
        ProviderCapabilitySettingsRepository(repo.db).readFor(instance.id),
        isEmpty,
      );
      expect(abilities.chatEnabled(instance.id), isTrue);
    });

    test('the schema refuses a chat default flag', () {
      final instance = _createOpencodeGo(repo, instances, 'Go');
      expect(
        () => repo.db.execute(
          'INSERT INTO provider_capability_settings '
          '(instance_id, ability, enabled, default_model, is_default) '
          'VALUES (?, ?, 1, NULL, 1)',
          [instance.id, ProviderAbility.chat.wireName],
        ),
        throwsA(isA<SqliteException>()),
      );
    });
  });

  // Task 1277: a transcription-only template (Deepgram) must never enter
  // any chat walk — chatEnabled, the chat default, readiness, or failover
  // candidate selection all read through chatEnabled/chatDefault.
  group('transcription-only template (1277)', () {
    ProviderInstance createDeepgram({bool makeDefault = false}) {
      return instances.create(
        templateId: 'deepgram',
        displayName: 'Deepgram',
        authMethod: ProviderAuthMethod.apiKey,
        makeDefault: makeDefault,
      );
    }

    test('declares transcription and read-aloud, never chat', () {
      final instance = createDeepgram();
      final states = abilities.statesFor(instance);

      expect(states.map((s) => s.ability).toList(), [
        ProviderAbility.transcription,
        ProviderAbility.readAloud,
      ]);
      expect(states.first.wire, 'streaming');
      expect(states.last.wire, 'cloud');
      expect(states.last.executable, isTrue);
      expect(instance.template!.declaresChat, isFalse);
      expect(instance.template!.supportsModelFetch, isFalse);
    });

    test('never chat-enabled, never the chat default, even when asked', () {
      final instance = createDeepgram(makeDefault: true);

      expect(instance.isDefault, isFalse);
      expect(repo.findDefault(), isNull);
      expect(abilities.chatEnabled(instance.id), isFalse);
      expect(abilities.chatDefault(), isNull);
      expect(
        () => instances.setDefault(instance.id),
        throwsStateError,
      );
    });

    test('a chat model cannot be stored on it', () {
      final instance = createDeepgram();

      expect(
        () => instances.create(
          templateId: 'deepgram',
          displayName: 'Second',
          authMethod: ProviderAuthMethod.apiKey,
          defaultModel: 'nova-3',
        ),
        throwsArgumentError,
      );
      expect(
        () => instances.updateMetadata(instance.id, defaultModel: 'nova-3'),
        throwsA(
          isA<ProviderAbilityException>().having(
            (e) => e.code,
            'code',
            'model_not_chat',
          ),
        ),
      );
    });

    test('first start with only Deepgram still has no chat provider', () {
      final instance = createDeepgram();
      instances.markReady(instance.id);

      final readiness = ProviderReadinessService(
        repo,
        MemoryProviderSecretStore(),
      ).setupStatus();

      expect(readiness.hasProvider, isFalse);
      expect(readiness.runtimeReady, isFalse);
      expect(
        ProviderReadinessService.newConversationRoute(repo),
        isNull,
      );
    });

    test('a verified transcription-only key reconciles to ready', () {
      final instance = createDeepgram();

      instances.markReadyIfComplete(instance.id);
      expect(repo.findById(instance.id)!.status, InstanceStatus.ready);

      instances.reconcileStatus(instance.id);
      expect(repo.findById(instance.id)!.status, InstanceStatus.ready);
    });
  });
}
