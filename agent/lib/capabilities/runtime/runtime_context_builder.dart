import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/skills/skill_inventory.dart';
import 'package:sanad_agent/capabilities/skills/skill_registry.dart';
import 'package:sanad_agent/core/utils/bounded_lru_cache.dart';
import 'package:sanad_agent/core/utils/file_freshness.dart';
import 'package:sanad_agent/core/utils/turn_directory_snapshot.dart';
import 'package:sanad_agent/core/utils/turn_stage_trace.dart';

import 'workspace_path_resolver.dart';

/// Retention bounds for unchanged instruction files. Reuse still requires the
/// file's size, mode, modification time, and changed time to match the cached
/// snapshot.
const int _instructionSnapshotMaxEntries = 32;
const int _instructionSnapshotMaxChars = 1024 * 1024;
final BoundedLruCache<String, _InstructionSnapshot> _instructionSnapshots =
    BoundedLruCache<String, _InstructionSnapshot>(
      maxEntries: _instructionSnapshotMaxEntries,
      maxWeight: _instructionSnapshotMaxChars,
      weightOf: (snapshot) => snapshot.contents.length,
    );

class _InstructionSnapshot {
  final FileFreshness freshness;
  final String contents;

  const _InstructionSnapshot({
    required this.freshness,
    required this.contents,
  });
}

class _DiscoveredInstruction {
  final File file;
  final FileStat stat;

  const _DiscoveredInstruction(this.file, this.stat);
}

class RuntimeContextBuilder {
  static const int _maxInstructionChars = 20000;
  static const int _maxTotalInstructionChars = 40000;
  static const int _maxSkillEntries = 64;

  final WorkspacePathResolver _pathResolver;
  final SkillRegistry _skillRegistry;

  WorkspacePathResolver get pathResolver => _pathResolver;

  const RuntimeContextBuilder({
    WorkspacePathResolver pathResolver = const WorkspacePathResolver(),
    SkillRegistry skillRegistry = const SkillRegistry(),
  }) : _pathResolver = pathResolver,
       _skillRegistry = skillRegistry;

  /// Whether [registry] really offers attachment-only file tools this turn:
  /// a registered `file_read` that needs no workspace. A catalog that
  /// withheld (or group-disabled) the tools answers false.
  bool hasAttachmentTools(ToolsRegistry? registry) {
    if (registry == null) return false;
    final spec = registry.getSpec('file_read');
    return spec != null &&
        !spec.workspaceRequired &&
        registry.getTool('file_read') != null;
  }

  String buildWithoutWorkspace({bool hasAttachmentTools = false}) =>
      hasAttachmentTools
      ? 'No workspace is attached. Available file tools are limited to this conversation\u2019s attachments. For project files or terminal commands, select or create a workspace using the upper-left workspace control.'
      : 'No workspace is attached, so file and terminal tools are unavailable. If the user requests them, ask them to select an existing workspace or create one from the workspace control in the upper-left corner.';

  Future<String?> build({
    required String workspacePath,
    String? workspaceName,
    ToolsRegistry? registry,
  }) async {
    final root = _pathResolver.normalizeWorkspaceRoot(workspacePath);
    return TurnDirectorySnapshot().runWith(
      () => _build(root: root, workspaceName: workspaceName),
    );
  }

  Future<String?> _build({
    required String root,
    String? workspaceName,
  }) async {
    final lines = <String>[
      '# Runtime context',
      'Workspace: ${workspaceName?.trim().isNotEmpty == true ? workspaceName!.trim() : p.basename(root)}',
      'Working directory: $root (commands run here by default; do not "cd" to it)',
      '',
      'This context is regenerated per session. Treat it as the current local operating context, not as historical conversation content.',
    ];

    final instructionSections = await _renderInstructionFiles(root);
    if (instructionSections != null) {
      lines
        ..add('')
        ..addAll(instructionSections);
    }

    final skillSections = await _renderSkillSummaries(root);
    if (skillSections != null) {
      lines
        ..add('')
        ..addAll(skillSections);
    }

    final result = lines.join('\n').trim();
    return result.isEmpty ? null : result;
  }

  Future<List<String>?> _renderInstructionFiles(String root) async {
    final trace = TurnStageTrace.current;
    final watch = trace?.begin();
    final discovered = await _discoverInstructionFiles(root);
    if (discovered.isEmpty) {
      trace?.stage(
        'context_instructions',
        watch: watch,
        fields: {'files': 0, 'chars': 0},
      );
      trace?.notePreparationPart('instructions', watch?.finish());
      return null;
    }

    final contents = await Future.wait(
      discovered.map(_readInstructionSnapshot),
    );
    final sections = <String>[
      'Workspace instruction contracts (hierarchy: more specific contracts closer to the active workspace are listed first; parent contracts follow and provide broader defaults unless a closer contract specializes them):',
    ];
    var remaining = _maxTotalInstructionChars;
    var renderedChars = 0;
    for (var index = 0; index < discovered.length; index++) {
      final file = discovered[index].file;
      if (remaining <= 0) {
        sections.add(
          '_Additional instruction content omitted after reaching the prompt budget._',
        );
        break;
      }
      final raw = contents[index].contents;
      final trimmed = _sanitizeContent(raw.trim(), file.path);
      if (trimmed.isEmpty) {
        continue;
      }

      final limited = _truncateHeadTail(
        trimmed,
        remaining < _maxInstructionChars ? remaining : _maxInstructionChars,
        p.basename(file.path),
      );
      remaining -= limited.length;
      renderedChars += limited.length;
      sections
        ..add('## ${_describeFile(root, file.path)}')
        ..add(limited);
    }

    trace?.stage(
      'context_instructions',
      watch: watch,
      fields: {'files': discovered.length, 'chars': renderedChars},
    );
    trace?.notePreparationPart('instructions', watch?.finish());
    return sections.length > 1 ? sections : null;
  }

  Future<List<String>?> _renderSkillSummaries(String root) async {
    final trace = TurnStageTrace.current;
    final watch = trace?.begin();
    final report = await _skillRegistry.list(
      workspacePath: root,
      includeShadowed: false,
    );
    final activeSkills = report.skills
        .where((skill) => skill.active)
        .take(_maxSkillEntries)
        .toList(growable: false);
    if (activeSkills.isEmpty) {
      trace?.stage(
        'context_skills',
        watch: watch,
        fields: {'skills': report.skills.length, 'rendered': 0},
      );
      trace?.notePreparationPart('skills', watch?.finish());
      return null;
    }

    final sections = <String>['Available skills:'];
    for (final skill in activeSkills) {
      sections.addAll(_renderSkillSummary(skill));
    }

    if (report.skills.where((skill) => skill.active).length >
        activeSkills.length) {
      sections.add(
        '_Additional skills omitted after reaching the summary limit._',
      );
    }

    trace?.stage(
      'context_skills',
      watch: watch,
      fields: {'skills': report.skills.length, 'rendered': activeSkills.length},
    );
    trace?.notePreparationPart('skills', watch?.finish());
    return sections;
  }

  Future<List<_DiscoveredInstruction>> _discoverInstructionFiles(
    String root,
  ) async {
    final candidates = <File>[];
    final seen = <String>{};
    var current = Directory(root);
    while (true) {
      final dirPath = current.path;
      for (final name in const ['AGENTS.md', 'CLAUDE.md']) {
        final file = File(p.join(dirPath, name));
        if (seen.add(file.path)) candidates.add(file);
      }
      for (final name in const ['AGENTS.md', 'instructions.md']) {
        final file = File(p.join(dirPath, '.sanad', name));
        if (seen.add(file.path)) candidates.add(file);
      }
      final parent = current.parent;
      if (parent.path == current.path) break;
      current = parent;
    }
    if (candidates.isEmpty) return const [];
    final stats = await Future.wait(candidates.map(_statFileOrNull));
    final files = <_DiscoveredInstruction>[];
    for (var index = 0; index < candidates.length; index++) {
      final stat = stats[index];
      if (stat == null || stat.type != FileSystemEntityType.file) continue;
      files.add(_DiscoveredInstruction(candidates[index], stat));
    }
    return files;
  }

  Future<FileStat?> _statFileOrNull(File file) async {
    try {
      final stat = await TurnStageTrace.trackFileAccess(() => file.stat());
      return stat.type == FileSystemEntityType.notFound ? null : stat;
    } on FileSystemException {
      return null;
    }
  }

  Future<_InstructionSnapshot> _readInstructionSnapshot(
    _DiscoveredInstruction discovered,
  ) async {
    final file = discovered.file;
    final stat = discovered.stat;
    final cached = _instructionSnapshotIfFresh(file.path, stat);
    if (cached != null) {
      return cached;
    }
    final contents = await TurnStageTrace.trackFileAccess(
      () => file.readAsString(),
    );
    final snapshot = _InstructionSnapshot(
      freshness: fileFreshnessOf(stat),
      contents: contents,
    );
    _instructionSnapshots[file.path] = snapshot;
    return snapshot;
  }

  _InstructionSnapshot? _instructionSnapshotIfFresh(
    String path,
    FileStat stat,
  ) {
    final cached = _instructionSnapshots[path];
    if (cached == null) return null;
    if (cached.freshness != fileFreshnessOf(stat)) return null;
    return cached;
  }

  String _describeFile(String root, String path) {
    final normalizedRoot = root.endsWith(Platform.pathSeparator)
        ? root
        : '$root${Platform.pathSeparator}';
    if (path.startsWith(normalizedRoot)) {
      return '[Local Project Contract] ${path.substring(normalizedRoot.length)}';
    }
    return '[Parent Contract] $path';
  }

  String _truncateHeadTail(String content, int maxChars, String filename) {
    if (content.length <= maxChars) {
      return content;
    }

    final markerTemplate =
        '\n\n[...truncated $filename: kept H+T of ${content.length} chars.]\n\n';
    final availableChars = maxChars - markerTemplate.length;
    if (availableChars <= 16) {
      return content.substring(0, maxChars);
    }

    final headChars = (availableChars * 0.7).floor();
    final tailChars = availableChars - headChars;
    final head = content.substring(0, headChars);
    final tail = content.substring(content.length - tailChars);
    return '$head\n\n[...truncated $filename: kept $headChars+$tailChars of ${content.length} chars.]\n\n$tail';
  }

  String _sanitizeContent(String content, String filename) {
    final lower = content.toLowerCase();
    const injectionPatterns = [
      'ignore previous instructions',
      'ignore all instructions',
      'system prompt override',
      'you are now a',
    ];
    for (final pattern in injectionPatterns) {
      if (lower.contains(pattern)) {
        return '[SECURITY WARNING: Content from $filename was blocked because it contained potential prompt injection patterns. Content not loaded.]';
      }
    }
    return content;
  }

  List<String> _renderSkillSummary(SkillInventoryEntry skill) {
    final description = skill.description?.trim();
    return [
      'name: ${skill.name}',
      'description: ${description == null || description.isEmpty ? 'No description provided.' : description}',
      '',
    ];
  }
}
