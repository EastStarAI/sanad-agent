import 'package:path/path.dart' as p;

/// One bounded page of logical lines.
///
/// [truncated] means more lines exist after this page; [clippedLines] counts
/// lines shortened to the per-line character cap, so a page cut by a limit is
/// never confused with a long line that was clipped.
class WorkspaceLinesPage {
  const WorkspaceLinesPage({
    required this.lines,
    required this.startIndex,
    required this.totalLines,
    required this.truncated,
    required this.nextOffset,
    this.clippedLines = 0,
  });

  final List<String> lines;
  final int startIndex;
  final int totalLines;
  final bool truncated;
  final int nextOffset;
  final int clippedLines;
}

/// The one content policy shared by the model's `file_read` tool and the
/// Client-addressable workspace file reader.
///
/// Both paths bound text identically: the same byte ceiling, line, per-line and
/// output caps, and the same line splitting. Credential and private-key rules
/// are used by the Client-addressable reader only; the model tool neither
/// refuses those files nor gains them through this policy.
abstract final class WorkspaceFileContentPolicy {
  static const int maxReadBytes = 10 * 1024 * 1024;
  static const int maxLines = 2000;
  static const int maxLineChars = 2000;
  static const int maxOutputChars = 50000;

  /// Splits [content] into logical lines and returns the bounded page at
  /// zero-based [offset], with the exact total line count.
  ///
  /// Lines are produced lazily: only the page is held, never the whole file's
  /// line list.
  static WorkspaceLinesPage extractLines(
    String content,
    int offset,
    int? limit,
  ) {
    final scan = _scan(content, offset, limit, stopAfterPage: false);
    return WorkspaceLinesPage(
      lines: scan.lines,
      startIndex: scan.startIndex,
      totalLines: scan.consumed,
      truncated: scan.truncated,
      nextOffset: scan.nextOffset,
      clippedLines: scan.clippedLines,
    );
  }

  /// One bounded page without the total line count.
  ///
  /// It stops at the first line after the page, so its work is bounded by the
  /// page instead of the file.
  static ({
    List<String> lines,
    bool truncated,
    int nextOffset,
    int clippedLines,
  })
  extractPage(String content, int offset, int? limit) {
    final scan = _scan(content, offset, limit, stopAfterPage: true);
    return (
      lines: scan.lines,
      truncated: scan.truncated,
      nextOffset: scan.nextOffset,
      clippedLines: scan.clippedLines,
    );
  }

  static _Scan _scan(
    String content,
    int offset,
    int? limit, {
    required bool stopAfterPage,
  }) {
    final ranges = _lineRanges(content).iterator;
    final start = offset < 0 ? 0 : offset;
    final pageLimit = (limit ?? maxLines).clamp(1, maxLines);
    final lines = <String>[];
    var selectedChars = 0;
    var clippedLines = 0;
    var consumed = 0;
    var pageClosed = false;
    while (ranges.moveNext()) {
      final range = ranges.current;
      final index = consumed++;
      if (index < start) continue;
      if (!pageClosed) {
        if (lines.length < pageLimit) {
          final line = content.substring(range.start, range.end);
          final clipped = line.length > maxLineChars;
          final bounded = clipped
              ? '${line.substring(0, maxLineChars)}... (line truncated to $maxLineChars chars)'
              : line;
          final addedChars = bounded.length + (lines.isEmpty ? 0 : 1);
          if (selectedChars + addedChars <= maxOutputChars) {
            lines.add(bounded);
            if (clipped) clippedLines++;
            selectedChars += addedChars;
            continue;
          }
        }
        pageClosed = true;
      }
      if (stopAfterPage) break;
    }
    final startIndex = start < consumed ? start : consumed;
    final nextOffset = startIndex + lines.length;
    return _Scan(
      lines: lines,
      startIndex: startIndex,
      consumed: consumed,
      truncated: nextOffset < consumed,
      nextOffset: nextOffset,
      clippedLines: clippedLines,
    );
  }

  /// Line boundaries with the same rules as [LineSplitter]: `\n`, `\r\n` and
  /// `\r` separate lines, and a trailing separator does not add an empty line.
  static Iterable<({int start, int end})> _lineRanges(String content) sync* {
    var start = 0;
    var index = 0;
    while (index < content.length) {
      final unit = content.codeUnitAt(index);
      if (unit == 0x0A || unit == 0x0D) {
        yield (start: start, end: index);
        if (unit == 0x0D &&
            index + 1 < content.length &&
            content.codeUnitAt(index + 1) == 0x0A) {
          index++;
        }
        start = index + 1;
      }
      index++;
    }
    if (start < content.length) yield (start: start, end: content.length);
  }

  /// Basenames that always hold credentials or a private key.
  static const Set<String> _credentialNames = {
    '.netrc',
    '.git-credentials',
    '.npmrc',
    '.pypirc',
    '.htpasswd',
    '.pgpass',
    'id_rsa',
    'id_dsa',
    'id_ecdsa',
    'id_ed25519',
    'credentials',
    'credentials.json',
    'service-account.json',
  };

  /// Suffixes whose content is a key, a certificate bundle or a key store.
  static const Set<String> _credentialSuffixes = {
    '.pem',
    '.key',
    '.p12',
    '.pfx',
    '.jks',
    '.keystore',
    '.kdbx',
    '.ppk',
  };

  /// Path fragments of credential stores that live in fixed OS locations.
  static const List<String> _credentialPathFragments = [
    '/.ssh/',
    '/.gnupg/',
    '/.aws/credentials',
    '/.docker/config.json',
    '/.kube/config',
    '/.config/gcloud/',
    '/.config/gh/hosts.yml',
  ];

  /// Whether [path] names a known private-key or credential file.
  ///
  /// A filename rule is not a guarantee: callers also refuse content that
  /// contains a private-key marker.
  static bool isCredentialFile(String path) {
    final name = p.basename(path).toLowerCase();
    if (_credentialNames.contains(name)) return true;
    for (final suffix in _credentialSuffixes) {
      if (name.endsWith(suffix)) return true;
    }
    final normalized = path.replaceAll('\\', '/').toLowerCase();
    final padded = normalized.startsWith('/') ? normalized : '/$normalized';
    for (final fragment in _credentialPathFragments) {
      if (padded.contains(fragment)) return true;
    }
    return false;
  }

  static final _privateKeyBlock = RegExp(
    r'-----BEGIN [A-Z0-9 ]*PRIVATE KEY( BLOCK)?-----',
  );

  /// Whether [text] carries a known private-key marker anywhere in it.
  ///
  /// This is a known-secret rule, not an assurance that arbitrary text carries
  /// no secret: only markers are recognised, and a key without one is not.
  static bool containsPrivateKey(String text) =>
      _privateKeyBlock.hasMatch(text);
}

class _Scan {
  const _Scan({
    required this.lines,
    required this.startIndex,
    required this.consumed,
    required this.truncated,
    required this.nextOffset,
    required this.clippedLines,
  });

  final List<String> lines;
  final int startIndex;
  final int consumed;
  final bool truncated;
  final int nextOffset;
  final int clippedLines;
}
