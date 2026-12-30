import '../../core/models/message.dart';
import '../../core/models/tool_execution_result.dart';
import '../../core/models/user_attachment.dart';
import '../agent_runner.dart';
import 'steer_coordinator.dart' as steer_lib;

/// Bridges [SteerCoordinator] history access back to the runner so the
/// coordinator never owns a history list.
class RunnerSteerCallbacks extends steer_lib.SteerCallbacks {
  final AgentRunner _runner;

  RunnerSteerCallbacks(this._runner);

  @override
  int get currentTurnStartIndex => _runner.currentTurnStartIndex;

  @override
  int get historyLength => _runner.history.length;

  @override
  MessageRole messageRoleAt(int index) => _runner.history[index].role;

  @override
  String? messageContentAt(int index) => _runner.history[index].content;

  @override
  Map<String, dynamic>? messageMetadataAt(int index) =>
      _runner.history[index].metadata;

  @override
  bool get supportsAttachmentSteerDelivery =>
      _runner.supportsAttachmentSteerDeliveryForCallback;

  @override
  List<UserAttachment> loadPendingSteerAttachments(
    steer_lib.PendingSteer steer,
  ) => _runner.loadPendingSteerAttachmentsForCallback(steer);

  @override
  void updateMessage(
    int index, {
    String? content,
    Map<String, dynamic>? metadata,
  }) {
    final msg = _runner.history[index];
    var updatedToolResult = msg.toolResult;
    var clearToolResult = false;
    if (content != null && updatedToolResult != null) {
      final previousText = updatedToolResult.displayText;
      if (content.startsWith(previousText)) {
        final suffix = content.substring(previousText.length);
        final blocks = updatedToolResult.blocks.toList();
        final lastTextIndex = blocks.lastIndexWhere(
          (block) => block is ToolTextBlock,
        );
        final previousBlock = blocks[lastTextIndex] as ToolTextBlock;
        blocks[lastTextIndex] = ToolTextBlock(
          text: '${previousBlock.text}$suffix',
        );
        updatedToolResult = ToolExecutionResult(
          blocks: blocks,
          isError: updatedToolResult.isError,
          errorCode: updatedToolResult.errorCode,
        );
      } else {
        clearToolResult = true;
      }
    }
    _runner.history[index] = msg.copyWith(
      content: content ?? msg.content,
      toolResult: clearToolResult ? null : updatedToolResult,
      clearToolResult: clearToolResult,
      metadata: metadata ?? msg.metadata,
    );
  }

  @override
  void restoreMessageMetadata(int index, Map<String, dynamic>? metadata) {
    final message = _runner.history[index];
    _runner.history[index] = Message(
      role: message.role,
      content: message.content,
      attachments: message.attachments,
      toolCalls: message.toolCalls,
      toolCallId: message.toolCallId,
      toolResult: message.toolResult,
      thought: message.thought,
      reasoning: message.reasoning,
      providerState: message.providerState,
      finishReason: message.finishReason,
      metadata: metadata,
    );
  }

  @override
  void addUserMessage(Message message) {
    _runner.history.add(message);
    // Actual delivery feeds the UserPromptSubmit queue (never a history
    // scan), so a steer gets its hook exactly once, at the next drain.
    _runner.noteUserPromptSubmitDelivery(message);
  }

  @override
  void rollbackAddedUserMessages(int count) {
    if (count <= 0 || count > _runner.history.length) return;
    _runner.history.removeRange(
      _runner.history.length - count,
      _runner.history.length,
    );
    _runner.noteUserPromptSubmitRollback(count);
  }

  @override
  int lastAssistantIndex() {
    return _runner.history.lastIndexWhere(
      (message) => message.role == MessageRole.assistant,
    );
  }

  @override
  void commitPendingSteerDelivery(
    List<steer_lib.PendingSteerPlacement> placements,
  ) => _runner.commitPendingSteerDeliveryForCallback(placements);

  @override
  bool reservePendingSteer(steer_lib.PendingSteer steer) =>
      _runner.reservePendingSteerForCallback(steer);

  @override
  void releasePendingSteerAfterDeliveryFailure(steer_lib.PendingSteer steer) =>
      _runner.releasePendingSteerAfterDeliveryFailureForCallback(steer);
}
