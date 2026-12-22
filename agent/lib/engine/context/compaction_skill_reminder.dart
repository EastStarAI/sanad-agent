import 'package:sanad_agent/core/models/message.dart';

/// Names the skills whose loaded text a compaction source range removes.
abstract final class CompactionSkillReminder {
  static List<String> namesRemoved(
    Iterable<Message> sourceMessages,
    Iterable<Message> retainedTail,
  ) {
    final retained = _loaded(retainedTail).toSet();
    return _loaded(
      sourceMessages,
    ).where((name) => !retained.contains(name)).toSet().toList();
  }

  static List<String> _loaded(Iterable<Message> messages) {
    final results = <String, Message>{
      for (final entry in messages) ?entry.toolCallId: entry,
    };
    return [
      for (final entry in messages)
        for (final call in entry.toolCalls ?? const [])
          if (results[call.id] case final result?
              when result.toolResult?.isError != true)
            ?_name(call.name, call.arguments),
    ];
  }

  static String? _name(String tool, Map<String, dynamic> arguments) {
    final value = arguments[tool == 'skill_load' ? 'skill' : 'path']
        ?.toString()
        .trim();
    if (value == null || value.isEmpty) return null;
    if (tool == 'skill_load') return value;
    final lower = value.toLowerCase();
    return tool == 'file_read' &&
            (lower == 'skill.md' || lower.endsWith('/skill.md'))
        ? value
        : null;
  }
}
