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
      runCommand == null
      ? _runUiDriverActivationCommand(executable, arguments)
      : runCommand(executable, arguments).timeout(_uiDriverActivationTimeout);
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
  try {
    final script =
        'ObjC.import("AppKit"); '
        'const app = \$.NSRunningApplication.runningApplicationWithProcessIdentifier($appPid); '
        'app.isNil() ? false : app.activateWithOptions(3)';
    final result = await run('osascript', ['-l', 'JavaScript', '-e', script]);
    return result.exitCode == 0 && result.stdout.toString().trim() == 'true';
  } catch (_) {
    return false;
  }
}
