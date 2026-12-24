import 'dart:convert';

/// One provider tool call decoded into what the runtime stores: arguments
/// when they are readable, otherwise empty arguments plus a parse error.
typedef DecodedToolArguments = ({
  Map<String, dynamic> arguments,
  String? parseError,
});

/// The single owner of provider tool-call decoding.
///
/// Every adapter funnels its tool calls here, so one unreadable call can never
/// throw out of a provider stream: it keeps empty arguments and a parse error
/// naming the tool, and the tool layer answers it before execution.
class ToolCallDecoder {
  const ToolCallDecoder._();

  /// Stable id for a call the provider sent without one.
  ///
  /// Calls in one response get distinct ids from their position, so result
  /// maps and history dedup cannot collapse them. The id is persisted with the
  /// call, so a reload or replay reuses the same value.
  static String idOrFallback(Object? rawId, int index) {
    final id = rawId?.toString().trim() ?? '';
    return id.isEmpty ? 'sanad_fallback_$index' : id;
  }

  /// Decodes [raw] into arguments or a parse error.
  ///
  /// [raw] is an already-decoded map (Anthropic `input`, Ollama and voice
  /// `args`), a JSON string (OpenAI Chat/Responses `arguments`, Anthropic
  /// streamed `partial_json`), or null for no arguments.
  ///
  /// [allowText] is false for protocols whose arguments are structurally an
  /// object: a string is then malformed instead of being parsed as JSON.
  ///
  /// [emptyTextIsNoArguments] is true only where empty argument text is the
  /// protocol's real "no arguments" form: OpenAI Chat Completions and the
  /// Anthropic streamed `partial_json` buffer. Responses requires `{}` and
  /// treats empty text as malformed.
  static DecodedToolArguments decode(
    Object? raw, {
    required String toolName,
    bool allowText = true,
    bool emptyTextIsNoArguments = false,
  }) {
    if (raw == null) return (arguments: const {}, parseError: null);
    if (raw is Map) {
      return (arguments: _stringKeyed(raw), parseError: null);
    }
    if (raw is! String || !allowText) {
      return _malformed(toolName, 'arguments were not a JSON object');
    }
    final text = raw.trim();
    if (text.isEmpty) {
      return emptyTextIsNoArguments
          ? (arguments: const {}, parseError: null)
          : _malformed(toolName, 'arguments were empty');
    }
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map) {
        return (arguments: _stringKeyed(decoded), parseError: null);
      }
    } on FormatException catch (error) {
      // error.message never carries the source text, so no argument fragment
      // (which can hold a secret) reaches the model or the logs.
      return _malformed(toolName, error.message);
    }
    return _malformed(toolName, 'arguments were not a JSON object');
  }

  static Map<String, dynamic> _stringKeyed(Map raw) =>
      raw.map((key, value) => MapEntry(key.toString(), value));

  static DecodedToolArguments _malformed(String toolName, String detail) => (
    arguments: const {},
    parseError:
        'Malformed arguments for tool '
        '${toolName.trim().isEmpty ? '<unknown>' : toolName}: $detail.',
  );
}
