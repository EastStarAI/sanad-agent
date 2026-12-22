/// Last assistant message recorded in a session-history payload.
///
/// Used only when the durable turn already reached `idle` while the gateway
/// was down: the turn's own completion event is unrecoverable then, so the
/// recorded message is the only proof the turn produced a result.
String lastAssistantMessageText(Map<String, dynamic>? payload) {
  final messages = payload?['messages'];
  if (messages is! List || messages.isEmpty) return '';
  final lastAssistant = messages
      .reversed
      .whereType<Map>()
      .firstWhere(
        (m) => m['sender'] == 'assistant' || m['type'] == 'assistant_message',
        orElse: () => const {},
      );
  final content = lastAssistant['content']?.toString();
  if (content != null && content.isNotEmpty) return content;
  return lastAssistant['text']?.toString() ?? '';
}
