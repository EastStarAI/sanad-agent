// Safety rules of the offline conversation-search benchmark.
//
// These tests never read a real database: every fixture is an empty temporary
// file, and the "repository" is a temporary directory standing in for a Git
// worktree so no scratch file is ever created inside the checkout.

import 'dart:io';

import 'package:path/path.dart' as p;
import '../../tool/search_479/bench_safety.dart';
import 'package:test/test.dart';

void main() {
  late Directory temp;

  setUp(() async {
    final created = await Directory.systemTemp.createTemp('sanad-bench-safety');
    // The rules reject a symlinked directory component, and on macOS the
    // platform temp root itself is reached through `/var`. Resolve it once here
    // so every fixture path is a real path, like an operator's own directory.
    temp = Directory(created.resolveSymbolicLinksSync());
  });

  tearDown(() async {
    if (temp.existsSync()) await temp.delete(recursive: true);
  });

  String file(String name) {
    final path = p.join(temp.path, name);
    File(path).writeAsStringSync('x');
    return path;
  }

  void expectRefused(void Function() action) {
    expect(action, throwsA(isA<BenchSafetyException>()));
  }

  test('a relative path is refused', () {
    expectRefused(
      () => BenchSafety.requireExternalDatabaseCopy(
        'state.db',
        repositoryRoot: temp.path,
        worktreeRoots: const [],
      ),
    );
  });

  test('a path that does not exist is refused', () {
    expectRefused(
      () => BenchSafety.requireExternalDatabaseCopy(
        p.join(temp.path, 'missing.db'),
        repositoryRoot: '/tmp/some-repo',
        worktreeRoots: const [],
      ),
    );
  });

  test('a directory is refused', () {
    final directory = Directory(p.join(temp.path, 'dir'))..createSync();
    expectRefused(
      () => BenchSafety.requireExternalDatabaseCopy(
        directory.path,
        repositoryRoot: '/tmp/some-repo',
        worktreeRoots: const [],
      ),
    );
  });

  test('a symlink is refused even when its target is outside', () {
    final target = file('target.db');
    final link = p.join(temp.path, 'link.db');
    Link(link).createSync(target);
    expectRefused(
      () => BenchSafety.requireExternalDatabaseCopy(
        link,
        repositoryRoot: '/tmp/some-repo',
        worktreeRoots: const [],
      ),
    );
  });

  test('a path inside the repository worktree is refused', () {
    final copy = file('state.db');
    expectRefused(
      () => BenchSafety.requireExternalDatabaseCopy(
        copy,
        repositoryRoot: '/tmp/some-repo',
        worktreeRoots: [temp.path],
      ),
    );
  });

  test('a live database sidecar is refused', () {
    final copy = file('state.db');
    File('$copy-wal').writeAsStringSync('x');
    expectRefused(
      () => BenchSafety.requireExternalDatabaseCopy(
        copy,
        repositoryRoot: '/tmp/some-repo',
        worktreeRoots: const [],
      ),
    );
  });

  test('an outside copy with no sidecar is accepted', () {
    final copy = file('state.db');
    BenchSafety.requireExternalDatabaseCopy(
      copy,
      repositoryRoot: '/tmp/some-repo',
      worktreeRoots: const ['/tmp/other-worktree'],
    );
  });

  test('an output directory inside the repository is refused', () {
    expectRefused(
      () => BenchSafety.requireOutputDirectory(
        p.join(temp.path, 'out'),
        repositoryRoot: temp.path,
      ),
    );
  });

  test('an output directory inside another worktree is refused', () {
    final other = Directory(p.join(temp.path, 'other-worktree'))..createSync();
    expectRefused(
      () => BenchSafety.requireOutputDirectory(
        p.join(other.path, 'out'),
        repositoryRoot: '/tmp/some-repo',
        worktreeRoots: [other.path],
      ),
    );
  });

  test('the user home directory itself is refused as an out-dir', () {
    final home = p.canonicalize(Platform.environment['HOME'] ?? '');
    if (home.isEmpty) return;
    expectRefused(
      () => BenchSafety.requireOutputDirectory(
        home,
        repositoryRoot: '/tmp/some-repo',
        worktreeRoots: const [],
      ),
    );
  });

  test('a Sanad Home root itself is refused, not only its children', () {
    final home = Directory(p.join(temp.path, 'home', '.sanad'))
      ..createSync(recursive: true);
    expectRefused(
      () => BenchSafety.requireOutputDirectory(
        home.path,
        repositoryRoot: '/tmp/some-repo',
        worktreeRoots: const [],
        homeRoots: [home.path],
      ),
    );
  });

  test('a missing out-dir is refused when the command needs an existing one',
      () {
    expectRefused(
      () => BenchSafety.requireOutputDirectory(
        p.join(temp.path, 'not-created'),
        repositoryRoot: '/tmp/some-repo',
        requireExists: true,
      ),
    );
    expect(Directory(p.join(temp.path, 'not-created')).existsSync(), isFalse);
  });

  test('an existing results file is never replaced silently', () {
    final path = p.join(temp.path, 'metrics.json');
    BenchSafety.writeJson(path, {'a': 1});
    expect(
      () => BenchSafety.writeJson(path, {'a': 2}),
      throwsA(isA<BenchSafetyException>()),
    );
    expect(BenchSafety.readJson(path), {'a': 1});
    BenchSafety.writeJson(path, {'a': 3}, overwrite: true);
    expect(BenchSafety.readJson(path), {'a': 3});
  });

  test('the tuple digest is order- and duplicate-sensitive', () {
    expect(
      BenchSafety.digestTupleStream(['a', 'b']),
      isNot(BenchSafety.digestTupleStream(['b', 'a'])),
    );
    expect(
      BenchSafety.digestTupleStream(['a']),
      isNot(BenchSafety.digestTupleStream(['a', 'a'])),
    );
    expect(
      BenchSafety.digestTupleStream(['a', 'b']),
      BenchSafety.digestTupleStream(['a', 'b']),
    );
  });

  test('an output directory outside the repository is created', () {
    final out = BenchSafety.requireOutputDirectory(
      p.join(temp.path, 'bench-out'),
      repositoryRoot: '/tmp/some-repo',
    );
    expect(out.existsSync(), isTrue);
  });

  test('a JSON document round-trips without adding fields', () {
    final path = p.join(temp.path, 'metrics.json');
    BenchSafety.writeJson(path, {'p95_ms': 1.5, 'digest': 'abc'});
    expect(BenchSafety.readJson(path), {'p95_ms': 1.5, 'digest': 'abc'});
  });

  test('a copy inside a Sanad Home is refused', () {
    final home = Directory(p.join(temp.path, 'home', '.sanad'))..createSync(recursive: true);
    final copy = p.join(home.path, 'state.db');
    File(copy).writeAsStringSync('x');
    expectRefused(
      () => BenchSafety.requireExternalDatabaseCopy(
        copy,
        repositoryRoot: '/tmp/some-repo',
        worktreeRoots: const [],
        homeRoots: [home.path],
      ),
    );
  });

  test('an output directory inside a Sanad Home is refused', () {
    final home = Directory(p.join(temp.path, 'home', '.sanad'))..createSync(recursive: true);
    expectRefused(
      () => BenchSafety.requireOutputDirectory(
        p.join(home.path, 'bench'),
        repositoryRoot: '/tmp/some-repo',
        homeRoots: [home.path],
      ),
    );
  });

  test('an exported SANAD_HOME and SANAD_STATE_HOME are refused roots', () {
    final home = Directory(p.join(temp.path, 'custom-home'))..createSync();
    final state = Directory(p.join(temp.path, 'state-home'))..createSync();
    final roots = BenchSafety.sanadHomeRoots(
      environment: {
        'HOME': temp.path,
        'SANAD_HOME': home.path,
        'SANAD_STATE_HOME': state.path,
      },
    );
    expect(roots, contains(home.path));
    expect(roots, contains(state.path));
    expect(roots, contains(p.join(temp.path, '.sanad')));

    final copy = p.join(state.path, 'state.db');
    File(copy).writeAsStringSync('x');
    expectRefused(
      () => BenchSafety.requireExternalDatabaseCopy(
        copy,
        repositoryRoot: '/tmp/some-repo',
        worktreeRoots: const [],
        homeRoots: roots,
      ),
    );
  });

  test('a missing user home fails closed', () {
    expect(
      () => BenchSafety.sanadHomeRoots(environment: const {}),
      throwsA(isA<BenchSafetyException>()),
    );
    expect(
      () => BenchSafety.sanadHomeRoots(environment: const {'HOME': '   '}),
      throwsA(isA<BenchSafetyException>()),
    );
  });

  test('an intermediate symlinked directory is refused', () {
    final real = Directory(p.join(temp.path, 'real'))..createSync();
    final copy = p.join(real.path, 'state.db');
    File(copy).writeAsStringSync('x');
    Link(p.join(temp.path, 'alias')).createSync(real.path);

    expectRefused(
      () => BenchSafety.requireExternalDatabaseCopy(
        p.join(temp.path, 'alias', 'state.db'),
        repositoryRoot: '/tmp/some-repo',
        worktreeRoots: const [],
        homeRoots: const [],
      ),
    );
    expectRefused(
      () => BenchSafety.requireOutputDirectory(
        p.join(temp.path, 'alias', 'bench'),
        repositoryRoot: '/tmp/some-repo',
        homeRoots: const [],
      ),
    );
  });

  test('git that cannot enumerate worktrees fails closed', () {
    ProcessResult failing(String executable, List<String> arguments) =>
        ProcessResult(1, 1, '', 'fatal: not a git repository');
    expect(
      () => BenchSafety.worktreeRoots(temp.path, runGit: failing),
      throwsA(isA<BenchSafetyException>()),
    );
    ProcessResult missing(String executable, List<String> arguments) =>
        throw const ProcessException('git', ['worktree']);
    expect(
      () => BenchSafety.worktreeRoots(temp.path, runGit: missing),
      throwsA(isA<BenchSafetyException>()),
    );
    ProcessResult empty(String executable, List<String> arguments) =>
        ProcessResult(0, 0, '', '');
    expect(
      () => BenchSafety.worktreeRoots(temp.path, runGit: empty),
      throwsA(isA<BenchSafetyException>()),
    );
  });
}
