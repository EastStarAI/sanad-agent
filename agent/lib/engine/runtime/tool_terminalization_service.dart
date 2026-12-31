import '../../core/models/message.dart';
import '../../core/models/tool_call.dart';
import '../../core/provider_runtime/image_generation/image_generation_binding.dart';
import '../../core/secrets_redactor.dart';
import '../../evolution/db/persisted_runtime_state_repository.dart';
import '../../evolution/db/runtime/session_execution_state_coordinator.dart';
import '../agent_runner.dart';
import 'tool_terminal_record.dart';

/// Read-only prepared tool terminalization. The promotion transaction can
/// compose [commitPrepared] without re-reading durable state, and a retry after
/// rollback can prepare again from durable state.
class PreparedToolTerminals {
  final List<ToolTerminalRecord> records;
  final Map<String, Map<String, dynamic>> checkpointOutputs;
  final Map<String, Message> historyMessages;

  const PreparedToolTerminals({
    this.records = const [],
    this.checkpointOutputs = const {},
    this.historyMessages = const {},
  });

  bool get isEmpty => records.isEmpty;

  ToolTerminalRecord? recordFor(String toolCallId) {
    for (final record in records) {
      if (record.toolCallId == toolCallId) return record;
    }
    return null;
  }
}

/// Durable terminalization for tool calls interrupted by Stop or send-now.
class ToolTerminalizationService {
  final PersistedRuntimeStateRepository? repository;
  final SecretsRedactor secretsRedactor;

  const ToolTerminalizationService({
    required this.repository,
    this.secretsRedactor = const SecretsRedactor(),
  });

  /// Builds the cancelled terminal records, checkpoint outputs, and history
  /// messages for every currently executing tool without writing to the
  /// database.
  PreparedToolTerminals prepareExecutingTools({
    required String sessionId,
    required List<Message> history,
    List<Message> durableHistory = const [],
    required String workItemId,
    required String runId,
    required int generation,
    String? modelStepId,
    String? cleanupOutcome,
  }) {
    final repo = repository;
    if (repo == null) return const PreparedToolTerminals();

    final activeItem = repo.findActiveWorkItem(sessionId);
    if (activeItem == null) return const PreparedToolTerminals();

    final metadata = Map<String, dynamic>.from(activeItem.continuationMetadata);
    final completedResults = Map<String, dynamic>.from(
      metadata['completed_tool_results'] as Map? ?? const {},
    );
    final completedOutputs = Map<String, dynamic>.from(
      metadata['completed_tool_outputs'] as Map? ?? const {},
    );
    final toolStartedAt = Map<String, dynamic>.from(
      metadata['tool_started_at'] as Map? ?? const {},
    );
    final historyTerminalIds = <String>{
      for (final message in [...history, ...durableHistory])
        if (message.role == MessageRole.tool && message.toolCallId != null)
          message.toolCallId!,
    };
    final executingIds =
        List<String>.from(
              metadata['currently_executing_tools'] as List? ?? const [],
            )
            .where(
              (id) =>
                  !completedResults.containsKey(id) &&
                  !historyTerminalIds.contains(id),
            )
            .toList(growable: false);

    if (executingIds.isEmpty) {
      return const PreparedToolTerminals();
    }

    final toolCallsById = _toolCallsById(history);
    for (final entry in _toolCallsById(durableHistory).entries) {
      toolCallsById.putIfAbsent(entry.key, () => entry.value);
    }
    final terminalRecords = <ToolTerminalRecord>[];
    final additionalOutputs = <String, Map<String, dynamic>>{};

    for (final toolCallId in executingIds) {
      final existing = ToolTerminalRecord.fromCheckpointOutput(
        completedOutputs[toolCallId] is Map
            ? Map<String, dynamic>.from(completedOutputs[toolCallId] as Map)
            : null,
      );
      if (existing?.isTerminalCancelled == true) {
        terminalRecords.add(existing!);
        continue;
      }

      final toolCall = toolCallsById[toolCallId];
      final toolName = toolCall?.name ?? 'unknown_tool';
      final progressByTool = metadata['executing_tool_progress'];
      final progressRaw =
          progressByTool is Map ? progressByTool[toolCallId] : null;
      final progress =
          progressRaw is Map
              ? Map<String, dynamic>.from(progressRaw)
              : const <String, dynamic>{};
      final imageRequestSent =
          (toolName == 'generate_image' ||
              progress['tool_name'] == 'generate_image') &&
          progress['request_sent'] == true;
      final record = ToolTerminalRecord.cancelled(
        sessionId: sessionId,
        toolCallId: toolCallId,
        toolName: toolName,
        runId: runId,
        modelStepId: modelStepId,
        generation: generation,
        message:
            imageRequestSent ? imageGenerationUnknownOutcomeMessage : null,
        cleanupOutcome: cleanupOutcome,
        startedAt: DateTime.tryParse(
          toolStartedAt[toolCallId]?.toString() ?? '',
        ),
      );
      terminalRecords.add(record);

      final payload = record.toCheckpointOutput(
        arguments: secretsRedactor.redactMap(toolCall?.arguments ?? const {}),
      );
      additionalOutputs[toolCallId] = payload;
    }

    final messagesByToolCallId = {
      for (final record in terminalRecords)
        record.toolCallId: Message(
          role: MessageRole.tool,
          content: record.resultContent,
          toolCallId: record.toolCallId,
          metadata: record.toHistoryMetadata(modelStepId: modelStepId),
        ),
    };
    return PreparedToolTerminals(
      records: terminalRecords,
      checkpointOutputs: additionalOutputs,
      historyMessages: messagesByToolCallId,
    );
  }

  /// Result records of a commit filtered to the ids the commit accepted.
  static List<ToolTerminalRecord> committedRecords(
    PreparedToolTerminals prepared,
    Iterable<String> committedToolCallIds,
  ) {
    final committedIds = committedToolCallIds.toSet();
    return prepared.records
        .where((record) => committedIds.contains(record.toolCallId))
        .toList(growable: false);
  }

  /// Commits [prepared] in its own transaction through the checked owner.
  ToolTerminalCommitResult commitPrepared({
    required String sessionId,
    required String workItemId,
    required String runId,
    required int generation,
    required PreparedToolTerminals prepared,
  }) {
    final repo = repository;
    if (repo == null || prepared.records.isEmpty) {
      return const ToolTerminalCommitResult(
        outcome: ToolTerminalCommitOutcome.noChange,
      );
    }
    return repo.executionState.commitToolTerminals(
      sessionId: sessionId,
      workItemId: workItemId,
      runId: runId,
      generation: generation,
      checkpointOutputs: prepared.checkpointOutputs,
      historyMessages: prepared.historyMessages,
    );
  }

  List<ToolTerminalRecord> terminalizeExecutingTools({
    required String sessionId,
    required AgentRunner agentRunner,
    required String workItemId,
    required String runId,
    required int generation,
    String? modelStepId,
    String? cleanupOutcome,
  }) {
    final prepared = prepareExecutingTools(
      sessionId: sessionId,
      history: agentRunner.history,
      workItemId: workItemId,
      runId: runId,
      generation: generation,
      modelStepId: modelStepId,
      cleanupOutcome: cleanupOutcome,
    );
    if (prepared.isEmpty) return const [];
    final commit = commitPrepared(
      sessionId: sessionId,
      workItemId: workItemId,
      runId: runId,
      generation: generation,
      prepared: prepared,
    );
    final committed = committedRecords(prepared, commit.committedToolCallIds);
    for (final record in committed) {
      agentRunner.history.add(prepared.historyMessages[record.toolCallId]!);
    }
    return committed;
  }

  Map<String, ToolCall> _toolCallsById(List<Message> history) {
    final result = <String, ToolCall>{};
    for (final message in history.reversed) {
      final calls = message.toolCalls;
      if (message.role != MessageRole.assistant || calls == null) continue;
      for (final call in calls) {
        result.putIfAbsent(call.id, () => call);
      }
    }
    return result;
  }
}
