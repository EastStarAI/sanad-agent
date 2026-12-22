import 'dart:convert';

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
/// Both paths must bound text identically: the same byte ceiling, line,
/// per-line and output caps, and the same line splitting. Credential and
/// private-key refusals live here too, so the model tool and the command cannot
/// drift apart.
abstract final class WorkspaceFileContentPolicy {
  static const int maxReadBytes = 10 * 1024 * 1024;
  static const int maxLines = 2000;
  static const int maxLineChars = 2000;
  static const int maxOutputChars = 50000;

  /// Splits [content] into logical lines and returns the bounded page at
  /// zero-based [offset].
  static WorkspaceLinesPage extractLines(
    String content,
    int offset,
    int? limit,
  ) {
    final lines = const LineSplitter().convert(content);
    final startIndex = offset.clamp(0, lines.length);
    final pageLimit = (limit ?? maxLines).clamp(1, maxLines);
    final requestedEnd = (startIndex + pageLimit).clamp(0, lines.length);
    final selectedLines = <String>[];
    var selectedChars = 0;
    var clippedLines = 0;
    for (var index = startIndex; index < requestedEnd; index++) {
      final line = lines[index];
      final clipped = line.length > maxLineChars;
      final boundedLine = clipped
          ? '${line.substring(0, maxLineChars)}... (line truncated to $maxLineChars chars)'
          : line;
      final addedChars = boundedLine.length + (selectedLines.isEmpty ? 0 : 1);
      if (selectedChars + addedChars > maxOutputChars) {
        break;
      }
      selectedLines.add(boundedLine);
      if (clipped) clippedLines++;
      selectedChars += addedChars;
    }
    final endIndex = startIndex + selectedLines.length;
    return WorkspaceLinesPage(
      lines: selectedLines,
      startIndex: startIndex,
      totalLines: lines.length,
      truncated: endIndex < lines.length,
      nextOffset: endIndex,
      clippedLines: clippedLines,
    );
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
  /// contains a private-key block.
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

  /// Whether [text] carries a private-key block in its leading bytes.
  ///
  /// Only the head is inspected: a key file is refused before it is paged, and
  /// scanning the whole file would make refusal cost grow with file size.
  static bool containsPrivateKey(String text) {
    const sniffChars = 8192;
    final head = text.length > sniffChars
        ? text.substring(0, sniffChars)
        : text;
    return _privateKeyBlock.hasMatch(head);
  }
}
