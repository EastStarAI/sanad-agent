import 'image_generation/image_generation_provider.dart';
import 'local_provider_routes.dart';
import 'provider_abilities.dart';
import 'provider_ability_service.dart';
import 'provider_instance.dart';
import 'provider_instance_repository.dart';
import 'serper_search_key.dart';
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
    Map<String, dynamic>? readAloudSnapshot,
    List<ProviderInstance>? instances,
    Map<String, List<ProviderAbilityState>>? abilityStates,
    Map<String, ({String? accountLabel, String? accountName})>
    accountIdentities = const {},
    SerperSearchKey? serperKey,
    ImageGenerationProviderSelection? imageGeneration,
  }) : _repository = repository,
       _abilities = abilities,
       _config = config,
       _dictation = dictationSnapshot,
       _readAloud = readAloudSnapshot,
       _instances = instances,
       _abilityStates = abilityStates,
       _accountIdentities = accountIdentities,
       _serperKey = serperKey,
       _imageGeneration = imageGeneration;

  final ProviderInstanceRepository _repository;
  final ProviderAbilityService _abilities;
  final Config? _config;
  final Map<String, dynamic>? _dictation;
  final Map<String, dynamic>? _readAloud;
  final List<ProviderInstance>? _instances;
  final Map<String, List<ProviderAbilityState>>? _abilityStates;

  /// Account sign-in identity per instance, already read by the caller for
  /// the credential summaries in the same pass; the projection never queries
  /// the credential store itself.
  final Map<String, ({String? accountLabel, String? accountName})>
  _accountIdentities;

  /// Plan 746d: which Serper key search uses; without it only the `.env` key
  /// and the process override are known.
  final SerperSearchKey? _serperKey;

  /// Which connection serves image generation; absent leaves the row as the
  /// pre-selection not-ready placeholders.
  final ImageGenerationProviderSelection? _imageGeneration;
  late final _serper = _serperKey?.resolve();
  bool get _hasSerperKey =>
      (_serper?.key ?? _config?.serperApiKey ?? '').isNotEmpty;

  static const Map<String, String> _searchProviderNames = {
    'ddg': 'DuckDuckGo',
    'serper': 'Serper',
  };

  Map<String, dynamic> build() {
    final instances = _instances ?? _repository.findAll();
    final statesById = _abilityStates ?? _abilities.statesForAll(instances);
    bool chatEnabled(String instanceId) {
      final states = statesById[instanceId];
      if (states == null) return true;
      for (final state in states) {
        if (state.ability == ProviderAbility.chat) return state.enabled;
      }
      // Task 1277: declared abilities without chat (transcription-only)
      // are not chat-enabled; only an absent declaration assumes chat.
      return states.isEmpty;
    }

    ProviderInstance? chatDefault;
    for (final instance in instances) {
      if (instance.isDefault) {
        chatDefault = instance;
        break;
      }
    }
    if (chatDefault != null && !chatEnabled(chatDefault.id)) chatDefault = null;
    final chatOff =
        chatDefault == null &&
        instances.any((instance) => !chatEnabled(instance.id));

    final tasks = <Map<String, dynamic>>[
      _chatTask(chatDefault),
      _transcriptionTask(),
      _readAloudTask(),
      _searchTask(),
      _imageGenerationTask(),
      const {'ability': 'realtime', 'state': 'not_ready', 'executable': false},
      ..._decisionsTask(instances, statesById),
    ];

    final searchProvider = _searchProvider();
    final hasSearchProvider = _searchProviderNames.containsKey(searchProvider);

    return {
      'chat_off': chatOff,
      'tasks': tasks,
      'providers': [
        _sanadProviderRow(),
        for (final instance in instances)
          _instanceProviderRow(instance, statesById[instance.id] ?? const []),
      ],
      'search': {
        'provider': searchProvider,
        'provider_name': hasSearchProvider
            ? _searchProviderName(searchProvider)
            : null,
        'has_key': _hasSerperKey,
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
    final dictation = _dictation;
    if (dictation != null) {
      final reason = dictation['reason']?.toString();
      if (dictation['enabled'] == false) {
        return _transcriptionNotReady(
          reason == null || reason.isEmpty ? 'dictation_disabled' : reason,
        );
      }
      if (dictation['supported'] == false) {
        return _transcriptionNotReady(
          reason == null || reason.isEmpty ? 'unsupported_platform' : reason,
        );
      }
      if (dictation['ready'] == false && reason != 'model_not_installed') {
        return _transcriptionNotReady(
          reason == null || reason.isEmpty ? 'dictation_unavailable' : reason,
        );
      }
    }
    // Review 1281 point 3: the dictation settings own the current source.
    // A cloud choice names its connection, never the installed local model.
    final source = dictation?['source'];
    if (source is Map && source['source'] == 'cloud') {
      final providerId = source['provider_id']?.toString();
      if (providerId != null && providerId.isNotEmpty) {
        return {
          'ability': 'transcription',
          'state': 'chosen',
          'executable': true,
          'provider_instance_id': providerId,
          'provider_name': source['provider_name']?.toString(),
          'place': ProviderPlace.cloud.wireName,
        };
      }
    }
    final selectedId = dictation?['selected_model_id']?.toString();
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

  Map<String, dynamic> _transcriptionNotReady(String reason) => {
    'ability': ProviderAbility.transcription.wireName,
    'state': 'not_ready',
    'executable': false,
    'reason': reason,
  };

  /// The read-aloud row follows the stored choice's state: voice, model,
  /// provider and readiness. Without a snapshot read-aloud is not registered.
  Map<String, dynamic> _readAloudTask() {
    final snapshot = _readAloud;
    if (snapshot == null) {
      return {
        'ability': ProviderAbility.readAloud.wireName,
        'state': 'not_ready',
        'executable': false,
      };
    }
    final ready = snapshot['ready'] == true;
    final reason = snapshot['reason']?.toString();
    return {
      'ability': ProviderAbility.readAloud.wireName,
      'state': ready ? 'chosen' : 'not_ready',
      'executable': true,
      if (snapshot['source'] != null) 'source': snapshot['source'],
      if (snapshot['provider_id'] != null)
        'provider_instance_id': snapshot['provider_id'],
      if (snapshot['provider_name'] != null)
        'provider_name': snapshot['provider_name'],
      if (snapshot['provider_kind'] != null)
        'provider_kind': snapshot['provider_kind'],
      if (snapshot['place'] != null) 'place': snapshot['place'],
      if (snapshot['model'] != null) 'model': snapshot['model'],
      if (snapshot['model_name'] != null) 'model_name': snapshot['model_name'],
      if (snapshot['voice'] != null) 'voice': snapshot['voice'],
      if (snapshot['voice_name'] != null) 'voice_name': snapshot['voice_name'],
      'ready': ready,
      if (!ready && reason != null) 'reason': reason,
    };
  }

  /// A Serper connection is named only while it supplies the key.
  String? _searchProviderName(String? provider) =>
      (provider == 'serper' ? _serper?.connection?.displayName : null) ??
      _searchProviderNames[provider];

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
      'provider_name': _searchProviderName(provider),
      'search_provider': provider,
      'has_key': _hasSerperKey,
      'place': ProviderPlace.cloud.wireName,
    };
  }

  Map<String, dynamic> _imageGenerationTask() {
    final selection = _imageGeneration;
    if (selection == null || _config?.imageGenerationTrial != true) {
      return {
        'ability': ProviderAbility.imageGeneration.wireName,
        'state': 'not_ready',
        'executable': false,
      };
    }
    final choice = selection.resolve();
    final candidates = [
      for (final candidate in selection.candidates())
        {
          'provider_instance_id': candidate.instance.id,
          'provider_name': candidate.instance.displayName,
          'template_id': candidate.instance.templateId,
          'place': placeOf(candidate.instance),
          'model': candidate.model,
          'ready': candidate.ready,
          if (candidate.reason != null) 'reason': candidate.reason,
          'selected': candidate.selected,
        },
    ];
    if (choice != null && choice.ready) {
      return {
        'ability': ProviderAbility.imageGeneration.wireName,
        'state': 'chosen',
        'executable': true,
        'provider_instance_id': choice.instance.id,
        'provider_name': choice.instance.displayName,
        'place': placeOf(choice.instance),
        'model': choice.model,
        'candidates': candidates,
      };
    }
    if (choice != null || selection.hasStoredChoice) {
      return {
        'ability': ProviderAbility.imageGeneration.wireName,
        'state': 'not_ready',
        'executable': true,
        if (choice != null) 'provider_instance_id': choice.instance.id,
        if (choice != null) 'provider_name': choice.instance.displayName,
        'place': ProviderPlace.cloud.wireName,
        if (choice != null) 'reason': choice.reason,
        'candidates': candidates,
      };
    }
    return {
      'ability': ProviderAbility.imageGeneration.wireName,
      'state': 'not_chosen',
      'executable': true,
      'candidates': candidates,
    };
  }

  List<Map<String, dynamic>> _decisionsTask(
    List<ProviderInstance> instances,
    Map<String, List<ProviderAbilityState>> statesById,
  ) {
    for (final instance in instances) {
      for (final state in statesById[instance.id] ?? const []) {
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

  Map<String, dynamic> _instanceProviderRow(
    ProviderInstance instance,
    List<ProviderAbilityState> states,
  ) {
    // Task 1277: a declared ability list without chat means this instance
    // is not a chat provider (transcription-only); an absent list keeps the
    // legacy chat assumption. Its row carries no default model and no
    // Default mark either.
    var chatEnabled = states.isEmpty;
    var declaresChat = states.isEmpty;
    for (final state in states) {
      if (state.ability == ProviderAbility.chat) {
        chatEnabled = state.enabled;
        declaresChat = true;
        break;
      }
    }
    final account = _accountIdentities[instance.id];
    final defaultModel = instance.defaultModel?.trim();
    return {
      'id': instance.id,
      'kind': 'instance',
      'name': instance.displayName,
      'template_id': instance.templateId,
      'place': placeOf(instance),
      'state': instance.status,
      'chat_enabled': chatEnabled,
      'is_default': declaresChat && instance.isDefault,
      if (declaresChat && defaultModel != null && defaultModel.isNotEmpty)
        'default_model': defaultModel,
      if (account?.accountLabel != null)
        'account_label': account!.accountLabel,
      if (account?.accountName != null) 'account_name': account!.accountName,
      'abilities': states.map((state) => state.toMap()).toList(),
    };
  }

  String? placeOf(ProviderInstance instance) {
    final baseUrl = instance.effectiveBaseUrl;
    if (LocalProviderRoutes.isLocalRoute(
      templateId: instance.templateId,
      baseUrl: baseUrl,
    )) {
      return ProviderPlace.local.wireName;
    }
    final uri = baseUrl == null ? null : Uri.tryParse(baseUrl.trim());
    if (uri != null && uri.hasScheme && uri.host.isNotEmpty) {
      return ProviderPlace.cloud.wireName;
    }
    return null;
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
