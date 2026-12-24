import 'dart:convert';
import 'dart:typed_data';

/// Pure text policy of the direct workspace file read.
///
/// Mirrors the Agent's `WorkspaceFileContentPolicy` limits so a direct text
/// page is indistinguishable from the Agent reply: the same 10 MiB read
/// ceiling, the same binary rules, the same logical-line splitting, line clip
/// marker, 2000-line/2000-column/50000-character page bounds and revision
/// token. Kept platform-neutral; the conditional reader owns all `dart:io`.

/// The largest file the Agent reader admits (10 MiB).
const int kLocalTextReadCeilingBytes = 10 * 1024 * 1024;

/// The largest image the viewer renders from disk (5 MB).
const int kLocalImagePreviewCeilingBytes = 5 * 1024 * 1024;

const int kLocalMaxPageLines = 2000;
const int kLocalMaxLineChars = 2000;
const int kLocalMaxOutputChars = 50000;
const int kLocalBinarySniffBytes = 4096;

/// Formats Flutter decodes by itself; no image package is added.
const Set<String> kLocalImageExtensions = {'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp'};

/// Whether [relativePath] names an image the viewer can decode directly.
bool isLocalImagePath(String relativePath) {
  final normalized = relativePath.replaceAll('\\', '/');
  final slash = normalized.lastIndexOf('/');
  final name = (slash < 0 ? normalized : normalized.substring(slash + 1)).toLowerCase();
  final dot = name.lastIndexOf('.');
  if (dot <= 0) return false;
  return kLocalImageExtensions.contains(name.substring(dot + 1));
}

/// The binary heuristic shared by the Agent readers.
///
/// A NUL byte is decisive; otherwise a high share of control characters marks
/// the leading sample as binary.
bool looksBinaryBytes(List<int> bytes) {
  if (bytes.isEmpty) return false;
  var nonPrintableCount = 0;
  for (final byte in bytes) {
    if (byte == 0) return true;
    if (byte < 9 || (byte > 13 && byte < 32)) {
      nonPrintableCount++;
    }
  }
  return nonPrintableCount / bytes.length > 0.3;
}

/// Strict UTF-8 text, or null when the bytes are binary.
///
/// A NUL anywhere is decisive, the control-character share is judged on the
/// leading sample, and malformed UTF-8 is binary rather than replacement text.
String? admittedLocalText(Uint8List bytes) {
  for (final byte in bytes) {
    if (byte == 0) return null;
  }
  final head = bytes.length > kLocalBinarySniffBytes
      ? Uint8List.sublistView(bytes, 0, kLocalBinarySniffBytes)
      : bytes;
  if (looksBinaryBytes(head)) return null;
  try {
    return utf8.decode(bytes);
  } on FormatException {
    return null;
  }
}

/// One bounded page of logical lines, matching the Agent's line rules.
///
/// `\n`, `\r\n` and `\r` separate lines, a trailing separator adds no empty
/// line, and a page stops at its first lookahead line so its work is bounded
/// by the page rather than the file.
({List<String> lines, bool truncated, int? nextOffset}) extractLocalPage(
  String content,
  int offset,
  int? limit,
) {
  final start = offset < 0 ? 0 : offset;
  final pageLimit = (limit ?? kLocalMaxPageLines).clamp(1, kLocalMaxPageLines);
  final lines = <String>[];
  var selectedChars = 0;
  var consumed = 0;
  var pageClosed = false;
  for (final range in _lineRanges(content)) {
    final index = consumed++;
    if (index < start) continue;
    if (!pageClosed) {
      if (lines.length < pageLimit) {
        final line = content.substring(range.start, range.end);
        final clipped = line.length > kLocalMaxLineChars;
        final bounded = clipped
            ? '${line.substring(0, kLocalMaxLineChars)}... (line truncated to $kLocalMaxLineChars chars)'
            : line;
        final addedChars = bounded.length + (lines.isEmpty ? 0 : 1);
        if (selectedChars + addedChars <= kLocalMaxOutputChars) {
          lines.add(bounded);
          selectedChars += addedChars;
          continue;
        }
      }
      pageClosed = true;
    }
    break;
  }
  final startIndex = start < consumed ? start : consumed;
  final nextOffset = startIndex + lines.length;
  return (lines: lines, truncated: nextOffset < consumed, nextOffset: nextOffset);
}

/// Line boundaries with the Agent's splitting rules.
Iterable<({int start, int end})> _lineRanges(String content) sync* {
  var start = 0;
  var index = 0;
  while (index < content.length) {
    final unit = content.codeUnitAt(index);
    if (unit == 0x0A || unit == 0x0D) {
      yield (start: start, end: index);
      if (unit == 0x0D && index + 1 < content.length && content.codeUnitAt(index + 1) == 0x0A) {
        index++;
      }
      start = index + 1;
    }
    index++;
  }
  if (start < content.length) yield (start: start, end: content.length);
}

/// The Agent's opaque revision token for one file state.
String localFileRevision(
  String relativePath, {
  required int size,
  required DateTime modified,
  required DateTime changed,
}) =>
    '$relativePath|$size|${modified.microsecondsSinceEpoch}|${changed.microsecondsSinceEpoch}';
