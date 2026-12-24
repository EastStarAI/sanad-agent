import 'package:logging/logging.dart';

import 'mcp_runtime_manager.dart';
import 'mcp_runtime_support.dart';
import 'mcp_server_config.dart';
import 'sanad_settings_store.dart';

/// Owns the session consequence of a connector mutation.
///
/// The connection pool is keyed by connector name and shared by every scope,
/// so one scope's change may not cut a session another scope still resolves.
/// Whether a session is still used is answered from the effective connector
/// configurations themselves; no separate usage counter is kept.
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
  /// afterwards releases its session when nobody resolves it any more.
  Future<void> apply({
    required McpServerConfig? before,
    required McpServerConfig after,
  }) async {
    if (before != null && isMcpConnectionConfigChanged(before, after)) {
      _runtimeManager.fenceToolSpecs(after.name);
    }
    if (!after.enabled) await releaseIfUnused(after.name);
  }

  /// Closes [serverName]'s session unless another scope still resolves it.
  Future<void> releaseIfUnused(String serverName) async {
    if (await _enabledInAnyScope(serverName)) return;
    await _runtimeManager.forgetServer(serverName);
  }

  /// Whether any scope that can use [serverName] resolves it enabled.
  ///
  /// A conversation without a workspace resolves the device-level connector
  /// document, so that scope is one user beside every registered workspace.
  ///
  /// An unreadable document answers `true`: a scope that may still use the
  /// session is never cut.
  Future<bool> _enabledInAnyScope(String serverName) async {
    final key = serverName.trim().toLowerCase();
    bool resolves(McpServerConfig server) =>
        server.name.trim().toLowerCase() == key && server.enabled;
    try {
      final settingsStore = SanadSettingsStore(
        homeDirectoryPath: _getSanadHome(),
      );
      if ((await settingsStore.readEffectiveMcpServers()).any(resolves)) {
        return true;
      }
      for (final record in await _readStoredWorkspaces()) {
        final path = record['path']?.toString().trim() ?? '';
        if (path.isEmpty) continue;
        final servers = await settingsStore.readEffectiveMcpServers(
          workspacePath: path,
        );
        if (servers.any(resolves)) return true;
      }
      return false;
    } catch (error) {
      _logger.warning(
        'Kept the MCP session: connector documents could not be '
        'read (${error.runtimeType}).',
      );
      return true;
    }
  }
}
