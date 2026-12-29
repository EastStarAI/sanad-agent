import 'package:sanad_agent/capabilities/skills/skill_identity.dart';
import 'package:sanad_agent/capabilities/skills/skill_load_service.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/compaction/compaction.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';

import 'compaction_request_budget.dart';
import 'compaction_token_estimator.dart';

/// Indexed message row used by the compaction engine (Plan 53c C1).
class IndexedConversationMessage {
  final int rowId;
  final Message message;

  const IndexedConversationMessage({
    required this.rowId,
    required this.message,
  });
}

/// Result of head/tail partitioning for one compaction attempt.
class CompactionRangeSelection {
  final CompactionMessageRange sourceRange;
  final CompactionMessageRange retainedTailRange;
  final List<IndexedConversationMessage> sourceMessages;
  final List<IndexedConversationMessage> tailMessages;

  /// Complete-request budget the tail was selected against (Task 118).
  final CompactionSelectionBudget? budget;

  const CompactionRangeSelection({
    required this.sourceRange,
    required this.retainedTailRange,
    required this.sourceMessages,
    required this.tailMessages,
    this.budget,
  });

  CompactionRangeSelection withBudget(CompactionSelectionBudget budget) =>
      CompactionRangeSelection(
        sourceRange: sourceRange,
        retainedTailRange: retainedTailRange,
        sourceMessages: sourceMessages,
        tailMessages: tailMessages,
        budget: budget,
      );
}

/// Names the skills a compaction source range removes.
abstract final class SkillReminder {
  /// A path argument ending exactly in a SKILL.md file name.
  static final _skillPath = RegExp(
    r'''(?<![^\s"'`=(),;\[\]{}<>|&])[^\s"'`=(),;\[\]{}<>|&]*/SKILL\.md(?=$|[\s"'`=(),;\[\]{}<>|&])''',
  );

  static CompactionInternalSummary attach(
    CompactionInternalSummary summary,
    CompactionRangeSelection selection,
  ) => CompactionInternalSummary(
    previousSummaryAnchor: summary.previousSummaryAnchor,
    currentGoal: summary.currentGoal,
    latestUserRequest: summary.latestUserRequest,
    successCriteria: summary.successCriteria,
    constraints: summary.constraints,
    completedWork: summary.completedWork,
    activeState: summary.activeState,
    criticalContext: summary.criticalContext,
    decisions: summary.decisions,
    blockers: summary.blockers,
    filesAndPaths: summary.filesAndPaths,
    pendingAsks: summary.pendingAsks,
    remainingWork: summary.remainingWork,
    loadedSkillNames: _removed(selection),
  );

  static List<String> _removed(CompactionRangeSelection selection) {
    final source = _skills(selection.sourceMessages);
    final tail = _skills(selection.tailMessages);
    final tailPaths = {for (final skill in tail) ?skill.path};
    final tailNames = {for (final skill in tail) skill.name};
    final retainedNames = {
      for (final skill in tail)
        if (skill.path == null) skill.name,
    };
    final remaining = [
      for (final skill in source)
        if (skill.path != null
            ? !tailPaths.contains(skill.path) &&
                  !retainedNames.contains(skill.name)
            : !tailNames.contains(skill.name))
          skill,
    ];
    final pathsByName = <String, Set<String>>{};
    for (final skill in [...source, ...tail]) {
      final path = skill.path;
      if (path != null && _inSkillRoot(path)) {
        pathsByName.putIfAbsent(skill.name, () => {}).add(path);
      }
    }
    final labels = <String>[];
    final seen = <String>{};
    final emitted = <String>{};
    for (final skill in remaining) {
      final path = skill.path;
      if (path != null && !_inSkillRoot(path)) {
        // Outside a skill root the name cannot resolve; keep the path the
        // model can read again.
        if (seen.add(path)) labels.add(path);
        continue;
      }
      if (!emitted.add(skill.name)) continue;
      final paths = pathsByName[skill.name] ?? const <String>{};
      if (paths.length > 1) {
        // The same folder name in different roots: a bare name would reload
        // whichever root skill_load resolves first, so keep each path.
        final group = {
          for (final entry in remaining)
            if (entry.name == skill.name &&
                entry.path != null &&
                _inSkillRoot(entry.path!))
              entry.path!,
        };
        for (final path in group.isEmpty ? {skill.name} : group) {
          if (seen.add(path)) labels.add(path);
        }
      } else if (seen.add(skill.name)) {
        labels.add(skill.name);
      }
    }
    return labels;
  }

  /// Ordered skill references from every tool call, deduplicated exactly.
  static List<_SkillRef> _skills(List<IndexedConversationMessage> rows) {
    final results = <String, Message>{
      for (final row in rows) ?row.message.toolCallId: row.message,
    };
    final skills = <_SkillRef>[];
    final seen = <String>{};
    void add(_SkillRef skill) {
      if (seen.add('${skill.name}\u0000${skill.path ?? ''}')) skills.add(skill);
    }

    for (final row in rows) {
      for (final call in row.message.toolCalls ?? const []) {
        if (call.name == 'skill_load' &&
            !(results[call.id]?.toolResult?.isError ?? false)) {
          final label = call.arguments['skill']?.toString().trim() ?? '';
          if (label.isNotEmpty && !label.contains('\n')) {
            final path = _loadSourcePath(results[call.id]);
            final name = SkillIdentity.canonical(
              path == null ? label : _folderName(path),
            );
            if (name.isNotEmpty) add(_SkillRef(name: name, path: path));
          }
        }
        for (final match in _skillPath.allMatches(call.arguments.toString())) {
          final path = match.group(0)!;
          if (path.contains(r'$') || path.contains('*')) continue;
          final folder = _folderName(path);
          final name = SkillIdentity.canonical(folder);
          if (name.isNotEmpty) add(_SkillRef(name: name, path: path));
        }
      }
    }
    return skills;
  }

  /// The skill folder directly above a SKILL.md path.
  static String _folderName(String path) {
    final folderPath = path.substring(0, path.length - '/SKILL.md'.length);
    return folderPath.substring(folderPath.lastIndexOf('/') + 1);
  }

  /// Every registry skill root ends in `skills`, `commands`, or `omc-learned`.
  static bool _inSkillRoot(String path) {
    final folderPath = path.substring(0, path.length - '/SKILL.md'.length);
    final slash = folderPath.lastIndexOf('/');
    if (slash < 0) return false;
    final root = folderPath.substring(0, slash);
    return root == 'skills' ||
        root.endsWith('/skills') ||
        root == 'commands' ||
        root.endsWith('/commands') ||
        root == 'omc-learned' ||
        root.endsWith('/omc-learned');
  }

  /// The SKILL.md path a successful `skill_load` result reported loading.
  static String? _loadSourcePath(Message? result) {
    final text = result?.content ?? '';
    if (!text.startsWith(SkillLoadService.sourcePrefix)) return null;
    final path = text
        .substring(SkillLoadService.sourcePrefix.length)
        .split('\n')
        .first
        .trim();
    if (!path.endsWith('/SKILL.md') ||
        path.contains(r'$') ||
        path.contains('*')) {
      return null;
    }
    return path;
  }
}

class _SkillRef {
  final String name;
  final String? path;

  const _SkillRef({required this.name, required this.path});
}

/// Selects compressible head and tool-aware retained tail (Plan 53c Gate C1).
class CompactionTailSelector {
  final int minimumRecentMessages;

  const CompactionTailSelector({this.minimumRecentMessages = 1});

  bool hasCompressibleHead({
    required List<IndexedConversationMessage> timeline,
    CompactionMessageRange? previousSourceEnd,
  }) {
    if (timeline.isEmpty) return false;
    return _sourceStartIndex(timeline, previousSourceEnd) < timeline.length - 1;
  }

  /// Timeline index where the newest complete connected exchange starts: the
  /// shortest tail any selection retains.
  int minimalTailStart({
    required List<IndexedConversationMessage> timeline,
    CompactionMessageRange? previousSourceEnd,
  }) {
    final startIndex = _sourceStartIndex(timeline, previousSourceEnd);
    final tailStart = _minimumTailAnchor(timeline, startIndex);
    return _expandTailStart(
      timeline,
      tailStart,
    ).clamp(startIndex + 1, timeline.length - 1);
  }

  /// Timeline index of the [minimumRecentMessages]-th newest real row, skipping
  /// machine entries: a hook or background result never counts as the newest
  /// exchange or toward the minimum tail. With no real row, the newest row
  /// stands as before.
  int _minimumTailAnchor(
    List<IndexedConversationMessage> timeline,
    int startIndex,
  ) {
    var remaining = minimumRecentMessages;
    for (var index = timeline.length - 1; index > startIndex; index--) {
      if (MessageHistoryIdentity.isMachineOrigin(timeline[index].message)) {
        continue;
      }
      remaining--;
      if (remaining <= 0) return index;
    }
    return timeline.length - 1;
  }

  /// Timeline index of the first row after the previous summarized range.
  int sourceStartIndex({
    required List<IndexedConversationMessage> timeline,
    CompactionMessageRange? previousSourceEnd,
  }) => _sourceStartIndex(timeline, previousSourceEnd);

  /// Selects the newest connected tail whose cost fits [tailTokenBudget].
  ///
  /// [tailCost] prices the tail that starts at a timeline index as it will be
  /// transmitted; `null` means the cost is not measured and is treated as
  /// over budget. Without it the provider-neutral message estimate is used.
  CompactionRangeSelection select({
    required List<IndexedConversationMessage> timeline,
    required int tailTokenBudget,
    CompactionMessageRange? previousSourceEnd,
    int? Function(int tailStartIndex)? tailCost,
  }) {
    if (timeline.isEmpty) {
      throw ArgumentError('timeline must not be empty');
    }
    final startIndex = _sourceStartIndex(timeline, previousSourceEnd);
    if (startIndex >= timeline.length - 1) {
      throw ArgumentError('no compressible head remains');
    }
    final cost =
        tailCost ??
        (int start) => CompactionTokenEstimator.estimateMessages(
          timeline.sublist(start).map((entry) => entry.message),
        );

    var tailStart = minimalTailStart(
      timeline: timeline,
      previousSourceEnd: previousSourceEnd,
    );

    while (tailStart > startIndex + 1) {
      final expanded = _expandTailStart(
        timeline,
        tailStart - 1,
      ).clamp(startIndex + 1, timeline.length - 1);
      final groupTokens = cost(expanded);
      if (groupTokens == null || groupTokens > tailTokenBudget) {
        break;
      }
      tailStart = expanded;
    }

    final sourceEndRow = timeline[tailStart - 1].rowId;
    final sourceStartRow = timeline[startIndex].rowId;
    final tailEndRow = timeline.last.rowId;
    final tailStartRow = timeline[tailStart].rowId;

    return CompactionRangeSelection(
      sourceRange: CompactionMessageRange(
        start: CompactionMessageIdentity(sourceStartRow),
        end: CompactionMessageIdentity(sourceEndRow),
      ),
      retainedTailRange: CompactionMessageRange(
        start: CompactionMessageIdentity(tailStartRow),
        end: CompactionMessageIdentity(tailEndRow),
      ),
      sourceMessages: timeline.sublist(startIndex, tailStart),
      tailMessages: timeline.sublist(tailStart),
    );
  }

  int _sourceStartIndex(
    List<IndexedConversationMessage> timeline,
    CompactionMessageRange? previousSourceEnd,
  ) {
    if (previousSourceEnd == null) {
      return 0;
    }
    final index = timeline.indexWhere(
      (entry) => entry.rowId > previousSourceEnd.end.rowId,
    );
    return index < 0 ? timeline.length : index;
  }

  int _expandTailStart(List<IndexedConversationMessage> timeline, int index) {
    var start = index;
    while (start > 0) {
      final current = timeline[start].message;
      if (MessageHistoryIdentity.isMachineOrigin(current)) {
        start--;
        continue;
      }
      if (current.role == MessageRole.tool) {
        final ownerIndex = _owningAssistantIndex(timeline, start);
        if (ownerIndex != null) {
          start = ownerIndex;
          continue;
        }
      }
      if (current.role == MessageRole.assistant) {
        final previousIndex = _previousNonMachineIndex(timeline, start - 1);
        if (previousIndex >= 0 &&
            timeline[previousIndex].message.role == MessageRole.user) {
          start = previousIndex;
          continue;
        }
      }
      break;
    }
    return start;
  }

  int _previousNonMachineIndex(
    List<IndexedConversationMessage> timeline,
    int index,
  ) {
    var cursor = index;
    while (cursor >= 0 &&
        MessageHistoryIdentity.isMachineOrigin(timeline[cursor].message)) {
      cursor--;
    }
    return cursor;
  }

  int? _owningAssistantIndex(
    List<IndexedConversationMessage> timeline,
    int toolIndex,
  ) {
    final toolCallIds = <String>{};
    var cursor = toolIndex;
    while (cursor >= 0 && timeline[cursor].message.role == MessageRole.tool) {
      final toolCallId = timeline[cursor].message.toolCallId?.trim();
      if (toolCallId == null || toolCallId.isEmpty) return null;
      toolCallIds.add(toolCallId);
      cursor--;
    }
    if (cursor < 0) return null;

    final owner = timeline[cursor].message;
    if (owner.role != MessageRole.assistant) return null;
    final ownedCallIds = {
      for (final call in owner.toolCalls ?? const []) call.id,
    };
    if (ownedCallIds.isEmpty || !ownedCallIds.containsAll(toolCallIds)) {
      return null;
    }
    return cursor;
  }
}
