// Rehearses every agent-state database upgrade on a private read-only copy.
//
//   cd agent && fvm dart run tool/database_upgrade_rehearsal.dart \
//     <database-path> [--target <copy-path>] [--keep]
//
// The source database is copied in one step with SQLite `VACUUM INTO` from a
// read-only connection (never written), the copy is opened twice through the
// real `AgentStateDatabase.externalFile` migration harness, and the report
// prints whether each open was opened or refused, both durations, and every
// table's before/after row counts with differences marked. Row content is
// never printed.
//
// Exit codes: 0 both opens succeeded and no rows were lost; 1 an open was
// refused or rows were lost; 2 usage or input refusal (missing path, missing
// source, existing target, copy or count failure).
//
// Procedure and constraints: docs/technical/agent_database_schema.md
// "Upgrade rehearsal".

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sqlite3/sqlite3.dart';

const String _usage =
    'usage: fvm dart run tool/database_upgrade_rehearsal.dart '
    '<database-path> [--target <copy-path>] [--keep]';

/// Prefix of the private copy folder created under `TMPDIR`.
const String _privateFolderPrefix = 'sanad-db-upgrade-rehearsal-';

/// Name of the copied database inside the private folder.
const String _copyFileName = 'state.db';

/// Bound on every printed failure cause so an exception never floods a report.
const int _maxCauseLength = 240;

/// SQLite primary result code for `SQLITE_CANTOPEN`.
const int _sqliteCantOpen = 14;

const int _exitSuccess = 0;
const int _exitRefusedOrRowLoss = 1;
const int _exitUsageOrInput = 2;

void main(List<String> arguments) {
  exitCode = runDatabaseUpgradeRehearsal(arguments);
}

/// Runs the rehearsal for [arguments] and returns the process exit code.
///
/// [out] and [err] default to [stdout] and [stderr]; tests may inject sinks.
int runDatabaseUpgradeRehearsal(
  List<String> arguments, {
  IOSink? out,
  IOSink? err,
}) {
  final output = out ?? stdout;
  final errors = err ?? stderr;

  final _Arguments args;
  try {
    args = _Arguments.parse(arguments);
  } on _UsageException catch (error) {
    errors
      ..writeln(_usage)
      ..writeln('error: ${error.message}');
    return _exitUsageOrInput;
  }
  if (args.help) {
    output.writeln(_usage);
    return _exitSuccess;
  }

  // Must run before any raw sqlite3.open: on Linux it selects the system
  // libsqlite3.so.0 runtime the sqlite3 package otherwise cannot find.
  AgentStateDatabase.ensureSqliteOverride();

  final sourcePath = p.normalize(p.absolute(args.databasePath!));
  final sourceType = FileSystemEntity.typeSync(sourcePath);
  if (sourceType == FileSystemEntityType.notFound) {
    errors.writeln('error: source database does not exist: $sourcePath');
    return _exitUsageOrInput;
  }
  if (sourceType != FileSystemEntityType.file) {
    errors.writeln('error: source database is not a regular file: $sourcePath');
    return _exitUsageOrInput;
  }

  final _CopyTarget target;
  try {
    target = _prepareCopyTarget(args);
  } on _UsageException catch (error) {
    errors.writeln('error: ${error.message}');
    return _exitUsageOrInput;
  }

  var reported = false;
  try {
    try {
      _copyDatabaseReadOnly(sourcePath, target.path);
      _restrictCopyToOwner(target.path);
    } catch (error) {
      errors.writeln(
        'error: could not copy database: ${describeUpgradeError(error)}',
      );
      return _exitUsageOrInput;
    }

    // Before counts come from the freshly copied, not-yet-migrated database:
    // the same snapshot the upgrade starts from, immune to writes on a live
    // source.
    final Map<String, int> before;
    try {
      before = _readTableCounts(target.path);
    } catch (error) {
      errors.writeln(
        'error: could not read table counts from the rehearsal copy: '
        '${describeUpgradeError(error)}',
      );
      return _exitUsageOrInput;
    }

    final opens = <_OpenResult>[];
    try {
      for (var index = 0; index < 2; index++) {
        opens.add(_openThroughMigrationHarness(target.path));
        // The opens switch the copy to WAL and create its sidecars.
        _restrictCopyToOwner(target.path);
      }
    } catch (error) {
      errors.writeln(
        'error: could not protect the rehearsal copy: '
        '${describeUpgradeError(error)}',
      );
      return _exitUsageOrInput;
    }

    Map<String, int> after = const <String, int>{};
    String? afterFailure;
    try {
      after = _readTableCounts(target.path);
    } catch (error) {
      afterFailure = describeUpgradeError(error);
    }

    final refused = opens.any((open) => !open.opened);
    final lostTables = afterFailure == null
        ? rowsLostTables(before, after)
        : const <String>[];
    var resultCode = refused || lostTables.isNotEmpty || afterFailure != null
        ? _exitRefusedOrRowLoss
        : _exitSuccess;

    output
      ..writeln('database upgrade rehearsal')
      ..writeln('source: $sourcePath')
      ..writeln('copy: ${target.path}');
    for (var index = 0; index < opens.length; index++) {
      output.writeln('open ${index + 1}: ${opens[index].describe()}');
    }
    output.writeln('result: ${refused ? 'refused' : 'opened'}');
    if (afterFailure != null) {
      output
        ..writeln('table row counts: unavailable: $afterFailure')
        ..writeln('rows lost: unknown');
    } else {
      output.writeln('table row counts (before -> after):');
      for (final line in renderTableDiffs(before, after)) {
        output.writeln('  $line');
      }
      output.writeln(
        'rows lost: ${lostTables.isEmpty ? 'none' : lostTables.join(', ')}',
      );
    }

    if (args.keep) {
      output.writeln('cleanup: kept');
    } else {
      try {
        target.delete();
      } catch (error) {
        errors.writeln(
          'error: could not delete the rehearsal copy: '
          '${describeUpgradeError(error)}',
        );
        output.writeln('cleanup: failed');
        return _exitUsageOrInput;
      }
      output.writeln('cleanup: deleted');
    }
    reported = true;
    return resultCode;
  } finally {
    // A failure before the normal cleanup path must never leave the copy
    // behind; --keep only keeps a completed rehearsal's copy.
    if (!reported || !args.keep) {
      _deleteQuietly(target);
    }
  }
}

/// Parsed command-line arguments.
final class _Arguments {
  const _Arguments({
    required this.databasePath,
    required this.targetPath,
    required this.keep,
    required this.help,
  });

  final String? databasePath;
  final String? targetPath;
  final bool keep;
  final bool help;

  static _Arguments parse(List<String> arguments) {
    String? databasePath;
    String? targetPath;
    var keep = false;
    var help = false;
    var index = 0;
    while (index < arguments.length) {
      final argument = arguments[index];
      if (argument == '--keep') {
        keep = true;
      } else if (argument == '--help' || argument == '-h') {
        help = true;
      } else if (argument == '--target') {
        if (index + 1 >= arguments.length) {
          throw const _UsageException('--target requires a path');
        }
        index++;
        targetPath = arguments[index];
        if (targetPath.isEmpty) {
          throw const _UsageException('--target requires a path');
        }
      } else if (argument.startsWith('--target=')) {
        targetPath = argument.substring('--target='.length);
        if (targetPath.isEmpty) {
          throw const _UsageException('--target requires a path');
        }
      } else if (argument.startsWith('-')) {
        throw _UsageException('unknown option: $argument');
      } else if (databasePath == null) {
        databasePath = argument;
      } else {
        throw _UsageException('unexpected argument: $argument');
      }
      index++;
    }
    if (!help && (databasePath == null || databasePath.isEmpty)) {
      throw const _UsageException('missing database path');
    }
    return _Arguments(
      databasePath: databasePath,
      targetPath: targetPath,
      keep: keep,
      help: help,
    );
  }
}

/// A user-facing refusal that maps to [_exitUsageOrInput].
final class _UsageException implements Exception {
  const _UsageException(this.message);

  final String message;
}

/// One rehearsal copy and the private folder that may own it.
final class _CopyTarget {
  const _CopyTarget(this.path, {this.privateFolderPath});

  final String path;
  final String? privateFolderPath;

  void delete() {
    final folderPath = privateFolderPath;
    if (folderPath != null) {
      final folder = Directory(folderPath);
      if (folder.existsSync()) folder.deleteSync(recursive: true);
      return;
    }
    _deleteIfExists(path);
    for (final suffix in const <String>['-wal', '-shm', '-journal']) {
      _deleteIfExists('$path$suffix');
    }
  }
}

/// Resolves the exact copy path before any copy work starts.
///
/// The default is a fresh owner-only folder under `TMPDIR`. An explicit
/// `--target` must be a new file: an existing target is refused, never
/// overwritten.
_CopyTarget _prepareCopyTarget(_Arguments args) {
  final explicitTarget = args.targetPath;
  if (explicitTarget != null) {
    final copyPath = p.normalize(p.absolute(explicitTarget));
    final parent = Directory(p.dirname(copyPath));
    if (!parent.existsSync()) {
      throw _UsageException('target directory does not exist: ${parent.path}');
    }
    if (_pathExists(copyPath)) {
      throw _UsageException('refusing to overwrite existing target: $copyPath');
    }
    return _CopyTarget(copyPath);
  }

  final Directory folder;
  try {
    folder = Directory.systemTemp.createTempSync(_privateFolderPrefix);
  } on FileSystemException catch (error) {
    throw _UsageException(
      'could not create a private copy folder under TMPDIR: '
      '${describeUpgradeError(error)}',
    );
  }
  try {
    _restrictToOwner(folder.path, '700');
  } catch (error) {
    _deleteDirectoryQuietly(folder.path);
    throw _UsageException(
      'could not restrict the private copy folder to mode 700: '
      '${describeUpgradeError(error)}',
    );
  }
  final copyPath = p.join(folder.path, _copyFileName);
  if (_pathExists(copyPath)) {
    _deleteDirectoryQuietly(folder.path);
    throw _UsageException('refusing to overwrite existing target: $copyPath');
  }
  return _CopyTarget(copyPath, privateFolderPath: folder.path);
}

/// Copies [sourcePath] to [copyPath] in one step with SQLite `VACUUM INTO`
/// from a read-only connection.
///
/// The source connection is opened `OpenMode.readOnly`. `PRAGMA query_only`
/// is deliberately not set: SQLite refuses `VACUUM INTO` on a `query_only`
/// connection with `SQLITE_READONLY` (code 8), while read-only mode alone
/// already forbids every write.
///
/// A read-only open of a WAL-mode database still needs its `-shm`. When none
/// exists (a cleanly closed `state.db`), the usual SQLite build creates `-wal`
/// and `-shm` beside the source and leaves them there, while the macOS system
/// build refuses with `SQLITE_CANTOPEN`. Such a source is therefore read
/// through an immutable read-only URI, which touches nothing beside it. That
/// is exact only when no non-empty `-wal` or hot `-journal` is present, so
/// uncheckpointed writes are never dropped. A source with a `-shm`, such as a
/// live one, keeps the normal open.
void _copyDatabaseReadOnly(String sourcePath, String copyPath) {
  if (_pathExists(copyPath)) {
    throw StateError('refusing to overwrite existing target: $copyPath');
  }
  if (!_pathExists('$sourcePath-shm') &&
      !_hasUncheckpointedSidecar(sourcePath)) {
    _vacuumInto(sourcePath, copyPath, immutable: true);
    return;
  }
  try {
    _vacuumInto(sourcePath, copyPath, immutable: false);
  } on SqliteException catch (error) {
    if (error.resultCode != _sqliteCantOpen ||
        _hasUncheckpointedSidecar(sourcePath)) {
      rethrow;
    }
    _deleteIfExists(copyPath);
    _vacuumInto(sourcePath, copyPath, immutable: true);
  }
}

/// Runs `VACUUM INTO` from a read-only source connection, optionally through
/// the immutable URI that bypasses a missing WAL `-shm`.
void _vacuumInto(
  String sourcePath,
  String copyPath, {
  required bool immutable,
}) {
  final source = immutable
      ? sqlite3.open(
          Uri.file(sourcePath)
              .replace(
                queryParameters: const <String, String>{'immutable': '1'},
              )
              .toString(),
          mode: OpenMode.readOnly,
          uri: true,
        )
      : sqlite3.open(sourcePath, mode: OpenMode.readOnly);
  try {
    source.execute('PRAGMA busy_timeout = 5000');
    source.execute('VACUUM INTO ?', <Object?>[copyPath]);
  } finally {
    source.dispose();
  }
}

/// Whether a WAL or rollback journal that may hold uncheckpointed writes sits
/// beside [sourcePath].
bool _hasUncheckpointedSidecar(String sourcePath) {
  for (final suffix in const <String>['-wal', '-journal']) {
    final sidecar = File('$sourcePath$suffix');
    if (sidecar.existsSync() && sidecar.lengthSync() > 0) return true;
  }
  return false;
}

/// Result of one `AgentStateDatabase.externalFile` open of the rehearsal copy.
final class _OpenResult {
  const _OpenResult._({
    required this.opened,
    required this.duration,
    required this.cause,
  });

  final bool opened;
  final Duration duration;
  final String? cause;

  String describe() {
    final elapsed = '${duration.inMilliseconds} ms';
    if (opened) return 'opened ($elapsed)';
    return 'refused: $cause ($elapsed)';
  }
}

/// Opens [copyPath] through the real migration harness and times the call.
///
/// A refusal is caught and reduced to a short cause; it never stops the second
/// open, because a first open that failed midway leaves a database whose
/// second open is exactly what the rehearsal must observe.
_OpenResult _openThroughMigrationHarness(String copyPath) {
  final stopwatch = Stopwatch()..start();
  try {
    final database = AgentStateDatabase.externalFile(copyPath);
    database.dispose();
    stopwatch.stop();
    return _OpenResult._(
      opened: true,
      duration: stopwatch.elapsed,
      cause: null,
    );
  } catch (error) {
    stopwatch.stop();
    return _OpenResult._(
      opened: false,
      duration: stopwatch.elapsed,
      cause: describeUpgradeError(error),
    );
  }
}

/// Describes [error] as one short line that never contains row content.
///
/// A [SqliteException] is reduced to its code and message: the statement text
/// and bound parameters SQLite attaches are never printed, because a failed
/// statement can carry row values.
String describeUpgradeError(Object error) {
  final String raw;
  if (error is SqliteException) {
    raw = 'SqliteException(${error.extendedResultCode}): ${error.message}';
  } else if (error is StateError) {
    raw = 'StateError: ${error.message}';
  } else if (error is FormatException) {
    raw = 'FormatException: ${error.message}';
  } else if (error is FileSystemException) {
    raw = 'FileSystemException: ${error.message}';
  } else {
    raw = error.runtimeType.toString();
  }
  final collapsed = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (collapsed.length <= _maxCauseLength) return collapsed;
  return '${collapsed.substring(0, _maxCauseLength - 3)}...';
}

/// Reads every user table's row count from [databasePath] read-only.
Map<String, int> _readTableCounts(String databasePath) {
  final database = sqlite3.open(databasePath, mode: OpenMode.readOnly);
  try {
    database.execute('PRAGMA busy_timeout = 5000');
    final tables = database
        .select(
          "SELECT name FROM sqlite_master WHERE type = 'table' "
          "AND name NOT LIKE 'sqlite_%' ORDER BY name ASC",
        )
        .map((row) => row['name'] as String)
        .toList(growable: false);
    final counts = <String, int>{};
    for (final table in tables) {
      final quoted = '"${table.replaceAll('"', '""')}"';
      final row = database.select('SELECT COUNT(*) AS n FROM $quoted').single;
      counts[table] = row['n'] as int;
    }
    return counts;
  } finally {
    database.dispose();
  }
}

/// Tables whose after count is lower than their before count, or that vanished
/// with rows.
List<String> rowsLostTables(Map<String, int> before, Map<String, int> after) {
  final tables = <String>{...before.keys, ...after.keys}.toList()..sort();
  final lost = <String>[];
  for (final table in tables) {
    final beforeCount = before[table] ?? 0;
    final afterCount = after[table] ?? 0;
    if (afterCount < beforeCount) lost.add(table);
  }
  return lost;
}

/// One line per table in the union of [before] and [after], with every change
/// marked.
List<String> renderTableDiffs(Map<String, int> before, Map<String, int> after) {
  final tables = <String>{...before.keys, ...after.keys}.toList()..sort();
  final lines = <String>[];
  for (final table in tables) {
    final beforeCount = before[table];
    final afterCount = after[table];
    if (beforeCount == null) {
      lines.add('$table: (new) -> $afterCount');
      continue;
    }
    if (afterCount == null) {
      if (beforeCount > 0) {
        lines.add(
          '$table: $beforeCount -> (missing) (-$beforeCount) ROWS LOST',
        );
      } else {
        lines.add('$table: $beforeCount -> (missing)');
      }
      continue;
    }
    if (afterCount > beforeCount) {
      lines.add(
        '$table: $beforeCount -> $afterCount (+${afterCount - beforeCount})',
      );
    } else if (afterCount < beforeCount) {
      lines.add(
        '$table: $beforeCount -> $afterCount (-${beforeCount - afterCount}) '
        'ROWS LOST',
      );
    } else {
      lines.add('$table: $beforeCount -> $afterCount');
    }
  }
  return lines;
}

/// Whether anything (including a dangling symlink) exists at [path].
bool _pathExists(String path) =>
    FileSystemEntity.typeSync(path, followLinks: false) !=
    FileSystemEntityType.notFound;

/// Restricts [path] to owner-only access at [mode] on POSIX.
void _restrictToOwner(String path, String mode) {
  if (Platform.isWindows) return;
  final result = Process.runSync('chmod', <String>[mode, path]);
  if (result.exitCode != 0) {
    throw FileSystemException(
      'chmod $mode failed (exit ${result.exitCode}): '
      '${result.stderr.toString().trim()}',
      path,
    );
  }
}

/// Restricts the copy and its SQLite sidecars to owner-only (mode 0600) on
/// POSIX, so even an explicit `--target` copy stays private.
void _restrictCopyToOwner(String copyPath) {
  if (Platform.isWindows) return;
  for (final path in <String>[
    copyPath,
    '$copyPath-wal',
    '$copyPath-shm',
    '$copyPath-journal',
  ]) {
    if (FileSystemEntity.typeSync(path) == FileSystemEntityType.file) {
      _restrictToOwner(path, '600');
    }
  }
}

void _deleteIfExists(String path) {
  final type = FileSystemEntity.typeSync(path, followLinks: false);
  if (type == FileSystemEntityType.notFound) return;
  if (type == FileSystemEntityType.directory) {
    Directory(path).deleteSync(recursive: true);
  } else {
    File(path).deleteSync();
  }
}

void _deleteDirectoryQuietly(String? path) {
  if (path == null) return;
  try {
    final directory = Directory(path);
    if (directory.existsSync()) directory.deleteSync(recursive: true);
  } catch (_) {
    // Best-effort cleanup after a refusal.
  }
}

void _deleteQuietly(_CopyTarget target) {
  try {
    target.delete();
  } catch (_) {
    // Best-effort cleanup after a refusal.
  }
}
