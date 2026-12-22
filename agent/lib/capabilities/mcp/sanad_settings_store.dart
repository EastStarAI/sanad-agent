import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/sanad_home/sanad_home_bootstrap.dart';

import 'mcp_secret_store.dart';
import 'mcp_server_config.dart';
import 'workspace_settings_home.dart';

/// One settings document of one scope: where it lives owns how it is read and
/// written, so no caller chooses a file path or a writer.
class _SettingsDocument {
  const _SettingsDocument({required this.read, required this.write});

  final Future<Map<String, dynamic>> Function() read;
  final Future<void> Function(Map<String, dynamic> document) write;
}

class SanadSettingsStore {
  const SanadSettingsStore({
    this.homeDirectoryPath,
    this.workspaceSettingsHome,
  });

  final String? homeDirectoryPath;

  /// Overrides the workspace document owner, for a caller that resolves one
  /// workspace identity itself. The default derives it from the Home.
  final WorkspaceSettingsHome? workspaceSettingsHome;

  McpSecretStore get _secrets =>
      McpSecretStore(homeDirectoryPath: _resolveSanadHomeDirectory());

  Future<List<McpServerConfig>> readUserMcpServers() async =>
      parseMcpServersDocument(await readUserMcpConfigDocument());

  Future<List<McpServerConfig>> readWorkspaceMcpServers(
    String workspacePath,
  ) async => parseMcpServersDocument(
    await readWorkspaceMcpConfigDocument(workspacePath),
  );

  Future<List<McpServerConfig>> readEffectiveMcpServers({
    String? workspacePath,
  }) async {
    final merged = <String, McpServerConfig>{};
    for (final server in await readUserMcpServers()) {
      merged[server.name.trim().toLowerCase()] = server;
    }
    final workspace = workspacePath?.trim() ?? '';
    if (workspace.isNotEmpty) {
      for (final server in await readWorkspaceMcpServers(workspace)) {
        merged[server.name.trim().toLowerCase()] = server;
      }
    }
    return merged.values.toList(growable: false);
  }

  Future<Map<String, dynamic>> readUserMcpConfigDocument() =>
      _readAndMigrateMcpDocument(_userConnectorDocument());

  Future<void> saveUserMcpConfigDocument(Map<String, dynamic> document) =>
      _userConnectorDocument().write(document);

  Future<Map<String, dynamic>> readWorkspaceMcpConfigDocument(
    String workspacePath,
  ) => _readAndMigrateMcpDocument(
    _workspaceDocument(
      workspacePath,
      WorkspaceSettingsHome.connectorDocumentName,
    ),
  );

  Future<void> saveWorkspaceMcpConfigDocument(
    String workspacePath,
    Map<String, dynamic> document,
  ) => _workspaceDocument(
    workspacePath,
    WorkspaceSettingsHome.connectorDocumentName,
  ).write(document);

  /// The agent-level settings document at the root of the Agent Home.
  ///
  /// It is the companion of each workspace's `settings.json`: global decisions
  /// (the tool baseline) live here, workspace documents only narrow them.
  Future<Map<String, dynamic>> readAgentSettingsDocument() =>
      _agentSettingsDocument().read();

  Future<void> saveAgentSettingsDocument(Map<String, dynamic> settings) =>
      _agentSettingsDocument().write(settings);

  Future<Map<String, dynamic>> readWorkspaceSettingsDocument(
    String workspacePath,
  ) => _workspaceDocument(
    workspacePath,
    WorkspaceSettingsHome.settingsDocumentName,
  ).read();

  Future<void> saveWorkspaceSettingsDocument(
    String workspacePath,
    Map<String, dynamic> settings,
  ) => _workspaceDocument(
    workspacePath,
    WorkspaceSettingsHome.settingsDocumentName,
  ).write(settings);

  Map<String, dynamic> encodeMcpServersDocument(
    List<McpServerConfig> servers,
  ) => {'mcpServers': _encodeMcpServers(servers)};

  Map<String, dynamic> encodeMcpSnapshotDocument(
    List<McpServerConfig> servers,
  ) => {'mcpServers': _encodeMcpServers(servers, snapshot: true)};

  List<McpServerConfig> parseMcpServersDocument(
    Map<String, dynamic> document,
  ) => _parseMcpServers(document['mcpServers'] ?? document['mcp_servers']);

  Future<McpServerConfig> applySecretMutations(
    McpServerConfig config,
    Map<String, dynamic> mutations,
  ) async {
    var next = config;
    final bearer = mutations['bearer_token'];
    if (bearer is String && bearer.isNotEmpty) {
      next = next.copyWith(
        bearerTokenRef: await _secrets.put(
          bearer,
          existingRef: config.bearerTokenRef,
        ),
      );
    } else if (mutations['remove_bearer'] == true) {
      await _secrets.remove(config.bearerTokenRef);
      next = next.copyWith(clearBearerToken: true);
    }

    final secretHeaders = _stringMap(mutations['secret_headers']);
    if (secretHeaders.isNotEmpty) {
      final refs = await _secrets.putMany(
        secretHeaders,
        existingRefs: config.secretHeaders,
      );
      next = next.copyWith(secretHeaders: {...config.secretHeaders, ...refs});
    }
    final removedHeaders = _stringList(mutations['remove_secret_headers']);
    if (removedHeaders.isNotEmpty) {
      final refs = Map<String, String>.from(next.secretHeaders);
      for (final name in removedHeaders) {
        await _secrets.remove(refs.remove(name));
      }
      next = next.copyWith(secretHeaders: refs);
    }

    final secretEnv = _stringMap(mutations['secret_env']);
    if (secretEnv.isNotEmpty) {
      final refs = await _secrets.putMany(
        secretEnv,
        existingRefs: config.secretEnv,
      );
      next = next.copyWith(secretEnv: {...config.secretEnv, ...refs});
    }
    final removedEnv = _stringList(mutations['remove_secret_env']);
    if (removedEnv.isNotEmpty) {
      final refs = Map<String, String>.from(next.secretEnv);
      for (final name in removedEnv) {
        await _secrets.remove(refs.remove(name));
      }
      next = next.copyWith(secretEnv: refs);
    }

    final oauth = _stringMap(mutations['oauth']);
    if (mutations['reset_oauth'] == true) {
      // Revocation: every OAuth credential this connector held is deleted from
      // the vault and detached from configuration. The client identity,
      // endpoints, enablement, and tool selection are untouched, so the entry
      // reads as needing sign-in instead of becoming a new server.
      await _secrets.remove(config.oauthClientSecretRef);
      await _secrets.remove(config.oauthAccessTokenRef);
      await _secrets.remove(config.oauthRefreshTokenRef);
      next = next.copyWith(clearOAuthCredentials: true);
    }
    if (oauth['client_secret'] case final value?) {
      next = next.copyWith(
        oauthClientSecretRef: await _secrets.put(
          value,
          existingRef: config.oauthClientSecretRef,
        ),
      );
    }
    if (oauth['access_token'] case final value?) {
      next = next.copyWith(
        oauthAccessTokenRef: await _secrets.put(
          value,
          existingRef: config.oauthAccessTokenRef,
        ),
      );
    }
    if (oauth['refresh_token'] case final value?) {
      next = next.copyWith(
        oauthRefreshTokenRef: await _secrets.put(
          value,
          existingRef: config.oauthRefreshTokenRef,
        ),
      );
    }
    return next;
  }

  /// Upper bound on any single connector document read for reference cleanup.
  static const int maxReferencedDocumentBytes = 4 * 1024 * 1024;

  /// Upper bound on workspace connector documents read for reference cleanup.
  static const int maxReferencedDocuments = 4096;

  /// Upper bound on all workspace connector document bytes read in one scan.
  static const int maxReferencedTotalBytes = 64 * 1024 * 1024;

  /// Collects every `mcp-secret://` reference in the user connector document
  /// and every workspace connector document under the Agent Home.
  ///
  /// Each document is scanned recursively in its parsed form so a reference
  /// kept in any configuration field (or a document this build only partially
  /// parses) is still protected from cleanup. Only immediate workspace
  /// settings folders are visited — one `mcp_config.json` each — so an
  /// unrelated managed workspace tree is never read or re-permissioned, and
  /// document count/size bounds fail closed. A workspace directory whose
  /// migration is not recorded complete throws too, because its project-folder
  /// document may still name references the Home copy does not hold.
  /// Unreadable, malformed, or oversized documents throw; callers skip pruning
  /// rather than risk deleting a live secret.
  Future<Set<String>> collectReferencedMcpSecretRefs() async {
    final references = <String>{};
    void scan(Object? node) {
      if (node is String) {
        if (McpSecretStore.isReference(node)) references.add(node);
        return;
      }
      if (node is Map) {
        for (final entry in node.entries) {
          scan(entry.key);
          scan(entry.value);
        }
        return;
      }
      if (node is List) {
        for (final item in node) {
          scan(item);
        }
      }
    }

    final userDocument = await readUserMcpConfigDocument();
    if (utf8.encode(jsonEncode(userDocument)).length >
        maxReferencedDocumentBytes) {
      throw const FormatException(
        'The user connector document exceeds the cleanup scan bound.',
      );
    }
    scan(userDocument);

    final boundary = SanadHomeBootstrap.atRoot(
      _resolveSanadHomeDirectory(),
      scope: SanadHomeScope.identity,
    );
    final workspaceDirectoryNames = boundary.listChildDirectoryNamesSync(
      WorkspaceSettingsHome.documentsDirectoryName,
    );
    if (workspaceDirectoryNames.length > maxReferencedDocuments) {
      throw const FormatException(
        'The workspace connector documents exceed the cleanup scan bound.',
      );
    }
    final fileName = WorkspaceSettingsHome.connectorDocumentName;
    var totalBytes = 0;
    for (final directoryName in workspaceDirectoryNames) {
      final directory = p.join(
        WorkspaceSettingsHome.documentsDirectoryName,
        directoryName,
      );
      final relative = p.join(directory, fileName);
      final hasHomeDocument =
          boundary.fileExists(relative) ||
          boundary.fileExists(
            p.join(directory, WorkspaceSettingsHome.settingsDocumentName),
          );
      // A workspace whose migration is not recorded complete may still name
      // references from its project-folder document, which the Home copy does
      // not hold yet. The reference set is unknowable then, so nothing is
      // pruned: a leftover secret is acceptable, a lost sign-in is not. An
      // unrelated managed tree holds no Home document and is left alone.
      if (hasHomeDocument &&
          !boundary.fileExists(
            p.join(directory, WorkspaceSettingsHome.migrationMarkerName),
          )) {
        throw const FormatException(
          'A workspace connector document may still be pending migration.',
        );
      }
      if (!boundary.fileExists(relative)) continue;
      final length = boundary.secretFileLength(relative);
      if (length == null) continue;
      if (length > maxReferencedDocumentBytes) {
        throw const FormatException(
          'A workspace connector document exceeds the cleanup scan bound.',
        );
      }
      totalBytes += length;
      if (totalBytes > maxReferencedTotalBytes) {
        throw const FormatException(
          'The workspace connector documents exceed the cleanup scan bound.',
        );
      }
      scan(
        WorkspaceSettingsHome.decodeDocument(
          utf8.decode(boundary.readSecretBytes(relative)),
        ),
      );
    }
    return references;
  }

  Map<String, String> resolveHeaders(McpServerConfig config) {
    final result = <String, String>{
      ...config.headers,
      ..._secrets.resolveMany(config.secretHeaders),
    };
    final reference = config.authType == McpAuthType.bearer
        ? config.bearerTokenRef
        : config.authType == McpAuthType.oauth
        ? config.oauthAccessTokenRef
        : null;
    final token = _secrets.resolve(reference);
    if (token != null) result['Authorization'] = 'Bearer $token';
    return result;
  }

  String? resolveOAuthRefreshToken(McpServerConfig config) =>
      _secrets.resolve(config.oauthRefreshTokenRef);

  String? resolveOAuthClientSecret(McpServerConfig config) =>
      _secrets.resolve(config.oauthClientSecretRef);

  List<String> resolveArguments(McpServerConfig config) {
    if (config.secretArgs.isEmpty) return config.args;
    final resolved = List<String>.from(config.args);
    for (final entry in config.secretArgs.entries) {
      if (entry.key < 0 || entry.key >= resolved.length) {
        throw StateError('MCP secret argument index ${entry.key} is invalid.');
      }
      final value = _secrets.resolve(entry.value);
      if (value == null) {
        throw StateError('MCP secret argument ${entry.key} is unavailable.');
      }
      resolved[entry.key] = value;
    }
    return resolved;
  }

  Map<String, String> resolveEnvironment(McpServerConfig config) => {
    ...config.env,
    ..._secrets.resolveMany(config.secretEnv),
  };

  /// Previous project-folder directory of a workspace's Sanad documents.
  ///
  /// Read-only since the move under the Agent Home: the one-time migration
  /// reads this folder, and no code path writes it any more.
  static Directory sanadDirectoryForWorkspace(String workspacePath) =>
      WorkspaceSettingsHome.legacyDirectory(workspacePath);

  static File settingsFileForWorkspace(String workspacePath) =>
      WorkspaceSettingsHome.legacyDocument(
        workspacePath,
        WorkspaceSettingsHome.settingsDocumentName,
      );

  static File mcpConfigFileForWorkspace(String workspacePath) =>
      WorkspaceSettingsHome.legacyDocument(
        workspacePath,
        WorkspaceSettingsHome.connectorDocumentName,
      );

  Future<Map<String, dynamic>> _readAndMigrateMcpDocument(
    _SettingsDocument document,
  ) async {
    final original = await document.read();
    if (original.isEmpty) return original;
    final root = original['mcpServers'] ?? original['mcp_servers'];
    if (root is! Map) return original;

    var changed = false;
    final migrated = <String, dynamic>{};
    for (final entry in root.entries) {
      if (entry.value is! Map) continue;
      final server = Map<String, dynamic>.from(entry.value as Map);
      final oauth = server['oauth'] is Map
          ? Map<String, dynamic>.from(server['oauth'] as Map)
          : <String, dynamic>{};

      Future<String?> migrateValue(Object? raw, String? existingRef) async {
        if (raw is! String || raw.isEmpty) return existingRef;
        changed = true;
        return _secrets.put(raw, existingRef: existingRef);
      }

      final bearerRaw =
          server.remove('bearerToken') ?? server.remove('bearer_token');
      final bearerRef = await migrateValue(
        bearerRaw,
        server['bearerTokenRef'] as String?,
      );
      if (bearerRef != null) server['bearerTokenRef'] = bearerRef;

      final clientSecret =
          server.remove('oauthClientSecret') ?? oauth.remove('clientSecret');
      final accessToken =
          server.remove('accessToken') ?? oauth.remove('accessToken');
      final refreshToken =
          server.remove('refreshToken') ?? oauth.remove('refreshToken');
      final clientSecretRef = await migrateValue(
        clientSecret,
        oauth['clientSecretRef'] as String?,
      );
      final accessTokenRef = await migrateValue(
        accessToken,
        oauth['accessTokenRef'] as String?,
      );
      final refreshTokenRef = await migrateValue(
        refreshToken,
        oauth['refreshTokenRef'] as String?,
      );
      if (clientSecretRef != null) oauth['clientSecretRef'] = clientSecretRef;
      if (accessTokenRef != null) oauth['accessTokenRef'] = accessTokenRef;
      if (refreshTokenRef != null) oauth['refreshTokenRef'] = refreshTokenRef;
      if (oauth.isNotEmpty) server['oauth'] = oauth;

      final headers = _stringMap(server['headers']);
      final secretHeaders = _stringMap(server['secretHeaders']);
      for (final header in headers.keys.toList()) {
        if (header.toLowerCase() == 'authorization') {
          secretHeaders[header] = await _secrets.put(
            headers.remove(header)!,
            existingRef: secretHeaders[header],
          );
          changed = true;
        }
      }
      if (headers.isNotEmpty) {
        server['headers'] = headers;
      } else {
        server.remove('headers');
      }
      if (secretHeaders.isNotEmpty) server['secretHeaders'] = secretHeaders;

      final env = _stringMap(server['env']);
      final secretEnv = _stringMap(server['secretEnv']);
      for (final key in env.keys.toList()) {
        if (_likelySecretKey.hasMatch(key)) {
          secretEnv[key] = await _secrets.put(
            env.remove(key)!,
            existingRef: secretEnv[key],
          );
          changed = true;
        }
      }
      if (env.isNotEmpty) {
        server['env'] = env;
      } else {
        server.remove('env');
      }
      if (secretEnv.isNotEmpty) server['secretEnv'] = secretEnv;

      final args = _stringList(server['args']).toList(growable: false);
      final secretArgs = _indexedStringMap(server['secretArgs']);
      for (var index = 0; index < args.length - 1; index++) {
        if (!_secretArgumentFlags.contains(args[index].toLowerCase())) continue;
        final valueIndex = index + 1;
        final rawValue = args[valueIndex];
        if (rawValue.isEmpty ||
            rawValue == '<secret>' ||
            McpSecretStore.isReference(rawValue)) {
          continue;
        }
        secretArgs[valueIndex] = await _secrets.put(
          rawValue,
          existingRef: secretArgs[valueIndex],
        );
        args[valueIndex] = '<secret>';
        changed = true;
      }
      if (args.isNotEmpty) server['args'] = args;
      if (secretArgs.isNotEmpty) {
        server['secretArgs'] = {
          for (final item in secretArgs.entries)
            item.key.toString(): item.value,
        };
      }

      migrated[entry.key.toString()] = server;
    }
    if (!changed) return original;
    final next = Map<String, dynamic>.from(original)
      ..remove('mcp_servers')
      ..['mcpServers'] = migrated;
    await document.write(next);
    return next;
  }

  /// The agent-level settings document at the root of the Agent Home.
  ///
  /// Same owner, same boundary, and same permissions as the workspace
  /// documents: only the scope differs.
  _SettingsDocument _agentSettingsDocument() {
    const name = WorkspaceSettingsHome.settingsDocumentName;
    final boundary = SanadHomeBootstrap.atRoot(
      _resolveSanadHomeDirectory(),
      scope: SanadHomeScope.identity,
    );
    return _SettingsDocument(
      read: () async => boundary.fileExists(name)
          ? WorkspaceSettingsHome.decodeDocument(
              utf8.decode(boundary.readSecretBytes(name)),
            )
          : <String, dynamic>{},
      write: (document) => boundary.writeConfigText(
        name,
        WorkspaceSettingsHome.encodeDocument(document),
      ),
    );
  }

  /// The user-scope connector document at the root of the Agent Home.
  _SettingsDocument _userConnectorDocument() {
    const name = WorkspaceSettingsHome.connectorDocumentName;
    final boundary = SanadHomeBootstrap.atRoot(
      _resolveSanadHomeDirectory(),
      scope: SanadHomeScope.identity,
    );
    return _SettingsDocument(
      read: () async => boundary.fileExists(name)
          ? WorkspaceSettingsHome.decodeDocument(
              utf8.decode(boundary.readSecretBytes(name)),
            )
          : <String, dynamic>{},
      write: (document) => boundary.writeConfigText(
        name,
        WorkspaceSettingsHome.encodeDocument(document),
      ),
    );
  }

  /// One workspace-scoped document, owned by the Home of the resolved Agent.
  _SettingsDocument _workspaceDocument(
    String workspacePath,
    String documentName,
  ) {
    final home =
        workspaceSettingsHome ??
        WorkspaceSettingsHome(homeDirectoryPath: _resolveSanadHomeDirectory());
    return _SettingsDocument(
      read: () => home.readDocument(workspacePath, documentName),
      write: (document) =>
          home.writeDocument(workspacePath, documentName, document),
    );
  }

  String _resolveSanadHomeDirectory() =>
      homeDirectoryPath?.trim().isNotEmpty == true
      ? homeDirectoryPath!.trim()
      : getSanadHome();

  List<McpServerConfig> _parseMcpServers(Object? rawValue) {
    if (rawValue is List) {
      return rawValue
          .whereType<Map>()
          .map(
            (item) => McpServerConfig.fromJson(Map<String, dynamic>.from(item)),
          )
          .toList(growable: false);
    }
    if (rawValue is! Map) return const [];
    return rawValue.entries
        .where((entry) => entry.value is Map)
        .map((entry) {
          final json = Map<String, dynamic>.from(entry.value as Map)
            ..putIfAbsent('name', () => entry.key.toString());
          return McpServerConfig.fromJson(json);
        })
        .toList(growable: false);
  }

  Map<String, dynamic> _encodeMcpServers(
    List<McpServerConfig> servers, {
    bool snapshot = false,
  }) => {
    for (final server in servers)
      server.name: snapshot ? server.toSnapshotJson() : server.toConfigJson(),
  };

  static Map<String, String> _stringMap(Object? value) => value is Map
      ? value.map((key, item) => MapEntry(key.toString(), item.toString()))
      : <String, String>{};

  static List<String> _stringList(Object? value) => value is List
      ? value.map((item) => item.toString()).toList(growable: false)
      : const [];

  static Map<int, String> _indexedStringMap(Object? value) {
    if (value is! Map) return <int, String>{};
    final result = <int, String>{};
    for (final entry in value.entries) {
      final index = int.tryParse(entry.key.toString());
      if (index != null) result[index] = entry.value.toString();
    }
    return result;
  }

  static const _secretArgumentFlags = {
    '--api-key',
    '--apikey',
    '--api_key',
    '--token',
    '--access-token',
    '--access_token',
    '--client-secret',
    '--client_secret',
    '--password',
  };

  static final RegExp _likelySecretKey = RegExp(
    r'(token|secret|password|passwd|api[_-]?key|credential)',
    caseSensitive: false,
  );
}
