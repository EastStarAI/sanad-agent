import '../../core/models/message.dart';
import '../../core/models/tool_call.dart';
import '../adapters/tool_call_leak.dart';

/// Turn-scoped budgets for semantic continuation and provider-state fallback.
///
/// These counters are intentionally independent from transport retry budgets.
class ResponseContinuationCoordinator {
  static const maxIncompleteContinuations = 3;
  static const maxLeakReelicits = 1;

  int _incompleteContinuations = 0;
  int _leakReelicits = 0;
  bool _leakInstructionPending = false;
  bool _providerStateFallbackUsed = false;

  int get incompleteContinuations => _incompleteContinuations;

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
