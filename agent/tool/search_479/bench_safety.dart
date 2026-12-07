import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// Raised when the bench refuses to touch a path.
///
/// The message names the rule that failed, never the path: a refusal is
/// printable, a filesystem location is not.
class BenchSafetyException implements Exception {
  final String rule;

  const BenchSafetyException(this.rule);

  @override
  String toString() => 'refused: $rule';
}

/// Path, digest, and output rules for the conversation-search benchmark.
///
/// Everything here exists because the tool runs against a real Sanad database
/// copy on the operator's machine. It never opens the live database, never
/// resolves a Sanad Home, never accepts a path relative to the repository, and
/// never writes a path, a query term, a title, or a row into its output.
class BenchSafety {
  const BenchSafety._();

  /// The only sibling suffixes that prove a database file is live.
  static const List<String> liveSidecarSuffixes = ['-wal', '-shm', '-journal'];

  /// Validates a database copy the operator supplied.
  ///
  /// [path] must be absolute, must not be a symlink (or contain one in any
  /// component), must not live under any Git worktree of this repository, must
  /// not live under a Sanad Home, and must not carry a live journal sidecar.
  ///
  /// [homeRoots] exists so a test can prove the Home rule without touching a
  /// real Home; production callers omit it and get the fail-closed list from
  /// [sanadHomeRoots].
  static void requireExternalDatabaseCopy(
    String path, {
    required String repositoryRoot,
    required List<String> worktreeRoots,
    List<String>? homeRoots,
  }) {
    if (!p.isAbsolute(path)) {
      throw const BenchSafetyException('path must be absolute');
    }
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      throw const BenchSafetyException('path does not exist');
    }
    if (type == FileSystemEntityType.link) {
      throw const BenchSafetyException('path is a symlink');
    }
    if (type != FileSystemEntityType.file) {
      throw const BenchSafetyException('path is not a file');
    }
    requireNoSymlinkComponent(path);
    final resolved = p.canonicalize(path);
    final roots = <String>{
      p.canonicalize(repositoryRoot),
      for (final root in worktreeRoots) p.canonicalize(root),
      for (final home in homeRoots ?? sanadHomeRoots()) p.canonicalize(home),
    };
    for (final root in roots) {
      if (root.isEmpty) continue;
      if (resolved == root || p.isWithin(root, resolved)) {
        throw const BenchSafetyException(
          'path resolves inside the repository or a Sanad Home',
        );
      }
    }
    requireNoLiveSidecars(path);
  }

  /// Refuses a database file that still has a live journal sibling.
  ///
  /// A `-wal`, `-shm`, or `-journal` next to the file means a writer may exist
  /// or that committed data is not in the main file yet, so the copy would not
  /// be the state the operator thinks it is.
  static void requireNoLiveSidecars(String path) {
    for (final suffix in liveSidecarSuffixes) {
      if (File('$path$suffix').existsSync()) {
        throw const BenchSafetyException(
          'path carries a live database sidecar',
        );
      }
    }
  }

  /// Refuses a path that reaches its file through a symlinked directory.
  ///
  /// The file itself is already checked, but a link in an intermediate
  /// component can be repointed between validation and the copy, which would
  /// make the tool read something it never validated. Platform aliases are not
  /// exceptions to the rule: on macOS `/tmp` and `/var` are symlinks, so an
  /// operator copy belongs in a real directory such as one under `$HOME`.
  static void requireNoSymlinkComponent(String path) {
    final segments = p.split(p.dirname(path));
    var prefix = segments.first;
    for (final segment in segments.skip(1)) {
      prefix = p.join(prefix, segment);
      if (FileSystemEntity.typeSync(prefix, followLinks: false) ==
          FileSystemEntityType.link) {
        throw const BenchSafetyException(
          'path contains a symlinked directory component',
        );
      }
    }
  }

  /// Sanad Home roots this process must never read.
  ///
  /// The default Home is derived from the current user's home directory; an
  /// explicit `SANAD_HOME`/`SANAD_STATE_HOME` in the environment is included
  /// because the operator may have exported one. Fails closed: without a known
  /// user home the list would be empty, and the "never inside a Sanad Home"
  /// rule would silently disappear.
  static List<String> sanadHomeRoots({Map<String, String>? environment}) {
    final env = environment ?? Platform.environment;
    final home = env['HOME']?.trim();
    if (home == null || home.isEmpty) {
      throw const BenchSafetyException(
        'the user home directory is unknown; cannot locate a Sanad Home',
      );
    }
    final roots = <String>[p.join(home, '.sanad')];
    for (final key in const ['SANAD_HOME', 'SANAD_STATE_HOME']) {
      final value = env[key]?.trim();
      if (value != null && value.isNotEmpty) {
        roots.add(value);
      }
    }
    return roots;
  }

  /// Git worktree roots of the repository that owns this tool.
  ///
  /// Fails closed when Git is missing, fails, or reports no worktree: a partial
  /// rule set would let an operator copy inside another worktree through.
  static List<String> worktreeRoots(
    String repositoryRoot, {
    ProcessResult Function(String executable, List<String> arguments)? runGit,
  }) {
    final ProcessResult result;
    try {
      result = (runGit ?? _runSync)('git', [
        '-C',
        repositoryRoot,
        'worktree',
        'list',
        '--porcelain',
      ]);
    } on ProcessException {
      throw const BenchSafetyException(
        'git is unavailable; cannot enumerate the repository worktrees',
      );
    }
    if (result.exitCode != 0) {
      throw const BenchSafetyException(
        'git could not enumerate the repository worktrees',
      );
    }
    final roots = [
      for (final line in const LineSplitter().convert(
        result.stdout.toString(),
      ))
        if (line.startsWith('worktree ')) line.substring('worktree '.length),
    ];
    if (roots.isEmpty) {
      throw const BenchSafetyException(
        'git reported no worktree for this repository',
      );
    }
    return roots;
  }

  static ProcessResult _runSync(String executable, List<String> arguments) =>
      Process.runSync(executable, arguments, runInShell: false);

  /// Creates (or validates) an operator-owned output directory.
  ///
  /// The same rules apply to every command, not only to `prepare`: a run, an arm,
  /// a profile, a prewarm, or a verdict must never be written into the repository,
  /// one of its other worktrees, a Sanad Home, or the user's home directory
  /// itself. [requireExists] separates "make me the out-dir" from "this must
  /// already be the out-dir an earlier step used".
  static Directory requireOutputDirectory(
    String path, {
    required String repositoryRoot,
    bool requireExists = false,
    List<String>? homeRoots,
    List<String>? worktreeRoots,
  }) {
    if (!p.isAbsolute(path)) {
      throw const BenchSafetyException('output directory must be absolute');
    }
    requireNoSymlinkComponent(p.join(path, 'placeholder'));
    final resolved = p.canonicalize(path);
    final forbidden = <String>[
      p.canonicalize(repositoryRoot),
      for (final root in worktreeRoots ?? _safeWorktreeRoots(repositoryRoot))
        p.canonicalize(root),
    ];
    for (final root in forbidden) {
      if (root.isEmpty) continue;
      if (p.isWithin(root, resolved) || p.equals(root, resolved)) {
        throw const BenchSafetyException(
          'output directory must be outside the repository and its worktrees',
        );
      }
    }
    final environment = Platform.environment;
    final userHome = environment['HOME']?.trim();
    if (userHome != null &&
        userHome.isNotEmpty &&
        p.equals(p.canonicalize(userHome), resolved)) {
      throw const BenchSafetyException(
        'output directory must not be the user home directory',
      );
    }
    for (final home in homeRoots ?? sanadHomeRoots()) {
      if (home.isEmpty) continue;
      if (p.isWithin(p.canonicalize(home), resolved) ||
          p.equals(p.canonicalize(home), resolved)) {
        throw const BenchSafetyException(
          'output directory must not live inside a Sanad Home',
        );
      }
    }
    final directory = Directory(path);
    if (!directory.existsSync()) {
      if (requireExists) {
        throw const BenchSafetyException('output directory does not exist');
      }
      directory.createSync(recursive: true);
    }
    return directory;
  }

  /// Worktree roots, or an empty list when Git cannot report them.
  ///
  /// The output-directory rule is a write boundary, and failing closed on a Git
  /// problem would block every intended use of this tool on a machine whose Git
  /// is unhappy. The database-copy rule keeps the strict version, because that
  /// one decides whether a live Home may be read.
  static List<String> _safeWorktreeRoots(String repositoryRoot) {
    try {
      return worktreeRoots(repositoryRoot);
    } on BenchSafetyException {
      return const <String>[];
    }
  }

  /// SHA-256 of a file, streamed in bounded chunks so a large snapshot never
  /// has to fit in memory.
  static String fileDigest(String path) {
    final sink = _DigestSink();
    final input = sha256.startChunkedConversion(sink);
    final handle = File(path).openSync();
    try {
      final buffer = Uint8List(1024 * 1024);
      while (true) {
        final read = handle.readIntoSync(buffer);
        if (read <= 0) break;
        input.add(
          read == buffer.length
              ? buffer
              : Uint8List.sublistView(buffer, 0, read),
        );
      }
    } finally {
      handle.closeSync();
      input.close();
    }
    final digest = sink.value;
    if (digest == null) {
      throw const BenchSafetyException('digest failed');
    }
    return digest.toString();
  }

  /// True when [path] names a file this tool is allowed to read.
  static bool isReadableFile(String path) =>
      FileSystemEntity.typeSync(path, followLinks: false) ==
      FileSystemEntityType.file;

  /// Writes a JSON document atomically inside the output directory.
  ///
  /// An existing results file is never replaced without [overwrite]: evidence is
  /// not silently rewritten by a later command that happened to reuse the same
  /// out-dir.
  static void writeJson(
    String path,
    Map<String, Object?> document, {
    bool overwrite = false,
  }) {
    final file = File(path);
    if (!overwrite && file.existsSync()) {
      throw const BenchSafetyException(
        'results file already exists in the output directory',
      );
    }
    final temporary = File('$path.tmp');
    const encoder = JsonEncoder.withIndent('  ');
    temporary.writeAsStringSync('${encoder.convert(document)}\n', flush: true);
    temporary.renameSync(file.path);
  }

  /// SHA-256 over an ordered tuple stream.
  ///
  /// Order is the point: a digest that sorts first cannot see a reordered page,
  /// a swapped snippet, or a moved page boundary. Duplicates are kept for the
  /// same reason.
  static String digestTupleStream(Iterable<String> tuples) =>
      sha256.convert(utf8.encode(tuples.join('\n'))).toString();

  /// Reads a JSON document produced by this tool.
  static Map<String, Object?> readJson(String path) {
    final decoded = jsonDecode(File(path).readAsStringSync());
    if (decoded is! Map) {
      throw const BenchSafetyException('metrics file is not a JSON object');
    }
    return decoded.cast<String, Object?>();
  }

  /// Reads a path handed over on stdin so it never enters shell history.
  static String readPathFromStdin() {
    final line = stdin.readLineSync();
    if (line == null || line.trim().isEmpty) {
      throw const BenchSafetyException('no path on stdin');
    }
    return line.trim();
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}
