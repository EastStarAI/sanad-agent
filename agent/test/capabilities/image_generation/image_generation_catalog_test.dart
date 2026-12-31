import 'dart:convert';
import 'dart:io';

import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/image_generation_binding.dart';
import 'package:sanad_agent/evolution/media/tool_result_media_store.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_checkpoint_store.dart';
import 'package:test/test.dart';

import '../../support/isolated_sanad_test_home.dart';
import '../../support/memory_workspace_policy_store.dart';

class _FakeMcpRuntimeManager extends McpRuntimeManager {
  @override
  Future<List<LocalToolSpec>> listToolSpecs({String? workspacePath}) async =>
      const [];
}

class _FakePlatformRuntimeBridge extends PlatformRuntimeBridge {
  @override
  Future<Map<String, dynamic>> requestToolPermission({
    required String sessionId,
    required Map<String, dynamic> payload,
    Duration timeout = const Duration(seconds: 60),
  }) async => const {'allowed': true, 'scope': 'once'};

  @override
  Future<String> executePlatformTool({
    required String sessionId,
    required Map<String, dynamic> payload,
    Duration timeout = const Duration(seconds: 60),
  }) async => '{}';
}

class _NoopCheckpointStore extends SuspendedCheckpointStore {
  @override
  Future<void> save(SuspendedCheckpoint checkpoint) async {}

  @override
  Future<SuspendedCheckpoint?> getByRequestId(String requestId) async => null;

  @override
  Future<void> updateStatus({
    required String requestId,
    required String status,
  }) async {}

  @override
  Future<void> deleteByRequestId(String requestId) async {}
}

class _FakeSessionManager implements SessionManager {
  @override
  Map<String, dynamic>? getSessionMetadata(String sessionId) => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnusedImageBinding implements ImageGenerationBinding {
  @override
  Future<ImageGenerationOutcome> generateImage(
    ImageGenerationRequest request, {
    Future<void>? cancelSignal,
    bool Function()? isCancelled,
    void Function()? onRequestSent,
  }) async => const ImageGenerationFailure(
    kind: ImageGenerationFailureKind.invalidRequest,
    message: 'unused in catalog tests',
  );
}

void main() {
  useIsolatedSanadTestHome();

  late Directory tempRoot;
  late Directory workspaceDir;
  late LocalWorkspaceRuntimeService workspaceRuntimeService;
  late MemoryWorkspacePolicyStore policyStore;
  late _FakePlatformRuntimeBridge bridge;
  late PermissionManager permissionManager;

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('image-catalog-test-');
    workspaceDir = Directory('${tempRoot.path}/workspace')..createSync();
    workspaceRuntimeService = LocalWorkspaceRuntimeService(
      sanadHomePath: tempRoot.path,
      currentWorkingDirectory: workspaceDir.path,
    );
    policyStore = MemoryWorkspacePolicyStore();
    bridge = _FakePlatformRuntimeBridge();
    permissionManager = PermissionManager(
      policyStore: policyStore,
      platformRuntimeBridge: bridge,
      checkpointStore: _NoopCheckpointStore(),
    );
    if (getIt.isRegistered<SessionManager>()) {
      getIt.unregister<SessionManager>();
    }
    getIt.registerSingleton<SessionManager>(_FakeSessionManager());
  });

  tearDown(() async {
    policyStore.dispose();
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  LocalRuntimeCatalog catalog({
    ImageGenerationBindingResolver? imageGenerationBindingResolver,
  }) => LocalRuntimeCatalog(
    workspaceRuntimeService: workspaceRuntimeService,
    mcpRuntimeManager: _FakeMcpRuntimeManager(),
    permissionManager: permissionManager,
    platformRuntimeBridge: bridge,
    workspacePolicyStore: policyStore,
    imageGenerationBindingResolver: imageGenerationBindingResolver,
    toolResultMediaStore: ToolResultMediaStore(
      stateHome: '${tempRoot.path}/state',
      enforcePermissions: false,
    ),
  );

  Future<String> payloadFor({
    ImageGenerationBindingResolver? resolver,
    Map<String, String>? environment,
  }) async {
    if (getIt.isRegistered<Config>()) getIt.unregister<Config>();
    if (environment != null) {
      getIt.registerSingleton<Config>(Config(environment: environment));
    }
    final registry = ToolsRegistry();
    final tools = await catalog(imageGenerationBindingResolver: resolver)
        .buildTools(
          registry: registry,
          request: AgentTurnRequest(
            sessionId: 'thread-image-catalog',
            message: 'draw something',
            workspaceId: workspaceDir.path,
          ),
        );
    registry.registerTools(tools);
    return jsonEncode({
      'specs': [for (final spec in registry.payloadSpecs) spec.toJson()],
      'schemas': [
        for (final schema in registry.payloadSchemas) schema.toJson(),
      ],
    });
  }

  test('catalog payload is byte-identical unless trial is on and signed-in binding resolves', () async {
    final baseline = await payloadFor();
    final withResolverOldHome = await payloadFor(
      resolver: () => _UnusedImageBinding(),
    );
    final withResolverTrialOff = await payloadFor(
      resolver: () => _UnusedImageBinding(),
      environment: const {},
    );
    final trialOnNoSignedIn = await payloadFor(
      resolver: () => null,
      environment: const {'IMAGE_GENERATION_TRIAL': 'true'},
    );

    expect(withResolverOldHome, baseline);
    expect(withResolverTrialOff, baseline);
    expect(trialOnNoSignedIn, baseline);
    expect(baseline, isNot(contains('generate_image')));
  });

  test('trial on plus signed-in binding adds generate_image with locked spec', () async {
    final payload = await payloadFor(
      resolver: () => _UnusedImageBinding(),
      environment: const {'IMAGE_GENERATION_TRIAL': 'true'},
    );
    final decoded = jsonDecode(payload) as Map<String, dynamic>;
    final specs = (decoded['specs'] as List).cast<Map<String, dynamic>>();
    final generated = specs.singleWhere(
      (spec) => spec['name'] == 'generate_image',
    );
    expect(generated['display_name'], 'Generate Image');
    expect(generated['source'], {
      'type': 'builtin_local',
      'id': 'sanad-agent.image_generation',
    });
    expect(generated['category'], 'image_generation');
    expect(generated['workspace_required'], isFalse);
    expect(generated['approval'], {
      'mode': 'default',
      'sensitive': true,
      'scope': 'once',
      'permission_class': 'image_generation',
    });
    expect(generated['execution'], {
      'target': 'local_runtime',
      'timeout_ms': 330000,
      'restart_replay_safe': false,
    });
  });
}
