import '../../engine/adapters/provider_registry.dart';
import '../../infrastructure/stt/cloud_transcription_bindings.dart';
import '../../evolution/db/sqlite_transaction.dart';
import 'provider_abilities.dart';
import 'provider_capability_settings_repository.dart';
import 'provider_instance.dart';
import 'provider_instance_repository.dart';
import 'provider_protocol_constants.dart';

/// The effective per-ability state of one instance: the template's declaration
/// with the persisted user choice overlaid. An absent row means enabled.
class ProviderAbilityState {
  final ProviderAbility ability;
  final bool enabled;
  final String? defaultModel;
  final bool isDefault;

  /// The wire binding the template declares for this ability, if any.
  final String? wire;

  /// Whether Sanad ships an execution path for this ability today.
  final bool executable;

  const ProviderAbilityState({
    required this.ability,
    required this.enabled,
    required this.defaultModel,
    required this.isDefault,
    required this.wire,
    required this.executable,
  });

  /// Wire shape: every field present, the nullable one as null.
  Map<String, dynamic> toMap() => {
    'ability': ability.wireName,
    'enabled': enabled,
    'default_model': defaultModel,
    'is_default': isDefault,
    'executable': executable,
    if (wire != null) 'wire': wire,
  };
}

/// What one ability switch write did.
class ProviderAbilityUpdateResult {
  final ProviderAbility ability;
  final bool enabled;

  /// True when turning chat off left the chat default empty (no replacement).
  final bool chatUnassigned;

  const ProviderAbilityUpdateResult({
    required this.ability,
    required this.enabled,
    required this.chatUnassigned,
  });
}

/// Plan 746a: the one authority for per-ability state and the chat off switch.
///
/// `provider_instances.is_default` stays the only chat default. A chat-off
/// connection stays usable for its other abilities; turning chat off on the
/// present default either moves the default to an explicit replacement or
/// leaves chat unassigned — never a silent reroute.
/// Whether [ProviderInstance] can actually run chat right now. The gateway
/// composition passes the shared per-instance runtime readiness decision;
/// constructions without credential access fall back to the stored status.
typedef ChatRunnableCheck = bool Function(ProviderInstance instance);

class ProviderAbilityService {
  final ProviderInstanceRepository _repo;
  final ProviderCapabilitySettingsRepository _settings;
  final ChatRunnableCheck? _chatRunnable;

  ProviderAbilityService(
    this._repo, {
    ProviderCapabilitySettingsRepository? settings,
    ChatRunnableCheck? chatRunnable,
  }) : _settings = settings ?? ProviderCapabilitySettingsRepository(_repo.db),
       _chatRunnable = chatRunnable;

  /// The declared abilities of [instance]'s template with the stored choice
  /// overlaid. Absent rows derive enabled state; only user choices exist.
  List<ProviderAbilityState> statesFor(ProviderInstance instance) =>
      _statesFrom(instance, _settings.readFor(instance.id));

  /// Every instance's effective ability states from one capability read.
  Map<String, List<ProviderAbilityState>> statesForAll(
    Iterable<ProviderInstance> instances,
  ) {
    final stored = _settings.readAll();
    return {
      for (final instance in instances)
        instance.id: _statesFrom(
          instance,
          stored[instance.id] ??
              const <ProviderAbility, ProviderCapabilitySetting>{},
        ),
    };
  }

  List<ProviderAbilityState> _statesFrom(
    ProviderInstance instance,
    Map<ProviderAbility, ProviderCapabilitySetting> stored,
  ) => [
    for (final declaration in _declarationsOf(instance))
      ProviderAbilityState(
        ability: declaration.ability,
        enabled: stored[declaration.ability]?.enabled ?? true,
        defaultModel: stored[declaration.ability]?.defaultModel,
        isDefault: stored[declaration.ability]?.isDefault ?? false,
        wire: declaration.wire,
        // The enum answer stays the authority for ability-switch validation;
        // the wire additionally marks transcription executable when this
        // build binds a cloud transcription source for the template (the
        // bound list is the one owner), so the Client never re-derives it.
        executable: declaration.ability.executable ||
            (declaration.ability == ProviderAbility.transcription &&
                kBoundCloudTranscriptions.any(
                  (binding) => binding.templateId == instance.templateId,
                )),
      ),
  ];

  /// Whether chat is enabled for [instanceId]. An absent row means enabled,
  /// unless the instance's template declares no chat at all (task 1277: a
  /// transcription-only template such as Deepgram is never chat-enabled,
  /// whatever rows exist).
  bool chatEnabled(String instanceId) {
    final template = _repo.findById(instanceId)?.template;
    if (template != null && !template.declaresChat) return false;
    return _settings.readFor(instanceId)[ProviderAbility.chat]?.enabled ?? true;
  }

  /// The chat default: the one `provider_instances.is_default` row, unless
  /// chat is switched off on it (then chat has no default).
  ProviderInstance? chatDefault() {
    final instance = _repo.findDefault();
    if (instance == null) return null;
    return chatEnabled(instance.id) ? instance : null;
  }

  /// Refuses a chat route on a chat-off instance instead of rerouting it.
  void assertChatEnabled(ProviderInstance instance) {
    if (chatEnabled(instance.id)) return;
    throw ProviderAbilityException(
      code: 'chat_disabled',
      message:
          'Chat is turned off for provider instance '
          '"${instance.displayName}". Turn chat back on to chat through it.',
    );
  }

  /// Plan 746c: validates an optional `abilities` list on instance create or
  /// update before any row is written. Every entry needs a known, declared,
  /// executable ability and a boolean `enabled`; one refusal leaves every row,
  /// default and secret untouched.
  List<MapEntry<ProviderAbility, bool>> validateDeclaredAbilityStates({
    required String templateId,
    required Object? raw,
  }) {
    if (raw == null) return const [];
    if (raw is! List) {
      throw const ProviderAbilityException(
        code: 'invalid_abilities',
        message: 'The "abilities" field must be a list.',
      );
    }
    final profile = ProviderRegistry.findByNameOrAlias(templateId);
    final declarations =
        profile?.abilityDeclarations ??
        const [ProviderAbilityDeclaration(ProviderAbility.chat)];
    final result = <MapEntry<ProviderAbility, bool>>[];
    for (final entry in raw) {
      if (entry is! Map) {
        throw const ProviderAbilityException(
          code: 'invalid_abilities',
          message: 'Each ability entry must be an object.',
        );
      }
      final rawAbility = entry['ability'];
      final ability = rawAbility == null
          ? null
          : ProviderAbility.tryParse(rawAbility.toString());
      if (ability == null) {
        throw ProviderAbilityException(
          code: 'unknown_ability',
          message: 'Unknown provider ability: $rawAbility',
        );
      }
      if (!declarations.any((d) => d.ability == ability)) {
        throw ProviderAbilityException(
          code: 'ability_not_declared',
          message: 'Template $templateId does not declare ${ability.wireName}.',
        );
      }
      if (!ability.executable) {
        throw ProviderAbilityException(
          code: 'ability_not_executable',
          message: '${ability.wireName} has no execution path in Sanad yet.',
        );
      }
      final enabled = entry['enabled'];
      if (enabled is! bool) {
        throw const ProviderAbilityException(
          code: 'invalid_enabled',
          message: 'Each ability entry requires a boolean "enabled".',
        );
      }
      result.add(MapEntry(ability, enabled));
    }
    return result;
  }

  /// Applies already-validated ability states; callers own the transaction (or
  /// call [setAbilityEnabled] after validation).
  void applyDeclaredAbilityStates({
    required ProviderInstance instance,
    required List<MapEntry<ProviderAbility, bool>> states,
  }) {
    for (final entry in states) {
      setAbilityEnabled(
        instance: instance,
        ability: entry.key,
        enabled: entry.value,
      );
    }
  }

  /// Writes one ability's enabled state.
  ///
  /// Validation happens before any write, so an unknown, undeclared or
  /// unexecutable ability leaves every row and the default untouched.
  ProviderAbilityUpdateResult setAbilityEnabled({
    required ProviderInstance instance,
    required ProviderAbility ability,
    required bool enabled,
    String? replacementInstanceId,
  }) {
    final instanceId = instance.id;
    _requireWritable(instance, ability);

    if (ability != ProviderAbility.chat) {
      _writeNonChatToggle(instanceId, ability, enabled);
      return ProviderAbilityUpdateResult(
        ability: ability,
        enabled: enabled,
        chatUnassigned: false,
      );
    }

    // Validate the replacement before any write.
    final replacement = (!enabled && replacementInstanceId != null)
        ? _requireUsableReplacement(instanceId, replacementInstanceId)
        : null;
    final wasChatDefault = _repo.findDefault()?.id == instanceId;

    if (enabled) {
      _settings.delete(instanceId, ProviderAbility.chat);
      return const ProviderAbilityUpdateResult(
        ability: ProviderAbility.chat,
        enabled: true,
        chatUnassigned: false,
      );
    }

    // The opt-out row and the chat default change are one atomic unit: a
    // failed default write leaves no chat-off row behind.
    return SqliteTransaction.joinOrRun(_repo.db, () {
      _settings.upsert(
        instanceId: instanceId,
        ability: ProviderAbility.chat,
        enabled: false,
      );
      if (!wasChatDefault) {
        return const ProviderAbilityUpdateResult(
          ability: ProviderAbility.chat,
          enabled: false,
          chatUnassigned: false,
        );
      }
      if (replacement != null) {
        _repo.setDefault(replacement.id);
        return const ProviderAbilityUpdateResult(
          ability: ProviderAbility.chat,
          enabled: false,
          chatUnassigned: false,
        );
      }
      _repo.clearDefault();
      return const ProviderAbilityUpdateResult(
        ability: ProviderAbility.chat,
        enabled: false,
        chatUnassigned: true,
      );
    });
  }

  /// Sets the one default model of a non-chat ability on [instanceId].
  void setAbilityDefault({
    required ProviderInstance instance,
    required ProviderAbility ability,
    required String model,
  }) {
    final instanceId = instance.id;
    _requireWritable(instance, ability);
    if (ability == ProviderAbility.chat) {
      throw const ProviderAbilityException(
        code: 'invalid_ability_default',
        message:
            'The chat default is provider_instances.is_default, never a '
            'capability default.',
      );
    }
    _settings.setAbilityDefault(
      instanceId: instanceId,
      ability: ability,
      model: model,
    );
  }

  /// Only user choices are persisted: re-enabling drops the opt-out row, while
  /// disabling keeps one `enabled = 0` row and drops any default.
  void _writeNonChatToggle(
    String instanceId,
    ProviderAbility ability,
    bool enabled,
  ) {
    final existing = _settings.readFor(instanceId)[ability];
    if (enabled) {
      if (existing != null && existing.isDefault) {
        _settings.upsert(
          instanceId: instanceId,
          ability: ability,
          enabled: true,
          defaultModel: existing.defaultModel,
          isDefault: true,
        );
      } else {
        _settings.delete(instanceId, ability);
      }
      return;
    }
    _settings.upsert(instanceId: instanceId, ability: ability, enabled: false);
  }

  List<ProviderAbilityDeclaration> _declarationsOf(ProviderInstance instance) =>
      instance.template?.abilityDeclarations ??
      const [ProviderAbilityDeclaration(ProviderAbility.chat)];

  void _requireWritable(ProviderInstance instance, ProviderAbility ability) {
    final declared = _declarationsOf(
      instance,
    ).any((declaration) => declaration.ability == ability);
    if (!declared) {
      throw ProviderAbilityException(
        code: 'ability_not_declared',
        message:
            'Template ${instance.templateId} does not declare '
            '${ability.wireName}.',
      );
    }
    if (!ability.executable) {
      throw ProviderAbilityException(
        code: 'ability_not_executable',
        message: '${ability.wireName} has no execution path in Sanad yet.',
      );
    }
  }

  ProviderInstance _requireUsableReplacement(
    String instanceId,
    String replacementId,
  ) {
    if (replacementId == instanceId) {
      throw const ProviderAbilityException(
        code: 'invalid_replacement',
        message: 'A chat-off instance cannot replace itself.',
      );
    }
    final replacement = _repo.findById(replacementId);
    if (replacement == null || !chatEnabled(replacementId)) {
      throw const ProviderAbilityException(
        code: 'invalid_replacement',
        message: 'The replacement must be an existing chat-enabled instance.',
      );
    }
    final runnable =
        _chatRunnable?.call(replacement) ??
        replacement.status == InstanceStatus.ready;
    if (!runnable) {
      throw const ProviderAbilityException(
        code: 'replacement_not_ready',
        message:
            'The replacement provider is not connected. Connect it before '
            'making it the chat provider.',
      );
    }
    return replacement;
  }
}
