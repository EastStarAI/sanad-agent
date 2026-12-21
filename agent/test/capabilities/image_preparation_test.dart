import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:sanad_agent/capabilities/image/image_policy.dart';
import 'package:sanad_agent/capabilities/image/image_preparation.dart';
import 'package:sanad_agent/capabilities/runtime/workspace_path_resolver.dart';
import 'package:sanad_agent/capabilities/runtime/workspace_tools/view_image_handler.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/tools/system/screenshot_tool.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/core/models/user_attachment.dart';
import 'package:sanad_agent/core/provider_runtime/route_capability_resolver.dart';
import 'package:sanad_agent/engine/adapters/base_openai_adapter.dart';
import 'package:sanad_agent/engine/adapters/codex_responses_adapter.dart';
import 'package:sanad_agent/engine/adapters/image_preparation_context.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/engine/adapters/provider_profile.dart';
import 'package:sanad_agent/engine/adapters/tool_result_wire_codec.dart';
import 'package:sanad_agent/capabilities/image/image_worker.dart';
import 'package:sanad_agent/evolution/attachments/attachment_store.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/infrastructure/platform/automation_service_interface.dart';
import 'package:test/test.dart';

final class _FakeAutomationService implements AutomationServiceInterface {
  _FakeAutomationService(this.screenshotBytes);

  final List<int> screenshotBytes;

  @override
  Future<bool> checkPermissions() async => true;

  @override
  Future<bool> requestPermissions() async => true;

  @override
  Future<List<int>> takeScreenshot() async => screenshotBytes;

  @override
  Future<void> simulateMouse({
    required String action,
    int? x,
    int? y,
    int? dx,
    int? dy,
  }) async {}

  @override
  Future<void> simulateKeyboard({
    required String action,
    String? text,
    List<String>? keys,
  }) async {}
}

Uint8List _buildLarge16BitPng() {
  final image = img.Image(
    width: 1320,
    height: 2868,
    format: img.Format.uint16,
    numChannels: 3,
  );
  final data = (image.data as img.ImageDataUint16).data;
  final noisyValues = 620 * 1320 * 3;
  var state = 0x12345678;
  for (var i = 0; i < noisyValues && i < data.length; i++) {
    state = (state * 1664525 + 1013904223) & 0xffffffff;
    data[i] = (state >> 16) & 0xffff;
  }
  return Uint8List.fromList(img.encodePng(image, level: 6));
}

UserAttachment _createAttachment({
  required String scratchPath,
  required String id,
  required String safeName,
  required String mimeType,
  required List<int> bytes,
}) {
  final dir = Directory('$scratchPath/attachments/$id')
    ..createSync(recursive: true);
  File('${dir.path}/payload').writeAsBytesSync(bytes);
  return UserAttachment(
    id: id,
    safeName: safeName,
    mimeType: mimeType,
    sizeBytes: bytes.length,
    sha256: sha256.convert(bytes).toString(),
    kind: UserAttachmentKind.image,
    status: UserAttachmentStatus.available,
    agentLocalReference: 'attachments/$id/payload',
    mediaId: 'media-$id',
  );
}

String _dataUriFromOpenAiBody(
  Map<String, dynamic> body, {
  required String attachmentId,
}) {
  final messages = body['messages'] as List;
  for (final raw in messages) {
    final message = raw as Map<String, dynamic>;
    if (message['role'] != 'user') continue;
    final content = message['content'];
    if (content is! List) continue;
    for (final part in content) {
      final map = part as Map<String, dynamic>;
      if (map['type'] == 'image_url') {
        return ((map['image_url'] as Map)['url'] as String);
      }
    }
  }
  throw StateError('No image part for $attachmentId');
}

List<int> _decodeDataUri(String uri) {
  final comma = uri.indexOf(',');
  return base64Decode(uri.substring(comma + 1));
}

String _mimeFromDataUri(String uri) =>
    uri.substring('data:'.length, uri.indexOf(';base64,'));

void main() {
  late Uint8List largePng;
  late Directory scratch;
  late AgentStateDatabase db;
  late AttachmentStore store;

  setUpAll(() {
    largePng = _buildLarge16BitPng();
  });

  setUp(() {
    scratch = Directory.systemTemp.createTempSync('sanad-635-prep-');
    setSanadStateHomeOverride(scratch.path);
    setSanadHomeOverride(scratch.path);
    getIt.registerSingleton<Config>(Config());
    db = AgentStateDatabase.inMemory();
    store = AttachmentStore(db, stateHome: scratch.path);
  });

  tearDown(() {
    getIt.reset();
    db.dispose();
    setSanadStateHomeOverride(null);
    setSanadHomeOverride(null);
    if (scratch.existsSync()) scratch.deleteSync(recursive: true);
  });

  test(
    'Task 635: reported-size 16-bit PNG prepares identically for user and tool paths',
    () async {
      expect(largePng.length, greaterThan(3 * 1024 * 1024));
      expect(largePng.length, lessThanOrEqualTo(UserAttachmentPolicy.maxFileBytes));
      expect(
        ImagePolicy.base64LengthForBytes(largePng.length),
        greaterThan(ImagePolicy.maxBase64Chars),
      );
      final diskHashBefore = sha256.convert(largePng).toString();

      final attachment = _createAttachment(
        scratchPath: scratch.path,
        id: 'large-1',
        safeName: 'IMG_0263.PNG',
        mimeType: 'image/png',
        bytes: largePng,
      );
      final userMessage = Message(
        role: MessageRole.user,
        content: 'Inspect this image',
        attachments: [attachment],
      );
      final historyBefore = jsonEncode(
        [userMessage].map((m) => m.toJson()).toList(),
      );

      final adapter = BaseOpenAIAdapter(
        getIt<Config>(),
        const ProviderProfile(name: 'openai', apiMode: 'chat'),
        baseUrlOverride: 'https://example.test/v1',
        apiKeyOverride: 'test',
        defaultModelOverride: 'vision-model',
      );
      const options = LLMRequestOptions(
        sessionId: 'session-635',
        routeCapabilityProfile: RouteCapabilityProfile(
          providerInstanceId: 'openai',
          modelId: 'vision-model',
          imageSupport: RouteImageSupport.supported,
          evidenceSource: 'test_fixture',
        ),
      );

      final body = await adapter.buildRequestBody(
        [userMessage],
        resolvedModel: 'vision-model',
        options: options.copyWith(attachmentStore: store),
      );
      final userUri = _dataUriFromOpenAiBody(body, attachmentId: 'large-1');
      final userBytes = _decodeDataUri(userUri);
      final userMime = _mimeFromDataUri(userUri);
      final userBase64 = userUri.substring(userUri.indexOf(',') + 1);
      expect(userBase64.length, lessThanOrEqualTo(ImagePolicy.maxBase64Chars));
      expect(userMime, 'image/jpeg', reason: 'large opaque PNG normalizes');
      expect(userBytes.length, lessThan(largePng.length));

      // Canonical history and on-disk bytes are unchanged.
      expect(
        jsonEncode([userMessage].map((m) => m.toJson()).toList()),
        historyBefore,
      );
      expect(
        sha256.convert(
          File('${scratch.path}/attachments/large-1/payload').readAsBytesSync(),
        ).toString(),
        diskHashBefore,
      );

      // Real view_image producer at the same detail.
      final workspace = Directory('${scratch.path}/workspace')..createSync();
      File('${workspace.path}/large.png').writeAsBytesSync(largePng);
      final handler = ViewImageHandler(const WorkspacePathResolver());
      final viewResult = await handler.executeResult(
        {'path': 'large.png', 'detail': 'auto'},
        workspacePath: workspace.path,
        admittedAttachmentPaths: const [],
        authorizeExternal: (path, arguments, context) async {},
        context: ToolContext(
          sessionId: 'session-635',
          imageSupport: RouteImageSupport.supported,
        ),
      );
      expect(viewResult.isError, isFalse);
      final viewBlock = viewResult.blocks
          .whereType<ToolImageBlock>()
          .single;
      expect(viewBlock.mimeType, userMime);
      expect(base64Decode(viewBlock.dataBase64), userBytes);

      // Real screenshot producer injecting the same capture.
      final captureDir = Directory('${scratch.path}/captures')..createSync();
      final shotTool = ScreenshotTool(
        automationService: _FakeAutomationService(largePng),
        screenshotDirectory: captureDir,
      );
      final shotResult = await shotTool.executeResult(
        const {},
        context: ToolContext(
          sessionId: 'session-635',
          imageSupport: RouteImageSupport.supported,
        ),
      );
      final shotBlock = shotResult.blocks.whereType<ToolImageBlock>().single;
      expect(shotBlock.mimeType, userMime);
      expect(shotBlock.width, viewBlock.width);
      expect(shotBlock.height, viewBlock.height);
      expect(base64Decode(shotBlock.dataBase64), userBytes);

      // Replay of an already-prepared tool block projects without re-encoding.
      final toolMessage = Message(
        role: MessageRole.tool,
        content: viewResult.displayText,
        toolCallId: 'call_view',
        toolResult: viewResult,
      );
      final assistant = Message(
        role: MessageRole.assistant,
        toolCalls: [
          ToolCall(
            id: 'call_view',
            name: 'view_image',
            arguments: const {'path': 'large.png'},
          ),
        ],
      );
      final replayBody = await adapter.buildRequestBody(
        [assistant, toolMessage],
        resolvedModel: 'vision-model',
        options: options,
      );
      final replayJson = jsonEncode(replayBody);
      expect(replayJson, contains(viewBlock.dataBase64));
      expect(
        ImagePolicy.base64LengthForBytes(largePng.length),
        greaterThan(viewBlock.dataBase64.length),
      );
    },
  );

  test('Task 635: large user image measurement does not overflow', () async {
    final attachment = _createAttachment(
      scratchPath: scratch.path,
      id: 'large-measure',
      safeName: 'IMG_0263.PNG',
      mimeType: 'image/png',
      bytes: largePng,
    );
    final adapter = BaseOpenAIAdapter(
      getIt<Config>(),
      const ProviderProfile(name: 'openai', apiMode: 'chat'),
      baseUrlOverride: 'https://example.test/v1',
      apiKeyOverride: 'test',
      defaultModelOverride: 'vision-model',
    );
    const options = LLMRequestOptions(
      sessionId: 'session-635',
      routeCapabilityProfile: RouteCapabilityProfile(
        providerInstanceId: 'openai',
        modelId: 'vision-model',
        imageSupport: RouteImageSupport.supported,
        evidenceSource: 'test_fixture',
      ),
    );
    final measurement = await adapter.measureInput(
      [
        Message(
          role: MessageRole.user,
          content: 'Inspect',
          attachments: [attachment],
        ),
      ],
      modelOverride: 'vision-model',
      options: options.copyWith(attachmentStore: store),
    );
    expect(measurement, isNotNull);
    expect(measurement!.estimatedTokens, greaterThan(0));
  });


  test('Task 635: Codex measure and build handle the reported-size PNG', () async {
    final attachment = _createAttachment(
      scratchPath: scratch.path,
      id: 'large-codex',
      safeName: 'IMG_0263.PNG',
      mimeType: 'image/png',
      bytes: largePng,
    );
    final adapter = CodexResponsesAdapter(
      getIt<Config>(),
      const ProviderProfile(
        name: 'openai-codex',
        defaultBaseUrl: 'https://chatgpt.com/backend-api/codex',
        fallbackModels: ['gpt-5.4'],
        apiMode: 'codex_responses',
      ),
      baseUrlOverride: 'https://example.test/codex',
      apiKeyOverride: 'test',
      defaultModelOverride: 'gpt-5.4',
    );
    const options = LLMRequestOptions(
      sessionId: 'session-635',
      routeCapabilityProfile: RouteCapabilityProfile(
        providerInstanceId: 'openai-codex',
        modelId: 'gpt-5.4',
        imageSupport: RouteImageSupport.supported,
        evidenceSource: 'test_fixture',
      ),
    );
    final history = [
      Message(
        role: MessageRole.user,
        content: 'Inspect',
        attachments: [attachment],
      ),
    ];
    final measurement = await adapter.measureInput(
      history,
      modelOverride: 'gpt-5.4',
      options: options.copyWith(attachmentStore: store),
    );
    expect(measurement, isNotNull);
    expect(measurement!.estimatedTokens, greaterThan(0));

    var requests = 0;
    final responseAdapter = CodexResponsesAdapter(
      getIt<Config>(),
      const ProviderProfile(
        name: 'openai-codex',
        defaultBaseUrl: 'https://chatgpt.com/backend-api/codex',
        fallbackModels: ['gpt-5.4'],
        apiMode: 'codex_responses',
      ),
      baseUrlOverride: 'https://example.test/codex',
      apiKeyOverride: 'test',
      defaultModelOverride: 'gpt-5.4',
      client: MockClient((request) async {
        requests++;
        expect(request.body, contains('input_image'));
        expect(
          request.body,
          isNot(contains(base64Encode(largePng))),
        );
        return http.Response('{"error":"unexpected"}', 500);
      }),
    );
    await expectLater(
      responseAdapter.generateResponse(
        history,
        modelOverride: 'gpt-5.4',
        options: options.copyWith(attachmentStore: store),
      ),
      throwsA(isA<Exception>()),
    );
    expect(requests, greaterThan(0));
  });

  test('Task 635: cancelled preparation context prevents any HTTP request', () async {
    final attachment = _createAttachment(
      scratchPath: scratch.path,
      id: 'cancel-http',
      safeName: 'cancel.png',
      mimeType: 'image/png',
      bytes: largePng,
    );
    final context = ImagePreparationContext(
      attachmentStore: store,
      generation: 1,
    )..cancel();
    var requests = 0;
    final adapter = BaseOpenAIAdapter(
      getIt<Config>(),
      const ProviderProfile(name: 'openai', apiMode: 'chat'),
      baseUrlOverride: 'https://example.test/v1',
      apiKeyOverride: 'test',
      defaultModelOverride: 'vision-model',
      client: MockClient((_) async {
        requests++;
        return http.Response('{}', 500);
      }),
    );
    const options = LLMRequestOptions(
      sessionId: 'session-635',
      routeCapabilityProfile: RouteCapabilityProfile(
        providerInstanceId: 'openai',
        modelId: 'vision-model',
        imageSupport: RouteImageSupport.supported,
        evidenceSource: 'test_fixture',
      ),
    );
    await expectLater(
      adapter.generateResponse(
        [
          Message(
            role: MessageRole.user,
            content: 'Inspect',
            attachments: [attachment],
          ),
        ],
        modelOverride: 'vision-model',
        options: options.copyWith(
          attachmentStore: store,
          imagePreparationContext: context,
        ),
      ),
      throwsA(isA<ImageProcessingCancelled>()),
    );
    expect(requests, 0);
    context.dispose();
  });

  test('Task 635: GIF stays a bounded wire-compatibility passthrough only', () async {
    final smallGif = Uint8List.fromList([
      0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 1, 0, 1, 0, 0x80, 0, 0, 0, 0, 0,
      0xff, 0xff, 0xff, 0x2c, 0, 0, 0, 0, 1, 0, 1, 0, 0, 2, 2, 0x44, 0x01, 0,
      0x3b,
    ]);
    final adapter = BaseOpenAIAdapter(
      getIt<Config>(),
      const ProviderProfile(name: 'openai', apiMode: 'chat'),
      baseUrlOverride: 'https://example.test/v1',
      apiKeyOverride: 'test',
      defaultModelOverride: 'vision-model',
    );
    const options = LLMRequestOptions(
      sessionId: 'session-635',
      routeCapabilityProfile: RouteCapabilityProfile(
        providerInstanceId: 'openai',
        modelId: 'vision-model',
        imageSupport: RouteImageSupport.supported,
        evidenceSource: 'test_fixture',
      ),
    );
    final small = _createAttachment(
      scratchPath: scratch.path,
      id: 'gif-small',
      safeName: 'tiny.gif',
      mimeType: 'image/gif',
      bytes: smallGif,
    );
    final body = await adapter.buildRequestBody(
      [
        Message(
          role: MessageRole.user,
          content: 'gif',
          attachments: [small],
        ),
      ],
      resolvedModel: 'vision-model',
      options: options.copyWith(attachmentStore: store),
    );
    final uri = _dataUriFromOpenAiBody(body, attachmentId: 'gif-small');
    expect(uri, 'data:image/gif;base64,${base64Encode(smallGif)}');

    final oversizedGif = Uint8List((ImagePolicy.maxBase64Chars * 3) ~/ 4 + 3);
    oversizedGif.setAll(0, [0x47, 0x49, 0x46, 0x38, 0x39, 0x61]);
    final large = _createAttachment(
      scratchPath: scratch.path,
      id: 'gif-large',
      safeName: 'big.gif',
      mimeType: 'image/gif',
      bytes: oversizedGif,
    );
    expect(
      () => adapter.buildRequestBody(
        [
          Message(
            role: MessageRole.user,
            content: 'gif',
            attachments: [large],
          ),
        ],
        resolvedModel: 'vision-model',
        options: options.copyWith(attachmentStore: store),
      ),
      throwsA(
        isA<ImagePreparationException>().having(
          (e) => e.message,
          'message',
          contains('4 MiB'),
        ),
      ),
    );
    var gifRequests = 0;
    final failingAdapter = BaseOpenAIAdapter(
      getIt<Config>(),
      const ProviderProfile(name: 'openai', apiMode: 'chat'),
      baseUrlOverride: 'https://example.test/v1',
      apiKeyOverride: 'test',
      defaultModelOverride: 'vision-model',
      client: MockClient((_) async {
        gifRequests++;
        return http.Response('{}', 500);
      }),
    );
    await expectLater(
      failingAdapter.generateResponse(
        [
          Message(
            role: MessageRole.user,
            content: 'gif',
            attachments: [large],
          ),
        ],
        modelOverride: 'vision-model',
        options: options.copyWith(attachmentStore: store),
      ),
      throwsA(isA<ImagePreparationException>()),
    );
    expect(gifRequests, 0);

    // Tool GIF decoding remains unsupported.
    final workspace = Directory('${scratch.path}/workspace')..createSync();
    File('${workspace.path}/tiny.gif').writeAsBytesSync(smallGif);
    final handler = ViewImageHandler(const WorkspacePathResolver());
    final gifResult = await handler.executeResult(
      {'path': 'tiny.gif'},
      workspacePath: workspace.path,
      admittedAttachmentPaths: const [],
      authorizeExternal: (path, arguments, context) async {},
      context: ToolContext(
        sessionId: 'session-635',
        imageSupport: RouteImageSupport.supported,
      ),
    );
    expect(gifResult.isError, isTrue);
    expect(gifResult.errorCode, ToolResultErrorCode.unsupportedFormat);
  });

  test('Task 635: non-standard GIF prefix never qualifies for wire passthrough', () async {
    final bytes = Uint8List.fromList([
      0x47, 0x49, 0x46, 0x38, 0x7a, 0x7a, 0, 0, 0, 0, 0, 0, 0, 0,
    ]);
    final attachment = _createAttachment(
      scratchPath: scratch.path,
      id: 'gif-invalid-prefix',
      safeName: 'fake.gif',
      mimeType: 'image/gif',
      bytes: bytes,
    );
    final adapter = BaseOpenAIAdapter(
      getIt<Config>(),
      const ProviderProfile(name: 'openai', apiMode: 'chat'),
      baseUrlOverride: 'https://example.test/v1',
      apiKeyOverride: 'test',
      defaultModelOverride: 'vision-model',
    );
    const options = LLMRequestOptions(
      sessionId: 'session-635',
      routeCapabilityProfile: RouteCapabilityProfile(
        providerInstanceId: 'openai',
        modelId: 'vision-model',
        imageSupport: RouteImageSupport.supported,
        evidenceSource: 'test_fixture',
      ),
    );
    await expectLater(
      adapter.buildRequestBody(
        [
          Message(
            role: MessageRole.user,
            content: 'fake gif',
            attachments: [attachment],
          ),
        ],
        resolvedModel: 'vision-model',
        options: options.copyWith(attachmentStore: store),
      ),
      throwsA(
        isA<LocalAttachmentFailure>().having(
          (e) => e.safeMessage,
          'safeMessage',
          contains('declared image/gif format'),
        ),
      ),
    );
  });

  test('Task 635: prepared bytes are read-only and request memo releases raw bytes', () async {
    final direct = PreparedImage.fromBytes(
      bytes: Uint8List.fromList([1, 2, 3]),
      mimeType: 'image/png',
      width: 1,
      height: 1,
      detail: ToolImageDetail.auto,
    );
    expect(() => direct.bytes![0] = 9, throwsUnsupportedError);
    expect(direct.bytes!.toList(), [1, 2, 3]);
    expect(direct.dataUri, 'data:image/png;base64,${direct.base64}');

    final bytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8'
      'z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
    );
    final attachment = _createAttachment(
      scratchPath: scratch.path,
      id: 'memo-release',
      safeName: 'tiny.png',
      mimeType: 'image/png',
      bytes: bytes,
    );
    final context = ImagePreparationContext(
      attachmentStore: store,
      generation: 1,
    );
    final prepared = await context.prepareVerifiedAttachment(
      attachment,
      attachmentStore: store,
    );
    expect(prepared.base64, base64Encode(bytes));
    expect(prepared.bytes, isNull);
    context.dispose();
  });

  test('Task 635: missing verified attachment fails before HTTP', () async {
    final missing = UserAttachment(
      id: 'missing-635',
      safeName: 'missing.png',
      mimeType: 'image/png',
      sizeBytes: 100,
      sha256: '0' * 64,
      kind: UserAttachmentKind.image,
      agentLocalReference: 'attachments/missing-635/payload',
      mediaId: 'media-missing',
    );
    expect(
      () => ToolResultWireCodec.loadVerifiedUserAttachments(
        [
          Message(
            role: MessageRole.user,
            content: 'x',
            attachments: [missing],
          ),
        ],
        attachmentStore: store,
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('Failed to verify user image attachment'),
        ),
      ),
    );
  });
}
