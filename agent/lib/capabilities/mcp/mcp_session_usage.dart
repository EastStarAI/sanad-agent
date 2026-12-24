import 'package:logging/logging.dart';

import 'mcp_runtime_manager.dart';
import 'mcp_runtime_support.dart';
import 'mcp_server_config.dart';
import 'sanad_settings_store.dart';

/// Owns the session consequence of a connector mutation.
///
/// The connection pool is keyed by connector name and shared by every
/// workspace, so one workspace's change may not cut a session another
/// workspace still resolves. Whether a session is still used is answered from
/// the effective connector configurations themselves; no separate usage
/// counter is kept.
class McpSessionUsage {
  McpSessionUsage({
    required McpRuntimeManager runtimeManager,
    required String Function() getSanadHome,
    required Future<List<Map<String, dynamic>>> Function() readStoredWorkspaces,
  }) : _runtimeManager = runtimeManager,
       _getSanadHome = getSanadHome,
       _readStoredWorkspaces = readStoredWorkspaces;

  final McpRuntimeManager _runtimeManager;
  final String Function() _getSanadHome;
  final Future<List<Map<String, dynamic>>> Function() _readStoredWorkspaces;
  static final Logger _logger = Logger('McpSessionUsage');

  /// The session consequence of storing [after] over [before].
  ///
  /// A changed configuration fences a running listing; a connector that is off
  /// afterwards releases its session when no workspace resolves it any more.
  Future<void> apply({
    required McpServerConfig? before,
    required McpServerConfig after,
  }) async {
    if (before != null && isMcpConnectionConfigChanged(before, after)) {
      _runtimeManager.fenceToolSpecs(after.name);
    }
    if (!after.enabled) await releaseIfUnused(after.name);
  }

  /// Closes [serverName]'s session unless a registered workspace resolves it.
  Future<void> releaseIfUnused(String serverName) async {
    if (await _enabledInAnyWorkspace(serverName)) return;
    await _runtimeManager.forgetServer(serverName);
  }

  /// Whether any registered workspace resolves [serverName] enabled.
  ///
  /// An unreadable document answers `true`: a workspace that may still use the
  /// session is never cut.
  Future<bool> _enabledInAnyWorkspace(String serverName) async {
    final key = serverName.trim().toLowerCase();
    try {
      final settingsStore = SanadSettingsStore(
        homeDirectoryPath: _getSanadHome(),
      );
      for (final record in await _readStoredWorkspaces()) {
        final path = record['path']?.toString().trim() ?? '';
        if (path.isEmpty) continue;
        final servers = await settingsStore.readEffectiveMcpServers(
          workspacePath: path,
        );
        for (final server in servers) {
          if (server.name.trim().toLowerCase() == key && server.enabled) {
            return true;
          }
        }
      }
      return false;
    } catch (error) {
      _logger.warning(
        'Kept the MCP session: workspace connector documents could not be '
        'read (${error.runtimeType}).',
      );
      return true;
    }
  }
}
