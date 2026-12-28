import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/sanad_home/sanad_home_boundary.dart';
import 'package:sanad_agent/core/sanad_home/sanad_home_bootstrap.dart';
import 'package:sanad_agent/evolution/session_manager.dart';

/// Resolves the stable id of the registered workspace whose folder is
/// [canonicalPath], or `null` when that folder is not a registered workspace.
typedef RegisteredWorkspaceIdLookup = String? Function(String canonicalPath);

/// Owns the location, the one-time migration, and the boundary access of the
/// settings documents that belong to one workspace.
///
/// A workspace's documents live under the resolved Agent Home, in
/// `<SANAD_HOME>/workspaces/<workspace-id>/`: `settings.json` and the connector
/// document (`mcp_config.json`) beside it. Nothing here writes inside the
/// user's project folder. The previous location (`<workspace>/.sanad/`) is read
/// at most once, for migration, and is never written, so a completed migration
/// makes the project folder read-only for workspace settings.
///
/// Every read and write flows through [SanadHomeBootstrap], which owns path
/// containment, atomic replacement, and owner-only permissions. The only raw
/// file access is the read of the previous location, which sits outside the
/// Home and therefore cannot be reached through the boundary.
class WorkspaceSettingsHome {
  WorkspaceSettingsHome({
    required String homeDirectoryPath,
    RegisteredWorkspaceIdLookup? registeredWorkspaceId,
  }) : homeDirectoryPath = homeDirectoryPath.trim(),
       _registeredWorkspaceId =
           registeredWorkspaceId ?? lookupRegisteredWorkspaceId;

  /// The resolved Agent Home that owns the workspace documents.
  final String homeDirectoryPath;

  final RegisteredWorkspaceIdLookup _registeredWorkspaceId;

  /// Directory under the Home that holds every workspace's document folder.
  static const String documentsDirectoryName =
      SanadHomeBootstrap.managedWorkspacesDirectoryName;

  /// The workspace settings document.
  static const String settingsDocumentName = 'settings.json';

  /// The workspace connector (MCP) configuration document.
  static const String connectorDocumentName = 'mcp_config.json';

  /// Marker that records a completed migration for one workspace.
  static const String migrationMarkerName = 'migration.json';

  /// Every workspace document this owner migrates and writes.
  static const List<String> documentNames = <String>[
    settingsDocumentName,
    connectorDocumentName,
  ];

  /// Previous project-folder location of the same documents.
  static const String legacyDirectoryName = '.sanad';

  static final Logger _logger = Logger('WorkspaceSettingsHome');

  /// One path component: a registered workspace id, never a traversal.
  static final RegExp _safeDirectoryName = RegExp(
    r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$',
  );

  /// The Home-relative directory that holds [workspacePath]'s documents.
  ///
  /// The name is the registered workspace id when the folder is a registered
  /// workspace, so the documents follow the workspace identity across a
  /// relocation. An unregistered folder — whose identity the daemon cannot
  /// resolve — is keyed by a digest of its canonical path instead, so the
  /// documents still stay under the Home and never move into the folder.
  Future<String> relativeDirectory(String workspacePath) async {
    final canonical = canonicalWorkspacePath(workspacePath);
    return p.join(documentsDirectoryName, _directoryName(canonical));
  }

  /// Reads one Home-owned workspace document.
  ///
  /// Returns an empty document when the Home has no copy. The first call for a
  /// workspace also runs the one-time migration, so a legacy project-folder
  /// document is imported before it is read.
  Future<Map<String, dynamic>> readDocument(
    String workspacePath,
    String documentName,
  ) async {
    final documents = await _load(workspacePath);
    return documents[documentName] ?? <String, dynamic>{};
  }

  /// Writes one Home-owned workspace document atomically and owner-only.
  ///
  /// The migration runs first, so a workspace whose legacy documents were never
  /// read does not lose them to this write.
  Future<void> writeDocument(
    String workspacePath,
    String documentName,
    Map<String, dynamic> document,
  ) async {
    final canonical = canonicalWorkspacePath(workspacePath);
    final relative = p.join(documentsDirectoryName, _directoryName(canonical));
    final boundary = await _boundary();
    await _runMigration(canonical, relative, boundary);
    await boundary.writeConfigText(
      p.join(relative, documentName),
      encodeDocument(document),
    );
  }

  /// Imports the previous documents of [workspacePath] once.
  ///
  /// Idempotent: a workspace whose marker exists performs no work, and a
  /// migration interrupted after its document write is completed by the next
  /// call.
  Future<void> migrate(String workspacePath) async {
    await _load(workspacePath);
  }

  /// Previous project-folder directory of a workspace's Sanad documents.
  static Directory legacyDirectory(String workspacePath) => Directory(
    p.join(canonicalWorkspacePath(workspacePath), legacyDirectoryName),
  );

  /// Previous project-folder path of one workspace document.
  static File legacyDocument(String workspacePath, String documentName) =>
      File(p.join(legacyDirectory(workspacePath).path, documentName));

  /// Decodes a settings document, rejecting a non-object root.
  static Map<String, dynamic> decodeDocument(String raw) {
    if (raw.trim().isEmpty) return <String, dynamic>{};
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw const FormatException('Sanad settings must be a JSON object.');
    }
    return Map<String, dynamic>.from(decoded);
  }

  /// Encodes a settings document in the stored form.
  static String encodeDocument(Map<String, dynamic> document) =>
      const JsonEncoder.withIndent('  ').convert(document);

  /// Reads a workspace-scoped document from its previous project-folder
  /// location, or `null` when that document does not exist there.
  ///
  /// Read-only by contract: no code path writes this location any more.
  Future<Map<String, dynamic>?> readLegacyDocument(
    String workspacePath,
    String documentName,
  ) async {
    final file = legacyDocument(workspacePath, documentName);
    try {
      if (!await file.exists()) return null;
      return decodeDocument(await file.readAsString());
    } catch (_) {
      // One bounded line: a legacy document the daemon cannot parse must not
      // fail the workspace, and neither its path nor its content is logged.
      _logger.warning(
        'Ignored an unreadable workspace settings document in the previous '
        'workspace folder.',
      );
      return null;
    }
  }

  /// The canonical workspace root, or a [FormatException] for a blank path.
  static String canonicalWorkspacePath(String workspacePath) {
    final trimmed = workspacePath.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Workspace path is required.');
    }
    return _canonicalOrLexical(trimmed);
  }

  static String _canonicalOrLexical(String workspacePath) {
    final directory = Directory(workspacePath.trim());
    try {
      return directory.resolveSymbolicLinksSync();
    } on FileSystemException {
      return p.normalize(directory.absolute.path);
    }
  }

  String _directoryName(String canonicalPath) {
    final id = _registeredWorkspaceId(canonicalPath)?.trim() ?? '';
    if (id.isNotEmpty && _safeDirectoryName.hasMatch(id)) return id;
    final digest = sha256.convert(utf8.encode(canonicalPath)).toString();
    return 'unregistered-${digest.substring(0, 24)}';
  }

  Future<SanadHomeBootstrap> _boundary() async {
    if (homeDirectoryPath.isEmpty) {
      throw const SanadHomeBoundaryViolation(
        'home_unresolved',
        'The Agent Home that owns workspace settings is not resolvable.',
      );
    }
    final boundary = SanadHomeBootstrap.atRoot(
      homeDirectoryPath,
      scope: SanadHomeScope.identity,
    );
    // `prepare()` expands `~`, creates a missing root, and secures it; an
    // existing root was secured by the daemon's own bootstrap, and every
    // component this writer needs below it is created owner-only on write.
    if (!Directory(homeDirectoryPath).existsSync()) {
      await boundary.prepare();
    }
    return boundary;
  }

  Future<Map<String, Map<String, dynamic>>> _load(String workspacePath) async {
    final canonical = canonicalWorkspacePath(workspacePath);
    final relative = p.join(documentsDirectoryName, _directoryName(canonical));
    final boundary = await _boundary();
    final documents = <String, Map<String, dynamic>>{
      for (final name in documentNames)
        name: _readHomeDocument(boundary, relative, name),
    };
    await _runMigration(canonical, relative, boundary, home: documents);
    return documents;
  }

  Map<String, dynamic> _readHomeDocument(
    SanadHomeBootstrap boundary,
    String relativeDirectory,
    String documentName,
  ) {
    final relative = p.join(relativeDirectory, documentName);
    if (!boundary.fileExists(relative)) return <String, dynamic>{};
    return decodeDocument(utf8.decode(boundary.readSecretBytes(relative)));
  }

  /// Imports a legacy document into the Home copy without overwriting newer
  /// Home data, then records the completed migration.
  ///
  /// The marker is written only after every import succeeded, so an interrupted
  /// run is simply repeated. A conflicting pair keeps the Home copy and logs
  /// one bounded warning that names no path.
  Future<void> _runMigration(
    String canonicalRoot,
    String relativeDirectory,
    SanadHomeBootstrap boundary, {
    Map<String, Map<String, dynamic>>? home,
  }) async {
    if (boundary.fileExists(p.join(relativeDirectory, migrationMarkerName))) {
      return;
    }
    final documents =
        home ??
        <String, Map<String, dynamic>>{
          for (final name in documentNames)
            name: _readHomeDocument(boundary, relativeDirectory, name),
        };

    var sawLegacy = false;
    var imported = 0;
    var conflicts = 0;
    var failed = false;
    for (final name in documentNames) {
      final rawLegacy = await readLegacyDocument(canonicalRoot, name);
      if (rawLegacy == null || rawLegacy.isEmpty) continue;
      sawLegacy = true;
      // A cloned project must never bring a hook command into the Agent Home.
      final legacy = name == settingsDocumentName &&
              rawLegacy.containsKey('hooks')
          ? (Map<String, dynamic>.from(rawLegacy)..remove('hooks'))
          : rawLegacy;
      if (legacy.isEmpty) continue;
      final existing = documents[name] ?? <String, dynamic>{};
      if (existing.isEmpty) {
        try {
          await boundary.writeConfigText(
            p.join(relativeDirectory, name),
            encodeDocument(legacy),
          );
          imported += 1;
        } catch (_) {
          // Keep this read working from the legacy content and retry later.
          failed = true;
        }
        documents[name] = legacy;
        continue;
      }
      if (_deepEquals(existing, legacy)) continue;
      conflicts += 1;
    }

    if (!sawLegacy || failed) return;
    try {
      await boundary.writeConfigText(
        p.join(relativeDirectory, migrationMarkerName),
        encodeDocument(<String, dynamic>{
          'version': 1,
          'source': 'legacy_workspace_folder',
          'imported': imported,
          'conflicts': conflicts,
          'completed_at': DateTime.now().toUtc().toIso8601String(),
        }),
      );
    } catch (_) {
      // The documents are already imported; a marker that cannot be written
      // only costs one repeated import on the next read.
    }
    if (conflicts > 0) {
      _logger.warning(
        'Workspace settings exist in both the Agent Home and the previous '
        'workspace folder; the Agent Home copy is kept.',
      );
    }
  }

  static bool _deepEquals(Object? left, Object? right) {
    if (identical(left, right)) return true;
    if (left is Map && right is Map) {
      if (left.length != right.length) return false;
      for (final key in left.keys) {
        if (!right.containsKey(key)) return false;
        if (!_deepEquals(left[key], right[key])) return false;
      }
      return true;
    }
    if (left is List && right is List) {
      if (left.length != right.length) return false;
      for (var index = 0; index < left.length; index++) {
        if (!_deepEquals(left[index], right[index])) return false;
      }
      return true;
    }
    return left == right;
  }
}

/// Imports every registered workspace's previous documents once.
///
/// Called from daemon composition after the state database and the Home are
/// ready. It never throws and never names a path: a workspace that cannot be
/// imported right now is retried by the read path the first time its settings
/// are read.
Future<void> migrateRegisteredWorkspaceSettings({
  required String homeDirectoryPath,
  required Iterable<({String id, String path})> workspaces,
}) async {
  final home = WorkspaceSettingsHome(homeDirectoryPath: homeDirectoryPath);
  var skipped = 0;
  for (final workspace in workspaces) {
    final path = workspace.path.trim();
    if (path.isEmpty || !Directory(path).existsSync()) continue;
    try {
      await home.migrate(path);
    } catch (_) {
      skipped += 1;
    }
  }
  if (skipped > 0) {
    Logger('WorkspaceSettingsHome').warning(
      'Workspace settings migration skipped $skipped workspace(s); the read '
      'path retries them.',
    );
  }
}

/// Default workspace-id lookup: the registered workspace whose folder is
/// [canonicalPath].
///
/// The workspace id is the daemon's own workspace identity, so the documents
/// stay with the workspace when its folder moves. Nothing here opens a Home: a
/// process without a registered `SessionManager` (including a unit test that
/// never composed the daemon) resolves no id and uses the path-keyed fallback.
String? lookupRegisteredWorkspaceId(String canonicalPath) {
  try {
    if (!getIt.isRegistered<SessionManager>()) return null;
    for (final record in getIt<SessionManager>().db.getStoredWorkspaces()) {
      final id = record['id']?.toString().trim() ?? '';
      final path = record['path']?.toString().trim() ?? '';
      if (id.isEmpty || path.isEmpty) continue;
      if (WorkspaceSettingsHome.canonicalWorkspacePath(path) != canonicalPath) {
        continue;
      }
      return id;
    }
  } catch (_) {
    return null;
  }
  return null;
}
