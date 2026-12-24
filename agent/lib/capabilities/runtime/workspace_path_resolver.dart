import 'dart:io';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

import 'folder_missing_reason.dart';

class WorkspacePathResolution {
  const WorkspacePathResolution({
    required this.workspaceRoot,
    required this.resolvedPath,
  });

  final String workspaceRoot;
  final String resolvedPath;

  bool get isExternal =>
      !p.equals(workspaceRoot, resolvedPath) &&
      !p.isWithin(workspaceRoot, resolvedPath);
}

class WorkspacePathResolver {
  const WorkspacePathResolver();

  static final Map<String, String> _workspaceRootCache = {};

  @visibleForTesting
  static void clearCache() {
    _workspaceRootCache.clear();
  }

  String normalizeWorkspaceRoot(String workspacePath) {
    final trimmed = workspacePath.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Workspace path is required.');
    }

    final cached = _workspaceRootCache[trimmed];
    if (cached != null) return cached;

    final canonical = _canonicalizeExistingPath(trimmed);
    _workspaceRootCache[trimmed] = canonical;
    return canonical;
  }

  Future<String> normalizeWorkspaceRootAsync(String workspacePath) async {
    final trimmed = workspacePath.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Workspace path is required.');
    }

    final cached = _workspaceRootCache[trimmed];
    if (cached != null) return cached;

    final canonical = await _canonicalizeExistingPathAsync(trimmed);
    _workspaceRootCache[trimmed] = canonical;
    return canonical;
  }

  /// Validates that [rawExecutionRoot] exists and is a directory, returning its
  /// canonical absolute normalized path. Throws [FileSystemException] if it is
  /// missing or not a directory. Returns null if [rawExecutionRoot] is null or empty.
  String? validateAndNormalizeExecutionRoot(String? rawExecutionRoot) {
    if (rawExecutionRoot == null) return null;
    final trimmed = rawExecutionRoot.trim();
    if (trimmed.isEmpty) return null;

    final absolute = p.normalize(p.absolute(trimmed));
    final type = FileSystemEntity.typeSync(absolute, followLinks: true);
    if (type == FileSystemEntityType.notFound) {
      throw MissingFolderFileSystemException(
        FolderMissingReason.executionRoot,
        absolute,
      );
    }
    if (type != FileSystemEntityType.directory) {
      throw FileSystemException(
        'Execution root path is not a directory.',
        absolute,
      );
    }
    return _canonicalizeExistingPath(absolute);
  }

  WorkspacePathResolution classifyExistingPath({
    required String workspaceRoot,
    required String inputPath,
  }) {
    final normalizedWorkspace = normalizeWorkspaceRoot(workspaceRoot);
    final candidate = _candidatePath(normalizedWorkspace, inputPath);
    final type = FileSystemEntity.typeSync(candidate, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      throw FileSystemException('Path does not exist.', candidate);
    }

    return WorkspacePathResolution(
      workspaceRoot: normalizedWorkspace,
      resolvedPath: _canonicalizeExistingPath(candidate),
    );
  }

  WorkspacePathResolution classifyPathAllowMissing({
    required String workspaceRoot,
    required String inputPath,
  }) {
    final normalizedWorkspace = normalizeWorkspaceRoot(workspaceRoot);
    final candidate = _candidatePath(normalizedWorkspace, inputPath);
    return WorkspacePathResolution(
      workspaceRoot: normalizedWorkspace,
      resolvedPath: _canonicalizePathAllowMissing(candidate),
    );
  }

  String resolveExistingPath({
    required String workspaceRoot,
    required String inputPath,
    String? authorizedExternalRoot,
  }) {
    final resolution = classifyExistingPath(
      workspaceRoot: workspaceRoot,
      inputPath: inputPath,
    );
    return _ensureWithinWorkspace(
      workspaceRoot: resolution.workspaceRoot,
      resolvedPath: resolution.resolvedPath,
      authorizedExternalRoot: authorizedExternalRoot,
    );
  }

  String resolvePathAllowMissing({
    required String workspaceRoot,
    required String inputPath,
    String? authorizedExternalRoot,
  }) {
    final resolution = classifyPathAllowMissing(
      workspaceRoot: workspaceRoot,
      inputPath: inputPath,
    );
    return _ensureWithinWorkspace(
      workspaceRoot: resolution.workspaceRoot,
      resolvedPath: resolution.resolvedPath,
      authorizedExternalRoot: authorizedExternalRoot,
    );
  }

  Future<WorkspacePathResolution> classifyExistingPathAsync({
    required String workspaceRoot,
    required String inputPath,
  }) async {
    final normalizedWorkspace = await normalizeWorkspaceRootAsync(
      workspaceRoot,
    );
    final candidate = _candidatePath(normalizedWorkspace, inputPath);
    final type = await FileSystemEntity.type(candidate, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      throw FileSystemException('Path does not exist.', candidate);
    }

    return WorkspacePathResolution(
      workspaceRoot: normalizedWorkspace,
      resolvedPath: await _canonicalizeExistingPathAsync(candidate),
    );
  }

  Future<WorkspacePathResolution> classifyPathAllowMissingAsync({
    required String workspaceRoot,
    required String inputPath,
  }) async {
    final normalizedWorkspace = await normalizeWorkspaceRootAsync(
      workspaceRoot,
    );
    final candidate = _candidatePath(normalizedWorkspace, inputPath);
    return WorkspacePathResolution(
      workspaceRoot: normalizedWorkspace,
      resolvedPath: await _canonicalizePathAllowMissingAsync(candidate),
    );
  }

  Future<String> resolveExistingPathAsync({
    required String workspaceRoot,
    required String inputPath,
    String? authorizedExternalRoot,
  }) async {
    final resolution = await classifyExistingPathAsync(
      workspaceRoot: workspaceRoot,
      inputPath: inputPath,
    );
    return _ensureWithinWorkspaceAsync(
      workspaceRoot: resolution.workspaceRoot,
      resolvedPath: resolution.resolvedPath,
      authorizedExternalRoot: authorizedExternalRoot,
    );
  }

  Future<String> resolvePathAllowMissingAsync({
    required String workspaceRoot,
    required String inputPath,
    String? authorizedExternalRoot,
  }) async {
    final resolution = await classifyPathAllowMissingAsync(
      workspaceRoot: workspaceRoot,
      inputPath: inputPath,
    );
    return _ensureWithinWorkspaceAsync(
      workspaceRoot: resolution.workspaceRoot,
      resolvedPath: resolution.resolvedPath,
      authorizedExternalRoot: authorizedExternalRoot,
    );
  }

  String displayPath({
    required String workspaceRoot,
    required String resolvedPath,
  }) {
    final normalizedWorkspace = normalizeWorkspaceRoot(workspaceRoot);
    final normalizedPath = p.normalize(resolvedPath);
    return relativeIdentity(root: normalizedWorkspace, target: normalizedPath) ??
        normalizedPath;
  }

  /// The workspace-relative name of [target] under [root] in [context].
  ///
  /// Both paths are expected to be normalized already. Returns null when
  /// [target] is outside [root] or the name would be absolute or `..`. It never
  /// folds case and never treats a separator [context] does not define.
  static String? relativeIdentity({
    required String root,
    required String target,
    p.Context? context,
  }) {
    final paths = context ?? p.context;
    if (paths.equals(root, target)) return '.';
    if (!paths.isWithin(root, target)) return null;
    final relative = paths.relative(target, from: root);
    if (paths.isAbsolute(relative) ||
        relative == '..' ||
        relative.startsWith('..${paths.separator}')) {
      return null;
    }
    return relative;
  }

  /// The workspace-relative identity of [inputPath] under [workspaceRoot], or
  /// null when it is missing, unresolvable, or outside the workspace.
  ///
  /// Both sides are canonicalized first, so a registered alias, the canonical
  /// path, and a differently-cased path on a case-insensitive volume yield one
  /// identity. It never returns an absolute or `..` name.
  String? workspaceRelativeToolPath({
    required String workspaceRoot,
    required String inputPath,
  }) {
    try {
      final resolution = classifyPathAllowMissing(
        workspaceRoot: workspaceRoot,
        inputPath: inputPath,
      );
      final relative = relativeIdentity(
        root: resolution.workspaceRoot,
        target: resolution.resolvedPath,
      );
      return relative == null || relative == '.' ? null : relative;
    } on FormatException {
      return null;
    } on FileSystemException {
      return null;
    }
  }

  String relativeToWorkspace({
    required String workspaceRoot,
    required String resolvedPath,
  }) => displayPath(workspaceRoot: workspaceRoot, resolvedPath: resolvedPath);

  String _candidatePath(String workspaceRoot, String inputPath) {
    final trimmed = inputPath.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Tool path is required.');
    }

    return p.normalize(
      p.isAbsolute(trimmed) ? trimmed : p.join(workspaceRoot, trimmed),
    );
  }

  String _canonicalizeExistingPath(String rawPath) {
    try {
      final type = FileSystemEntity.typeSync(rawPath, followLinks: false);
      if (type == FileSystemEntityType.directory) {
        return Directory(rawPath).resolveSymbolicLinksSync();
      }
      if (type == FileSystemEntityType.file ||
          type == FileSystemEntityType.link) {
        return File(rawPath).resolveSymbolicLinksSync();
      }
    } catch (_) {}
    return p.normalize(p.absolute(rawPath));
  }

  String _canonicalizePathAllowMissing(String rawPath) {
    final absolute = p.normalize(p.absolute(rawPath));
    final existingAncestor = _nearestExistingAncestor(absolute);
    if (existingAncestor == null) {
      return absolute;
    }

    final ancestorCanonical = _canonicalizeExistingPath(existingAncestor.path);
    final relativeRemainder = p.relative(absolute, from: existingAncestor.path);
    if (relativeRemainder == '.') {
      return ancestorCanonical;
    }
    return p.normalize(p.join(ancestorCanonical, relativeRemainder));
  }

  FileSystemEntity? _nearestExistingAncestor(String absolutePath) {
    var cursor = absolutePath;
    while (true) {
      final type = FileSystemEntity.typeSync(cursor, followLinks: false);
      if (type != FileSystemEntityType.notFound) {
        return type == FileSystemEntityType.directory
            ? Directory(cursor)
            : File(cursor);
      }

      final parent = p.dirname(cursor);
      if (parent == cursor) {
        return null;
      }
      cursor = parent;
    }
  }

  String _ensureWithinWorkspace({
    required String workspaceRoot,
    required String resolvedPath,
    String? authorizedExternalRoot,
  }) {
    final normalizedWorkspace = p.normalize(workspaceRoot);
    final normalizedPath = p.normalize(resolvedPath);
    if (p.equals(normalizedWorkspace, normalizedPath) ||
        p.isWithin(normalizedWorkspace, normalizedPath)) {
      return normalizedPath;
    }

    if (authorizedExternalRoot != null) {
      final normalizedAuthorizedRoot = _canonicalizePathAllowMissing(
        authorizedExternalRoot,
      );
      if (p.equals(normalizedAuthorizedRoot, normalizedPath) ||
          p.isWithin(normalizedAuthorizedRoot, normalizedPath)) {
        return normalizedPath;
      }
    }

    throw FileSystemException(
      'Path escapes the current workspace without authorization.',
      normalizedPath,
    );
  }

  Future<String> _canonicalizeExistingPathAsync(String rawPath) async {
    try {
      final type = await FileSystemEntity.type(rawPath, followLinks: false);
      if (type == FileSystemEntityType.directory) {
        return await Directory(rawPath).resolveSymbolicLinks();
      }
      if (type == FileSystemEntityType.file ||
          type == FileSystemEntityType.link) {
        return await File(rawPath).resolveSymbolicLinks();
      }
    } catch (_) {}
    return p.normalize(p.absolute(rawPath));
  }

  Future<String> _canonicalizePathAllowMissingAsync(String rawPath) async {
    final absolute = p.normalize(p.absolute(rawPath));
    final existingAncestor = await _nearestExistingAncestorAsync(absolute);
    if (existingAncestor == null) {
      return absolute;
    }

    final ancestorCanonical = await _canonicalizeExistingPathAsync(
      existingAncestor.path,
    );
    final relativeRemainder = p.relative(absolute, from: existingAncestor.path);
    if (relativeRemainder == '.') {
      return ancestorCanonical;
    }
    return p.normalize(p.join(ancestorCanonical, relativeRemainder));
  }

  Future<FileSystemEntity?> _nearestExistingAncestorAsync(
    String absolutePath,
  ) async {
    var cursor = absolutePath;
    while (true) {
      final type = await FileSystemEntity.type(cursor, followLinks: false);
      if (type != FileSystemEntityType.notFound) {
        return type == FileSystemEntityType.directory
            ? Directory(cursor)
            : File(cursor);
      }

      final parent = p.dirname(cursor);
      if (parent == cursor) {
        return null;
      }
      cursor = parent;
    }
  }

  Future<String> _ensureWithinWorkspaceAsync({
    required String workspaceRoot,
    required String resolvedPath,
    String? authorizedExternalRoot,
  }) async {
    final normalizedWorkspace = p.normalize(workspaceRoot);
    final normalizedPath = p.normalize(resolvedPath);
    if (p.equals(normalizedWorkspace, normalizedPath) ||
        p.isWithin(normalizedWorkspace, normalizedPath)) {
      return normalizedPath;
    }

    if (authorizedExternalRoot != null) {
      final normalizedAuthorizedRoot = await _canonicalizePathAllowMissingAsync(
        authorizedExternalRoot,
      );
      if (p.equals(normalizedAuthorizedRoot, normalizedPath) ||
          p.isWithin(normalizedAuthorizedRoot, normalizedPath)) {
        return normalizedPath;
      }
    }

    throw FileSystemException(
      'Path escapes the current workspace without authorization.',
      normalizedPath,
    );
  }
}
