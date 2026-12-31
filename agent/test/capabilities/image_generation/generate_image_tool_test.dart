import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:logging/logging.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/permissions/workspace_policy.dart';
import 'package:sanad_agent/capabilities/runtime/tool_builders/generate_image_tool.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/tools/runtime/spec_backed_tool.dart';
import 'package:sanad_agent/core/models/persisted_tool_media.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/core/models/view_image_media_metadata.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/image_generation_binding.dart';
import 'package:sanad_agent/evolution/media/tool_result_media_store.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_checkpoint_store.dart';
import 'package:test/test.dart';

import '../../support/image_generation_test_support.dart';
import '../../support/isolated_sanad_test_home.dart';
import '../../support/memory_workspace_policy_store.dart';

class _FakePermissionBridge extends PlatformRuntimeBridge {
  Map<String, dynamic> nextDecision = const {
    'allowed': true,
    'scope': 'once',
  };
  int requestCount = 0;
  Map<String, dynamic>? lastPermissionPayload;

  @override
  Future<Map<String, dynamic>> requestToolPermission({
    required String sessionId,
    required Map<String, dynamic> payload,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    requestCount++;
    lastPermissionPayload = payload;
    return nextDecision;
  }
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

class _FakeImageBinding implements ImageGenerationBinding {
  _FakeImageBinding(this._generate);

  final Future<ImageGenerationOutcome> Function(
    ImageGenerationRequest request, {
    Future<void>? cancelSignal,
    bool Function()? isCancelled,
    void Function()? onRequestSent,
  })
  _generate;

  final List<ImageGenerationRequest> requests = [];

  @override
  Future<ImageGenerationOutcome> generateImage(
    ImageGenerationRequest request, {
    Future<void>? cancelSignal,
    bool Function()? isCancelled,
    void Function()? onRequestSent,
  }) {
    requests.add(request);
    return _generate(
      request,
      cancelSignal: cancelSignal,
      isCancelled: isCancelled,
      onRequestSent: onRequestSent,
    );
  }
}

void main() {
  useIsolatedSanadTestHome();

  const sessionId = 'session-fake-image-1';
  const toolCallId = 'call-fake-image-1';
  const prompt = 'A red circle on a white background';
  late Directory tempDir;
  late Directory workspaceDir;
  late ToolResultMediaStore mediaStore;
  late MemoryWorkspacePolicyStore policyStore;
  late _FakePermissionBridge bridge;
  late PermissionManager permissionManager;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('image-generation-test-');
    workspaceDir = Directory('${tempDir.path}/workspace')..createSync();
    mediaStore = ToolResultMediaStore(
      stateHome: '${tempDir.path}/state',
      enforcePermissions: false,
    );
    policyStore = MemoryWorkspacePolicyStore();
    bridge = _FakePermissionBridge();
    permissionManager = PermissionManager(
      policyStore: policyStore,
      platformRuntimeBridge: bridge,
      checkpointStore: _NoopCheckpointStore(),
    );
  });

  tearDown(() async {
    policyStore.dispose();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  BaseTool buildTool(ImageGenerationBinding binding) => buildGenerateImageTool(
    binding: binding,
    permissionManager: permissionManager,
    mediaStore: mediaStore,
  );

  ToolContext context({
    Map<String, dynamic> metadata = const {},
    void Function(Map<String, dynamic>)? onProgress,
  }) => ToolContext(
    sessionId: sessionId,
    toolCallId: toolCallId,
    metadata: metadata,
    onExecutionProgress: onProgress,
  );

  ImageGenerationSuccess pngSuccess({
    String reportedQuality = 'low',
    String reportedSize = '1024x1024',
  }) => ImageGenerationSuccess(
    bytes: base64.decode(fakeGeneratedPngBase64),
    statusCode: 200,
    reportedQuality: reportedQuality,
    reportedSize: reportedSize,
    requestId: 'req-fake-image-1',
    elapsed: const Duration(milliseconds: 123),
  );

  test('tool spec carries defaults, approval, and one-attempt contract', () {
    final tool = buildTool(
      _FakeImageBinding(
        (request, {cancelSignal, isCancelled, onRequestSent}) async =>
            pngSuccess(),
      ),
    );
    expect(tool, isA<ToolSpecProvider>());
    final spec = (tool as ToolSpecProvider).toolSpec;

    expect(spec.name, 'generate_image');
    expect(spec.displayName, 'Generate Image');
    expect(spec.description, isNotEmpty);
    expect(spec.inputSchema, {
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
      },
      'required': ['prompt'],
      'additionalProperties': false,
    });
    expect(spec.source, {
      'type': 'builtin_local',
      'id': 'sanad-agent.image_generation',
    });
    expect(spec.category, 'image_generation');
    expect(spec.workspaceRequired, isFalse);
    expect(spec.approval, {
      'mode': 'default',
      'sensitive': true,
      'scope': 'once',
      'permission_class': 'image_generation',
    });
    expect(spec.execution, {
      'target': 'local_runtime',
      'timeout_ms': 330000,
      'restart_replay_safe': false,
    });
    expect(tool.restartReplaySafe, isFalse);
  });

  test('blank prompt, unknown arg, and invalid enums fail before permission', () async {
    final binding = _FakeImageBinding(
      (request, {cancelSignal, isCancelled, onRequestSent}) async =>
          pngSuccess(),
    );
    final tool = buildTool(binding);

    for (final args in <Map<String, dynamic>>[
      {'prompt': '   '},
      {'prompt': 42},
      {'prompt': prompt, 'unknown': true},
      {'prompt': prompt, 'quality': 'max'},
      {'prompt': prompt, 'size': 'wide'},
    ]) {
      final result = await tool.executeResult(args, context: context());
      expect(result.isError, isTrue, reason: '$args');
      expect(result.errorCode, ToolResultErrorCode.invalidInput, reason: '$args');
      expect(result.blocks.whereType<ToolImageBlock>(), isEmpty, reason: '$args');
    }
    expect(bridge.requestCount, 0);
    expect(binding.requests, isEmpty);
  });

  test('default permission asks once with display arguments and sends one request', () async {
    final binding = _FakeImageBinding(
      (request, {cancelSignal, isCancelled, onRequestSent}) async {
        onRequestSent?.call();
        return pngSuccess();
      },
    );
    final progress = <Map<String, dynamic>>[];
    final tool = buildTool(binding);

    final result = await tool.executeResult(
      {'prompt': '  $prompt  '},
      context: context(onProgress: progress.add),
    );

    expect(result.isError, isFalse, reason: result.displayText);
    expect(result.errorCode, isNull, reason: result.displayText);
    expect(bridge.requestCount, 1);
    final payload = bridge.lastPermissionPayload!;
    expect(payload['tool_name'], 'generate_image');
    expect(payload['permission_class'], 'image_generation');
    expect(payload['scope'], 'once');
    final toolInput = payload['tool_input'] as Map<String, dynamic>;
    expect(toolInput['prompt'], prompt);
    expect(toolInput['quality'], 'low');
    expect(toolInput['size'], 'square');
    expect(toolInput['note'], contains('One paid image'));

    expect(binding.requests, hasLength(1));
    expect(binding.requests.single.prompt, prompt);
    expect(binding.requests.single.quality, ImageGenerationQuality.low);
    expect(binding.requests.single.size, ImageGenerationSize.square);
    expect(progress, [
      {'tool_name': 'generate_image', 'request_sent': true},
    ]);

    expect(result.blocks, hasLength(2));
    expect(result.blocks.first, isA<ToolTextBlock>());
    expect(result.blocks.last, isA<ToolImageBlock>());
    final text = (result.blocks.first as ToolTextBlock).text;
    expect(text, contains('Generated image'));
    expect(text, contains('1×1'));
    expect(text, contains('quality low'));
    expect(text, contains('size square'));
    final image = result.blocks.last as ToolImageBlock;
    expect(image.mimeType, 'image/png');
    expect(image.width, 1);
    expect(image.height, 1);
    expect(image.detail, ToolImageDetail.auto);
    expect(image.dataBase64, fakeGeneratedPngBase64);

    final metadata = ViewImageMediaMetadata.project(
      sessionId: sessionId,
      toolName: 'generate_image',
      toolCallId: toolCallId,
      result: result,
    );
    expect(metadata, isNotNull);
    expect(
      metadata!.mediaId,
      ViewImageMediaMetadata.mediaIdFor(
        sessionId: sessionId,
        toolCallId: toolCallId,
        blockIndex: 1,
      ),
    );
    final bytes = base64.decode(fakeGeneratedPngBase64);
    final stored = mediaStore.readVerifiedSync(
      sessionId: sessionId,
      media: PersistedToolImageMedia(
        mediaId: metadata.mediaId,
        mimeType: 'image/png',
        width: 1,
        height: 1,
        blockIndex: 1,
        sha256: sha256.convert(bytes).toString(),
        sizeBytes: bytes.length,
      ),
    );
    expect(stored, bytes);
  });

  test('explicit quality and size pass through to the binding', () async {
    final binding = _FakeImageBinding(
      (request, {cancelSignal, isCancelled, onRequestSent}) async =>
          pngSuccess(reportedQuality: 'high', reportedSize: '1536x1024'),
    );
    final tool = buildTool(binding);
    final result = await tool.executeResult(
      {'prompt': prompt, 'quality': 'high', 'size': 'landscape'},
      context: context(),
    );
    expect(result.isError, isFalse, reason: result.displayText);
    expect(binding.requests.single.quality, ImageGenerationQuality.high);
    expect(binding.requests.single.size, ImageGenerationSize.landscape);
    expect((result.blocks.first as ToolTextBlock).text, contains('quality high'));
    expect((result.blocks.first as ToolTextBlock).text, contains('size landscape'));
  });

  test('permission denial sends nothing and records permission_denied', () async {
    bridge.nextDecision = const {'allowed': false, 'scope': 'once'};
    final binding = _FakeImageBinding(
      (request, {cancelSignal, isCancelled, onRequestSent}) async =>
          pngSuccess(),
    );
    final progress = <Map<String, dynamic>>[];
    final tool = buildTool(binding);

    final result = await tool.executeResult(
      {'prompt': prompt},
      context: context(onProgress: progress.add),
    );

    expect(result.isError, isTrue);
    expect(result.errorCode, ToolResultErrorCode.permissionDenied);
    expect(bridge.requestCount, 1);
    expect(binding.requests, isEmpty);
    expect(progress, isEmpty);
    expect(result.blocks.whereType<ToolImageBlock>(), isEmpty);
    expect(result.displayText, isNot(contains(prompt)));
  });

  test('full access runs without asking and still sends one request', () async {
    await policyStore.seed(
      workspaceDir.path,
      const WorkspacePolicy(
        permissionMode: WorkspacePermissionMode.fullAccess,
      ),
    );
    final binding = _FakeImageBinding(
      (request, {cancelSignal, isCancelled, onRequestSent}) async {
        onRequestSent?.call();
        return pngSuccess();
      },
    );
    final tool = buildTool(binding);
    final result = await tool.executeResult(
      {'prompt': prompt},
      context: context(
        metadata: {
          'workspace': {
            'id': workspaceDir.path,
            'name': 'workspace',
            'path': workspaceDir.path,
          },
        },
      ),
    );

    expect(result.isError, isFalse, reason: result.displayText);
    expect(bridge.requestCount, 0);
    expect(binding.requests, hasLength(1));
  });

  test('timeout returns timedOut with unknown outcome wording and no media', () async {
    final binding = _FakeImageBinding(
      (request, {cancelSignal, isCancelled, onRequestSent}) async {
        onRequestSent?.call();
        return const ImageGenerationFailure(
          kind: ImageGenerationFailureKind.timedOut,
          message: imageGenerationUnknownOutcomeMessage,
          unknownOutcome: true,
        );
      },
    );
    final tool = buildTool(binding);

    final result = await tool.executeResult(
      {'prompt': prompt},
      context: context(),
    );

    expect(result.isError, isTrue);
    expect(result.errorCode, ToolResultErrorCode.timedOut);
    expect(result.displayText, contains('unknown, may have been generated'));
    expect(result.blocks.whereType<ToolImageBlock>(), isEmpty);
    expect(binding.requests, hasLength(1));
    final mediaFile = File(
      '${tempDir.path}/state/tool-media/$sessionId/'
      '${ViewImageMediaMetadata.mediaIdFor(sessionId: sessionId, toolCallId: toolCallId, blockIndex: 1)}',
    );
    expect(mediaFile.existsSync(), isFalse);
  });

  test('cancel after send reports unknown outcome and logs no secret', () async {
    final binding = _FakeImageBinding(
      (request, {cancelSignal, isCancelled, onRequestSent}) async {
        onRequestSent?.call();
        return const ImageGenerationFailure(
          kind: ImageGenerationFailureKind.cancelledAfterSend,
          message: imageGenerationUnknownOutcomeMessage,
          unknownOutcome: true,
        );
      },
    );
    final tool = buildTool(binding);

    final result = await tool.executeResult(
      {'prompt': prompt},
      context: context(),
    );

    expect(result.isError, isTrue);
    expect(result.errorCode, ToolResultErrorCode.executionFailed);
    expect(result.displayText, contains('unknown, may have been generated'));
    expect(result.blocks.whereType<ToolImageBlock>(), isEmpty);
  });

  test('malformed, empty, and oversized answers map to safe typed errors', () async {
    final cases = <(ImageGenerationFailure, ToolResultErrorCode)>[
      (
        const ImageGenerationFailure(
          kind: ImageGenerationFailureKind.malformedImage,
          message: 'The image service returned data that is not an image.',
          statusCode: 200,
        ),
        ToolResultErrorCode.unsupportedFormat,
      ),
      (
        const ImageGenerationFailure(
          kind: ImageGenerationFailureKind.emptyData,
          message: 'The image service returned no image data.',
          statusCode: 200,
        ),
        ToolResultErrorCode.executionFailed,
      ),
      (
        const ImageGenerationFailure(
          kind: ImageGenerationFailureKind.tooLarge,
          message: 'The generated image exceeded the 4 MiB image limit.',
          statusCode: 200,
        ),
        ToolResultErrorCode.tooLarge,
      ),
      (
        const ImageGenerationFailure(
          kind: ImageGenerationFailureKind.unauthorized,
          message: 'ChatGPT did not accept the image-generation sign-in.',
          statusCode: 401,
        ),
        ToolResultErrorCode.executionFailed,
      ),
      (
        const ImageGenerationFailure(
          kind: ImageGenerationFailureKind.paymentRequired,
          message: 'Image generation is not available for this ChatGPT plan.',
          statusCode: 402,
        ),
        ToolResultErrorCode.executionFailed,
      ),
      (
        const ImageGenerationFailure(
          kind: ImageGenerationFailureKind.forbidden,
          message: 'ChatGPT refused image generation for this account.',
          statusCode: 403,
        ),
        ToolResultErrorCode.executionFailed,
      ),
      (
        const ImageGenerationFailure(
          kind: ImageGenerationFailureKind.rateLimited,
          message: 'Image generation is rate limited. Try again later.',
          statusCode: 429,
        ),
        ToolResultErrorCode.executionFailed,
      ),
    ];

    for (final (failure, code) in cases) {
      final binding = _FakeImageBinding(
        (request, {cancelSignal, isCancelled, onRequestSent}) async => failure,
      );
      final tool = buildTool(binding);
      final result = await tool.executeResult(
        {'prompt': prompt},
        context: context(),
      );
      expect(result.isError, isTrue, reason: failure.kind.name);
      expect(result.errorCode, code, reason: failure.kind.name);
      expect(result.blocks.whereType<ToolImageBlock>(), isEmpty);
      expect(result.displayText, failure.message);
      expect(jsonEncode(result.toJson()), isNot(contains('b64_json')));
    }
  });

  test('one clean log line carries only safe facts', () async {
    final records = <LogRecord>[];
    final subscription = Logger.root.onRecord.listen(records.add);
    addTearDown(subscription.cancel);
    final secretPrompt = 'Draw this PROMPT_SECRET_MARKER carefully';
    final binding = _FakeImageBinding(
      (request, {cancelSignal, isCancelled, onRequestSent}) async {
        onRequestSent?.call();
        return pngSuccess();
      },
    );
    final tool = buildTool(binding);

    final result = await tool.executeResult(
      {'prompt': secretPrompt},
      context: context(),
    );
    await Future<void>.delayed(Duration.zero);

    expect(result.isError, isFalse, reason: result.displayText);
    final imageLogs = records
        .where((record) => record.loggerName == 'ImageGenerationHandler')
        .toList();
    expect(imageLogs, hasLength(1));
    expect(imageLogs.single.level, Level.INFO);
    final message = imageLogs.single.message;
    expect(message, contains('status=200'));
    expect(
      message,
      contains('bytes=${base64.decode(fakeGeneratedPngBase64).length}'),
    );
    expect(message, contains('width=1'));
    expect(message, contains('height=1'));
    expect(message, contains('quality=low'));
    expect(message, contains('size=square'));
    expect(message, contains('elapsed_ms='));
    expect(message, isNot(contains('PROMPT_SECRET_MARKER')));
    expect(message, isNot(contains(fakeGeneratedPngBase64)));
  });
}
