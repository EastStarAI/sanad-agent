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

/// Kills every leaked holder serving [stateRoot] left by a test.
Future<void> killRunnerHoldersFor(String stateRoot) async {
  final listing = await Process.run('ps', ['-axo', 'pid=,command=']);
  if (listing.exitCode != 0) return;
  for (final line in listing.stdout.toString().split('\n')) {
    if (!line.contains('__test-runner-holder') || !line.contains(stateRoot)) {
      continue;
    }
    final holder = int.tryParse(line.trim().split(RegExp(r'\s+')).first);
    if (holder != null) {
      Process.killPid(holder, ProcessSignal.sigkill);
    }
  }
}

/// Pid of the holder serving [stateRoot], or null when it is not running.
Future<int?> holderPidFor(String stateRoot) async {
  final listing = await Process.run('ps', ['-axo', 'pid=,command=']);
  if (listing.exitCode != 0) return null;
  for (final line in listing.stdout.toString().split('\n')) {
    if (!line.contains('__test-runner-holder') || !line.contains(stateRoot)) {
      continue;
    }
    return int.tryParse(line.trim().split(RegExp(r'\s+')).first);
  }
  return null;
}

/// Waits for any status document in [state] under [stateRoot].
Future<Map<String, dynamic>> waitForRunnerStatus(
  String stateRoot,
  String state,
) async {
  final active = Directory(p.join(stateRoot, 'active'));
  final deadline = DateTime.now().add(const Duration(seconds: 30));
  while (DateTime.now().isBefore(deadline)) {
    if (await active.exists()) {
      for (final entity in active.listSync()) {
        if (entity is! File || !entity.path.endsWith('.status.json')) continue;
        try {
          final decoded = jsonDecode(entity.readAsStringSync());
          if (decoded is Map<String, dynamic> && decoded['state'] == state) {
            return decoded;
          }
        } on Object {
          // The status file may be between two atomic writes.
        }
      }
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  throw StateError('timed out waiting for runner status $state');
}
