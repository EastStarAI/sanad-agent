import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

/// A sleeping process whose command names `sanad`, as a running Agent's does.
///
/// An endpoint record counts as live only while its owner's command looks like
/// an Agent. The test runner's own command does so only by accident (the names
/// of the selected test files), so a record a separate CLI process reads must
/// name this process instead of the test's own `pid`.
class LiveAgentProcess {
  LiveAgentProcess._(this._process, this._linkRoot);

  final Process _process;
  final Directory? _linkRoot;

  int get pid => _process.pid;

  static Future<LiveAgentProcess> start() async {
    Directory? linkRoot;
    final Process process;
    if (Platform.isWindows) {
      process = await Process.start('powershell', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        'Start-Sleep 3600 # sanad',
      ]);
    } else {
      final located = Process.runSync('which', ['sleep']);
      final sleep = located.exitCode == 0
          ? (located.stdout as String).trim()
          : (Platform.isMacOS ? '/bin/sleep' : '/usr/bin/sleep');
      linkRoot = Directory.systemTemp.createTempSync('sanad-owner-');
      final link = p.join(linkRoot.path, 'sanad-sleep');
      Link(link).createSync(sleep);
      process = await Process.start(link, ['3600']);
    }
    unawaited(process.stdout.drain<void>());
    unawaited(process.stderr.drain<void>());
    return LiveAgentProcess._(process, linkRoot);
  }

  Future<void> stop() async {
    _process.kill(ProcessSignal.sigkill);
    await _process.exitCode.timeout(
      const Duration(seconds: 2),
      onTimeout: () => -1,
    );
    if (_linkRoot?.existsSync() ?? false) {
      _linkRoot!.deleteSync(recursive: true);
    }
  }
}
