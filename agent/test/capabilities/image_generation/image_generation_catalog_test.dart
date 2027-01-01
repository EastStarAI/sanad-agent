import 'dart:convert';
import 'dart:io';

import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/core/provider_runtime/route_capability_resolver.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/image_generation_binding.dart';
import 'package:sanad_agent/evolution/media/tool_result_media_store.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:test/test.dart';

import '../../support/image_generation_test_support.dart';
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

class _FakeSessionManager implements SessionManager {
  @override
  Map<String, dynamic>? getSessionMetadata(String sessionId) => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PngBinding implements ImageGenerationBinding {
  @override
  bool get acceptsSourcePicture => false;

  @override
  Future<ImageGenerationOutcome> generateImage(
    ImageGenerationRequest request, {
    Future<void>? cancelSignal,
    bool Function()? isCancelled,
    void Function()? onRequestSent,
  }) async => ImageGenerationSuccess(
    bytes: base64.decode(fakeGeneratedPngBase64),
    statusCode: 200,
    reportedQuality: null,
    reportedSize: null,
  );
}

class _UnusedImageBinding implements ImageGenerationBinding {
  @override
  bool get acceptsSourcePicture => false;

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
      checkpointStore: NoopSuspendedCheckpointStore(),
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

  test('a generated picture is read by its link in this conversation only', () async {
    if (getIt.isRegistered<Config>()) getIt.unregister<Config>();
    getIt.registerSingleton<Config>(
      Config(environment: const {'IMAGE_GENERATION_TRIAL': 'true'}),
    );
    Future<ToolsRegistry> build(String session) async {
      final registry = ToolsRegistry();
      registry.registerTools(
        await catalog(
          imageGenerationBindingResolver: () => _PngBinding(),
        ).buildTools(
          registry: registry,
          request: AgentTurnRequest(sessionId: session, message: 'draw'),
        ),
      );
      return registry;
    }

    ToolContext context(String session) => ToolContext(
      sessionId: session,
      toolCallId: 'call-1',
      imageSupport: RouteImageSupport.supported,
    );

    final turn = await build('own');
    for (final name in ['file_read', 'search_grep', 'view_image']) {
      expect(turn.getTool(name), isNull, reason: name);
    }
    final generated = await turn.getTool('generate_image')!.executeResult({
      'prompt': 'a dot',
    }, context: context('own'));
    final text = (generated.blocks.first as ToolTextBlock).text;
    final link = text.substring(text.indexOf('file://'));
    final path = Uri.parse(link).toFilePath();
    expect(path, endsWith('.png'));

    Future<void> readable(ToolsRegistry registry) async {
      final image = await registry.getTool('view_image')!.executeResult({
        'path': link,
      }, context: context('own'));
      expect(image.isError, isFalse, reason: image.displayText);
      expect(
        await registry.getTool('search_glob')!.execute({
          'pattern': '*.png',
          'path': link,
        }),
        contains('.png'),
      );
      expect(registry.getTool('file_write'), isNull);
      // A binary is refused for reading as a binary, not for its location.
      final read = await registry
          .getTool('file_read')!
          .execute({'path': link})
          .then((value) => value, onError: (Object e) => e.toString());
      expect(read, isNot(contains('admitted attachment scope')));
    }

    await readable(turn);
    await readable(await build('own'));

    final other = await build('other');
    expect(other.getTool('file_read'), isNull);
    await other.getTool('generate_image')!.executeResult({
      'prompt': 'a dot',
    }, context: context('other'));
    await expectLater(
      other.getTool('file_read')!.execute({'path': link}),
      throwsA(predicate((Object e) => '$e'.contains('outside the admitted'))),
    );
    final foreign = await other.getTool('view_image')!.executeResult({
      'path': link,
    }, context: context('other'));
    expect(foreign.errorCode, ToolResultErrorCode.permissionDenied);

    File(path).deleteSync();
    Link(path).createSync('${workspaceDir.path}/elsewhere.png');
    final replaced = await (await build('own'))
        .getTool('view_image')!
        .executeResult({'path': link}, context: context('own'));
    expect(replaced.displayText, contains('Attachment is not available'));

    // Storing failed: the store root is a file, so no link is claimed.
    Directory('${tempRoot.path}/state').deleteSync(recursive: true);
    File('${tempRoot.path}/state').writeAsStringSync('');
    final unstored = await turn.getTool('generate_image')!.executeResult({
      'prompt': 'a dot',
    }, context: context('own'));
    expect(unstored.isError, isFalse, reason: unstored.displayText);
    expect(unstored.displayText, isNot(contains('file://')));
  });
}
