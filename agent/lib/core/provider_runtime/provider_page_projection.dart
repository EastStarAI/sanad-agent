import 'provider_abilities.dart';
import 'provider_ability_service.dart';
import 'provider_instance.dart';
import 'provider_instance_repository.dart';
import 'provider_protocol_constants.dart';
import '../config.dart';

/// Plan 746b G1: the one read projection behind the Models and Providers page.
///
/// One pure read answers the task rows, the provider rows (with the built-in
/// Sanad row first), the chat-off state and the search row's current provider
/// (never a key). It writes nothing: no row, setting, default or credential is
/// created or repaired here.
class ProviderPageProjection {
  ProviderPageProjection({
    required ProviderInstanceRepository repository,
    required ProviderAbilityService abilities,
    Config? config,
    Map<String, dynamic>? dictationSnapshot,
  }) : _repository = repository,
       _abilities = abilities,
       _config = config,
       _dictation = dictationSnapshot;

  final ProviderInstanceRepository _repository;
  final ProviderAbilityService _abilities;
  final Config? _config;
  final Map<String, dynamic>? _dictation;

  /// Templates whose models run on a local server on this device.
  static const Set<String> localServerTemplates = {
    'ollama',
    'lm-studio',
    'llama-cpp',
    kCustomProviderTemplateId,
  };

  static const Map<String, String> _searchProviderNames = {
    'ddg': 'DuckDuckGo',
    'serper': 'Serper',
  };

  Map<String, dynamic> build() {
    final instances = _repository.findAll();
    final chatDefault = _abilities.chatDefault();
    final chatOff =
        chatDefault == null &&
        instances.any((instance) => !_abilities.chatEnabled(instance.id));

    final tasks = <Map<String, dynamic>>[
      _chatTask(chatDefault),
      _transcriptionTask(),
      {
        'ability': ProviderAbility.readAloud.wireName,
        'state': 'not_ready',
        'executable': false,
      },
      _searchTask(),
      {
        'ability': ProviderAbility.imageGeneration.wireName,
        'state': 'not_ready',
        'executable': false,
      },
      const {
        'ability': 'realtime',
        'state': 'not_ready',
        'executable': false,
      },
      ..._decisionsTask(instances),
    ];

    final searchProvider = _searchProvider();
    final hasSearchProvider = _searchProviderNames.containsKey(searchProvider);

    return {
      'chat_off': chatOff,
      'tasks': tasks,
      'providers': [
        _sanadProviderRow(),
        for (final instance in instances) _instanceProviderRow(instance),
      ],
      'search': {
        'provider': searchProvider,
        'provider_name': hasSearchProvider
            ? _searchProviderNames[searchProvider]
            : null,
        'has_key': _config?.serperApiKey.isNotEmpty ?? false,
      },
    };
  }

  Map<String, dynamic> _chatTask(ProviderInstance? chatDefault) {
    if (chatDefault == null) {
      return const {
        'ability': 'chat',
        'state': 'not_chosen',
        'executable': true,
      };
    }
    final model = chatDefault.defaultModel?.trim();
    return {
      'ability': 'chat',
      'state': 'chosen',
      'executable': true,
      'provider_instance_id': chatDefault.id,
      'provider_name': chatDefault.displayName,
      'place': placeOf(chatDefault),
      'model': (model == null || model.isEmpty) ? null : model,
    };
  }

  Map<String, dynamic> _transcriptionTask() {
    final selectedId = _dictation?['selected_model_id']?.toString();
    final rows = _dictationRows();
    Map<String, dynamic>? selected;
    if (selectedId != null && selectedId.isNotEmpty) {
      for (final row in rows) {
        if (row['id']?.toString() == selectedId && row['installed'] == true) {
          selected = row;
          break;
        }
      }
    }
    if (selected == null) {
      return {
        'ability': 'transcription',
        'state': 'not_chosen',
        'executable': true,
        'provider_kind': 'sanad',
        'place': ProviderPlace.insideSanad.wireName,
      };
    }
    return {
      'ability': 'transcription',
      'state': 'chosen',
      'executable': true,
      'provider_kind': 'sanad',
      'place': ProviderPlace.insideSanad.wireName,
      'model_id': selected['id']?.toString(),
      'model_name': selected['name']?.toString(),
      'model_label_code': selected['label_code']?.toString(),
    };
  }

  Map<String, dynamic> _searchTask() {
    final provider = _searchProvider();
    if (!_searchProviderNames.containsKey(provider)) {
      return const {
        'ability': 'search',
        'state': 'not_ready',
        'executable': false,
      };
    }
    return {
      'ability': 'search',
      'state': 'chosen',
      'executable': true,
      'provider_kind': 'search',
      'provider_name': _searchProviderNames[provider],
      'search_provider': provider,
      'has_key': _config?.serperApiKey.isNotEmpty ?? false,
      'place': 'cloud',
    };
  }

  List<Map<String, dynamic>> _decisionsTask(List<ProviderInstance> instances) {
    for (final instance in instances) {
      for (final state in _abilities.statesFor(instance)) {
        if (state.ability != ProviderAbility.decisions ||
            !state.isDefault ||
            state.defaultModel == null) {
          continue;
        }
        return [
          {
            'ability': 'decisions',
            'state': 'chosen',
            'executable': false,
            'provider_instance_id': instance.id,
            'provider_name': instance.displayName,
            'place': placeOf(instance),
            'model': state.defaultModel,
          },
        ];
      }
    }
    return const [];
  }

  Map<String, dynamic> _sanadProviderRow() {
    final installed = _dictationRows()
        .where((row) => row['installed'] == true)
        .length;
    return {
      'id': 'sanad',
      'kind': 'built_in',
      'name': 'Sanad',
      'place': ProviderPlace.insideSanad.wireName,
      'state': 'ready',
      'installed_models': installed,
      'abilities': [
        {
          'ability': ProviderAbility.transcription.wireName,
          'enabled': true,
          'executable': true,
        },
      ],
    };
  }

  Map<String, dynamic> _instanceProviderRow(ProviderInstance instance) => {
    'id': instance.id,
    'kind': 'instance',
    'name': instance.displayName,
    'template_id': instance.templateId,
    'place': placeOf(instance),
    'state': instance.status,
    'chat_enabled': _abilities.chatEnabled(instance.id),
    'abilities': _abilities
        .statesFor(instance)
        .map((state) => state.toMap())
        .toList(),
  };

  String placeOf(ProviderInstance instance) {
    if (localServerTemplates.contains(instance.templateId)) {
      return ProviderPlace.local.wireName;
    }
    return ProviderPlace.cloud.wireName;
  }

  String _searchProvider() {
    final raw = _config?.webSearchProvider.trim().toLowerCase();
    if (raw == null || raw.isEmpty) return 'ddg';
    return raw;
  }

  List<Map<String, dynamic>> _dictationRows() {
    final raw = _dictation?['models'];
    if (raw is! List) return const [];
    return [
      for (final entry in raw)
        if (entry is Map) Map<String, dynamic>.from(entry),
    ];
  }
}
