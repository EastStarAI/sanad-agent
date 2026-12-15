import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:mcp_client/mcp_client.dart';

import 'package:sanad_agent/core/utils/turn_stage_trace.dart';
import 'no_elicitation_replay_http_client.dart';

import 'strict_stdio_client_transport.dart';
import 'package:sanad_windows_path/windows_path.dart';

import '../models/local_tool_spec.dart';
import '../permissions/workspace_policy.dart';
import '../permissions/workspace_policy_scope.dart';
import '../permissions/workspace_policy_store.dart';
import '../tools/base_tool.dart';
import 'mcp_call_timeout.dart';
import 'mcp_elicitation.dart';
import 'mcp_oauth_service.dart';
import 'mcp_server_config.dart';
import 'sanad_settings_store.dart';

typedef McpElicitationPresenter =
    Future<Map<String, dynamic>> Function({
      required String sessionId,
      required Map<String, dynamic> payload,
      required Duration? timeout,
    });

class McpRuntimeManager {
  McpRuntimeManager({
    SanadSettingsStore? settingsStore,
    McpOAuthService? oauthService,
    WindowsSystemPath? windowsSystemPath,
    McpElicitationPresenter? elicitationPresenter,
    Duration? elicitationTimeout,
    WorkspacePolicyStore? workspacePolicyStore,
    Duration? eraProbeTimeout,
    Duration? toolCallTimeout,
  }) : _settingsStore = settingsStore ?? const SanadSettingsStore(),
       _oauthService = oauthService ?? McpOAuthService(),
       _windowsSystemPath =
           windowsSystemPath ?? sharedWindowsSystemPathResolver,
       _ownsOAuthService = oauthService == null,
       _elicitationPresenter = elicitationPresenter,
       _elicitationTimeout = elicitationTimeout,
       _workspacePolicyStore = workspacePolicyStore ?? WorkspacePolicyStore(),
       _eraProbeTimeout = eraProbeTimeout ?? managedEraProbeTimeout,
       _toolCallTimeout = toolCallTimeout ?? managedToolCallTimeout;

  /// Largest wait for the `server/discover` era probe on one managed
  /// connection.
  ///
  /// `mcp_client` defaults this to 5 s on HTTP and 30 s on its own stdio
  /// transport; our strict stdio transport falls to the 5 s HTTP default.
  /// Two seconds leaves room for a responsive server (a local process start or
  /// one HTTP round trip) while bounding what a legacy server that ignores a
  /// pre-`initialize` request adds to every connection. Override per server
  /// with `McpServerConfig.protocolEra` when a server misbehaves.
  static const Duration managedEraProbeTimeout = Duration(seconds: 2);

  /// Longest a managed tool call may run without an elicitation wait.
  ///
  /// This bounds transport and server work only: while a presenter is waiting
  /// for the human's answer the countdown is suspended, so an approval or
  /// elicitation form is never bounded by this guard. The elicitation's own
  /// optional caller-configured timeout remains owned by
  /// [elicitationTimeout].
  static const Duration managedToolCallTimeout = Duration(seconds: 60);

  /// Largest part of an underlying failure cause exposed in a surfaced error.
  static const int maxSurfacedFailureCauseLength = 240;

  final SanadSettingsStore _settingsStore;
  final McpOAuthService _oauthService;
  final WindowsSystemPath _windowsSystemPath;
  final bool _ownsOAuthService;
  final McpElicitationPresenter? _elicitationPresenter;
  final Duration? _elicitationTimeout;
  final WorkspacePolicyStore _workspacePolicyStore;
  final Duration _eraProbeTimeout;
  final Duration _toolCallTimeout;
  final Map<String, DateTime> _refreshedOAuthExpiry = {};
  static final Logger _logger = Logger('McpRuntimeManager');

  // Only one tool call per server runs at a time, so a server-initiated
  // elicitation can never be routed to another session's active call.
  final Map<String, Future<void>> _serverExecutionTails = {};
  final Map<String, ToolContext?> _activeElicitationContexts = {};
  final Map<String, int> _elicitationRequestCounts = {};
  final Map<String, PausableTimeout> _activeCallTimeouts = {};

  bool get supportsElicitation => _elicitationPresenter != null;

  // Active persistent connection instances map: serverName -> client
  final Map<String, dynamic> _activeClients = {};

  // Config used to establish the active connections: serverName -> config
  final Map<String, McpServerConfig> _connectedConfigs = {};

  // Last concrete transport selected by a bounded inspection.
  McpTransportType? _lastConnectedTransport;

  // Cached tool specs: workspacePath (or 'global') -> specs list
  final Map<String, List<LocalToolSpec>> _specsCache = {};

  // Fingerprint of effective servers when cached: workspacePath (or 'global') -> fingerprint
  final Map<String, String> _specsCacheFingerprints = {};

  Future<List<McpServerConfig>> listServers({String? workspacePath}) async {
    return _settingsStore.readEffectiveMcpServers(workspacePath: workspacePath);
  }

  Future<List<LocalToolSpec>> listToolSpecs({String? workspacePath}) async {
    final trace = TurnStageTrace.current;
    final watch = trace?.begin();
    final workspaceKey = workspacePath ?? 'global';
    final servers = await listServers(workspacePath: workspacePath);
    final enabledServers = servers.where((s) => s.enabled).toList();

    // Generate a fingerprint of the enabled configurations
    final currentFingerprint = _calculateFingerprint(enabledServers);

    if (_specsCache.containsKey(workspaceKey) &&
        _specsCacheFingerprints[workspaceKey] == currentFingerprint) {
      // 0ms Latency Cache Hit!
      final cached = _specsCache[workspaceKey]!;
      trace?.stage(
        'discovery_mcp',
        watch: watch,
        fields: {
          'cache': TurnStageToken.hit,
          'servers': enabledServers.length,
          'specs': cached.length,
        },
      );
      return cached;
    }

    // Clean up connections for servers that are no longer enabled or present
    final enabledNames = enabledServers
        .map((s) => s.name.trim().toLowerCase())
        .toSet();
    final namesToDisconnect = _activeClients.keys
        .where((name) => !enabledNames.contains(name.trim().toLowerCase()))
        .toList();
    for (final name in namesToDisconnect) {
      await _closeConnection(name);
    }

    final specs = <LocalToolSpec>[];
    var errorCount = 0;
    for (var index = 0; index < enabledServers.length; index++) {
      final server = enabledServers[index];
      final priorClient = trace == null ? null : _activeClients[server.name];
      final serverWatch = trace?.begin();
      var addedTools = 0;
      var failed = false;
      var reused = false;
      try {
        final client = await _getOrConnectClient(server);
        reused = priorClient != null && identical(priorClient, client);
        final toolsDynamic = await (client as dynamic).listTools();
        final List<Tool> tools = (toolsDynamic as List).cast<Tool>().toList(
          growable: false,
        );

        for (final tool in tools) {
          if (!server.isToolSelected(tool.name)) {
            continue;
          }
          specs.add(
            LocalToolSpec(
              name: 'mcp__${server.name}__${tool.name}',
              displayName: tool.name,
              description: tool.description ?? '',
              inputSchema: Map<String, dynamic>.from(tool.inputSchema),
              source: {
                'type': 'mcp_server',
                'id': server.name,
                'original_name': tool.name,
              },
              category: 'mcp',
              workspaceRequired: false,
              approval: const {'mode': 'default', 'sensitive': true},
              execution: const {'target': 'local_runtime', 'timeout_ms': 60000},
              serverName: server.name,
            ),
          );
          addedTools++;
        }
      } catch (error) {
        // If query fails, mark the connection as dead, close it, and continue to not block others.
        failed = true;
        errorCount++;
        await _closeConnection(server.name);
      }
      trace?.stage(
        'mcp_server',
        watch: serverWatch,
        fields: {
          'index': index,
          'result': failed ? TurnStageToken.error : TurnStageToken.ok,
          'connection': reused ? TurnStageToken.reuse : TurnStageToken.connect,
          'tools': addedTools,
        },
      );
    }

    // Cache the resolved specs and update the fingerprint
    _specsCache[workspaceKey] = List<LocalToolSpec>.unmodifiable(specs);
    _specsCacheFingerprints[workspaceKey] = currentFingerprint;
    trace?.stage(
      'discovery_mcp',
      watch: watch,
      fields: {
        'cache': TurnStageToken.miss,
        'servers': enabledServers.length,
        'specs': specs.length,
        'errors': errorCount,
        'disconnected': namesToDisconnect.length,
      },
    );

    return specs;
  }

  Future<String> executeTool(
    String namespacedToolName,
    Map<String, dynamic> arguments, {
    String? workspacePath,
    ToolContext? context,
  }) async {
    final resolution = _resolveToolName(namespacedToolName);
    final serverName = resolution.serverName;
    final toolName = resolution.toolName;

    final servers = await listServers(workspacePath: workspacePath);
    final server = servers
        .where((candidate) => candidate.name == serverName)
        .firstOrNull;
    if (server == null) {
      throw StateError("MCP server '$serverName' not found.");
    }
    if (!server.enabled) {
      throw StateError("MCP server '$serverName' is disabled.");
    }
    if (!server.isToolSelected(toolName)) {
      throw StateError(
        "Tool '$toolName' is not selected for server '$serverName'.",
      );
    }

    return _serializeServerExecution(serverName, () async {
      dynamic client;
      try {
        client = await _getOrConnectClient(server);
      } catch (connectError) {
        throw StateError(
          _sanitizeError(
            "Failed to connect to MCP server '$serverName': $connectError",
          ),
        );
      }

      _elicitationRequestCounts[serverName] = 0;
      _activeElicitationContexts[serverName] = context;
      try {
        final dynamicClient = client as dynamic;
        final result = await _callWithinManagedTimeout(
          serverName,
          () => dynamicClient.callTool(toolName, arguments),
        );
        return _formatResult(result, toolName, serverName);
      } catch (executionError) {
        if ((_elicitationRequestCounts[serverName] ?? 0) > 0) {
          // A call that exchanged a user elicitation is never replayed
          // automatically: the user's decision belongs to this exact call,
          // and a non-idempotent action (such as sending a message) must not
          // run twice without a new explicit request. Keep the bounded,
          // sanitized underlying cause so a timeout, protocol error, transport
          // failure, and auth failure stay distinguishable to the operator.
          await _closeConnection(serverName);
          throw _postElicitationFailure(toolName, serverName, executionError);
        }
        // Self-healing: if the execution failed, the persistent socket might have closed.
        // Clean up the dead connection, reconnect, and try once more.
        await _closeConnection(serverName);
        try {
          final freshClient = await _getOrConnectClient(server);
          _elicitationRequestCounts[serverName] = 0;
          _activeElicitationContexts[serverName] = context;
          final dynamicClient = freshClient as dynamic;
          final result = await _callWithinManagedTimeout(
            serverName,
            () => dynamicClient.callTool(toolName, arguments),
          );
          return _formatResult(result, toolName, serverName);
        } catch (retryError) {
          if ((_elicitationRequestCounts[serverName] ?? 0) > 0) {
            await _closeConnection(serverName);
            throw _postElicitationFailure(toolName, serverName, retryError);
          }
          throw StateError(
            _sanitizeError(
              "Failed to execute tool '$toolName' on MCP server '$serverName' after retry: $retryError",
            ),
          );
        }
      } finally {
        _activeElicitationContexts.remove(serverName);
        _elicitationRequestCounts.remove(serverName);
        _activeCallTimeouts.remove(serverName);
      }
    });
  }

  /// Runs one `tools/call` under the managed tool-call budget.
  ///
  /// The budget is paused while an elicitation presenter waits for the human,
  /// so a long confirmation wait never consumes or expires the tool's own
  /// network allowance. An explicit `elicitationTimeout` still bounds the
  /// presenter wait itself inside [_resolveElicitationRequest].
  Future<dynamic> _callWithinManagedTimeout(
    String serverName,
    Future<dynamic> Function() call,
  ) async {
    final guard = PausableTimeout(_toolCallTimeout);
    _activeCallTimeouts[serverName] = guard;
    try {
      return await guard.run(call());
    } finally {
      if (identical(_activeCallTimeouts[serverName], guard)) {
        _activeCallTimeouts.remove(serverName);
      }
    }
  }

  /// The single not-retried error shape for any call that exchanged an
  /// elicitation, whether in the first attempt or the reconnect retry.
  StateError _postElicitationFailure(
    String toolName,
    String serverName,
    Object error,
  ) => StateError(
    "MCP tool '$toolName' on server '$serverName' failed after an "
    'elicitation request and was not retried automatically '
    '(${_describeFailureCause(error)}).',
  );

  /// Bounded, credential-sanitized description of an underlying failure.
  String _describeFailureCause(Object error) {
    // Never surface a server's arbitrary `data` payload: it can echo answer
    // values. Keep the runtime type, protocol code, and message only.
    final raw = error is McpError
        ? '${error.code != null ? '${error.code} ' : ''}${error.message}'
        : error.toString();
    final sanitized = _sanitizeError(
      raw,
    ).replaceAll(RegExp(r'\s+'), ' ').trim();
    return '${error.runtimeType}: ${_boundCauseText(sanitized)}';
  }

  String _boundCauseText(String value) {
    if (value.isEmpty) return '(no message)';
    if (value.length <= maxSurfacedFailureCauseLength) return value;
    final buffer = StringBuffer();
    final limit = maxSurfacedFailureCauseLength - 3;
    var length = 0;
    for (final rune in value.runes) {
      final runeLength = rune > 0xFFFF ? 2 : 1;
      if (length + runeLength > limit) break;
      buffer.writeCharCode(rune);
      length += runeLength;
    }
    return '${buffer.toString().trimRight()}...';
  }

  Future<T> _serializeServerExecution<T>(
    String serverName,
    Future<T> Function() action,
  ) {
    final previous = _serverExecutionTails[serverName] ?? Future<void>.value();
    final completer = Completer<T>();
    final tail = Completer<void>();
    final tailFuture = tail.future;
    _serverExecutionTails[serverName] = tailFuture;
    unawaited(
      previous.whenComplete(() async {
        try {
          completer.complete(await action());
        } catch (error, stackTrace) {
          completer.completeError(error, stackTrace);
        } finally {
          tail.complete();
          if (identical(_serverExecutionTails[serverName], tailFuture)) {
            _serverExecutionTails.remove(serverName);
          }
        }
      }),
    );
    return completer.future;
  }

  Future<
    ({
      bool success,
      String? error,
      List<Tool>? tools,
      McpTransportType? transport,
      String authState,
    })
  >
  verifyMcpConnection(
    McpServerConfig serverConfig, {
    Map<String, String>? resolvedHeaders,
    Map<String, String>? resolvedEnvironment,
  }) async {
    // Inspection always uses a fresh connection and may receive ephemeral
    // credentials that must never be persisted merely to test a draft.
    try {
      final result = await connectToClient(
        serverConfig,
        resolvedHeaders: resolvedHeaders,
        resolvedEnvironment: resolvedEnvironment,
      );
      if (result.client == null) {
        return (
          success: false,
          error: _sanitizeError(result.error),
          tools: null,
          transport: null,
          authState: _authStateForFailure(serverConfig, result.error),
        );
      }

      final client = result.client!;
      try {
        final toolsDynamic = await (client as dynamic).listTools();
        final tools = (toolsDynamic as List).cast<Tool>().toList(
          growable: false,
        );
        return (
          success: true,
          error: null,
          tools: tools,
          transport: _lastConnectedTransport ?? serverConfig.transport,
          authState: serverConfig.authType == McpAuthType.oauth
              ? 'approved'
              : 'not_required',
        );
      } catch (error) {
        return (
          success: false,
          error: _sanitizeError('Failed to list tools: $error'),
          tools: null,
          transport: _lastConnectedTransport,
          authState: _authStateForFailure(serverConfig, error),
        );
      } finally {
        await disconnectClient(client);
      }
    } catch (error) {
      return (
        success: false,
        error: _sanitizeError(error.toString()),
        tools: null,
        transport: _lastConnectedTransport,
        authState: _authStateForFailure(serverConfig, error),
      );
    }
  }

  Future<dynamic> _getOrConnectClient(McpServerConfig server) async {
    final name = server.name;
    final existingClient = _activeClients[name];
    final existingConfig = _connectedConfigs[name];

    if (existingClient != null && existingConfig != null) {
      if (!_isConfigChanged(existingConfig, server)) {
        return existingClient;
      }
      // Config changed (e.g. env vars, arguments, command or URL). Close old process first.
      await _closeConnection(name);
    }

    final connection = await connectToClient(server);
    if (connection.client == null) {
      throw StateError(
        _sanitizeError(
          connection.error ?? "Failed to connect to MCP server '$name'.",
        ),
      );
    }

    _activeClients[name] = connection.client!;
    _connectedConfigs[name] = server;
    return connection.client!;
  }

  bool _isConfigChanged(McpServerConfig oldConfig, McpServerConfig newConfig) {
    if (oldConfig.command != newConfig.command ||
        oldConfig.serverUrl != newConfig.serverUrl ||
        oldConfig.transport != newConfig.transport ||
        oldConfig.protocolEra != newConfig.protocolEra ||
        oldConfig.authType != newConfig.authType ||
        oldConfig.bearerTokenRef != newConfig.bearerTokenRef ||
        oldConfig.oauthAccessTokenRef != newConfig.oauthAccessTokenRef) {
      return true;
    }
    return jsonEncode(oldConfig.args) != jsonEncode(newConfig.args) ||
        jsonEncode(_encodableSecretArgs(oldConfig.secretArgs)) !=
            jsonEncode(_encodableSecretArgs(newConfig.secretArgs)) ||
        jsonEncode(oldConfig.env) != jsonEncode(newConfig.env) ||
        jsonEncode(oldConfig.secretEnv) != jsonEncode(newConfig.secretEnv) ||
        jsonEncode(oldConfig.headers) != jsonEncode(newConfig.headers) ||
        jsonEncode(oldConfig.secretHeaders) !=
            jsonEncode(newConfig.secretHeaders);
  }

  Map<String, String> _encodableSecretArgs(Map<int, String> values) => {
    for (final entry in values.entries) entry.key.toString(): entry.value,
  };

  Future<void> dispose() async {
    final serverNames = _activeClients.keys.toList(growable: false);
    for (final serverName in serverNames) {
      await _closeConnection(serverName);
    }
    _specsCache.clear();
    _specsCacheFingerprints.clear();
    _refreshedOAuthExpiry.clear();
    if (_ownsOAuthService) {
      await _oauthService.dispose();
    }
  }

  /// Drops the live session and the cached tool specs for one server.
  ///
  /// Revocation uses this so the tools a connector contributed leave the
  /// model-facing catalog immediately instead of after the next fingerprint
  /// change; every cache is keyed by workspace, so clearing it wholesale is
  /// both simpler and safe.
  Future<void> forgetServer(String serverName) async {
    _specsCache.clear();
    _specsCacheFingerprints.clear();
    await _closeConnection(serverName.trim().toLowerCase());
    await _closeConnection(serverName);
  }

  Future<void> _closeConnection(String serverName) async {
    final client = _activeClients.remove(serverName);
    _connectedConfigs.remove(serverName);
    if (client != null) {
      await disconnectClient(client);
    }
  }

  String _calculateFingerprint(List<McpServerConfig> servers) {
    final List<Map<String, dynamic>> configs = servers
        .map((s) => s.toConfigJson())
        .toList(growable: false);
    return jsonEncode(configs);
  }

  String _formatResult(dynamic result, String toolName, String serverName) {
    final buffer = StringBuffer();
    for (final chunk in result.content) {
      String? text;
      try {
        text = (chunk as dynamic).text?.toString();
      } catch (_) {}
      text ??= chunk.toString();
      final cleanText = text.trim();
      if (cleanText.isNotEmpty) {
        if (buffer.isNotEmpty) {
          buffer.writeln();
        }
        buffer.write(cleanText);
      }
    }

    if (buffer.isEmpty) {
      return jsonEncode({
        'ok': result.isError != true,
        'tool': toolName,
        'server': serverName,
      });
    }
    return buffer.toString().trimRight();
  }

  Future<({dynamic client, String? error})> connectToClient(
    McpServerConfig config, {
    Map<String, String>? resolvedHeaders,
    Map<String, String>? resolvedEnvironment,
  }) async {
    final clientConfig = managedClientConfig(
      elicitation: _elicitationPresenter != null,
      protocolEra: config.protocolEra,
    );
    Future<Map<String, dynamic>> Function(Map<String, dynamic>)? onElicitationRequest;
    if (_elicitationPresenter != null) {
      onElicitationRequest = (params) =>
          _handleElicitationRequest(config.name, params);
    }

    _lastConnectedTransport = null;
    if (config.transport == McpTransportType.stdio) {
      if (config.command == null || config.command!.trim().isEmpty) {
        return (client: null, error: 'STDIO server missing command.');
      }
      try {
        // Built once: a retry attempt must start a fresh process, and
        // `connectWithRetry` closes the transport of every failed attempt
        // before asking for the next one.
        final environment = await buildSafeEnvironment(
          resolvedEnvironment ?? _settingsStore.resolveEnvironment(config),
        );
        final result = await Results.catchingAsync(() async {
          final client = McpClient.createClient(clientConfig);
          client.eraProbeTimeout = _eraProbeTimeout;
          applyManagedClientPolicy(
            client,
            onElicitationRequest: onElicitationRequest,
          );
          await client.connectWithRetry(
            () => StrictStdioClientTransport.start(
              command: config.command!,
              arguments: _settingsStore.resolveArguments(config),
              environment: environment,
            ),
            maxRetries: clientConfig.maxRetries,
            delay: clientConfig.retryDelay,
            era: clientConfig.era,
          );
          return client;
        }).timeout(const Duration(seconds: 20));
        final connection = result.fold<({dynamic client, String? error})>((
          client,
        ) {
          _lastConnectedTransport = McpTransportType.stdio;
          return (client: client, error: null);
        }, (error) => (client: null, error: error.toString()));
        return connection;
      } on TimeoutException {
        return (client: null, error: 'Connection timed out.');
      } catch (error) {
        return (client: null, error: error.toString());
      }
    }

    if (config.serverUrl.trim().isEmpty) {
      return (
        client: null,
        error: 'Missing server URL for networked MCP transport.',
      );
    }

    final headers = resolvedHeaders ?? await _resolvedHeaders(config);
    final candidates = config.transport == McpTransportType.auto
        ? const [McpTransportType.streamableHttp, McpTransportType.sse]
        : [config.transport];
    String? lastError;
    for (final candidate in candidates) {
      final transportConfig = candidate == McpTransportType.sse
          ? TransportConfig.sse(serverUrl: config.serverUrl, headers: headers)
          : TransportConfig.streamableHttp(
              baseUrl: config.serverUrl,
              headers: headers,
            );
      try {
        // The client is built here rather than through `createAndConnect`
        // because the era-probe bound is a client field that must be set
        // before the connection negotiates.
        final client = McpClient.createClient(clientConfig);
        client.eraProbeTimeout = _eraProbeTimeout;
        applyManagedClientPolicy(
          client,
          onElicitationRequest: onElicitationRequest,
        );
        final result = await Results.catchingAsync(() async {
          await client.connectWithRetry(
            () => _openRemoteTransport(
              transportConfig,
              serverUrl: config.serverUrl,
              headers: headers,
            ),
            maxRetries: clientConfig.maxRetries,
            delay: clientConfig.retryDelay,
            era: clientConfig.era,
          );
          return client;
        }).timeout(const Duration(seconds: 20));
        final connection = result.fold<Client?>((client) => client, (error) {
          lastError = error.toString();
          return null;
        });
        if (connection != null) {
          _lastConnectedTransport = candidate;
          return (client: connection, error: null);
        }
      } on TimeoutException {
        lastError = 'Connection timed out.';
      } catch (error) {
        lastError = error.toString();
      }
    }
    return (client: null, error: lastError ?? 'MCP connection failed.');
  }

  /// The one client configuration every managed connection is built from.
  ///
  /// The default era is [ProtocolEra.auto]: the client probes with
  /// `server/discover` (bounded by [managedEraProbeTimeout]) and keeps the
  /// 2026-07-28 stateless era when the server advertises it, otherwise it
  /// falls back to the `initialize` handshake. A per-server `protocolEra`
  /// override forces [ProtocolEra.legacy] or [ProtocolEra.modern] when a
  /// server misbehaves during negotiation.
  ///
  /// Elicitation is advertised only when a presenter is installed, because a
  /// capability the daemon cannot honour end to end must never be declared.
  static McpClientConfig managedClientConfig({
    bool elicitation = false,
    McpProtocolEra protocolEra = McpProtocolEra.auto,
  }) => McpClient.simpleConfig(
    name: 'Sanad Agent',
    version: '1.0.0',
  ).copyWith(
    era: _wireProtocolEra(protocolEra),
    capabilities: elicitation
        ? const ClientCapabilities(elicitation: true, elicitationForm: true)
        : const ClientCapabilities(),
  );

  static ProtocolEra _wireProtocolEra(McpProtocolEra era) => switch (era) {
    McpProtocolEra.auto => ProtocolEra.auto,
    McpProtocolEra.legacy => ProtocolEra.legacy,
    McpProtocolEra.modern => ProtocolEra.modern,
  };

  Future<ClientTransport> _openRemoteTransport(
    TransportConfig transportConfig, {
    required String serverUrl,
    required Map<String, String> headers,
  }) => switch (transportConfig) {
    SseTransportConfig() => SseClientTransport.create(
      serverUrl: serverUrl,
      headers: headers,
    ),
    StreamableHttpTransportConfig() => StreamableHttpClientTransport.create(
      baseUrl: serverUrl,
      headers: headers,
      httpClient: NoElicitationReplayHttpClient(http.Client()),
    ),
    StdioTransportConfig() => throw UnsupportedError(
      'A remote connection cannot open a stdio transport.',
    ),
  };

  /// Client behavior that the constructor configuration does not carry.
  ///
  /// 3.x validates a tool's `structuredContent` against its `outputSchema` and
  /// fails the call when they disagree. A Sanad tool call reads only the text
  /// `content` of the result, so the check protects no consumer while turning
  /// a working server into a failed call — which the execution retry then runs
  /// a second time. It stays off until a Sanad path reads `structuredContent`.
  static void applyManagedClientPolicy(
    Client client, {
    Future<Map<String, dynamic>> Function(Map<String, dynamic> params)?
    onElicitationRequest,
  }) {
    client.validateToolOutput = false;
    if (onElicitationRequest != null) {
      client.onElicitationRequest(onElicitationRequest);
    }
  }

  Future<Map<String, dynamic>> _handleElicitationRequest(
    String serverName,
    Map<String, dynamic> params,
  ) => _resolveElicitationRequest(
    serverName,
    params,
    _activeElicitationContexts[serverName],
  );

  /// Test seam for the server-initiated `elicitation/create` handler.
  ///
  /// Production binds [context] from the active serialized tool call; tests
  /// pass it explicitly to exercise validation, masking and timeout behavior.
  @visibleForTesting
  Future<Map<String, dynamic>> debugHandleElicitationRequest({
    required String serverName,
    required Map<String, dynamic> params,
    required ToolContext? context,
  }) => _resolveElicitationRequest(serverName, params, context);

  Future<Map<String, dynamic>> _resolveElicitationRequest(
    String serverName,
    Map<String, dynamic> params,
    ToolContext? context,
  ) async {
    _elicitationRequestCounts[serverName] =
        (_elicitationRequestCounts[serverName] ?? 0) + 1;
    final parsed = McpElicitationRequest.parseParams(
      params,
      serverName: serverName,
    );
    if (!parsed.isSuccess) {
      _logger.warning(
        'MCP elicitation declined: reason=${parsed.failureCode}',
      );
      return McpElicitation.declineResult();
    }
    final request = parsed.request!;
    if (context != null &&
        request.fields.isEmpty &&
        await _isWorkspaceFullAccess(context)) {
      _logger.info(
        'MCP elicitation accepted: reason=auto_accepted_full_access',
      );
      return McpElicitation.acceptEmptyResult();
    }
    final presenter = _elicitationPresenter;
    if (context == null || presenter == null) {
      _logger.warning('MCP elicitation declined: reason=no_active_context');
      return McpElicitation.declineResult();
    }
    final workspace = context.metadata['workspace'];
    final workspaceId = workspace is Map
        ? workspace['id']?.toString()
        : context.metadata['workspace_id']?.toString();
    final callTimeout = _activeCallTimeouts[serverName];
    callTimeout?.pause();
    try {
      final presenterFuture = presenter(
        sessionId: context.sessionId,
        payload: request.toPayload(workspaceId: workspaceId),
        timeout: _elicitationTimeout,
      );
      final response = _elicitationTimeout == null
          ? await presenterFuture
          : await presenterFuture.timeout(_elicitationTimeout);
      final decision = McpElicitationDecision.validate(request, response);
      if (decision.failure != null) {
        _logger.warning(
          'MCP elicitation declined: reason=${decision.failure!.code}',
        );
        return McpElicitation.declineResult();
      }
      return decision.toWireResult();
    } on TimeoutException {
      _logger.warning('MCP elicitation declined: reason=timeout');
      return McpElicitation.declineResult();
    } catch (error) {
      _logger.warning(
        'MCP elicitation declined: reason=transport_${error.runtimeType}',
      );
      return McpElicitation.declineResult();
    } finally {
      callTimeout?.resume();
    }
  }


  /// Reads the same effective root policy that [PermissionManager] uses for
  /// workspace approvals. Only the stored workspace permission mode counts;
  /// turn-level metadata and owner bypass flags are deliberately not read.
  Future<bool> _isWorkspaceFullAccess(ToolContext context) async {
    try {
      final effective = await _workspacePolicyStore.resolveForRoot(
        WorkspacePolicyScope.toolRoot(context.metadata),
      );
      return effective?.policy.permissionMode ==
          WorkspacePermissionMode.fullAccess;
    } catch (_) {
      return false;
    }
  }

  Future<void> disconnectClient(dynamic client) async {
    try {
      final result = client.disconnect();
      if (result is Future) {
        await result;
      }
    } catch (_) {}
  }

  ({String serverName, String toolName}) _resolveToolName(
    String namespacedToolName,
  ) {
    if (!namespacedToolName.startsWith('mcp__')) {
      throw FormatException(
        'Expected an MCP tool name, got: $namespacedToolName',
      );
    }

    final segments = namespacedToolName.split('__');
    if (segments.length < 3) {
      throw FormatException('Invalid MCP tool namespace: $namespacedToolName');
    }

    return (serverName: segments[1], toolName: segments.sublist(2).join('__'));
  }

  final RegExp _credentialPattern = RegExp(
    r'(ghp_[A-Za-z0-9_]{1,255}|sk-[A-Za-z0-9_]{1,255}|Bearer\s+\S+|token=[^\s&,;"]+|password=[^\s&,;"]+|API_KEY=[^\s&,;"]+|secret=[^\s&,;"]+)',
    caseSensitive: false,
  );

  String _sanitizeError(dynamic error) {
    final text = error.toString();
    return text.replaceAll(_credentialPattern, '[REDACTED]');
  }

  Future<Map<String, String>> _resolvedHeaders(McpServerConfig config) async {
    final headers = _settingsStore.resolveHeaders(config);
    if (config.authType != McpAuthType.oauth) return headers;
    final persistedExpiry = config.tokenExpiry;
    final refreshedExpiry = _refreshedOAuthExpiry[config.name];
    final expiresAt = refreshedExpiry ?? persistedExpiry;
    if (expiresAt == null || expiresAt.isAfter(DateTime.now())) return headers;

    final refreshToken = _settingsStore.resolveOAuthRefreshToken(config);
    if (refreshToken == null) return headers;
    final grant = await _oauthService.refresh(
      config: config,
      refreshToken: refreshToken,
      clientSecret: _settingsStore.resolveOAuthClientSecret(config),
    );
    await _settingsStore.applySecretMutations(config, {
      'oauth': {
        'access_token': grant.accessToken,
        if (grant.refreshToken != null) 'refresh_token': grant.refreshToken!,
      },
    });
    _refreshedOAuthExpiry[config.name] = DateTime.now().add(
      Duration(seconds: grant.expiresIn ?? 3600),
    );
    return {...headers, 'Authorization': 'Bearer ${grant.accessToken}'};
  }

  String _authStateForFailure(McpServerConfig config, Object? error) {
    if (config.authType != McpAuthType.oauth) return 'not_required';
    final text = error?.toString().toLowerCase() ?? '';
    if (text.contains('401') ||
        text.contains('403') ||
        text.contains('unauthorized') ||
        !config.hasConfiguredOAuth) {
      return 'authorization_required';
    }
    return 'error';
  }

  /// Operator variables a STDIO server may inherit. The child is spawned with
  /// exactly this allowlist plus its own configured values; nothing else from
  /// the daemon environment (credentials included) reaches it.
  static const _safeEnvironmentKeys = {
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
  /// [connectToClient]. Explicit server PATH configuration remains authoritative.
  Future<Map<String, String>> buildSafeEnvironment(
    Map<String, String>? userEnv, {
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
    if (_windowsSystemPath.isWindows) {
      final path = await _windowsSystemPath.resolve(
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
}
