import 'package:logging/logging.dart';

import '../../../core/di.dart';
import '../../../core/models/tool_execution_result.dart';
import '../../../engine/runtime/run_cancellation_scope.dart';
import '../../../engine/runtime/tool_background_registry.dart';
import '../../../evolution/db/persisted_runtime_state_repository.dart';
import '../../../evolution/db/runtime/background_tool_task_repository.dart';
import '../../models/local_tool_spec.dart';
import '../background_call_arguments.dart';
import '../base_tool.dart';
import '../runtime/spec_backed_tool.dart';

/// The companion tool of a background call: `list`, `output` and `stop`.
///
/// There is deliberately no `wait`: a finished result arrives in the
/// conversation by itself, and waiting in a loop is the most frequent trouble
/// in the reference tools. Every action is scoped to the caller's own
/// conversation; a task id of another session is answered as not found and is
/// never read or stopped.
class BackgroundTaskTool extends SpecBackedTool {
  BackgroundTaskTool({
    ToolBackgroundRegistry? registry,
    BackgroundToolTaskRepository? repository,
  }) : _registry = registry,
       _repository = repository;

  final ToolBackgroundRegistry? _registry;
  final BackgroundToolTaskRepository? _repository;

  /// How many identical `output` reads are remembered per task.
  final Map<String, String> _lastRead = {};
  final Map<String, int> _unchangedReads = {};

  static final Logger _logger = Logger('BackgroundTaskTool');

  ToolBackgroundRegistry? get _tasks =>
      _registry ??
      (getIt.isRegistered<ToolBackgroundRegistry>()
          ? getIt<ToolBackgroundRegistry>()
          : null);

  BackgroundToolTaskRepository? get _records =>
      _repository ??
      (getIt.isRegistered<PersistedRuntimeStateRepository>()
          ? getIt<PersistedRuntimeStateRepository>().backgroundTasks
          : null);

  @override
  LocalToolSpec get toolSpec => const LocalToolSpec(
    name: BackgroundCallArguments.companionToolName,
    displayName: 'Background Task',
    description:
        'Follow or stop a call that is running in the background of this '
        'conversation. `list` shows every live task and the most recent '
        'finished ones, `output` reads the latest '
        'output of one task, and `stop` stops one task. A finished result '
        'arrives in the conversation by itself; there is no wait action.',
    inputSchema: {
      'type': 'object',
      'properties': {
        'action': {
          'type': 'string',
          'enum': ['list', 'output', 'stop'],
          'description': 'What to do with the background work.',
        },
        'task_id': {
          'type': 'string',
          'description':
              'The task id from the first entry; required for output and stop.',
        },
      },
      'required': ['action'],
      'additionalProperties': false,
    },
    source: {'type': 'builtin_local', 'id': 'sanad-agent.system'},
    category: 'system',
    workspaceRequired: false,
    approval: {'mode': 'default', 'sensitive': false},
    execution: {'target': 'local_runtime'},
    serverName: 'system',
  );

  @override
  Future<String> execute(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => (await executeResult(args, context: context)).displayText;

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async {
    final sessionId = context?.sessionId ?? '';
    final action = args['action']?.toString().trim();
    final taskId = args['task_id']?.toString().trim();
    switch (action) {
      case 'list':
        return _text(_list(sessionId));
      case 'output':
        if (taskId == null || taskId.isEmpty) {
          throw const FormatException('task_id is required for output.');
        }
        return _text(_output(sessionId, taskId));
      case 'stop':
        if (taskId == null || taskId.isEmpty) {
          throw const FormatException('task_id is required for stop.');
        }
        return _text(await _stop(sessionId, taskId));
      default:
        throw const FormatException(
          'action must be one of list, output or stop.',
        );
    }
  }

  static ToolExecutionResult _text(String text) =>
      ToolExecutionResult.text(text);

  String _list(String sessionId) {
    final lines = <String>[];
    final seen = <String>{};
    for (final task in _tasks?.tasksFor(sessionId) ?? const <BackgroundToolTask>[]) {
      if (task.status.isTerminal) continue;
      seen.add(task.taskId);
      lines.add(_describe(
        taskId: task.taskId,
        toolName: task.toolName,
        status: task.status.storageName,
        startedAt: task.startedAt,
        deadlineAt: task.deadlineAt,
      ));
    }
    final durable = _records?.findListForSession(sessionId);
    for (final record in durable?.live ?? const <BackgroundToolTaskRecord>[]) {
      if (!seen.add(record.taskId)) continue;
      lines.add(_describe(
        taskId: record.taskId,
        toolName: record.toolName,
        status: record.status.storageName,
        startedAt: record.createdAt,
        deadlineAt: record.deadlineAt,
      ));
    }
    for (final record
        in durable?.recentFinished ?? const <BackgroundToolTaskRecord>[]) {
      if (!seen.add(record.taskId)) continue;
      lines.add(_describe(
        taskId: record.taskId,
        toolName: record.toolName,
        status: record.status.storageName,
        startedAt: record.createdAt,
        deadlineAt: record.deadlineAt,
      ));
    }
    final older = durable?.olderFinishedCount ?? 0;
    if (older > 0) {
      lines.add(
        '$older older finished ${older == 1 ? 'task is' : 'tasks are'} not '
        'shown; `output` and `stop` still accept their task ids.',
      );
    }
    if (lines.isEmpty) return 'No background tasks in this conversation.';
    return lines.join('\n');
  }

  String _describe({
    required String taskId,
    required String toolName,
    required String status,
    required DateTime startedAt,
    DateTime? deadlineAt,
  }) {
    final deadline = deadlineAt == null
        ? ''
        : ', deadline ${deadlineAt.toUtc().toIso8601String()}';
    return '- $taskId $toolName [$status] started '
        '${startedAt.toUtc().toIso8601String()}$deadline';
  }

  String _output(String sessionId, String taskId) {
    final live = _tasks?.task(taskId);
    if (live != null) {
      if (live.sessionId != sessionId) return _notFound(taskId);
      final output = live.partialOutput.trimRight();
      return _withUnchangedNote(
        taskId,
        output.isEmpty
            ? 'No output yet. The task is still running; its result arrives '
                  'in this conversation by itself.'
            : output,
      );
    }
    final record = _records?.findTask(taskId);
    if (record == null || record.sessionId != sessionId) {
      return _notFound(taskId);
    }
    if (record.status.isTerminal) {
      return 'Task $taskId is ${record.status.storageName}. Its result was '
          'already delivered to this conversation.';
    }
    return _withUnchangedNote(
      taskId,
      'Task $taskId is ${record.status.storageName}; no live process owns it '
      'in this daemon.',
    );
  }

  /// After two unchanged reads the answer says the result arrives by itself,
  /// so the model stops polling.
  String _withUnchangedNote(String taskId, String text) {
    final unchanged = _lastRead[taskId] == text
        ? (_unchangedReads[taskId] ?? 0) + 1
        : 0;
    _lastRead[taskId] = text;
    _unchangedReads[taskId] = unchanged;
    if (unchanged < 1) return text;
    return '$text\n\nNo change since the last read. The result arrives in this '
        'conversation by itself when the task ends; do not check again.';
  }

  Future<String> _stop(String sessionId, String taskId) async {
    final live = _tasks?.task(taskId);
    final record = live == null ? _records?.findTask(taskId) : null;
    if ((live?.sessionId ?? record?.sessionId) != sessionId) {
      return _notFound(taskId);
    }
    final registry = _tasks;
    if (registry != null &&
        (live != null || record?.status == BackgroundToolTaskStatus.awaitingUser)) {
      final stopped = await registry.cancelToolCall(
        sessionId,
        live?.toolCallId ?? record!.toolCallId,
        reason: RunCancellationReason.assistantStop,
      );
      if (!stopped) {
        return 'Task $taskId is already answering; its result is on the way.';
      }
      return 'Task $taskId stopped.';
    }
    if (record == null) return _notFound(taskId);
    if (record.status.isTerminal) {
      return 'Task $taskId is ${record.status.storageName}; it is not '
          'running.';
    }
    _logger.info('Stop for a task with no live process: ${record.status.name}');
    return 'Task $taskId is ${record.status.storageName}; it is not running '
        'in this daemon.';
  }

  static String _notFound(String taskId) =>
      'No background task $taskId in this conversation.';
}
