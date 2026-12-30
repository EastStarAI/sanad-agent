import '../../core/models/tool_call.dart';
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
/// to turn a 200 reply into a _TypeError, so every field is read defensively
/// and an unusable shape degrades to empty text.
AnthropicResponseParts parseAnthropicResponseBody(String body) {
  final decodedPayload = decodeProviderPayload(body);
  if (decodedPayload is! Map) {
    throw const FormatException('Anthropic response is not a JSON object.');
  }
  final data = Map<String, dynamic>.from(decodedPayload);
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
