import 'package:sanad_client/features/conversations/domain/models/session_workspace_scope.dart';
import 'package:sanad_client/features/conversations/domain/models/thinking_control.dart';
import 'package:sanad_client/features/conversations/domain/utils/workspace_display_name.dart';

class Session {
  final String id; // Session ID or Session Key
  final String title;
  final String? deviceId;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? lastMessageAt;
  final String? model;
  final String? modelDisplay;
  final String? modelProvider;
  final int? routeRevision;
  final int historyRevision;
  final String? thinkingMode;
  final ThinkingControlDescriptorDto? thinkingControl;
  final String? reasoningLevel;
  final int? contextTokens;
  final String? workspaceId;
  final String? workspaceName;
  final String? workspacePath;
  final String? workspaceTrustState;
  final Map<String, dynamic>? metadata; // Agent-specific data

  Session({
    required this.id,
    required this.title,
    this.deviceId,
    required this.createdAt,
    required this.updatedAt,
    this.lastMessageAt,
    this.model,
    this.modelDisplay,
    this.modelProvider,
    this.routeRevision,
    this.historyRevision = 0,
    this.thinkingMode,
    this.thinkingControl,
    this.reasoningLevel,
    this.contextTokens,
    this.workspaceId,
    this.workspaceName,
    this.workspacePath,
    this.workspaceTrustState,
    this.metadata,
  });

  /// The registered workspace whose conversation group owns this session.
  ///
  /// An `exec_root:` id names the folder a run session executes in, not a
  /// registered workspace, so such a session belongs to the ordinary unscoped
  /// group; its execution path stays visible through the permission picker's
  /// tooltip instead of becoming a group of its own.
  String? get groupWorkspaceId =>
      isExecRootWorkspaceId(workspaceId) ? null : workspaceId;

  /// Whether this session is only an identity placeholder.
  ///
  /// Startup restores a route's session id before its authoritative summary
  /// arrives, so a selected session can briefly be an id with no workspace and
  /// no metadata. It must be replaced by the authoritative copy as soon as one
  /// is available.
  bool get isIdentityPlaceholder {
    final normalized = title.trim();
    return normalized == 'Loading...' || normalized == 'Loading…';
  }

  factory Session.fromJson(Map<String, dynamic> json) {
    final workspaceId = json['workspace_id']?.toString();
    final workspacePath = json['workspace_path']?.toString();
    return Session(
      id: (json['id'] ?? json['session_id'])?.toString() ?? '',
      title: json['title'] ?? 'New Chat',
      deviceId: json['device_id'],
      createdAt: json['created_at'] != null
          ? DateTime.parse(json['created_at'])
          : DateTime.now(),
      updatedAt: json['updated_at'] != null
          ? DateTime.parse(json['updated_at'])
          : DateTime.now(),
      lastMessageAt: json['last_user_message_at'] != null
          ? DateTime.parse(json['last_user_message_at'])
          : (json['last_message_at'] != null
                ? DateTime.parse(json['last_message_at'])
                : null),
      model: json['model']?.toString(),
      modelDisplay: json['model_display']?.toString(),
      modelProvider: json['provider_instance_id']?.toString(),
      routeRevision: json['route_revision'] is num
          ? (json['route_revision'] as num).toInt()
          : null,
      historyRevision: json['history_revision'] is num
          ? (json['history_revision'] as num).toInt()
          : 0,
      thinkingMode: _thinkingModeFromJson(json),
      thinkingControl: _thinkingControlFromJson(json['thinking_control']),
      reasoningLevel: json['reasoning_level']?.toString(),
      contextTokens: json['context_tokens'] is num
          ? (json['context_tokens'] as num).toInt()
          : null,
      workspaceId: workspaceId,
      workspaceName: resolveWorkspaceDisplayName(
        name: json['workspace_name']?.toString(),
        path: workspacePath,
        workspaceId: workspaceId,
      ),
      workspacePath: workspacePath,
      workspaceTrustState: json['workspace_trust_state']?.toString(),
      metadata: (json['metadata'] as Map?)?.cast<String, dynamic>(),
    );
  }

  Session copyWith({
    String? id,
    String? title,
    String? deviceId,
    DateTime? createdAt,
    DateTime? updatedAt,
    DateTime? lastMessageAt,
    String? model,
    String? modelDisplay,
    String? modelProvider,
    int? routeRevision,
    int? historyRevision,
    String? thinkingMode,
    bool clearThinkingMode = false,
    ThinkingControlDescriptorDto? thinkingControl,
    bool clearThinkingControl = false,
    String? reasoningLevel,
    int? contextTokens,
    String? workspaceId,
    String? workspaceName,
    String? workspacePath,
    String? workspaceTrustState,
    Map<String, dynamic>? metadata,
  }) {
    return Session(
      id: id ?? this.id,
      title: title ?? this.title,
      deviceId: deviceId ?? this.deviceId,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      lastMessageAt: lastMessageAt ?? this.lastMessageAt,
      model: model ?? this.model,
      modelDisplay: modelDisplay ?? this.modelDisplay,
      modelProvider: modelProvider ?? this.modelProvider,
      routeRevision: routeRevision ?? this.routeRevision,
      historyRevision: historyRevision ?? this.historyRevision,
      thinkingMode: clearThinkingMode
          ? null
          : (thinkingMode ?? this.thinkingMode),
      thinkingControl: clearThinkingControl
          ? null
          : (thinkingControl ?? this.thinkingControl),
      reasoningLevel: reasoningLevel ?? this.reasoningLevel,
      contextTokens: contextTokens ?? this.contextTokens,
      workspaceId: workspaceId ?? this.workspaceId,
      workspaceName: workspaceName ?? this.workspaceName,
      workspacePath: workspacePath ?? this.workspacePath,
      workspaceTrustState: workspaceTrustState ?? this.workspaceTrustState,
      metadata: metadata ?? this.metadata,
    );
  }

  /// Applies only the fields the Client owns from an Agent session update.
  ///
  /// A `session_updated` event may be a partial projection (a title refresh) or
  /// a complete one (the Agent repairing a session's own targeting and
  /// permission mode). Workspace identity and the permission keys are applied
  /// key by key from [payload], so a partial event never clears them and an
  /// Agent projection never replaces the rest of [metadata] wholesale.
  Session withOwnedSessionUpdate(Map<String, dynamic> payload) {
    String? ownedText(String key) {
      final value = payload[key];
      if (value is! String) return null;
      final trimmed = value.trim();
      return trimmed.isEmpty ? null : trimmed;
    }

    final incomingMetadata = payload['metadata'];
    final incoming = incomingMetadata is Map
        ? Map<String, dynamic>.from(incomingMetadata)
        : const <String, dynamic>{};
    final ownedMetadata = <String, dynamic>{
      for (final key in _ownedMetadataKeys)
        if (incoming.containsKey(key)) key: incoming[key],
    };
    if (!ownedMetadata.containsKey('permission_mode')) {
      final permissionMode = ownedText('permission_mode');
      if (permissionMode != null) {
        ownedMetadata['permission_mode'] = permissionMode;
      }
    }

    final ownedWorkspaceId = ownedText('workspace_id');
    final ownedWorkspacePath = ownedText('workspace_path');
    final ownedWorkspaceName = resolveWorkspaceDisplayName(
      name: ownedText('workspace_name'),
      path: ownedWorkspacePath ?? workspacePath,
      workspaceId: ownedWorkspaceId ?? workspaceId,
    );

    return copyWith(
      workspaceId: ownedWorkspaceId,
      // A reported identity is never promoted to a label: when the update
      // carries only an opaque id, the previously resolved label (or none)
      // stays.
      workspaceName: ownedWorkspaceName ?? workspaceName,
      workspacePath: ownedWorkspacePath,
      workspaceTrustState: ownedText('workspace_trust_state'),
      metadata: ownedMetadata.isEmpty
          ? null
          : <String, dynamic>{...?metadata, ...ownedMetadata},
    );
  }

  /// Session metadata keys whose value the Client trusts an Agent update to
  /// carry; every other key stays Client-owned.
  static const Set<String> _ownedMetadataKeys = <String>{
    'execution_root',
    'allow_all_tools',
    'permission_mode',
  };

  static ThinkingControlDescriptorDto? _thinkingControlFromJson(Object? raw) {
    if (raw is Map<String, dynamic>) {
      return ThinkingControlDescriptorDto.fromJson(raw);
    }
    if (raw is Map) {
      return ThinkingControlDescriptorDto.fromJson(
        Map<String, dynamic>.from(raw),
      );
    }
    return null;
  }

  static String? _thinkingModeFromJson(Map<String, dynamic> json) {
    final correctionRaw = json['thinking_correction'];
    if (correctionRaw is Map) {
      final correction = ThinkingRouteCorrectionDto.fromJson(
        Map<String, dynamic>.from(correctionRaw),
      );
      if (!json.containsKey('thinking_mode')) {
        return null;
      }
      final nextMode = json['thinking_mode']?.toString().trim();
      if (nextMode == null || nextMode.isEmpty) {
        return null;
      }
      if (correction.previousSelectionId != null &&
          correction.previousSelectionId == nextMode) {
        return null;
      }
      return nextMode;
    }
    final mode = json['thinking_mode']?.toString().trim();
    if (mode == null || mode.isEmpty) {
      return null;
    }
    return mode;
  }
}
