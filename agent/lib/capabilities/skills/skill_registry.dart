import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/constants.dart';
import '../../core/utils/bounded_lru_cache.dart';
import '../../core/utils/file_freshness.dart';
import '../../core/utils/turn_directory_snapshot.dart';
import '../../core/utils/turn_stage_trace.dart';
import 'skill_definition.dart';
import 'skill_frontmatter.dart';
import 'skill_identity.dart';
import 'skill_inventory.dart';

class SkillRegistry {
  static const int maxSkillBytes = 256 * 1024;

  /// Retention bound for unchanged skill snapshots. Freshness is always
  /// revalidated from the file metadata (path, size, mode, modification time,
  /// and changed time).
  static const int _snapshotMaxEntries = 256;
  static const int _snapshotMaxChars = 4 * 1024 * 1024;
  static final BoundedLruCache<String, _SkillFileSnapshot> _snapshots =
      BoundedLruCache<String, _SkillFileSnapshot>(
        maxEntries: _snapshotMaxEntries,
        maxWeight: _snapshotMaxChars,
        weightOf: (snapshot) => snapshot.contents.length,
      );

  final Map<String, String>? _environment;

  const SkillRegistry({Map<String, String>? environment})
    : _environment = environment;

  Future<SkillDefinition?> resolve({
    required String skill,
    String? workspacePath,
    bool skillsEnabled = true,
    Set<String> disabledSkills = const <String>{},
  }) {
    final snapshot = TurnDirectorySnapshot.current;
    if (snapshot == null) {
      return TurnDirectorySnapshot().runWith(
        () => _resolve(
          skill: skill,
          workspacePath: workspacePath,
          skillsEnabled: skillsEnabled,
          disabledSkills: disabledSkills,
        ),
      );
    }
    return _resolve(
      skill: skill,
      workspacePath: workspacePath,
      skillsEnabled: skillsEnabled,
      disabledSkills: disabledSkills,
    );
  }

  Future<SkillDefinition?> _resolve({
    required String skill,
    required String? workspacePath,
    required bool skillsEnabled,
    required Set<String> disabledSkills,
  }) async {
    final requested = _normalizeRequestedSkill(skill);
    if (requested.isEmpty) {
      throw const FormatException('skill is required.');
    }
    if (!skillsEnabled || _isDisabled(requested, disabledSkills)) {
      return null;
    }

    final matches = await _discoverMatches(
      requested: requested,
      normalizedWorkspace: await _normalizeExistingDirectory(workspacePath),
    );
    if (matches.isEmpty) {
      return null;
    }

    final selected = matches.first;
    return selected.toDefinition(
      requestedSkill: requested,
      shadowedMatches: matches.skip(1).toList(growable: false),
    );
  }

  Future<SkillInventoryReport> list({
    String? workspacePath,
    bool includeShadowed = true,
    bool skillsEnabled = true,
    Set<String> disabledSkills = const <String>{},
  }) {
    final snapshot = TurnDirectorySnapshot.current;
    if (snapshot == null) {
      return TurnDirectorySnapshot().runWith(
        () => _list(
          workspacePath: workspacePath,
          includeShadowed: includeShadowed,
          skillsEnabled: skillsEnabled,
          disabledSkills: disabledSkills,
        ),
      );
    }
    return _list(
      workspacePath: workspacePath,
      includeShadowed: includeShadowed,
      skillsEnabled: skillsEnabled,
      disabledSkills: disabledSkills,
    );
  }

  Future<SkillInventoryReport> _list({
    required String? workspacePath,
    required bool includeShadowed,
    required bool skillsEnabled,
    required Set<String> disabledSkills,
  }) async {
    final normalizedWorkspace = await _normalizeExistingDirectory(
      workspacePath,
    );
    final roots = await _lookupRoots(workspacePath: normalizedWorkspace);
    final perRoot = await Future.wait(roots.map(_loadRootInventory));
    final entries = <SkillInventoryEntry>[];
    final activeByName = <String, SkillInventoryEntry>{};

    for (var rootIndex = 0; rootIndex < roots.length; rootIndex++) {
      final rootEntries = perRoot[rootIndex].toList(growable: false);
      rootEntries.sort(
        (left, right) => (left.name ?? '').toLowerCase().compareTo(
          (right.name ?? '').toLowerCase(),
        ),
      );

      for (final entry in rootEntries) {
        final entryName =
            entry.name ?? p.basenameWithoutExtension(entry.sourcePath);
        final key = entryName.toLowerCase();
        final available =
            skillsEnabled && !_isDisabled(entryName, disabledSkills);
        final activeEntry = activeByName[key];
        if (activeEntry == null) {
          final active = SkillInventoryEntry(
            name: entryName,
            description: entry.description,
            path: entry.sourcePath,
            origin: entry.origin,
            metadata: entry.metadata.toMetadata(),
            active: true,
            available: available,
          );
          activeByName[key] = active;
          entries.add(active);
          continue;
        }

        entries.add(
          SkillInventoryEntry(
            name: entryName,
            description: entry.description,
            path: entry.sourcePath,
            origin: entry.origin,
            metadata: entry.metadata.toMetadata(),
            active: false,
            available: available,
            shadowedBy: SkillShadowedBy(
              name: activeEntry.name,
              path: activeEntry.path,
              origin: activeEntry.origin,
            ),
          ),
        );
      }
    }

    final filtered = includeShadowed
        ? entries
        : entries.where((entry) => entry.active).toList(growable: false);

    return SkillInventoryReport(
      skills: filtered,
      includeShadowed: includeShadowed,
      workspacePath: normalizedWorkspace,
    );
  }

  /// Canonical identity of a requested skill.
  ///
  /// Kept as the registry-facing entry point; [SkillIdentity] owns the rule so
  /// enforcement and policy projection cannot drift apart.
  static String canonicalSkillName(String value) => SkillIdentity.canonical(value);

  /// Whether [name] is switched off by a key naming the same canonical skill.
  static bool _isDisabled(String name, Set<String> disabledSkills) {
    if (disabledSkills.isEmpty) return false;
    final key = SkillIdentity.canonical(name);
    if (key.isEmpty) return false;
    for (final disabled in disabledSkills) {
      if (SkillIdentity.canonical(disabled) == key) return true;
    }
    return false;
  }

  Future<List<SkillMatch>> _discoverMatches({
    required String requested,
    required String? normalizedWorkspace,
  }) async {
    final roots = await _lookupRoots(workspacePath: normalizedWorkspace);
    final matches = await Future.wait(
      roots.map((root) => _resolveInRoot(root, requested)),
    );
    return matches.whereType<SkillMatch>().toList(growable: false);
  }

  Future<List<_SkillLookupRoot>> _lookupRoots({
    required String? workspacePath,
  }) async {
    final candidates = <_SkillLookupRoot>[];
    var precedence = 0;

    void addBase(
      String basePath,
      SkillSourceScope scope, {
      required bool includeSanad,
    }) {
      void add(String relativePath, SkillRootKind kind) {
        final rootPrecedence = precedence++;
        candidates.add(
          _SkillLookupRoot(
            path: p.normalize(p.join(basePath, relativePath)),
            scope: scope,
            kind: kind,
            precedence: rootPrecedence,
          ),
        );
      }

      if (includeSanad) {
        add('.sanad/skills', SkillRootKind.sanadSkills);
        add('.sanad/commands', SkillRootKind.sanadLegacyCommands);
      }
      add('.agent/skills', SkillRootKind.agentSkills);
      add('.agents/skills', SkillRootKind.agentsSkills);
      add('.codex/skills', SkillRootKind.codexSkills);
      add('.codex/commands', SkillRootKind.codexLegacyCommands);
      add('.claude/skills', SkillRootKind.claudeSkills);
      add('.claude/skills/omc-learned', SkillRootKind.claudeOmcLearnedSkills);
      add('.claude/commands', SkillRootKind.claudeLegacyCommands);
    }

    final normalizedWorkspace = workspacePath;
    if (normalizedWorkspace != null) {
      for (final ancestor in _ancestors(normalizedWorkspace)) {
        addBase(
          ancestor,
          SkillSourceScope.workspace,
          includeSanad: true,
        );
      }
    }

    final environment = _environment ?? Platform.environment;
    final sanadHome = environment['SANAD_HOME']?.trim();
    if (sanadHome != null && sanadHome.isNotEmpty) {
      final rootPrecedence = precedence++;
      candidates.add(
        _SkillLookupRoot(
          path: p.normalize(p.join(sanadHome, 'skills')),
          scope: SkillSourceScope.user,
          kind: SkillRootKind.sanadSkills,
          precedence: rootPrecedence,
        ),
      );
    } else if (_environment == null) {
      final rootPrecedence = precedence++;
      final home = getSanadHome();
      candidates.add(
        _SkillLookupRoot(
          path: p.normalize(p.join(home, 'skills')),
          scope: SkillSourceScope.user,
          kind: SkillRootKind.sanadSkills,
          precedence: rootPrecedence,
        ),
      );
    }

    final home = environment['HOME'] ?? environment['USERPROFILE'];
    if (home != null && home.trim().isNotEmpty) {
      addBase(
        home,
        SkillSourceScope.user,
        includeSanad: sanadHome == null || sanadHome.isEmpty,
      );
    }

    final exists = await Future.wait(
      candidates.map((candidate) => _directoryExists(candidate.path)),
    );
    final roots = <_SkillLookupRoot>[];
    for (var index = 0; index < candidates.length; index++) {
      if (exists[index]) _pushRoot(roots, candidates[index]);
    }
    return roots;
  }

  Future<bool> _directoryExists(String path) async {
    try {
      return await TurnStageTrace.trackFileAccess(
        () => Directory(path).exists(),
      );
    } on FileSystemException {
      return false;
    }
  }

  Future<SkillMatch?> _resolveInRoot(
    _SkillLookupRoot root,
    String requested,
  ) async {
    switch (root.kind) {
      case SkillRootKind.sanadSkills:
      case SkillRootKind.agentSkills:
      case SkillRootKind.agentsSkills:
      case SkillRootKind.codexSkills:
      case SkillRootKind.claudeSkills:
      case SkillRootKind.claudeOmcLearnedSkills:
        return _resolveInSkillsDir(root, requested);
      case SkillRootKind.sanadLegacyCommands:
      case SkillRootKind.codexLegacyCommands:
      case SkillRootKind.claudeLegacyCommands:
        return _resolveInLegacyCommandsDir(root, requested);
    }
  }

  Future<List<SkillMatch>> _loadRootInventory(_SkillLookupRoot root) async {
    final entities = await _listDirectory(root.path);
    if (entities.isEmpty) return const [];
    switch (root.kind) {
      case SkillRootKind.sanadSkills:
      case SkillRootKind.agentSkills:
      case SkillRootKind.agentsSkills:
      case SkillRootKind.codexSkills:
      case SkillRootKind.claudeSkills:
      case SkillRootKind.claudeOmcLearnedSkills:
        return _loadMatches(root, _skillDirCandidates(entities));
      case SkillRootKind.sanadLegacyCommands:
      case SkillRootKind.codexLegacyCommands:
      case SkillRootKind.claudeLegacyCommands:
        return _loadMatches(root, _legacyCommandCandidates(entities));
    }
  }

  List<File> _skillDirCandidates(List<FileSystemEntity> entities) {
    final candidates = <File>[];
    for (final entity in entities) {
      if (entity is! Directory) continue;
      candidates.add(File(p.join(entity.path, 'SKILL.md')));
    }
    return candidates;
  }

  List<File> _legacyCommandCandidates(List<FileSystemEntity> entities) {
    final candidates = <File>[];
    for (final entity in entities) {
      if (entity is Directory) {
        candidates.add(File(p.join(entity.path, 'SKILL.md')));
      } else if (entity is File &&
          p.extension(entity.path).toLowerCase() == '.md') {
        candidates.add(File(entity.path));
      }
    }
    return candidates;
  }

  /// Builds ordered matches for [candidates] from one directory listing.
  ///
  /// Independent stats and content reads run side by side; a file is read and
  /// parsed again only when its path, size, or modification time changed.
  Future<List<SkillMatch>> _loadMatches(
    _SkillLookupRoot root,
    List<File> candidates,
  ) async {
    if (candidates.isEmpty) return const [];
    final stats = await Future.wait(candidates.map(_statFileOrNull));
    final files = <File>[];
    final fileStats = <FileStat>[];
    final snapshots = <_SkillFileSnapshot?>[];
    final unread = <int>[];
    for (var index = 0; index < candidates.length; index++) {
      final stat = stats[index];
      if (stat == null || stat.type != FileSystemEntityType.file) continue;
      if (stat.size > maxSkillBytes) {
        throw FileSystemException(
          'Skill file is too large to load safely (${stat.size} bytes).',
          candidates[index].path,
        );
      }
      final cached = _snapshotIfFresh(candidates[index].path, stat);
      files.add(candidates[index]);
      fileStats.add(stat);
      snapshots.add(cached);
      if (cached == null) unread.add(files.length - 1);
    }
    if (unread.isNotEmpty) {
      final loaded = await Future.wait(
        unread.map(
          (position) => _readSnapshot(files[position], fileStats[position]),
        ),
      );
      for (var index = 0; index < unread.length; index++) {
        snapshots[unread[index]] = loaded[index];
      }
    }
    return [
      for (var index = 0; index < files.length; index++)
        _matchFrom(root, files[index].path, snapshots[index]!),
    ];
  }

  Future<SkillMatch?> _resolveInSkillsDir(
    _SkillLookupRoot root,
    String requested,
  ) async {
    final directFile = File(p.join(root.path, requested, 'SKILL.md'));
    final directStat = await _statFileOrNull(directFile);
    if (directStat != null && directStat.type == FileSystemEntityType.file) {
      return _matchFrom(
        root,
        directFile.path,
        await _readSnapshot(directFile, directStat),
      );
    }

    final entities = await _listDirectory(root.path);
    final directories = <Directory>[
      for (final entity in entities)
        if (entity is Directory) entity,
    ];
    if (directories.isEmpty) return null;
    final skillFiles = <File>[
      for (final entity in directories) File(p.join(entity.path, 'SKILL.md')),
    ];
    final stats = await Future.wait(skillFiles.map(_statFileOrNull));
    for (var index = 0; index < directories.length; index++) {
      final stat = stats[index];
      if (stat == null || stat.type != FileSystemEntityType.file) continue;
      final basename = p.basename(directories[index].path);
      if (_matchesRequestedValue(basename, requested)) {
        return _matchFrom(
          root,
          skillFiles[index].path,
          await _readSnapshot(skillFiles[index], stat),
        );
      }
      final metadata = await _frontmatterOrNull(skillFiles[index], stat);
      if (metadata != null &&
          _matchesRequestedValue(metadata.name, requested)) {
        return _matchFrom(
          root,
          skillFiles[index].path,
          await _readSnapshot(skillFiles[index], stat),
        );
      }
    }
    return null;
  }

  Future<SkillMatch?> _resolveInLegacyCommandsDir(
    _SkillLookupRoot root,
    String requested,
  ) async {
    final directSkill = File(p.join(root.path, requested, 'SKILL.md'));
    final directMarkdown = File(p.join(root.path, '$requested.md'));
    final directStats = await Future.wait([
      _statFileOrNull(directSkill),
      _statFileOrNull(directMarkdown),
    ]);
    final directSkillStat = directStats[0];
    if (directSkillStat != null &&
        directSkillStat.type == FileSystemEntityType.file) {
      return _matchFrom(
        root,
        directSkill.path,
        await _readSnapshot(directSkill, directSkillStat),
      );
    }
    final directMarkdownStat = directStats[1];
    if (directMarkdownStat != null &&
        directMarkdownStat.type == FileSystemEntityType.file) {
      return _matchFrom(
        root,
        directMarkdown.path,
        await _readSnapshot(directMarkdown, directMarkdownStat),
      );
    }

    final entities = await _listDirectory(root.path);
    final candidates = <({File file, Set<String> basenames})>[];
    for (final entity in entities) {
      if (entity is Directory) {
        final candidate = File(p.join(entity.path, 'SKILL.md'));
        candidates.add((
          file: candidate,
          basenames: {
            p.basenameWithoutExtension(candidate.path),
            p.basenameWithoutExtension(entity.path),
          },
        ));
      } else if (entity is File &&
          p.extension(entity.path).toLowerCase() == '.md') {
        final candidate = File(entity.path);
        candidates.add((
          file: candidate,
          basenames: {p.basenameWithoutExtension(candidate.path)},
        ));
      }
    }
    if (candidates.isEmpty) return null;
    final stats = await Future.wait(
      candidates.map((candidate) => _statFileOrNull(candidate.file)),
    );
    for (var index = 0; index < candidates.length; index++) {
      final stat = stats[index];
      if (stat == null || stat.type != FileSystemEntityType.file) continue;
      final candidate = candidates[index];
      if (candidate.basenames.any(
        (value) => _matchesRequestedValue(value, requested),
      )) {
        return _matchFrom(
          root,
          candidate.file.path,
          await _readSnapshot(candidate.file, stat),
        );
      }
      final metadata = await _frontmatterOrNull(candidate.file, stat);
      if (metadata != null &&
          _matchesRequestedValue(metadata.name, requested)) {
        return _matchFrom(
          root,
          candidate.file.path,
          await _readSnapshot(candidate.file, stat),
        );
      }
    }
    return null;
  }

  SkillMatch _matchFrom(
    _SkillLookupRoot root,
    String path,
    _SkillFileSnapshot snapshot,
  ) {
    final fallbackName =
        root.kind == SkillRootKind.sanadLegacyCommands ||
            root.kind == SkillRootKind.codexLegacyCommands ||
            root.kind == SkillRootKind.claudeLegacyCommands
        ? p.basenameWithoutExtension(path)
        : p.basename(p.dirname(path));
    return SkillMatch(
      sourcePath: path,
      prompt: snapshot.contents,
      name: snapshot.metadata.name ?? fallbackName,
      description: snapshot.metadata.description,
      metadata: snapshot.metadata,
      origin: SkillOrigin(
        rootPath: root.path,
        filePath: path,
        scope: root.scope,
        rootKind: root.kind,
        precedence: root.precedence,
      ),
    );
  }

  Future<SkillFrontmatter?> _frontmatterOrNull(File file, FileStat stat) async {
    if (stat.size > maxSkillBytes) {
      return null;
    }
    return (await _readSnapshot(file, stat)).metadata;
  }

  _SkillFileSnapshot? _snapshotIfFresh(String path, FileStat stat) {
    final cached = _snapshots[path];
    if (cached == null) return null;
    if (cached.freshness != fileFreshnessOf(stat)) return null;
    return cached;
  }

  Future<_SkillFileSnapshot> _readSnapshot(File file, FileStat stat) async {
    if (stat.size > maxSkillBytes) {
      throw FileSystemException(
        'Skill file is too large to load safely (${stat.size} bytes).',
        file.path,
      );
    }
    final fresh = _snapshotIfFresh(file.path, stat);
    if (fresh != null) return fresh;
    final contents = await TurnStageTrace.trackFileAccess(
      () => file.readAsString(),
    );
    final snapshot = _SkillFileSnapshot(
      freshness: fileFreshnessOf(stat),
      contents: contents,
      metadata: SkillFrontmatter.parse(contents),
    );
    _snapshots[file.path] = snapshot;
    return snapshot;
  }

  Future<List<FileSystemEntity>> _listDirectory(String path) async {
    return await TurnDirectorySnapshot.current!.list(path) ?? const [];
  }

  Future<FileStat?> _statFileOrNull(File file) async {
    try {
      final stat = await TurnStageTrace.trackFileAccess(() => file.stat());
      return stat.type == FileSystemEntityType.notFound ? null : stat;
    } on FileSystemException {
      return null;
    }
  }

  String _normalizeRequestedSkill(String value) {
    return value.trim().replaceFirst(RegExp(r'^[/$]+'), '');
  }

  bool _matchesRequestedValue(String? candidate, String requested) {
    if (candidate == null) {
      return false;
    }
    return candidate.toLowerCase() == requested.toLowerCase();
  }

  Future<String?> _normalizeExistingDirectory(String? path) async {
    final trimmed = path?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      return null;
    }

    final directory = Directory(trimmed);
    if (!await directory.exists()) {
      return null;
    }
    return p.normalize(directory.absolute.path);
  }

  List<String> _ancestors(String directoryPath) {
    final ancestors = <String>[];
    var current = p.normalize(directoryPath);
    while (true) {
      ancestors.add(current);
      final parent = p.dirname(current);
      if (parent == current) {
        break;
      }
      current = parent;
    }
    return ancestors;
  }

  void _pushRoot(List<_SkillLookupRoot> roots, _SkillLookupRoot root) {
    if (roots.any((existing) => existing.path == root.path)) {
      return;
    }
    roots.add(root);
  }
}

class _SkillFileSnapshot {
  final FileFreshness freshness;
  final String contents;
  final SkillFrontmatter metadata;

  const _SkillFileSnapshot({
    required this.freshness,
    required this.contents,
    required this.metadata,
  });
}

class _SkillLookupRoot {
  final String path;
  final SkillSourceScope scope;
  final SkillRootKind kind;
  final int precedence;

  const _SkillLookupRoot({
    required this.path,
    required this.scope,
    required this.kind,
    required this.precedence,
  });
}
