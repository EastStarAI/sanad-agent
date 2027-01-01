import 'package:sanad_client/features/provider_setup/data/models/provider_ability_state_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';

/// One task row answered by the Agent page projection.
class ProviderPageTaskDto {
  final String ability;
  final String state;
  final bool executable;
  final String? providerInstanceId;
  final String? providerName;
  final String? place;
  final String? model;
  final String? modelId;
  final String? modelName;
  final String? modelLabelCode;
  final String? searchProvider;
  final bool searchHasKey;
  final String? reason;

  /// The stored read-aloud voice id and display name, sent by a newer
  /// Agent beside the model; absent on the local default and older Agents.
  final String? voice;
  final String? voiceName;

  /// Connected providers that can make pictures, reported by a newer Agent;
  /// null on an older Agent that sends no candidates (the row keeps no action).
  final List<ProviderPageImageCandidateDto>? candidates;

  const ProviderPageTaskDto({
    required this.ability,
    required this.state,
    required this.executable,
    this.providerInstanceId,
    this.providerName,
    this.place,
    this.model,
    this.modelId,
    this.modelName,
    this.modelLabelCode,
    this.searchProvider,
    this.searchHasKey = false,
    this.reason,
    this.voice,
    this.voiceName,
    this.candidates,
  });

  bool get isChosen => state == 'chosen';
  bool get isNotChosen => state == 'not_chosen';
  bool get isNotReady => state == 'not_ready';

  factory ProviderPageTaskDto.fromJson(Map<String, dynamic> json) => ProviderPageTaskDto(
    ability: (json['ability'] ?? '').toString(),
    state: (json['state'] ?? '').toString(),
    executable: (json['executable'] as bool?) ?? false,
    providerInstanceId: json['provider_instance_id']?.toString(),
    providerName: json['provider_name']?.toString(),
    place: json['place']?.toString(),
    model: json['model']?.toString(),
    modelId: json['model_id']?.toString(),
    modelName: json['model_name']?.toString(),
    modelLabelCode: json['model_label_code']?.toString(),
    searchProvider: json['search_provider']?.toString(),
    searchHasKey: (json['has_key'] as bool?) ?? false,
    reason: json['reason']?.toString(),
    voice: json['voice']?.toString(),
    voiceName: json['voice_name']?.toString(),
    candidates: json['candidates'] is List
        ? [
            for (final raw in json['candidates'] as List)
              if (raw is Map)
                ProviderPageImageCandidateDto.fromJson(
                  Map<String, dynamic>.from(raw),
                ),
          ]
        : null,
  );
}

/// One connected provider that can make pictures, with its readiness.
class ProviderPageImageCandidateDto {
  final String providerInstanceId;
  final String providerName;
  final String? templateId;
  final String? place;
  final String? model;
  final bool ready;
  final String? reason;
  final bool selected;

  const ProviderPageImageCandidateDto({
    required this.providerInstanceId,
    required this.providerName,
    this.templateId,
    this.place,
    this.model,
    this.ready = false,
    this.reason,
    this.selected = false,
  });

  factory ProviderPageImageCandidateDto.fromJson(Map<String, dynamic> json) => ProviderPageImageCandidateDto(
    providerInstanceId: (json['provider_instance_id'] ?? '').toString(),
    providerName: (json['provider_name'] ?? '').toString(),
    templateId: json['template_id']?.toString(),
    place: json['place']?.toString(),
    model: json['model']?.toString(),
    ready: (json['ready'] as bool?) ?? false,
    reason: json['reason']?.toString(),
    selected: (json['selected'] as bool?) ?? false,
  );
}

/// One provider row answered by the Agent page projection.
class ProviderPageProviderDto {
  final String id;
  final String kind;
  final String name;
  final String? templateId;
  final String? place;
  final String state;
  final int installedModels;
  final bool chatEnabled;

  /// Account sign-in shown under the name when the Agent sends one
  /// (`account_label`, falling back to `account_name`); absent on older
  /// Agents, where the row shows no secondary line instead of a guessed one.
  final String? accountLabel;

  /// The instance default model, shown under the name for key instances.
  final String? defaultModel;

  /// Whether this instance is the chat default; absent reads as false.
  final bool isDefault;

  final List<ProviderAbilityStateDto> abilities;

  const ProviderPageProviderDto({
    required this.id,
    required this.kind,
    required this.name,
    this.templateId,
    this.place,
    required this.state,
    this.installedModels = 0,
    this.chatEnabled = true,
    this.accountLabel,
    this.defaultModel,
    this.isDefault = false,
    this.abilities = const [],
  });

  bool get isBuiltIn => kind == 'built_in';
  bool get isInstance => kind == 'instance';

  /// Whether the Agent declares a chat ability for this row at all; an
  /// absent ability list keeps the legacy chat assumption.
  bool get declaresChat => abilities.isEmpty || abilities.any((a) => a.ability == 'chat');

  factory ProviderPageProviderDto.fromJson(Map<String, dynamic> json) => ProviderPageProviderDto(
    id: (json['id'] ?? '').toString(),
    kind: (json['kind'] ?? '').toString(),
    name: (json['name'] ?? '').toString(),
    templateId: json['template_id']?.toString(),
    place: json['place']?.toString(),
    state: (json['state'] ?? '').toString(),
    installedModels: (json['installed_models'] as num?)?.toInt() ?? 0,
    chatEnabled: (json['chat_enabled'] as bool?) ?? true,
    accountLabel: (json['account_label'] ?? json['account_name'])?.toString(),
    defaultModel: json['default_model']?.toString(),
    isDefault: json['is_default'] == true,
    abilities: parseProviderAbilities(
      json['abilities'],
      ProviderAbilityStateDto.fromJson,
    ),
  );
}

/// The Agent's one-read Models and Providers answer.
class ProviderPageDto {
  final bool chatOff;
  final List<ProviderPageTaskDto> tasks;
  final List<ProviderPageProviderDto> providers;
  final String? searchProvider;
  final String? searchProviderName;
  final bool searchHasKey;

  const ProviderPageDto({
    required this.chatOff,
    required this.tasks,
    required this.providers,
    this.searchProvider,
    this.searchProviderName,
    this.searchHasKey = false,
  });

  factory ProviderPageDto.fromJson(Map<String, dynamic> json) {
    final rawSearch = json['search'];
    final search = rawSearch is Map ? Map<String, dynamic>.from(rawSearch) : const <String, dynamic>{};
    final tasks = _parseList(json['tasks'], ProviderPageTaskDto.fromJson);
    return ProviderPageDto(
      chatOff: (json['chat_off'] as bool?) ?? false,
      tasks: tasks,
      providers: _withBuiltInTaskAbilities(
        _parseList(json['providers'], ProviderPageProviderDto.fromJson),
        tasks,
      ),
      searchProvider: search['provider']?.toString(),
      searchProviderName: search['provider_name']?.toString(),
      searchHasKey: (search['has_key'] as bool?) ?? false,
    );
  }

  /// Builds the older-Agent chat-only surface from the old instance list.
  ///
  /// The old answer carries no page projection, so only chat can be claimed.
  /// Instances keep their state, name and manage action; place and the other
  /// abilities stay unrendered rather than guessed.
  factory ProviderPageDto.chatOnlyFromInstances(
    List<ProviderInstanceDto> instances,
  ) {
    ProviderInstanceDto? defaultInstance;
    for (final instance in instances) {
      if (instance.isDefault) {
        defaultInstance = instance;
        break;
      }
    }
    final chatEnabled = defaultInstance != null && defaultInstance.chatEnabled;
    final model = defaultInstance?.defaultModel?.trim();
    final chatTask = defaultInstance != null && chatEnabled
        ? ProviderPageTaskDto(
            ability: 'chat',
            state: 'chosen',
            executable: true,
            providerInstanceId: defaultInstance.id,
            providerName: defaultInstance.displayName,
            model: (model == null || model.isEmpty) ? null : model,
          )
        : ProviderPageTaskDto(
            ability: 'chat',
            state: 'not_chosen',
            executable: true,
          );
    return ProviderPageDto(
      chatOff: defaultInstance != null && !defaultInstance.chatEnabled,
      tasks: [chatTask],
      providers: [
        for (final instance in instances)
          if (instance.id.trim().isNotEmpty && instance.displayName.trim().isNotEmpty)
            ProviderPageProviderDto(
              id: instance.id,
              kind: 'instance',
              name: instance.displayName,
              templateId: instance.templateId,
              state: instance.status,
              chatEnabled: instance.chatEnabled,
              accountLabel: instance.credential?.accountLabel ?? instance.credential?.accountName,
              defaultModel: instance.defaultModel,
              isDefault: instance.isDefault,
              abilities: [
                ProviderAbilityStateDto(
                  ability: 'chat',
                  enabled: instance.chatEnabled,
                  executable: true,
                ),
              ],
            ),
      ],
    );
  }

  /// The Agent declares only transcription on Sanad's built-in row. A page
  /// task this device serves locally — executable, no cloud provider named,
  /// a local model or voice present, and not refused for a reason other
  /// than the voice not being installed yet — adds its ability to that
  /// row, so its chip and the ability filter follow the one abilities list.
  /// An older Agent sends no such task and the row keeps only what it
  /// declared. A later local capability needs no new row code: its task
  /// arriving in this shape is enough.
  static List<ProviderPageProviderDto> _withBuiltInTaskAbilities(
    List<ProviderPageProviderDto> providers,
    List<ProviderPageTaskDto> tasks,
  ) {
    final localAbilities = [
      for (final task in tasks)
        if (task.executable &&
            (task.providerName == null || task.providerName!.trim().isEmpty) &&
            ((task.model?.trim().isNotEmpty ?? false) ||
                (task.modelId?.trim().isNotEmpty ?? false) ||
                (task.voice?.trim().isNotEmpty ?? false)) &&
            (task.reason == null || task.reason == 'not_installed'))
          task.ability,
    ];
    if (localAbilities.isEmpty) return providers;
    return [
      for (final provider in providers)
        if (!provider.isBuiltIn ||
            localAbilities.every(
              (ability) => provider.abilities.any((a) => a.ability == ability),
            ))
          provider
        else
          ProviderPageProviderDto(
            id: provider.id,
            kind: provider.kind,
            name: provider.name,
            templateId: provider.templateId,
            place: provider.place,
            state: provider.state,
            installedModels: provider.installedModels,
            chatEnabled: provider.chatEnabled,
            accountLabel: provider.accountLabel,
            defaultModel: provider.defaultModel,
            isDefault: provider.isDefault,
            abilities: [
              ...provider.abilities,
              for (final ability in localAbilities)
                if (!provider.abilities.any((a) => a.ability == ability))
                  ProviderAbilityStateDto(ability: ability, executable: true),
            ],
          ),
    ];
  }

  static List<T> _parseList<T>(
    Object? raw,
    T Function(Map<String, dynamic>) decode,
  ) {
    if (raw is! List) return const [];
    return raw.whereType<Map>().map((entry) => decode(Map<String, dynamic>.from(entry))).toList(growable: false);
  }
}
