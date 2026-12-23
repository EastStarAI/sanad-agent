import 'dart:convert';

import 'package:mcp_client/mcp_client.dart';

import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/core/utils/turn_stage_trace.dart';

import 'mcp_runtime_support.dart';
import 'mcp_server_config.dart';

/// Resolves one turn's MCP tool specs from the enabled connectors.
///
/// Owns the per-connector specs cache: an entry is keyed by that connector's
/// own configuration fingerprint, so one connector's change or failure never
/// withdraws another connected connector's offering. Also owns the
/// `mcp_server`/`discovery_mcp` trace stages the runtime reports for the
/// discovery pass.
final class McpToolSpecsListing {
  McpToolSpecsListing({
    required this.listServers,
    required this.listTools,
    required this.closeConnection,
    required this.activeServerNames,
  });

  /// Reads the effective connector configuration for a workspace path.
  final Future<List<McpServerConfig>> Function(String? workspacePath)
  listServers;

  /// Connects (or reuses) one connector and returns its discovered tools.
  final Future<List<Tool>> Function(McpServerConfig server) listTools;

  /// Closes the live session for one connector name.
  final Future<void> Function(String serverName) closeConnection;

  /// The connector names that currently hold a live session.
  final Iterable<String> Function() activeServerNames;

  // Cached tool specs per workspace and connector, keyed by that connector's
  // own configuration fingerprint so one connector's change or failure never
  // withdraws another connected connector's offering.
  final Map<String, Map<String, McpServerToolSpecsCacheEntry>> _specsCache = {};

  Future<List<LocalToolSpec>> list({String? workspacePath}) async {
    final trace = TurnStageTrace.current;
    final watch = trace?.begin();
    final workspaceKey = workspacePath ?? 'global';
    final servers = await listServers(workspacePath);
    final enabledServers = servers.where((s) => s.enabled).toList();

    // Clean up connections for servers that are no longer enabled or present
    final enabledNames = enabledServers
        .map((s) => s.name.trim().toLowerCase())
        .toSet();
    final namesToDisconnect = activeServerNames()
        .where((name) => !enabledNames.contains(name.trim().toLowerCase()))
        .toList();
    for (final name in namesToDisconnect) {
      await closeConnection(name);
    }

    final cache = _specsCache.putIfAbsent(workspaceKey, () => {});
    cache.removeWhere((name, _) => !enabledNames.contains(name));
    final specs = <LocalToolSpec>[];
    var cacheHits = 0;
    var errorCount = 0;
    for (var index = 0; index < enabledServers.length; index++) {
      final server = enabledServers[index];
      final cacheKey = server.name.trim().toLowerCase();
      final fingerprint = _fingerprint(server);
      final serverWatch = trace?.begin();
      final cached = cache[cacheKey];
      if (cached != null && cached.fingerprint == fingerprint) {
        specs.addAll(cached.specs);
        cacheHits++;
        trace?.stage(
          'mcp_server',
          watch: serverWatch,
          fields: {
            'index': index,
            'result': TurnStageToken.ok,
            'cache': TurnStageToken.hit,
            'tools': cached.specs.length,
          },
        );
        continue;
      }
      try {
        final tools = await listTools(server);
        final serverSpecs = mcpToolSpecsForServer(server, tools);
        cache[cacheKey] = McpServerToolSpecsCacheEntry(
          fingerprint: fingerprint,
          specs: List<LocalToolSpec>.unmodifiable(serverSpecs),
        );
        specs.addAll(serverSpecs);
        trace?.stage(
          'mcp_server',
          watch: serverWatch,
          fields: {
            'index': index,
            'result': TurnStageToken.ok,
            'connection': TurnStageToken.connect,
            'tools': serverSpecs.length,
          },
        );
      } catch (error) {
        // If query fails, mark the connection as dead, close it, and continue
        // to not block others. The failure is cached for this connector only,
        // so one connector's outage never withdraws another's tools.
        errorCount++;
        await closeConnection(server.name);
        cache[cacheKey] = McpServerToolSpecsCacheEntry(
          fingerprint: fingerprint,
          specs: const [],
          failed: true,
        );
        trace?.stage(
          'mcp_server',
          watch: serverWatch,
          fields: {
            'index': index,
            'result': TurnStageToken.error,
            'tools': 0,
          },
        );
      }
    }

    trace?.stage(
      'discovery_mcp',
      watch: watch,
      fields: {
        'cache': cacheHits == enabledServers.length
            ? TurnStageToken.hit
            : TurnStageToken.miss,
        'servers': enabledServers.length,
        'specs': specs.length,
        'errors': errorCount,
        'disconnected': namesToDisconnect.length,
      },
    );
    return List<LocalToolSpec>.unmodifiable(specs);
  }

  /// The tool specs already discovered for [server] in [workspacePath].
  ///
  /// Returns `null` when this connector has no usable cached answer (never
  /// discovered here, its last discovery failed, or the entry was recorded for
  /// a different configuration such as a draft test or a stale edit). Reading
  /// the cache never connects: a settings read must stay side-effect free, so
  /// an unknown connector is reported as unknown and the caller asks the lazy
  /// inspection path instead.
  List<LocalToolSpec>? cachedFor(
    McpServerConfig server, {
    String? workspacePath,
  }) {
    final cache = _specsCache[workspacePath ?? 'global'];
    final entry = cache?[server.name.trim().toLowerCase()];
    if (entry == null || entry.failed) return null;
    if (entry.fingerprint != _fingerprint(server)) return null;
    return entry.specs;
  }

  /// Records the tools one successful inspection listed, so the next settings
  /// read serves them from the cache without opening a connection.
  ///
  /// Only an inspection of the connector's current effective configuration is
  /// recorded: a draft test or a stale edit must never replace the tools the
  /// settings read serves. A configuration change makes the entry unservable
  /// through the fingerprint until a new listing refreshes it.
  Future<void> record(
    McpServerConfig server,
    List<Tool> tools, {
    String? workspacePath,
  }) async {
    final List<McpServerConfig> servers;
    try {
      servers = await listServers(workspacePath);
    } catch (_) {
      return;
    }
    McpServerConfig? effective;
    for (final candidate in servers) {
      if (candidate.name.trim().toLowerCase() ==
          server.name.trim().toLowerCase()) {
        effective = candidate;
        break;
      }
    }
    if (effective == null || _fingerprint(effective) != _fingerprint(server)) {
      return;
    }
    final cache = _specsCache.putIfAbsent(workspacePath ?? 'global', () => {});
    cache[server.name.trim().toLowerCase()] = McpServerToolSpecsCacheEntry(
      fingerprint: _fingerprint(server),
      specs: List<LocalToolSpec>.unmodifiable(
        mcpToolSpecsForServer(server, tools),
      ),
    );
  }

  /// Drops the cached specs of one connector in every workspace.
  ///
  /// Revocation and deletion use this so the tools a connector contributed
  /// leave the model-facing catalog immediately; every other connector's
  /// cached offering stays intact.
  void forgetServer(String serverName) {
    final key = serverName.trim().toLowerCase();
    for (final workspace in _specsCache.values) {
      workspace.remove(key);
    }
  }

  void clear() => _specsCache.clear();

  String _fingerprint(McpServerConfig server) {
    return jsonEncode([server.toConfigJson()]);
  }
}
