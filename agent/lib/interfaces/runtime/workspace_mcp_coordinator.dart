import 'dart:async';
import 'dart:convert';

import 'package:mcp_client/mcp_client.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_config_codec.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_oauth_service.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_support.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_secret_store.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_session_usage.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';

/// Coordinates MCP configuration snapshotting, mutations, export,
/// OAuth authorization flows, and live server connection inspections.
class WorkspaceMcpCoordinator {
  WorkspaceMcpCoordinator({
    required String Function() getSanadHome,
    required String? Function() getCurrentWorkspacePath,
    required Map<String, dynamic>? Function(String workspaceId)
    getWorkspaceRecordById,
    required Future<String?> Function(String workspaceId)
    resolveWorkspacePathById,
    required Future<String?> Function(String workspaceIdOrPath)
    resolveWorkspacePath,
    required Future<List<Map<String, dynamic>>> Function()
    readStoredWorkspaces,
    required McpRuntimeManager mcpRuntimeManager,
    required McpOAuthService mcpOAuthService,
  })  : _getSanadHome = getSanadHome,
        _getCurrentWorkspacePath = getCurrentWorkspacePath,
        _getWorkspaceRecordById = getWorkspaceRecordById,
        _resolveWorkspacePathById = resolveWorkspacePathById,
        _resolveWorkspacePath = resolveWorkspacePath,
        _readStoredWorkspaces = readStoredWorkspaces,
        _mcpRuntimeManager = mcpRuntimeManager,
        _mcpOAuthService = mcpOAuthService;

  final String Function() _getSanadHome;
  final String? Function() _getCurrentWorkspacePath;
  final Map<String, dynamic>? Function(String workspaceId)
  _getWorkspaceRecordById;
  final Future<String?> Function(String workspaceId) _resolveWorkspacePathById;
  final Future<String?> Function(String workspaceIdOrPath)
  _resolveWorkspacePath;
  final Future<List<Map<String, dynamic>>> Function() _readStoredWorkspaces;

  final McpRuntimeManager _mcpRuntimeManager;
  final McpOAuthService _mcpOAuthService;
  late final McpSessionUsage _sessionUsage = McpSessionUsage(
    runtimeManager: _mcpRuntimeManager,
    getSanadHome: () => _sanadHome,
    readStoredWorkspaces: _readStoredWorkspaces,
  );
  static final Logger _logger = Logger('WorkspaceMcpCoordinator');
  Future<void> _mcpMutationTail = Future<void>.value();

  /// Serializes configuration mutations and their post-write secret cleanup so
  /// one save can never race another save's prune of a fresh reference.
  Future<T> _serializeMcpMutation<T>(Future<T> Function() action) {
    final previous = _mcpMutationTail;
    final completer = Completer<T>();
    final tail = Completer<void>();
    _mcpMutationTail = tail.future;
    unawaited(
      previous.whenComplete(() async {
        try {
          completer.complete(await action());
        } catch (error, stackTrace) {
          completer.completeError(error, stackTrace);
        } finally {
          tail.complete();
        }
      }),
    );
    return completer.future;
  }

  /// Deletes only the credentials the entry this mutation replaced named.
  ///
  /// [candidates] are the references of the entry stored before the write in
  /// the edited scope. After the write succeeded, every reference a Home
  /// connector document still names is subtracted, so a value shared with
  /// another connector, another workspace, or a copied legacy document
  /// survives while an orphan is removed. Fail-closed: an unreadable document
  /// or an unavailable vault deletes nothing. Logs carry a count or a bounded
  /// reason only.
  Future<void> _cleanupReplacedMcpSecrets(
    SanadSettingsStore settingsStore,
    Set<String> candidates,
  ) async {
    if (candidates.isEmpty) return;
    try {
      final referenced = await settingsStore.collectReferencedMcpSecretRefs();
      final stale = candidates.difference(referenced);
      if (stale.isEmpty) return;
      final removed = await McpSecretStore(
        homeDirectoryPath: _sanadHome,
      ).removeReferences(stale);
      if (removed > 0) {
        _logger.info('Removed $removed replaced MCP secret(s).');
      }
    } catch (error) {
      _logger.warning(
        'Skipped replaced MCP secret cleanup (${error.runtimeType}).',
      );
    }
  }

  /// Every vault reference one stored connector entry names.
  static Set<String> _secretRefsOf(Iterable<McpServerConfig> servers) => {
    for (final server in servers) ...[
      if (McpSecretStore.isReference(server.bearerTokenRef))
        server.bearerTokenRef!,
      ...server.secretArgs.values.where(McpSecretStore.isReference),
      ...server.secretHeaders.values.where(McpSecretStore.isReference),
      ...server.secretEnv.values.where(McpSecretStore.isReference),
      if (McpSecretStore.isReference(server.oauthClientSecretRef))
        server.oauthClientSecretRef!,
      if (McpSecretStore.isReference(server.oauthAccessTokenRef))
        server.oauthAccessTokenRef!,
      if (McpSecretStore.isReference(server.oauthRefreshTokenRef))
        server.oauthRefreshTokenRef!,
    ],
  };

  /// Rejects a client-supplied draft that names a vault reference.
  ///
  /// A client never needs one: stored credentials are inherited by identity,
  /// and new secrets travel as `_secretMutations` values. Accepting a pasted
  /// reference would let a draft attach or keep a vault entry it does not own.
  static void _requireNoSecretRefs(McpServerConfig draft) {
    if (_secretRefsOf([draft]).isEmpty) return;
    throw const FormatException(
      'MCP credentials cannot be supplied as vault references.',
    );
  }

  McpRuntimeManager get mcpRuntimeManager => _mcpRuntimeManager;
  McpOAuthService get mcpOAuthService => _mcpOAuthService;

  String get _sanadHome => _getSanadHome();
  String? get _currentWorkspacePath => _getCurrentWorkspacePath();

  Future<List<Map<String, dynamic>>> listMcpServers({
    String? workspaceId,
  }) async {
    final snapshot = await readMcpSnapshot(workspaceId: workspaceId);
    final effectiveSection =
        snapshot['effective'] as Map<String, dynamic>? ?? const {};
    final servers = effectiveSection['servers'] as List<dynamic>? ?? const [];
    return servers
        .whereType<Map>()
        .map(Map<String, dynamic>.from)
        .toList(growable: false);
  }

  Future<Map<String, dynamic>> readMcpSnapshot({String? workspaceId}) async {
    final workspace =
        workspaceId == null ? null : _getWorkspaceRecordById(workspaceId);
    final resolvedWorkspaceId = workspace?['id'] as String?;
    final resolvedWorkspacePath =
        workspaceId == null ? null : await _resolveWorkspacePathById(workspaceId);
    final settingsStore = SanadSettingsStore(homeDirectoryPath: _sanadHome);
    final globalDocument = await settingsStore.readUserMcpConfigDocument();
    final globalServers = settingsStore.parseMcpServersDocument(globalDocument);
    final workspaceDocument =
        resolvedWorkspacePath == null
            ? const <String, dynamic>{}
            : await settingsStore.readWorkspaceMcpConfigDocument(
                resolvedWorkspacePath,
              );
    final workspaceServers =
        resolvedWorkspacePath == null
            ? const <McpServerConfig>[]
            : settingsStore.parseMcpServersDocument(workspaceDocument);
    final effectiveServers = await settingsStore.readEffectiveMcpServers(
      workspacePath: resolvedWorkspacePath,
    );
    final effectiveDocument = settingsStore.encodeMcpSnapshotDocument(
      effectiveServers,
    );
    final workspaceOverrides = workspaceServers
        .map((server) => server.name.trim().toLowerCase())
        .toSet();

    return {
      'workspace_id': resolvedWorkspaceId,
      'global': {
        'scope': 'global',
        'document': settingsStore.encodeMcpSnapshotDocument(globalServers),
        'servers': globalServers
            .map(
              (server) => _encodeMcpServerEntry(
                server: server,
                source: 'global',
                workspaceId: resolvedWorkspaceId,
              ),
            )
            .toList(growable: false),
      },
      'workspace': {
        'scope': 'workspace',
        'document': settingsStore.encodeMcpSnapshotDocument(workspaceServers),
        'servers': workspaceServers
            .map(
              (server) => _encodeMcpServerEntry(
                server: server,
                source: 'workspace',
                workspaceId: resolvedWorkspaceId,
              ),
            )
            .toList(growable: false),
      },
      'effective': {
        'scope': 'effective',
        'document': effectiveDocument.isEmpty
            ? {'mcpServers': <String, dynamic>{}}
            : effectiveDocument,
        'servers': effectiveServers
            .map(
              (server) => _encodeMcpServerEntry(
                server: server,
                source:
                    workspaceOverrides.contains(
                          server.name.trim().toLowerCase(),
                        )
                        ? 'workspace'
                        : 'global',
                workspaceId: resolvedWorkspaceId,
              ),
            )
            .toList(growable: false),
      },
    };
  }

  Future<Map<String, dynamic>> saveMcpServer({
    required String scope,
    String? workspaceId,
    required Map<String, dynamic> config,
    String? approvedOAuthResourceUrl,
  }) => _serializeMcpMutation(
    () => _saveMcpServerUnlocked(
      scope: scope,
      workspaceId: workspaceId,
      config: config,
      approvedOAuthResourceUrl: approvedOAuthResourceUrl,
    ),
  );

  Future<Map<String, dynamic>> _saveMcpServerUnlocked({
    required String scope,
    String? workspaceId,
    required Map<String, dynamic> config,
    String? approvedOAuthResourceUrl,
  }) async {
    final settingsStore = SanadSettingsStore(homeDirectoryPath: _sanadHome);
    final normalizedScope = _normalizeMcpScope(scope);
    final resolvedWorkspacePath = await _resolveWorkspacePathForMcpMutation(
      scope: normalizedScope,
      workspaceId: workspaceId,
    );
    final currentDocument = await _readMcpDocumentForScope(
      settingsStore: settingsStore,
      scope: normalizedScope,
      workspacePath: resolvedWorkspacePath,
    );
    final servers = settingsStore
        .parseMcpServersDocument(currentDocument)
        .toList(growable: true);
    final normalizedConfig = Map<String, dynamic>.from(config);
    _stripOAuthResourceBinding(normalizedConfig);
    final secretMutations = Map<String, dynamic>.from(
      normalizedConfig.remove('_secretMutations') as Map? ?? const {},
    );
    _validateProtocolEra(normalizedConfig);
    var server = McpServerConfig.fromJson(normalizedConfig);
    _requireNoSecretRefs(server);
    final serverKey = server.name.trim().toLowerCase();
    final existingIndex = servers.indexWhere(
      (entry) => entry.name.trim().toLowerCase() == serverKey,
    );
    final existing = existingIndex >= 0 ? servers[existingIndex] : null;
    server = existing != null
        ? _boundToStored(existing, server, normalizedConfig)
        : bindMcpSecretArguments(server);
    // Only a completed flow names a binding, and it is applied after the
    // identity binding so a fresh grant always belongs to the new address.
    if (approvedOAuthResourceUrl != null) {
      server = server.copyWith(oauthResourceUrl: approvedOAuthResourceUrl);
    }
    final replacedRefs = existing == null
        ? const <String>{}
        : _secretRefsOf([existing]);
    server = await settingsStore.applySecretMutations(server, secretMutations);
    const McpConfigCodec().validate(server);

    if (existingIndex >= 0) {
      servers[existingIndex] = server;
    } else {
      servers.add(server);
    }

    await _writeMcpDocumentForScope(
      settingsStore: settingsStore,
      scope: normalizedScope,
      workspacePath: resolvedWorkspacePath,
      document: settingsStore.encodeMcpServersDocument(servers),
    );
    await _cleanupReplacedMcpSecrets(settingsStore, replacedRefs);

    // The pool is shared by connector name: a changed configuration fences its
    // running listing, and a connector turned off here releases its session
    // only when no scope still resolves it, workspaces or none.
    await _sessionUsage.apply(before: existing, after: server);

    return readMcpSnapshot(workspaceId: workspaceId);
  }

  void _validateProtocolEra(Map<String, dynamic> config) {
    if (config.containsKey('protocolEra') &&
        !McpProtocolEra.isValid(config['protocolEra'])) {
      throw const FormatException(
        'protocolEra must be auto, legacy, or modern.',
      );
    }
  }

  Future<Map<String, dynamic>> deleteMcpServer({
    required String scope,
    String? workspaceId,
    required String serverName,
  }) => _serializeMcpMutation(
    () => _deleteMcpServerUnlocked(
      scope: scope,
      workspaceId: workspaceId,
      serverName: serverName,
    ),
  );

  Future<Map<String, dynamic>> _deleteMcpServerUnlocked({
    required String scope,
    String? workspaceId,
    required String serverName,
  }) async {
    final settingsStore = SanadSettingsStore(homeDirectoryPath: _sanadHome);
    final normalizedScope = _normalizeMcpScope(scope);
    final resolvedWorkspacePath = await _resolveWorkspacePathForMcpMutation(
      scope: normalizedScope,
      workspaceId: workspaceId,
    );
    final currentDocument = await _readMcpDocumentForScope(
      settingsStore: settingsStore,
      scope: normalizedScope,
      workspacePath: resolvedWorkspacePath,
    );
    final servers =
        settingsStore
            .parseMcpServersDocument(currentDocument)
            .toList(growable: true);
    bool isTarget(McpServerConfig entry) =>
        entry.name.trim().toLowerCase() == serverName.trim().toLowerCase();
    final removedRefs = _secretRefsOf(servers.where(isTarget));
    servers.removeWhere(isTarget);

    await _writeMcpDocumentForScope(
      settingsStore: settingsStore,
      scope: normalizedScope,
      workspacePath: resolvedWorkspacePath,
      document: settingsStore.encodeMcpServersDocument(servers),
    );
    // One scope's entry may be the only one naming this connector, but
    // the pool is shared by name: keep the session while a workspace or a
    // conversation without one still resolves it.
    await _sessionUsage.releaseIfUnused(serverName);
    await _cleanupReplacedMcpSecrets(settingsStore, removedRefs);

    return readMcpSnapshot(workspaceId: workspaceId);
  }

  Future<String> mcpMutationFingerprint({
    required String operation,
    required String scope,
    String? workspaceId,
    String? serverName,
    Map<String, dynamic> intent = const {},
  }) async {
    final settingsStore = SanadSettingsStore(homeDirectoryPath: _sanadHome);
    final fingerprintScope = scope.trim().toLowerCase() == 'workspace'
        ? 'workspace'
        : 'global';
    Map<String, dynamic> document;
    try {
      final workspacePath = await _resolveWorkspacePathForMcpMutation(
        scope: fingerprintScope,
        workspaceId: workspaceId,
      );
      document = await _readMcpDocumentForScope(
        settingsStore: settingsStore,
        scope: fingerprintScope,
        workspacePath: workspacePath,
      );
    } catch (_) {
      document = const {'mcpServers': <String, dynamic>{}};
    }
    final revision = const McpConfigCodec().revisionFor(document);
    return '$operation|$fingerprintScope|${serverName ?? ''}|$revision|${jsonEncode(intent)}';
  }

  Future<Map<String, dynamic>> replaceMcpConfig({
    required String scope,
    String? workspaceId,
    required Map<String, dynamic> document,
  }) async {
    throw const FormatException(
      'Whole-document MCP replacement is disabled. Use reviewed server mutations.',
    );
  }

  Map<String, dynamic> previewMcpImport(String input) =>
      const McpConfigCodec().previewImport(input).toJson();

  Future<Map<String, dynamic>> exportMcpServers({
    required List<String> serverNames,
    String scope = 'effective',
    String? workspaceId,
  }) async {
    if (serverNames.isEmpty) {
      throw const FormatException('Select at least one MCP server to export.');
    }
    final servers = await _serversForScope(
      scope: scope,
      workspaceId: workspaceId,
    );
    final selected = servers
        .where(
          (server) => serverNames.any(
            (name) =>
                name.trim().toLowerCase() == server.name.trim().toLowerCase(),
          ),
        )
        .toList(growable: false);
    if (selected.length != serverNames.length) {
      throw StateError('One or more selected MCP servers were not found.');
    }
    return {
      'json': const McpConfigCodec().exportServers(selected),
      'credentials_excluded': true,
    };
  }

  Future<Map<String, dynamic>> readAdvancedMcpServer({
    required String serverName,
    required String scope,
    String? workspaceId,
  }) async {
    final server = await _serverForScope(
      serverName: serverName,
      scope: scope,
      workspaceId: workspaceId,
    );
    final codec = const McpConfigCodec();
    final json = codec.advancedJson(server);
    return {
      'server_name': server.name,
      'json': json,
      'base_revision': codec.previewImport(json).revision,
      'credentials_excluded': true,
    };
  }

  Future<Map<String, dynamic>> previewAdvancedMcpServer({
    required String serverName,
    required String scope,
    required String input,
    String? workspaceId,
  }) async {
    final current = await _serverForScope(
      serverName: serverName,
      scope: scope,
      workspaceId: workspaceId,
    );
    return const McpConfigCodec()
        .previewAdvanced(serverName: serverName, current: current, input: input)
        .toJson();
  }

  Future<Map<String, dynamic>> saveAdvancedMcpServer({
    required String serverName,
    required String scope,
    required String input,
    required String baseRevision,
    required String previewRevision,
    String? workspaceId,
  }) async {
    final current = await _serverForScope(
      serverName: serverName,
      scope: scope,
      workspaceId: workspaceId,
    );
    final codec = const McpConfigCodec();
    final currentRevision = codec
        .previewImport(codec.advancedJson(current))
        .revision;
    if (currentRevision != baseRevision) {
      throw StateError(
        'The MCP server changed after editing began. Reload and retry.',
      );
    }
    final preview = codec.previewAdvanced(
      serverName: serverName,
      current: current,
      input: input,
    );
    if (preview.revision != previewRevision) {
      throw StateError('Advanced JSON no longer matches the reviewed preview.');
    }
    // The commit parses the input itself; the preview it was reviewed
    // against is a redacted projection and never supplies saved values.
    final candidate = codec.previewImport(input).servers.single;
    return saveMcpServer(
      scope: scope,
      workspaceId: workspaceId,
      config: {'name': candidate.name, ...candidate.toConfigJson()},
    );
  }

  Future<Map<String, dynamic>> startMcpOAuth({
    required String serverName,
    required Map<String, dynamic> draftConfig,
    Map<String, dynamic> secretMutations = const {},
    String? clientId,
    String? clientSecret,
    List<String> scopes = const <String>[],
    McpOAuthRedirect? redirect,
    bool resourceIndicator = false,
    bool offlineAccess = false,
    String? registrationClientName,
    McpOAuthTokenEndpointAuthMethod? registrationTokenEndpointAuthMethod,
  }) async {
    final config = McpServerConfig.fromJson({
      'name': serverName,
      ...draftConfig,
    });
    final oauth = _runtimeStringMap(secretMutations['oauth']);
    return _mcpOAuthService.start(
      config: config,
      clientId: clientId,
      clientSecret: clientSecret ?? oauth['client_secret'],
      scopes: scopes,
      redirect: redirect,
      resourceIndicator: resourceIndicator,
      offlineAccess: offlineAccess,
      registrationClientName: registrationClientName,
      registrationTokenEndpointAuthMethod: registrationTokenEndpointAuthMethod,
    );
  }

  Map<String, dynamic> mcpOAuthStatus(String flowId) =>
      _mcpOAuthService.status(flowId);

  Future<Map<String, dynamic>> cancelMcpOAuth(String flowId) =>
      _mcpOAuthService.cancel(flowId);

  Future<Map<String, dynamic>> completeMcpOAuth({
    required String flowId,
    required String scope,
    String? workspaceId,
    required Map<String, dynamic> config,
  }) async {
    final grant = _mcpOAuthService.consumeApproved(flowId);
    final normalized = Map<String, dynamic>.from(config);
    final draft = McpServerConfig.fromJson(normalized);
    // The approved flow names the exact resource it signed in for; a draft for
    // another address (or another kind of sign-in) never receives its grant,
    // before any save or vault write.
    if (draft.authType != McpAuthType.oauth ||
        grant.resource == null ||
        !McpServerConfig.sameOAuthResource(grant.resource!, draft.serverUrl)) {
      throw const FormatException(
        'The approved sign-in does not belong to this server address.',
      );
    }
    // The flat aliases take precedence in fromJson; only the grant may set
    // the metadata used to send its refresh credential.
    normalized
      ..remove('oauthClientId')
      ..remove('oauthAuthUrl')
      ..remove('oauthTokenUrl')
      ..remove('oauthGrantedScopes')
      ..remove('oauthTokenEndpointAuthMethod')
      ..remove('oauthResourceIndicatorsSupported')
      ..remove('tokenExpiry');
    normalized['oauth'] = {
      ...Map<String, dynamic>.from(normalized['oauth'] as Map? ?? const {})
        ..remove('authUrl'),
      'clientId': grant.clientId,
      'authorizationUrl': grant.authorizationUrl,
      'tokenUrl': grant.tokenUrl,
      // The scopes the provider reported granting travel as non-secret
      // metadata, so the surface can show what was actually approved. The key
      // is always written, because an empty list means the provider reported
      // none and must replace a previous grant instead of inheriting it.
      'grantedScopes': grant.scopes,
      // The RFC 8707 decision travels with the grant, so a refresh repeats the
      // same choice instead of introducing a token parameter the provider never
      // accepted. It is non-secret: it says whether an indicator was sent, not
      // what it was.
      'resourceIndicatorsSupported': grant.resourceIndicatorsSupported,
      // The authentication method the grant used travels as non-secret flow
      // metadata so a refresh sends a confidential secret the same way.
      'tokenEndpointAuthMethod': grant.authMethod.wireName,
      // Always stated: a grant that returned no expiry must not inherit the
      // previous one.
      'tokenExpiry': grant.expiresIn == null
          ? null
          : DateTime.now()
                .add(Duration(seconds: grant.expiresIn!))
                .toUtc()
                .toIso8601String(),
    };
    normalized['_secretMutations'] = {
      'oauth': {
        'access_token': grant.accessToken,
        if (grant.refreshToken != null) 'refresh_token': grant.refreshToken,
        if (grant.clientSecret != null) 'client_secret': grant.clientSecret,
      },
      // A fresh grant replaces the old token set; whatever it omits is gone.
      if (grant.refreshToken == null) 'reset_refresh_token': true,
      if (grant.clientSecret == null) 'reset_client_secret': true,
    };
    return saveMcpServer(
      scope: scope,
      workspaceId: workspaceId,
      config: normalized,
      approvedOAuthResourceUrl: grant.resource,
    );
  }

  /// Removes every stored OAuth credential for one connector.
  ///
  /// The write goes through the ordinary save mutation with an explicit reset,
  /// so no second configuration model appears: the document keeps its client
  /// identity, endpoints, enablement, and tool selection, and the vault entries
  /// are deleted in the same mutation.
  Future<Map<String, dynamic>> revokeMcpAuthorization({
    required String scope,
    String? workspaceId,
    required String serverName,
  }) async {
    final server = await _serverForScope(
      serverName: serverName,
      scope: scope,
      workspaceId: workspaceId,
    );
    final snapshot = await saveMcpServer(
      scope: scope,
      workspaceId: workspaceId,
      config: {
        'name': server.name,
        // The snapshot is ref-free: revocation clears the credentials through
        // the reset mutation instead of re-submitting their vault handles.
        ...server.toSnapshotJson(),
        '_secretMutations': const {'reset_oauth': true},
      },
    );
    await _mcpRuntimeManager.forgetServer(server.name);
    return snapshot;
  }

  Future<Map<String, dynamic>> inspectMcpServer({
    required String serverName,
    String scope = 'effective',
    String? workspaceId,
  }) => inspectMcpDraft(
    serverName: serverName,
    scope: scope,
    workspaceId: workspaceId,
  );

  Future<Map<String, dynamic>> inspectMcpDraft({
    required String serverName,
    String scope = 'effective',
    String? workspaceId,
    Map<String, dynamic>? draftConfig,
    Map<String, dynamic> secretMutations = const {},
  }) async {
    final settingsStore = SanadSettingsStore(homeDirectoryPath: _sanadHome);
    final normalizedScope = _normalizeMcpScope(scope);
    final resolvedWorkspaceId = workspaceId == null
        ? null
        : _getWorkspaceRecordById(workspaceId)?['id'] as String?;
    final resolvedWorkspacePath = workspaceId == null
        ? null
        : await _resolveWorkspacePathById(workspaceId);
    final servers = switch (normalizedScope) {
      'global' => await settingsStore.readUserMcpServers(),
      'workspace' =>
        resolvedWorkspacePath == null
            ? const <McpServerConfig>[]
            : await settingsStore.readWorkspaceMcpServers(
                resolvedWorkspacePath,
              ),
      _ => await settingsStore.readEffectiveMcpServers(
        workspacePath: resolvedWorkspacePath,
      ),
    };

    final existing = servers
        .where(
          (entry) =>
              entry.name.trim().toLowerCase() ==
              serverName.trim().toLowerCase(),
        )
        .firstOrNull;
    McpServerConfig? server;
    Map<String, String>? transientHeaders;
    Map<String, String>? transientEnvironment;
    if (draftConfig != null) {
      _validateProtocolEra(draftConfig);
      final draft = Map<String, dynamic>.from(draftConfig);
      _stripOAuthResourceBinding(draft);
      server = McpServerConfig.fromJson({'name': serverName, ...draft});
      _requireNoSecretRefs(server);
      server = existing != null
          ? _boundToStored(existing, server, {'name': serverName, ...draft})
          : bindMcpSecretArguments(server);
      final transientBearer = secretMutations['bearer_token'];
      const McpConfigCodec().validate(
        server,
        allowMissingBearer:
            transientBearer is String && transientBearer.isNotEmpty,
      );
      transientHeaders = {
        ...settingsStore.resolveHeaders(server),
        ..._runtimeStringMap(secretMutations['secret_headers']),
        if (transientBearer is String && transientBearer.isNotEmpty)
          'Authorization': 'Bearer $transientBearer',
      };
      transientEnvironment = {
        ...settingsStore.resolveEnvironment(server),
        ..._runtimeStringMap(secretMutations['secret_env']),
      };
    } else {
      server = existing;
    }
    if (server == null) {
      throw StateError("MCP server '$serverName' not found.");
    }

    final result = await _mcpRuntimeManager.verifyMcpConnection(
      server,
      resolvedHeaders: transientHeaders,
      resolvedEnvironment: transientEnvironment,
      workspacePath: resolvedWorkspacePath,
    );
    return {
      'name': server.name,
      'scope': normalizedScope,
      'workspace_id': resolvedWorkspaceId,
      'success': result.success,
      if (result.transport != null) 'transport': result.transport!.name,
      'auth_state': result.authState,
      if (result.error != null) 'error': result.error,
      'tools': (result.tools ?? const <Tool>[])
          .map(
            (tool) => {
              'name': tool.name,
              'description': tool.description ?? '',
              'input_schema': Map<String, dynamic>.from(tool.inputSchema),
            },
          )
          .toList(growable: false),
    };
  }

  Future<List<McpServerConfig>> _serversForScope({
    required String scope,
    String? workspaceId,
  }) async {
    final settingsStore = SanadSettingsStore(homeDirectoryPath: _sanadHome);
    final normalizedScope = _normalizeMcpScope(scope);
    final workspacePath = workspaceId == null
        ? null
        : await _resolveWorkspacePathById(workspaceId);
    return switch (normalizedScope) {
      'global' => settingsStore.readUserMcpServers(),
      'workspace' =>
        workspacePath == null
            ? Future.value(const <McpServerConfig>[])
            : settingsStore.readWorkspaceMcpServers(workspacePath),
      _ => settingsStore.readEffectiveMcpServers(workspacePath: workspacePath),
    };
  }

  Future<McpServerConfig> _serverForScope({
    required String serverName,
    required String scope,
    String? workspaceId,
  }) async {
    final normalizedName = serverName.trim().toLowerCase();
    final server =
        (await _serversForScope(scope: scope, workspaceId: workspaceId))
            .where((entry) => entry.name.trim().toLowerCase() == normalizedName)
            .firstOrNull;
    if (server == null) throw StateError("MCP server '$serverName' not found.");
    return server;
  }

  /// Removes both draft spellings of the sign-in's resource binding.
  ///
  /// The binding is daemon-owned: only a completed flow writes it (as
  /// `approvedOAuthResourceUrl`), so a save or a probe never accepts one from
  /// the draft, and the stored value survives an ordinary same-identity save.
  static void _stripOAuthResourceBinding(Map<String, dynamic> json) {
    json.remove('oauthResourceUrl');
    final oauth = json['oauth'];
    if (oauth is Map) {
      json['oauth'] = Map<String, dynamic>.from(oauth)..remove('resourceUrl');
    }
  }

  /// Whether [draft] still names the connector stored as [stored].
  ///
  /// Identity is the resource address, a stated token address, the transport,
  /// the kind of sign-in, and the executed program: the command plus, for the
  /// runners and interpreters that choose it inside the arguments, that
  /// target ([executedMcpProgram]). Ordinary arguments after the target are
  /// not identity. Credentials and daemon-owned OAuth state belong to that
  /// identity, so any difference means a different connector. An omitted
  /// token address is inherited; an explicitly null one is a change.
  bool _sameConnectorIdentity(
    McpServerConfig stored,
    McpServerConfig draft,
    Map<String, dynamic> json,
  ) {
    final oauth = json['oauth'];
    final statesTokenUrl = json.containsKey('oauthTokenUrl') ||
        (oauth is Map && oauth.containsKey('tokenUrl'));
    return stored.serverUrl == draft.serverUrl &&
        stored.command == draft.command &&
        executedMcpProgram(stored) == executedMcpProgram(draft) &&
        (!statesTokenUrl || stored.oauthTokenUrl == draft.oauthTokenUrl) &&
        stored.transport == draft.transport &&
        stored.authType == draft.authType;
  }

  /// [draft] bound to the connector stored as [stored].
  ///
  /// Stored credentials and omitted OAuth fields belong to the identity above:
  /// they are inherited only while it is unchanged. A changed identity keeps
  /// the draft's own settings and fresh completion metadata but never the
  /// stored references or omitted grant state; the caller cleans what is left
  /// unreferenced. A stored HTTPS connector is refused when the draft says HTTP.
  McpServerConfig _boundToStored(
    McpServerConfig stored,
    McpServerConfig draft,
    Map<String, dynamic> json,
  ) {
    _requireNoSchemeDowngrade(stored, draft);
    final oauth = json['oauth'];
    bool states(String field) =>
        json.containsKey(field == 'tokenExpiry'
            ? field
            : 'oauth${field[0].toUpperCase()}${field.substring(1)}') ||
        (oauth is Map &&
            (oauth.containsKey(field) ||
                (field == 'authUrl' && oauth.containsKey('authorizationUrl'))));
    T? inherit<T>(String field, T? storedValue) =>
        states(field) ? null : storedValue;
    final bound = _sameConnectorIdentity(stored, draft, json)
        ? bindMcpSecretArguments(draft, stored: stored).copyWith(
            bearerTokenRef: stored.bearerTokenRef,
            secretEnv: {...stored.secretEnv, ...draft.secretEnv},
            secretHeaders: {...stored.secretHeaders, ...draft.secretHeaders},
            oauthClientSecretRef: stored.oauthClientSecretRef,
            oauthAccessTokenRef: stored.oauthAccessTokenRef,
            oauthRefreshTokenRef: stored.oauthRefreshTokenRef,
            oauthResourceUrl: inherit('resourceUrl', stored.oauthResourceUrl),
            oauthClientId: inherit('clientId', stored.oauthClientId),
            oauthAuthUrl: inherit('authUrl', stored.oauthAuthUrl),
            oauthTokenUrl: inherit('tokenUrl', stored.oauthTokenUrl),
            oauthGrantedScopes: inherit('grantedScopes', stored.oauthGrantedScopes),
            oauthTokenEndpointAuthMethod: inherit('tokenEndpointAuthMethod', stored.oauthTokenEndpointAuthMethod),
            oauthResourceIndicatorsSupported: inherit('resourceIndicatorsSupported', stored.oauthResourceIndicatorsSupported),
            tokenExpiry: inherit('tokenExpiry', stored.tokenExpiry),
          )
        : bindMcpSecretArguments(draft);
    return bound.copyWith(
      // Per-server preferences follow the name, not the connector identity.
      toolSelection: json.containsKey('toolSelection') ? null : stored.toolSelection,
      protocolEra: json.containsKey('protocolEra') ? null : stored.protocolEra,
    );
  }

  /// Refuses a draft that would move a stored HTTPS connector to plain HTTP.
  void _requireNoSchemeDowngrade(
    McpServerConfig stored,
    McpServerConfig draft,
  ) {
    if (Uri.tryParse(stored.serverUrl)?.scheme != 'https' ||
        Uri.tryParse(draft.serverUrl)?.scheme != 'http') {
      return;
    }
    throw const FormatException(
      'An HTTPS connector cannot be changed to HTTP. Remove it and add the '
      'plain-HTTP address as a new server.',
    );
  }

  Map<String, dynamic> _encodeMcpServerEntry({
    required McpServerConfig server,
    required String source,
    required String? workspaceId,
  }) {
    return {
      'name': server.name,
      'source': source,
      'workspace_id': workspaceId,
      'config': server.toSnapshotJson(),
    };
  }

  String _normalizeMcpScope(String scope) {
    final normalized = scope.trim().toLowerCase();
    switch (normalized) {
      case 'global':
      case 'workspace':
      case 'effective':
        return normalized;
      default:
        throw FormatException('Unsupported MCP scope: $scope');
    }
  }

  Future<String?> _resolveWorkspacePathForMcpMutation({
    required String scope,
    required String? workspaceId,
  }) async {
    if (scope != 'workspace') {
      return workspaceId == null
          ? null
          : _resolveWorkspacePathById(workspaceId);
    }

    final resolvedWorkspacePath = workspaceId == null
        ? await _resolveWorkspacePath(_currentWorkspacePath ?? '')
        : await _resolveWorkspacePathById(workspaceId);
    if (resolvedWorkspacePath == null) {
      throw StateError('Workspace scope requires a selected workspace.');
    }
    return resolvedWorkspacePath;
  }

  Future<Map<String, dynamic>> _readMcpDocumentForScope({
    required SanadSettingsStore settingsStore,
    required String scope,
    required String? workspacePath,
  }) async {
    switch (scope) {
      case 'global':
        return settingsStore.readUserMcpConfigDocument();
      case 'workspace':
        return settingsStore.readWorkspaceMcpConfigDocument(workspacePath!);
      default:
        throw const FormatException('Effective MCP scope is read-only.');
    }
  }

  Future<void> _writeMcpDocumentForScope({
    required SanadSettingsStore settingsStore,
    required String scope,
    required String? workspacePath,
    required Map<String, dynamic> document,
  }) async {
    switch (scope) {
      case 'global':
        await settingsStore.saveUserMcpConfigDocument(document);
        return;
      case 'workspace':
        await settingsStore.saveWorkspaceMcpConfigDocument(
          workspacePath!,
          document,
        );
        return;
      default:
        throw const FormatException('Effective MCP scope is read-only.');
    }
  }

  Map<String, String> _runtimeStringMap(Object? raw) {
    if (raw is! Map) return const {};
    return raw.map((key, value) => MapEntry(key.toString(), value.toString()));
  }
}
