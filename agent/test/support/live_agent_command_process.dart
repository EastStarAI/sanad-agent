import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

/// A real, running process whose command line is a Sanad Agent runtime.
///
/// Discovery now requires the recorded owner PID to name a live process whose
/// command is a Sanad Agent. Tests that need a record which is *not* stale use
/// this process instead of the test runner's own PID, because the test runner
/// is a live unrelated process.
class LiveAgentCommandProcess {
  LiveAgentCommandProcess._(this._process, this._directory);

  final Process _process;
  final Directory _directory;
  bool _stopped = false;

  int get pid => _process.pid;

  static Future<LiveAgentCommandProcess> start() async {
    final directory = await Directory.systemTemp.createTemp(
      'sanad-live-agent-command-',
    );
    final script = File(p.join(directory.path, 'bin', 'sanad_agent.dart'));
    await script.parent.create(recursive: true);
    await script.writeAsString(
      "import 'dart:async';\n"
      '\n'
      'Future<void> main(List<String> args) async {\n'
      '  await Future<void>.delayed(const Duration(minutes: 30));\n'
      '}\n',
    );
    final isolatedHome = Directory(p.join(directory.path, 'sanad-home'))
      ..createSync();
    final isolatedStateHome = Directory(
      p.join(directory.path, 'sanad-state'),
    )..createSync();
    final process = await Process.start(
      Platform.resolvedExecutable,
      [script.path, 'daemon'],
      workingDirectory: directory.path,
      environment: {
        'SANAD_HOME': isolatedHome.path,
        'SANAD_STATE_HOME': isolatedStateHome.path,
      },
    );
    unawaited(process.stdout.drain<void>());
    unawaited(process.stderr.drain<void>());
    return LiveAgentCommandProcess._(process, directory);
  }

  Future<void> stop() async {
    if (_stopped) return;
    _stopped = true;
    _process.kill(ProcessSignal.sigkill);
    await _process.exitCode.timeout(
      const Duration(seconds: 5),
      onTimeout: () => -1,
    );
    try {
      await _directory.delete(recursive: true);
    } on FileSystemException {
      // Best-effort cleanup of the temporary script directory.
    }
  }
}
