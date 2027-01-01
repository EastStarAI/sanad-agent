import 'package:sanad_agent/capabilities/discovery/tool_search_bridges.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/permissions/workspace_policy.dart';
import 'package:sanad_agent/capabilities/permissions/workspace_policy_store.dart';
import 'package:sanad_agent/capabilities/registry/tool_group_store.dart';
import 'package:sanad_agent/capabilities/registry/tool_groups.dart';
import 'package:sanad_agent/capabilities/secrets/user_secret_vault.dart';
import 'package:sanad_agent/capabilities/tools/system/background_task_tool.dart';
import 'package:sanad_agent/capabilities/tools/system/host_capability_discovery_tool.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/tools/runtime/spec_backed_tool.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/notifications/session_notification_switch.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/capabilities/tools/system/screenshot_tool.dart';
import 'package:sanad_agent/capabilities/tools/system/mouse_tool.dart';
import 'package:sanad_agent/capabilities/tools/system/keyboard_tool.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/image_generation_binding.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/media/tool_result_media_store.dart';
import 'package:sanad_agent/core/utils/turn_stage_trace.dart';
import 'package:sanad_agent/evolution/attachments/attachment_store.dart';

import 'interactive_user_input.dart';
import 'tool_builders/ask_user_tool.dart';
import 'tool_builders/generate_image_tool.dart';
import 'tool_builders/platform_tool_specs.dart';
import 'tool_builders/secret_tools.dart';
import 'tool_builders/view_image_tool.dart';
import 'tool_builders/web_tools.dart';
import 'tool_builders/workspace_file_tools.dart';

import 'web_search/web_fetch_service.dart';
import 'web_search/web_search_service.dart';
import 'execution_target_resolver.dart';
import 'workspace_path_resolver.dart';

typedef AdmittedAttachmentPathsResolver =
    Future<List<String>> Function(String sessionId);

class LocalRuntimeCatalog {
  LocalRuntimeCatalog({
    required LocalWorkspaceRuntimeService workspaceRuntimeService,
    WebSearchService? webSearchService,
    WebFetchService? webFetchService,
    McpRuntimeManager? mcpRuntimeManager,
    PermissionManager? permissionManager,
    PlatformRuntimeBridge? platformRuntimeBridge,
    WorkspacePathResolver? pathResolver,
    AdmittedAttachmentPathsResolver? admittedAttachmentPathsResolver,
    WorkspacePolicyStore? workspacePolicyStore,
    ToolGroupStore? toolGroupStore,
    Map<String, String>? hostEnvironment,
    UserSecretVault? userSecrets,
    ImageGenerationBindingResolver? imageGenerationBindingResolver,
    ToolResultMediaStore? toolResultMediaStore,
  }) : _workspaceRuntimeService = workspaceRuntimeService,
       _toolGroupStore = toolGroupStore ?? ToolGroupStore(),
       _hostEnvironment = hostEnvironment,
       _imageGenerationBindingResolver = imageGenerationBindingResolver,
       _toolResultMediaStore = toolResultMediaStore,
       _webSearchService = webSearchService ?? WebSearchService(),
       _webFetchService = webFetchService ?? WebFetchService(),
       _platformRuntimeBridge =
           platformRuntimeBridge ?? PlatformRuntimeBridge(),
       _pathResolver = pathResolver ?? const WorkspacePathResolver(),
       _admittedAttachmentPathsResolver =
           admittedAttachmentPathsResolver ?? _noAdmittedAttachmentPaths,
       _userSecrets = userSecrets {
    _workspacePolicyStore = workspacePolicyStore ?? WorkspacePolicyStore();
    _targetResolver = ExecutionTargetResolver(
      workspaceRuntimeService: _workspaceRuntimeService,
      pathResolver: _pathResolver,
    );
    _permissionManager =
        permissionManager ??
        PermissionManager(policyStore: _workspacePolicyStore);
    _mcpRuntimeManager =
        mcpRuntimeManager ??
        McpRuntimeManager(
          workspacePolicyStore: _workspacePolicyStore,
          elicitationPresenter:
              ({
                required String sessionId,
                required Map<String, dynamic> payload,
                required Duration? timeout,
              }) => _platformRuntimeBridge.requestElicitationPermission(
                sessionId: sessionId,
                payload: payload,
                timeout: timeout,
              ),
          onElicitationCancelled: ({required String sessionId}) =>
              _platformRuntimeBridge.cancelPendingElicitationPermissions(
                sessionId: sessionId,
              ),
        );
  }

  final LocalWorkspaceRuntimeService _workspaceRuntimeService;
  final WorkspacePathResolver _pathResolver;
  late final ExecutionTargetResolver _targetResolver;
  final WebSearchService _webSearchService;
  final WebFetchService _webFetchService;
  late final McpRuntimeManager _mcpRuntimeManager;
  late final PermissionManager _permissionManager;
  final PlatformRuntimeBridge _platformRuntimeBridge;
  final AdmittedAttachmentPathsResolver _admittedAttachmentPathsResolver;
  late final WorkspacePolicyStore _workspacePolicyStore;
  final ToolGroupStore _toolGroupStore;
  final Map<String, String>? _hostEnvironment;
  final UserSecretVault? _userSecrets;
  final ImageGenerationBindingResolver? _imageGenerationBindingResolver;
  final ToolResultMediaStore? _toolResultMediaStore;

  late final InteractiveUserInput _userInput = InteractiveUserInput(
    bridge: _platformRuntimeBridge,
  );

  static Future<List<String>> _noAdmittedAttachmentPaths(
    String sessionId,
  ) async => const [];

  /// The runtime manager whose per-turn connector offering this catalog serves.
  McpRuntimeManager get mcpRuntimeManager => _mcpRuntimeManager;

  Future<List<BaseTool>> buildTools({
    required ToolsRegistry registry,
    required AgentTurnRequest request,
    List<String> pendingAttachmentIds = const [],
  }) async {
    final trace = TurnStageTrace.current;
    final toolsWatch = trace?.begin();
    final workspaceWatch = trace?.begin();
    final workspacePath = (await _targetResolver.resolve(request))?.path;
    trace?.stage(
      'discovery_workspace',
      watch: workspaceWatch,
      fields: {
        'has_workspace': workspacePath != null && workspacePath.isNotEmpty,
      },
    );
    final attachmentsWatch = trace?.begin();
    // One read per turn: the workspace's switched-off groups decide what this
    // turn may offer and what it may execute. The registry keeps the same
    // decision so a name that reaches the executor anyway is rejected there.
    final toolGroupPolicy = await _toolGroupStore.read(workspacePath);
    registry.applyToolGroupPolicy(toolGroupPolicy);
    registry.applyBackgroundToolsAllowed(
      turnAllowsBackgroundTools(request.metadata) &&
          toolGroupPolicy.isGroupEnabled(ToolGroups.backgroundTasks),
    );
    bool allowed(BaseTool tool) =>
        !registry.isToolBlocked(tool.schema.name) &&
        toolGroupPolicy.allowsSpec(registry.specFor(tool));
    final pendingAttachmentPaths =
        getIt.isRegistered<AttachmentStore>() &&
            pendingAttachmentIds.isNotEmpty &&
            request.requestId != null
        ? await getIt<AttachmentStore>().resolveAdmissionPaths(
            sessionId: request.sessionId,
            admissionId: request.requestId!,
            attachmentIds: pendingAttachmentIds,
          )
        : const <String>[];
    final injectedAttachmentPaths = await _admittedAttachmentPathsResolver(
      request.sessionId,
    );
    final persistedAttachmentPaths = injectedAttachmentPaths.isNotEmpty
        ? injectedAttachmentPaths
        : getIt.isRegistered<AttachmentStore>()
        ? await getIt<AttachmentStore>().resolveAttachedPaths(request.sessionId)
        : const <String>[];
    // Growable on purpose: the read tools share this list, and `generate_image`
    // adds its stored picture so the grant holds in the same turn.
    final admittedAttachmentPaths = {
      ...persistedAttachmentPaths,
      ...pendingAttachmentPaths,
      ...?_toolResultMediaStore?.generatedPicturePaths(request.sessionId),
    }.toList();
    trace?.stage(
      'discovery_attachments',
      watch: attachmentsWatch,
      fields: {
        'pending': pendingAttachmentIds.length,
        'pending_resolved': pendingAttachmentPaths.length,
        'injected': injectedAttachmentPaths.length,
        'persisted': persistedAttachmentPaths.length,
        'admitted': admittedAttachmentPaths.length,
      },
    );
    final tools = <BaseTool>[
      buildWebSearchTool(
        webSearchService: _webSearchService,
        permissionManager: _permissionManager,
      ),
      buildWebFetchTool(webFetchService: _webFetchService),
      _buildSkillLoadTool(workspacePath, toolGroupPolicy),
      BackgroundTaskTool(
        registry: getIt.isRegistered<ToolBackgroundRegistry>()
            ? getIt<ToolBackgroundRegistry>()
            : null,
        repository: getIt.isRegistered<PersistedRuntimeStateRepository>()
            ? getIt<PersistedRuntimeStateRepository>().backgroundTasks
            : null,
      ),
      buildAskUserTool(userInput: _userInput),
      ...buildSecretTools(
        request: request,
        userInput: _userInput,
        userSecrets: _userSecrets,
        permissionManager: _permissionManager,
        workspacePath: workspacePath,
        pathResolver: _pathResolver,
      ),
    ];

    final hasWorkspace = workspacePath != null && workspacePath.isNotEmpty;
    BaseTool viewImageTool() => buildViewImageTool(
      pathResolver: _pathResolver,
      workspacePath: workspacePath,
      admittedAttachmentPaths: admittedAttachmentPaths,
      authorizeExternal: (canonicalPath, originalArguments, toolContext) =>
          authorizeExternalWorkspacePath(
            pathResolver: _pathResolver,
            permissionManager: _permissionManager,
            toolName: 'view_image',
            arguments: {...originalArguments, 'path': canonicalPath},
            context: toolContext,
            request: request,
            workspacePath: workspacePath!,
          ),
    );
    BaseTool showImageTool() => buildShowImageTool(
      pathResolver: _pathResolver,
      workspacePath: workspacePath,
      admittedAttachmentPaths: admittedAttachmentPaths,
      authorizeExternal: (canonicalPath, originalArguments, toolContext) =>
          authorizeExternalWorkspacePath(
            pathResolver: _pathResolver,
            permissionManager: _permissionManager,
            toolName: 'show_image',
            arguments: {...originalArguments, 'path': canonicalPath},
            context: toolContext,
            request: request,
            workspacePath: workspacePath!,
          ),
    );
    // No project folder: the read/search tools exist for this conversation's
    // own files only, so the guidance sentence sent with every disclosed file
    // is true. Writing tools stay absent.
    List<BaseTool> ownFileTools() => [
      ...buildWorkspaceFileTools(
        workspacePath: null,
        request: request,
        pathResolver: _pathResolver,
        permissionManager: _permissionManager,
        workspacePolicyStore: _workspacePolicyStore,
        userSecrets: _userSecrets,
        admittedAttachmentPaths: admittedAttachmentPaths,
      ),
      viewImageTool(),
      showImageTool(),
    ];

    if (hasWorkspace) {
      tools.addAll(
        buildWorkspaceFileTools(
          workspacePath: workspacePath,
          request: request,
          pathResolver: _pathResolver,
          permissionManager: _permissionManager,
          workspacePolicyStore: _workspacePolicyStore,
          userSecrets: _userSecrets,
          admittedAttachmentPaths: admittedAttachmentPaths,
        ),
      );
      final hostWatch = trace?.begin();
      final discovery = await _hostDiscoveryTool(
        request,
        workspacePath,
        tools.where(allowed).toList(growable: false),
      );
      trace?.stage(
        'discovery_host',
        watch: hostWatch,
        fields: {'included': discovery != null},
      );
      if (discovery != null) tools.add(discovery);
      tools.add(viewImageTool());
      tools.add(showImageTool());
    } else if (admittedAttachmentPaths.isNotEmpty) {
      tools.addAll(ownFileTools());
    }

    final hasConfig = getIt.isRegistered<Config>();
    final imageGenerationBinding =
        hasConfig && getIt<Config>().imageGenerationTrial
            ? _imageGenerationBindingResolver?.call()
            : null;
    if (imageGenerationBinding != null) {
      tools.add(
        buildGenerateImageTool(
          binding: imageGenerationBinding,
          permissionManager: _permissionManager,
          mediaStore: _toolResultMediaStore,
          pathResolver: _pathResolver,
          workspacePath: workspacePath,
          admittedAttachmentPaths: admittedAttachmentPaths,
          authorizeExternal:
              workspacePath == null
                  ? null
                  : (canonicalPath, originalArguments, toolContext) =>
                      authorizeExternalWorkspacePath(
                        pathResolver: _pathResolver,
                        permissionManager: _permissionManager,
                        toolName: 'generate_image',
                        arguments: {
                          ...originalArguments,
                          'path': canonicalPath,
                        },
                        context: toolContext,
                        request: request,
                        workspacePath: workspacePath,
                        permissionNote:
                            'Local picture read only; it is not sent to a provider by this approval.',
                      ),
          // The registry is read again for every model step, so registering
          // here offers the read tools in the same turn as the first picture.
          onPictureStored: (path) {
            admittedAttachmentPaths.add(path);
            if (!hasWorkspace) registry.registerTools(ownFileTools());
          },
        ),
      );
    }

    final computerUse = hasConfig && getIt<Config>().computerUse;
    if (computerUse) {
      tools.addAll([ScreenshotTool(), MouseTool(), KeyboardTool()]);
    }

    tools.addAll(
      buildPlatformTools(
        request: request,
        platformRuntimeBridge: _platformRuntimeBridge,
        permissionManager: _permissionManager,
      ),
    );

    final mcpSpecs = (await _mcpRuntimeManager.listToolSpecs(
      workspacePath: workspacePath,
    )).where((spec) {
      final connector = ToolGroups.connectorName(spec);
      return connector == null || toolGroupPolicy.allowsConnector(connector);
    }).toList(growable: false);
    // The runtime manager owns connector liveness, so its per-turn answer is
    // the authoritative offering: a connector the user removed or disabled is
    // absent from it, and the registry stops serving tools whose connector is
    // no longer behind them. Recording it instead of unregistering keeps the
    // registry's no-removal invariant for live tools intact.
    registry.applyConnectorOffering({for (final spec in mcpSpecs) spec.name});
    for (final spec in mcpSpecs) {
      tools.add(
        CallbackTool(
          toolSpec: spec,
          onExecute: (args, {context}) async {
            final existingWorkspace = context?.metadata['workspace'] is Map
                ? Map<String, dynamic>.from(
                    context!.metadata['workspace'] as Map,
                  )
                : <String, dynamic>{};
            final toolContext = ToolContext(
              sessionId: context?.sessionId ?? request.sessionId,
              toolCallId: context?.toolCallId,
              runId: context?.runId,
              generation: context?.generation,
              cancellationScope: context?.cancellationScope,
              metadata: {
                ...request.toMetadata(),
                ...?context?.metadata,
                if (workspacePath != null)
                  'workspace': {
                    ...existingWorkspace,
                    'id':
                        existingWorkspace['id'] ?? request.effectiveWorkspaceId,
                    'path': workspacePath,
                  },
              },
            );
            await _permissionManager.ensureAuthorized(
              tool: spec,
              arguments: args,
              context: toolContext,
            );
            return _mcpRuntimeManager.executeTool(
              spec.name,
              args,
              workspacePath: workspacePath,
              context: toolContext,
            );
          },
        ),
      );
    }

    // The discovery bridges register last so `tool_search` describes the
    // deferrable set this turn actually contributes, connectors included.
    tools.addAll(buildToolSearchBridges(registry: registry));

    // A tool group switched off for this workspace never reaches the payload:
    // the turn only ever sees the tools it is allowed to run.
    final allowedTools = tools.where(allowed).toList(growable: false);
    trace?.stage(
      'build_tools',
      watch: toolsWatch,
      fields: {'tools': allowedTools.length},
    );
    trace?.notePreparationPart('tools_mcp', toolsWatch?.finish());
    return allowedTools;
  }

  BaseTool _buildSkillLoadTool(
    String? workspacePath,
    ToolGroupPolicy policy,
  ) {
    return CallbackTool(
      toolSpec: const LocalToolSpec(
        name: 'skill_load',
        displayName: 'Skill Loader',
        description:
            'Load a local skill definition from workspace or user skill directories.',
        inputSchema: {
          'type': 'object',
          'properties': {
            'skill': {'type': 'string'},
          },
          'required': ['skill'],
          'additionalProperties': false,
        },
        source: {'type': 'builtin_local', 'id': 'sanad-agent.skills'},
        category: 'skills',
        workspaceRequired: false,
        approval: {'mode': 'default', 'sensitive': false},
        execution: {'target': 'local_runtime', 'timeout_ms': 15000},
        serverName: 'skill',
      ),
      onExecute: (args, {context}) async {
        final skill = args['skill']?.toString() ?? '';
        if (!policy.allowsSkill(skill)) {
          throw StateError(
            "Skill '${skill.trim()}' is turned off for this workspace.",
          );
        }
        return _workspaceRuntimeService.loadSkill(
          skill: skill,
          workspacePath: workspacePath,
        );
      },
    );
  }

  /// Adds typed host discovery only where it adds a capability the turn
  /// lacks: the workspace policy allows it, the turn carries daemon-stamped
  /// owner authority, and no tool in the turn already reaches the host
  /// `PATH` (a Direct shell does). Otherwise the schema is omitted entirely.
  Future<BaseTool?> _hostDiscoveryTool(
    AgentTurnRequest request,
    String root,
    List<BaseTool> tools,
  ) async {
    final authority = CommandAuthority.fromStamped(
      request.metadata[CommandAuthority.payloadKey],
    );
    if (!authority.isOwner) return null;
    final effective = await _workspacePolicyStore.resolveForRoot(root);
    if (effective == null) return null;
    final policy = effective.policy;
    final hasHostShell = tools.any(
      (tool) =>
          tool is SpecBackedTool &&
          tool.toolSpec.category == 'shell_execution',
    );
    final present = HostDiscoveryPolicy.isToolPresent(
      policy: policy.hostDiscoveryPolicy,
      isOwner: authority.isOwner,
      hasHostPathAccess:
          hasHostShell && policy.executionMode == ExecutionMode.direct,
    );
    return present
        ? HostCapabilityDiscoveryTool(environment: _hostEnvironment)
        : null;
  }
}
