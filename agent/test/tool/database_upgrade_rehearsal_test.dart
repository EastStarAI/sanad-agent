// The database-upgrade rehearsal command (task 782).
//
// Defect this guards: a migration can refuse on a real old database, or drop
// rows, after it was merged. The rehearsal copies the old database read-only,
// opens the copy twice through the real AgentStateDatabase.externalFile
// harness, and must report both facts without ever writing the source.

import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../support/compiled_agent_cli.dart';
import '../support/damaged_legacy_state_fixture.dart';

const String _entrypoint = 'tool/database_upgrade_rehearsal.dart';

/// Permission bits for mode `0700` (Dart has no octal literals).
const int _ownerOnlyMode = 0x1C0;

/// Permission bits for mode `0600` on the copy file.
const int _ownerOnlyFileMode = 0x180;

void main() {
  late Directory root;
  late Directory temp;
  late Directory home;
  late Directory tmp;
  late CompiledAgentCli cli;
  var caseCount = 0;

  setUpAll(() async {
    final created = await Directory.systemTemp.createTemp(
      'sanad-rehearsal-cli',
    );
    root = Directory(created.resolveSymbolicLinksSync());
  });

  tearDownAll(() async {
    if (root.existsSync()) await root.delete(recursive: true);
  });

  setUp(() {
    caseCount++;
    temp = Directory(p.join(root.path, 'case-$caseCount'))..createSync();
    tmp = Directory(p.join(temp.path, 'tmp'))..createSync();
    home = Directory(p.join(temp.path, 'home'))..createSync();
    cli = CompiledAgentCli(temp, entrypoint: _entrypoint);
  });

  String writeLegacyFixture(String fixture) {
    final directory = Directory(p.join(temp.path, 'source-$fixture'))
      ..createSync();
    final path = p.join(directory.path, 'state.db');
    final db = sqlite3.open(path);
    try {
      db.execute(File(legacyFixtureSqlPath(fixture)).readAsStringSync());
    } finally {
      db.dispose();
    }
    return path;
  }

  String writeRowLossFixture() {
    final directory = Directory(p.join(temp.path, 'source-row-loss'))
      ..createSync();
    final path = p.join(directory.path, 'state.db');
    final db = sqlite3.open(path);
    try {
      db.execute(
        File(
          legacyFixtureSqlPath('legacy_pre_workspace_uuid'),
        ).readAsStringSync(),
      );
      // The migration drops a legacy workspace row whose path is blank, so
      // the open succeeds while one row disappears from `workspaces`.
      db.execute(
        "DELETE FROM sessions WHERE session_id = 'legacy_session_gamma'",
      );
      db.execute(
        'INSERT INTO workspaces (path, display_name, source, created_at, '
        'updated_at) VALUES (?, ?, ?, ?, ?)',
        <Object?>[
          '   ',
          'Blank legacy workspace',
          'existing',
          '2026-09-01T08:00:00.000Z',
          '2026-09-01T08:00:00.000Z',
        ],
      );
    } finally {
      db.dispose();
    }
    return path;
  }

  String writeWalFixture() {
    final directory = Directory(p.join(temp.path, 'source-wal'))..createSync();
    final path = p.join(directory.path, 'state.db');
    final db = sqlite3.open(path);
    try {
      db.execute(
        File(
          legacyFixtureSqlPath('legacy_pre_workspace_uuid'),
        ).readAsStringSync(),
      );
      // A real Agent state.db is WAL mode; a clean close leaves the WAL header
      // with no -wal/-shm sidecars, which is the normal old-database shape.
      db.execute('PRAGMA journal_mode = WAL');
    } finally {
      db.dispose();
    }
    return path;
  }

  String writeDamagedFixture() {
    final directory = Directory(p.join(temp.path, 'source-damaged'))
      ..createSync();
    final path = p.join(directory.path, 'state.db');
    writeDamagedLegacyStateDatabase(path);
    return path;
  }

  Future<ProcessResult> run(List<String> arguments) {
    return cli.run(
      arguments,
      home: home,
      extraEnvironment: <String, String>{'TMPDIR': tmp.path},
    );
  }

  /// Runs the compiled tool under a permissive umask so a missing owner-only
  /// restriction is visible in the file mode.
  Future<ProcessResult> runWithUmask(List<String> arguments) async {
    final compiled = await cli.kernel();
    return Process.run(
      '/bin/sh',
      <String>[
        '-c',
        'umask 022; exec "\$0" "\$@"',
        Platform.resolvedExecutable,
        compiled.path,
        ...arguments,
      ],
      environment: <String, String>{
        ...Platform.environment,
        'SANAD_HOME': home.path,
        'SANAD_STATE_HOME': home.path,
        'TMPDIR': tmp.path,
      },
    ).timeout(cliArtifactRunBudget);
  }

  test('refuses without a database path and creates nothing', () async {
    final result = await run(const <String>[]);

    expect(result.exitCode, 2);
    expect(result.stderr as String, contains('usage:'));
    expect(result.stderr as String, contains('<database-path>'));
    expect(tmp.listSync(), isEmpty);
  });

  test('opens a clean old database twice on a private copy without writing the '
      'source', () async {
    final source = writeLegacyFixture('legacy_pre_workspace_uuid');
    final sourceDigestBefore = sha256OfFile(source);

    final result = await run(<String>[source]);

    final stdout = result.stdout as String;
    expect(
      result.exitCode,
      0,
      reason: 'stdout:\n$stdout\nstderr:\n${result.stderr}',
    );
    expect(stdout, contains('result: opened'));
    expect(
      stdout,
      matches(RegExp(r'^open 1: opened \(\d+ ms\)$', multiLine: true)),
    );
    expect(
      stdout,
      matches(RegExp(r'^open 2: opened \(\d+ ms\)$', multiLine: true)),
    );
    expect(stdout, contains('workspaces: 2 -> 3 (+1)'));
    expect(stdout, contains('sessions: 3 -> 3'));
    expect(stdout, contains('rows lost: none'));
    expect(stdout, contains('cleanup: deleted'));

    final copyPath = reportedCopyPath(stdout);
    expect(p.isWithin(tmp.path, copyPath), isTrue);
    expect(
      File(copyPath).existsSync(),
      isFalse,
      reason: 'the copy is deleted unless --keep is passed',
    );
    expect(
      Directory(p.dirname(copyPath)).existsSync(),
      isFalse,
      reason: 'the private folder is deleted with the copy',
    );
    expect(sha256OfFile(source), sourceDigestBefore);
  });

  test(
    'keeps the copy with --keep and creates its private folder mode 700 under '
    'TMPDIR',
    () async {
      final source = writeLegacyFixture('legacy_pre_workspace_uuid');

      final result = await run(<String>[source, '--keep']);

      final stdout = result.stdout as String;
      expect(
        result.exitCode,
        0,
        reason: 'stdout:\n$stdout\nstderr:\n${result.stderr}',
      );
      expect(stdout, contains('cleanup: kept'));

      final copyPath = reportedCopyPath(stdout);
      expect(p.isWithin(tmp.path, copyPath), isTrue);
      final folder = Directory(p.dirname(copyPath));
      expect(folder.existsSync(), isTrue);
      expect(
        folder.statSync().mode & 0x1FF,
        _ownerOnlyMode,
        reason: 'the private copy folder must be owner-only',
      );
      expect(File(copyPath).existsSync(), isTrue);
    },
  );

  test(
    'opens a cleanly closed WAL database whose sidecars are already gone',
    () async {
      final source = writeWalFixture();
      final sourceDigestBefore = sha256OfFile(source);
      expect(File('$source-wal').existsSync(), isFalse);
      expect(File('$source-shm').existsSync(), isFalse);

      final result = await run(<String>[source]);

      final stdout = result.stdout as String;
      expect(
        result.exitCode,
        0,
        reason: 'stdout:\n$stdout\nstderr:\n${result.stderr}',
      );
      expect(stdout, contains('result: opened'));
      expect(stdout, contains('workspaces: 2 -> 3 (+1)'));
      expect(stdout, contains('rows lost: none'));
      expect(stdout, contains('cleanup: deleted'));
      expect(sha256OfFile(source), sourceDigestBefore);
      expect(
        File('$source-wal').existsSync(),
        isFalse,
        reason: 'no WAL sidecar is left on the source',
      );
      expect(
        File('$source-shm').existsSync(),
        isFalse,
        reason: 'no shared-memory sidecar is left on the source',
      );
    },
  );

  test('reads the WAL rows of a live database behind a symlink', () async {
    if (Platform.isWindows) return;
    final source = writeWalFixture();
    final live = sqlite3.open(source);
    addTearDown(live.dispose);
    live.execute('PRAGMA wal_autocheckpoint = 0');
    live.execute(
      "DELETE FROM sessions WHERE session_id = 'legacy_session_gamma'",
    );
    expect(File('$source-wal').lengthSync(), greaterThan(0));
    final rows = live.select('SELECT count(*) AS n FROM sessions').first['n'];
    final link = Link(p.join(temp.path, 'linked.db'))..createSync(source);

    final result = await run(<String>[link.path]);

    expect(
      result.stdout as String,
      contains('sessions: $rows -> '),
      reason: '${result.stderr}',
    );
  });

  test('respects the lock of a rollback-mode database', () async {
    final source = writeLegacyFixture('legacy_pre_workspace_uuid');
    final writer = sqlite3.open(source);
    addTearDown(writer.dispose);
    writer.execute('BEGIN EXCLUSIVE');

    final result = await run(<String>[source]);

    expect(result.exitCode, isNot(0), reason: '${result.stdout}');
    expect(result.stdout, isNot(contains('result: opened')));
  });

  test('keeps an explicit --target copy owner-only', () async {
    if (Platform.isWindows) return;
    final source = writeLegacyFixture('legacy_pre_workspace_uuid');
    final target = p.join(temp.path, 'explicit-copy.db');

    final result = await runWithUmask(<String>[
      source,
      '--target',
      target,
      '--keep',
    ]);

    expect(
      result.exitCode,
      0,
      reason: 'stdout:\n${result.stdout}\nstderr:\n${result.stderr}',
    );
    for (final path in <String>[target, '$target-wal', '$target-shm']) {
      final file = File(path);
      if (!file.existsSync()) continue;
      expect(
        file.statSync().mode & 0x1FF,
        _ownerOnlyFileMode,
        reason: '$path must be owner-only',
      );
    }
    expect(File(target).existsSync(), isTrue);
  });

  test('refuses an existing target and leaves it untouched', () async {
    final source = writeLegacyFixture('legacy_pre_workspace_uuid');
    final sourceDigestBefore = sha256OfFile(source);
    final target = p.join(temp.path, 'existing-copy.db');
    File(target).writeAsStringSync('keep these bytes');

    final result = await run(<String>[source, '--target', target]);

    expect(result.exitCode, 2);
    expect(result.stderr as String, contains('existing target'));
    expect(File(target).readAsStringSync(), 'keep these bytes');
    expect(tmp.listSync(), isEmpty);
    expect(sha256OfFile(source), sourceDigestBefore);
  });

  test(
    'refuses a damaged old database with a short cause and no row content',
    () async {
      final source = writeDamagedFixture();
      final sourceDigestBefore = sha256OfFile(source);

      final result = await run(<String>[source]);

      final stdout = result.stdout as String;
      expect(
        result.exitCode,
        1,
        reason: 'stdout:\n$stdout\nstderr:\n${result.stderr}',
      );
      expect(stdout, contains('result: refused'));
      expect(stdout, contains('open 1: refused: SqliteException(787):'));
      expect(
        stdout,
        matches(RegExp(r'^open 1: refused: .+ \(\d+ ms\)$', multiLine: true)),
      );
      expect(
        stdout,
        matches(RegExp(r'^open 2: opened \(\d+ ms\)$', multiLine: true)),
      );
      expect(stdout, contains('ROWS LOST'));
      expect(stdout, contains('rows lost: user_attachments'));
      expect(stdout, contains('cleanup: deleted'));
      expect(
        stdout,
        isNot(contains('Synthetic orphan message')),
        reason: 'the cause never prints row content',
      );
      expect(stdout, isNot(contains(orphanSessionId)));
      expect(stdout, isNot(contains(orphanMessageId)));
      expect(stdout, isNot(contains(orphanAttachmentId)));
      expect(sha256OfFile(source), sourceDigestBefore);
    },
  );

  test(
    'reports row loss and exits non-zero even when both opens succeed',
    () async {
      final source = writeRowLossFixture();
      final sourceDigestBefore = sha256OfFile(source);

      final result = await run(<String>[source]);

      final stdout = result.stdout as String;
      expect(
        result.exitCode,
        1,
        reason: 'stdout:\n$stdout\nstderr:\n${result.stderr}',
      );
      expect(stdout, contains('result: opened'));
      expect(stdout, contains('workspaces: 3 -> 2 (-1) ROWS LOST'));
      expect(stdout, contains('rows lost: workspaces'));
      expect(stdout, contains('cleanup: deleted'));
      expect(sha256OfFile(source), sourceDigestBefore);
    },
  );
}

String sha256OfFile(String path) =>
    sha256.convert(File(path).readAsBytesSync()).toString();

String reportedCopyPath(String stdout) {
  final match = RegExp(r'^copy: (.+)$', multiLine: true).firstMatch(stdout);
  if (match == null) {
    fail('No `copy:` line in rehearsal output:\n$stdout');
  }
  return match.group(1)!;
}
