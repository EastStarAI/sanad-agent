import '../../core/models/message.dart';
import '../compaction/model_context_projection.dart';
import '../models/compaction_operation_record.dart';
import 'terminal_assistant_classifier.dart';

/// Bounded whole-session projected history counts.
///
/// The counts mirror `SessionShowCommand._summarizeMessages` and the row
/// classification in `SessionHistoryProjector` without projecting or retaining
/// any history rows.
class SessionHistorySummary {
  final int messageCount;
  final int userMessages;
  final int finalAnswers;
  final int toolCalls;
  final int toolResults;
  final int reasoningRows;
  final int thoughtRows;

  const SessionHistorySummary({
    required this.messageCount,
    required this.userMessages,
    required this.finalAnswers,
    required this.toolCalls,
    required this.toolResults,
    required this.reasoningRows,
    required this.thoughtRows,
  });

  static const SessionHistorySummary empty = SessionHistorySummary(
    messageCount: 0,
    userMessages: 0,
    finalAnswers: 0,
    toolCalls: 0,
    toolResults: 0,
    reasoningRows: 0,
    thoughtRows: 0,
  );

  factory SessionHistorySummary.fromPersistedMessages(
    List<PersistedMessage> persistedMessages,
  ) {
    var userMessages = 0;
    var finalAnswers = 0;
    var toolCalls = 0;
    var toolResults = 0;
    var reasoningRows = 0;
    var thoughtRows = 0;
    for (var index = 0; index < persistedMessages.length; index++) {
      final message = persistedMessages[index].message;
      if (message.role == MessageRole.user) {
        userMessages++;
        continue;
      }
      if (message.role == MessageRole.assistant &&
          message.metadata?['superseded_by_steer'] == true) {
        if (_nonEmpty(message.content) != null) thoughtRows++;
        continue;
      }
      if (message.role == MessageRole.assistant &&
          message.toolCalls != null &&
          message.toolCalls!.isNotEmpty) {
        final reasoning = _nonEmpty(message.reasoning);
        final thought =
            _nonEmpty(message.thought) ?? _nonEmpty(message.content);
        if (reasoning != null) reasoningRows++;
        if (thought != null && thought != reasoning) thoughtRows++;
        toolCalls += message.toolCalls!.length;
        continue;
      }
      if (message.role == MessageRole.tool) {
        toolResults++;
        final steerMessages = message.metadata?['steer_messages'];
        if (steerMessages is List) {
          for (final rawSteer in steerMessages) {
            if (rawSteer is! Map) continue;
            final text = rawSteer['text']?.toString().trim();
            if (text == null || text.isEmpty) continue;
            userMessages++;
          }
        }
        continue;
      }
      final reasoning = _nonEmpty(message.reasoning);
      final typedThought = _nonEmpty(message.thought);
      final isTerminalAssistant = TerminalAssistantClassifier.isTerminal(
        message,
        next: index + 1 < persistedMessages.length
            ? persistedMessages[index + 1].message
            : null,
      );
      if (reasoning != null) reasoningRows++;
      if (typedThought != null && typedThought != reasoning) thoughtRows++;
      if (!isTerminalAssistant) {
        final thought = _nonEmpty(message.content);
        if (thought != null &&
            thought != reasoning &&
            thought != typedThought) {
          thoughtRows++;
        }
      } else {
        finalAnswers++;
      }
    }
    return SessionHistorySummary(
      messageCount:
          userMessages +
          finalAnswers +
          toolCalls +
          toolResults +
          reasoningRows +
          thoughtRows,
      userMessages: userMessages,
      finalAnswers: finalAnswers,
      toolCalls: toolCalls,
      toolResults: toolResults,
      reasoningRows: reasoningRows,
      thoughtRows: thoughtRows,
    );
  }

  Map<String, dynamic> toPayload() => <String, dynamic>{
    'message_count': messageCount,
    'user_messages': userMessages,
    'final_answers': finalAnswers,
    'tool_calls': toolCalls,
    'tool_results': toolResults,
    'reasoning_rows': reasoningRows,
    'thought_rows': thoughtRows,
  };

  static String? _nonEmpty(String? value) {
    final normalized = value?.trim();
    return normalized == null || normalized.isEmpty ? null : normalized;
  }
}

/// Whole-session summary plus the latest visible compaction operation.
class SessionHistoryStatusProjection {
  final SessionHistorySummary summary;
  final CompactionOperationRecord? latestCompaction;

  const SessionHistoryStatusProjection({
    required this.summary,
    required this.latestCompaction,
  });

  factory SessionHistoryStatusProjection.empty() =>
      const SessionHistoryStatusProjection(
        summary: SessionHistorySummary.empty,
        latestCompaction: null,
      );
}
