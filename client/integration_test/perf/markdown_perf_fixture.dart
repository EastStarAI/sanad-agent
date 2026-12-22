import 'dart:convert';
import 'dart:io';

import 'package:markdown/markdown.dart' as md;

/// Frozen workload allowlist exported by the standalone profile benchmark.
enum MarkdownPerfWorkload {
  longSafeMultiblock('long_safe_multiblock'),
  singleHugeTail('single_huge_tail'),
  crossDocumentFallback('cross_document_fallback'),
  shortControl('short_control');

  const MarkdownPerfWorkload(this.id);

  final String id;

  static MarkdownPerfWorkload? tryParse(String raw) {
    for (final workload in values) {
      if (workload.id == raw) return workload;
    }
    return null;
  }
}

/// One answer in the Markdown profile benchmark fixture.
class MarkdownPerfAnswer {
  const MarkdownPerfAnswer({
    required this.workload,
    required this.workloadIndex,
    required this.chunks,
    required this.cadenceMs,
  });

  final MarkdownPerfWorkload workload;
  final int workloadIndex;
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
/// `workload` (or `name`) must be one of the allowlisted frozen workload ids;
/// when omitted, the canonical enum value for the answer index is used. Raw
/// fixture labels are never emitted to summaries. Every rendered chunk prefix
/// is checked for network-backed Markdown images or HTML `<img>` media before
/// rendering so external fixtures remain offline.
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
  final workload = _parseWorkload(raw['workload'] ?? raw['name'], index);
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
  _rejectNetworkBackedMedia(chunks, index);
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
    workloadIndex: index,
    chunks: List<String>.unmodifiable(chunks),
    cadenceMs: cadenceMs,
  );
}

MarkdownPerfWorkload _parseWorkload(Object? rawLabel, int index) {
  if (rawLabel == null) {
    if (index >= MarkdownPerfWorkload.values.length) {
      throw FormatException('answer $index must declare an allowlisted workload id');
    }
    return MarkdownPerfWorkload.values[index];
  }
  if (rawLabel is! String) {
    throw FormatException('answer $index workload must be an allowlisted workload id string');
  }
  final workload = MarkdownPerfWorkload.tryParse(rawLabel.trim());
  if (workload == null) {
    final allowed = MarkdownPerfWorkload.values.map((value) => value.id).join(', ');
    throw FormatException('answer $index workload must be one of: $allowed');
  }
  return workload;
}

void _rejectNetworkBackedMedia(List<String> chunks, int answerIndex) {
  var prefix = '';
  for (var chunkIndex = 0; chunkIndex < chunks.length; chunkIndex++) {
    prefix += chunks[chunkIndex];
    _validateOfflinePrefix(prefix, answerIndex, chunkIndex);
  }
}

void _validateOfflinePrefix(String source, int answerIndex, int prefixIndex) {
  final document = md.Document(
    extensionSet: md.ExtensionSet.gitHubFlavored,
  ).parseLines(const LineSplitter().convert(source));
  for (final node in document) {
    if (_nodeHasNetworkImage(node)) {
      throw FormatException(
        'answer $answerIndex rendered prefix $prefixIndex contains a network-backed Markdown image; benchmark fixtures must render offline',
      );
    }
  }
  for (final match in _rawImageTag.allMatches(source)) {
    final tag = match.group(0)!.toLowerCase();
    if (tag.contains('http://') ||
        tag.contains('https://') ||
        _protocolRelativeImageSrc.hasMatch(tag)) {
      throw FormatException(
        'answer $answerIndex rendered prefix $prefixIndex contains a network-backed HTML image; benchmark fixtures must render offline',
      );
    }
  }
}

final RegExp _rawImageTag = RegExp(r'<img\b[^>]*>', caseSensitive: false);
final RegExp _protocolRelativeImageSrc = RegExp(
  r'''\bsrc\s*=\s*["']?//''',
  caseSensitive: false,
);

bool _nodeHasNetworkImage(md.Node node) {
  if (node is! md.Element) return false;
  if (node.tag == 'img' && _isNetworkMediaTarget(node.attributes['src'])) {
    return true;
  }
  final children = node.children;
  if (children == null) return false;
  for (final child in children) {
    if (_nodeHasNetworkImage(child)) return true;
  }
  return false;
}

bool _isNetworkMediaTarget(String? raw) {
  final value = (raw ?? '').trim();
  if (value.isEmpty) return false;
  if (value.startsWith('//')) return true;
  final uri = Uri.tryParse(value);
  if (uri == null) return false;
  final scheme = uri.scheme.toLowerCase();
  return scheme == 'http' || scheme == 'https';
}
