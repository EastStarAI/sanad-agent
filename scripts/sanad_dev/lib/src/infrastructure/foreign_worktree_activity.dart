import 'dart:convert';
import 'dart:io';

import 'path_equivalence.dart';

/// One build or test process found inside the invoking worktree.
class ForeignWorktreeActivity {
  const ForeignWorktreeActivity({
    required this.pid,
    required this.command,
    this.ownerUnknown = false,
  });

  final int pid;
  final String command;

  /// True when ownership could not be proved, so the guard refused fail-closed.
  final bool ownerUnknown;

  /// Redacted one-line summary safe to print and to quote in a report.
  String get summary {
    final base = 'PID $pid: ${redactCommandLine(command).trim()}';
    return ownerUnknown ? '$base (worktree owner unknown)' : base;
  }
}

/// Placeholder that replaces a redacted command-line value.
const redactedCommandLineValue = '<redacted>';

/// Name fragments that make a command-line flag or variable value secret-like.
///
/// Guard output is printed and often pasted into a report, so a value carried by
/// a token-like flag must never appear verbatim.
const secretLikeArgumentNameFragments = <String>[
  'token',
  'secret',
  'key',
  'password',
  'passwd',
  'pwd',
  'credential',
  'auth',
  'bearer',
  'session',
  'cookie',
];

final RegExp _tokenPattern = RegExp(r'\S+');
final RegExp _flagValuePattern = RegExp(
  r'(--?[A-Za-z0-9_.-]+)(\s+)(?!-)(?:"[^"]*"|[^\s]+)',
);

/// Matches one header flag and its value.
///
/// The value may be double-quoted, single-quoted, or an unquoted `Name: value`
/// pair; a bare `Name:` name is also matched so a shell-split header still loses
/// its value.
final RegExp _headerPattern = RegExp(
  r'''(-{1,2}(?:header|Header|HEADER|[Hh]|cookie|COOKIE|[Bb]))(\s+)("[^"]*"|'[^']*'|[A-Za-z0-9_-]+:(?:\s+[^\s]+)?|\S+)''',
);

bool _isSecretLikeArgumentName(String name) {
  final lower = name.replaceFirst(RegExp(r'^--?'), '').toLowerCase();
  return secretLikeArgumentNameFragments.any(lower.contains);
}

/// The secret-bearing header name in [value], or null when it is not one.
///
/// `-H "Authorization: Bearer …"` names no secret-like flag, so the flag-value
/// rule alone would print the token: the header name before the first `:` has to
/// decide instead.
String? _secretHeaderName(String value) {
  final unquoted = value.replaceAll(RegExp(r'''^["']|["']$'''), '');
  final separator = unquoted.indexOf(':');
  if (separator <= 0) return null;
  final name = unquoted.substring(0, separator).trim();
  return _isSecretLikeArgumentName(name) ? name : null;
}

/// Redacts the value of every header flag that carries a secret-like name.
String _redactHeaderValues(String command) => command.replaceAllMapped(
  _headerPattern,
  (match) => _secretHeaderName(match.group(3)!) == null
      ? match.group(0)!
      : '${match.group(1)}${match.group(2)}$redactedCommandLineValue',
);

/// Redacts secret-like values from a foreign command line before printing.
///
/// Handles `NAME=value` (including nested forms such as
/// `--dart-define=SANAD_TOKEN=abc`), the separated `--flag value` form, and a
/// header value such as `-H "Authorization: …"`, and leaves every other token
/// untouched.
String redactCommandLine(String command) {
  final assignments = command.replaceAllMapped(
    _tokenPattern,
    (match) => _redactAssignments(match.group(0)!),
  );
  final headers = _redactHeaderValues(assignments);
  return headers.replaceAllMapped(_flagValuePattern, (match) {
    final flag = match.group(1)!;
    if (!_isSecretLikeArgumentName(flag)) return match.group(0)!;
    return '$flag${match.group(2)}$redactedCommandLineValue';
  });
}

/// Redacts every `name=value` segment of one whitespace-free token.
///
/// Walking the `=` segments reaches a value nested inside another assignment,
/// which a single left-to-right match would skip.
String _redactAssignments(String token) {
  if (!token.contains('=')) return token;
  final segments = token.split('=');
  final result = <String>[segments.first];
  for (var index = 1; index < segments.length; index++) {
    final name = segments[index - 1];
    result.add(
      _isSecretLikeArgumentName(name)
          ? redactedCommandLineValue
          : segments[index],
    );
  }
  return result.join('=');
}

/// Command-line fragments that make a process a build or test workload.
///
/// A restart issued while one of these runs in the same worktree competes for
/// the same build outputs and produces a misleading result, so sanad-dev
/// reports it instead of waiting for an unbounded rebuild.
const foreignWorktreeActivityFragments = <String>[
  'flutter test',
  'dart test',
  'flutter build',
  'dart build',
  'dart compile',
  'flutter assemble',
  'xcodebuild',
  'cargokit',
  'flutter pub get',
  'dart pub get',
];

typedef ProcessLister = Future<List<String>> Function();
typedef WorktreeRootLister =
    Future<List<String>?> Function(String workspaceRoot);
typedef ProcessCwdReader = Future<String?> Function(int pid);

/// Detects build/test processes owned by [workspaceRoot] (or whose owner
/// cannot be ruled out when [workspaceRoot] is involved).
///
/// Uses one `ps` (POSIX) or `Get-CimInstance` (Windows) call and filters in
/// process. Each build/test owner is resolved to the most specific known root
/// from `git worktree list --porcelain`, resolving symlinked path spellings in
/// both directions. A readable working directory is also an owner, so a command
/// naming one worktree while running in another blocks both; an ambiguous
/// command naming multiple worktrees is settled by cwd when readable. Unknown
/// ownership for a process touching [workspaceRoot] fails closed.
Future<List<ForeignWorktreeActivity>> detectForeignWorktreeActivity({
  required String workspaceRoot,
  ProcessLister? listProcessCommandLines,
  WorktreeRootLister? listWorktreeRoots,
  ProcessCwdReader? readProcessCwd,
  int? currentPid,
}) async {
  if (workspaceRoot.trim().isEmpty) return const [];
  final lister = listProcessCommandLines ?? _defaultProcessLister;
  final ownPid = currentPid ?? pid;
  final candidates = <({int pid, String command})>[];
  for (final line in await lister()) {
    final separator = line.indexOf('\u0000');
    if (separator <= 0) continue;
    final processId = int.tryParse(line.substring(0, separator).trim());
    final command = line.substring(separator + 1);
    if (processId == null || processId == ownPid) continue;
    if (!_invokesBuildOrTest(command.toLowerCase())) continue;
    candidates.add((pid: processId, command: command));
  }
  if (candidates.isEmpty) return const [];

  final rootLister = listWorktreeRoots ?? _defaultWorktreeRootLister;
  final cwdReader = readProcessCwd ?? _defaultProcessCwd;
  final knownRoots = await rootLister(workspaceRoot);
  final pathCache = <String, String>{};
  final targetId = _canonicalRootId(workspaceRoot, pathCache);
  final targetRoots = <String>{_normalizeRoot(workspaceRoot), targetId};
  final aliases = (knownRoots == null || knownRoots.isEmpty)
      ? null
      : _buildWorktreeAliases(knownRoots, pathCache);

  final activities = <ForeignWorktreeActivity>[];
  final fallbackAliases = [
    for (final root in targetRoots) (prefix: root, ownerId: targetId),
  ]..sort((a, b) => b.prefix.length.compareTo(a.prefix.length));
  for (final candidate in candidates) {
    final texts = _commandSearchTexts(candidate.command, pathCache);
    final commandOwners = _matchedWorktreeOwners(
      texts,
      aliases ?? fallbackAliases,
    );
    bool blocks;
    var ownerUnknown = false;

    if (aliases == null) {
      // Without `git worktree list`, a nested worktree cannot be separated from
      // the caller checkout: fail closed if command or cwd lies under caller.
      blocks = commandOwners.isNotEmpty;
      if (!blocks) {
        final cwd = await cwdReader(candidate.pid);
        blocks =
            cwd != null &&
            _mostSpecificWorktreeOwner(cwd, fallbackAliases, pathCache) != null;
      }
      ownerUnknown = blocks;
    } else if (commandOwners.length == 1 && commandOwners.single == targetId) {
      blocks = true;
    } else {
      final cwd = await cwdReader(candidate.pid);
      final cwdOwner = cwd == null
          ? null
          : _mostSpecificWorktreeOwner(cwd, aliases, pathCache);
      blocks =
          cwdOwner == targetId ||
          (cwdOwner == null && commandOwners.contains(targetId));
      ownerUnknown = cwdOwner == null && blocks;
    }

    if (blocks) {
      activities.add(
        ForeignWorktreeActivity(
          pid: candidate.pid,
          command: candidate.command,
          ownerUnknown: ownerUnknown,
        ),
      );
    }
  }
  activities.sort((left, right) => left.pid.compareTo(right.pid));
  return activities;
}

const _leadingBoundaryChars = {' ', '\t', '\'', '"', ':', '=', ','};
const _trailingBoundaryChars = {'/', ' ', '\t', '\'', '"', ':', '=', ','};
final _quotedPathPattern = RegExp(
  r'''["']((?:file://)?(?:[A-Za-z]:[/\\]|/)[^"']+)["']''',
);
final _absolutePathPattern = RegExp(
  r'''(?:^|[\s'":=,]|file://)((?:[A-Za-z]:[/\\]|/)[^\s'"=,:]+)''',
);

typedef _WorktreeAlias = ({String prefix, String ownerId});

List<_WorktreeAlias> _buildWorktreeAliases(
  List<String> knownRoots,
  Map<String, String> pathCache,
) {
  final seen = <String>{};
  final aliases = <_WorktreeAlias>[];
  void add(String prefix, String ownerId) {
    final normalized = _normalizeRoot(prefix);
    if (normalized.isNotEmpty && seen.add('$normalized\u0000$ownerId')) {
      aliases.add((prefix: normalized, ownerId: ownerId));
    }
  }

  for (final root in knownRoots) {
    final trimmed = root.trim();
    if (trimmed.isEmpty) continue;
    final ownerId = _canonicalRootId(trimmed, pathCache);
    add(trimmed, ownerId);
    add(ownerId, ownerId);
  }
  aliases.sort((a, b) => b.prefix.length.compareTo(a.prefix.length));
  return aliases;
}

/// Returns normalized command text plus symlink-resolved variants of any
/// absolute path occurring in [command], preserving original case during lookup.
List<String> _commandSearchTexts(
  String command,
  Map<String, String> pathCache,
) {
  final texts = <String>[_normalize(command)];
  final seen = <String>{texts.first};
  void addPath(String raw) {
    final path = raw.startsWith('file://') ? raw.substring(7) : raw;
    final resolved = _normalizeRoot(_resolvePathPrefix(path, pathCache));
    if (resolved != _normalizeRoot(path) && seen.add(resolved)) {
      texts.add(resolved);
    }
  }

  for (final pattern in [_quotedPathPattern, _absolutePathPattern]) {
    for (final match in pattern.allMatches(command)) {
      addPath(match.group(1)!);
    }
  }
  return texts;
}

/// Returns distinct owning worktree IDs referenced in [searchTexts], claiming
/// each path span for its longest (most specific) matching root.
Set<String> _matchedWorktreeOwners(
  List<String> searchTexts,
  List<_WorktreeAlias> aliases,
) {
  final owners = <String>{};
  for (final haystack in searchTexts) {
    final claimed = <({int start, int end})>[];
    for (final alias in aliases) {
      var index = haystack.indexOf(alias.prefix);
      while (index >= 0) {
        final end = index + alias.prefix.length;
        final insideClaimed = claimed.any(
          (span) => index >= span.start && index < span.end,
        );
        if (!insideClaimed &&
            _hasLeadingBoundary(haystack, index) &&
            _hasTrailingBoundary(haystack, end)) {
          claimed.add((start: index, end: end));
          owners.add(alias.ownerId);
        }
        index = haystack.indexOf(alias.prefix, end);
      }
    }
  }
  return owners;
}

String? _mostSpecificWorktreeOwner(
  String cwd,
  List<_WorktreeAlias> aliases,
  Map<String, String> pathCache,
) {
  final roots = {_normalizeRoot(cwd), _canonicalRootId(cwd, pathCache)};
  for (final alias in aliases) {
    if (roots.any((root) => _isPathWithin(root, alias.prefix))) {
      return alias.ownerId;
    }
  }
  return null;
}

bool _isPathWithin(String path, String root) =>
    path == root ||
    (path.length > root.length &&
        path.startsWith(root) &&
        (root.endsWith('/') || path[root.length] == '/'));

bool _hasLeadingBoundary(String haystack, int start) =>
    start == 0 ||
    _leadingBoundaryChars.contains(haystack[start - 1]) ||
    (start >= 7 && haystack.substring(start - 7, start) == 'file://');

bool _hasTrailingBoundary(String haystack, int end) =>
    end >= haystack.length || _trailingBoundaryChars.contains(haystack[end]);

String _resolvePathPrefix(String path, Map<String, String> cache) {
  if (!Platform.isWindows && !path.startsWith('/')) return path;
  final cached = cache[path];
  if (cached != null) return cached;
  var current = path;
  final tail = <String>[];
  while (true) {
    final trimmed = _stripTrailingSeparators(current);
    if (trimmed.length <= 1 || _isWindowsDriveRoot(trimmed)) return path;
    final type = FileSystemEntity.typeSync(trimmed, followLinks: false);
    if (type != FileSystemEntityType.notFound) {
      try {
        final resolved = (type == FileSystemEntityType.directory
                ? Directory(trimmed)
                : File(trimmed))
            .resolveSymbolicLinksSync();
        final full = tail.isEmpty
            ? resolved
            : '$resolved/${tail.reversed.join('/')}';
        return cache[path] = full;
      } on FileSystemException {
        // Unreadable or dangling target: keep walking upward.
      }
    }
    final sep = trimmed.lastIndexOf(RegExp(r'[/\\]'));
    if (sep < 0) return path;
    tail.add(trimmed.substring(sep + 1));
    current = sep == 0 ? '/' : trimmed.substring(0, sep);
    if (current == trimmed) return path;
  }
}

bool _isWindowsDriveRoot(String value) =>
    RegExp(r'^[A-Za-z]:[/\\]?$').hasMatch(value);

String _stripTrailingSeparators(String value) {
  var end = value.length;
  while (end > 1 &&
      (value[end - 1] == '/' || value[end - 1] == '\\') &&
      !(end == 3 && value[1] == ':')) {
    end--;
  }
  return value.substring(0, end);
}

/// True when the command line actually invokes a build or test workload.
///
/// A quoted occurrence (for example `rg "flutter test" <path>`) is a search
/// argument, not an invocation, and must not block a restart.
bool _invokesBuildOrTest(String lowerCommand) {
  for (final fragment in foreignWorktreeActivityFragments) {
    var index = lowerCommand.indexOf(fragment);
    while (index >= 0) {
      final preceding = index == 0 ? ' ' : lowerCommand[index - 1];
      if (preceding != '"' && preceding != '\'') return true;
      index = lowerCommand.indexOf(fragment, index + fragment.length);
    }
  }
  return false;
}

/// Clear, actionable message used instead of waiting for a foreign build.
String foreignWorktreeActivityMessage({
  required String worktreeId,
  required List<ForeignWorktreeActivity> activities,
}) {
  final buffer = StringBuffer()
    ..writeln(
      'Refusing to restart $worktreeId: another build or test is running in '
      'this worktree.',
    );
  for (final activity in activities) {
    buffer.writeln('  - ${activity.summary}');
  }
  buffer.write('Wait for it to finish, or pass --force to restart anyway.');
  return buffer.toString();
}

String _normalize(String value) => value.replaceAll('\\', '/').toLowerCase();

String _normalizeRoot(String value) =>
    _stripTrailingSeparators(_normalize(value.trim()));

String _canonicalRootId(String value, Map<String, String> pathCache) =>
    _normalizeRoot(
      _resolvePathPrefix(canonicalComparablePath(value), pathCache),
    );

Future<List<String>?> _defaultWorktreeRootLister(String workspaceRoot) async {
  try {
    final result = await Process.run(
      'git',
      ['worktree', 'list', '--porcelain'],
      workingDirectory: workspaceRoot,
    );
    if (result.exitCode != 0) return null;
    final roots = <String>[];
    for (final line in LineSplitter.split(result.stdout.toString())) {
      if (!line.startsWith('worktree ')) continue;
      final path = line.substring('worktree '.length).trim();
      if (path.isNotEmpty) roots.add(path);
    }
    return roots.isEmpty ? null : roots;
  } on ProcessException {
    return null;
  }
}

Future<String?> _defaultProcessCwd(int processId) async {
  if (Platform.isLinux) {
    try {
      return await Link('/proc/$processId/cwd').target();
    } on FileSystemException {
      return null;
    }
  }
  if (Platform.isWindows) return null;
  final lsof = Platform.isMacOS && File('/usr/sbin/lsof').existsSync()
      ? '/usr/sbin/lsof'
      : 'lsof';
  try {
    final result = await Process.run(lsof, [
      '-a',
      '-p',
      '$processId',
      '-d',
      'cwd',
      '-Fn',
    ]);
    if (result.exitCode != 0) return null;
    for (final line in LineSplitter.split(result.stdout.toString())) {
      if (line.startsWith('n') && line.length > 1) return line.substring(1);
    }
    return null;
  } on ProcessException {
    return null;
  }
}

Future<List<String>> _defaultProcessLister() async {
  if (Platform.isWindows) {
    const command = r'''
Get-CimInstance Win32_Process |
  ForEach-Object {
    @{ pid = [int]$_.ProcessId; command = $_.CommandLine } |
      ConvertTo-Json -Compress
  }
''';
    final result = await Process.run('powershell', [
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      command,
    ]);
    if (result.exitCode != 0) return const [];
    final entries = <String>[];
    for (final line in LineSplitter.split(result.stdout.toString())) {
      try {
        final value = jsonDecode(line);
        if (value is! Map) continue;
        final processId = value['pid'];
        final commandLine = value['command']?.toString() ?? '';
        if (processId is! int) continue;
        entries.add('$processId\u0000$commandLine');
      } on FormatException {
        // A malformed process record is incomplete discovery and is ignored.
      }
    }
    return entries;
  }
  final result = await Process.run('ps', ['-ww', '-axo', 'pid=,command=']);
  if (result.exitCode != 0) return const [];
  final lines = <String>[];
  for (final line in LineSplitter.split(result.stdout.toString())) {
    final match = RegExp(r'^\s*(\d+)\s+(.*)$').firstMatch(line);
    if (match == null) continue;
    lines.add('${match.group(1)}\u0000${match.group(2)}');
  }
  return lines;
}
