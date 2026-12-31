/// Shared model option DTO used internally by provider/model runtime services.
///
/// It is intentionally kept separate from the external `capabilities` payload:
/// device capabilities must stay available even when no provider instance is
/// configured yet.
library;

import 'package:sanad_agent/core/provider_runtime/provider_abilities.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_control_models.dart';

import '../../../core/models/user_attachment.dart';

class ModelOption {
  final String value;
  final String label;
  final String? provider;

  /// The effective context window every consumer uses (user override, built-in
  /// default or provider value after the global cap).
  final int? contextWindow;

  /// The provider's own value before policy, kept as internal evidence so a
  /// diagnostic can say which layer applied and whether the cap lowered it.
  /// It is stripped from the model snapshot projection and never rendered as a
  /// second user-facing window.
  final int? contextWindowRaw;

  final bool supportsReasoning;
  final ThinkingControlDescriptor? thinkingControl;
  final Map<String, Object?> modelMetadata;

  ModelOption({
    required this.value,
    required this.label,
    this.provider,
    this.contextWindow,
    this.contextWindowRaw,
    this.supportsReasoning = false,
    this.thinkingControl,
    this.modelMetadata = const {},
  });

  /// Whether the model may emit reasoning output regardless of user control.
  bool get supportsReasoningOutput => supportsReasoning;

  ModelOption copyWith({
    String? value,
    String? label,
    String? provider,
    int? contextWindow,
    int? contextWindowRaw,
    bool? supportsReasoning,
    ThinkingControlDescriptor? thinkingControl,
    Map<String, Object?>? modelMetadata,
  }) {
    return ModelOption(
      value: value ?? this.value,
      label: label ?? this.label,
      provider: provider ?? this.provider,
      contextWindow: contextWindow ?? this.contextWindow,
      contextWindowRaw: contextWindowRaw ?? this.contextWindowRaw,
      supportsReasoning: supportsReasoning ?? this.supportsReasoning,
      thinkingControl: thinkingControl ?? this.thinkingControl,
      modelMetadata: modelMetadata ?? this.modelMetadata,
    );
  }

  Map<String, dynamic> toJson() => {
    'value': value,
    'label': label,
    if (provider != null) 'provider': provider,
    if (contextWindow != null) 'context_window': contextWindow,
    if (contextWindowRaw != null) 'context_window_raw': contextWindowRaw,
    'supports_reasoning': supportsReasoning,
    'supports_reasoning_output': supportsReasoningOutput,
    if (modelMetadata.isNotEmpty) 'model_metadata': modelMetadata,
    if (thinkingControl != null) 'thinking_control': thinkingControl!.toMap(),
  };

  factory ModelOption.fromJson(Map<String, dynamic> json) {
    final value = json['value']?.toString() ?? json['id']?.toString() ?? '';
    final label =
        json['label']?.toString() ??
        (value.isNotEmpty ? value : 'Unknown Model');
    final Map<String, Object?> metadata;
    if (json.containsKey('model_metadata')) {
      metadata = _modelMetadataFromJson(json['model_metadata']);
    } else {
      metadata = _modelMetadataFromJson(json);
      metadata.remove('thinking_control');
      metadata.remove('model_metadata');
    }
    return ModelOption(
      value: value,
      label: label,
      provider: json['provider'] as String?,
      contextWindow: json['context_window'] as int?,
      contextWindowRaw: json['context_window_raw'] as int?,
      supportsReasoning:
          json['supports_reasoning_output'] as bool? ??
          json['supports_reasoning'] as bool? ??
          false,
      modelMetadata: metadata,
      thinkingControl: _thinkingControlFromJson(json['thinking_control']),
    );
  }

  static Map<String, Object?> _modelMetadataFromJson(Object? raw) {
    if (raw is Map<String, Object?>) {
      return Map<String, Object?>.from(raw);
    }
    if (raw is Map) {
      return raw.map((key, value) => MapEntry(key.toString(), value));
    }
    return const {};
  }

  static ThinkingControlDescriptor? _thinkingControlFromJson(Object? raw) {
    if (raw is Map<String, dynamic>) {
      return ThinkingControlDescriptor.fromMap(raw);
    }
    if (raw is Map) {
      return ThinkingControlDescriptor.fromMap(
        raw.map((key, value) => MapEntry(key.toString(), value)),
      );
    }
    return null;
  }
}

class SlashCommandOption {
  final String command;
  final String description;

  const SlashCommandOption({required this.command, required this.description});

  Map<String, dynamic> toJson() => {
    'command': command,
    'description': description,
  };
}

/// Defines the capabilities of the Sanad Agent following Protocol v1.
class AgentCapabilities {
  final String displayName;
  final String protocolVersion;
  final String bridgeVersion;

  /// The running Agent release version, advertised additively inside the
  /// nested capabilities object as `agent_version`.
  ///
  /// Distinct from [bridgeVersion], which is a protocol sentinel. Older
  /// Agents omit this key; Clients treat absence as unknown.
  final String? agentVersion;

  final List<String> thinkingModes;
  final String thinkingModeSource;

  final bool supportsModelChange;
  final bool supportsThinkingModeChange;
  final bool supportsStop;
  final bool supportsUpdateSessionName;
  final bool supportsDeleteSession;
  final bool supportsWorkspaces;
  final bool workspaceRequired;
  final bool supportsWorkspaceSelection;
  final bool supportsToolPermissions;
  final bool supportsLocalToolRuntime;
  final bool supportsSlashCommands;

  /// Local (daemon-side) dictation is enabled and valid for this agent.
  ///
  /// This is a configuration/platform fact, not "ready right now": it stays
  /// true while the native runtime is still being prepared, and false only when
  /// the owner disabled dictation, the `stt` block is invalid, or this build
  /// ships no runtime for the host architecture. Transient readiness lives in
  /// the live `stt_status` event, because capabilities are computed once at
  /// connect and would otherwise go stale.
  final bool supportsDictation;

  final bool supportsReadAloud;

  /// Additive flag: this Agent accepts `selectTranscriptionSource` on the
  /// dictation channel and refuses a cloud `start` that does not name the
  /// source it saw. Announced positively so a Client knows before it sends;
  /// an older Agent omits it and the Client never offers the source row.
  final bool supportsDictationSourceSelection;

  /// The stable refusal code for a device that cannot dictate at all.
  ///
  /// The Gateway accepts this only beside `supports_dictation: false` and only
  /// as a machine code (`^[a-z][a-z0-9_]{0,63}$`). A supported-but-not-ready
  /// device keeps its typed reason on the live `stt_status` event instead.
  final String? dictationUnavailableReason;

  /// Additive hosted-relay metadata: `dictation_relay_v1` (§2 of the transport
  /// protocol). Present only when this Agent can dictate at all. The Gateway
  /// validates it strictly; unknown additive keys never fail registration.
  final Map<String, dynamic>? dictationRelay;

  /// Additive capability: this Agent accepts `tool_background_request` and
  /// `tool_cancel_request` for the tools it lists.
  ///
  /// Shape: `{'version': 1, 'tools': ['shell_execute', ...]}`. An older Agent
  /// omits the key, so a Client that sees no list shows no background control
  /// and never sends a request the peer would ignore.
  final Map<String, dynamic>? backgroundTools;

  /// Additive flag: this Agent produces origin-correlated voice output, so the
  /// Gateway may relay its voice audio, transcript, and interruption events.
  final bool voiceOrigin;

  final String modelSelectionScope;
  final String thinkingModeScope;
  final String thinkingStreamMode;
  final String workspaceScope;
  final String localToolRuntimeScope;
  final String toolProtocolVersion;
  final List<String> permissionModes;
  final List<String> approvalScopes;
  final List<SlashCommandOption> slashCommands;
  final Map<String, dynamic>? appearance;

  /// Additive capability: this Agent stamps assistant stream deltas with the
  /// run-owned `stream_seq` and can answer `session.stream_state`.
  ///
  /// A consumer that never reads it keeps arrival order, so the advertisement
  /// only enables ordering awareness; it is not a negotiation the Agent waits
  /// for. The declared shape names the wire field and the repair query so a
  /// consumer never guesses either from a version number.
  static const Map<String, dynamic> streamSequenceCapability = {
    'version': 1,
    'counter': 'stream_seq',
    'scope': 'stream',
    'snapshot_command': 'session.stream_state',
  };

  /// The Gateway's only accepted shape for a refusal code.
  static final _machineReason = RegExp(r'^[a-z][a-z0-9_]{0,63}$');

  /// The refusal code exactly when a capability envelope may carry one.
  ///
  /// A supported device never advertises one: a missing model or native runtime
  /// is transient readiness, reported on the live dictation status path so the
  /// mic stays visible and the reason stays typed and localized.
  String? get _advertisedDictationReason {
    final reason = dictationUnavailableReason;
    if (supportsDictation || reason == null) return null;
    return _machineReason.hasMatch(reason) ? reason : null;
  }

  AgentCapabilities({
    required this.displayName,
    this.protocolVersion = 'v1',
    this.bridgeVersion = '1.0.0',
    this.agentVersion,
    this.thinkingModes = const [],
    this.thinkingModeSource = 'model',
    this.supportsModelChange = true,
    this.supportsThinkingModeChange = true,
    this.supportsStop = true,
    this.supportsUpdateSessionName = true,
    this.supportsDeleteSession = true,
    this.supportsWorkspaces = true,
    this.workspaceRequired = false,
    this.supportsWorkspaceSelection = true,
    this.supportsToolPermissions = true,
    this.supportsLocalToolRuntime = true,
    this.supportsSlashCommands = true,
    this.supportsDictation = false,
    this.supportsReadAloud = false,
    this.supportsDictationSourceSelection = false,
    this.dictationUnavailableReason,
    this.dictationRelay,
    this.backgroundTools,
    this.voiceOrigin = true,
    this.modelSelectionScope = 'session',
    this.thinkingModeScope = 'session',
    this.thinkingStreamMode = 'delta',
    this.workspaceScope = 'session',
    this.localToolRuntimeScope = 'workspace',
    this.toolProtocolVersion = 'tools.v2',
    this.permissionModes = const ['default'],
    this.approvalScopes = const ['once', 'session', 'workspace'],
    this.slashCommands = const [],
    this.appearance,
  });

  Map<String, dynamic> toJson() => {
    'display_name': displayName,
    'protocol_version': protocolVersion,
    'bridge_version': bridgeVersion,
    if (appearance != null) 'appearance': appearance,
    'capabilities': {
      if (agentVersion != null && agentVersion!.isNotEmpty)
        'agent_version': agentVersion,
      'supports_model_change': supportsModelChange,
      'supports_thinking_mode_change': supportsThinkingModeChange,
      'thinking_mode_source': thinkingModeSource,
      'supports_stop': supportsStop,
      'supports_update_session_name': supportsUpdateSessionName,
      'supports_delete_session': supportsDeleteSession,
      // Task 767: the Client shows the per-conversation notification switch
      // only when the Agent can persist it.
      'session_notifications_v1': true,
      // Task 720: `sanad run --settings` requires this before dispatch.
      'conversation_hooks_v1': true,
      'supports_workspaces': supportsWorkspaces,
      'workspace_required': workspaceRequired,
      'supports_workspace_selection': supportsWorkspaceSelection,
      'supports_tool_permissions': supportsToolPermissions,
      'supports_local_tool_runtime': supportsLocalToolRuntime,
      'supports_slash_commands': supportsSlashCommands,
      'supports_dictation': supportsDictation,
      ProviderAbility.readAloud.wireName: supportsReadAloud,
      if (supportsDictationSourceSelection)
        'supports_dictation_source_selection': true,
      if (_advertisedDictationReason != null)
        'dictation_unavailable_reason': _advertisedDictationReason,
      if (dictationRelay != null) 'dictation_relay_v1': dictationRelay,
      if (backgroundTools != null) 'background_tools_v1': backgroundTools,
      'voice_origin_v1': voiceOrigin,
      // Plan 566: build-static support for atomic pending-steer send-now.
      'pending_steer_send_now_v1': true,
      'delivery_presence_v1': true,
      'notification_policy_v1': true,
      'stream_sequence_v1': streamSequenceCapability,
      // Task 727: negotiated support for read_workspace_file. An old Agent
      // omits it and silently ignores the command.
      'workspace_file_read_v1': true,
      'supports_attachments': true,
      'attachment_media_v1': {
        'version': 1,
        'ordered_references': true,
        'max_file_bytes': UserAttachmentPolicy.maxFileBytes,
        'max_files_per_message': UserAttachmentPolicy.maxFilesPerMessage,
        'max_total_bytes_per_message':
            UserAttachmentPolicy.maxTotalBytesPerMessage,
      },
      'model_selection_scope': modelSelectionScope,
      'thinking_mode_scope': thinkingModeScope,
      'thinking_stream_mode': thinkingStreamMode,
      'workspace_scope': workspaceScope,
      'local_tool_runtime_scope': localToolRuntimeScope,
      'tool_protocol_version': toolProtocolVersion,
      'permission_modes': permissionModes,
      'approval_scopes': approvalScopes,
      'thinking_modes_list': thinkingModeSource == 'model'
          ? const []
          : thinkingModes,
      'slash_commands_list': slashCommands
          .map((command) => command.toJson())
          .toList(),
    },
  };
}
