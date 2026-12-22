import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/compaction/compaction.dart';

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
    final retained = _labels(selection.tailMessages);
    return _labels(selection.sourceMessages).difference(retained).toList();
  }

  /// Ordered names from every tool call, deduplicated exactly.
  static Set<String> _labels(List<IndexedConversationMessage> rows) {
    final results = <String, Message>{
      for (final row in rows) ?row.message.toolCallId: row.message,
    };
    final labels = <String>{};
    for (final row in rows) {
      for (final call in row.message.toolCalls ?? const []) {
        if (call.name == 'skill_load' &&
            !(results[call.id]?.toolResult?.isError ?? false)) {
          final label = call.arguments['skill']?.toString().trim() ?? '';
          if (label.isNotEmpty && !label.contains('\n')) labels.add(label);
        }
        for (final match in _skillPath.allMatches(call.arguments.toString())) {
          final path = match.group(0)!;
          if (!path.contains(r'$') && !path.contains('*')) labels.add(path);
        }
      }
    }
    return labels;
  }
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
    final tailStart = (timeline.length - minimumRecentMessages).clamp(
      startIndex + 1,
      timeline.length - 1,
    );
    return _expandTailStart(
      timeline,
      tailStart,
    ).clamp(startIndex + 1, timeline.length - 1);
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
      final previous = timeline[start - 1].message;
      if (current.role == MessageRole.tool) {
        final ownerIndex = _owningAssistantIndex(timeline, start);
        if (ownerIndex != null) {
          start = ownerIndex;
          continue;
        }
      }
      if (current.role == MessageRole.assistant &&
          previous.role == MessageRole.user) {
        start--;
        continue;
      }
      break;
    }
    return start;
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
