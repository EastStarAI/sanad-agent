import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/tools/runtime/spec_backed_tool.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/image_generation_binding.dart';
import 'package:sanad_agent/core/provider_runtime/provider_abilities.dart';
import 'package:sanad_agent/evolution/media/tool_result_media_store.dart';

import '../workspace_path_resolver.dart';
import '../workspace_tools/generate_image_handler.dart';
import '../workspace_tools/view_image_handler.dart';

/// `generate_image` builder for `LocalRuntimeCatalog`.
///
/// The catalog registers this tool only when `IMAGE_GENERATION_TRIAL` is true
/// and a signed-in Codex instance resolves a binding. The tool asks through the
/// shared permission gate, sends at most one paid request, and is never
/// restart-replay-safe.
BaseTool buildGenerateImageTool({
  required ImageGenerationBinding binding,
  required PermissionManager permissionManager,
  ToolResultMediaStore? mediaStore,
  void Function(String path)? onPictureStored,
  WorkspacePathResolver pathResolver = const WorkspacePathResolver(),
  String? workspacePath,
  List<String> admittedAttachmentPaths = const [],
  ExternalImagePathAuthorizer? authorizeExternal,
  ImageByteReader? readBytes,
}) {
  final acceptsSourcePicture = binding.acceptsSourcePicture;
  final spec = LocalToolSpec(
    name: 'generate_image',
    displayName: 'Generate Image',
    description:
        'Generate one image from a text prompt using the configured image '
        'generation service. Defaults to low quality and a square '
        '1024x1024 image. Each call asks before spending one paid image.'
        '${acceptsSourcePicture ? ' Pass image_path to send one picture from this conversation or the workspace with the prompt.' : ''}',
    inputSchema: {
      'type': 'object',
      'properties': {
        'prompt': {'type': 'string'},
        'quality': {
          'type': 'string',
          'enum': ['low', 'medium', 'high'],
          'default': 'low',
        },
        'size': {
          'type': 'string',
          'enum': ['square', 'portrait', 'landscape'],
          'default': 'square',
        },
        if (acceptsSourcePicture) 'image_path': {'type': 'string'},
      },
      'required': ['prompt'],
      'additionalProperties': false,
    },
    source: const {
      'type': 'builtin_local',
      'id': 'sanad-agent.image_generation',
    },
    category: ProviderAbility.imageGeneration.wireName,
    workspaceRequired: false,
    approval: {
      'mode': 'default',
      'sensitive': true,
      'scope': 'once',
      'permission_class': ProviderAbility.imageGeneration.wireName,
    },
    execution: const {
      'target': 'local_runtime',
      'timeout_ms': 330000,
      'restart_replay_safe': false,
    },
    serverName: ProviderAbility.imageGeneration.wireName,
  );
  final handler = GenerateImageHandler(
    binding: binding,
    permissionManager: permissionManager,
    toolSpec: spec,
    mediaStore: mediaStore,
    onPictureStored: onPictureStored,
    pathResolver: pathResolver,
    workspacePath: workspacePath,
    admittedAttachmentPaths: admittedAttachmentPaths,
    authorizeExternal: authorizeExternal,
    readBytes: readBytes,
  );
  return _GenerateImageTool(toolSpec: spec, handler: handler);
}

final class _GenerateImageTool extends SpecBackedTool {
  _GenerateImageTool({
    required this.toolSpec,
    required GenerateImageHandler handler,
  }) : _handler = handler;

  @override
  final LocalToolSpec toolSpec;
  final GenerateImageHandler _handler;

  @override
  bool get isCooperativelyCancellable => true;

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) => _handler.executeResult(args, context: context);

  @override
  Future<String> execute(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => (await executeResult(args, context: context)).displayText;
}
