import 'dart:io';

import 'package:sanad_windows_path/windows_path.dart';

/// Operator variables a STDIO server may inherit. The child is spawned with
/// exactly this allowlist plus its own configured values; nothing else from
/// the daemon environment (credentials included) reaches it.
const _safeEnvironmentKeys = {
  'PATH',
  'HOME',
  'USER',
  'LOGNAME',
  'LANG',
  'TERM',
  'SHELL',
  'TMPDIR',
  'TZ',
  'HTTP_PROXY',
  'HTTPS_PROXY',
  'NO_PROXY',
  'ALL_PROXY',
  'SSL_CERT_FILE',
  'SSL_CERT_DIR',
  'NODE_EXTRA_CA_CERTS',
  'REQUESTS_CA_BUNDLE',
  // Windows processes cannot start reliably without these.
  'PATHEXT',
  'COMSPEC',
  'SYSTEMROOT',
  'SYSTEMDRIVE',
  'WINDIR',
  'TEMP',
  'TMP',
  'USERNAME',
  'USERPROFILE',
  'HOMEDRIVE',
  'HOMEPATH',
  'APPDATA',
  'LOCALAPPDATA',
  'PROGRAMDATA',
  'PROGRAMFILES',
  'PROGRAMFILES(X86)',
  'COMMONPROGRAMFILES',
  'NUMBER_OF_PROCESSORS',
  'PROCESSOR_ARCHITECTURE',
  'OS',
};

/// Builds the allowlisted environment used by MCP stdio children.
///
/// Public for focused boundary tests; callers should normally connect through
/// the runtime manager. Explicit server PATH configuration remains
/// authoritative.
Future<Map<String, String>> buildMcpSafeEnvironment({
  required WindowsSystemPath windowsSystemPath,
  Map<String, String>? userEnv,
  Map<String, String>? platformEnvironment,
}) async {
  final source = platformEnvironment ?? Platform.environment;
  var env = <String, String>{};
  for (final entry in source.entries) {
    final upper = entry.key.toUpperCase();
    if (_safeEnvironmentKeys.contains(upper) ||
        upper.startsWith('XDG_') ||
        upper.startsWith('LC_')) {
      env[entry.key] = entry.value;
    }
  }
  if (windowsSystemPath.isWindows) {
    final path = await windowsSystemPath.resolve(
      inheritedPathFromEnvironment(source),
    );
    env = replaceEnvironmentPath(env, path);
  }
  if (userEnv != null) {
    final configuredPath = inheritedPathFromEnvironment(userEnv);
    env.addAll(userEnv);
    if (configuredPath.isNotEmpty) {
      env = replaceEnvironmentPath(env, configuredPath);
    }
  }
  return env;
}
