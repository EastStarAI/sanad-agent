import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:logging/logging.dart';
import 'package:sanad_agent/capabilities/image/image_policy.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/permissions/workspace_policy.dart';
import 'package:sanad_agent/capabilities/runtime/tool_builders/generate_image_tool.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/tools/runtime/spec_backed_tool.dart';
import 'package:sanad_agent/core/models/persisted_tool_media.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/core/models/view_image_media_metadata.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/codex_image_binding.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/gemini_image_binding.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/image_generation_binding.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/openai_image_binding.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/opencode_zen_image_binding.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/openrouter_image_binding.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/xai_image_binding.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/secret_record.dart';
import 'package:sanad_agent/evolution/media/tool_result_media_store.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:test/test.dart';

import '../../support/image_generation_test_support.dart';
import '../../support/isolated_sanad_test_home.dart';
import '../../support/memory_provider_secret_store.dart';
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

class _RecordingCheckpointStore extends NoopSuspendedCheckpointStore {
  late SuspendedCheckpoint last;

  @override
  Future<void> save(SuspendedCheckpoint checkpoint) async => last = checkpoint;
}

class _FakeImageBinding implements ImageGenerationBinding {
  _FakeImageBinding(this._generate, {this.sourcePictureLimits});

  final Future<ImageGenerationOutcome> Function(
    ImageGenerationRequest request, {
    Future<void>? cancelSignal,
    bool Function()? isCancelled,
    void Function()? onRequestSent,
  })
  _generate;

  @override
  bool get acceptsSourcePicture => sourcePictureLimits != null;
  @override
  final ImageGenerationSourcePictureLimits? sourcePictureLimits;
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

class _ProviderImageBinding extends _FakeImageBinding
    implements ImageGenerationProviderInfo {
  _ProviderImageBinding(
    super._generate, {
    required this.providerIdentity,
    required this.providerName,
    required this.model,
    required this.isPaid,
    super.sourcePictureLimits,
  });

  @override
  final String providerIdentity;
  @override
  final String providerName;
  @override
  final String model;
  @override
  String get providerPlace => 'cloud';
  @override
  final bool isPaid;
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
  late _RecordingCheckpointStore checkpoints;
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
    checkpoints = _RecordingCheckpointStore();
    permissionManager = PermissionManager(
      policyStore: policyStore,
      platformRuntimeBridge: bridge,
      checkpointStore: checkpoints,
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

  BaseTool buildSourceTool(
    ImageGenerationBinding binding, {
    String? workspacePath,
    List<String> admittedAttachmentPaths = const [],
    Future<void> Function(String, Map<String, dynamic>, ToolContext?)?
    authorizeExternal,
  }) => buildGenerateImageTool(
    binding: binding,
    permissionManager: permissionManager,
    mediaStore: mediaStore,
    workspacePath: workspacePath,
    admittedAttachmentPaths: admittedAttachmentPaths,
    authorizeExternal: authorizeExternal,
  );

  File writeSourcePng(String path) {
    final file = File(path)..parent.createSync(recursive: true);
    return file..writeAsBytesSync(base64.decode(fakeGeneratedPngBase64));
  }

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
      {'tool_name': 'generate_image', 'execution_started': true},
      {
        'tool_name': 'generate_image',
        'execution_started': true,
        'request_sent': true,
      },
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

  test(
    'permission card names the provider and the API key spend, scoped to it',
    () async {
      Future<Map<String, dynamic>> ask(_ProviderImageBinding binding) async {
        final tool = buildTool(binding);
        final result = await tool.executeResult({
          'prompt': prompt,
        }, context: context());
        expect(result.isError, isFalse, reason: result.displayText);
        return bridge.lastPermissionPayload!;
      }

      final apiKey = _ProviderImageBinding(
        (request, {cancelSignal, isCancelled, onRequestSent}) async {
          onRequestSent?.call();
          return pngSuccess();
        },
        providerIdentity: 'openai:openai-inst-1',
        providerName: 'My OpenAI',
        model: 'gpt-image-2.6-flare',
        isPaid: true,
      );
      bridge.nextDecision = const {'allowed': true, 'scope': 'session'};
      final got = await ask(apiKey);
      final apiKeyInput = got['tool_input'] as Map<String, dynamic>;
      expect(apiKeyInput['provider'], 'My OpenAI');
      expect(apiKeyInput['model'], 'gpt-image-2.6-flare');
      expect(apiKeyInput['place'], 'cloud');
      expect(apiKeyInput['note'], contains('paid'));
      expect(apiKeyInput['note'], contains('API key'));
      expect(got['approval_key'], 'generate_image::openai:openai-inst-1');

      final checkpoint = checkpoints.last;
      final resumed = PermissionManager(
        policyStore: policyStore,
        platformRuntimeBridge: bridge,
        checkpointStore: checkpoints,
      );
      await resumed.applyResolvedDecision(
        permissionPayload: checkpoint.permissionPayload,
        decision: const {'allowed': true, 'scope': 'once'},
      );
      final resumedTool = buildGenerateImageTool(
        binding: apiKey,
        permissionManager: resumed,
        mediaStore: mediaStore,
      );
      final result = await resumedTool.executeResult(
        checkpoint.toolArguments,
        context: context(),
      );
      expect(result.isError, isFalse, reason: result.displayText);
      expect(bridge.requestCount, 1, reason: 'Resume uses the matching answer');

      final chatGpt = _ProviderImageBinding(
        (request, {cancelSignal, isCancelled, onRequestSent}) async {
          onRequestSent?.call();
          return pngSuccess();
        },
        providerIdentity: 'openai-codex:codex-inst-1',
        providerName: 'My ChatGPT',
        model: 'gpt-image-2',
        isPaid: false,
      );
      bridge.nextDecision = const {'allowed': true, 'scope': 'once'};
      final chatGptGot = await ask(chatGpt);
      expect(bridge.requestCount, 2, reason: 'OpenAI grant does not cover Codex');
      final chatGptInput = chatGptGot['tool_input'] as Map<String, dynamic>;
      expect(chatGptInput['provider'], 'My ChatGPT');
      expect(chatGptInput['model'], 'gpt-image-2');
      expect(chatGptInput['note'], 'One paid image.');
      expect(
        chatGptGot['approval_key'],
        'generate_image::openai-codex:codex-inst-1',
      );
    },
  );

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
    expect(result.displayText, isNot(contains('may be charged')));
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
    expect(result.displayText, contains('may be charged'));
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

  test('binding exceptions distinguish failure before and after send', () async {
    for (final sent in [false, true]) {
      final binding = _FakeImageBinding(
        (request, {cancelSignal, isCancelled, onRequestSent}) async {
          if (sent) onRequestSent?.call();
          throw StateError('private details');
        },
      );
      final result = await buildTool(binding).executeResult(
        {'prompt': prompt},
        context: context(),
      );
      expect(result.isError, isTrue);
      expect(result.displayText, isNot(contains('private details')));
      expect(result.displayText.contains('may be charged'), sent);
      expect(result.displayText.contains('Do not call this tool again'), sent);
    }
  });

  test('wire failures map to final typed tool errors with no media', () async {
    final repo = ProviderInstanceRepository.inMemory();
    final secrets = MemoryProviderSecretStore();
    final credentials = ProviderCredentialService(repo, secrets);
    const instanceId = 'wire-image-instance';
    final now = DateTime.utc(2026, 12, 31, 12);
    repo.createInstance(
      ProviderInstance(
        id: instanceId,
        templateId: 'openai-codex',
        displayName: 'Wire Codex',
        protocol: ProviderProtocol.openaiCompatible,
        authMethod: ProviderAuthMethod.deviceCode,
        status: InstanceStatus.ready,
        createdAt: now,
        updatedAt: now,
      ),
    );
    await credentials.writeOAuthBundle(
      instanceId,
      SecretRecord(
        instanceId: instanceId,
        accessToken: fakeCodexAccessToken(),
        expiresAt: now.add(const Duration(hours: 1)).millisecondsSinceEpoch,
        status: 'authenticated',
        authMethod: ProviderAuthMethod.deviceCode,
      ),
    );
    ImageGenerationBinding wire(
      http.Response response, {
      int? maxBase64Chars,
    }) => CodexImageBinding(
      instanceId: instanceId,
      credentials: credentials,
      clientFactory: () => MockClient((_) async => response),
      timeout: const Duration(seconds: 2),
      userAgent: 'SanadAgent/test',
      now: () => now,
      maxBase64Chars: maxBase64Chars ?? 65536,
      turnIdGenerator: () => 'wire-turn-1',
    );

    final marker = '{"error":"RAW_BODY_MARKER ${fakeCodexAccessToken()}"}';
    final cases = <(String, http.Response, ToolResultErrorCode, int?)>[
      ('401', http.Response(marker, 401), ToolResultErrorCode.executionFailed, null),
      ('402', http.Response(marker, 402), ToolResultErrorCode.executionFailed, null),
      ('403', http.Response(marker, 403), ToolResultErrorCode.executionFailed, null),
      ('429', http.Response(marker, 429), ToolResultErrorCode.executionFailed, null),
      (
        'empty',
        http.Response('{"data":[]}', 200),
        ToolResultErrorCode.executionFailed,
        null,
      ),
      (
        'malformed',
        http.Response('{"data":[{"b64_json":"%%%RAW_BODY_MARKER%%%"}]}', 200),
        ToolResultErrorCode.unsupportedFormat,
        null,
      ),
      (
        'oversized',
        http.Response(
          jsonEncode({'data': [{'b64_json': fakeGeneratedPngBase64}]}),
          200,
        ),
        ToolResultErrorCode.tooLarge,
        16,
      ),
      (
        'unpreparable',
        http.Response(
          // A PNG signature with no image behind it fails in preparation.
          '{"data":[{"b64_json":"iVBORw0KGgpicm9rZW4="}]}',
          200,
        ),
        ToolResultErrorCode.unsupportedFormat,
        null,
      ),
    ];
    for (final (label, response, code, max) in cases) {
      final result = await buildTool(
        wire(response, maxBase64Chars: max),
      ).executeResult({'prompt': prompt}, context: context());
      expect(result.isError, isTrue, reason: label);
      expect(result.errorCode, code, reason: label);
      expect(result.blocks.whereType<ToolImageBlock>(), isEmpty, reason: label);
      expect(result.displayText, isNot(contains('RAW_BODY_MARKER')), reason: label);
      if (response.statusCode == 200) {
        expect(
          'Do not call this tool again'.allMatches(result.displayText),
          hasLength(1),
          reason: label,
        );
        expect(result.displayText, contains('may be charged'), reason: label);
        expect(result.displayError, isNull, reason: label);
      } else {
        expect(result.displayText, isNot(contains('charged')), reason: label);
        expect(result.displayText, contains('user'), reason: label);
        // The model sentence stays in the tool text; the display error is
        // handed over apart so the Client never edits that text.
        expect(result.displayText, contains('Ask the user to resolve this'), reason: label);
        expect(result.displayError, isNotNull, reason: label);
        expect(result.displayError, isNot(contains('Ask the user')), reason: label);
        expect(result.displayError, isNot(contains('user')), reason: label);
      }
      expect(
        result.displayText,
        isNot(contains(fakeCodexAccessToken())),
        reason: label,
      );
    }
    final mediaFile = File(
      '${tempDir.path}/state/tool-media/$sessionId/'
      '${ViewImageMediaMetadata.mediaIdFor(sessionId: sessionId, toolCallId: toolCallId, blockIndex: 1)}',
    );
    expect(mediaFile.existsSync(), isFalse);
  });

  for (final (width, height, transparent) in [
    (1254, 1254, false),
    (1536, 1024, true),
  ]) {
    final mime = transparent ? 'image/png' : 'image/jpeg';
    test('a ${width}x$height picture above 4 MiB is kept as $mime', () async {
      final random = Random(1350);
      final noise = img.Image(
        width: width,
        height: height,
        numChannels: transparent ? 4 : 3,
      );
      for (final pixel in noise) {
        // Leave transparent rows that the worker can compress losslessly.
        if (transparent && pixel.y >= height ~/ 3) continue;
        pixel.setRgba(
          random.nextInt(256),
          random.nextInt(256),
          random.nextInt(256),
          255,
        );
      }
      final b64 = base64.encode(
        img.encodePng(noise, level: transparent ? 0 : 1),
      );
      expect(b64.length, greaterThan(ImagePolicy.maxBase64Chars));

      final repo = ProviderInstanceRepository.inMemory();
      final credentials = ProviderCredentialService(
        repo,
        MemoryProviderSecretStore(),
      );
      repo.createInstance(
        ProviderInstance(
          id: 'large-image-instance',
          templateId: 'openai-codex',
          displayName: 'Large Codex',
          protocol: ProviderProtocol.openaiCompatible,
          authMethod: ProviderAuthMethod.deviceCode,
          status: InstanceStatus.ready,
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
        ),
      );
      await credentials.writeOAuthBundle(
        'large-image-instance',
        SecretRecord(
          instanceId: 'large-image-instance',
          accessToken: fakeCodexAccessToken(),
          status: 'authenticated',
          authMethod: ProviderAuthMethod.deviceCode,
        ),
      );
      // Default limits: this is the production binding.
      final binding = CodexImageBinding(
        instanceId: 'large-image-instance',
        credentials: credentials,
        clientFactory: () => MockClient(
          (_) async => http.Response(
            jsonEncode({
              'data': [
                {'b64_json': b64},
              ],
            }),
            200,
          ),
        ),
      );

      final result = await buildTool(
        binding,
      ).executeResult({'prompt': prompt}, context: context());

      expect(result.isError, isFalse, reason: result.displayText);
      final image = result.blocks.last as ToolImageBlock;
      expect(image.mimeType, mime);
      expect(image.width, width);
      expect(image.height, height);
      expect(
        image.dataBase64.length,
        lessThanOrEqualTo(ImagePolicy.maxBase64Chars),
      );
      final prepared = base64.decode(image.dataBase64);
      final clientMedia = ViewImageMediaMetadata.project(
        sessionId: sessionId,
        toolName: 'generate_image',
        toolCallId: toolCallId,
        result: result,
      )!;
      expect(clientMedia.mimeType, mime);
      expect(clientMedia.width, width);
      expect(clientMedia.height, height);
      expect(clientMedia.availability, CanonicalMediaAvailability.available);
      if (transparent) {
        final decoded = img.decodePng(prepared)!;
        expect(decoded.getPixel(0, height - 1).a, 0);
        expect(decoded.getPixel(0, 0).a, 255);
      }
      final stored = mediaStore.readVerifiedSync(
        sessionId: sessionId,
        media: PersistedToolImageMedia(
          mediaId: clientMedia.mediaId,
          mimeType: clientMedia.mimeType,
          width: clientMedia.width,
          height: clientMedia.height,
          blockIndex: 1,
          sha256: sha256.convert(prepared).toString(),
          sizeBytes: prepared.length,
        ),
      );
      expect(stored, prepared);
    });
  }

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

  group('source picture', () {
    _FakeImageBinding acceptingBinding() => _FakeImageBinding(
      (request, {cancelSignal, isCancelled, onRequestSent}) async {
        onRequestSent?.call();
        return pngSuccess();
      },
      sourcePictureLimits: testSourcePictureLimits,
    );

    test('workspace picture is sent once and the result is stored', () async {
      final source = writeSourcePng('${workspaceDir.path}/source.png');
      final original = source.readAsBytesSync();
      final binding = acceptingBinding();
      final tool = buildSourceTool(binding, workspacePath: workspaceDir.path);

      final result = await tool.executeResult({
        'prompt': prompt,
        'image_path': 'source.png',
      }, context: context());

      expect(result.isError, isFalse, reason: result.displayText);
      expect(binding.requests, hasLength(1));
      final picture = binding.requests.single.sourcePicture;
      expect(picture, isNotNull);
      expect(picture!.dataUri, startsWith('data:image/png;base64,'));
      final sent = base64.decode(picture.dataUri.split(',').last);
      expect(ImagePolicy.sniffMimeType(sent), 'image/png');
      expect(source.readAsBytesSync(), original);
      expect(checkpoints.last.toolArguments['image_path'], 'source.png');
      final image = result.blocks.last as ToolImageBlock;
      expect(image.dataBase64, fakeGeneratedPngBase64);
      expect(bridge.requestCount, 1);
      final note =
          (bridge.lastPermissionPayload!['tool_input'] as Map)['note']
              as String;
      expect(note, contains('picture is sent'));
    });

    test('conversation attachment is accepted without a workspace', () async {
      final attachment = writeSourcePng(
        '${tempDir.path}/state/attachments/session-1/pic.png',
      );
      final binding = acceptingBinding();
      final tool = buildSourceTool(
        binding,
        admittedAttachmentPaths: [attachment.path],
      );

      final result = await tool.executeResult({
        'prompt': prompt,
        'image_path': attachment.path,
      }, context: context());

      expect(result.isError, isFalse, reason: result.displayText);
      expect(binding.requests.single.sourcePicture, isNotNull);
    });

    test('each refused source fails before the paid permission', () async {
      writeSourcePng('${workspaceDir.path}/ok.png');
      File('${workspaceDir.path}/notes.txt').writeAsStringSync('not a picture');
      final oversized = File('${workspaceDir.path}/big.png');
      final handle = oversized.openSync(mode: FileMode.write);
      handle.truncateSync(ImagePolicy.maxInputBytes + 1);
      handle.closeSync();
      expect(oversized.lengthSync(), ImagePolicy.maxInputBytes + 1);
      final outside = writeSourcePng('${tempDir.path}/outside.png');
      Directory('${workspaceDir.path}/folder').createSync();

      final cases = <(String, Object?, ToolResultErrorCode)>[
        ('null', null, ToolResultErrorCode.invalidInput),
        ('two paths', ['ok.png', 'ok.png'], ToolResultErrorCode.invalidInput),
        ('missing', 'missing.png', ToolResultErrorCode.notFound),
        ('directory', 'folder', ToolResultErrorCode.invalidInput),
        ('non-image', 'notes.txt', ToolResultErrorCode.unsupportedFormat),
        ('link', 'https://example.com/a.png', ToolResultErrorCode.invalidInput),
        ('UNC', r'\\server\share\a.png', ToolResultErrorCode.invalidInput),
        ('UNC slashes', '//server/share/a.png', ToolResultErrorCode.invalidInput),
        ('UNC mixed', r'/\server\share\a.png', ToolResultErrorCode.invalidInput),
        ('UNC file link', 'file:////server/share/a.png', ToolResultErrorCode.invalidInput),
        ('too large', 'big.png', ToolResultErrorCode.tooLarge),
        ('outside', outside.path, ToolResultErrorCode.permissionDenied),
      ];
      for (final (label, path, code) in cases) {
        final binding = acceptingBinding();
        final tool = buildSourceTool(
          binding,
          workspacePath: workspaceDir.path,
          authorizeExternal: (canonicalPath, arguments, context) async =>
              throw StateError('denied'),
        );
        final result = await tool.executeResult({
          'prompt': prompt,
          'image_path': path,
        }, context: context());
        expect(result.isError, isTrue, reason: label);
        expect(result.errorCode, code, reason: label);
        expect(bridge.requestCount, 0, reason: label);
        expect(binding.requests, isEmpty, reason: label);
      }
    });

    test('an unavailable admitted attachment fails before permission', () async {
      final missing =
          '${tempDir.path}/state/attachments/session-1/missing.png';
      final binding = acceptingBinding();
      final tool = buildSourceTool(
        binding,
        admittedAttachmentPaths: [missing],
      );

      final result = await tool.executeResult({
        'prompt': prompt,
        'image_path': missing,
      }, context: context());

      expect(result.isError, isTrue);
      expect(result.errorCode, ToolResultErrorCode.notFound);
      expect(bridge.requestCount, 0);
      expect(binding.requests, isEmpty);
    });

    test('provider without source-picture support refuses before asking', () async {
      writeSourcePng('${workspaceDir.path}/source.png');
      final binding = _FakeImageBinding(
        (request, {cancelSignal, isCancelled, onRequestSent}) async =>
            pngSuccess(),
      );
      final tool = buildSourceTool(binding, workspacePath: workspaceDir.path);

      final result = await tool.executeResult({
        'prompt': prompt,
        'image_path': 'source.png',
      }, context: context());

      expect(result.isError, isTrue);
      expect(result.errorCode, ToolResultErrorCode.invalidInput);
      expect(result.displayText, contains('does not accept a source picture'));
      expect(bridge.requestCount, 0);
      expect(binding.requests, isEmpty);
    });

    test('source picture is offered only when the provider accepts it', () {
      List<String> properties(ImageGenerationBinding binding) {
        final spec =
            (buildTool(binding) as ToolSpecProvider).toolSpec.inputSchema;
        return ((spec['properties'] as Map).keys).cast<String>().toList();
      }

      expect(properties(_FakeImageBinding((_, {cancelSignal, isCancelled, onRequestSent}) async => pngSuccess())), [
        'prompt',
        'quality',
        'size',
      ]);
      expect(properties(acceptingBinding()), contains('image_path'));

      final repo = ProviderInstanceRepository.inMemory();
      final credentials = ProviderCredentialService(
        repo,
        MemoryProviderSecretStore(),
      );
      final client = MockClient((_) async => http.Response('{}', 200));
      expect(
        properties(
          GeminiImageBinding(
            instanceId: 'gemini-spec-instance',
            credentials: credentials,
            instances: repo,
            clientFactory: () => client,
          ),
        ),
        contains('image_path'),
      );
      expect(
        properties(
          XaiImageBinding(
            instanceId: 'xai-spec-instance',
            credentials: credentials,
            instances: repo,
            clientFactory: () => client,
          ),
        ),
        contains('image_path'),
      );
      expect(
        properties(
          OpenRouterImageBinding(
            instanceId: 'openrouter-spec-instance',
            credentials: credentials,
            instances: repo,
            clientFactory: () => client,
          ),
        ),
        contains('image_path'),
      );
      expect(
        properties(
          OpenCodeZenImageBinding(
            instanceId: 'zen-spec-instance',
            credentials: credentials,
            instances: repo,
            clientFactory: () => client,
          ),
        ),
        isNot(contains('image_path')),
      );
    });

    test('paid permission refusal with a picture sends nothing', () async {
      writeSourcePng('${workspaceDir.path}/source.png');
      bridge.nextDecision = const {'allowed': false, 'scope': 'once'};
      final binding = acceptingBinding();
      final tool = buildSourceTool(binding, workspacePath: workspaceDir.path);

      final result = await tool.executeResult({
        'prompt': prompt,
        'image_path': 'source.png',
      }, context: context());

      expect(result.errorCode, ToolResultErrorCode.permissionDenied);
      expect(bridge.requestCount, 1);
      expect(binding.requests, isEmpty);
    });

    test(
      'remembered text-only approval never approves sending a picture',
      () async {
        writeSourcePng('${workspaceDir.path}/source.png');
        final binding = _ProviderImageBinding(
          (request, {cancelSignal, isCancelled, onRequestSent}) async =>
              pngSuccess(),
          sourcePictureLimits: testSourcePictureLimits,
          providerIdentity: 'openai:openai-inst-1',
          providerName: 'My OpenAI',
          model: 'gpt-image-2.6-flare',
          isPaid: true,
        );
        final tool = buildSourceTool(binding, workspacePath: workspaceDir.path);
        bridge.nextDecision = const {'allowed': true, 'scope': 'session'};
        expect(
          (await tool.executeResult({
            'prompt': prompt,
          }, context: context())).isError,
          isFalse,
        );

        bridge.nextDecision = const {'allowed': false, 'scope': 'once'};
        final result = await tool.executeResult({
          'prompt': prompt,
          'image_path': 'source.png',
        }, context: ToolContext(sessionId: sessionId, toolCallId: 'call-edit'));

        expect(result.errorCode, ToolResultErrorCode.permissionDenied);
        expect(bridge.requestCount, 2);
        expect(binding.requests.single.sourcePicture, isNull);
      },
    );

    test('paid permission names the provider the picture is sent to', () async {
      writeSourcePng('${workspaceDir.path}/source.png');
      final binding = _ProviderImageBinding(
        (request, {cancelSignal, isCancelled, onRequestSent}) async {
          onRequestSent?.call();
          return pngSuccess();
        },
        sourcePictureLimits: testSourcePictureLimits,
        providerIdentity: 'openai:openai-inst-1',
        providerName: 'My OpenAI',
        model: 'gpt-image-2.6-flare',
        isPaid: true,
      );
      final tool = buildSourceTool(binding, workspacePath: workspaceDir.path);

      final result = await tool.executeResult({
        'prompt': prompt,
        'image_path': 'source.png',
      }, context: context());

      expect(result.isError, isFalse, reason: result.displayText);
      final input = bridge.lastPermissionPayload!['tool_input'] as Map;
      expect(input['provider'], 'My OpenAI');
      expect(input['note'], contains('One paid image on your API key.'));
      expect(input['note'], contains('picture is sent to My OpenAI'));
    });

    test('a picture above the auto edge is sent byte-for-byte', () async {
      final image = img.Image(width: 2600, height: 2100, numChannels: 3);
      img.fill(image, color: img.ColorRgb8(30, 120, 200));
      final original = img.encodeJpg(image, quality: 85);
      final source = File('${workspaceDir.path}/wide.jpg')
        ..writeAsBytesSync(original);
      final binding = acceptingBinding();
      final tool = buildSourceTool(binding, workspacePath: workspaceDir.path);

      final result = await tool.executeResult({
        'prompt': prompt,
        'image_path': 'wide.jpg',
      }, context: context());

      expect(result.isError, isFalse, reason: result.displayText);
      final dataUri = binding.requests.single.sourcePicture!.dataUri;
      expect(dataUri, startsWith('data:image/jpeg;base64,'));
      expect(base64.decode(dataUri.split(',').last), original);
      expect(source.readAsBytesSync(), original);
    });

    test('a picture above the 4 MiB encoded cap is sent byte-for-byte', () async {
      final random = Random(877);
      final noise = img.Image(width: 1100, height: 1100, numChannels: 3);
      for (final pixel in noise) {
        pixel.setRgb(
          random.nextInt(256),
          random.nextInt(256),
          random.nextInt(256),
        );
      }
      final original = img.encodePng(noise, level: 1);
      expect(
        ImagePolicy.base64LengthForBytes(original.length),
        greaterThan(ImagePolicy.maxBase64Chars),
      );
      File('${workspaceDir.path}/heavy.png').writeAsBytesSync(original);
      final binding = acceptingBinding();
      final tool = buildSourceTool(binding, workspacePath: workspaceDir.path);

      final result = await tool.executeResult({
        'prompt': prompt,
        'image_path': 'heavy.png',
      }, context: context());

      expect(result.isError, isFalse, reason: result.displayText);
      final dataUri = binding.requests.single.sourcePicture!.dataUri;
      expect(dataUri, startsWith('data:image/png;base64,'));
      expect(base64.decode(dataUri.split(',').last), original);
    });

    test('a provider format limit refuses the picture before permission', () async {
      writeSourcePng('${workspaceDir.path}/source.png');
      final binding = _FakeImageBinding(
        (request, {cancelSignal, isCancelled, onRequestSent}) async =>
            pngSuccess(),
        sourcePictureLimits: const ImageGenerationSourcePictureLimits(
          mimeTypes: {'image/jpeg'},
          maxEncodedDataUrlChars: 1000000,
        ),
      );
      final tool = buildSourceTool(binding, workspacePath: workspaceDir.path);

      final result = await tool.executeResult({
        'prompt': prompt,
        'image_path': 'source.png',
      }, context: context());

      expect(result.isError, isTrue);
      expect(result.errorCode, ToolResultErrorCode.unsupportedFormat);
      expect(result.displayText, contains('does not accept'));
      expect(bridge.requestCount, 0);
      expect(binding.requests, isEmpty);
    });

    test('a picture above the provider data-URL limit is refused before permission', () async {
      final repo = ProviderInstanceRepository.inMemory();
      final secrets = MemoryProviderSecretStore();
      final credentials = ProviderCredentialService(repo, secrets);
      const instanceId = 'openai-limit-instance';
      final now = DateTime.utc(2026, 12, 31, 12);
      repo.createInstance(
        ProviderInstance(
          id: instanceId,
          templateId: 'openai',
          displayName: 'OpenAI',
          protocol: ProviderProtocol.openaiCompatible,
          authMethod: ProviderAuthMethod.apiKey,
          baseUrl: 'https://api.openai.com/v1',
          status: InstanceStatus.ready,
          createdAt: now,
          updatedAt: now,
        ),
      );
      await secrets.write(
        instanceId,
        SecretRecord(
          instanceId: instanceId,
          apiKey: 'sk-test-source-limit',
          authMethod: ProviderAuthMethod.apiKey,
          status: 'configured',
        ),
      );
      var sends = 0;
      final binding = OpenAiImageBinding(
        instanceId: instanceId,
        credentials: credentials,
        instances: repo,
        clientFactory: () => MockClient((_) async {
          sends++;
          return http.Response('{}', 200);
        }),
      );
      final big = img.Image(width: 2300, height: 2300, numChannels: 3);
      img.fill(big, color: img.ColorRgb8(1, 2, 3));
      final png = img.encodePng(big, level: 0);
      expect(png.length, lessThanOrEqualTo(ImagePolicy.maxInputBytes));
      expect(
        'data:image/png;base64,'.length +
            ImagePolicy.base64LengthForBytes(png.length),
        greaterThan(openAiImageEditMaxImageUrlChars),
      );
      File('${workspaceDir.path}/big-valid.png').writeAsBytesSync(png);
      final tool = buildSourceTool(binding, workspacePath: workspaceDir.path);

      final result = await tool.executeResult({
        'prompt': prompt,
        'image_path': 'big-valid.png',
      }, context: context());

      expect(result.isError, isTrue);
      expect(result.errorCode, ToolResultErrorCode.tooLarge);
      expect(
        result.displayText,
        contains('too large for the selected image provider'),
      );
      expect(bridge.requestCount, 0);
      expect(sends, 0);

      // The same refusal through the real Gemini binding, whose documented
      // 20 MB inline ceiling sits below the shared local input ceiling. The
      // provider-limit check runs on the sniffed type and length, before any
      // decoding, so a signature plus padding is a sufficient fixture.
      const geminiInstanceId = 'gemini-limit-instance';
      repo.createInstance(
        ProviderInstance(
          id: geminiInstanceId,
          templateId: 'gemini',
          displayName: 'Gemini',
          protocol: ProviderProtocol.openaiCompatible,
          authMethod: ProviderAuthMethod.apiKey,
          baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai',
          status: InstanceStatus.ready,
          createdAt: now,
          updatedAt: now,
        ),
      );
      await secrets.write(
        geminiInstanceId,
        SecretRecord(
          instanceId: geminiInstanceId,
          apiKey: 'sk-test-source-limit',
          authMethod: ProviderAuthMethod.apiKey,
          status: 'configured',
        ),
      );
      var geminiSends = 0;
      final geminiBinding = GeminiImageBinding(
        instanceId: geminiInstanceId,
        credentials: credentials,
        instances: repo,
        clientFactory: () => MockClient((_) async {
          geminiSends++;
          return http.Response('{}', 200);
        }),
      );
      final geminiFile = File('${workspaceDir.path}/big-gemini.png');
      final geminiHandle = geminiFile.openSync(mode: FileMode.append);
      geminiHandle.writeFromSync(const [
        0x89,
        0x50,
        0x4E,
        0x47,
        0x0D,
        0x0A,
        0x1A,
        0x0A,
      ]);
      geminiHandle.truncateSync(20500000);
      geminiHandle.closeSync();
      expect(
        geminiFile.lengthSync(),
        lessThanOrEqualTo(ImagePolicy.maxInputBytes),
      );
      expect(
        'data:image/png;base64,'.length +
            ImagePolicy.base64LengthForBytes(geminiFile.lengthSync()),
        greaterThan(geminiImageSourcePictureLimits.maxEncodedDataUrlChars),
      );
      bridge.requestCount = 0;
      final geminiResult = await buildSourceTool(
        geminiBinding,
        workspacePath: workspaceDir.path,
      ).executeResult({
        'prompt': prompt,
        'image_path': 'big-gemini.png',
      }, context: context());
      expect(geminiResult.isError, isTrue);
      expect(geminiResult.errorCode, ToolResultErrorCode.tooLarge);
      expect(
        geminiResult.displayText,
        contains('too large for the selected image provider'),
      );
      expect(bridge.requestCount, 0);
      expect(geminiSends, 0);
    });

    test('cancellation after the external permission cancels before reading', () async {
      final outside = writeSourcePng('${tempDir.path}/outside.png');
      final scope = RunCancellationScope(
        sessionId: sessionId,
        runId: 'run-source-cancel',
        workItemId: null,
        generation: 1,
      );
      var reads = 0;
      final binding = acceptingBinding();
      final tool = buildGenerateImageTool(
        binding: binding,
        permissionManager: permissionManager,
        mediaStore: mediaStore,
        workspacePath: workspaceDir.path,
        authorizeExternal: (path, arguments, context) async {
          await scope.cancel();
        },
        readBytes: (path) async {
          reads++;
          return File(path).readAsBytes();
        },
      );

      final result = await tool.executeResult({
        'prompt': prompt,
        'image_path': outside.path,
      }, context: ToolContext(
        sessionId: sessionId,
        toolCallId: toolCallId,
        cancellationScope: scope,
      ));

      expect(result.isError, isTrue);
      expect(result.displayText, contains('cancelled before a request was sent'));
      expect(reads, 0);
      expect(bridge.requestCount, 0);
      expect(binding.requests, isEmpty);
    });
  });
}
