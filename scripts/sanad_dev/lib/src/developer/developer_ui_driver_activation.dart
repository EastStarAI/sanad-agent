part of '../../sanad_dev_cli.dart';

/// Single macOS app executable pid below [ownerPid] under [clientDirectory],
/// or null when none or several match.
int? uiDriverApplicationProcessId({
  required String psOutput,
  required int ownerPid,
  required String clientDirectory,
}) {
  final root = clientDirectory.endsWith('/')
      ? clientDirectory.substring(0, clientDirectory.length - 1)
      : clientDirectory;
  if (ownerPid <= 0 || root.isEmpty) return null;
  final prefix = '$root/build/macos/';
  final tree = <int, int>{};
  final commands = <int, String>{};
  final pattern = RegExp(r'^\s*(\d+)\s+(\d+)\s+(.+)$');
  for (final line in psOutput.split('\n')) {
    final match = pattern.firstMatch(line);
    if (match == null) continue;
    final pid = int.parse(match.group(1)!);
    tree[pid] = int.parse(match.group(2)!);
    commands[pid] = match.group(3)!.trim();
  }
  final matches = uiDriverDescendantPids(tree, ownerPid).where((pid) {
    final comm = commands[pid];
    return comm != null &&
        comm.startsWith(prefix) &&
        comm.contains('.app/Contents/MacOS/');
  }).toList();
  return matches.length == 1 ? matches.single : null;
}

const _uiDriverActivationTimeout = Duration(seconds: 3);

Future<ProcessResult> _runUiDriverActivationCommand(
  String executable,
  List<String> arguments,
) async {
  final child = await Process.start(executable, arguments);
  try {
    final (code, output, errors) = await (
      child.exitCode,
      systemEncoding.decoder.bind(child.stdout).join(),
      systemEncoding.decoder.bind(child.stderr).join(),
    ).wait.timeout(_uiDriverActivationTimeout);
    return ProcessResult(child.pid, code, output, errors);
  } on TimeoutException {
    // Do not let a timed-out osascript steal focus after dispatch.
    child.kill(ProcessSignal.sigkill);
    rethrow;
  }
}

Future<ProcessResult> Function(String, List<String>) _uiDriverCommandRunner(
  Future<ProcessResult> Function(String, List<String>)? runCommand,
) {
  if (runCommand == null) return _runUiDriverActivationCommand;
  return (executable, arguments) =>
      runCommand(executable, arguments).timeout(_uiDriverActivationTimeout);
}

/// Pid of the frontmost macOS application, or null when it cannot be read.
Future<int?> frontmostApplicationPid({
  bool? isMacOS,
  Future<ProcessResult> Function(String, List<String>)? runCommand,
}) async {
  if (!(isMacOS ?? Platform.isMacOS)) return null;
  final run = _uiDriverCommandRunner(runCommand);
  try {
    final result = await run('osascript', [
      '-l',
      'JavaScript',
      '-e',
      'ObjC.import("AppKit"); '
          'const app = \$.NSWorkspace.sharedWorkspace.frontmostApplication; '
          'app.isNil() ? -1 : app.processIdentifier',
    ]);
    if (result.exitCode != 0) return null;
    final pid = int.tryParse(result.stdout.toString().trim());
    return pid == null || pid <= 0 ? null : pid;
  } catch (_) {
    return null;
  }
}

/// Activates one macOS application pid through AppKit.
///
/// Returns false when the pid is gone or the activation is refused. No
/// Accessibility or Automation prompt is involved.
Future<bool> activateApplicationPid(
  int pid, {
  bool? isMacOS,
  Future<ProcessResult> Function(String, List<String>)? runCommand,
}) async {
  if (!(isMacOS ?? Platform.isMacOS) || pid <= 0) return false;
  final run = _uiDriverCommandRunner(runCommand);
  try {
    final script =
        'ObjC.import("AppKit"); '
        'const app = \$.NSRunningApplication.runningApplicationWithProcessIdentifier($pid); '
        'app.isNil() ? false : app.activateWithOptions(3)';
    final result = await run('osascript', ['-l', 'JavaScript', '-e', script]);
    return result.exitCode == 0 && result.stdout.toString().trim() == 'true';
  } catch (_) {
    return false;
  }
}

/// Pid of the first application behind [frontPid] in macOS's front-to-back
/// window order, or null when it cannot be known.
///
/// [windowList] is one `owner pid:owner name` line per on-screen layer-0
/// window, front first, as [readApplicationBehindPid] obtains it.
int? applicationBehindPid({required String windowList, required int frontPid}) {
  final pids = <int>[];
  for (final line in windowList.split('\n')) {
    final pid = int.tryParse(line.split(':').first.trim());
    if (pid != null && pid > 0) pids.add(pid);
  }
  final index = pids.lastIndexOf(frontPid);
  if (index < 0) return null;
  for (var next = index + 1; next < pids.length; next++) {
    if (pids[next] != frontPid) return pids[next];
  }
  return null;
}

const String _frontToBackWindowOrderScript =
    'ObjC.import("CoreGraphics"); '
    'const options = \$.kCGWindowListOptionOnScreenOnly | '
    '\$.kCGWindowListExcludeDesktopElements; '
    'const ref = \$.CGWindowListCopyWindowInfo(options, \$.kCGNullWindowID); '
    'const windows = ObjC.deepUnwrap(ObjC.castRefToObject(ref)); '
    'windows.filter(w => w.kCGWindowLayer === 0)'
    '.map(w => w.kCGWindowOwnerPID + ":" + w.kCGWindowOwnerName)'
    '.join("\\n")';

/// Reads the application directly behind [frontPid] with one AppKit window
/// order read, or null when the order cannot be read.
Future<int?> readApplicationBehindPid(
  int frontPid, {
  bool? isMacOS,
  Future<ProcessResult> Function(String, List<String>)? runCommand,
}) async {
  if (!(isMacOS ?? Platform.isMacOS) || frontPid <= 0) return null;
  final run = _uiDriverCommandRunner(runCommand);
  try {
    final result = await run('osascript', [
      '-l',
      'JavaScript',
      '-e',
      _frontToBackWindowOrderScript,
    ]);
    if (result.exitCode != 0) return null;
    return applicationBehindPid(
      windowList: result.stdout.toString(),
      frontPid: frontPid,
    );
  } catch (_) {
    return null;
  }
}

/// Gives the front back to the application directly behind the Client once.
///
/// Waits at most [window] for [clientPid] to be frontmost, then activates the
/// application macOS reports immediately behind it and returns that pid.
/// Returns null without activating anything when the Client never came
/// forward or the application behind it cannot be known.
Future<int?> restoreApplicationBehindClient({
  required int clientPid,
  Duration window = const Duration(seconds: 10),
  Duration interval = const Duration(milliseconds: 500),
  Future<int?> Function()? readFrontmostPid,
  Future<int?> Function(int frontPid)? readBehindPid,
  Future<bool> Function(int pid)? activatePid,
}) async {
  if (clientPid <= 0) return null;
  final readFront = readFrontmostPid ?? frontmostApplicationPid;
  final readBehind = readBehindPid ?? readApplicationBehindPid;
  final activate = activatePid ?? activateApplicationPid;
  final deadline = DateTime.now().add(window);
  while (true) {
    if (await readFront() == clientPid) {
      final behind = await readBehind(clientPid);
      if (behind == null || behind <= 0 || behind == clientPid) return null;
      return await activate(behind) ? behind : null;
    }
    if (!DateTime.now().isBefore(deadline)) return null;
    await Future<void>.delayed(interval);
  }
}

/// Brings the owning Client window to the front before an action is dispatched.
///
/// Activates the exact macOS application pid via AppKit so no Accessibility or
/// Automation prompt appears and sibling Sanad bundles are left untouched.
Future<bool> activateUiDriverOwnerWindow({
  required int? pid,
  required String? clientDirectory,
  bool? isMacOS,
  Future<ProcessResult> Function(String, List<String>)? runCommand,
}) async {
  if (!(isMacOS ?? Platform.isMacOS) ||
      pid == null ||
      pid <= 0 ||
      clientDirectory == null ||
      clientDirectory.isEmpty) {
    return false;
  }
  Future<ProcessResult> run(String executable, List<String> arguments) =>
      _uiDriverCommandRunner(runCommand)(executable, arguments);
  final int? appPid;
  try {
    final ps = await run('ps', ['-ww', '-axo', 'pid=,ppid=,comm=']);
    if (ps.exitCode != 0) return false;
    appPid = uiDriverApplicationProcessId(
      psOutput: ps.stdout.toString(),
      ownerPid: pid,
      clientDirectory: clientDirectory,
    );
  } catch (_) {
    return false;
  }
  if (appPid == null) return false;
  return activateApplicationPid(appPid, isMacOS: true, runCommand: runCommand);
}
