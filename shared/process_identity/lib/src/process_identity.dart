import 'dart:convert';
import 'dart:io';

/// Whether [processId] names a live process.
///
/// Liveness only: it answers "is something there", never "is that something a
/// Sanad Agent". A pid can be reused by an unrelated process, so callers that
/// need an Agent owner use [isAgentProcessAlive]. A check that cannot run at
/// all (a missing `kill`/`tasklist`) reports "not alive", so an unverifiable
/// record fails closed.
bool isProcessAlive(int processId) {
  if (processId <= 0) return false;
  if (processId == pid) return true;
  try {
    if (Platform.isWindows) {
      final result = Process.runSync('tasklist', [
        '/FI',
        'PID eq $processId',
        '/FO',
        'CSV',
        '/NH',
      ]);
      final fields = result.stdout.toString().split(',');
      return result.exitCode == 0 &&
          fields.length > 1 &&
          fields[1].replaceAll('"', '').trim() == '$processId';
    }
    // POSIX: signal 0 performs the existence and permission checks without
    // delivering a signal. Dart exposes no signal-0 constant, so the `kill`
    // utility is used: exit 0 means the process exists for this user. A
    // non-zero exit also covers "exists but owned by another user", which a
    // daemon serving this Home cannot be.
    final result = Process.runSync('kill', ['-0', '$processId']);
    return result.exitCode == 0;
  } catch (_) {
    return false;
  }
}

/// Reads one process's start-time plus command identity.
///
/// Returns null when the process is gone, inaccessible, or the platform read
/// fails. POSIX output starts with the `LC_ALL=C` `lstart` fields followed by
/// the command line; Windows returns the CIM JSON with `CreationDate` and
/// `CommandLine`.
Future<String?> readProcessIdentity(int pid) async {
  if (pid <= 0) return null;
  if (Platform.isWindows) {
    final result = await Process.run('powershell', [
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      '(Get-CimInstance Win32_Process -Filter "ProcessId = $pid" | '
          'Select-Object CreationDate,CommandLine | ConvertTo-Json -Compress)',
    ]);
    final value = result.stdout.toString().trim();
    return result.exitCode == 0 && value.isNotEmpty ? value : null;
  }
  final result = await Process.run(
    'ps',
    ['-ww', '-p', '$pid', '-o', 'lstart=', '-o', 'command='],
    environment: const {'LC_ALL': 'C'},
  );
  final value = result.stdout.toString().trim();
  return result.exitCode == 0 && value.isNotEmpty ? value : null;
}

/// Extracts the command part of a [readProcessIdentity] string.
///
/// Returns null when the identity carries no readable command: null/empty
/// input, a malformed Windows CIM payload, or a Windows record whose
/// `CommandLine` is absent. A bare command without the POSIX `lstart` prefix is
/// accepted so callers can classify command strings directly.
String? processCommandFromIdentity(String? identity) {
  if (identity == null) return null;
  final trimmed = identity.trim();
  if (trimmed.isEmpty) return null;
  if (trimmed.startsWith('{')) {
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map) return null;
      final command = decoded['CommandLine'];
      if (command is! String) return null;
      final normalized = command.trim();
      return normalized.isEmpty ? null : normalized;
    } on FormatException {
      return null;
    }
  }
  final startPrefix = RegExp(
    r'^[A-Z][a-z]{2}\s+[A-Z][a-z]{2}\s+\d{1,2}\s+'
    r'\d{2}:\d{2}:\d{2}\s+\d{4}\s+(.*)$',
  ).firstMatch(trimmed);
  if (startPrefix == null) return trimmed;
  final command = startPrefix.group(1)!.trim();
  return command.isEmpty ? null : command;
}

const Set<String> _agentDaemonRoles = <String>{'daemon', 'start'};
const Set<String> _dartSourceLaunchers = <String>{
  'dart',
  'dart.exe',
  'dartvm',
  'dartvm.exe',
  'flutter',
  'flutter.bat',
  'fvm',
  'fvm.bat',
};

/// Whether [identity] describes a Sanad Agent runtime process.
///
/// All in-use forms are accepted: source runs (`dart run`/`flutter run`/
/// `sanad-dev` launching `bin/sanad_agent.dart` with the daemon role, or
/// `bin/daemon.dart`) and compiled binaries (`sanad`, `sanad-<sha>`, release
/// names, and the app's bundled Agent under an app bundle) carrying the
/// daemon/start role. Returns false when the identity or its command is
/// unreadable; callers that cannot read a command at all must keep their
/// existing live answer instead of treating the record as stale.
bool isAgentRuntimeCommand(String? identity) {
  final command = processCommandFromIdentity(identity);
  if (command == null) return false;
  final tokens = _splitCommand(command);
  if (tokens.isEmpty) return false;
  final lowerTokens = tokens
      .map((token) => token.toLowerCase())
      .toList(growable: false);
  final hasDaemonRole = lowerTokens.any(_agentDaemonRoles.contains);

  final scriptNames = tokens
      .map((token) => _basename(_normalizeSeparators(token)).toLowerCase())
      .toSet();
  if (scriptNames.contains('sanad_agent.dart')) return hasDaemonRole;
  final hasDaemonEntry = tokens.any((token) {
    final path = _normalizeSeparators(token).toLowerCase();
    return path == 'bin/daemon.dart' || path.endsWith('/bin/daemon.dart');
  });
  if (hasDaemonEntry &&
      lowerTokens.any(
        (token) => _dartSourceLaunchers.contains(_basename(token)),
      )) {
    return true;
  }
  if (!hasDaemonRole) return false;
  final executable = _normalizeSeparators(tokens.first).toLowerCase();
  return _isCompiledAgentExecutable(executable);
}

/// Whether [processId] is alive and has a Sanad Agent runtime command.
///
/// A live process whose command cannot be read at all stays live: a false
/// stale record would let a second Agent start on the same Home, which is
/// worse than a wait. A busy or slow Agent is never read as stale because this
/// only reads its OS command line and never probes its HTTP endpoint.
Future<bool> isAgentProcessAlive(
  int processId, {
  Future<bool> Function(int processId)? isAlive,
  Future<String?> Function(int processId)? readIdentity,
}) async {
  if (processId <= 0) return false;
  final aliveCheck = isAlive ?? (id) async => isProcessAlive(id);
  final alive = await aliveCheck(processId);
  if (!alive) return false;
  final identityReader = readIdentity ?? readProcessIdentity;
  String? identity;
  try {
    identity = await identityReader(processId);
  } on Object {
    identity = null;
  }
  if (identity == null) return true;
  if (processCommandFromIdentity(identity) == null) return true;
  return isAgentRuntimeCommand(identity);
}

String _normalizeSeparators(String value) => value.replaceAll('\\', '/');

String _basename(String path) {
  final normalized = _normalizeSeparators(path);
  final slash = normalized.lastIndexOf('/');
  return slash == -1 ? normalized : normalized.substring(slash + 1);
}

bool _isCompiledAgentExecutable(String executable) {
  final name = _basename(executable);
  if (name.isEmpty) return false;
  if (name == 'sanad' || name == 'sanad.exe') return true;
  if (name.startsWith('sanad-') || name.startsWith('sanad_')) {
    return !name.contains('client') && !name.contains('dev');
  }
  // `sanad-dev cli agent` launches the cached native build of
  // `agent/bin/sanad_agent.dart` from `<worktree>/.sanad-dev/bin/<sha>/`.
  if ((name == 'agent' || name == 'agent.exe') &&
      executable.contains('/.sanad-dev/bin/')) {
    return true;
  }
  if (name.startsWith('sanadagent') ||
      name.startsWith('sanad-agent') ||
      name.startsWith('sanad_agent')) {
    return true;
  }
  // The app bundles its Agent inside a macOS app bundle whose name identifies
  // Sanad; the executable itself may be named agent or SanadAgent.
  return executable.contains('.app/contents/') &&
      (executable.contains('sanad') || name.contains('agent'));
}

List<String> _splitCommand(String command) {
  final tokens = <String>[];
  final buffer = StringBuffer();
  String? quote;
  void flush() {
    if (buffer.isEmpty) return;
    tokens.add(buffer.toString());
    buffer.clear();
  }

  for (final rune in command.runes) {
    final character = String.fromCharCode(rune);
    if (quote != null) {
      if (character == quote) {
        quote = null;
      } else {
        buffer.write(character);
      }
      continue;
    }
    if (character == '"' || character == "'") {
      quote = character;
      continue;
    }
    if (character.trim().isEmpty) {
      flush();
      continue;
    }
    buffer.write(character);
  }
  flush();
  return tokens;
}
