import 'dart:convert';

import 'package:mcp_client/mcp_client.dart';

import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/core/utils/turn_stage_trace.dart';

import 'mcp_runtime_support.dart';
import 'mcp_server_config.dart';

/// One connector's resolved listing inside a discovery pass.
final class _ResolvedListing {
  const _ResolvedListing({
    required this.entry,
    required this.cached,
    required this.shared,
    required this.duration,
  });

  final McpServerToolSpecsCacheEntry entry;

  /// The answer came straight from the cache.
  final bool cached;

  /// The request joined one already running for the same configuration.
  final bool shared;

  /// This connector's own measured time, never the slowest connector's.
  final Duration? duration;
}

/// Resolves one turn's MCP tool specs from the enabled connectors.
///
/// Owns the per-connector specs cache: an entry is keyed by that connector's
/// own configuration fingerprint, not by the workspace that resolved it, so
/// every workspace sharing an effective configuration shares one answer while
/// a different configuration (a draft test, a stale edit, a workspace
/// override) never serves another workspace's tools. Connectors that miss are
/// listed at the same time and one configuration's running request is shared
/// by every concurrent caller. Also owns the `mcp_server`/`discovery_mcp`
/// trace stages the runtime reports for the discovery pass.
final class McpToolSpecsListing {
  McpToolSpecsListing({
    required this.listServers,
    required this.listTools,
    required this.closeConnection,
  });

  /// Reads the effective connector configuration for a workspace path.
  final Future<List<McpServerConfig>> Function(String? workspacePath)
  listServers;

  /// Connects (or reuses) one connector and returns its discovered tools.
  final Future<List<Tool>> Function(McpServerConfig server) listTools;

  /// Closes the live session for one connector name.
  final Future<void> Function(String serverName) closeConnection;

  // Cached tool specs per connector name and configuration fingerprint. A
  // workspace only resolves the configuration; the answer belongs to it.
  final Map<String, Map<String, McpServerToolSpecsCacheEntry>> _specsCache = {};

  // Listings currently running, so concurrent misses for one configuration
  // (two turns, or a turn and the warm-up) share a single request.
  final Map<String, Map<String, Future<McpServerToolSpecsCacheEntry>>>
  _inFlight = {};

  // Raised when a connector's answer is invalidated (revocation, deletion,
  // teardown): a listing that was already running must not write its tools or
  // its failure back afterwards, and must not touch the new session.
  final Map<String, int> _fences = {};

  int _fence(String nameKey) => _fences[nameKey] ?? 0;

  void _raiseFence(String nameKey) => _fences[nameKey] = _fence(nameKey) + 1;

  Future<List<LocalToolSpec>> list({String? workspacePath}) async {
    final trace = TurnStageTrace.current;
    final watch = trace?.begin();
    final servers = await listServers(workspacePath);
    final enabledServers = servers
        .where((server) => server.enabled)
        .toList(growable: false);

    // Every miss starts at once; the answers are assembled below in the
    // configured order, never in completion order.
    final resolved = List<_ResolvedListing?>.filled(
      enabledServers.length,
      null,
    );
    final pending = <Future<void>>[];
    for (var index = 0; index < enabledServers.length; index++) {
      final server = enabledServers[index];
      final serverWatch = trace?.begin();
      final cached = _cachedEntry(server);
      if (cached != null) {
        resolved[index] = _ResolvedListing(
          entry: cached,
          cached: true,
          shared: false,
          duration: serverWatch?.finish(),
        );
        continue;
      }
      final shared = _inFlightEntry(server) != null;
      final position = index;
      pending.add(
        _listOnce(server, cacheFailure: true).then((entry) {
          resolved[position] = _ResolvedListing(
            entry: entry,
            cached: false,
            shared: shared,
            duration: serverWatch?.finish(),
          );
        }),
      );
    }
    await Future.wait(pending);

    final specs = <LocalToolSpec>[];
    var cacheHits = 0;
    var sharedCount = 0;
    var errorCount = 0;
    for (var index = 0; index < enabledServers.length; index++) {
      final listing = resolved[index]!;
      final entry = listing.entry;
      specs.addAll(entry.specs);
      if (listing.cached) {
        cacheHits++;
        trace?.stage(
          'mcp_server',
          duration: listing.duration,
          fields: {
            'index': index,
            'result': TurnStageToken.ok,
            'cache': TurnStageToken.hit,
            'tools': entry.specs.length,
          },
        );
        continue;
      }
      if (listing.shared) sharedCount++;
      if (entry.failed) {
        // The failure is answered from this connector's own cache entry only:
        // another connector's tools stay in the pass.
        errorCount++;
        trace?.stage(
          'mcp_server',
          duration: listing.duration,
          fields: {
            'index': index,
            'result': TurnStageToken.error,
            'tools': 0,
          },
        );
        continue;
      }
      trace?.stage(
        'mcp_server',
        duration: listing.duration,
        fields: {
          'index': index,
          'result': TurnStageToken.ok,
          'connection': listing.shared
              ? TurnStageToken.reuse
              : TurnStageToken.connect,
          'tools': entry.specs.length,
          if (listing.shared) 'shared': true,
        },
      );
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
        'shared': sharedCount,
        // Retained marker field: the listing owns no session teardown, because
        // the connection pool is process-wide and keyed by connector name.
        'disconnected': 0,
      },
    );
    return List<LocalToolSpec>.unmodifiable(specs);
  }

  /// Starts the listing for [workspacePath] without waiting for it.
  ///
  /// Only enabled connectors are opened, and only answers are recorded: a
  /// failure at startup must not become the connector's cached answer and
  /// suppress the first turn's retry. A request already running is joined, so
  /// the first message after a restart finds the answer or waits on the same
  /// request. [attempted] is one warm-up pass's set of name+configuration keys:
  /// a scope never pays twice for a connector another scope already tried in
  /// the same pass, failed ones included. Never throws.
  Future<void> warmUp({String? workspacePath, Set<String>? attempted}) async {
    try {
      final servers = await listServers(workspacePath);
      await Future.wait([
        for (final server in servers)
          if (server.enabled &&
              _cachedEntry(server) == null &&
              (attempted == null || attempted.add(_requestKey(server))))
            _listOnce(server, cacheFailure: false),
      ]);
    } catch (_) {
      // Opportunistic: the first turn lists whatever is still missing.
    }
  }

  /// Resolves one connector, joining a request already running for it.
  Future<McpServerToolSpecsCacheEntry> _listOnce(
    McpServerConfig server, {
    required bool cacheFailure,
  }) {
    final nameKey = _nameKey(server.name);
    final fingerprint = _fingerprint(server);
    final running = _inFlight[nameKey]?[fingerprint];
    if (running != null) return running;
    final future = _listAndStore(
      server,
      fingerprint: fingerprint,
      cacheFailure: cacheFailure,
      fence: _fence(nameKey),
    );
    (_inFlight[nameKey] ??= {})[fingerprint] = future;
    return future.whenComplete(() {
      final scope = _inFlight[nameKey];
      if (scope == null || !identical(scope[fingerprint], future)) return;
      scope.remove(fingerprint);
      if (scope.isEmpty) _inFlight.remove(nameKey);
    });
  }

  /// Lists one connector and records the outcome under its configuration.
  ///
  /// A connector error is contained here: the failed session is closed, the
  /// failure is cached for this configuration only, and the entry is returned
  /// instead of throwing, so a parallel sibling never fails with it. A listing
  /// fenced by a revocation or deletion returns no tools and writes nothing.
  Future<McpServerToolSpecsCacheEntry> _listAndStore(
    McpServerConfig server, {
    required String fingerprint,
    required bool cacheFailure,
    required int fence,
  }) async {
    final nameKey = _nameKey(server.name);
    bool stillCurrent() => _fence(nameKey) == fence;
    try {
      final tools = await listTools(server);
      if (!stillCurrent()) return _withheldEntry(fingerprint);
      final entry = McpServerToolSpecsCacheEntry(
        fingerprint: fingerprint,
        specs: List<LocalToolSpec>.unmodifiable(
          mcpToolSpecsForServer(server, tools),
        ),
      );
      _store(server.name, fingerprint, entry);
      return entry;
    } catch (_) {
      // A connector revoked while its request ran owns no session to close and
      // no failure to record: the revocation already closed it, and the next
      // turn starts a real attempt instead of reading a stale failure.
      if (!stillCurrent()) return _withheldEntry(fingerprint);
      // If query fails, mark the connection as dead, close it, and continue
      // to not block others.
      await closeConnection(server.name);
      final entry = McpServerToolSpecsCacheEntry(
        fingerprint: fingerprint,
        specs: const [],
        failed: true,
      );
      if (cacheFailure) _store(server.name, fingerprint, entry);
      return entry;
    }
  }

  /// The answer of a listing whose connector was invalidated while it ran.
  ///
  /// It is reported as an error for this turn and never stored.
  McpServerToolSpecsCacheEntry _withheldEntry(String fingerprint) =>
      McpServerToolSpecsCacheEntry(
        fingerprint: fingerprint,
        specs: const [],
        failed: true,
      );

  void _store(
    String serverName,
    String fingerprint,
    McpServerToolSpecsCacheEntry entry,
  ) {
    (_specsCache[_nameKey(serverName)] ??= {})[fingerprint] = entry;
  }

  McpServerToolSpecsCacheEntry? _cachedEntry(McpServerConfig server) =>
      _specsCache[_nameKey(server.name)]?[_fingerprint(server)];

  Future<McpServerToolSpecsCacheEntry>? _inFlightEntry(
    McpServerConfig server,
  ) => _inFlight[_nameKey(server.name)]?[_fingerprint(server)];

  /// The tool specs already discovered for [server] under its configuration.
  ///
  /// Returns `null` when this connector has no usable cached answer (never
  /// discovered, its last discovery failed, or the entry was recorded for a
  /// different configuration such as a draft test or a stale edit). Reading
  /// the cache never connects: a settings read must stay side-effect free, so
  /// an unknown connector is reported as unknown and the caller asks the lazy
  /// inspection path instead. The answer is not workspace-scoped: any
  /// workspace that resolves the same effective configuration is served.
  List<LocalToolSpec>? cachedFor(McpServerConfig server) {
    final entry = _cachedEntry(server);
    if (entry == null || entry.failed) return null;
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
      if (_nameKey(candidate.name) == _nameKey(server.name)) {
        effective = candidate;
        break;
      }
    }
    if (effective == null || _fingerprint(effective) != _fingerprint(server)) {
      return;
    }
    _store(
      server.name,
      _fingerprint(server),
      McpServerToolSpecsCacheEntry(
        fingerprint: _fingerprint(server),
        specs: List<LocalToolSpec>.unmodifiable(
          mcpToolSpecsForServer(server, tools),
        ),
      ),
    );
  }

  /// The fence generation of [serverName], raised when its listings are
  /// invalidated; a listing that sees a different value must not retry.
  int fenceFor(String serverName) => _fence(_nameKey(serverName));

  /// Fences a listing already running for [serverName] without dropping the
  /// cached answers.
  ///
  /// A connector whose configuration changed while a listing was in flight
  /// keeps the answers recorded for its other configurations, but the running
  /// one must not write its result back under the old configuration.
  void fenceServer(String serverName) => _raiseFence(_nameKey(serverName));

  /// Drops the cached specs and the running request of one connector under
  /// every configuration.
  ///
  /// Revocation and deletion use this so the tools a connector contributed
  /// leave the model-facing catalog immediately in every workspace; every
  /// other connector's cached offering stays intact. A listing already running
  /// is fenced: it returns no tools and writes nothing back.
  void forgetServer(String serverName) {
    final key = _nameKey(serverName);
    _raiseFence(key);
    _specsCache.remove(key);
    _inFlight.remove(key);
  }

  void clear() {
    for (final nameKey in _inFlight.keys) {
      _raiseFence(nameKey);
    }
    _specsCache.clear();
    _inFlight.clear();
  }

  String _requestKey(McpServerConfig server) =>
      '${_nameKey(server.name)}\u0000${_fingerprint(server)}';

  String _nameKey(String serverName) => serverName.trim().toLowerCase();

  String _fingerprint(McpServerConfig server) {
    return jsonEncode([server.toConfigJson()]);
  }
}
