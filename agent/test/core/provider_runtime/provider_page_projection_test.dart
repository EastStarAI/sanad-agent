// Plan 746b G1: the one read projection behind the Models and Providers page.

import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/provider_runtime/provider_abilities.dart';
import 'package:sanad_agent/core/provider_runtime/provider_ability_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_capability_settings_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_page_projection.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:test/test.dart';

class _CountingRepository extends ProviderInstanceRepository {
  _CountingRepository(super.db) : super.fromDatabase();

  int findAllCalls = 0;

  @override
  List<ProviderInstance> findAll() {
    findAllCalls++;
    return super.findAll();
  }
}

class _CountingSettings extends ProviderCapabilitySettingsRepository {
  _CountingSettings(super.db);

  int reads = 0;

  @override
  Map<ProviderAbility, ProviderCapabilitySetting> readFor(String instanceId) {
    reads++;
    return super.readFor(instanceId);
  }

  @override
  Map<String, Map<ProviderAbility, ProviderCapabilitySetting>> readAll() {
    reads++;
    return super.readAll();
  }
}

ProviderInstanceService _instances(ProviderInstanceRepository repo) =>
    ProviderInstanceService(repo);

ProviderInstance _create(
  ProviderInstanceRepository repo,
  ProviderInstanceService service, {
  required String templateId,
  required String name,
  String? defaultModel,
  String? baseUrl,
  String? protocol,
  bool makeDefault = false,
}) {
  final created = service.create(
    templateId: templateId,
    displayName: name,
    authMethod: ProviderAuthMethod.apiKey,
    protocol: protocol,
    baseUrl: baseUrl,
    defaultModel: defaultModel,
    makeDefault: makeDefault,
  );
  service.markReady(created.id);
  return repo.findById(created.id)!;
}

Map<String, dynamic> _dictation({
  int installed = 0,
  String? selectedId,
  bool? enabled,
  bool? supported,
  bool? ready,
  String? reason,
  Map<String, dynamic>? source,
}) => {
  'selected_model_id': selectedId,
  'source': ?source,
  'enabled': ?enabled,
  'supported': ?supported,
  'ready': ?ready,
  'reason': ?reason,
  'models': [
    for (var i = 0; i < installed; i++)
      {
        'id': i == 0 ? 'egy-whisper-turbo-ggml-q8' : 'model-$i',
        'name': i == 0 ? 'Egyptian Whisper Turbo Q8' : 'Model $i',
        'installed': true,
      },
    {'id': 'not-installed', 'name': 'Not installed', 'installed': false},
  ],
};

void main() {
  late ProviderInstanceRepository repo;
  late ProviderInstanceService instances;
  late ProviderAbilityService abilities;

  setUp(() {
    repo = ProviderInstanceRepository.inMemory();
    instances = _instances(repo);
    abilities = ProviderAbilityService(repo);
  });

  ProviderPageProjection projection({
    Config? config,
    Map<String, dynamic>? dictation,
    Map<String, dynamic>? readAloud,
    bool localReadAloudOffered = false,
  }) => ProviderPageProjection(
    repository: repo,
    abilities: abilities,
    config: config,
    dictationSnapshot: dictation,
    readAloudSnapshot: readAloud,
    localReadAloudOffered: localReadAloudOffered,
  );

  test(
    'answers tasks, providers, the Sanad row, chat-off and search name only',
    () {
      final go = _create(
        repo,
        instances,
        templateId: 'opencode-go',
        name: 'OpenCode Go',
        defaultModel: 'kimi-k2.7-code',
        makeDefault: true,
      );
      final ollama = _create(
        repo,
        instances,
        templateId: 'ollama',
        name: 'Ollama',
      );
      final page = projection(
        config: Config(
          environment: {
            'WEB_SEARCH_PROVIDER': 'serper',
            'SERPER_API_KEY': 'super-secret-serper-key',
          },
        ),
        dictation: _dictation(
          installed: 2,
          selectedId: 'egy-whisper-turbo-ggml-q8',
        ),
      ).build();

      expect(page['chat_off'], isFalse);
      final tasks = (page['tasks'] as List).cast<Map>();
      expect(tasks.map((t) => t['ability']).toList(), [
        'chat',
        'transcription',
        'read_aloud',
        'search',
        'image_generation',
        'realtime',
      ]);
      final chat = tasks.first;
      expect(chat['state'], 'chosen');
      expect(chat['provider_instance_id'], go.id);
      expect(chat['provider_name'], 'OpenCode Go');
      expect(chat['model'], 'kimi-k2.7-code');
      expect(chat['place'], 'cloud');

      final transcription = tasks[1];
      expect(transcription['state'], 'chosen');
      expect(transcription['place'], 'inside_sanad');
      expect(transcription['model_name'], 'Egyptian Whisper Turbo Q8');

      final search = tasks[3];
      expect(search['state'], 'chosen');
      expect(search['provider_name'], 'Serper');
      expect(search['search_provider'], 'serper');
      expect(search['place'], 'cloud');

      for (final ability in ['read_aloud', 'image_generation', 'realtime']) {
        final row = tasks.firstWhere((t) => t['ability'] == ability);
        expect(row['state'], 'not_ready', reason: ability);
        expect(row['executable'], isFalse, reason: ability);
      }

      final providers = (page['providers'] as List).cast<Map>();
      expect(providers.first['kind'], 'built_in');
      expect(providers.first['place'], 'inside_sanad');
      expect(providers.first['installed_models'], 2);
      expect(
        (providers.first['abilities'] as List).single['ability'],
        'transcription',
      );
      final goRow = providers.firstWhere((p) => p['id'] == go.id);
      expect(goRow['place'], 'cloud');
      expect(goRow['state'], 'ready');
      expect(goRow['abilities'].cast<Map>().map((a) => a['ability']), [
        'chat',
        'decisions',
      ]);
      final ollamaRow = providers.firstWhere((p) => p['id'] == ollama.id);
      expect(ollamaRow['place'], 'local');

      final searchBlock = page['search'] as Map;
      expect(searchBlock['provider'], 'serper');
      expect(searchBlock['provider_name'], 'Serper');
      expect(searchBlock['has_key'], isTrue);
      expect(page.toString(), isNot(contains('super-secret-serper-key')));
    },
  );

  test(
    'Sanad row states read aloud from the catalog, not the chosen voice',
    () {
      List<String> sanadAbilities(Map<String, dynamic> page) {
        final providers = (page['providers'] as List).cast<Map>();
        return (providers.first['abilities'] as List)
            .cast<Map>()
            .map((a) => a['ability'] as String)
            .toList();
      }

      // Catalog has a package for this platform (installed or not): the
      // ability is stated beside transcription.
      expect(sanadAbilities(projection(localReadAloudOffered: true).build()), [
        'transcription',
        'read_aloud',
      ]);
      // A chosen cloud voice changes the task row, never Sanad's ability:
      // Sanad can still read aloud locally.
      final cloudChosen = projection(
        localReadAloudOffered: true,
        readAloud: const {
          'provider_id': 'openai-instance',
          'provider_name': 'OpenAI',
          'model': 'tts-1',
          'voice': 'alloy',
          'ready': true,
        },
      ).build();
      expect(sanadAbilities(cloudChosen), ['transcription', 'read_aloud']);
      // Unsupported platform (no catalog package): no read-aloud ability.
      expect(sanadAbilities(projection().build()), ['transcription']);
    },
  );

  test('instance rows carry account, default model and default mark', () {
    final go = _create(
      repo,
      instances,
      templateId: 'opencode-go',
      name: 'OpenCode Go',
      defaultModel: 'deepseek-v4.1-flash',
      makeDefault: true,
    );
    final plain = _create(
      repo,
      instances,
      templateId: 'ollama',
      name: 'Ollama',
    );

    final page = ProviderPageProjection(
      repository: repo,
      abilities: abilities,
      accountIdentities: {
        go.id: (accountLabel: 'work@example.com', accountName: 'Work User'),
      },
    ).build();
    final providers = (page['providers'] as List).cast<Map>();
    final goRow = providers.firstWhere((p) => p['id'] == go.id);
    expect(goRow['account_label'], 'work@example.com');
    expect(goRow['account_name'], 'Work User');
    expect(goRow['default_model'], 'deepseek-v4.1-flash');
    expect(goRow['is_default'], isTrue);

    // Without an injected identity (older callers) the additive keys stay
    // absent rather than guessed; the instance-owned fields still answer.
    final plainRow = providers.firstWhere((p) => p['id'] == plain.id);
    expect(plainRow.containsKey('account_label'), isFalse);
    expect(plainRow.containsKey('account_name'), isFalse);
    expect(plainRow.containsKey('default_model'), isFalse);
    expect(plainRow['is_default'], isFalse);
  });

  test('chat off and no default render chat not chosen', () {
    final go = _create(
      repo,
      instances,
      templateId: 'opencode-go',
      name: 'OpenCode Go',
      defaultModel: 'kimi-k2.7-code',
      makeDefault: true,
    );
    abilities.setAbilityEnabled(
      instance: go,
      ability: ProviderAbility.chat,
      enabled: false,
    );

    final page = projection().build();

    expect(page['chat_off'], isTrue);
    final chat = (page['tasks'] as List).cast<Map>().first;
    expect(chat['state'], 'not_chosen');
    expect(chat.containsKey('provider_name'), isFalse);
    final row = (page['providers'] as List).cast<Map>().firstWhere(
      (p) => p['kind'] == 'instance',
    );
    expect(row['chat_enabled'], isFalse);
  });

  test('no default renders chat not chosen and absent chat off', () {
    _create(repo, instances, templateId: 'ollama', name: 'Ollama');
    final page = projection().build();
    expect(page['chat_off'], isFalse);
    final chat = (page['tasks'] as List).cast<Map>().first;
    expect(chat['state'], 'not_chosen');
  });

  test('transcription is not chosen without an installed selected model', () {
    final page = projection(
      dictation: _dictation(
        installed: 0,
        selectedId: 'not-installed',
        enabled: true,
        supported: true,
        ready: false,
        reason: 'model_not_installed',
      ),
    ).build();
    final transcription = (page['tasks'] as List).cast<Map>()[1];
    expect(transcription['state'], 'not_chosen');
    expect(transcription['executable'], isTrue);
    expect(transcription['place'], 'inside_sanad');
  });

  test(
    'transcription stays unassigned when dictation is ready with no selected model',
    () {
      _create(repo, instances, templateId: 'openai', name: 'OpenAI Work');
      final page = projection(
        dictation: _dictation(
          installed: 1,
          enabled: true,
          supported: true,
          ready: true,
        ),
      ).build();
      final transcription = (page['tasks'] as List).cast<Map>()[1];
      expect(transcription['state'], 'not_chosen');
      expect(transcription['executable'], isTrue);
      expect(transcription.containsKey('reason'), isFalse);
    },
  );

  test('transcription reports the Agent reason when dictation cannot run', () {
    final cases = [
      {
        'enabled': false,
        'supported': true,
        'ready': false,
        'reason': 'dictation_disabled',
      },
      {
        'enabled': true,
        'supported': false,
        'ready': false,
        'reason': 'unsupported_platform',
      },
      {
        'enabled': true,
        'supported': true,
        'ready': false,
        'reason': 'dictation_unavailable',
      },
      {
        'enabled': true,
        'supported': true,
        'ready': false,
        'reason': 'native_runtime_missing',
      },
    ];
    for (final fixture in cases) {
      final page = projection(
        dictation: _dictation(
          installed: 1,
          selectedId: 'egy-whisper-turbo-ggml-q8',
          enabled: fixture['enabled'] as bool,
          supported: fixture['supported'] as bool,
          ready: fixture['ready'] as bool,
          reason: fixture['reason'] as String,
        ),
      ).build();
      final transcription = (page['tasks'] as List).cast<Map>()[1];
      expect(transcription['state'], 'not_ready', reason: '$fixture');
      expect(transcription['executable'], isFalse, reason: '$fixture');
      expect(transcription['reason'], fixture['reason'], reason: '$fixture');
      expect(transcription.containsKey('model_id'), isFalse);
    }
  });

  test(
    'custom routes take their place from route evidence and unresolved stays unknown',
    () {
      final hosted = _create(
        repo,
        instances,
        templateId: kCustomProviderTemplateId,
        name: 'Hosted Custom',
        protocol: ProviderProtocol.openaiCompatible,
        baseUrl: 'https://models.example.com/v1',
        defaultModel: 'custom-model',
        makeDefault: true,
      );
      final loopback = _create(
        repo,
        instances,
        templateId: kCustomProviderTemplateId,
        name: 'Loopback Custom',
        protocol: ProviderProtocol.openaiCompatible,
        baseUrl: 'http://127.0.0.1:8080/v1',
        defaultModel: 'local-model',
      );
      repo.createInstance(
        ProviderInstance(
          id: 'unresolved',
          templateId: 'mystery-template',
          displayName: 'Mystery',
          protocol: ProviderProtocol.openaiCompatible,
          authMethod: ProviderAuthMethod.apiKey,
          createdAt: DateTime.utc(2026, 1, 1),
          updatedAt: DateTime.utc(2026, 1, 1),
        ),
      );

      final page = projection().build();
      final providers = (page['providers'] as List).cast<Map>();
      final hostedRow = providers.firstWhere((p) => p['id'] == hosted.id);
      final loopbackRow = providers.firstWhere((p) => p['id'] == loopback.id);
      final unresolvedRow = providers.firstWhere(
        (p) => p['id'] == 'unresolved',
      );
      expect(hostedRow['place'], 'cloud');
      expect(loopbackRow['place'], 'local');
      expect(unresolvedRow['place'], isNull);

      final chat = (page['tasks'] as List).cast<Map>().first;
      expect(chat['place'], 'cloud');
    },
  );

  test(
    'projection reuses supplied instances and ability states without extra reads',
    () {
      final go = _create(
        repo,
        instances,
        templateId: 'opencode-go',
        name: 'OpenCode Go',
        defaultModel: 'kimi-k2.7-code',
        makeDefault: true,
      );
      final list = [go];
      final settings = _CountingSettings(repo.db);
      final countingAbilities = ProviderAbilityService(
        repo,
        settings: settings,
      );
      final states = countingAbilities.statesForAll(list);
      expect(settings.reads, 1);
      final countingRepo = _CountingRepository(repo.db);
      final page = ProviderPageProjection(
        repository: countingRepo,
        abilities: countingAbilities,
        instances: list,
        abilityStates: states,
      ).build();
      expect(countingRepo.findAllCalls, 0);
      expect(settings.reads, 1);
      final row = (page['providers'] as List).cast<Map>().firstWhere(
        (p) => p['id'] == go.id,
      );
      expect(row['chat_enabled'], isTrue);
      expect((row['abilities'] as List).map((a) => (a as Map)['ability']), [
        'chat',
        'decisions',
      ]);
    },
  );

  test('decisions row appears only when Sanad uses a decisions model', () {
    final go = _create(
      repo,
      instances,
      templateId: 'opencode-go',
      name: 'OpenCode Go',
      makeDefault: true,
    );
    expect(
      (projection().build()['tasks'] as List).cast<Map>().where(
        (t) => t['ability'] == 'decisions',
      ),
      isEmpty,
    );

    // Only user choices are persisted; this is the shape a decisions use adds.
    ProviderCapabilitySettingsRepository(repo.db).setAbilityDefault(
      instanceId: go.id,
      ability: ProviderAbility.decisions,
      model: 'decision-model-1',
    );
    final decisions = (projection().build()['tasks'] as List).cast<Map>().where(
      (t) => t['ability'] == 'decisions',
    );
    expect(decisions, hasLength(1));
    expect(decisions.single['state'], 'chosen');
    expect(decisions.single['model'], 'decision-model-1');
    expect(decisions.single['executable'], isFalse);
  });

  test('an unknown search provider is not claimed', () {
    final page = projection(
      config: Config(environment: {'WEB_SEARCH_PROVIDER': 'brave'}),
    ).build();
    final search = (page['tasks'] as List).cast<Map>().firstWhere(
      (t) => t['ability'] == 'search',
    );
    expect(search['state'], 'not_ready');
    expect(search['executable'], isFalse);
    final block = page['search'] as Map;
    expect(block['provider_name'], isNull);
  });

  test('building the projection writes nothing', () {
    final go = _create(
      repo,
      instances,
      templateId: 'opencode-go',
      name: 'OpenCode Go',
      defaultModel: 'kimi-k2.7-code',
      makeDefault: true,
    );
    String dump() {
      final instanceRows = repo.db.select(
        'SELECT id, template_id, display_name, default_model, status, is_default FROM provider_instances ORDER BY id',
      );
      final abilityRows = repo.db.select(
        'SELECT instance_id, ability, enabled, default_model, is_default FROM provider_capability_settings ORDER BY instance_id, ability',
      );
      return '$instanceRows|$abilityRows';
    }

    final before = dump();
    final page = projection(
      dictation: _dictation(
        installed: 1,
        selectedId: 'egy-whisper-turbo-ggml-q8',
      ),
    ).build();
    expect(page['tasks'], isNotEmpty);
    expect(dump(), before);
    expect(repo.findById(go.id)!.isDefault, isTrue);
    expect(
      repo.db
          .select('SELECT COUNT(*) AS c FROM provider_capability_settings')
          .first['c'],
      0,
    );
  });

  // Task 1277: a transcription-only instance projects as its own row with
  // chat disabled; it never becomes the chat task's provider.
  test('a Deepgram row is transcription-only and never the chat task', () {
    final deepgram = _create(
      repo,
      instances,
      templateId: 'deepgram',
      name: 'Deepgram',
    );
    // Even a stored default model / default flag never reaches its row.
    repo.db.execute(
      'UPDATE provider_instances SET default_model = ?, is_default = 1 WHERE id = ?',
      ['nova-3', deepgram.id],
    );

    final page = projection(dictation: _dictation()).build();

    final row = (page['providers'] as List).singleWhere(
      (entry) => entry['template_id'] == 'deepgram',
    );
    expect(row['chat_enabled'], isFalse);
    expect(row['is_default'], isFalse);
    expect(row['default_model'], isNull);
    expect(row['abilities'], [
      {
        'ability': 'transcription',
        'enabled': true,
        'default_model': null,
        'is_default': false,
        // Card 801: a streaming transcription row is executable.
        'executable': true,
        'wire': 'streaming',
      },
      // Task 1394: the speech ability is added beside transcription.
      {
        'ability': 'read_aloud',
        'enabled': true,
        'default_model': null,
        'is_default': false,
        'executable': true,
        'wire': 'cloud',
      },
    ]);
    final chatTask = (page['tasks'] as List).singleWhere(
      (task) => task['ability'] == 'chat',
    );
    expect(chatTask['state'], 'not_chosen');
    expect(chatTask['provider_instance_id'], isNull);
  });

  // Review 1281 point 3: the dictation settings own the current source. When
  // its snapshot says cloud, the transcription task names that connection
  // (real `transcriptionSourceProjection` shape), never the local model.
  test('the transcription task names the cloud source, both directions', () {
    final groq = _create(repo, instances, templateId: 'groq', name: 'Groq');
    final deepgram = _create(
      repo,
      instances,
      templateId: 'deepgram',
      name: 'Deepgram',
    );
    Map<String, dynamic> cloud(ProviderInstance inst, String mode) => {
      'source': 'cloud',
      'provider_id': inst.id,
      'provider_name': inst.displayName,
      'place': 'cloud',
      'mode': mode,
      'language': 'ar',
    };
    Map<String, dynamic> taskFor(Map<String, dynamic> dictation) {
      final page = projection(dictation: dictation).build();
      return (page['tasks'] as List).singleWhere(
            (task) => task['ability'] == 'transcription',
          )
          as Map<String, dynamic>;
    }

    final withLocal = _dictation(
      installed: 1,
      selectedId: 'egy-whisper-turbo-ggml-q8',
    );
    final groqTask = taskFor({...withLocal, 'source': cloud(groq, 'batch')});
    expect(groqTask['state'], 'chosen');
    expect(groqTask['provider_instance_id'], groq.id);
    expect(groqTask['provider_name'], 'Groq');

    final deepgramTask = taskFor({
      ...withLocal,
      'source': cloud(deepgram, 'streaming'),
    });
    expect(deepgramTask['state'], 'chosen');
    expect(deepgramTask['provider_instance_id'], deepgram.id);
    expect(deepgramTask['provider_name'], 'Deepgram');
  });

  test(
    'the read_aloud task reports the chosen voice, model, provider and readiness',
    () {
      final gemini = _create(
        repo,
        instances,
        templateId: 'gemini',
        name: 'Gemini',
      );
      Map<String, dynamic> readAloudTask(Map<String, dynamic> snapshot) {
        final page = ProviderPageProjection(
          repository: repo,
          abilities: abilities,
          readAloudSnapshot: snapshot,
        ).build();
        return (page['tasks'] as List).singleWhere(
              (task) => task['ability'] == 'read_aloud',
            )
            as Map<String, dynamic>;
      }

      final cloud = readAloudTask({
        'provider_id': gemini.id,
        'provider_name': 'Gemini',
        'model': 'gemini-3.8-flash-lite-tts',
        'model_name': 'Gemini 3.8 Flash-Lite TTS',
        'voice': 'Kore',
        'voice_name': 'Kore',
        'ready': true,
      });
      expect(cloud['state'], 'chosen');
      expect(cloud['executable'], isTrue);
      expect(cloud['provider_instance_id'], gemini.id);
      expect(cloud['provider_name'], 'Gemini');
      expect(cloud['model'], 'gemini-3.8-flash-lite-tts');
      expect(cloud['voice'], 'Kore');
      expect(cloud['ready'], isTrue);
      expect(cloud.containsKey('source'), isFalse);
      expect(cloud.containsKey('place'), isFalse);
      expect(cloud.containsKey('provider_kind'), isFalse);

      final local = readAloudTask({
        'provider_id': 'local',
        'model': 'eghelper',
        'model_name': 'Egyptian Arabic',
        'voice': 'female',
        'ready': false,
        'reason': 'not_installed',
      });
      expect(local['state'], 'not_ready');
      expect(local['executable'], isTrue);
      expect(local.containsKey('provider_instance_id'), isFalse);
      expect(local.containsKey('provider_kind'), isFalse);
      expect(local.containsKey('place'), isFalse);
      expect(local['model'], 'eghelper');
      expect(local['voice'], 'female');
      expect(local['ready'], isFalse);
      expect(local['reason'], 'not_installed');
    },
  );
}
