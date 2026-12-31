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

ProviderInstanceService _instances(ProviderInstanceRepository repo) =>
    ProviderInstanceService(repo);

ProviderInstance _create(
  ProviderInstanceRepository repo,
  ProviderInstanceService service, {
  required String templateId,
  required String name,
  String? defaultModel,
  bool makeDefault = false,
}) {
  final created = service.create(
    templateId: templateId,
    displayName: name,
    authMethod: ProviderAuthMethod.apiKey,
    defaultModel: defaultModel,
    makeDefault: makeDefault,
  );
  service.markReady(created.id);
  return repo.findById(created.id)!;
}

Map<String, dynamic> _dictation({int installed = 0, String? selectedId}) => {
  'selected_model_id': selectedId,
  'models': [
    for (var i = 0; i < installed; i++)
      {
        'id': i == 0 ? 'egy-whisper-turbo-ggml-q8' : 'model-$i',
        'name': i == 0 ? 'Egyptian Whisper Turbo Q8' : 'Model $i',
        'installed': true,
      },
    {
      'id': 'not-installed',
      'name': 'Not installed',
      'installed': false,
    },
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
  }) => ProviderPageProjection(
    repository: repo,
    abilities: abilities,
    config: config,
    dictationSnapshot: dictation,
  );

  test('answers tasks, providers, the Sanad row, chat-off and search name only', () {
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
      dictation: _dictation(installed: 2, selectedId: 'egy-whisper-turbo-ggml-q8'),
    ).build();

    expect(page['chat_off'], isFalse);
    final tasks = (page['tasks'] as List).cast<Map>();
    expect(
      tasks.map((t) => t['ability']).toList(),
      [
        'chat',
        'transcription',
        'read_aloud',
        'search',
        'image_generation',
        'realtime',
      ],
    );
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
    final page = projection(dictation: _dictation(installed: 0)).build();
    final transcription = (page['tasks'] as List).cast<Map>()[1];
    expect(transcription['state'], 'not_chosen');
    expect(transcription['place'], 'inside_sanad');
  });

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
      dictation: _dictation(installed: 1, selectedId: 'egy-whisper-turbo-ggml-q8'),
    ).build();
    expect(page['tasks'], isNotEmpty);
    expect(dump(), before);
    expect(repo.findById(go.id)!.isDefault, isTrue);
    expect(
      repo.db.select('SELECT COUNT(*) AS c FROM provider_capability_settings')
          .first['c'],
      0,
    );
  });
}
