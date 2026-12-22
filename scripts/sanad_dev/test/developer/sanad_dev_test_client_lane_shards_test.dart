import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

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


void main() {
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

}
