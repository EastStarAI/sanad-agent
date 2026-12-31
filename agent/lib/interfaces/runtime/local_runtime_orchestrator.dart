import 'dart:async';

import 'package:sanad_agent/capabilities/hooks/hook_settings.dart';
import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/core/utils/turn_stage_trace.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/user_attachment.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/runtime/continuation_checkpoint_coordinator.dart';
import 'package:sanad_agent/engine/runtime/tool_execution_coordinator.dart';
import 'package:sanad_agent/evolution/db/conversation_hooks_repository.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/attachments/attachment_store.dart';
import 'package:sanad_agent/capabilities/runtime/execution_target_resolver.dart';
import 'package:sanad_agent/capabilities/runtime/folder_missing_reason.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/capabilities/runtime/runtime_context_builder.dart';
import 'package:sanad_agent/evolution/models/pending_steer_send_now.dart';
import 'package:sanad_agent/evolution/models/session_workspace_scope.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/notifications/session_notification_switch.dart';

import 'local_workspace_runtime_service.dart';

/// Typed refusal for a conversation hooks document that an admitted local
/// CLI turn carried but that fails strict validation (Task 720). The turn
/// executor projects [code] as the refusal's `error_code` before any model
/// call.
class InvalidConversationHooksException implements Exception {
  const InvalidConversationHooksException(this.message);

  static const String refusalCode = 'invalid_conversation_hooks';

  final String message;

  String get code => refusalCode;

  @override
  String toString() => 'Invalid conversation hooks: $message';
}

/// Coordinates runtime-rich turn requests before they reach the core agent.
///
/// This layer deliberately sits between the Sanad transport contract and the
/// engine so we can rebuild workspace context, permissions, skills, and MCP
/// state on every turn without coupling that orchestration to [AgentRunner].
class LocalRuntimeOrchestrator {
  LocalRuntimeOrchestrator(
    this._workspaceRuntimeService,
    this._runtimeCatalog, {
    RuntimeContextBuilder? runtimeContextBuilder,
    ConversationHooksRepository? conversationHooksRepository,
  }) : _conversationHooksRepository = conversationHooksRepository,
       _runtimeContextBuilder =
           runtimeContextBuilder ?? const RuntimeContextBuilder() {
    _targetResolver = ExecutionTargetResolver(
      workspaceRuntimeService: _workspaceRuntimeService,
      pathResolver: _runtimeContextBuilder.pathResolver,
    );
  }

  final LocalWorkspaceRuntimeService _workspaceRuntimeService;
  final LocalRuntimeCatalog _runtimeCatalog;
  final ConversationHooksRepository? _conversationHooksRepository;

  /// The hooks-table owner: injected in production wiring, otherwise the
  /// shared state behind the registered [SessionManager]. Null only where
  /// no session store exists, where admission simply writes nowhere.
  ConversationHooksRepository? get _hooksRepository =>
      _conversationHooksRepository ??
      (getIt.isRegistered<SessionManager>()
          ? ConversationHooksRepository(getIt<SessionManager>().db.state)
          : null);
  final RuntimeContextBuilder _runtimeContextBuilder;
  late final ExecutionTargetResolver _targetResolver;

  /// The conversation hooks document [request] may set (Task 720), or null
  /// when the turn carries none or the admission gate fails. The gate rests
  /// on facts the Agent itself assigned: the delivery [platformId] of the
  /// turn (never a payload field) must be the local gateway or the
  /// in-process standalone CLI, and the ingress-stamped `command_authority`
  /// (overwritten by the receiving transport) must be owner; the
  /// `run_command` marker is then required inside that boundary. A document
  /// on an admitted turn is re-validated strictly and refused with
  /// [InvalidConversationHooksException] when invalid.
  Map<String, dynamic>? admittedConversationHooks(
    AgentTurnRequest request, {
    String? platformId,
  }) {
    if (!request.metadata.containsKey(conversationHooksMetadataKey)) {
      return null;
    }
    final admittedPlatform =
        platformId == 'local_gateway' || platformId == 'standalone_cli';
    final admitted =
        admittedPlatform &&
        CommandAuthority.fromStamped(
          request.metadata[CommandAuthority.payloadKey],
        ).isOwner &&
        request.metadata[runCommandTurnMetadataKey] == true;
    if (!admitted) return null;
    try {
      return validateConversationHooksDocument(
        request.metadata[conversationHooksMetadataKey],
      );
    } on FormatException catch (e) {
      throw InvalidConversationHooksException(e.message);
    }
  }

  /// The session metadata one admitted turn persists (Task 720): the one
  /// admission run. An admitted document is taken off the turn here and
  /// written to the `conversation_hooks` table (`{"hooks": {}}` clears the
  /// row); it never enters the returned metadata. A non-admitted turn
  /// writes nothing and leaves any stored row untouched.
  Future<Map<String, dynamic>> buildTurnSessionMetadata({
    required String sessionId,
    required String platformId,
    required AgentTurnRequest request,
    required bool isResume,
  }) async {
    final metadata = isResume
        ? (getIt.isRegistered<SessionManager>()
                  ? getIt<SessionManager>().getSessionMetadata(sessionId)
                  : null) ??
              const <String, dynamic>{}
        : await buildSessionMetadata(request, platformId: platformId);
    final admitted = admittedConversationHooks(request, platformId: platformId);
    if (admitted != null) {
      final repository = _hooksRepository;
      if (repository != null) {
        if (admitted['hooks'] is Map && (admitted['hooks'] as Map).isEmpty) {
          repository.clear(sessionId);
        } else {
          repository.replace(sessionId, admitted);
        }
      }
    }
    return metadata;
  }

  Future<Map<String, dynamic>> buildSessionMetadata(
    AgentTurnRequest request, {
    String? platformId,
  }) async {
    // Neither marker persists with the session's turn metadata: the runner
    // consumes the daemon-owned one, and the run marker only seeds a new
    // conversation's switch at creation, so a turn never rewrites the durable
    // choice of the conversation it continues.
    // The ingress hooks key is taken out at admission and goes nowhere
    // else: it never enters persisted turn metadata. The single admission
    // run in [buildTurnSessionMetadata] writes the validated document to
    // the hooks table instead.
    final metadata = Map<String, dynamic>.from(request.toMetadata())
      ..remove(compactionCancelPromotedKey)
      ..remove(runCommandTurnMetadataKey)
      ..remove(conversationHooksMetadataKey);
    final existingSessionMetadata = getIt.isRegistered<SessionManager>()
        ? getIt<SessionManager>().getSessionMetadata(request.sessionId)
        : null;

    final execRoot = request.executionRoot;
    final workspaceId = request.effectiveWorkspaceId;
    if (execRoot != null && execRoot.isNotEmpty) {
      final normalized = _runtimeContextBuilder.pathResolver
          .validateAndNormalizeExecutionRoot(execRoot);
      if (normalized != null) {
        metadata['execution_root'] = normalized;
      }
    } else if (isExecRootWorkspaceId(workspaceId)) {
      final path = executionRootOfWorkspaceId(workspaceId);
      final normalized = path == null
          ? null
          : _runtimeContextBuilder.pathResolver
                .validateAndNormalizeExecutionRoot(path);
      if (normalized != null) {
        metadata['execution_root'] = normalized;
      }
    } else if ((workspaceId == null || workspaceId.isEmpty) &&
        metadata['execution_root'] == null &&
        existingSessionMetadata?['execution_root'] != null) {
      final normalized = _runtimeContextBuilder.pathResolver
          .validateAndNormalizeExecutionRoot(
            existingSessionMetadata!['execution_root']?.toString(),
          );
      if (normalized != null) {
        metadata['execution_root'] = normalized;
      }
    }

    // A turn that does not state its own tool authority keeps the durable
    // authority of the session it enters, as long as it does not retarget the
    // session: a Client message into a session started with
    // `sanad run --allow-all-tools` keeps those permissions, while a turn that
    // moves the session to another root or workspace revokes them.
    final storedRoot = existingSessionMetadata?['execution_root']
        ?.toString()
        .trim();
    final turnRoot = metadata['execution_root']?.toString().trim();
    final keepsRunTargeting = turnRoot != null && turnRoot.isNotEmpty
        ? storedRoot == turnRoot
        : workspaceId == null || workspaceId.isEmpty;
    final existingAllowAllTools = existingSessionMetadata?['allow_all_tools'];
    if (request.metadata.containsKey('allow_all_tools')) {
      metadata['allow_all_tools'] =
          request.metadata['allow_all_tools'] == true ||
          request.metadata['allow_all_tools'] == 'true';
    } else if (existingAllowAllTools != null && keepsRunTargeting) {
      metadata['allow_all_tools'] =
          existingAllowAllTools == true || existingAllowAllTools == 'true';
    } else {
      metadata['allow_all_tools'] = false;
    }
    // The stored pair must describe the authority the Agent will enforce: a
    // session without its own override falls back to the workspace policy, and
    // one with it is full access. Keeping them in step means the Client can
    // read the session's real mode instead of tracking a display-only change.
    metadata['permission_mode'] = metadata['allow_all_tools'] == true
        ? 'full_access'
        : 'default_mode';
    // Session metadata is merged across turns; always record this turn's
    // authority so an earlier owner stamp can never carry over.
    metadata[CommandAuthority.payloadKey] = CommandAuthority.fromStamped(
      request.metadata[CommandAuthority.payloadKey],
    ).value;

    if (isExecRootWorkspaceId(workspaceId)) {
      return metadata;
    }

    if (workspaceId == null || workspaceId.isEmpty) {
      return metadata;
    }

    final workspace = await _workspaceRuntimeService.describeWorkspace(
      workspaceId,
    );
    if (workspace != null) {
      if (workspace['is_missing'] == true) {
        throw MissingFolderStateError(FolderMissingReason.workspaceUnavailable);
      }
      final resolvedWorkspaceId = workspace['id']?.toString();
      if (resolvedWorkspaceId != null && resolvedWorkspaceId.isNotEmpty) {
        metadata['workspace_id'] = resolvedWorkspaceId;
      }
      metadata['workspace'] = workspace;
      final workspaceName = workspace['name']?.toString();
      final workspacePath = workspace['path'] as String?;
      if (workspaceName != null && workspaceName.isNotEmpty) {
        metadata['workspace_name'] = workspaceName;
      }
      if (workspacePath != null && workspacePath.isNotEmpty) {
        metadata['workspace_path'] = workspacePath;
      }
    }
    return metadata;
  }

  Stream<String> streamTurn({
    required AgentRunner agentRunner,
    required AgentTurnRequest request,
    ToolEventCallback? onToolEvent,
    void Function()? onSteerContinuation,
    FutureOr<void> Function(String thought)? onThoughtDelta,
    FutureOr<void> Function(String reasoning)? onReasoningDelta,
    bool Function()? beforeModelRequest,
  }) {
    // A restored machine wake that crashed mid-step carries the same
    // durable checkpoint as a normal resumed turn: route it through the
    // resume path so checkpoint repair pairs every tool call before the
    // next model request. A live wake has no checkpoint and streams below.
    if (request.metadata['machine_continuation'] == true &&
        getIt.isRegistered<PersistedRuntimeStateRepository>() &&
        ContinuationCheckpointCoordinator.hasRestorableCheckpoint(
          getIt<PersistedRuntimeStateRepository>()
                  .findActiveWorkItem(request.sessionId)
                  ?.continuationMetadata ??
              const {},
        )) {
      return resumeTurn(
        agentRunner: agentRunner,
        request: request,
        onToolEvent: onToolEvent,
        onSteerContinuation: onSteerContinuation,
        onThoughtDelta: onThoughtDelta,
        onReasoningDelta: onReasoningDelta,
        beforeModelRequest: beforeModelRequest,
      );
    }
    final trace = TurnStageTrace.current;
    agentRunner.setTurnRequestId(request.requestId);
    _armPromotedContinuation(agentRunner, request);
    final receivedAt = _readReceivedAt(request);
    final rawAttachmentIds = request.metadata['attachment_ids'];
    final attachmentIds = rawAttachmentIds is List
        ? rawAttachmentIds.whereType<String>().toList(growable: false)
        : const <String>[];
    if (attachmentIds.isNotEmpty &&
        (request.requestId == null || request.requestId!.isEmpty)) {
      throw StateError('Attachment admission requires a request identity.');
    }
    final admissionWatch = trace?.begin();
    final attachments = attachmentIds.isEmpty
        ? const <UserAttachment>[]
        : getIt<AttachmentStore>().loadAdmission(
            sessionId: request.sessionId,
            admissionId: request.requestId!,
            attachmentIds: attachmentIds,
          );
    agentRunner.configureUserAttachments(attachments);
    if (attachmentIds.isNotEmpty) {
      trace?.stage(
        'attachments_admission',
        watch: admissionWatch,
        fields: {
          'requested': attachmentIds.length,
          'loaded': attachments.length,
        },
      );
    }
    return Stream.fromFuture(
      _runtimeCatalog.buildTools(
        registry: agentRunner.registry,
        request: request,
        pendingAttachmentIds: attachments
            .map((attachment) => attachment.id)
            .toList(growable: false),
      ),
    ).asyncExpand((tools) {
      agentRunner.registry.registerTools(tools);
      final contextWatch = trace?.begin();
      return Stream.fromFuture(
        buildRuntimeContext(request, registry: agentRunner.registry),
      ).asyncExpand((runtimeContext) {
        trace?.stage(
          'build_runtime_context',
          watch: contextWatch,
          fields: {'has_context': runtimeContext != null},
        );
        if (beforeModelRequest != null && !beforeModelRequest()) {
          return Stream<String>.empty();
        }
        // A machine wake continues the conversation from the entry already in
        // history: it must not commit an empty user root for its empty text.
        if (request.metadata['machine_continuation'] == true) {
          agentRunner.beginMachineContinuation();
        }
        return agentRunner.streamMessage(
          request.message,
          runtimeSystemPrompt: runtimeContext,
          providerId: request.effectiveProviderInstanceId,
          model: request.model,
          thinkingMode: request.thinkingMode,
          receivedAt: receivedAt,
          onToolEvent: onToolEvent,
          onSteerContinuation: onSteerContinuation,
          onThoughtDelta: onThoughtDelta,
          onReasoningDelta: onReasoningDelta,
        );
      });
    });
  }

  Stream<String> resumeTurn({
    required AgentRunner agentRunner,
    required AgentTurnRequest request,
    ToolEventCallback? onToolEvent,
    void Function()? onSteerContinuation,
    FutureOr<void> Function(String thought)? onThoughtDelta,
    FutureOr<void> Function(String reasoning)? onReasoningDelta,
    bool Function()? beforeModelRequest,
  }) {
    agentRunner.setTurnRequestId(request.requestId);
    _armPromotedContinuation(agentRunner, request);
    return Stream.fromFuture(
      _runtimeCatalog.buildTools(
        registry: agentRunner.registry,
        request: request,
      ),
    ).asyncExpand((tools) {
      agentRunner.registry.registerTools(tools);
      return Stream.fromFuture(
        buildRuntimeContext(request, registry: agentRunner.registry),
      ).asyncExpand((runtimeContext) {
        if (beforeModelRequest != null && !beforeModelRequest()) {
          return Stream<String>.empty();
        }
        final effectiveProviderId = request.effectiveProviderInstanceId;
        if (runtimeContext == null &&
            effectiveProviderId == null &&
            request.model == null &&
            request.thinkingMode == null) {
          return agentRunner.resumeStream(
            onToolEvent: onToolEvent,
            onSteerContinuation: onSteerContinuation,
            onThoughtDelta: onThoughtDelta,
            onReasoningDelta: onReasoningDelta,
          );
        }
        return agentRunner.resumeStream(
          runtimeSystemPrompt: runtimeContext,
          providerId: effectiveProviderId,
          model: request.model,
          thinkingMode: request.thinkingMode,
          onToolEvent: onToolEvent,
          onSteerContinuation: onSteerContinuation,
          onThoughtDelta: onThoughtDelta,
          onReasoningDelta: onReasoningDelta,
        );
      });
    });
  }

  /// The request an idle session operation stands in for: the session's
  /// persisted workspace, route and permission metadata, with no new message.
  static AgentTurnRequest idleRequestFor(
    String sessionId,
    Map<String, dynamic> sessionMetadata, {
    bool runCommandTurn = false,
  }) => AgentTurnRequest(
    sessionId: sessionId,
    message: '',
    workspaceId: sessionMetadata['workspace_id']?.toString(),
    model: sessionMetadata['model']?.toString(),
    thinkingMode: sessionMetadata['thinking_mode']?.toString(),
    requestId: sessionMetadata['request_id']?.toString(),
    metadata: {
      ...sessionMetadata,
      if (runCommandTurn) runCommandTurnMetadataKey: true,
    },
  );

  /// Prepares [agentRunner] for an idle request of [sessionId], such as manual
  /// compaction (Task 118b): registers the same per-turn tool catalog and
  /// returns the same runtime context an ordinary request of the session
  /// builds, so the idle request carries exactly what the next ordinary
  /// request will transmit.
  Future<String?> prepareIdleRequest({
    required AgentRunner agentRunner,
    required String sessionId,
  }) async {
    final sessionMetadata = getIt.isRegistered<SessionManager>()
        ? getIt<SessionManager>().getSessionMetadata(sessionId)
        : null;
    final request = idleRequestFor(sessionId, sessionMetadata ?? const {});
    final tools = await _runtimeCatalog.buildTools(
      registry: agentRunner.registry,
      request: request,
    );
    agentRunner.registry.registerTools(tools);
    return buildRuntimeContext(request, registry: agentRunner.registry);
  }

  Future<String?> buildRuntimeContext(
    AgentTurnRequest request, {
    ToolsRegistry? registry,
  }) async {
    final target = await _targetResolver.resolve(request);
    if (target == null || target.path.isEmpty) {
      return _runtimeContextBuilder.buildWithoutWorkspace(
        hasAttachmentTools: _runtimeContextBuilder.hasAttachmentTools(registry),
      );
    }
    return _runtimeContextBuilder.build(
      workspacePath: target.path,
      workspaceName: target.name,
      registry: registry,
    );
  }

  /// The claimed promoted batch continues after a cancelled compaction: only
  /// the daemon-validated marker on the request arms the single bypass, on the
  /// first step and on a resume of that same step.
  void _armPromotedContinuation(
    AgentRunner agentRunner,
    AgentTurnRequest request,
  ) {
    if (request.metadata[compactionCancelPromotedKey] == true) {
      agentRunner.compactionOrchestrator.armPromotedBatchContinuation();
    }
  }

  DateTime? _readReceivedAt(AgentTurnRequest request) {
    final raw = request.metadata['received_at'];
    if (raw == null) {
      return null;
    }
    return DateTime.tryParse(raw.toString());
  }
}
