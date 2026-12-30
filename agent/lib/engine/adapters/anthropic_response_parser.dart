import 'dart:convert';

import '../../core/models/tool_call.dart';
import 'llm_http_exception.dart';
import 'provider_payload_decode_exception.dart';
import 'tool_call_decoder.dart';

/// The decoded pieces of one non-streaming Anthropic Messages reply.
typedef AnthropicResponseParts = ({
  String content,
  String reasoning,
  List<ToolCall>? toolCalls,
  List<Map<String, dynamic>> signedThinking,
  Map<String, dynamic>? usageData,
  Object? stopReason,
});

/// Decodes one Anthropic Messages reply body.
///
/// Provider payloads are untrusted shapes: a gateway may answer with plain
/// text content, bare-string blocks, or partial blocks. Hard casts here used
/// to turn a 200 reply into a _TypeError, so block fields are read defensively.
/// Shapes that are not an answer at all keep the typed failures the streaming
/// path raises: an HTTP 200 error object becomes an [LlmHttpException], and a
/// non-object body or a missing/non-text content becomes a
/// [ProviderPayloadDecodeException]. Empty text is returned only for a real
/// empty answer (`content: []` or an empty text block).
AnthropicResponseParts parseAnthropicResponseBody(
  String body, {
  int statusCode = 200,
  Map<String, String> headers = const {},
}) {
  final decodedPayload = decodeProviderPayload(body);
  if (decodedPayload is! Map) {
    throw const ProviderPayloadDecodeException(
      FormatException('Anthropic response is not a JSON object.'),
    );
  }
  final data = Map<String, dynamic>.from(decodedPayload);
  _throwIfErrorObject(data, statusCode: statusCode, headers: headers);
  if (!data.containsKey('content') ||
      (data['content'] is! List && data['content'] is! String)) {
    throw const ProviderPayloadDecodeException(
      FormatException('Anthropic response carries no content.'),
    );
  }
  final rawContent = data['content'];
  final contentBlocks = rawContent is List ? rawContent : const [];

  var content = rawContent is String ? rawContent : '';
  var reasoning = '';
  List<ToolCall>? toolCalls;
  final signedThinking = <Map<String, dynamic>>[];

  for (final rawBlock in contentBlocks) {
    if (rawBlock is String) {
      content += rawBlock;
      continue;
    }
    if (rawBlock is! Map) continue;
    final block = Map<String, dynamic>.from(rawBlock);
    final type = block['type'];
    if (type == 'text') {
      final text = block['text'];
      if (text is String) content += text;
    } else if (type == 'thinking') {
      final thinkingText = block['thinking'] is String
          ? block['thinking'] as String
          : '';
      reasoning += thinkingText;
      _addSignedThinking(
        signedThinking,
        thinking: thinkingText,
        signature: block['signature']?.toString(),
      );
    } else if (type == 'redacted_thinking') {
      _addRedactedThinking(signedThinking, block['data']?.toString());
    } else if (type == 'tool_use') {
      toolCalls ??= [];
      final name = block['name']?.toString() ?? '';
      final decoded = ToolCallDecoder.decode(
        block['input'],
        toolName: name,
        allowText: false,
      );
      toolCalls.add(
        ToolCall(
          id: ToolCallDecoder.idOrFallback(block['id']),
          name: name,
          arguments: decoded.arguments,
          argumentParseError: decoded.parseError,
        ),
      );
    }
  }

  final rawUsage = data['usage'];
  return (
    content: content,
    reasoning: reasoning,
    toolCalls: toolCalls,
    signedThinking: signedThinking,
    usageData: rawUsage is Map ? Map<String, dynamic>.from(rawUsage) : null,
    stopReason: data['stop_reason'],
  );
}

/// Mirrors the streaming path: an error object on an HTTP 200 reply is an
/// HTTP failure for the runtime classifier, never an empty answer.
void _throwIfErrorObject(
  Map<String, dynamic> data, {
  required int statusCode,
  required Map<String, String> headers,
}) {
  final type = data['type'] == 'error' ? 'error' : null;
  final rawError = data['error'];
  if (type == null && rawError is! Map) return;
  final errMap = rawError is Map
      ? Map<String, dynamic>.from(rawError)
      : <String, dynamic>{};
  final code = errMap['code'];
  final effectiveStatus = type == 'error'
      ? statusCode
      : (code is int
            ? code
            : int.tryParse(code?.toString() ?? '') ?? statusCode);
  throw LlmHttpException(
    statusCode: effectiveStatus,
    body: jsonEncode({
      'error': {
        if (errMap['type'] != null) 'type': errMap['type'],
        if (errMap['code'] != null) 'code': errMap['code'],
        if (errMap['message'] != null) 'message': errMap['message'],
      },
    }),
    headers: headers,
    operation: 'generateResponse',
  );
}

void _addSignedThinking(
  List<Map<String, dynamic>> blocks, {
  required String thinking,
  required String? signature,
}) {
  if (signature == null || signature.isEmpty) return;
  blocks.add({
    'type': 'thinking',
    'thinking': thinking,
    'signature': signature,
  });
}

void _addRedactedThinking(List<Map<String, dynamic>> blocks, String? data) {
  if (data == null || data.isEmpty) return;
  blocks.add({'type': 'redacted_thinking', 'data': data});
}
