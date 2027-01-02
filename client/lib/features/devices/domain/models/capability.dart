import 'package:sanad_client/features/conversations/domain/models/slash_command.dart';

enum CapabilityValueScope { session, message, none }

enum ThinkingStreamMode { delta, snapshot, auto }

enum ThinkingModeSource { device, model }

enum WorkspaceScope { session, none }

enum LocalToolRuntimeScope { workspace, device, none }

class Capability {
  static const int defaultAttachmentMaxFileBytes = 5 * 1024 * 1024;
  static const int defaultAttachmentMaxFilesPerMessage = 4;
  static const int defaultAttachmentMaxTotalBytesPerMessage = 20 * 1024 * 1024;

  /// Largest audio frame the dictation relay contract allows.
  static const int dictationRelayContractMaxFrameBytes = 32768;

  /// Contract ceilings for one hosted relay session (§2). An Agent may declare a
  /// smaller value; the Client never assumes these numbers are what the peer
  /// agreed to.
  static const int dictationRelayContractMaxSessionBytes = 12582912;
  static const int dictationRelayContractMaxSessionSeconds = 300;

  /// The only relay version this Client speaks.
  static const int dictationRelayVersion1 = 1;

  final bool supportsModelChange;
  final bool supportsThinkingModeChange;
  final bool supportsVoiceMessage;
  final bool supportsVoiceCall;

  /// Local (daemon-side) dictation is available on this device. True even when
  /// no model is installed yet: the first mic press installs one.
  final bool supportsDictation;

  /// This Agent accepts the `selectTranscriptionSource` dictation command
  /// (task 1277). Absent on older Agents: the Client shows no
  /// transcription-source row and never sends the command.
  final bool supportsDictationSourceSelection;

  /// Machine-readable reason when [supportsDictation] is false.
  final String? dictationUnavailableReason;

  /// Hosted relay contract this Agent accepts (`dictation_relay_v1`).
  ///
  /// Absent means the hosted channel is unavailable for this device: the Client
  /// keeps the local-only outcome and never attempts the relay. A version this
  /// build does not know is refused defensively rather than negotiated.
  final int? dictationRelayVersion;

  /// Largest audio frame the Agent declared for the relay, bounded by the
  /// contract maximum; the Client splits capture to it.
  final int dictationRelayMaxFrameBytes;

  /// The declared session byte bound, clamped to the contract maximum.
  final int dictationRelayMaxSessionBytes;

  /// The declared session duration bound in seconds, clamped to the contract
  /// maximum, so a long utterance cannot outlive the peer's admission window.
  final int dictationRelayMaxSessionSeconds;

  /// This Agent produces origin-correlated voice output (`voice_origin_v1`).
  final bool supportsVoiceOrigin;

  /// This Agent supports the atomic pending-steer send-now command
  /// (`pending_steer_send_now_v1`). Absent on older daemons: the Client keeps
  /// the previous non-interactive pending label and never composes a fallback.
  final bool supportsPendingSteerSendNow;

  /// Tools this Agent accepts `tool_background_request` and
  /// `tool_cancel_request` for (`background_tools_v1`).
  ///
  /// Empty on an older Agent: the tool row then shows no background control
  /// and the Client never sends a request the peer would ignore.
  final Set<String> backgroundCapableTools;

  /// This Agent serves the background task source (`background_tools_v1.task_source`,
  /// Task 927): the list, output and live counts reads. Absent on an older
  /// Agent, whose Client keeps the history-only view, no Finished section and
  /// no sidebar pulse.
  final bool supportsBackgroundTaskSource;

  /// This Agent stamps assistant stream deltas with a run-owned `stream_seq`
  /// and answers `session.stream_state` (`stream_sequence_v1`).
  ///
  /// It is advisory only: a delta that carries an ordinal is ordered whether or
  /// not the capability was advertised, and its absence never drops an event.
  /// The declaration is what lets the Client ask for a repair snapshot instead
  /// of guessing that the peer supports the query.
  final bool supportsStreamSequence;

  /// This Agent evaluates Client `notification.item_seen` / `device_used`
  /// reports and follows the notification policy (`notification_policy_v1`).
  ///
  /// Absent on older Agents: the Client then keeps the earlier notification
  /// behavior and never sends a report the peer would ignore.
  final bool supportsNotificationPolicy;

  /// This Agent serves `read_workspace_file` (`workspace_file_read_v1`).
  ///
  /// Absent on older daemons: the Client resolves one unsupported state and
  /// never sends the command or reads a file locally.
  final bool supportsWorkspaceFileRead;

  /// This Agent knows read-aloud: the `read_aloud` key arrived as a boolean.
  /// Absent or malformed means an older Agent: no read-aloud button.
  final bool readAloudKnown;

  /// The chosen voice can work now: the `read_aloud` value is true. A known
  /// but not ready Agent still shows the speaker; its press opens the voice
  /// window instead of speaking.
  final bool supportsReadAloud;
  final bool supportsStop;
  final bool supportsWorkplace;
  final bool supportsAttachments;
  final int attachmentMaxFileBytes;
  final int attachmentMaxFilesPerMessage;
  final int attachmentMaxTotalBytesPerMessage;
  final bool supportsUpdateSessionName;
  final bool supportsDeleteSession;
  final bool supportsSessionNotifications;
  final bool supportsSlashCommands;
  final bool supportsWorkspaces;
  final bool workspaceRequired;
  final WorkspaceScope workspaceScope;
  final bool supportsWorkspaceSelection;
  final bool supportsLocalToolRuntime;
  final bool supportsToolPermissions;
  final bool supportsToolApprovals;
  final List<String> permissionModes;
  final List<String> permissionCategories;
  final List<String> approvalScopes;
  final LocalToolRuntimeScope localToolRuntimeScope;
  final String? toolProtocolVersion;
  final CapabilityValueScope modelSelectionScope;
  final CapabilityValueScope thinkingModeScope;
  final ThinkingStreamMode thinkingStreamMode;
  final ThinkingModeSource thinkingModeSource;

  final List<String> thinkingModesList;
  final List<String> workplacesList;
  final List<SlashCommand> slashCommandsList;
  final Map<String, dynamic>? appearance;

  /// Running Agent release version reported by the Agent (`agent_version`).
  ///
  /// Absent on older Agents: callers must show a localized unknown state
  /// instead of substituting any Client-owned version.
  final String? agentVersion;

  const Capability({
    this.supportsModelChange = false,
    this.supportsThinkingModeChange = false,
    this.supportsVoiceMessage = false,
    this.supportsVoiceCall = false,
    this.supportsDictation = false,
    this.supportsDictationSourceSelection = false,
    this.dictationUnavailableReason,
    this.dictationRelayVersion,
    this.dictationRelayMaxFrameBytes = dictationRelayContractMaxFrameBytes,
    this.dictationRelayMaxSessionBytes = dictationRelayContractMaxSessionBytes,
    this.dictationRelayMaxSessionSeconds =
        dictationRelayContractMaxSessionSeconds,
    this.supportsVoiceOrigin = false,
    this.supportsPendingSteerSendNow = false,
    this.backgroundCapableTools = const {},
    this.supportsBackgroundTaskSource = false,
    this.supportsStreamSequence = false,
    this.supportsNotificationPolicy = false,
    this.supportsWorkspaceFileRead = false,
    this.readAloudKnown = false,
    this.supportsReadAloud = false,
    this.supportsStop = false,
    this.supportsWorkplace = false,
    this.supportsAttachments = false,
    this.attachmentMaxFileBytes = 0,
    this.attachmentMaxFilesPerMessage = 0,
    this.attachmentMaxTotalBytesPerMessage = 0,
    this.supportsUpdateSessionName = false,
    this.supportsDeleteSession = false,
    this.supportsSessionNotifications = false,
    this.supportsSlashCommands = false,
    this.supportsWorkspaces = false,
    this.workspaceRequired = false,
    this.workspaceScope = WorkspaceScope.none,
    this.supportsWorkspaceSelection = false,
    this.supportsLocalToolRuntime = false,
    this.supportsToolPermissions = false,
    this.supportsToolApprovals = false,
    this.permissionModes = const [],
    this.permissionCategories = const [],
    this.approvalScopes = const [],
    this.localToolRuntimeScope = LocalToolRuntimeScope.none,
    this.toolProtocolVersion,
    this.modelSelectionScope = CapabilityValueScope.none,
    this.thinkingModeScope = CapabilityValueScope.none,
    this.thinkingStreamMode = ThinkingStreamMode.auto,
    this.thinkingModeSource = ThinkingModeSource.device,
    this.thinkingModesList = const [],
    this.workplacesList = const [],
    this.slashCommandsList = const [],
    this.appearance,
    this.agentVersion,
  });

  factory Capability.fromJson(Map<String, dynamic> json) {
    final caps = _mapField(json['capabilities']) ?? json;
    final dictationRelay = _mapField(caps['dictation_relay_v1']);
    final attachmentContract =
        _mapField(caps['attachment_media_v1']) ?? const <String, dynamic>{};
    final attachmentVersion = attachmentContract['version'];
    final explicitAttachmentSupport = caps['supports_attachments'];
    final supportsAttachmentMedia = explicitAttachmentSupport is bool
        ? explicitAttachmentSupport
        : attachmentVersion == 1 && attachmentContract['ordered_references'] == true;
    final maxFileBytes = supportsAttachmentMedia
        ? _intField(attachmentContract['max_file_bytes']) ?? defaultAttachmentMaxFileBytes
        : 0;
    final maxFilesPerMessage = supportsAttachmentMedia
        ? _intField(attachmentContract['max_files_per_message']) ?? defaultAttachmentMaxFilesPerMessage
        : 0;
    final maxTotalBytesPerMessage = supportsAttachmentMedia
        ? _intField(attachmentContract['max_total_bytes_per_message']) ??
              defaultAttachmentMaxTotalBytesPerMessage
        : 0;
    final appearanceMap =
        _mapField(json['appearance']) ?? _mapField(caps['appearance']);

    return Capability(
      supportsModelChange: _boolField(caps['supports_model_change']),
      supportsThinkingModeChange: _boolField(caps['supports_thinking_mode_change']),
      supportsVoiceMessage: _boolField(caps['supports_voice_message']),
      supportsVoiceCall: _boolField(caps['supports_voice_call']),
      supportsDictation: _boolField(caps['supports_dictation']),
      supportsDictationSourceSelection: _boolField(
        caps['supports_dictation_source_selection'],
      ),
      dictationUnavailableReason:
          _stringField(caps['dictation_unavailable_reason']),
      dictationRelayVersion: _parseDictationRelayVersion(
        dictationRelay,
      ),
      dictationRelayMaxFrameBytes: _parseDictationRelayMaxFrameBytes(
        dictationRelay,
      ),
      dictationRelayMaxSessionBytes: _parseDictationRelayMaxSessionBytes(
        dictationRelay,
      ),
      dictationRelayMaxSessionSeconds: _parseDictationRelayMaxSessionSeconds(
        dictationRelay,
      ),
      supportsVoiceOrigin: caps['voice_origin_v1'] == true,
      supportsPendingSteerSendNow: caps['pending_steer_send_now_v1'] == true,
      backgroundCapableTools: _parseBackgroundCapableTools(
        caps['background_tools_v1'],
      ),
      supportsBackgroundTaskSource: (_intField(
                _mapField(caps['background_tools_v1'])?['task_source'],
              ) ??
              0) >=
          1,
      supportsStreamSequence: _boolOrVersionedMap(caps['stream_sequence_v1']),
      supportsNotificationPolicy: caps['notification_policy_v1'] == true,
      supportsWorkspaceFileRead: _boolOrVersionedMap(caps['workspace_file_read_v1']),
      readAloudKnown: caps['read_aloud'] is bool,
      supportsReadAloud: _boolField(caps['read_aloud']),
      supportsStop: _boolField(caps['supports_stop']),
      supportsWorkplace: _boolField(caps['supports_workplace']),
      supportsAttachments: supportsAttachmentMedia,
      attachmentMaxFileBytes: maxFileBytes,
      attachmentMaxFilesPerMessage: maxFilesPerMessage,
      attachmentMaxTotalBytesPerMessage: maxTotalBytesPerMessage,
      supportsUpdateSessionName: _boolField(caps['supports_update_session_name']),
      supportsDeleteSession: _boolField(caps['supports_delete_session']),
      supportsSessionNotifications: caps['session_notifications_v1'] == true,
      supportsSlashCommands: _boolField(caps['supports_slash_commands']),
      supportsWorkspaces: _boolField(caps['supports_workspaces']),
      workspaceRequired: _boolField(caps['workspace_required']),
      workspaceScope: _parseWorkspaceScope(caps['workspace_scope']),
      supportsWorkspaceSelection: _boolField(caps['supports_workspace_selection']),
      supportsLocalToolRuntime: _boolField(caps['supports_local_tool_runtime']),
      supportsToolPermissions: _boolField(caps['supports_tool_permissions']),
      supportsToolApprovals: _boolField(caps['supports_tool_approvals']),
      permissionModes: _stringListField(caps['permission_modes']),
      permissionCategories: _stringListField(caps['permission_categories']),
      approvalScopes: _stringListField(caps['approval_scopes']),
      localToolRuntimeScope: _parseLocalToolRuntimeScope(caps['local_tool_runtime_scope']),
      toolProtocolVersion: _stringField(caps['tool_protocol_version']),
      modelSelectionScope: _parseScope(caps['model_selection_scope']),
      thinkingModeScope: _parseScope(caps['thinking_mode_scope']),
      thinkingStreamMode: _parseThinkingStreamMode(caps['thinking_stream_mode']),
      thinkingModeSource: _parseThinkingModeSource(caps['thinking_mode_source']),
      thinkingModesList: _parseThinkingModesList(
        source: _parseThinkingModeSource(caps['thinking_mode_source']),
        rawList: caps['thinking_modes_list'],
      ),
      workplacesList: _stringListField(caps['workplaces_list']),
      slashCommandsList: _listField(caps['slash_commands_list'], _slashCommand),
      appearance: appearanceMap,
      agentVersion: _parseAgentVersion(
        caps['agent_version'] ?? json['agent_version'],
      ),
    );
  }

  /// Whether the hosted dictation relay is usable for this device.
  bool get supportsDictationRelay =>
      supportsDictation &&
      dictationRelayVersion == dictationRelayVersion1;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is Capability &&
        other.supportsModelChange == supportsModelChange &&
        other.supportsThinkingModeChange == supportsThinkingModeChange &&
        other.supportsVoiceMessage == supportsVoiceMessage &&
        other.supportsVoiceCall == supportsVoiceCall &&
        other.supportsDictation == supportsDictation &&
        other.supportsDictationSourceSelection ==
            supportsDictationSourceSelection &&
        other.dictationUnavailableReason == dictationUnavailableReason &&
        other.dictationRelayVersion == dictationRelayVersion &&
        other.dictationRelayMaxFrameBytes == dictationRelayMaxFrameBytes &&
        other.dictationRelayMaxSessionBytes == dictationRelayMaxSessionBytes &&
        other.dictationRelayMaxSessionSeconds ==
            dictationRelayMaxSessionSeconds &&
        other.supportsVoiceOrigin == supportsVoiceOrigin &&
        other.supportsPendingSteerSendNow == supportsPendingSteerSendNow &&
        _setEquals(other.backgroundCapableTools, backgroundCapableTools) &&
        other.supportsBackgroundTaskSource == supportsBackgroundTaskSource &&
        other.supportsStreamSequence == supportsStreamSequence &&
        other.supportsNotificationPolicy == supportsNotificationPolicy &&
        other.supportsWorkspaceFileRead == supportsWorkspaceFileRead &&
        other.readAloudKnown == readAloudKnown &&
        other.supportsReadAloud == supportsReadAloud &&
        other.supportsStop == supportsStop &&
        other.supportsWorkplace == supportsWorkplace &&
        other.supportsAttachments == supportsAttachments &&
        other.attachmentMaxFileBytes == attachmentMaxFileBytes &&
        other.attachmentMaxFilesPerMessage == attachmentMaxFilesPerMessage &&
        other.attachmentMaxTotalBytesPerMessage == attachmentMaxTotalBytesPerMessage &&
        other.supportsUpdateSessionName == supportsUpdateSessionName &&
        other.supportsDeleteSession == supportsDeleteSession &&
        other.supportsSessionNotifications == supportsSessionNotifications &&
        other.supportsSlashCommands == supportsSlashCommands &&
        other.supportsWorkspaces == supportsWorkspaces &&
        other.workspaceRequired == workspaceRequired &&
        other.workspaceScope == workspaceScope &&
        other.supportsWorkspaceSelection == supportsWorkspaceSelection &&
        other.supportsLocalToolRuntime == supportsLocalToolRuntime &&
        other.supportsToolPermissions == supportsToolPermissions &&
        other.supportsToolApprovals == supportsToolApprovals &&
        _listEquals(other.permissionModes, permissionModes) &&
        _listEquals(other.permissionCategories, permissionCategories) &&
        _listEquals(other.approvalScopes, approvalScopes) &&
        other.localToolRuntimeScope == localToolRuntimeScope &&
        other.toolProtocolVersion == toolProtocolVersion &&
        other.modelSelectionScope == modelSelectionScope &&
        other.thinkingModeScope == thinkingModeScope &&
        other.thinkingStreamMode == thinkingStreamMode &&
        other.thinkingModeSource == thinkingModeSource &&
        _listEquals(other.thinkingModesList, thinkingModesList) &&
        _listEquals(other.workplacesList, workplacesList) &&
        _listEquals(other.slashCommandsList, slashCommandsList) &&
        other.agentVersion == agentVersion;
  }

  @override
  int get hashCode => Object.hashAll([
    supportsModelChange,
    supportsThinkingModeChange,
    supportsVoiceMessage,
    supportsVoiceCall,
    supportsDictation,
    supportsDictationSourceSelection,
    dictationUnavailableReason,
    dictationRelayVersion,
    dictationRelayMaxFrameBytes,
    dictationRelayMaxSessionBytes,
    dictationRelayMaxSessionSeconds,
    supportsVoiceOrigin,
    supportsPendingSteerSendNow,
    Object.hashAll(backgroundCapableTools),
    supportsBackgroundTaskSource,
    supportsStreamSequence,
    supportsNotificationPolicy,
    supportsWorkspaceFileRead,
    readAloudKnown,
    supportsReadAloud,
    supportsStop,
    supportsWorkplace,
    supportsAttachments,
    attachmentMaxFileBytes,
    attachmentMaxFilesPerMessage,
    attachmentMaxTotalBytesPerMessage,
    supportsUpdateSessionName,
    supportsDeleteSession,
    supportsSessionNotifications,
    supportsSlashCommands,
    supportsWorkspaces,
    workspaceRequired,
    workspaceScope,
    supportsWorkspaceSelection,
    supportsLocalToolRuntime,
    supportsToolPermissions,
    supportsToolApprovals,
    Object.hashAll(permissionModes),
    Object.hashAll(permissionCategories),
    Object.hashAll(approvalScopes),
    localToolRuntimeScope,
    toolProtocolVersion,
    modelSelectionScope,
    thinkingModeScope,
    thinkingStreamMode,
    thinkingModeSource,
    Object.hashAll(thinkingModesList),
    Object.hashAll(workplacesList),
    Object.hashAll(slashCommandsList),
    agentVersion,
  ]);

  /// Reads `background_tools_v1.tools`: a malformed or missing block is an
  /// unsupported Agent, never an exception.
  static Set<String> _parseBackgroundCapableTools(dynamic raw) {
    final tools = _mapField(raw)?['tools'];
    return {
      for (final tool in _stringListField(tools))
        if (tool.trim().isNotEmpty) tool,
    };
  }

  static bool _setEquals<T>(Set<T> a, Set<T> b) {
    if (a.length != b.length) return false;
    for (final value in a) {
      if (!b.contains(value)) return false;
    }
    return true;
  }

  static bool _listEquals<T>(List<T> a, List<T> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i += 1) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// `dictation_relay_v1.version`, present and equal to 1 only.
  ///
  /// A missing block, a wrong type, or a version this build does not speak all
  /// resolve to null, so the hosted channel is treated as unavailable instead of
  /// negotiated. Malformed recognized capability is rejected at the producer
  /// boundary; the Client still refuses defensively.
  static int? _parseDictationRelayVersion(Map<String, dynamic>? raw) {
    final version = raw?['version'];
    if (version is int && version == dictationRelayVersion1) return version;
    if (version == '$dictationRelayVersion1') return dictationRelayVersion1;
    return null;
  }

  /// The declared frame bound, clamped to the contract maximum.
  ///
  /// A value of the wrong type is a malformed advertisement, not an exception:
  /// capability parsing must never throw on input another device chose.
  static int _parseDictationRelayMaxFrameBytes(Map<String, dynamic>? raw) {
    final value = raw?['max_frame_bytes'];
    // Only an integer is a declared bound: a fractional or textual value
    // is malformed, and truncating it would invent a bound nobody sent.
    final declared = value is int ? value : null;
    if (declared == null || declared <= 0) {
      return dictationRelayContractMaxFrameBytes;
    }
    return declared < dictationRelayContractMaxFrameBytes
        ? declared
        : dictationRelayContractMaxFrameBytes;
  }

  /// The declared session byte bound, clamped to the contract maximum.
  static int _parseDictationRelayMaxSessionBytes(Map<String, dynamic>? raw) {
    final value = raw?['max_session_bytes'];
    // Only an integer is a declared bound: a fractional or textual value
    // is malformed, and truncating it would invent a bound nobody sent.
    final declared = value is int ? value : null;
    if (declared == null || declared <= 0) {
      return dictationRelayContractMaxSessionBytes;
    }
    return declared < dictationRelayContractMaxSessionBytes
        ? declared
        : dictationRelayContractMaxSessionBytes;
  }

  /// The declared session duration bound, clamped to the contract maximum.
  static int _parseDictationRelayMaxSessionSeconds(Map<String, dynamic>? raw) {
    final value = raw?['max_session_seconds'];
    // Only an integer is a declared bound: a fractional or textual value
    // is malformed, and truncating it would invent a bound nobody sent.
    final declared = value is int ? value : null;
    if (declared == null || declared <= 0) {
      return dictationRelayContractMaxSessionSeconds;
    }
    return declared < dictationRelayContractMaxSessionSeconds
        ? declared
        : dictationRelayContractMaxSessionSeconds;
  }

  static CapabilityValueScope _parseScope(dynamic raw) {    switch ((raw ?? '').toString().toLowerCase()) {
      case 'session':
        return CapabilityValueScope.session;
      case 'message':
        return CapabilityValueScope.message;
      default:
        return CapabilityValueScope.none;
    }
  }

  static ThinkingStreamMode _parseThinkingStreamMode(dynamic raw) {
    switch ((raw ?? '').toString().toLowerCase()) {
      case 'delta':
        return ThinkingStreamMode.delta;
      case 'snapshot':
        return ThinkingStreamMode.snapshot;
      default:
        return ThinkingStreamMode.auto;
    }
  }

  static ThinkingModeSource _parseThinkingModeSource(dynamic raw) {
    switch ((raw ?? '').toString().toLowerCase()) {
      case 'model':
        return ThinkingModeSource.model;
      default:
        return ThinkingModeSource.device;
    }
  }

  static List<String> _parseThinkingModesList({
    required ThinkingModeSource source,
    required dynamic rawList,
  }) {
    if (source == ThinkingModeSource.model) {
      return const [];
    }
    return _stringListField(rawList);
  }

  // One tolerance rule per JSON shape: a wrong-typed capability is read as
  // absent (granting nothing), never as an exception, because another Agent
  // version chose the payload.

  static bool _boolField(dynamic raw) => raw == true;

  static String? _stringField(dynamic raw) => raw is String ? raw : null;

  static int? _intField(dynamic raw) =>
      raw is num && raw.isFinite ? raw.toInt() : null;

  static Map<String, dynamic>? _mapField(dynamic raw) {
    if (raw is! Map) return null;
    return {
      for (final entry in raw.entries)
        if (entry.key is String) entry.key as String: entry.value,
    };
  }

  static List<T> _listField<T>(dynamic raw, T? Function(dynamic) read) =>
      raw is List ? raw.map(read).whereType<T>().toList() : <T>[];

  static List<String> _stringListField(dynamic raw) =>
      _listField(raw, _stringField);

  static SlashCommand? _slashCommand(dynamic raw) {
    final entry = _mapField(raw);
    final command = _stringField(entry?['command']);
    if (command == null) return null;
    return SlashCommand(
      command: command,
      description: _stringField(entry?['description']) ?? '',
    );
  }

  /// Whether thinking options must come from the active model snapshot.
  bool get usesModelThinkingControls => thinkingModeSource == ThinkingModeSource.model;

  static WorkspaceScope _parseWorkspaceScope(dynamic raw) {
    switch ((raw ?? '').toString().toLowerCase()) {
      case 'session':
      case 'thread':
        return WorkspaceScope.session;
      default:
        return WorkspaceScope.none;
    }
  }

  static LocalToolRuntimeScope _parseLocalToolRuntimeScope(dynamic raw) {
    switch ((raw ?? '').toString().toLowerCase()) {
      case 'workspace':
        return LocalToolRuntimeScope.workspace;
      case 'device':
        return LocalToolRuntimeScope.device;
      default:
        return LocalToolRuntimeScope.none;
    }
  }

  /// Parses the additive `agent_version` capability.
  ///
  /// Older Agents omit the key; empty or whitespace values are treated as
  /// absent so the UI can fall through to its localized unknown state.
  static String? _parseAgentVersion(dynamic raw) {
    if (raw is! String) return null;
    final value = raw.trim();
    return value.isEmpty ? null : value;
  }

  /// The legacy `true` flag or an explicit, versioned capability block.
  static bool _boolOrVersionedMap(dynamic raw) =>
      _boolField(raw) || (_intField(_mapField(raw)?['version']) ?? 0) >= 1;
}
