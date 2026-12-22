/// Formats the daemon-supplied failure reason for terminal output.
///
/// The CLI owns the single leading `Error:` prefix and the terminal
/// punctuation of a run's reason line. A daemon answer that already reads as
/// an error line (`'Error: <cause>'`) or a notice that already ends with a
/// period is not echoed twice, so a refusal reads
/// `turn_failed: <cause>.` and a blocked notice reads
/// `blocked: <reason>. Intervene with …` instead of
/// `turn_failed: Error: <cause>` or `<reason>.. Intervene with …`.
String formatCliReasonSentence(String value) {
  final withoutPrefix = value
      .trim()
      .replaceFirst(RegExp(r'^(?:error\s*:\s*)+', caseSensitive: false), '')
      .replaceFirst(RegExp(r'[\s.]+$'), '');
  return withoutPrefix.isEmpty ? '' : '$withoutPrefix.';
}
