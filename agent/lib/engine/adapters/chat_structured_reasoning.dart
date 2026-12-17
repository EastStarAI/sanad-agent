/// Extracts visible reasoning text and provider reasoning details from one
/// Chat-completions response or stream delta payload.
class ChatStructuredReasoning {
  final String? visibleText;
  final List<dynamic> details;
  final dynamic providerContent;

  const ChatStructuredReasoning({
    this.visibleText,
    this.details = const [],
    this.providerContent,
  });

  static ChatStructuredReasoning extract(Map<String, dynamic> payload) {
    final details = <dynamic>[];
    final visible = <String>[];

    void collectVisible(dynamic value) {
      if (value is String) {
        if (value.trim().isNotEmpty) visible.add(value);
        return;
      }
      if (value is List) {
        for (final item in value) {
          collectVisible(item);
        }
        return;
      }
      final map = _asStringMap(value);
      if (map == null) return;
      for (final key in const ['text', 'content', 'summary']) {
        if (map.containsKey(key)) collectVisible(map[key]);
      }
    }

    final rawDetails = payload['reasoning_details'];
    if (rawDetails is List) {
      details.addAll(rawDetails);
    } else if (rawDetails != null) {
      details.add(rawDetails);
    }

    final reasoningContent = payload['reasoning_content'];
    final reasoning = payload['reasoning'];
    if (reasoningContent != null) {
      collectVisible(reasoningContent);
    } else if (reasoning != null) {
      collectVisible(reasoning);
    } else if (rawDetails != null) {
      collectVisible(rawDetails);
    }

    return ChatStructuredReasoning(
      visibleText: visible.isEmpty ? null : visible.join(),
      details: details,
      providerContent: reasoningContent,
    );
  }
}

Map<String, dynamic>? _asStringMap(dynamic value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) {
    return value.map((key, item) => MapEntry(key.toString(), item));
  }
  return null;
}
