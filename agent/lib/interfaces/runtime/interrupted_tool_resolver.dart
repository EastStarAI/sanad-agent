import 'package:sanad_agent/capabilities/tools/system/process_tree_controller.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/image_generation_binding.dart';
import 'package:sanad_agent/core/secrets_redactor.dart';
import 'package:sanad_agent/engine/runtime/tool_terminal_record.dart';

/// Prepared terminal records for tool calls whose outcome cannot be confirmed.
///
/// The caller composes [checkpointOutputs] and [historyMessages] into its own
/// atomic transaction (failed-turn closure or startup recovery), so a rollback
/// leaves no tool row behind.
class PreparedInterruptedTools {
  final List<ToolTerminalRecord> records;
  final Map<String, Map<String, dynamic>> checkpointOutputs;
  final Map<String, Message> historyMessages;

  const PreparedInterruptedTools({
    this.records = const [],
    this.checkpointOutputs = const {},
    this.historyMessages = const {},
  });

  bool get isEmpty => records.isEmpty;
}

/// Resolves interrupted or unrecorded tool calls to a neutral unknown-outcome
/// terminal record.
///
/// Shared by failed-turn closure (`FailedTurnCloser`) and startup recovery
/// (`SessionRecoveryRestorer`) so both record the same interrupted shell
/// partial output, terminal reason, and paired tool result shape.
class InterruptedToolResolver {
  static const String shellInterruptionSuffix =
      'The execution was interrupted unexpectedly because the agent stopped. '
      'Its outcome is unknown. Review the partial result before proceeding, '
      'and check the current system state before re-running the same '
      'execution.';

  static const String unknownOutcomeMessage =
      'Error: The turn ended before this tool reported a result. Its outcome '
      'is unknown. Check the current system state before running it again.';

  final SecretsRedactor secretsRedactor;

  const InterruptedToolResolver({
    this.secretsRedactor = const SecretsRedactor(),
  });

  /// Builds terminal records for the work item's executing tools and, when
  /// [includeUnpairedToolCalls] is true, for assistant tool calls that have no
  /// result row yet.
  ///
  /// When [shellOnly] is true this preserves startup recovery's exact rule:
  /// every executing tool must be `shell_execute`, otherwise nothing is
  /// prepared.
  Future<PreparedInterruptedTools> prepare({
    required String sessionId,
    required Map<String, dynamic> continuationMetadata,
    required List<Message> history,
    List<Message> durableHistory = const [],
    required String runId,
    required int generation,
    bool shellOnly = false,
    bool includeUnpairedToolCalls = false,
    String reason = 'daemon_interrupted',
  }) async {
    final metadata = continuationMetadata;
    final completedResults = Map<String, dynamic>.from(
      metadata['completed_tool_results'] as Map? ?? const {},
    );
    final completedOutputs = Map<String, dynamic>.from(
      metadata['completed_tool_outputs'] as Map? ?? const {},
    );
    final toolStartedAt = Map<String, dynamic>.from(
      metadata['tool_started_at'] as Map? ?? const {},
    );
    final progressByTool = Map<String, dynamic>.from(
      metadata['executing_tool_progress'] as Map? ?? const {},
    );
    final historyTerminalIds = <String>{
      for (final message in [...history, ...durableHistory])
        if (message.role == MessageRole.tool && message.toolCallId != null)
          message.toolCallId!,
    };
    final executing =
        List<String>.from(
          metadata['currently_executing_tools'] as List? ?? const [],
        ).where(
          (id) =>
              !completedResults.containsKey(id) &&
              !historyTerminalIds.contains(id),
        );

    if (shellOnly) {
      if (executing.isEmpty ||
          !executing.every((toolCallId) {
            final progress = progressByTool[toolCallId];
            return progress is Map && progress['tool_name'] == 'shell_execute';
          })) {
        return const PreparedInterruptedTools();
      }
    }

    final toolCallsById = _toolCallsById(history);
    for (final entry in _toolCallsById(durableHistory).entries) {
      toolCallsById.putIfAbsent(entry.key, () => entry.value);
    }

    final ids = <String>[...executing];
    if (includeUnpairedToolCalls) {
      for (final toolCallId in toolCallsById.keys) {
        if (ids.contains(toolCallId)) continue;
        if (completedResults.containsKey(toolCallId) ||
            historyTerminalIds.contains(toolCallId) ||
            completedOutputs.containsKey(toolCallId)) {
          continue;
        }
        ids.add(toolCallId);
      }
    }

    final records = <ToolTerminalRecord>[];
    final checkpointOutputs = <String, Map<String, dynamic>>{};
    final historyMessages = <String, Message>{};
    for (final toolCallId in ids) {
      final existing = ToolTerminalRecord.fromCheckpointOutput(
        completedOutputs[toolCallId] is Map
            ? Map<String, dynamic>.from(completedOutputs[toolCallId] as Map)
            : null,
      );
      if (existing?.isTerminalCancelled == true) {
        if (shellOnly) records.add(existing!);
        continue;
      }
      if (completedOutputs.containsKey(toolCallId)) continue;

      final toolCall = toolCallsById[toolCallId];
      final progressRaw = progressByTool[toolCallId];
      final progress = progressRaw is Map
          ? Map<String, dynamic>.from(progressRaw)
          : const <String, dynamic>{};
      final isShell =
          shellOnly ||
          progress['tool_name'] == 'shell_execute' ||
          toolCall?.name == 'shell_execute';
      final isGenerateImage =
          progress['tool_name'] == 'generate_image' ||
          toolCall?.name == 'generate_image';
      String message;
      String? cleanupOutcome;
      if (isShell) {
        final stdout = progress['stdout']?.toString().trimRight() ?? '';
        final stderr = progress['stderr']?.toString().trimRight() ?? '';
        final partial = [
          if (stdout.isNotEmpty) stdout,
          if (stderr.isNotEmpty) 'STDERR:\n$stderr',
        ].join('\n');
        message = partial.isEmpty
            ? shellInterruptionSuffix
            : '$partial\n$shellInterruptionSuffix';
        final fingerprint = ProcessFingerprint.tryParse(progress['process']);
        final cleanup = fingerprint == null
            ? null
            : await ProcessTreeController.terminatePersisted(fingerprint);
        cleanupOutcome = cleanup?.outcome.name ?? 'unknown_after_crash';
      } else if (isGenerateImage) {
        message = imageGenerationUnknownOutcomeMessage;
      } else {
        message = unknownOutcomeMessage;
      }
      final record = ToolTerminalRecord.interrupted(
        sessionId: sessionId,
        toolCallId: toolCallId,
        toolName: shellOnly
            ? 'shell_execute'
            : (toolCall?.name ?? 'unknown_tool'),
        runId: runId,
        modelStepId: metadata['model_step_id']?.toString(),
        generation: generation,
        message: message,
        reason: reason,
        cleanupOutcome: cleanupOutcome,
        startedAt: DateTime.tryParse(
          toolStartedAt[toolCallId]?.toString() ?? '',
        ),
      );
      records.add(record);
      checkpointOutputs[toolCallId] = record.toCheckpointOutput(
        arguments: secretsRedactor.redactMap(toolCall?.arguments ?? const {}),
      );
      historyMessages[toolCallId] = Message(
        role: MessageRole.tool,
        content: record.resultContent,
        toolCallId: toolCallId,
        metadata: record.toHistoryMetadata(),
      );
    }
    return PreparedInterruptedTools(
      records: records,
      checkpointOutputs: checkpointOutputs,
      historyMessages: historyMessages,
    );
  }

  Map<String, _InterruptedToolCall> _toolCallsById(List<Message> history) {
    final result = <String, _InterruptedToolCall>{};
    for (final message in history.reversed) {
      final calls = message.toolCalls;
      if (message.role != MessageRole.assistant || calls == null) continue;
      for (final call in calls) {
        result.putIfAbsent(
          call.id,
          () => _InterruptedToolCall(call.name, call.arguments),
        );
      }
    }
    return result;
  }
}

class _InterruptedToolCall {
  final String name;
  final Map<String, dynamic> arguments;

  const _InterruptedToolCall(this.name, this.arguments);
}
