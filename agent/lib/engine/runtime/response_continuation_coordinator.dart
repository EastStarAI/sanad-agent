import '../../core/models/llm_finish_reason.dart';
import '../../core/models/message.dart';
import '../../core/models/tool_call.dart';
import '../adapters/tool_call_leak.dart';

/// What the runner does with a provider reply that produced no text and no
/// tool call.
enum EmptyReplyDecision { none, retry, exhausted }

/// Turn-scoped budgets for semantic continuation and provider-state fallback.
///
/// These counters are intentionally independent from transport retry budgets.
class ResponseContinuationCoordinator {
  static const maxIncompleteContinuations = 3;
  static const maxLeakReelicits = 1;
  static const maxEmptyReplyRepeats = 2;

  int _incompleteContinuations = 0;
  int _leakReelicits = 0;
  int _emptyReplyRepeats = 0;
  bool _leakInstructionPending = false;
  bool _providerStateFallbackUsed = false;

  int get incompleteContinuations => _incompleteContinuations;

  /// A reply is empty only when it answered nothing: no text, no tool call,
  /// no attachment or media answer, and no tool result. Provider-state-only
  /// messages stay durable, and a terminal refusal classification keeps its
  /// existing handling instead of being repeated.
  static bool isEmptyReply(Message message) {
    if (message.role != MessageRole.assistant) return false;
    if (message.content?.trim().isNotEmpty ?? false) return false;
    if (message.toolCalls?.isNotEmpty ?? false) return false;
    if (message.attachments.isNotEmpty) return false;
    if (message.toolResult != null || message.toolCallId != null) return false;
    const mediaKeys = ['attachments', 'images', 'media'];
    for (final key in mediaKeys) {
      final value = message.metadata?[key];
      if ((value is List && value.isNotEmpty) ||
          (value is Map && value.isNotEmpty)) {
        return false;
      }
    }
    final finish = message.finishReason;
    if (finish == LLMFinishReason.failed ||
        finish == LLMFinishReason.cancelled) {
      return false;
    }
    final hasReasoning =
        (message.reasoning?.trim().isNotEmpty ?? false) ||
        (message.thought?.trim().isNotEmpty ?? false);
    if (message.providerState != null && !hasReasoning) return false;
    return true;
  }

  /// Decides the repeat for [message]: an empty reply gets at most
  /// [maxEmptyReplyRepeats] immediate repeats of the same request. An empty
  /// reply under the incomplete/length continuation budget keeps that budget's
  /// own continuation, so it ends the turn here instead of spending another.
  EmptyReplyDecision claimEmptyReply(Message message) {
    if (!isEmptyReply(message)) {
      _emptyReplyRepeats = 0;
      return EmptyReplyDecision.none;
    }
    if (message.finishReason == LLMFinishReason.incomplete ||
        message.finishReason == LLMFinishReason.length) {
      return EmptyReplyDecision.exhausted;
    }
    if (_emptyReplyRepeats >= maxEmptyReplyRepeats) {
      return EmptyReplyDecision.exhausted;
    }
    _emptyReplyRepeats += 1;
    return EmptyReplyDecision.retry;
  }

  bool claimIncompleteContinuation() {
    if (_incompleteContinuations >= maxIncompleteContinuations) return false;
    _incompleteContinuations += 1;
    return true;
  }

  /// A tool round made no progress only when every call in it was malformed:
  /// that round spends the same turn-scoped budget as an incomplete response,
  /// so a model that never fixes its calls ends the turn instead of looping
  /// for ever. A round with at least one readable call made progress and is
  /// not charged.
  bool claimMalformedToolContinuation(Iterable<ToolCall> toolCalls) {
    _emptyReplyRepeats = 0;
    final calls = toolCalls.toList(growable: false);
    final allMalformed =
        calls.isNotEmpty &&
        calls.every((call) => call.argumentParseError != null);
    return !allMalformed || claimIncompleteContinuation();
  }

  bool claimLeakContinuation() {
    if (_leakReelicits >= maxLeakReelicits) return false;
    _leakReelicits += 1;
    return true;
  }

  /// Claims the single leak re-request for [message] or throws the typed
  /// failure when the turn already used it. The next request from this
  /// continuation carries the outbound-only structured-call instruction.
  bool claimLeakRetryFor(Message message) {
    if (message.metadata?[ToolCallLeak.causeMetadataKey] !=
        ToolCallLeak.causeMetadataValue) {
      return false;
    }
    if (!claimLeakContinuation()) throw const ToolCallLeakException();
    _leakInstructionPending = true;
    return true;
  }

  bool takeLeakInstruction() {
    final pending = _leakInstructionPending;
    _leakInstructionPending = false;
    return pending;
  }

  List<Message> withLeakInstruction(List<Message> history, bool apply) => apply
      ? [
          ...history,
          Message(
            role: MessageRole.user,
            content: ToolCallLeak.retryInstruction,
          ),
        ]
      : history;

  Future<List<Message>> withLeakInstructionFrom(
    Future<List<Message>> Function() prepare,
    bool apply,
  ) async => withLeakInstruction(await prepare(), apply);

  bool claimProviderStateFallback() {
    if (_providerStateFallbackUsed) return false;
    _providerStateFallbackUsed = true;
    return true;
  }
}
