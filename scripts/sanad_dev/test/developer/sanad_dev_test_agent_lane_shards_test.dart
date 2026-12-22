import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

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


void main() {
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

}
