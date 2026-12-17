import 'dart:convert';
import 'dart:io';

/// One answer in the Markdown profile benchmark fixture.
class MarkdownPerfAnswer {
  const MarkdownPerfAnswer({
    required this.workload,
    required this.chunks,
    required this.cadenceMs,
  });

  final String workload;
  final List<String> chunks;
  final int cadenceMs;
}

/// Synthetic scripted answers loaded from `SANAD_MD_BENCH_FIXTURE`.
class MarkdownPerfFixture {
  const MarkdownPerfFixture({required this.answers});

  final List<MarkdownPerfAnswer> answers;
}

/// Loads and validates the benchmark fixture JSON.
///
/// Expected shape: a non-empty JSON list of answer objects, each carrying a
/// `chunks` list of strings and a positive integer `cadenceMs`. An optional
/// non-sensitive short `workload` (or `name`) label identifies the answer.
MarkdownPerfFixture loadMarkdownPerfFixture(String path) {
  final trimmed = path.trim();
  if (trimmed.isEmpty) {
    throw const FormatException(
      'SANAD_MD_BENCH_FIXTURE is empty; pass --dart-define=SANAD_MD_BENCH_FIXTURE=<abs path>',
    );
  }
  final file = File(trimmed);
  if (!file.isAbsolute) {
    throw FormatException('SANAD_MD_BENCH_FIXTURE must be an absolute path: $trimmed');
  }
  if (!file.existsSync()) {
    throw FormatException('SANAD_MD_BENCH_FIXTURE does not exist: $trimmed');
  }
  final decoded = jsonDecode(file.readAsStringSync());
  if (decoded is! List<dynamic>) {
    throw const FormatException('markdown benchmark fixture must be a JSON list of answers');
  }
  if (decoded.isEmpty) {
    throw const FormatException('markdown benchmark fixture must contain at least one answer');
  }
  final answers = <MarkdownPerfAnswer>[];
  for (var index = 0; index < decoded.length; index++) {
    answers.add(_parseAnswer(decoded[index], index));
  }
  return MarkdownPerfFixture(answers: List<MarkdownPerfAnswer>.unmodifiable(answers));
}

MarkdownPerfAnswer _parseAnswer(Object? raw, int index) {
  if (raw is! Map<String, dynamic>) {
    throw FormatException('answer $index must be a JSON object');
  }
  final rawLabel = raw['workload'] ?? raw['name'];
  final workload = rawLabel == null ? 'answer_$index' : rawLabel.toString().trim();
  if (workload.isEmpty) {
    throw FormatException('answer $index workload label must not be empty');
  }
  final rawChunks = raw['chunks'];
  if (rawChunks is! List<dynamic> || rawChunks.isEmpty) {
    throw FormatException('answer $index chunks must be a non-empty list of strings');
  }
  final chunks = <String>[];
  for (var chunkIndex = 0; chunkIndex < rawChunks.length; chunkIndex++) {
    final chunk = rawChunks[chunkIndex];
    if (chunk is! String) {
      throw FormatException('answer $index chunk $chunkIndex must be a string');
    }
    chunks.add(chunk);
  }
  if (chunks.every((chunk) => chunk.isEmpty)) {
    throw FormatException('answer $index must contain at least one non-empty chunk');
  }
  final rawCadence = raw['cadenceMs'];
  if (rawCadence is! num) {
    throw FormatException('answer $index cadenceMs must be a positive integer');
  }
  final cadenceMs = rawCadence.round();
  if (rawCadence != cadenceMs || cadenceMs <= 0) {
    throw FormatException('answer $index cadenceMs must be a positive integer');
  }
  return MarkdownPerfAnswer(
    workload: workload,
    chunks: List<String>.unmodifiable(chunks),
    cadenceMs: cadenceMs,
  );
}
