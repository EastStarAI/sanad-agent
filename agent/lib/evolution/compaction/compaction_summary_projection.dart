import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/compaction/compaction.dart';

/// Formats internal summaries for ephemeral model projection only.
abstract final class CompactionSummaryProjection {
  CompactionSummaryProjection._();

  static const projectionMetadataKey = 'sanad_compaction_summary';

  /// The reminder line, or null when no usable name remains.
  static String? _skillReminder(List<String> names) {
    final labels = names
        .where((name) => !name.contains('\n'))
        .map((name) => '`$name`')
        .join(', ');
    if (labels.isEmpty) return null;
    return 'Skills loaded earlier in this conversation; compaction removed '
        'their text: $labels. Before you continue, reload the ones that define '
        'your current role or that your current task needs. Skip those that '
        'only served finished side work.';
  }

  /// Placeholder persisted for an absent section; it is not model content.
  static const _notRecorded = 'Not recorded.';

  static String format(
    CompactionInternalSummary summary, {
    bool names = false,
  }) {
    final sections = <String>[
      'Internal conversation summary (projection only; not user input):',
      'Current goal: ${summary.currentGoal.trim()}',
    ];
    void add(String label, String? value) {
      final trimmed = value?.trim();
      if (trimmed == null || trimmed.isEmpty || trimmed == _notRecorded) {
        return;
      }
      sections.add('$label: $trimmed');
    }

    add('Latest user request', summary.latestUserRequest);
    add('Success criteria', summary.successCriteria);
    add('Constraints', summary.constraints);
    add('Completed work', summary.completedWork);
    add('Active state', summary.activeState);
    add('Critical context', summary.criticalContext);
    add('Decisions', summary.decisions);
    add('Blockers', summary.blockers);
    add('Files and paths', summary.filesAndPaths);
    add('Pending asks', summary.pendingAsks);
    add('Remaining work', summary.remainingWork);
    if (summary.previousSummaryAnchor != null) {
      add('Previous summary anchor', summary.previousSummaryAnchor);
    }
    if (names) {
      final reminder = _skillReminder(summary.loadedSkillNames);
      if (reminder != null) sections.add(reminder);
    }
    return sections.join('\n');
  }
}

/// [messages] with the marked prior-summary message re-rendered without its
/// reminder, so the summarizing model cannot copy old names forward.
List<Message> summaryPassBase(
  List<Message> messages,
  CompactionInternalSummary? summary,
) {
  if (summary == null) return messages;
  final content = CompactionSummaryProjection.format(summary);
  return List.unmodifiable([
    for (final message in messages)
      message.metadata?[CompactionSummaryProjection.projectionMetadataKey] ==
              true
          ? message.copyWith(content: content)
          : message,
  ]);
}
