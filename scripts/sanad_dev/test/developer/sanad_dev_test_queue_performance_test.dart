import 'dart:convert';
import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:test/test.dart';

const _idleCapacity = TestQueueSystemCapacity(
  cpuCores: 4,
  loadAverage: 0.1,
  freeMemoryBytes: 8 * 1024 * 1024 * 1024,
  totalMemoryBytes: 16 * 1024 * 1024 * 1024,
);

const _loadedCapacity = TestQueueSystemCapacity(
  cpuCores: 4,
  loadAverage: 12,
  freeMemoryBytes: 8 * 1024 * 1024 * 1024,
  totalMemoryBytes: 16 * 1024 * 1024 * 1024,
);

const _grantingCapacity = TestQueueSystemCapacity(
  cpuCores: 10,
  loadAverage: 0.1,
  freeMemoryBytes: 12 * 1024 * 1024 * 1024,
  totalMemoryBytes: 16 * 1024 * 1024 * 1024,
);

/// Throwaway admission ledger for in-process lane tests.
///
/// The live ledger under the real user home is never touched: each ledger is
/// rooted in a fresh temp directory that the test removes afterwards.
Future<TestAdmissionLedger> _throwawayLedger({
  TestQueueSystemCapacity Function()? capacity,
  DateTime Function()? now,
}) async {
  final root = await Directory.systemTemp.createTemp('sanad-admission-');
  addTearDown(() => root.delete(recursive: true));
  return TestAdmissionLedger(
    root: TestAdmissionLedgerRoot(root.path),
    readCapacity: capacity ?? () => _idleCapacity,
    retry: const TestAdmissionRetry(attempts: 1),
    sleep: (_) async {},
    now: now,
  );
}

Future<String> _createSupervisorCandidate({required bool flaky}) async {
  final root = await Directory.systemTemp.createTemp('sanad-queue-supervisor-');
  final testDir = Directory(
    p.join(
      root.path,
      '.agent',
      'worktrees',
      'test-queue',
      '.agents',
      'skills',
      'delegate-task-supervisor',
      'test',
    ),
  );
  await testDir.create(recursive: true);
  await File(p.join(testDir.path, 'a_test.mjs')).writeAsString('''
import test from 'node:test';
import assert from 'node:assert';
test('a passes', () => assert.ok(true));
''');
  await File(p.join(testDir.path, 'b_test.mjs')).writeAsString(
    flaky
        ? '''
import test from 'node:test';
import assert from 'node:assert';
import fs from 'node:fs';
import { fileURLToPath } from 'node:url';
test('b flakes once', () => {
  const marker = fileURLToPath(new URL('./flake.marker', import.meta.url));
  if (!fs.existsSync(marker)) {
    fs.writeFileSync(marker, '1');
    assert.fail('first run');
  }
});
'''
        : '''
import test from 'node:test';
import assert from 'node:assert';
test('b passes', () => assert.ok(true));
''',
  );
  return root.path;
}

class _AgentLaneFixture {
  const _AgentLaneFixture({
    required this.root,
    required this.tmpRoot,
    required this.fakeBin,
    required this.logPath,
    required this.resultPath,
  });

  final String root;
  final String tmpRoot;
  final String fakeBin;
  final String logPath;
  final String resultPath;
}

Future<_AgentLaneFixture> _createAgentLaneFixture() async {
  final root = await Directory.systemTemp.createTemp(
    'sanad-queue-agent-split-',
  );
  final tmpRoot = await Directory.systemTemp.createTemp(
    'sanad-queue-agent-tmp-',
  );
  final fakeBin = await Directory.systemTemp.createTemp('sanad-queue-fvm-');
  final candidate = Directory(
    p.join(root.path, '.agent', 'worktrees', 'test-queue'),
  );
  final agentDir = Directory(p.join(candidate.path, 'agent'));
  final ciDir = Directory(p.join(candidate.path, 'scripts', 'ci'));
  await ciDir.create(recursive: true);
  final repositoryRoot = p.join(Directory.current.path, '..', '..');
  final script = await File(
    p.join(repositoryRoot, 'scripts', 'ci', 'list_test_shard.sh'),
  ).readAsString();
  await File(p.join(ciDir.path, 'list_test_shard.sh')).writeAsString(script);
  final testDir = Directory(p.join(agentDir.path, 'test'));
  await testDir.create(recursive: true);
  for (final name in const [
    'a_test.dart',
    'b_test.dart',
    'c_test.dart',
    'd_test.dart',
    'e_test.dart',
    'f_test.dart',
    'g_test.dart',
    'h_test.dart',
  ]) {
    await File(p.join(testDir.path, name)).writeAsString('// $name\n');
  }
  await File(
    p.join(testDir.path, 'isolated_test.dart'),
  ).writeAsString("// Directory.current = 'isolated';\n");
  final fakeFvm = File(p.join(fakeBin.path, 'fvm'));
  await fakeFvm.writeAsString(r'''#!/bin/sh
printf '%s\n' "$*" >> "$FAKE_FVM_LOG"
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
fail=""
if [ "${FAKE_FVM_FLAKY:-0}" = "1" ]; then
  count=0
  has_b=0
  for f in $files; do
    count=$((count + 1))
    case "$f" in
      *b_test.dart) has_b=1;;
    esac
  done
  if [ "$count" -gt 1 ] && [ "$has_b" = "1" ]; then
    fail="$FAKE_FVM_FAIL_FILE"
  fi
fi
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
  // A real worktree source: shard isolation reads the tracked inventory, and
  // the queue state directory under `.git` must not read as a bare marker.
  await _initAgentLaneGitRepository(root.path);
  return _AgentLaneFixture(
    root: root.path,
    tmpRoot: tmpRoot.path,
    fakeBin: fakeBin.path,
    logPath: p.join(fakeBin.path, 'fvm.log'),
    resultPath: p.join(fakeBin.path, 'result.json'),
  );
}

Future<void> _initAgentLaneGitRepository(String root) async {
  for (final command in const [
    ['init', '-q'],
    ['add', '-A'],
    [
      '-c',
      'user.name=sanad-test',
      '-c',
      'user.email=sanad-test@example.invalid',
      'commit',
      '-qm',
      'fixture',
    ],
  ]) {
    final result = await Process.run('git', command, workingDirectory: root);
    if (result.exitCode != 0) {
      throw StateError('git ${command.first} failed: ${result.stderr}');
    }
  }
}

Future<void> _deleteAgentLaneFixture(_AgentLaneFixture fixture) async {
  await Directory(fixture.root).delete(recursive: true);
  await Directory(fixture.tmpRoot).delete(recursive: true);
  await Directory(fixture.fakeBin).delete(recursive: true);
}

Future<Map<String, dynamic>> _runAgentLaneProbe(
  _AgentLaneFixture fixture, {
  required bool flaky,
  bool isolateShards = false,
}) async {
  final probe = p.join(
    Directory.current.path,
    'test',
    'support',
    'test_queue_agent_lane_probe.dart',
  );
  final result = await Process.run(
    Platform.resolvedExecutable,
    [
      probe,
      fixture.root,
      fixture.resultPath,
      fixture.logPath,
      fixture.tmpRoot,
      if (isolateShards) 'isolate',
    ],
    workingDirectory: Directory.current.path,
    environment: {
      'PATH': '${fixture.fakeBin}:${Platform.environment['PATH']}',
      'FAKE_FVM_LOG': fixture.logPath,
      'FAKE_FVM_FLAKY': flaky ? '1' : '0',
      'FAKE_FVM_FAIL_FILE': 'test/b_test.dart',
    },
  );
  expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
  return jsonDecode(await File(fixture.resultPath).readAsString())
      as Map<String, dynamic>;
}

List<String> _agentTestInvocations(Map<String, dynamic> result) {
  return (result['invocations'] as List)
      .map((line) => line.toString())
      .where((line) => line.startsWith('dart test '))
      .toList();
}

List<String> _filesFromAgentInvocation(String line) {
  final tokens = line.split(' ').where((token) => token.isNotEmpty).toList();
  final files = <String>[];
  for (var index = 0; index < tokens.length; index++) {
    final token = tokens[index];
    if (token == 'dart' || token == 'test') continue;
    if (token == '--concurrency' || token == '--file-reporter') {
      index++;
      continue;
    }
    if (token.startsWith('-') || token.startsWith('json:')) continue;
    files.add(token);
  }
  return files;
}

class _ClientLaneFixture {
  const _ClientLaneFixture({
    required this.root,
    required this.tmpRoot,
    required this.fakeBin,
    required this.logPath,
    required this.resultPath,
  });

  final String root;
  final String tmpRoot;
  final String fakeBin;
  final String logPath;
  final String resultPath;
}

Future<_ClientLaneFixture> _createClientLaneFixture() async {
  final root = await Directory.systemTemp.createTemp(
    'sanad-queue-client-split-',
  );
  final tmpRoot = await Directory.systemTemp.createTemp(
    'sanad-queue-client-tmp-',
  );
  final fakeBin = await Directory.systemTemp.createTemp('sanad-queue-fvm-');
  final candidate = Directory(
    p.join(root.path, '.agent', 'worktrees', 'test-queue'),
  );
  final clientDir = Directory(p.join(candidate.path, 'client'));
  final ciDir = Directory(p.join(candidate.path, 'scripts', 'ci'));
  await ciDir.create(recursive: true);
  final repositoryRoot = p.join(Directory.current.path, '..', '..');
  final script = await File(
    p.join(repositoryRoot, 'scripts', 'ci', 'list_test_shard.sh'),
  ).readAsString();
  await File(p.join(ciDir.path, 'list_test_shard.sh')).writeAsString(script);
  final testDir = Directory(p.join(clientDir.path, 'test'));
  await testDir.create(recursive: true);
  for (final name in const [
    'a_test.dart',
    'b_test.dart',
    'c_test.dart',
    'd_test.dart',
    'e_test.dart',
    'f_test.dart',
    'g_test.dart',
    'h_test.dart',
  ]) {
    await File(p.join(testDir.path, name)).writeAsString('// $name\n');
  }
  await File(
    p.join(testDir.path, 'isolated_test.dart'),
  ).writeAsString("// Directory.current = 'isolated';\n");
  final fakeFvm = File(p.join(fakeBin.path, 'fvm'));
  await fakeFvm.writeAsString(r'''#!/bin/sh
printf '%s\n' "$*" >> "$FAKE_FVM_LOG"
if [ "$1" != "flutter" ]; then
  exit 0
fi
case "$2" in
  pub)
    if [ "${FAKE_FLUTTER_PUB_FAIL:-0}" = "1" ]; then exit 1; fi
    exit 0;;
  gen-l10n)
    if [ "${FAKE_FLUTTER_GEN_FAIL:-0}" = "1" ]; then exit 1; fi
    exit 0;;
  test) ;;
  *) exit 0;;
esac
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
fail=""
if [ "${FAKE_FLUTTER_FLAKY:-0}" = "1" ]; then
  count=0
  has_b=0
  for f in $files; do
    count=$((count + 1))
    case "$f" in
      *b_test.dart) has_b=1;;
    esac
  done
  if [ "$count" -gt 1 ] && [ "$has_b" = "1" ]; then
    fail="$FAKE_FLUTTER_FAIL_FILE"
  fi
fi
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
  return _ClientLaneFixture(
    root: root.path,
    tmpRoot: tmpRoot.path,
    fakeBin: fakeBin.path,
    logPath: p.join(fakeBin.path, 'fvm.log'),
    resultPath: p.join(fakeBin.path, 'result.json'),
  );
}

Future<void> _deleteClientLaneFixture(_ClientLaneFixture fixture) async {
  await Directory(fixture.root).delete(recursive: true);
  await Directory(fixture.tmpRoot).delete(recursive: true);
  await Directory(fixture.fakeBin).delete(recursive: true);
}

Future<Map<String, dynamic>> _runClientLaneProbe(
  _ClientLaneFixture fixture, {
  Map<String, String> environment = const {},
}) async {
  final probe = p.join(
    Directory.current.path,
    'test',
    'support',
    'test_queue_client_lane_probe.dart',
  );
  final result = await Process.run(
    Platform.resolvedExecutable,
    [probe, fixture.root, fixture.resultPath, fixture.logPath, fixture.tmpRoot],
    workingDirectory: Directory.current.path,
    environment: {
      'PATH': '${fixture.fakeBin}:${Platform.environment['PATH']}',
      'FAKE_FVM_LOG': fixture.logPath,
      ...environment,
    },
  );
  expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
  return jsonDecode(await File(fixture.resultPath).readAsString())
      as Map<String, dynamic>;
}

List<String> _flutterInvocations(Map<String, dynamic> result) {
  return (result['invocations'] as List)
      .map((line) => line.toString())
      .where((line) => line.startsWith('flutter '))
      .toList();
}

List<String> _clientTestInvocations(Map<String, dynamic> result) {
  return _flutterInvocations(
    result,
  ).where((line) => line.startsWith('flutter test ')).toList();
}

String _jsonPathOf(String invocation) {
  const marker = '--file-reporter json:';
  return invocation
      .substring(invocation.indexOf(marker) + marker.length)
      .trim();
}

List<String> _testFilesOf(String invocation) {
  return invocation
      .split(' ')
      .where((token) => token.endsWith('_test.dart'))
      .toList();
}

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
/// test the branch deletes, a changed test outside the declared list, an
/// unchanged test, one shared/auth_lock test, and a fake `fvm` that records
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
  await writeTest('test/developer/broken_test.dart', '// broken v1\n');
  await writeTest('test/developer/unchanged_test.dart', '// unchanged\n');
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
  await writeTest('test/developer/broken_test.dart', '// broken v2\n');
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
  for (final line
      in (result['invocations'] as List).map((line) => line.toString())) {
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
  test('admission samples capacity once for a granted job', () {
    var reads = 0;
    final admission = TestQueueExecutionAdmission(
      readCapacity: () {
        reads++;
        return reads == 1 ? _grantingCapacity : _loadedCapacity;
      },
    );
    final first = admission.resolve();
    final second = admission.resolve();
    expect(reads, 1);
    expect(identical(first, second), isTrue);
    expect(first.workers, greaterThan(0));
    expect(testQueueShardExecutionFromAdmission(first).useNice, isFalse);
  });

  test('a denied client run is not cached and resamples', () {
    var reads = 0;
    final admission = TestQueueExecutionAdmission(
      readCapacity: () {
        reads++;
        return _idleCapacity;
      },
    );
    expect(admission.resolve().admitted, isFalse);
    expect(admission.resolve().admitted, isFalse);
    expect(reads, 2);
  });

  test('idle admission runs independent lane groups concurrently', () {
    final idle = TestQueueShardExecution(concurrency: 4, nice: 0);
    final loaded = TestQueueShardExecution(concurrency: 1, nice: 10);
    expect(testQueueLanesRunConcurrently(idle), isTrue);
    expect(testQueueLanesRunConcurrently(loaded), isFalse);
    expect(
      testQueueLaneConcurrencyGroups(const [
        'agent',
        'native-stt',
        'supervisor',
        'sanad-dev',
        'docs',
      ]),
      [
        ['agent', 'native-stt'],
        ['supervisor'],
        ['sanad-dev'],
        ['docs'],
      ],
    );
    final groups = testQueueLaneConcurrencyGroups(const [
      'agent',
      'supervisor',
      'sanad-dev',
      'docs',
    ]);
    final budgets = testQueueLaneGroupExecutions(groups, idle);
    expect(budgets.map((budget) => budget.concurrency), [1, 1, 1, 1]);
    final wide = const TestQueueShardExecution(concurrency: 8, nice: 0);
    final wideBudgets = testQueueLaneGroupExecutions(groups, wide);
    expect(wideBudgets.map((budget) => budget.concurrency), [5, 1, 1, 1]);
    // A shared budget never also fans out shards; a lane that owns the whole
    // budget keeps its admitted shard fan-out.
    const fanOut = TestQueueShardExecution(
      concurrency: 8,
      nice: 0,
      shardConcurrency: 4,
    );
    final fanOutBudgets = testQueueLaneGroupExecutions(groups, fanOut);
    expect(fanOutBudgets.map((budget) => budget.shardConcurrency), [1, 1, 1, 1]);
    final solo = testQueueLaneGroupExecutions(const [
      ['agent'],
    ], fanOut);
    expect(solo.single.concurrency, 8);
    expect(solo.single.shardConcurrency, 4);
    final moderate = chooseTestQueueShardExecution(
      cpuCores: 10,
      loadAverage: 2.8,
      freeMemoryBytes: 16 * 1024 * 1024 * 1024,
      totalMemoryBytes: 32 * 1024 * 1024 * 1024,
    );
    expect(moderate.concurrency, 2);
    expect(moderate.useNice, isFalse);
    expect(testQueueLanesRunConcurrently(moderate), isFalse);
  });

  test('shard listings merge into one union without duplicates', () {
    expect(
      mergeTestQueueShardFiles(
        [
          ['test/a_test.dart', 'test/b_test.dart'],
          ['test/b_test.dart', 'test/c_test.dart'],
          ['test/d_test.dart'],
        ],
        excludeFiles: {'test/c_test.dart'},
      ),
      ['test/a_test.dart', 'test/b_test.dart', 'test/d_test.dart'],
    );
  });

  test('supervisor command uses one process and parses node failures', () {
    expect(
      testQueueSupervisorCommand([
        'test/a_test.mjs',
        'test/b_test.mjs',
      ], concurrency: 4),
      [
        'node',
        '--test',
        '--test-concurrency=4',
        'test/a_test.mjs',
        'test/b_test.mjs',
      ],
    );
    expect(
      parseTestQueueNodeTestFailures(
        ['test at test/b_test.mjs:3:1', 'test at test/a_test.mjs:2:1'],
        files: ['test/a_test.mjs', 'test/b_test.mjs'],
      ),
      ['test/a_test.mjs', 'test/b_test.mjs'],
    );
    expect(
      parseTestQueueNodeTestFailures(
        ["  location: '/tmp/work/test/b_test.mjs:9:2'"],
        files: ['test/a_test.mjs', 'test/b_test.mjs'],
      ),
      ['test/b_test.mjs'],
    );
  });

  test(
    'supervisor lane runs one node process at admitted concurrency',
    () async {
      final root = await _createSupervisorCandidate(flaky: false);
      addTearDown(() => Directory(root).delete(recursive: true));
      final context = TestQueueContext(
        workspaceRoot: root,
        primaryRoot: root,
        commonDir: p.join(root, '.git'),
      );
      final logs = <String>[];
      var capacityReads = 0;
      final outcome = await executeTestQueueLanes(
        context: context,
        job: TestQueueJob(
          id: 7,
          branch: 'feat',
          requestedLanes: const ['supervisor'],
          status: 'running',
          enqueuedAt: '',
        ),
        candidateWorktree: context.candidateWorktreePath,
        baseSha: '',
        candidateSha: '',
        lanes: const ['supervisor'],
        log: logs.add,
        admissionLedger: await _throwawayLedger(
          capacity: () {
            capacityReads++;
            return _idleCapacity;
          },
        ),
      );
      expect(outcome.passed, isTrue);
      expect(capacityReads, 1);
      final nodeSteps = logs
          .where((line) => line.startsWith('\$ node --test'))
          .toList();
      expect(nodeSteps, hasLength(1));
      expect(nodeSteps.single, contains('--test-concurrency=3'));
      expect(nodeSteps.single, contains('test/a_test.mjs'));
      expect(nodeSteps.single, contains('test/b_test.mjs'));
    },
  );

  test('supervisor failure retries only the failed file as a flake', () async {
    final root = await _createSupervisorCandidate(flaky: true);
    addTearDown(() => Directory(root).delete(recursive: true));
    final context = TestQueueContext(
      workspaceRoot: root,
      primaryRoot: root,
      commonDir: p.join(root, '.git'),
    );
    final logs = <String>[];
    final outcome = await executeTestQueueLanes(
      context: context,
      job: TestQueueJob(
        id: 8,
        branch: 'feat',
        requestedLanes: const ['supervisor'],
        status: 'running',
        enqueuedAt: '',
      ),
      candidateWorktree: context.candidateWorktreePath,
      baseSha: '',
      candidateSha: '',
      lanes: const ['supervisor'],
      log: logs.add,
      admissionLedger: await _throwawayLedger(),
    );
    expect(outcome.passed, isTrue);
    expect(outcome.flakes.map((flake) => flake.file), [
      'supervisor/test/b_test.mjs',
    ]);
    final nodeSteps = logs
        .where((line) => line.startsWith('\$ node --test'))
        .toList();
    expect(nodeSteps, hasLength(2));
    expect(nodeSteps.first, contains('--test-concurrency=3'));
    expect(nodeSteps.last, contains('node --test test/b_test.mjs'));
  });

  const pressureCapacity = TestQueueSystemCapacity(
    cpuCores: 10,
    loadAverage: 0.1,
    freeMemoryBytes: 12 * 1024 * 1024 * 1024,
    totalMemoryBytes: 16 * 1024 * 1024 * 1024,
    memoryPressureLevel: 2,
  );

  test(
    'transient memory pressure keeps a queue job waiting instead of failing it',
    () async {
      final root = await _createSupervisorCandidate(flaky: false);
      addTearDown(() => Directory(root).delete(recursive: true));
      final context = TestQueueContext(
        workspaceRoot: root,
        primaryRoot: root,
        commonDir: p.join(root, '.git'),
      );
      final logs = <String>[];
      var clock = DateTime.utc(2026, 12, 22);
      var reads = 0;
      final outcome = await executeTestQueueLanes(
        context: context,
        job: TestQueueJob(
          id: 9,
          branch: 'feat',
          requestedLanes: const ['supervisor'],
          status: 'running',
          enqueuedAt: '',
        ),
        candidateWorktree: context.candidateWorktreePath,
        baseSha: '',
        candidateSha: '',
        lanes: const ['supervisor'],
        log: logs.add,
        admissionLedger: await _throwawayLedger(
          capacity: () {
            reads++;
            // Three pressure samples, then pressure clears.
            return reads <= 3 ? pressureCapacity : _idleCapacity;
          },
          now: () => clock,
        ),
        admissionWait: TestAdmissionWaitPolicy(
          sleep: (duration) async => clock = clock.add(duration),
          now: () => clock,
        ),
      );
      expect(outcome.passed, isTrue, reason: logs.join('\n'));
      expect(outcome.blocked, isFalse);
      expect(reads, 4);
      final waits = logs
          .where((line) => line.contains('test admission waiting'))
          .toList();
      expect(waits, isNotEmpty);
      expect(waits.first, contains('memory-pressure-2'));
    },
  );

  test(
    'permanent memory pressure blocks the job at the documented maximum',
    () async {
      final root = await _createSupervisorCandidate(flaky: false);
      addTearDown(() => Directory(root).delete(recursive: true));
      final context = TestQueueContext(
        workspaceRoot: root,
        primaryRoot: root,
        commonDir: p.join(root, '.git'),
      );
      final logs = <String>[];
      var clock = DateTime.utc(2026, 12, 22);
      final ledger = await _throwawayLedger(
        capacity: () => pressureCapacity,
        now: () => clock,
      );
      final outcome = await executeTestQueueLanes(
        context: context,
        job: TestQueueJob(
          id: 10,
          branch: 'feat',
          requestedLanes: const ['supervisor'],
          status: 'running',
          enqueuedAt: '',
        ),
        candidateWorktree: context.candidateWorktreePath,
        baseSha: '',
        candidateSha: '',
        lanes: const ['supervisor'],
        log: logs.add,
        admissionLedger: ledger,
        admissionWait: TestAdmissionWaitPolicy(
          limit: const Duration(minutes: 1),
          noticeInterval: const Duration(seconds: 15),
          sleep: (duration) async => clock = clock.add(duration),
          now: () => clock,
        ),
      );
      expect(outcome.passed, isFalse);
      expect(outcome.blocked, isTrue);
      expect(outcome.summary, 'capacity-unavailable');
      // One notice at the first denial and one per notice interval after it.
      expect(
        logs.where((line) => line.contains('test admission waiting')),
        hasLength(2),
      );
      final gaveUp = logs
          .where((line) => line.contains('gave up'))
          .toList();
      expect(gaveUp, hasLength(1));
      expect(gaveUp.single, contains('memory-pressure-2'));
      expect(logs.last, contains('blocking the job instead of failing it'));
      expect(
        (await ledger.snapshot()).pending,
        isEmpty,
        reason: 'a request that gives up at its maximum leaves the order',
      );
    },
  );

  test(
    'agent lane invokes each shard separately, covers isolated files, and retries only failed files',
    () async {
      final fixture = await _createAgentLaneFixture();
      addTearDown(() => _deleteAgentLaneFixture(fixture));
      final result = await _runAgentLaneProbe(fixture, flaky: true);
      expect(result['passed'], isTrue);
      expect(result['failingFiles'], isEmpty);
      expect(result['flakes'], ['agent/test/b_test.dart']);
      final invocations = _agentTestInvocations(result);
      final retries = invocations.where((line) {
        final files = _filesFromAgentInvocation(line);
        return files.length == 1 && files.single == 'test/b_test.dart';
      }).toList();
      expect(retries, hasLength(1));
      expect(retries.single, contains('--concurrency 3'));
      final isolated = invocations
          .where((line) => line.contains('isolated_test.dart'))
          .toList();
      expect(isolated, hasLength(1));
      final regular = invocations
          .where(
            (line) =>
                !line.contains('isolated_test.dart') && line != retries.single,
          )
          .toList();
      expect(regular, hasLength(4));
      final allFiles = <String>[];
      final fileSets = <String>[];
      for (final line in regular) {
        final files = _filesFromAgentInvocation(line);
        expect(files, isNotEmpty);
        expect(
          files.any((file) => file.contains('isolated_test.dart')),
          isFalse,
        );
        expect(line, contains('--concurrency 3'));
        allFiles.addAll(files);
        fileSets.add(files.join(','));
      }
      expect(allFiles.toSet(), {
        'test/a_test.dart',
        'test/b_test.dart',
        'test/c_test.dart',
        'test/d_test.dart',
        'test/e_test.dart',
        'test/f_test.dart',
        'test/g_test.dart',
        'test/h_test.dart',
      });
      expect(allFiles, hasLength(8));
      expect(fileSets.toSet(), hasLength(4));
      final isolatedFiles = _filesFromAgentInvocation(isolated.single);
      expect(isolatedFiles, ['test/isolated_test.dart']);
      expect(isolated.single, contains('--concurrency 1'));
      final jsonPaths = invocations.map((line) {
        const marker = '--file-reporter json:';
        return line.substring(line.indexOf(marker) + marker.length).trim();
      }).toList();
      expect(jsonPaths.toSet(), hasLength(jsonPaths.length));
    },
  );

  test(
    'agent lane isolates parallel shards and splits the admitted budget',
    () async {
      final fixture = await _createAgentLaneFixture();
      addTearDown(() => _deleteAgentLaneFixture(fixture));
      final result = await _runAgentLaneProbe(
        fixture,
        flaky: false,
        isolateShards: true,
      );
      expect(
        result['passed'],
        isTrue,
        reason: (result['logs'] as List).join('\n'),
      );
      final invocations = (result['invocations'] as List)
          .map((line) => line.toString())
          .toList();
      // Three runs are admitted, so four file shards start in disposable
      // scratch copies: one pub get for the candidate plus one per shard.
      final pubGets = invocations.where((line) => line == 'dart pub get');
      expect(pubGets, hasLength(5));
      final shardInvocations = _agentTestInvocations(result).where(
        (line) => !line.contains('isolated_test.dart'),
      );
      expect(shardInvocations, hasLength(4));
      for (final line in shardInvocations) {
        // The admitted worker budget is split across the shard processes.
        expect(line, contains('--concurrency 1'));
      }
      final isolated = _agentTestInvocations(result).where(
        (line) => line.contains('isolated_test.dart'),
      );
      expect(isolated, hasLength(1));
    },
  );

  test('client lane orders setup before shards, reuses --no-pub, and retries '
      'with a fresh report', () async {
    final fixture = await _createClientLaneFixture();
    addTearDown(() => _deleteClientLaneFixture(fixture));
    final result = await _runClientLaneProbe(
      fixture,
      environment: {
        'FAKE_FLUTTER_FLAKY': '1',
        'FAKE_FLUTTER_FAIL_FILE': 'test/b_test.dart',
      },
    );
    expect(result['passed'], isTrue);
    expect(result['failingFiles'], isEmpty);
    expect(result['flakes'], ['client/test/b_test.dart']);
    final invocations = _flutterInvocations(result);
    expect(invocations[0], 'flutter pub get');
    expect(invocations[1], 'flutter gen-l10n');
    final tests = _clientTestInvocations(result);
    expect(tests, isNotEmpty);
    expect(invocations.indexOf(tests.first), greaterThan(1));
    expect(tests.every((line) => line.contains('--no-pub')), isTrue);
    final retries = tests.where((line) {
      final files = _testFilesOf(line);
      return files.length == 1 && files.single == 'test/b_test.dart';
    }).toList();
    expect(retries, hasLength(1));
    expect(retries.single, contains('--no-pub'));
    final jsonPaths = tests.map(_jsonPathOf).toList();
    expect(jsonPaths.toSet(), hasLength(jsonPaths.length));
    final isolated = tests.where((line) => line.contains('isolated_test.dart'));
    expect(isolated, hasLength(1));
    expect(isolated.single, contains('--concurrency 1'));
  });

  test('client lane runs no test after a failed dependency setup', () async {
    final fixture = await _createClientLaneFixture();
    addTearDown(() => _deleteClientLaneFixture(fixture));
    final result = await _runClientLaneProbe(
      fixture,
      environment: {'FAKE_FLUTTER_PUB_FAIL': '1'},
    );
    expect(result['passed'], isFalse);
    expect(result['failingFiles'], contains('client/pub-get'));
    expect(_clientTestInvocations(result), isEmpty);
  });

  test(
    'client lane runs no test after failed localization generation',
    () async {
      final fixture = await _createClientLaneFixture();
      addTearDown(() => _deleteClientLaneFixture(fixture));
      final result = await _runClientLaneProbe(
        fixture,
        environment: {'FAKE_FLUTTER_GEN_FAIL': '1'},
      );
      expect(result['passed'], isFalse);
      expect(result['failingFiles'], contains('client/gen-l10n'));
      expect(_clientTestInvocations(result), isEmpty);
    },
  );

  test('sanad-dev lane runs a changed test outside the declared list', () async {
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
    expect(files, isNot(contains('test/developer/unchanged_test.dart')));
    expect(files, isNot(contains('test/cli/deleted_test.dart')));
  });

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

  test('sanad-dev lane runs changed tests when the declared list is empty',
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
      contains('test/developer/broken_test.dart'),
    );
  });

  test('file-shard executor stops starting shards after a failure when '
      'asked', () async {
    final started = <int>[];
    final executor = TestShardExecutor(
      maxConcurrency: 1,
      stopStartingAfterFailure: true,
      runShard: (plan) async {
        started.add(plan.index);
        return const TestQueueShardRetryOutcome(
          passed: false,
          failingFiles: ['bad'],
          summary: 'tests-failed',
        );
      },
    );
    final outcomes = await executor.run([
      for (var index = 0; index < 3; index++)
        TestShardPlan(index: index, label: 's$index', files: ['f$index']),
    ]);
    expect(started, [0]);
    expect(outcomes, hasLength(1));
    expect(outcomes.single.passed, isFalse);
  });

  test(
    'file-shard executor drains a live sibling when a callback throws',
    () async {
      final started = <int>[];
      final siblingStarted = Completer<void>();
      final release = Completer<void>();
      final executor = TestShardExecutor(
        maxConcurrency: 2,
        runShard: (plan) async {
          started.add(plan.index);
          if (plan.index == 0) throw StateError('boom');
          siblingStarted.complete();
          await release.future;
          return const TestQueueShardRetryOutcome(passed: true);
        },
      );
      Object? error;
      final drained = executor
          .run([
            for (var index = 0; index < 3; index++)
              TestShardPlan(index: index, label: 's$index', files: ['f$index']),
          ])
          .then<List<TestQueueShardRetryOutcome>>(
            (value) => value,
            onError: (Object caught) {
              error = caught;
              return const <TestQueueShardRetryOutcome>[];
            },
          );
      var completed = false;
      unawaited(drained.whenComplete(() => completed = true));
      await siblingStarted.future;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(completed, isFalse);
      release.complete();
      await drained;
      expect(error, isA<StateError>());
      expect(started, [0, 1]);
    },
  );

  test(
    'file-shard executor overlaps shards up to its cap and drains all',
    () async {
      final started = <int>[];
      final active = <int>{};
      final releases = <int, Completer<void>>{};
      final twoStarted = Completer<void>();
      final threeStarted = Completer<void>();
      var peak = 0;
      final executor = TestShardExecutor(
        maxConcurrency: 2,
        runShard: (plan) async {
          started.add(plan.index);
          active.add(plan.index);
          if (active.length > peak) peak = active.length;
          if (active.length == 2 && !twoStarted.isCompleted)
            twoStarted.complete();
          if (active.length == 2 &&
              started.contains(2) &&
              !threeStarted.isCompleted) {
            threeStarted.complete();
          }
          final release = Completer<void>();
          releases[plan.index] = release;
          await release.future;
          active.remove(plan.index);
          return const TestQueueShardRetryOutcome(passed: true);
        },
      );
      final future = executor.run([
        for (var index = 0; index < 3; index++)
          TestShardPlan(index: index, label: 's$index', files: ['f$index']),
      ]);
      await twoStarted.future;
      expect(started, [0, 1]);
      releases[1]!.complete();
      await threeStarted.future;
      expect(started, [0, 1, 2]);
      expect(peak, 2);
      releases[0]!.complete();
      releases[2]!.complete();
      final outcomes = await future;
      expect(outcomes, hasLength(3));
      expect(active, isEmpty);
    },
  );

  test(
    'file-shard executor returns plan order after out-of-order completion',
    () async {
      final executor = TestShardExecutor(
        maxConcurrency: 3,
        runShard: (plan) async {
          await Future<void>.delayed(Duration(milliseconds: 3 - plan.index));
          return TestQueueShardRetryOutcome(
            passed: true,
            flakes: ['flake-${plan.index}'],
          );
        },
      );
      final outcomes = await executor.run([
        for (var index = 0; index < 3; index++)
          TestShardPlan(index: index, label: 's$index', files: ['f$index']),
      ]);
      expect(outcomes.map((outcome) => outcome.flakes.single), [
        'flake-0',
        'flake-1',
        'flake-2',
      ]);
    },
  );

  test('file-shard executor drains every shard after a failure', () async {
    final started = <int>[];
    final executor = TestShardExecutor(
      maxConcurrency: 1,
      runShard: (plan) async {
        started.add(plan.index);
        return TestQueueShardRetryOutcome(
          passed: plan.index != 0,
          failingFiles: plan.index == 0 ? const ['bad'] : const [],
          summary: plan.index == 0 ? 'tests-failed' : null,
        );
      },
    );
    final outcomes = await executor.run([
      for (var index = 0; index < 3; index++)
        TestShardPlan(index: index, label: 's$index', files: ['f$index']),
    ]);
    expect(started, [0, 1, 2]);
    expect(outcomes.map((outcome) => outcome.passed), [false, true, true]);
  });

  test('file-shard plans skip empty partitions and keep exact coverage', () {
    final plans = buildTestShardPlans(
      partitions: [
        ['test/a_test.dart', 'test/b_test.dart'],
        <String>[],
        ['test/c_test.dart'],
        <String>[],
      ],
      labelPrefix: 'client',
    );
    expect(plans.map((plan) => plan.index), [0, 2]);
    expect(plans.map((plan) => plan.label), [
      'client shard 1/4',
      'client shard 3/4',
    ]);
    expect(plans.expand((plan) => plan.files), [
      'test/a_test.dart',
      'test/b_test.dart',
      'test/c_test.dart',
    ]);
    final excluded = buildTestShardPlans(
      partitions: [
        ['test/a_test.dart', 'test/b_test.dart'],
      ],
      labelPrefix: 'agent',
      excludeFiles: {'test/b_test.dart'},
    );
    expect(excluded.single.files, ['test/a_test.dart']);
    expect(excluded.single.label, 'agent');
    expect(
      buildTestShardPlans(
        partitions: [<String>[], <String>[]],
        labelPrefix: 'client',
      ),
      isEmpty,
    );
  });

  test('file-shard aggregation is deterministic in plan order', () {
    const outcomes = [
      TestQueueShardRetryOutcome(
        passed: false,
        flakes: ['flake-a'],
        failingFiles: ['fail-a'],
        summary: 'tests-failed',
      ),
      TestQueueShardRetryOutcome(passed: true, flakes: ['flake-b']),
      TestQueueShardRetryOutcome(
        passed: false,
        failingFiles: ['fail-c'],
        summary: 'infra-failed',
      ),
    ];
    final aggregate = aggregateTestShardOutcomes(outcomes);
    expect(aggregate.passed, isFalse);
    expect(aggregate.flakes, ['flake-a', 'flake-b']);
    expect(aggregate.failingFiles, ['fail-a', 'fail-c']);
    expect(aggregate.summary, 'tests-failed');
    final reversed = aggregateTestShardOutcomes(outcomes.reversed.toList());
    expect(reversed.flakes, ['flake-b', 'flake-a']);
    expect(reversed.failingFiles, ['fail-c', 'fail-a']);
    expect(reversed.summary, 'infra-failed');
    expect(aggregateTestShardOutcomes(const []).passed, isTrue);
  });
}
