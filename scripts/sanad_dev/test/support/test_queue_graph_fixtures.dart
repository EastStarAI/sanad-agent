import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:test/test.dart';

/// Fake pinned Graphify install under `<root>/refrence_projects/.tools`.
///
/// Every non-version invocation appends its working directory, arguments,
/// environment sentinel probes and a caller-controlled behavior line to
/// `calls.txt` beside the venv.
Future<String> fakeGraphTools(
  Directory root, {
  String versionLine = testQueueGraphifyVersionLine,
  int exitCode = 0,
  String body = '',
  String versionBody = '',
}) async {
  final bin = Directory(
    p.join(root.path, 'refrence_projects', '.tools', 'graphify-venv', 'bin'),
  )..createSync(recursive: true);
  final calls = p.join(root.path, 'refrence_projects', '.tools', 'calls.txt');
  final script = File(p.join(bin.path, 'graphify'));
  final writeBlock = body.isEmpty
      ? 'mkdir -p graphify-out\n'
            'printf \'{"nodes": [], "built_at_commit": "%s"}\\n\' '
            '"\$(git rev-parse HEAD)" > graphify-out/graph.json'
      : body;
  await script.writeAsString('''#!/bin/sh
if [ "\$1" = "--version" ]; then
  echo "$versionLine"
  $versionBody
  exit 0
fi
{
  echo "pwd=\$(pwd)"
  echo "args=\$*"
  echo "home=\$HOME"
  echo "tmpdir=\$TMPDIR"
  echo "xdg=\${XDG_CACHE_HOME:-}"
  echo "sentinel=\${SANAD_SENTINEL_SECRET:-}"
  echo "sanad_home=\${SANAD_HOME:-}"
  echo "graphify_out=\${GRAPHIFY_OUT:-}"
  echo "no_backup=\${GRAPHIFY_NO_BACKUP:-}"
  echo "no_refresh=\${GRAPHIFY_NO_AUTO_REFRESH:-}"
} >> "$calls"
$writeBlock
exit $exitCode
''');
  final chmod = await Process.run('chmod', ['+x', script.path]);
  expect(chmod.exitCode, 0, reason: chmod.stderr.toString());
  return root.path;
}

Future<String> graphCallsText(Directory root) async {
  final file = File(
    p.join(root.path, 'refrence_projects', '.tools', 'calls.txt'),
  );
  if (!await file.exists()) return '';
  return file.readAsString();
}

/// Plants the shared resolver script so the fixture's primary root resolves to
/// [root], whose `refrence_projects/.tools` holds the fake install.
Future<void> installGraphResolver(Directory repo, Directory root) async {
  final script = File(
    p.join(
      repo.path,
      '.agents',
      'skills',
      'sanad-reference-grounding',
      'scripts',
      'resolve_sanad_root.sh',
    ),
  );
  await script.parent.create(recursive: true);
  await script.writeAsString('#!/bin/sh\nprintf "%s\\n" "${root.path}"\n');
  final chmod = await Process.run('chmod', ['+x', script.path]);
  expect(chmod.exitCode, 0);
  // Keep the fixture resolver out of fixture commits so changes stay docs-only.
  final exclude = File(p.join(repo.path, '.git', 'info', 'exclude'));
  await exclude.parent.create(recursive: true);
  await exclude.writeAsString('.agents/\n');
}

Future<void> seedGraphOutput(Directory repo, String stamp, {String? marker}) async {
  final dir = Directory(p.join(repo.path, 'graphify-out'))
    ..createSync(recursive: true);
  await File(
    p.join(dir.path, 'graph.json'),
  ).writeAsString('{"nodes": [], "built_at_commit": "$stamp"}\n');
  await File(p.join(dir.path, 'manifest.json')).writeAsString('{}\n');
  if (marker != null) {
    await File(p.join(dir.path, '.graphify_root')).writeAsString(marker);
  }
}

bool graphGroupAlive(int pgid) =>
    Process.runSync('/bin/kill', ['-0', '--', '-$pgid']).exitCode == 0;

bool graphProcessAlive(int processId) =>
    Process.runSync('/bin/kill', ['-0', '$processId']).exitCode == 0;

Future<Process> spawnGraphGroupLeader(String script, File pidFile) async {
  final process = await Process.start('/bin/bash', [
    '-c',
    'set -m; $script & child=\$!; set +m; '
        'printf "%s\\n" "\$child" > "${pidFile.path}"; wait "\$child"',
  ]);
  for (var attempt = 0; attempt < 100 && !pidFile.existsSync(); attempt++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  return process;
}

TestQueueJob graphTestJob({int id = 1, String targetBranch = 'main'}) => TestQueueJob(
  id: id,
  branch: 'feat',
  requestedLanes: const ['docs'],
  status: 'done',
  enqueuedAt: DateTime.utc(2026, 12, 21).toIso8601String(),
  targetBranch: targetBranch,
);
