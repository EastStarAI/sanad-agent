import '../../core/models/message.dart';
import '../compaction/model_context_projection.dart';
import '../models/compaction_operation_record.dart';
import 'message_history_identity.dart';
import 'terminal_assistant_classifier.dart';

/// Classification fields for one active durable message row.
///
/// `SessionMessageRepository` extracts these fields directly in SQL for the
/// bounded status projection; [SessionHistorySummary.fromPersistedMessages]
/// builds the same rows from already-decoded messages so both paths share one
/// counting implementation.
class SessionHistorySummaryRow {
  final String? role;
  final bool supersededBySteer;
  final int toolCallCount;
  final String? reasoning;
  final String? thought;
  final String? content;
  final int embeddedUserMessages;
  final bool isRootUser;
  final bool isMachineOrigin;
  final bool hasTerminalStamp;

  const SessionHistorySummaryRow({
    required this.role,
    required this.supersededBySteer,
    required this.toolCallCount,
    required this.reasoning,
    required this.thought,
    required this.content,
    required this.embeddedUserMessages,
    required this.isRootUser,
    this.isMachineOrigin = false,
    required this.hasTerminalStamp,
  });

  /// Counts embedded user steer rows carried in a tool result's
  /// `metadata.steer_messages`.
  static int embeddedSteerCount(Object? rawSteerMessages) {
    if (rawSteerMessages is! List) return 0;
    var count = 0;
    for (final rawSteer in rawSteerMessages) {
      if (rawSteer is! Map) continue;
      final text = rawSteer['text']?.toString().trim();
      if (text == null || text.isEmpty) continue;
      count++;
    }
    return count;
  }
}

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
    final builder = SessionHistorySummaryBuilder();
    for (final persisted in persistedMessages) {
      final message = persisted.message;
      final role = message.role.name;
      final metadata = message.metadata;
      final isUser = role == MessageRole.user.name;
      final isTool = role == MessageRole.tool.name;
      builder.addRow(
        SessionHistorySummaryRow(
          role: role,
          supersededBySteer:
              role == MessageRole.assistant.name &&
              metadata?['superseded_by_steer'] == true,
          toolCallCount:
              role == MessageRole.assistant.name && message.toolCalls != null
              ? message.toolCalls!.length
              : 0,
          reasoning: isUser || isTool ? null : message.reasoning,
          thought: isUser || isTool ? null : message.thought,
          content: isUser || isTool ? null : message.content,
          embeddedUserMessages: isTool
              ? SessionHistorySummaryRow.embeddedSteerCount(
                  metadata?['steer_messages'],
                )
              : 0,
          isRootUser: MessageHistoryIdentity.isRootUser(message),
          isMachineOrigin: MessageHistoryIdentity.isMachineOrigin(message),
          hasTerminalStamp:
              role == MessageRole.assistant.name &&
              TerminalAssistantClassifier.hasStamp(message),
        ),
      );
    }
    return builder.build();
  }

  /// Returns the same typed counters with [extraRows] visible synthetic
  /// history rows added to the total row count.
  SessionHistorySummary withExtraRows(int extraRows) {
    if (extraRows == 0) return this;
    return SessionHistorySummary(
      messageCount: messageCount + extraRows,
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
}

/// Streaming classifier for active durable message rows.
///
/// It keeps only the previous terminal-candidate row's pending content flag so
/// terminal classification matches [TerminalAssistantClassifier.isTerminal]
/// without retaining any message or row list.
class SessionHistorySummaryBuilder {
  int _userMessages = 0;
  int _machineRows = 0;
  int _finalAnswers = 0;
  int _toolCalls = 0;
  int _toolResults = 0;
  int _reasoningRows = 0;
  int _thoughtRows = 0;
  _PendingAssistant? _pendingAssistant;

  void addRow(SessionHistorySummaryRow row) {
    _resolvePending(nextIsRootUser: row.isRootUser);
    final role = row.role;
    if (role == MessageRole.user.name) {
      if (row.isMachineOrigin) {
        _machineRows++;
      } else {
        _userMessages++;
      }
      return;
    }
    if (role == MessageRole.assistant.name && row.supersededBySteer) {
      if (_nonEmpty(row.content) != null) _thoughtRows++;
      return;
    }
    if (role == MessageRole.assistant.name && row.toolCallCount > 0) {
      final reasoning = _nonEmpty(row.reasoning);
      final thought = _nonEmpty(row.thought) ?? _nonEmpty(row.content);
      if (reasoning != null) _reasoningRows++;
      if (thought != null && thought != reasoning) _thoughtRows++;
      _toolCalls += row.toolCallCount;
      return;
    }
    if (role == MessageRole.tool.name) {
      _toolResults++;
      _userMessages += row.embeddedUserMessages;
      return;
    }
    final reasoning = _nonEmpty(row.reasoning);
    final typedThought = _nonEmpty(row.thought);
    if (reasoning != null) _reasoningRows++;
    if (typedThought != null && typedThought != reasoning) _thoughtRows++;
    final contentThought = _nonEmpty(row.content);
    final hasExtraContentThought =
        contentThought != null &&
        contentThought != reasoning &&
        contentThought != typedThought;
    if (role == MessageRole.assistant.name) {
      _pendingAssistant = _PendingAssistant(
        hasTerminalStamp: row.hasTerminalStamp,
        contentThought: hasExtraContentThought,
      );
    } else if (hasExtraContentThought) {
      _thoughtRows++;
    }
  }

  SessionHistorySummary build() {
    _resolvePending(nextIsRootUser: null);
    return SessionHistorySummary(
      messageCount:
          _userMessages +
          _machineRows +
          _finalAnswers +
          _toolCalls +
          _toolResults +
          _reasoningRows +
          _thoughtRows,
      userMessages: _userMessages,
      finalAnswers: _finalAnswers,
      toolCalls: _toolCalls,
      toolResults: _toolResults,
      reasoningRows: _reasoningRows,
      thoughtRows: _thoughtRows,
    );
  }

  void _resolvePending({required bool? nextIsRootUser}) {
    final pending = _pendingAssistant;
    if (pending == null) return;
    _pendingAssistant = null;
    final isTerminal = pending.hasTerminalStamp || nextIsRootUser != false;
    if (isTerminal) {
      _finalAnswers++;
    } else if (pending.contentThought) {
      _thoughtRows++;
    }
  }
}

final class _PendingAssistant {
  final bool hasTerminalStamp;
  final bool contentThought;

  const _PendingAssistant({
    required this.hasTerminalStamp,
    required this.contentThought,
  });
}

/// Whole-session summary plus the latest visible compaction operation and
/// latest display-only failed-turn descriptor.
class SessionHistoryStatusProjection {
  final SessionHistorySummary summary;
  final CompactionOperationRecord? latestCompaction;
  final int visibleCompactionCount;
  final int failedTurnCount;
  final Message? latestFailedTurn;

  const SessionHistoryStatusProjection({
    required this.summary,
    required this.latestCompaction,
    this.visibleCompactionCount = 0,
    this.failedTurnCount = 0,
    this.latestFailedTurn,
  });

  factory SessionHistoryStatusProjection.empty() =>
      const SessionHistoryStatusProjection(
        summary: SessionHistorySummary.empty,
        latestCompaction: null,
      );
}

String? _nonEmpty(String? value) {
  final normalized = value?.trim();
  return normalized == null || normalized.isEmpty ? null : normalized;
}
