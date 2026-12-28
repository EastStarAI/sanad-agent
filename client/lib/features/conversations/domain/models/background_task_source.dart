import 'package:flutter/foundation.dart';

import 'package:sanad_client/features/conversations/domain/models/background_task_state.dart';

/// One background task of the session as the Agent's own list reports it
/// (`background_tasks_list`, Task 927): the durable source, never the loaded
/// history window, so a task that moved before the window is still listed.
@immutable
class AgentBackgroundTask {
  const AgentBackgroundTask({
    required this.taskId,
    required this.toolCallId,
    required this.toolName,
    required this.arguments,
    required this.state,
    required this.startedAt,
    required this.movedAt,
    required this.finishedAt,
    required this.runtimeMs,
  });

  final String taskId;
  final String? toolCallId;
  final String toolName;

  /// The display arguments the ordinary row uses (never a secret's values).
  final Map<String, dynamic> arguments;
  final BackgroundTaskState state;
  final DateTime? startedAt;
  final DateTime? movedAt;
  final DateTime? finishedAt;
  final int? runtimeMs;

  /// The model's description of the call, when it wrote one.
  String get description => arguments['description']?.toString().trim() ?? '';

  /// The command (or short target) of the call; empty for a question or a
  /// secret request.
  String get command => arguments['command']?.toString().trim() ?? '';

  @override
  bool operator ==(Object other) =>
      other is AgentBackgroundTask &&
      other.taskId == taskId &&
      other.toolCallId == toolCallId &&
      other.toolName == toolName &&
      mapEquals(other.arguments, arguments) &&
      other.state == state &&
      other.startedAt == startedAt &&
      other.movedAt == movedAt &&
      other.finishedAt == finishedAt &&
      other.runtimeMs == runtimeMs;

  @override
  int get hashCode => Object.hash(
    taskId,
    toolCallId,
    toolName,
    Object.hashAllUnordered(arguments.entries.map((e) => Object.hash(e.key, e.value))),
    state,
    startedAt,
    movedAt,
    finishedAt,
    runtimeMs,
  );
}

/// One page of the Agent's task list: every live task and one page of the
/// finished ones, newest finish first.
@immutable
class AgentBackgroundTaskList {
  const AgentBackgroundTaskList({
    required this.live,
    required this.finished,
    required this.hasMore,
    required this.nextCursor,
  });

  final List<AgentBackgroundTask> live;
  final List<AgentBackgroundTask> finished;
  final bool hasMore;
  final String? nextCursor;
}

/// The latest partial output (live) or delivered result (finished) of one task.
@immutable
class AgentBackgroundTaskOutput {
  const AgentBackgroundTaskOutput({
    required this.taskId,
    required this.state,
    required this.output,
    required this.truncated,
  });

  final String taskId;
  final BackgroundTaskState state;
  final String output;
  final bool truncated;
}

AgentBackgroundTask? agentBackgroundTaskFromJson(dynamic raw) {
  if (raw is! Map) return null;
  final taskId = raw['task_id']?.toString().trim() ?? '';
  if (taskId.isEmpty) return null;
  return AgentBackgroundTask(
    taskId: taskId,
    toolCallId: raw['tool_call_id']?.toString(),
    toolName: raw['tool_name']?.toString() ?? '',
    arguments: raw['arguments'] is Map
        ? Map<String, dynamic>.from(raw['arguments'] as Map)
        : const <String, dynamic>{},
    state: backgroundTaskStateFromToken(raw['state']?.toString()),
    startedAt: DateTime.tryParse(raw['started_at']?.toString() ?? ''),
    movedAt: DateTime.tryParse(raw['moved_at']?.toString() ?? ''),
    finishedAt: DateTime.tryParse(raw['finished_at']?.toString() ?? ''),
    runtimeMs: raw['runtime_ms'] is num ? (raw['runtime_ms'] as num).toInt() : null,
  );
}

AgentBackgroundTaskList? agentBackgroundTaskListFromJson(Map<String, dynamic> payload) {
  if (payload['error'] != null) return null;
  List<AgentBackgroundTask> read(dynamic raw) => [
    for (final item in raw is List ? raw : const [])
      if (agentBackgroundTaskFromJson(item) case final task?) task,
  ];
  return AgentBackgroundTaskList(
    live: read(payload['live']),
    finished: read(payload['finished']),
    hasMore: payload['has_more'] == true,
    nextCursor: payload['next_cursor']?.toString(),
  );
}

AgentBackgroundTaskOutput? agentBackgroundTaskOutputFromJson(Map<String, dynamic> payload) {
  if (payload['error'] != null) return null;
  final taskId = payload['task_id']?.toString().trim() ?? '';
  if (taskId.isEmpty) return null;
  return AgentBackgroundTaskOutput(
    taskId: taskId,
    state: backgroundTaskStateFromToken(payload['state']?.toString()),
    output: payload['output']?.toString() ?? '',
    truncated: payload['truncated'] == true,
  );
}
