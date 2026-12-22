import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const _sanadDevLaneInputs = '''
entry sanad-dev scripts/sanad_dev/test/cli/declared_test.dart
entry sanad-dev scripts/sanad_dev/test/cli/deleted_test.dart
''';

class _SanadDevLaneFixture {
  const _SanadDevLaneFixture({
    required this.root,
    required this.tmpRoot,
    required this.fakeBin,
    required this.logPath,
    required this.resultPath,
    required this.baseSha,
    required this.candidateSha,
  });

  final String root;
  final String tmpRoot;
  final String fakeBin;
  final String logPath;
  final String resultPath;
  final String baseSha;
  final String candidateSha;
}

Future<void> _deleteSanadDevLaneFixture(_SanadDevLaneFixture fixture) async {
  await Directory(fixture.root).delete(recursive: true);
  await Directory(fixture.tmpRoot).delete(recursive: true);
  await Directory(fixture.fakeBin).delete(recursive: true);
}

/// One candidate checkout for the sanad-dev lane: a declared test, a declared
/// test the branch deletes, a newly added test outside the declared list, an
/// unchanged test, an isolated test, one shared/auth_lock test, and a fake `fvm` that records
/// its working directory plus arguments.
Future<_SanadDevLaneFixture> _createSanadDevLaneFixture({
  String laneInputs = _sanadDevLaneInputs,
}) async {
  final root = await Directory.systemTemp.createTemp('sanad-queue-sanad-dev-');
  final tmpRoot = await Directory.systemTemp.createTemp(
    'sanad-queue-sanad-dev-tmp-',
  );
  final fakeBin = await Directory.systemTemp.createTemp('sanad-queue-fvm-');
  final candidate = Directory(
    p.join(root.path, '.agent', 'worktrees', 'test-queue'),
  );
  final ciDir = Directory(p.join(candidate.path, 'scripts', 'ci'));
  await ciDir.create(recursive: true);
  final repositoryRoot = p.join(Directory.current.path, '..', '..');
  await File(p.join(ciDir.path, 'list_test_shard.sh')).writeAsString(
    await File(
      p.join(repositoryRoot, 'scripts', 'ci', 'list_test_shard.sh'),
    ).readAsString(),
  );
  await File(p.join(ciDir.path, 'lane_inputs.txt')).writeAsString(laneInputs);
  Future<void> writeTest(String relative, String content) async {
    final file = File(p.join(candidate.path, 'scripts', 'sanad_dev', relative));
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
  }

  await writeTest('test/cli/declared_test.dart', '// declared\n');
  await writeTest('test/cli/deleted_test.dart', '// deleted on the branch\n');
  await writeTest('test/developer/unchanged_test.dart', '// unchanged\n');
  await writeTest(
    'test/developer/isolated_test.dart',
    '// Directory.current'
        " = 'isolated';\n",
  );
  final authTest = File(
    p.join(
      candidate.path,
      'shared',
      'auth_lock',
      'test',
      'native_auth_file_lock_test.dart',
    ),
  );
  await authTest.parent.create(recursive: true);
  await authTest.writeAsString('// auth lock\n');
  final fakeFvm = File(p.join(fakeBin.path, 'fvm'));
  await fakeFvm.writeAsString(r'''#!/bin/sh
printf '%s|%s\n' "$PWD" "$*" >> "$FAKE_FVM_LOG"
if [ "$1" = "dart" ] && [ "$2" = "pub" ]; then
  exit 0
fi
if [ "$1" != "dart" ] || [ "$2" != "test" ]; then
  exit 0
fi
shift 2
json=""
files=""
while [ $# -gt 0 ]; do
  case "$1" in
    --file-reporter) json="${2#json:}"; shift 2;;
    --concurrency) shift 2;;
    -*) shift;;
    *) files="$files $1"; shift;;
  esac
done
fail="${FAKE_FVM_FAIL_FILE:-}"
if [ -n "$json" ]; then
  : > "$json"
  id=0
  testid=100
  failed=0
  for f in $files; do
    id=$((id + 1))
    printf '{"type":"suite","suite":{"id":%s,"path":"%s"}}\n' "$id" "$f" >> "$json"
    printf '{"type":"testStart","test":{"id":%s,"suiteID":%s}}\n' "$testid" "$id" >> "$json"
    if [ "$f" = "$fail" ]; then
      printf '{"type":"testDone","testID":%s,"result":"failure"}\n' "$testid" >> "$json"
      failed=1
    else
      printf '{"type":"testDone","testID":%s,"result":"success"}\n' "$testid" >> "$json"
    fi
    testid=$((testid + 1))
  done
  if [ "$failed" = "1" ]; then
    printf '{"type":"done","success":false}\n' >> "$json"
    exit 1
  fi
  printf '{"type":"done","success":true}\n' >> "$json"
fi
exit 0
''');
  final chmod = await Process.run('chmod', ['+x', fakeFvm.path]);
  if (chmod.exitCode != 0) {
    throw StateError('chmod fake fvm failed: ${chmod.stderr}');
  }
  // A real repository rooted at the candidate so the changed-file diff reports
  // the same repository-relative paths the queue sees in production.
  Future<String> git(List<String> arguments) async {
    final result = await Process.run('git', [
      '-c',
      'user.name=fixture',
      '-c',
      'user.email=fixture@example.test',
      '-c',
      'commit.gpgsign=false',
      ...arguments,
    ], workingDirectory: candidate.path);
    if (result.exitCode != 0) {
      throw StateError('git ${arguments.first} failed: ${result.stderr}');
    }
    return result.stdout.toString().trim();
  }

  await git(['init', '-q']);
  await git(['add', '-A']);
  await git(['commit', '-qm', 'base']);
  final baseSha = await git(['rev-parse', 'HEAD']);
  await writeTest(
    'test/developer/broken_test.dart',
    '// added on the branch\n',
  );
  await File(
    p.join(
      candidate.path,
      'scripts',
      'sanad_dev',
      'test',
      'cli',
      'deleted_test.dart',
    ),
  ).delete();
  await git(['add', '-A']);
  await git(['commit', '-qm', 'candidate']);
  final candidateSha = await git(['rev-parse', 'HEAD']);
  return _SanadDevLaneFixture(
    root: root.path,
    tmpRoot: tmpRoot.path,
    fakeBin: fakeBin.path,
    logPath: p.join(fakeBin.path, 'fvm.log'),
    resultPath: p.join(fakeBin.path, 'result.json'),
    baseSha: baseSha,
    candidateSha: candidateSha,
  );
}

Future<Map<String, dynamic>> _runSanadDevLaneProbe(
  _SanadDevLaneFixture fixture, {
  String? failFile,
}) async {
  final probe = p.join(
    Directory.current.path,
    'test',
    'support',
    'test_queue_sanad_dev_lane_probe.dart',
  );
  final result = await Process.run(
    Platform.resolvedExecutable,
    [
      probe,
      fixture.root,
      fixture.resultPath,
      fixture.logPath,
      fixture.tmpRoot,
      fixture.baseSha,
      fixture.candidateSha,
    ],
    workingDirectory: Directory.current.path,
    environment: {
      'PATH': '${fixture.fakeBin}:${Platform.environment['PATH']}',
      'FAKE_FVM_LOG': fixture.logPath,
      if (failFile != null) 'FAKE_FVM_FAIL_FILE': failFile,
    },
  );
  expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
  return jsonDecode(await File(fixture.resultPath).readAsString())
      as Map<String, dynamic>;
}

/// Test files the sanad-dev lane passed to `dart test`, in invocation order.
List<String> _sanadDevTestFiles(Map<String, dynamic> result) {
  final files = <String>[];
  for (final line in (result['invocations'] as List).map(
    (line) => line.toString(),
  )) {
    final separator = line.indexOf('|');
    if (separator < 0) continue;
    final cwd = line.substring(0, separator);
    final arguments = line.substring(separator + 1);
    if (!cwd.endsWith(p.join('scripts', 'sanad_dev'))) continue;
    if (!arguments.startsWith('dart test ')) continue;
    files.addAll(
      arguments.split(' ').where((token) => token.endsWith('_test.dart')),
    );
  }
  return files;
}

void main() {
  test(
    'sanad-dev lane runs a changed test outside the declared list',
    () async {
      final fixture = await _createSanadDevLaneFixture();
      addTearDown(() => _deleteSanadDevLaneFixture(fixture));
      final result = await _runSanadDevLaneProbe(fixture);
      expect(
        result['passed'],
        isTrue,
        reason: (result['logs'] as List).join('\n'),
      );
      final files = _sanadDevTestFiles(result);
      expect(
        files,
        containsAll([
          'test/cli/declared_test.dart',
          'test/developer/broken_test.dart',
        ]),
      );
      expect(files, contains('test/developer/unchanged_test.dart'));
      expect(files, isNot(contains('test/cli/deleted_test.dart')));
    },
  );

  test(
    'sanad-dev lane rejects a broken test changed outside the declared list',
    () async {
      final fixture = await _createSanadDevLaneFixture();
      addTearDown(() => _deleteSanadDevLaneFixture(fixture));
      final result = await _runSanadDevLaneProbe(
        fixture,
        failFile: 'test/developer/broken_test.dart',
      );
      expect(result['passed'], isFalse);
      expect(
        result['failingFiles'],
        contains('scripts/sanad_dev/test/developer/broken_test.dart'),
      );
    },
  );

  test(
    'sanad-dev lane runs changed tests when the declared list is empty',
    () async {
      final fixture = await _createSanadDevLaneFixture(laneInputs: '');
      addTearDown(() => _deleteSanadDevLaneFixture(fixture));
      final result = await _runSanadDevLaneProbe(fixture);
      expect(
        result['passed'],
        isTrue,
        reason: (result['logs'] as List).join('\n'),
      );
      expect(
        _sanadDevTestFiles(result),
        unorderedEquals([
          'test/cli/declared_test.dart',
          'test/developer/broken_test.dart',
          'test/developer/unchanged_test.dart',
          'test/developer/isolated_test.dart',
        ]),
      );
      final isolatedCalls = (result['invocations'] as List)
          .cast<String>()
          .where((line) => line.contains('test/developer/isolated_test.dart'));
      expect(isolatedCalls, [
        matches(
          r'\|dart test test/developer/isolated_test\.dart --concurrency 1 --file-reporter ',
        ),
      ]);
    },
  );
}
