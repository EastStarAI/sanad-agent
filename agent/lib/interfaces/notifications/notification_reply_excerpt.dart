/// Reduces a final reply to the plain-text first readable sentence a result
/// notification may show.
///
/// Code fences, HTML-like blocks and assembly-line tool output are not prose:
/// the first paragraph outside them that contains readable text supplies the
/// sentence. Markdown markers are stripped before sentence splitting so the
/// body stays plain text. Redaction and the final length bound belong to
/// `NotificationPayloadComposer` so every notification text field crosses the
/// same secret-redaction path.
library;

abstract final class NotificationReplyExcerpt {
  /// Returns the first readable sentence of [reply], or an empty string when
  /// no readable sentence exists (for example a code-only reply).
  static String firstSentence(String? reply) {
    if (reply == null || reply.trim().isEmpty) return '';
    final withoutCode = _stripCodeBlocks(reply);
    for (final rawLine in withoutCode.split(RegExp(r'\r?\n'))) {
      if (RegExp(r'^\s*#{1,6}\s+').hasMatch(rawLine)) continue;
      final line = _stripMarkdown(rawLine);
      if (line.isEmpty) continue;
      if (_looksLikeToolOutput(line)) continue;
      final sentence = _sentenceFrom(line);
      if (sentence.isNotEmpty) return sentence;
    }
    return '';
  }

  static String _stripCodeBlocks(String input) {
    final lines = input.split(RegExp(r'\r?\n'));
    final output = <String>[];
    String? fence;
    for (final line in lines) {
      final trimmed = line.trimLeft();
      final match = RegExp(r'^(`{3,}|~{3,})').firstMatch(trimmed);
      if (match != null) {
        final marker = match.group(1)!;
        if (fence == null) {
          fence = marker;
        } else if (marker[0] == fence[0] && marker.length >= fence.length) {
          fence = null;
        }
        continue;
      }
      if (fence == null) output.add(line);
    }
    return output.join('\n');
  }

  static String _stripMarkdown(String raw) {
    var line = raw.trim();
    if (line.isEmpty) return '';
    line = line.replaceFirst(RegExp(r'^#{1,6}\s+'), '');
    line = line.replaceFirst(RegExp(r'^[>*+\-]\s+'), '');
    line = line.replaceFirst(RegExp(r'^\d+[.)]\s+'), '');
    line = line.replaceAllMapped(
      RegExp(r'`([^`]*)`'),
      (match) => match.group(1)!,
    );
    line = line.replaceAllMapped(
      RegExp(r'(\*\*|__|\*|_|~~)(.*?)\1'),
      (match) => match.group(2)!,
    );
    line = line.replaceAllMapped(
      RegExp(r'\[([^\]]+)\]\([^)]*\)'),
      (match) => match.group(1)!,
    );
    return line.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static bool _looksLikeToolOutput(String line) {
    if (line.startsWith('```') || line.startsWith('<')) return true;
    if (RegExp(r'^(exit_code|stdout|stderr|traceback)\b', caseSensitive: false)
        .hasMatch(line)) {
      return true;
    }
    return RegExp(r'^[/~$]\s').hasMatch(line);
  }

  static String _sentenceFrom(String line) {
    final match = RegExp(r'[.!?؟۔…](?=\s|$)').firstMatch(line);
    final candidate = match == null
        ? line
        : line.substring(0, match.end);
    return candidate.trim();
  }
}
