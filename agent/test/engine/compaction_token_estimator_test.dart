import 'dart:convert';

import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/models/llm_provider_state.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/core/models/user_attachment.dart';
import 'package:sanad_agent/engine/adapters/user_attachment_wire_discloser.dart';
import 'package:sanad_agent/engine/context/compaction_token_estimator.dart';
import 'package:sanad_agent/engine/context/request_pressure_evaluator.dart';
import 'package:sanad_agent/engine/context/request_pressure_snapshot.dart';
import 'package:test/test.dart';

void main() {
  // Task 118b round 5: chars/4 prices Arabic and other non-Latin text at
  // about half its real cost. ASCII stays chars/4; CJK, Hangul and Kana cost
  // one token per code point; other text costs UTF-8 bytes / 4.
  group('Task 118b non-ASCII text estimation', () {
    test('ASCII text stays chars/4', () {
      expect(CompactionTokenEstimator.estimateText('a' * 40), 10);
      expect(CompactionTokenEstimator.estimateText('abcde'), 2);
    });

    test('Arabic text is priced by UTF-8 bytes, not characters', () {
      // 10 Arabic letters are 20 UTF-8 bytes.
      const arabic = 'مرحباعالمك';
      expect(arabic.length, 10);
      expect(CompactionTokenEstimator.estimateText(arabic), 5);
      expect(CompactionTokenEstimator.estimateText(arabic * 40), 200);
    });

    test('CJK code points cost one token each', () {
      expect(CompactionTokenEstimator.estimateText('你好世界'), 4);
      expect(CompactionTokenEstimator.estimateText('안녕하세요'), 5);
    });

    test('mixed text prices each part by its rule', () {
      // 8 ASCII bytes + 4 Arabic letters (8 bytes) + 2 CJK code points.
      expect(CompactionTokenEstimator.estimateText('abcdefghسلام你好'), 2 + 4);
    });

    test('a lone surrogate never fails the estimate', () {
      expect(
        CompactionTokenEstimator.estimateText('x${String.fromCharCode(0xD800)}y'),
        greaterThan(0),
      );
    });
  });

  group('CompactionTokenEstimator', () {
    test('estimates plain text at charsPerToken ratio', () {
      expect(CompactionTokenEstimator.estimateText(''), 0);
      expect(CompactionTokenEstimator.estimateText(null), 0);
      expect(CompactionTokenEstimator.estimateText('1234'), 1);
      expect(CompactionTokenEstimator.estimateText('12345'), 2);
      expect(CompactionTokenEstimator.estimateText('a' * 400), 100);
    });

    test('excludes message thought and reasoning from wire token estimation', () {
      final message = Message(
        role: MessageRole.assistant,
        content: 'Hello, world!', // 13 chars -> 4 tokens
        thought: 't' * 4000, // 1000 tokens of internal thought
        reasoning: 'r' * 8000, // 2000 tokens of internal reasoning
      );

      final tokens = CompactionTokenEstimator.estimateMessage(message);
      // Only content (13 chars / 4 = 4 tokens) must be counted
      expect(tokens, 4);
    });

    test('excludes message providerState from wire token estimation', () {
      final message = Message(
        role: MessageRole.assistant,
        content: 'Response content', // 16 chars -> 4 tokens
        providerState: const LLMProviderState(
          namespace: 'sanad.evolution',
          issuer: 'openai|chat_completions|https://api.openai.com/v1',
          data: {
            'session_id': 'sess-1234567890',
            'encrypted_payload': 'huge_encrypted_blob_that_never_reaches_model',
            'reasoning_details': [1, 2, 3, 4, 5, 6, 7, 8, 9, 10],
          },
        ),
      );

      final tokens = CompactionTokenEstimator.estimateMessage(message);
      expect(tokens, 4);
    });

    test('accurately prices tool calls and arguments', () {
      final message = Message(
        role: MessageRole.assistant,
        content: null,
        toolCalls: [
          ToolCall(
            id: 'call_123',
            name: 'browse_workspace',
            arguments: const {'path': '/src', 'recursive': true},
          ),
        ],
      );

      final tokens = CompactionTokenEstimator.estimateMessage(message);
      // name: 16 chars -> 4
      // jsonEncode(arguments): '{"path":"/src","recursive":true}' (32 chars) -> 8
      // id: 'call_123' (8 chars) -> 2
      // total = 14
      expect(tokens, 14);
    });

    test('accurately prices tool result messages with toolCallId', () {
      final message = Message(
        role: MessageRole.tool,
        content: '{"success": true}', // 17 chars -> 5 tokens
        toolCallId: 'call_123', // 8 chars -> 2 tokens
      );

      final tokens = CompactionTokenEstimator.estimateMessage(message);
      expect(tokens, 7);
    });

    test('prices media payloads using byte accounting rather than naive chars/4', () {
      final base64Image = 'data:image/png;base64,${'A' * 4096}';
      final message = Message(
        role: MessageRole.user,
        content: base64Image,
      );

      final textTokens = CompactionTokenEstimator.estimateMessage(message);
      // data URI is recognized as media payload and excluded from text estimation
      expect(textTokens, 0);

      final mediaTokens = CompactionTokenEstimator.estimateMediaTokens([message]);
      expect(mediaTokens, greaterThan(0));
      // 4096 base64 chars is ~3 KiB -> ~255 media tokens (3 * 85), far less than 1024 text tokens
      expect(mediaTokens, lessThan(400));
    });

    test('prices an image from its observed dimensions, not its encoding', () {
      // 1203x1321 needs no scaling: 3x3 tiles of 512px.
      expect(
        CompactionTokenEstimator.estimateImageTokens(width: 1203, height: 1321),
        CompactionTokenEstimator.imageBaseTokens +
            CompactionTokenEstimator.imageTileTokens * 9,
      );
      // A tiny image is still scaled to the minimum short side (2x2 tiles).
      expect(
        CompactionTokenEstimator.estimateImageTokens(width: 1, height: 1),
        CompactionTokenEstimator.imageBaseTokens +
            CompactionTokenEstimator.imageTileTokens * 4,
      );
      // Largest accepted image: the documented per-image ceiling.
      expect(
        CompactionTokenEstimator.estimateImageTokens(width: 2048, height: 2048),
        CompactionTokenEstimator.maxImageTokensPerImage,
      );
      expect(
        CompactionTokenEstimator.estimateImageTokens(
          width: 2048,
          height: 2048,
          lowDetail: true,
        ),
        CompactionTokenEstimator.imageBaseTokens,
      );
      expect(
        CompactionTokenEstimator.estimateImageTokens(width: 0, height: 10),
        0,
      );
    });

    test('tool-result image accounting is dimension-based and counted once', () {
      final imageTokens = CompactionTokenEstimator.estimateImageTokens(
        width: 1203,
        height: 1321,
      );
      final toolResult = ToolExecutionResult(
        blocks: [
          ToolTextBlock(text: 'rendered view'),
          ToolImageBlock(
            dataBase64: base64Encode(List<int>.filled(120000, 7)),
            mimeType: 'image/png',
            width: 1203,
            height: 1321,
            detail: ToolImageDetail.high,
          ),
        ],
      );
      final message = Message(
        role: MessageRole.tool,
        content: toolResult.displayText,
        toolCallId: 'call_image',
        toolResult: toolResult,
      );

      final textTokens = CompactionTokenEstimator.estimateMessage(message);
      expect(textTokens, lessThan(50), reason: 'only text is charged as text');
      expect(
        CompactionTokenEstimator.estimateMediaTokens([message]),
        imageTokens,
      );

      final attachment = UserAttachment(
        id: 'attachment-1',
        safeName: 'photo.png',
        mimeType: 'image/png',
        sizeBytes: 1024 * 1024,
        sha256: 'a' * 64,
        kind: UserAttachmentKind.image,
        agentLocalReference: 'attachment-1',
        mediaId: 'b' * 64,
      );
      expect(
        CompactionTokenEstimator.estimateMediaTokens([
          Message(
            role: MessageRole.user,
            content: 'see attached',
            attachments: [attachment],
          ),
        ]),
        CompactionTokenEstimator.maxImageTokensPerImage,
        reason:
            'an image attachment without recorded dimensions is bounded by '
            'the per-image ceiling instead of its transport bytes',
      );
    });

    test('picture links count near the limit unless the wire was measured', () {
      setSanadStateHomeOverride('/state-home');
      addTearDown(() => setSanadStateHomeOverride(null));
      final pictures = [
        for (final id in ['one', 'two', 'three'])
          UserAttachment(
            id: id,
            safeName: '$id.png',
            mimeType: 'image/png',
            sizeBytes: 1024,
            sha256: 'a' * 64,
            kind: UserAttachmentKind.image,
            agentLocalReference: 'attachments/$id/payload',
            mediaId: 'media-$id',
          ),
      ];
      final linkTokens = CompactionTokenEstimator.estimateText(
        UserAttachmentWireDiscloser.discloseContent(
          originalContent: null,
          nonSafeAttachments: pictures,
        ),
      );
      expect(linkTokens, greaterThan(50));
      final withoutLinks =
          CompactionTokenEstimator.estimateText('look') +
          3 * CompactionTokenEstimator.maxImageTokensPerImage;

      // The window has room for the request, but not for its links as well.
      final evaluator = RequestPressureEvaluator();
      final window =
          withoutLinks +
          linkTokens ~/ 2 +
          evaluator.outputReservationTokens +
          evaluator.safetyBufferTokens;
      RequestPressureSnapshot pressure({int? wireTokens}) => evaluator.evaluate(
        routeSignature: const RouteSignature(
          providerInstanceId: 'local',
          templateId: 'ollama',
          configRevision: 1,
          credentialRevision: 1,
          modelId: 'model',
          protocol: 'ollama',
          normalizedBaseUrl: 'http://localhost',
        ),
        contextWindowTokens: window,
        conversationMessages: [
          Message(
            role: MessageRole.user,
            content: 'look',
            attachments: pictures,
          ),
        ],
        systemPrompt: '',
        runtimeContext: '',
        toolSchemas: const [],
        wireEstimatedInputTokens: wireTokens,
      );
      expect(pressure().estimatedRequestTokens, withoutLinks + linkTokens);
      expect(pressure().exceedsThreshold, isTrue);

      final measured = pressure(wireTokens: withoutLinks);
      expect(measured.estimatedRequestTokens, withoutLinks);
      expect(measured.exceedsThreshold, isFalse);
    });

    test('wire payload pricing drops encoded media transport', () {
      final media = 'data:image/png;base64,${'A' * 200000}';
      expect(
        CompactionTokenEstimator.estimateWirePayload({'image_url': media}),
        0,
        reason: 'encoded media is transport, not visible text',
      );
      expect(
        CompactionTokenEstimator.estimateWirePayload({
          'text': 'visible text',
          'image_url': media,
        }),
        CompactionTokenEstimator.estimateText('visible text'),
      );
      expect(
        CompactionTokenEstimator.estimateWirePayload(
          {'encrypted_content': 'E' * 100000},
          opaqueKeys: const {'encrypted_content'},
        ),
        0,
      );
    });

    test('thin and degenerate image geometry stays finite and bounded', () {
      // 1x10000: fitting the maximum edge rounds the thin side to zero before
      // the minimum-short-side scale, which used to divide by zero and round
      // NaN; the repaired fit keeps one pixel and clamps the tile grid.
      expect(
        CompactionTokenEstimator.estimateImageTokens(width: 1, height: 10000),
        CompactionTokenEstimator.maxImageTokensPerImage,
      );
      expect(
        CompactionTokenEstimator.estimateImageTokens(width: 10000, height: 1),
        CompactionTokenEstimator.maxImageTokensPerImage,
      );
      expect(
        CompactionTokenEstimator.estimateImageTokens(width: 2, height: 4000),
        CompactionTokenEstimator.maxImageTokensPerImage,
      );
      // Panorama: reaching a 768px short side from 20px would demand a
      // 154x2 tile grid (52k tokens) without the per-image ceiling.
      expect(
        CompactionTokenEstimator.estimateImageTokens(width: 10000, height: 100),
        CompactionTokenEstimator.maxImageTokensPerImage,
      );
      expect(
        CompactionTokenEstimator.estimateImageTokens(width: 100, height: 10000),
        CompactionTokenEstimator.maxImageTokensPerImage,
      );
      // A tiny image still scales to the minimum short side (2x2 tiles) and
      // stays far below the ceiling.
      expect(
        CompactionTokenEstimator.estimateImageTokens(width: 10, height: 10),
        CompactionTokenEstimator.imageBaseTokens +
            CompactionTokenEstimator.imageTileTokens * 4,
      );
      // Non-positive dimensions never charge anything.
      expect(
        CompactionTokenEstimator.estimateImageTokens(width: -1, height: 10),
        0,
      );
      expect(
        CompactionTokenEstimator.estimateImageTokens(width: 10, height: 0),
        0,
      );
    });

    test('original detail is priced as the wire high detail, not low', () {
      // The tool-result wire codec maps canonical `original` to wire `high`
      // (agent/lib/engine/adapters/tool_result_wire_codec.dart), so accounting
      // must charge the high tile grid for both.
      Message messageWithDetail(ToolImageDetail detail) {
        final toolResult = ToolExecutionResult(
          blocks: [
            ToolTextBlock(text: 'rendered view'),
            ToolImageBlock(
              dataBase64: 'A' * 2000,
              mimeType: 'image/png',
              width: 1203,
              height: 1321,
              detail: detail,
            ),
          ],
        );
        return Message(
          role: MessageRole.tool,
          content: toolResult.displayText,
          toolCallId: 'call_image',
          toolResult: toolResult,
        );
      }

      final high = CompactionTokenEstimator.estimateMediaTokens([
        messageWithDetail(ToolImageDetail.high),
      ]);
      expect(
        high,
        CompactionTokenEstimator.imageBaseTokens +
            CompactionTokenEstimator.imageTileTokens * 9,
      );
      expect(
        CompactionTokenEstimator.estimateMediaTokens([
          messageWithDetail(ToolImageDetail.original),
        ]),
        high,
        reason: 'canonical original reaches the wire as high and costs the same',
      );
      expect(
        CompactionTokenEstimator.estimateMediaTokens([
          messageWithDetail(ToolImageDetail.low),
        ]),
        CompactionTokenEstimator.imageBaseTokens,
        reason: 'only low detail is charged the base rate',
      );
    });
  });

  group('Task 635 large payload classification', () {
    int mediaTokensForEncodedChars(int chars) {
      final bytes = (chars * 3) ~/ 4;
      return (bytes / 1024).ceil() * CompactionTokenEstimator.tokensPerKiBMedia;
    }

    test('a 6.5M-char data URI is classified linearly without throwing', () {
      final uri = 'data:image/png;base64,${'A' * 6521120}';
      expect(CompactionTokenEstimator.estimateWirePayload({'url': uri}), 0);
      expect(
        CompactionTokenEstimator.estimateMediaTokens([
          Message(role: MessageRole.user, content: uri),
        ]),
        mediaTokensForEncodedChars(6521120),
      );
      expect(
        CompactionTokenEstimator.estimateMessage(
          Message(role: MessageRole.user, content: uri),
        ),
        0,
      );
    });

    test('a 6.5M-char homogeneous filler stays on the text estimator', () {
      final filler = 'A' * 6500000;
      expect(
        CompactionTokenEstimator.estimateWirePayload(filler),
        CompactionTokenEstimator.estimateText(filler),
      );
      expect(
        CompactionTokenEstimator.estimateMediaTokens([
          Message(role: MessageRole.user, content: filler),
        ]),
        0,
      );
    });

    test('a 6.5M-char marker-bearing blob is priced as media bytes', () {
      final blob = '${'A' * 6499999}/';
      expect(CompactionTokenEstimator.estimateWirePayload({'b': blob}), 0);
      expect(
        CompactionTokenEstimator.estimateMediaTokens([
          Message(role: MessageRole.user, content: blob),
        ]),
        mediaTokensForEncodedChars(6500000),
      );
    });

    test('data URI matching stays case-insensitive and skips whitespace', () {
      final upper = 'DATA:IMAGE/PNG;BASE64,QUJDRA==';
      expect(CompactionTokenEstimator.estimateWirePayload({'url': upper}), 0);
      expect(
        CompactionTokenEstimator.estimateMediaTokens([
          Message(role: MessageRole.user, content: upper),
        ]),
        mediaTokensForEncodedChars(8),
      );

      final spaced = 'data:image/png;base64,QUJD\nREVG';
      expect(
        CompactionTokenEstimator.estimateMediaTokens([
          Message(role: MessageRole.user, content: spaced),
        ]),
        mediaTokensForEncodedChars(8),
      );
    });

    test('the 500-character long-blob boundary is exact', () {
      final atBoundary = '${'A' * 499}/';
      final belowBoundary = '${'A' * 498}/';
      expect(atBoundary.length, 500);
      expect(CompactionTokenEstimator.estimateWirePayload({'b': atBoundary}), 0);
      expect(
        CompactionTokenEstimator.estimateWirePayload({'b': belowBoundary}),
        CompactionTokenEstimator.estimateText(belowBoundary),
      );
    });

    test('malformed and overlong data prefixes stay text without throwing', () {
      final empty = 'data:image/png;base64,';
      expect(
        CompactionTokenEstimator.estimateWirePayload({'url': empty}),
        CompactionTokenEstimator.estimateText(empty),
      );
      final overlongPrefix = 'data:image/${'a' * 600};base64,QUJD';
      expect(
        CompactionTokenEstimator.estimateWirePayload({'url': overlongPrefix}),
        CompactionTokenEstimator.estimateText(overlongPrefix),
      );
      final noSemicolon = 'data:image/png${'a' * 6500000}';
      expect(
        CompactionTokenEstimator.estimateWirePayload({'url': noSemicolon}),
        CompactionTokenEstimator.estimateText(noSemicolon),
      );
    });

    test('legacy unanchored prefix before trailing non-base64 text is pinned', () {
      final prefixed = 'data:image/png;base64,QUJD trailing text';
      expect(CompactionTokenEstimator.estimateWirePayload({'url': prefixed}), 0);
      expect(
        CompactionTokenEstimator.estimateMediaTokens([
          Message(role: MessageRole.user, content: prefixed),
        ]),
        mediaTokensForEncodedChars(4),
      );
    });
  });
}
