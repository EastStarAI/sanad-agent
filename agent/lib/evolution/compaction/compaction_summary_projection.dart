import 'package:sanad_agent/engine/compaction/compaction.dart';

/// Formats internal summaries for ephemeral model projection only.
abstract final class CompactionSummaryProjection {
  CompactionSummaryProjection._();

  static const projectionMetadataKey = 'sanad_compaction_summary';

  static const _skillReminderPrefix =
      'Skills loaded earlier in this conversation; compaction removed their text:';

  /// The one English line naming skills this compaction removed.
  static String skillReminder(List<String> names) =>
      '$_skillReminderPrefix ${names.map((name) => '`$name`').join(', ')}. '
      'Before you continue, reload the ones that define your current role or '
      'that your current task needs. Skip those that only served finished '
      'side work.';

  /// [content] without a trailing skill reminder line, if it carries one.
  static String withoutSkillReminder(String content) {
    final index = content.lastIndexOf('\n$_skillReminderPrefix');
    return index < 0 ? content : content.substring(0, index);
  }

  /// Placeholder persisted for an absent section; it is not model content.
  static const _notRecorded = 'Not recorded.';

  static String format(CompactionInternalSummary summary) {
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
    if (summary.loadedSkillNames.isNotEmpty) {
      sections.add(skillReminder(summary.loadedSkillNames));
    }
    return sections.join('\n');
  }
}
