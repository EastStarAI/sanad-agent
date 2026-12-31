/// Source scanner for user-visible Client literals that bypass localization.
///
/// Plan 463 / Issue #463. The scan blanks comments, then attributes string
/// literals to the argument slot that renders them: a `Text(...)` /
/// `SelectableText(...)` argument, a `ToastUtils.*` argument, or one of the
/// text-bearing named arguments below. A literal may sit anywhere inside that
/// slot (`Text(flag ? 'On' : 'Off')` counts both), which is what makes the
/// ratchet cover real copy instead of only the simplest call shape.
///
/// The scan is intentionally syntax-light so the guard needs no analyzer
/// dependency. Its documented limitation — copy moved into a variable far from
/// the widget — is covered by review and by the intentional-English list.
///
/// Shared by `test/guards/no_hardcoded_ui_strings_guard_test.dart` (the
/// ratchet) and `tool/l10n_inventory.dart` (the generated inventory).
library;

import 'dart:io';

/// Named arguments whose literal value is rendered to the user.
const Set<String> textArgumentSinks = <String>{
  'label',
  'labelText',
  'hintText',
  'hint',
  'helperText',
  'semanticsLabel',
  'title',
  'subtitle',
  'message',
  'description',
  'placeholder',
  'tooltip',
  'confirmButtonText',
  'cancelButtonText',
  'emptyLabel',
  'errorText',
};

/// Call prefixes whose argument expression is rendered to the user.
const Set<String> callSinkPrefixes = <String>{
  'Text',
  'SelectableText',
  'ToastUtils.showInfo',
  'ToastUtils.showSuccess',
  'ToastUtils.showError',
  'ToastUtils.showWarning',
};

/// Callees that carry technical strings, never copy, even inside a sink slot.
const Set<String> technicalCallees = <String>{
  'Key',
  'ValueKey',
  'UniqueKey',
  'Icon',
  'TextStyle',
  'AssetImage',
  'NetworkImage',
  'FileImage',
  'MemoryImage',
  'SvgPicture.asset',
  'Image.asset',
  'Image.network',
  'Uri.parse',
  'RegExp',
  'Duration',
  'Color',
  'Locale',
  'DateFormat',
  'formatLocaleDateTime',
  'formatLocaleDateTimeForLocale',
};

/// Argument labels that configure a widget instead of rendering its copy.
const Set<String> technicalArgumentLabels = <String>{
  'key',
  'style',
  'icon',
  'color',
  'duration',
  'padding',
  'margin',
  'fontFamily',
  'fontSize',
  'routeName',
  'name',
  'package',
};

/// Generated output and non-authored sources excluded from the scan.
const List<String> excludedSourcePrefixes = <String>['lib/l10n/'];

/// Generated file suffixes excluded from the scan.
const List<String> excludedSourceSuffixes = <String>[
  '.g.dart',
  '.gen.dart',
  '.freezed.dart',
];

/// Literals that stay English on purpose, keyed `<path>|<literal text>`.
///
/// Each entry carries its reason. Code blocks, inline code, terminal output,
/// tabular elapsed times, and protocol tokens belong here instead of being
/// forced through the catalog; the guard and the generated inventory both
/// drop these hits, so the list is the single honest record of the exception.
const Map<String, String> intentionalEnglish = <String, String>{
  'lib/features/settings/presentation/widgets/settings_pages/models_transcription_change_sheet.dart|Groq':
      'provider proper noun, identical in every locale',
  'lib/features/settings/presentation/widgets/settings_pages/models_transcription_change_sheet.dart|Deepgram':
      'provider proper noun, identical in every locale',
  'lib/features/devices/data/daemon/local_daemon_controller.dart|Source agent updates remain developer-managed.':
      'data-layer lifecycle diagnostic; the installer UI renders localized copy',
  r'lib/features/devices/data/daemon/source_daemon_controller.dart|Could not query the source-managed agent: $error':
      'data-layer diagnostic detail; the installer UI renders localized copy',
  'lib/features/devices/data/daemon/source_daemon_controller.dart|Source agent updates remain developer-managed.':
      'data-layer lifecycle diagnostic; the installer UI renders localized copy',
  r'lib/features/devices/data/daemon/standalone_daemon_controller.dart|Agent update request failed: $error':
      'data-layer diagnostic detail; the installer UI renders localized copy',
  r'lib/features/devices/data/daemon/standalone_daemon_controller.dart|Agent installation failed: $error':
      'data-layer diagnostic detail; the installer UI renders localized copy',
  r'lib/features/devices/data/daemon/standalone_daemon_controller.dart|The update failed and the previous agent was restored: ${outcome.actionableMessage}':
      'data-layer diagnostic detail; the installer UI renders localized copy',
  r'lib/features/devices/data/daemon/verified_agent_bootstrap_installer.dart|Release manifest ${manifest.version} does not match required agent $requested.':
      'data-layer verification diagnostic surfaced only through localized UI copy',
  r'lib/features/devices/data/daemon/verified_agent_bootstrap_installer.dart|Agent download failed with HTTP ${response.statusCode}.':
      'data-layer transport diagnostic surfaced only through localized UI copy',
  r'lib/features/devices/data/daemon/verified_agent_bootstrap_installer.dart|The downloaded agent failed platform trust verification (${trust.summary}).':
      'data-layer verification diagnostic surfaced only through localized UI copy',
  r'lib/features/devices/data/daemon/verified_agent_bootstrap_installer.dart|Could not install the verified agent: $error':
      'data-layer diagnostic detail; the installer UI renders localized copy',
  r'lib/features/devices/data/daemon/verified_agent_bootstrap_installer.dart|Agent download failed: $error':
      'data-layer diagnostic detail; the installer UI renders localized copy',
  r'lib/features/devices/data/daemon/verified_agent_bootstrap_installer.dart|Manifest request failed with HTTP ${response.statusCode}.':
      'data-layer transport diagnostic surfaced only through localized UI copy',
  r'lib/features/devices/data/daemon/verified_agent_bootstrap_installer.dart|Unable to fetch the release manifest: $error':
      'data-layer diagnostic detail; the installer UI renders localized copy',
  'lib/features/devices/presentation/widgets/onboarding_setup_choices.dart|Sanad Agent':
      'product brand name, identical in every locale',
  'lib/features/mcp/presentation/screens/add_mcp_server_screen.dart|{\\n  "mcpServers": { ... }\\n}':
      'JSON skeleton placeholder without user-facing wording',
  'lib/features/mcp/presentation/widgets/mcp_server_form_fields.dart|https://example.com/mcp':
      'example endpoint URL, identical in every locale',
  'lib/features/mcp/presentation/widgets/mcp_server_form_fields.dart|KEY_NAME':
      'environment variable identifier shown as an uppercase token',
  'lib/features/settings/presentation/widgets/settings_pages/general_page.dart|JSON':
      'macOS file-type filter label shown by the platform panel',
  'lib/features/settings/presentation/widgets/settings_pages/general_page.dart|English':
      'native language name; it must stay readable from either locale',
  'lib/features/settings/presentation/widgets/settings_pages/general_page.dart|العربية':
      'native language name; it must stay readable from either locale',
  'lib/features/settings/presentation/widgets/settings_pages/general_page.dart|System':
      'font family proper name',
  'lib/features/settings/presentation/widgets/settings_pages/general_page.dart|Cairo':
      'font family proper name',
  'lib/features/settings/presentation/widgets/settings_pages/general_page.dart|Inter':
      'font family proper name',
  'lib/features/settings/presentation/widgets/settings_pages/general_page.dart|Roboto':
      'font family proper name',
  'lib/features/settings/presentation/widgets/workspace_security_card.dart|workspace_security_mode_direct':
      'stable widget key id, never rendered as copy',
  'lib/features/settings/presentation/widgets/workspace_security_card.dart|workspace_security_mode_protected':
      'stable widget key id, never rendered as copy',
  'lib/features/settings/presentation/widgets/workspace_security_card.dart|workspace_security_discovery_owner_only':
      'stable widget key id, never rendered as copy',
  'lib/features/settings/presentation/widgets/workspace_security_card.dart|workspace_security_discovery_disabled':
      'stable widget key id, never rendered as copy',
  'lib/core/presentation/screens/not_found_screen.dart|404':
      'static HTTP-style status code, not translatable copy',
  'lib/features/auth/presentation/screens/splash_screen.dart|Sanad':
      'product brand name, identical in every locale',
  'lib/shared/widgets/app_window_title_bar.dart|Sanad':
      'product brand name, identical in every locale',
  'lib/features/home/presentation/widgets/mobile_app_bar.dart|Sanad':
      'product brand name, identical in every locale',
  'lib/core/presentation/app/app_shell.dart|Sanad':
      'product brand name used as the default window title',
  'lib/infrastructure/platform/window_manager_service.dart|Sanad':
      'native window title carrying the product brand name',
  'lib/features/home/presentation/widgets/status_bar.dart|SanadAgent':
      'local daemon product name shown as a protocol-style badge',
  r'lib/features/conversations/data/transport/command_response_errors.dart|${error.code}: $message':
      'transport diagnostic detail; the UI renders a localized failure reason',
  'lib/features/conversations/domain/models/session.dart|New Chat':
      'in-memory placeholder title replaced by the daemon-assigned title',
  'lib/features/home/presentation/screens/home_screen.dart|Loading...':
      'in-memory placeholder title replaced as soon as the session loads',
  'lib/features/conversations/presentation/bloc/session_cubit.dart|Loading...':
      'in-memory placeholder title replaced as soon as the session loads',
  r'lib/features/conversations/presentation/bloc/session_message_submission_coordinator.dart|${text.substring(0, 77)}...':
      'transport truncation marker applied to raw provider text',
  r'lib/infrastructure/platform/auto_update_service.dart|Could not check the signed update feed: $error':
      'diagnostic detail; the update UI renders localized copy',
  r'lib/infrastructure/platform/auto_update_service.dart|Release discovery failed with HTTP ${response.statusCode}.':
      'diagnostic detail; the update UI renders localized copy',
  r'lib/infrastructure/platform/auto_update_service.dart|Could not reach the official release manifest: $error':
      'diagnostic detail; the update UI renders localized copy',
};

/// One literal attributed to a UI sink.
class LiteralHit {
  const LiteralHit({
    required this.path,
    required this.line,
    required this.sink,
    required this.source,
  });

  /// Path relative to the Client package root, always `/` separated.
  final String path;

  /// 1-based line number inside the file.
  final int line;

  /// The sink that renders this literal (`Text`, `label:`, ...).
  final String sink;

  /// The literal exactly as authored, quotes included.
  final String source;

  /// The literal without its quotes, for reporting.
  String get text => unwrapLiteral(source);

  Map<String, Object> toJson() => <String, Object>{
    'path': path,
    'line': line,
    'sink': sink,
    'source': source,
  };

  @override
  String toString() => '$path:$line — $sink — $source';
}

/// The full scan of one package.
class ScanReport {
  ScanReport(this.hits, this.scannedFiles);

  final List<LiteralHit> hits;
  final List<String> scannedFiles;

  /// Literal count per scanned file, files with zero hits omitted.
  Map<String, int> get countsByFile {
    final counts = <String, int>{};
    for (final hit in hits) {
      counts.update(hit.path, (value) => value + 1, ifAbsent: () => 1);
    }
    final sortedKeys = counts.keys.toList()..sort();
    return <String, int>{for (final key in sortedKeys) key: counts[key]!};
  }

  List<LiteralHit> hitsFor(String path) =>
      hits.where((hit) => hit.path == path).toList();
}

/// Scans `<packageRoot>/lib` for user-visible literals.
ScanReport scanClientLib(Directory packageRoot) {
  final libRoot = Directory('${packageRoot.path}/lib');
  final sourceFiles =
      libRoot
          .listSync(recursive: true)
          .whereType<File>()
          .where((file) => file.path.endsWith('.dart'))
          .where((file) => !_isExcluded(relativePath(packageRoot, file)))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));

  final hits = <LiteralHit>[];
  final scanned = <String>[];
  for (final file in sourceFiles) {
    final path = relativePath(packageRoot, file);
    scanned.add(path);
    for (final hit in scanSource(path, file.readAsStringSync())) {
      if (intentionalEnglish.containsKey('${hit.path}|${hit.text}')) continue;
      hits.add(hit);
    }
  }
  return ScanReport(hits, scanned);
}

/// Returns `path` relative to [packageRoot], `/` separated.
String relativePath(Directory packageRoot, File file) {
  final root = packageRoot.path.endsWith('/')
      ? packageRoot.path
      : '${packageRoot.path}/';
  final absolute = file.absolute.path;
  return (absolute.startsWith(root) ? absolute.substring(root.length) : absolute)
      .replaceAll(r'\', '/');
}

/// Scans one source text, returning every literal attributed to a UI sink.
List<LiteralHit> scanSource(String path, String source) {
  final cleaned = _CleanedSource.parse(source);
  final code = cleaned.code;
  final spans = _sinkSpans(code);
  final lineStarts = _lineStarts(source);
  final seen = <int>{};
  final hits = <LiteralHit>[];

  for (final literal in cleaned.literals) {
    if (!_isUserVisibleText(literal.unwrapped)) continue;
    final span = _innermostSpan(spans, literal.start);
    if (span == null) continue;
    if (_isTechnicalPosition(code, literal.start, literal.start + literal.raw.length)) {
      continue;
    }
    if (!seen.add(literal.start)) continue;
    hits.add(
      LiteralHit(
        path: path,
        line: _lineAt(lineStarts, literal.start),
        sink: span.name,
        source: literal.raw,
      ),
    );
  }
  return hits;
}

/// Whether [text] is copy rather than a technical token.
///
/// Empty strings, whitespace, punctuation-only labels, and single characters
/// that carry no words are not user-facing sentences; the inventory never
/// counted them and the ratchet must not grow because of a bullet glyph.
bool _isUserVisibleText(String text) {
  if (text.trim().isEmpty) return false;
  if (!_hasLetterOrDigit.hasMatch(text)) return false;
  // A lone symbol such as `•`, `—`, `+`, or a single Latin letter placeholder.
  final stripped = text.replaceAll(RegExp(r'\$\{[^}]*\}'), 'x').trim();
  return stripped.length > 1 || _hasLatinOrArabicWord.hasMatch(stripped);
}

final RegExp _hasLetterOrDigit = RegExp(r'[\p{L}\p{N}]', unicode: true);
final RegExp _hasLatinOrArabicWord = RegExp(
  r'[\p{L}]{2,}|[\p{N}]{2,}',
  unicode: true,
);

class _ArgumentSpan {
  const _ArgumentSpan(this.name, this.start, this.end);

  final String name;
  final int start;
  final int end;

  int get length => end - start;

  bool contains(int offset) => offset >= start && offset < end;
}

/// Every argument slot that renders copy, with its bounds in [code].
List<_ArgumentSpan> _sinkSpans(String code) {
  final spans = <_ArgumentSpan>[];

  for (final match in _callOpener.allMatches(code)) {
    final name = match.group(1)!;
    final open = match.end - 1;
    final close = _matchingClose(code, open);
    if (close == null) continue;
    final end = _firstTopLevelBreak(code, open + 1, close);
    spans.add(_ArgumentSpan(name, open + 1, end));
  }

  for (final match in _namedArgument.allMatches(code)) {
    final name = match.group(1)!;
    final valueStart = match.end;
    final end = _expressionEnd(code, valueStart);
    spans.add(_ArgumentSpan('$name:', valueStart, end));
  }

  return spans;
}

/// Returns the smallest span containing [offset], preferring named arguments.
_ArgumentSpan? _innermostSpan(List<_ArgumentSpan> spans, int offset) {
  _ArgumentSpan? best;
  for (final span in spans) {
    if (!span.contains(offset)) continue;
    if (best == null || span.length < best.length) {
      best = span;
    }
  }
  return best;
}

final RegExp _callOpener = RegExp(
  '(?:^|[^A-Za-z0-9_.])('
  '${callSinkPrefixes.map(RegExp.escape).join('|')})'
  r'\s*\(',
);

final RegExp _namedArgument = RegExp(
  '(?:^|[^A-Za-z0-9_.])(${textArgumentSinks.join('|')})'
  r'\s*:\s*',
);

/// The offset of the bracket that closes the one at [open], or null.
int? _matchingClose(String code, int open) {
  var depth = 0;
  for (var index = open; index < code.length; index++) {
    final char = code[index];
    if (char == '(' || char == '[' || char == '{') {
      depth++;
    } else if (char == ')' || char == ']' || char == '}') {
      depth--;
      if (depth == 0) return index;
    }
  }
  return null;
}

/// The offset of the first `,` at the same nesting level, or [close].
int _firstTopLevelBreak(String code, int start, int close) {
  var depth = 0;
  for (var index = start; index < close; index++) {
    final char = code[index];
    if (char == '(' || char == '[' || char == '{') {
      depth++;
    } else if (char == ')' || char == ']' || char == '}') {
      depth--;
    } else if (char == ',' && depth == 0) {
      return index;
    }
  }
  return close;
}

/// The offset where the expression starting at [start] ends.
int _expressionEnd(String code, int start) {
  var depth = 0;
  for (var index = start; index < code.length; index++) {
    final char = code[index];
    if (char == '(' || char == '[' || char == '{') {
      depth++;
      continue;
    }
    if (char == ')' || char == ']' || char == '}') {
      if (depth == 0) return index;
      depth--;
      continue;
    }
    if (depth == 0 && (char == ',' || char == ';')) return index;
  }
  return code.length;
}

/// Whether the literal at [literalStart] sits in a technical slot.
bool _isTechnicalPosition(String code, int literalStart, int literalEnd) {
  // A map/JSON key read: `json['message']`.
  if (_isIndexKey(code, literalStart, literalEnd)) return true;

  for (final open in _enclosingParens(code, literalStart)) {
    final callee = _calleeBefore(code, open);
    if (callee != null && technicalCallees.contains(callee)) return true;

    final label = _argumentLabel(code, open, literalStart);
    if (label != null && technicalArgumentLabels.contains(label)) return true;
  }
  return false;
}

/// Whether the literal is the key of an index access: `map['key']`.
bool _isIndexKey(String code, int literalStart, int literalEnd) {
  var before = literalStart - 1;
  while (before >= 0 && _isWhitespace(code[before])) {
    before--;
  }
  var after = literalEnd;
  while (after < code.length && _isWhitespace(code[after])) {
    after++;
  }
  return before >= 0 &&
      code[before] == '[' &&
      after < code.length &&
      code[after] == ']';
}

bool _isWhitespace(String char) =>
    char == ' ' || char == '\n' || char == '\t' || char == '\r';

/// Open parens that enclose [position], innermost first.
List<int> _enclosingParens(String code, int position) {
  final opens = <int>[];
  var depth = 0;
  for (var index = position - 1; index >= 0; index--) {
    final char = code[index];
    if (char == ')' || char == ']' || char == '}') {
      depth++;
      continue;
    }
    if (char == '(') {
      if (depth == 0) {
        opens.add(index);
      } else {
        depth--;
      }
      continue;
    }
    if (char == '[' || char == '{') {
      if (depth > 0) depth--;
    }
  }
  return opens;
}

/// The identifier chain immediately before an open paren, e.g. `Image.asset`.
String? _calleeBefore(String code, int open) {
  var index = open - 1;
  while (index >= 0 && (code[index] == ' ' || code[index] == '\n')) {
    index--;
  }
  final end = index + 1;
  while (index >= 0) {
    final char = code[index];
    final isSegmentChar =
        char == '.' || char == '_' || char == r'$' || _isWordChar(char);
    if (!isSegmentChar) break;
    index--;
  }
  if (end == index + 1) return null;
  final chain = code.substring(index + 1, end);
  final segments = chain.split('.');
  return segments.length >= 2
      ? '${segments[segments.length - 2]}.${segments.last}'
      : segments.last;
}

/// The argument label that owns [position] inside the paren at [open].
String? _argumentLabel(String code, int open, int position) {
  var depth = 0;
  var argumentStart = open + 1;
  for (var index = open + 1; index < position; index++) {
    final char = code[index];
    if (char == '(' || char == '[' || char == '{') {
      depth++;
    } else if (char == ')' || char == ']' || char == '}') {
      depth--;
    } else if (char == ',' && depth == 0) {
      argumentStart = index + 1;
    }
  }
  final text = code.substring(argumentStart, position);
  final match = RegExp(r'^\s*([A-Za-z_]\w*)\s*:\s*').firstMatch(text);
  return match?.group(1);
}

bool _isWordChar(String char) {
  final unit = char.codeUnitAt(0);
  return (unit >= 0x30 && unit <= 0x39) ||
      (unit >= 0x41 && unit <= 0x5A) ||
      (unit >= 0x61 && unit <= 0x7A);
}

int _lineAt(List<int> lineStarts, int offset) {
  var low = 0;
  var high = lineStarts.length - 1;
  while (low < high) {
    final middle = (low + high + 1) ~/ 2;
    if (lineStarts[middle] <= offset) {
      low = middle;
    } else {
      high = middle - 1;
    }
  }
  return low + 1;
}

List<int> _lineStarts(String source) {
  final starts = <int>[0];
  for (var index = 0; index < source.length; index++) {
    if (source.codeUnitAt(index) == 0x0A) starts.add(index + 1);
  }
  return starts;
}

bool _isExcluded(String path) {
  for (final prefix in excludedSourcePrefixes) {
    if (path.startsWith(prefix)) return true;
  }
  for (final suffix in excludedSourceSuffixes) {
    if (path.endsWith(suffix)) return true;
  }
  return false;
}

/// Removes the quotes from a Dart string literal and unescapes its content.
String unwrapLiteral(String raw) {
  var text = raw;
  if (text.startsWith('r')) text = text.substring(1);
  for (final quote in <String>["'''", '"""', "'", '"']) {
    if (text.length >= quote.length * 2 &&
        text.startsWith(quote) &&
        text.endsWith(quote)) {
      return text.substring(quote.length, text.length - quote.length);
    }
  }
  return text;
}

class _Literal {
  const _Literal({
    required this.start,
    required this.raw,
  });

  final int start;
  final String raw;

  String get unwrapped => unwrapLiteral(raw);
}

class _CleanedSource {
  _CleanedSource(this.code, this.literals);

  /// Source with comments replaced by spaces; offsets are preserved.
  final String code;
  final List<_Literal> literals;

  static _CleanedSource parse(String source) {
    final buffer = StringBuffer();
    final literals = <_Literal>[];
    var index = 0;

    while (index < source.length) {
      final char = source[index];

      // Line comment.
      if (char == '/' && index + 1 < source.length && source[index + 1] == '/') {
        while (index < source.length && source[index] != '\n') {
          buffer.write(' ');
          index++;
        }
        continue;
      }

      // Block comment, which Dart allows to nest.
      if (char == '/' && index + 1 < source.length && source[index + 1] == '*') {
        var depth = 0;
        while (index < source.length) {
          if (source.startsWith('/*', index)) {
            depth++;
            buffer.write('  ');
            index += 2;
            continue;
          }
          if (source.startsWith('*/', index)) {
            depth--;
            buffer.write('  ');
            index += 2;
            if (depth == 0) break;
            continue;
          }
          buffer.write(source[index] == '\n' ? '\n' : ' ');
          index++;
        }
        continue;
      }

      if (char == "'" || char == '"') {
        final start = _rawPrefixStart(source, index);
        final end = _stringEnd(source, index);
        final raw = source.substring(start, end);
        literals.add(_Literal(start: start, raw: raw));
        // `source[0..index)` is already in the buffer, including a raw `r`.
        buffer.write(
          source.substring(index, end).replaceAll(RegExp(r'[^\n]'), 'x'),
        );
        index = end;
        continue;
      }

      buffer.write(char);
      index++;
    }

    return _CleanedSource(buffer.toString(), literals);
  }

  /// A raw string literal's `r` prefix belongs to the literal.
  static int _rawPrefixStart(String source, int quoteIndex) {
    if (quoteIndex == 0) return quoteIndex;
    final previous = source.codeUnitAt(quoteIndex - 1);
    // Only `r` immediately before the quote, not the tail of an identifier.
    if (previous != 0x72 && previous != 0x52) return quoteIndex;
    if (quoteIndex >= 2) {
      final before = source.codeUnitAt(quoteIndex - 2);
      final isIdentifier =
          before == 0x5F ||
          (before >= 0x30 && before <= 0x39) ||
          (before >= 0x41 && before <= 0x5A) ||
          (before >= 0x61 && before <= 0x7A);
      if (isIdentifier) return quoteIndex;
    }
    return quoteIndex - 1;
  }

  /// Returns the offset just past the literal that starts at [quoteIndex].
  static int _stringEnd(String source, int quoteIndex) {
    final quote = source[quoteIndex];
    final triple = source.startsWith(quote * 3, quoteIndex);
    final raw =
        quoteIndex > 0 &&
        (source[quoteIndex - 1] == 'r' || source[quoteIndex - 1] == 'R');
    var index = quoteIndex + (triple ? 3 : 1);

    while (index < source.length) {
      if (!raw && source[index] == r'\') {
        index += 2;
        continue;
      }
      if (triple) {
        if (source.startsWith(quote * 3, index)) return index + 3;
      } else {
        if (source[index] == quote) return index + 1;
        if (source[index] == '\n') return index; // Unterminated literal.
      }
      index++;
    }
    return source.length;
  }
}
