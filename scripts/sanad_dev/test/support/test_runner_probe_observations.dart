import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

Future<void> writeRunnerProbeSettings(String stateRoot, Map<String, Object> value) async {
  await Directory(stateRoot).create(recursive: true);
  await File(
    p.join(stateRoot, 'settings.json'),
  ).writeAsString('${jsonEncode(value)}\n');
}

Future<List<String>> runnerProbeEventLines(File events, String kind) async {
  if (!await events.exists()) return const [];
  return events
      .readAsLinesSync()
      .where((line) => line.startsWith('$kind '))
      .toList();
}

Future<void> waitForRunnerProbeEventCount(File events, String kind, int count) async {
  final deadline = DateTime.now().add(const Duration(seconds: 27));
  while (DateTime.now().isBefore(deadline)) {
    if ((await runnerProbeEventLines(events, kind)).length >= count) return;
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  throw StateError('timed out waiting for $count $kind events');
}

Future<void> runRunnerProbeGit(String cwd, List<String> args) async {
  final result = await Process.run('git', ['-C', cwd, ...args]);
  if (result.exitCode != 0) {
    throw StateError('git ${args.join(' ')} failed: ${result.stderr}');
  }
}

const int runnerProbeGib = 1024 * 1024 * 1024;
