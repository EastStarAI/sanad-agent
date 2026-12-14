import 'package:sanad_agent/capabilities/mcp/catalog/connector_catalog.dart';
import 'package:sanad_agent/capabilities/mcp/catalog/connector_catalog_entry.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/mcp/tool_selection.dart';
import 'package:sanad_agent/interfaces/models/workspace_control.dart';

import 'workspace_mcp_coordinator.dart';

/// Typed failures the connector catalog commands answer with.
class ConnectorCommandErrorCodes {
  /// The requested catalog entry does not exist in this build.
  static const notFound = 'connector_not_found';

  /// The entry needs a client the user creates, and none was supplied.
  static const clientRequired = 'connector_client_required';

  /// The authorization server could not be reached for this entry.
  static const authorizationUnavailable = 'connector_authorization_unavailable';

  /// Workspace scope was requested without a resolvable workspace.
  static const scopeRequired = 'connector_scope_required';

  /// Connect accepts `global` or `workspace` only.
  static const scopeUnsupported = 'connector_scope_unsupported';
}

/// Where a connector's effective tool selection came from.
enum ConnectorSelectionSource {
  user('user'),
  catalog('catalog'),
  all('all');

  const ConnectorSelectionSource(this.wireName);

  final String wireName;
}

/// The connection state of one catalog entry on this Agent.
enum ConnectorConnectionState {
  /// No connector configuration uses this entry's name.
  notConnected('not_connected'),

  /// A configuration exists, is enabled, and holds an authorized session when
  /// the entry needs one.
  connected('connected'),

  /// A configuration exists and is disabled.
  disabled('disabled'),

  /// A configuration exists but its OAuth session was never completed.
  authorizationRequired('authorization_required');

  const ConnectorConnectionState(this.wireName);

  final String wireName;
}

/// The outcome of connecting one catalog entry.
///
/// A no-auth entry is connected immediately and carries the saved snapshot. An
/// OAuth entry carries the flow the existing authorization path started, plus
/// the ordinary connector configuration the client sends back through
/// `complete_mcp_oauth`, so no second configuration model exists.
class ConnectorConnectOutcome {
  const ConnectorConnectOutcome({
    required this.entryId,
    required this.connectionState,
    required this.authorization,
    required this.toolSelection,
    required this.selectionSource,
    required this.config,
    required this.snapshot,
    this.oauth,
  });

  final String entryId;
  final ConnectorConnectionState connectionState;
  final ConnectorAuthorizationKind authorization;
  final McpToolSelection toolSelection;
  final ConnectorSelectionSource selectionSource;

  /// The ordinary connector configuration this connect resolved.
  ///
  /// It is redacted like every other connector snapshot, and it is exactly what
  /// a client returns to `complete_mcp_oauth`, so the catalog never grows a
  /// second configuration model.
  final Map<String, dynamic> config;

  final Map<String, dynamic> snapshot;

  /// The started OAuth flow, when the entry needs authorization.
  final Map<String, dynamic>? oauth;

  Map<String, dynamic> toJson() => {
    'entry_id': entryId,
    'connector_name': entryId,
    'connection_state': connectionState.wireName,
    'authorization': authorization.wireName,
    if (oauth != null) 'oauth': oauth,
    'tool_selection': toolSelection.toJson(),
    'tool_selection_source': selectionSource.wireName,
    'config': config,
    'snapshot': snapshot,
  };
}

/// Lists the daemon-owned connector catalog and connects one entry.
///
/// The catalog is data the daemon already validated at load time, so this
/// coordinator adds only what the daemon knows and the catalog cannot: the
/// connection state of this Agent and the configuration each entry owns.
/// Connecting reuses the existing MCP mutation and OAuth owners, so an entry
/// becomes one ordinary connector configuration under the Agent Home.
class WorkspaceConnectorCoordinator {
  WorkspaceConnectorCoordinator({
    required String Function() getSanadHome,
    required String? Function() getCurrentWorkspacePath,
    required Map<String, dynamic>? Function(String workspaceId)
    getWorkspaceRecordById,
    required Future<String?> Function(String workspaceId)
    resolveWorkspacePathById,
    required Future<String?> Function(String workspaceIdOrPath)
    resolveWorkspacePath,
    required WorkspaceMcpCoordinator mcpCoordinator,
    ConnectorCatalog? catalog,
  }) : _getSanadHome = getSanadHome,
       _getCurrentWorkspacePath = getCurrentWorkspacePath,
       _getWorkspaceRecordById = getWorkspaceRecordById,
       _resolveWorkspacePathById = resolveWorkspacePathById,
       _resolveWorkspacePath = resolveWorkspacePath,
       _mcpCoordinator = mcpCoordinator,
       _catalog = catalog;

  final String Function() _getSanadHome;
  final String? Function() _getCurrentWorkspacePath;
  final Map<String, dynamic>? Function(String workspaceId)
  _getWorkspaceRecordById;
  final Future<String?> Function(String workspaceId) _resolveWorkspacePathById;
  final Future<String?> Function(String workspaceIdOrPath)
  _resolveWorkspacePath;
  final WorkspaceMcpCoordinator _mcpCoordinator;
  final ConnectorCatalog? _catalog;

  ConnectorCatalog get catalog => _catalog ?? ConnectorCatalog.builtIn();

  String get _sanadHome => _getSanadHome();

  String? get _currentWorkspacePath => _getCurrentWorkspacePath();

  /// The catalog with the connection state of every entry.
  ///
  /// Each row carries catalog metadata only: no configuration, no token, and no
  /// secret reference crosses the wire, because connection state is derived
  /// from the stored configuration and the row never embeds it.
  Future<Map<String, dynamic>> listCatalog({String? workspaceId}) async {
    final workspace = workspaceId == null
        ? null
        : _getWorkspaceRecordById(workspaceId);
    final resolvedWorkspaceId = workspace?['id'] as String?;
    final resolvedWorkspacePath = workspaceId == null
        ? null
        : await _resolveWorkspacePathById(workspaceId);
    final installed = await _installedConnectors(resolvedWorkspacePath);

    return {
      'workspace_id': resolvedWorkspaceId,
      'entries': [
        for (final entry in catalog.entries) _catalogRow(entry, installed),
      ],
      'catalog_size': catalog.entries.length,
      'skipped_entries': catalog.skips.length,
    };
  }

  /// Connects one catalog entry, reusing the ordinary connector mutation.
  ///
  /// Nothing is written before the entry's authorization start succeeds, so a
  /// failed or unreachable authorization server leaves the previous
  /// configuration — and its tool selection — exactly as it was.
  Future<ConnectorConnectOutcome> connect({
    required String entryId,
    required String scope,
    String? workspaceId,
    String? clientId,
    String? clientSecret,
  }) async {
    final entry = catalog.entryById(entryId);
    if (entry == null) {
      throw ConnectorCommandException(
        ConnectorCommandErrorCodes.notFound,
        'Connector "$entryId" is not in this catalog.',
      );
    }
    final normalizedScope = _connectScope(scope);
    final resolvedWorkspacePath = await _connectWorkspacePath(
      scope: normalizedScope,
      workspaceId: workspaceId,
    );

    final installed = await _scopeConnectors(
      scope: normalizedScope,
      workspacePath: resolvedWorkspacePath,
    );
    final existing = installed[entry.id.toLowerCase()]?.config;
    final selection = resolveConnectorToolSelection(
      userSelection: existing?.toolSelection,
      catalogDefault: entry.defaultToolSelection,
    );
    final selectionSource = _selectionSource(
      userSelection: existing?.toolSelection,
      catalogDefault: entry.defaultToolSelection,
    );

    final trimmedClientId = clientId?.trim() ?? '';
    if (entry.authorization.requiresClientId && trimmedClientId.isEmpty) {
      throw ConnectorCommandException(
        ConnectorCommandErrorCodes.clientRequired,
        'Connector "${entry.id}" needs a client ID you create with the '
        'provider.',
      );
    }

    final config = entry.toServerConfig(
      toolSelection: selection,
      clientId: entry.authorization.requiresClientId ? trimmedClientId : null,
    );

    if (entry.authorization == ConnectorAuthorizationKind.none) {
      final snapshot = await _mcpCoordinator.saveMcpServer(
        scope: normalizedScope,
        workspaceId: workspaceId,
        config: {'name': config.name, ...config.toConfigJson()},
      );
      return ConnectorConnectOutcome(
        entryId: entry.id,
        connectionState: ConnectorConnectionState.connected,
        authorization: entry.authorization,
        toolSelection: selection,
        selectionSource: selectionSource,
        config: config.toSnapshotJson(),
        snapshot: snapshot,
      );
    }

    final Map<String, dynamic> started;
    try {
      started = await _mcpCoordinator.startMcpOAuth(
        serverName: entry.id,
        draftConfig: config.toConfigJson(),
        secretMutations: {
          if (entry.authorization.requiresClientId &&
              (clientSecret?.isNotEmpty ?? false))
            'oauth': {'client_secret': clientSecret},
        },
      );
    } catch (error) {
      throw ConnectorCommandException(
        ConnectorCommandErrorCodes.authorizationUnavailable,
        'Could not start authorization for "${entry.id}": '
        '${_boundedReason(error)}',
      );
    }

    return ConnectorConnectOutcome(
      entryId: entry.id,
      connectionState: ConnectorConnectionState.authorizationRequired,
      authorization: entry.authorization,
      toolSelection: selection,
      selectionSource: selectionSource,
      oauth: started,
      config: config.toSnapshotJson(),
      snapshot: await _mcpCoordinator.readMcpSnapshot(workspaceId: workspaceId),
    );
  }

  Map<String, dynamic> _catalogRow(
    ConnectorCatalogEntry entry,
    Map<String, _InstalledConnector> installed,
  ) {
    final match = installed[entry.id.toLowerCase()];
    final selection = resolveConnectorToolSelection(
      userSelection: match?.config.toolSelection,
      catalogDefault: entry.defaultToolSelection,
    );
    return {
      ...entry.toCatalogJson(),
      'connector_name': entry.id,
      'connection_state': _connectionState(entry, match).wireName,
      if (match != null) 'installed_scope': match.scope,
      'tool_selection': selection.toJson(),
      'tool_selection_source': _selectionSource(
        userSelection: match?.config.toolSelection,
        catalogDefault: entry.defaultToolSelection,
      ).wireName,
    };
  }

  ConnectorConnectionState _connectionState(
    ConnectorCatalogEntry entry,
    _InstalledConnector? match,
  ) {
    if (match == null) return ConnectorConnectionState.notConnected;
    if (!match.config.enabled) return ConnectorConnectionState.disabled;
    if (entry.authorization != ConnectorAuthorizationKind.none &&
        !match.config.hasConfiguredOAuth) {
      return ConnectorConnectionState.authorizationRequired;
    }
    return ConnectorConnectionState.connected;
  }

  /// The connector configurations of one workspace scope, keyed by normalized
  /// name, with the workspace document winning over the device document.
  Future<Map<String, _InstalledConnector>> _installedConnectors(
    String? workspacePath,
  ) async {
    final settingsStore = SanadSettingsStore(homeDirectoryPath: _sanadHome);
    final installed = <String, _InstalledConnector>{};
    for (final server in await settingsStore.readUserMcpServers()) {
      installed[server.name.trim().toLowerCase()] = _InstalledConnector(
        config: server,
        scope: 'global',
      );
    }
    if (workspacePath == null) return installed;
    for (final server in await settingsStore.readWorkspaceMcpServers(
      workspacePath,
    )) {
      installed[server.name.trim().toLowerCase()] = _InstalledConnector(
        config: server,
        scope: 'workspace',
      );
    }
    return installed;
  }

  /// The configurations of exactly the scope a connect writes to.
  ///
  /// A mutation reads the document it will update, so a workspace connector
  /// never inherits a device selection (or the reverse); the merged projection
  /// belongs to [listCatalog], which only reports.
  Future<Map<String, _InstalledConnector>> _scopeConnectors({
    required String scope,
    required String? workspacePath,
  }) async {
    final settingsStore = SanadSettingsStore(homeDirectoryPath: _sanadHome);
    final servers = scope == 'workspace' && workspacePath != null
        ? await settingsStore.readWorkspaceMcpServers(workspacePath)
        : await settingsStore.readUserMcpServers();
    return {
      for (final server in servers)
        server.name.trim().toLowerCase(): _InstalledConnector(
          config: server,
          scope: scope,
        ),
    };
  }

  ConnectorSelectionSource _selectionSource({
    required McpToolSelection? userSelection,
    required McpToolSelection? catalogDefault,
  }) {
    if (userSelection != null) return ConnectorSelectionSource.user;
    if (catalogDefault != null) return ConnectorSelectionSource.catalog;
    return ConnectorSelectionSource.all;
  }

  String _connectScope(String scope) {
    final normalized = scope.trim().toLowerCase();
    if (normalized == 'global' || normalized == 'workspace') {
      return normalized;
    }
    throw ConnectorCommandException(
      ConnectorCommandErrorCodes.scopeUnsupported,
      'A connector is connected to the device or to one workspace.',
    );
  }

  Future<String?> _connectWorkspacePath({
    required String scope,
    required String? workspaceId,
  }) async {
    if (scope != 'workspace') {
      return workspaceId == null
          ? null
          : _resolveWorkspacePathById(workspaceId);
    }
    final path = workspaceId == null
        ? await _resolveWorkspacePath(_currentWorkspacePath ?? '')
        : await _resolveWorkspacePathById(workspaceId);
    if (path == null) {
      throw const ConnectorCommandException(
        ConnectorCommandErrorCodes.scopeRequired,
        'Connecting a workspace connector requires a selected workspace.',
      );
    }
    return path;
  }

  /// One bounded sentence from a failed authorization start.
  ///
  /// The message never carries a token: [McpOAuthService] failures are already
  /// sanitized, and this only keeps the last clause of the reason.
  static String _boundedReason(Object error) {
    final text = error.toString().replaceAll('\n', ' ').trim();
    return text.length <= 160 ? text : '${text.substring(0, 160)}...';
  }
}

class _InstalledConnector {
  const _InstalledConnector({required this.config, required this.scope});

  final McpServerConfig config;
  final String scope;
}

/// A connector catalog command failure with a stable protocol code.
class ConnectorCommandException extends WorkspaceCommandException {
  const ConnectorCommandException(super.code, super.message);
}
