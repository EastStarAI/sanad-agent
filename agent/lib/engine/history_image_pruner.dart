import '../core/models/message.dart';
import '../core/models/persisted_tool_media.dart';
import '../core/models/tool_execution_result.dart';

/// Visible replacement for pixels omitted from a model request after their
/// processing window. Canonical history only carries it once the bytes are
/// durably secured.
const String prunedHistoryImageMarker =
    '[image data removed after model processing]';

/// Canonical rich-history retention defaults.
const int retainedCompletedImageTurns = 3;
const int maxRetainedHistoryImageBytes = 24 * 1024 * 1024;

/// Durable-byte writer for an image block that is about to leave canonical
/// history. Returning null means no durable copy exists, so the block keeps its
/// inline payload and the model-facing projection bounds it separately.
typedef PersistPrunedImage =
    PersistedToolImageMedia? Function(
      int messageIndex,
      int blockIndex,
      ToolImageBlock block,
    );

/// Proof that a recorded durable reference still reads back verified bytes.
/// A reference that fails must never cost the surviving inline payload.
typedef VerifyPersistedImage =
    bool Function(int messageIndex, PersistedToolImageMedia media);

class HistoryImagePruneResult {
  final List<Message> messages;
  final bool changed;
  final int retainedImageBytes;

  /// Out-of-window blocks kept because their durable copy could not be proven
  /// (stale reference, failed write, unreadable metadata, or an unwired store).
  final int skippedBlocks;

  const HistoryImagePruneResult({
    required this.messages,
    required this.changed,
    required this.retainedImageBytes,
    this.skippedBlocks = 0,
  });
}

/// Bounded retention for images inside canonical conversation history.
///
/// Two owners share one policy window:
/// * [prune] is the only transform allowed to rewrite canonical history, and it
///   replaces an out-of-window payload only when a verified durable copy exists
///   or [PersistPrunedImage] just secured one. A displayed image the Agent
///   cannot re-supply is never destroyed, even when that crosses the cap.
/// * [projectForModel] bounds a provider request on a copy: out-of-window
///   payloads are omitted from the request while canonical history keeps them.
class HistoryImagePruner {
  static HistoryImagePruneResult prune(
    List<Message> history, {
    int recentCompletedTurns = retainedCompletedImageTurns,
    int maxRetainedBytes = maxRetainedHistoryImageBytes,
    PersistPrunedImage? persistImage,
    VerifyPersistedImage? verifyPersisted,
  }) {
    final plan = _plan(history, recentCompletedTurns, maxRetainedBytes);
    if (plan.targets.isEmpty) {
      return HistoryImagePruneResult(
        messages: List<Message>.unmodifiable(history),
        changed: false,
        retainedImageBytes: plan.retainedImageBytes,
      );
    }

    var retainedImageBytes = plan.retainedImageBytes;
    var skippedBlocks = 0;
    final replacedByMessage = <int, Set<int>>{};
    final metadataByMessage = <int, Map<String, dynamic>>{};
    for (final target in plan.targets) {
      final message = history[target.messageIndex];
      final block = message.toolResult!.blocks[target.blockIndex];
      if (block is! ToolImageBlock) continue;
      if (PersistedToolImageMedia.hasUnreadableMetadata(message.metadata)) {
        // Rebuilding the reference list from a partial read would drop a sibling
        // entry this writer cannot parse. Keep the bytes and the metadata as-is.
        retainedImageBytes += _decodedBytes(block.dataBase64);
        skippedBlocks++;
        continue;
      }
      var durable = _persistedAt(message, target.blockIndex);
      if (durable != null &&
          verifyPersisted != null &&
          !verifyPersisted(target.messageIndex, durable)) {
        // A recorded reference that no longer reads back verified bytes is not a
        // durable copy; fall through so the surviving inline payload is tried.
        durable = null;
      }
      if (durable == null && persistImage != null) {
        try {
          durable = persistImage(target.messageIndex, target.blockIndex, block);
        } on Object {
          durable = null;
        }
      }
      if (durable == null) {
        // The inline payload is the only surviving copy of a displayed image.
        retainedImageBytes += _decodedBytes(block.dataBase64);
        skippedBlocks++;
        continue;
      }
      replacedByMessage
          .putIfAbsent(target.messageIndex, () => <int>{})
          .add(target.blockIndex);
      metadataByMessage[target.messageIndex] =
          PersistedToolImageMedia.withMedia(
            metadataByMessage[target.messageIndex] ?? message.metadata,
            durable,
          );
    }
    if (replacedByMessage.isEmpty) {
      return HistoryImagePruneResult(
        messages: List<Message>.unmodifiable(history),
        changed: false,
        retainedImageBytes: retainedImageBytes,
        skippedBlocks: skippedBlocks,
      );
    }

    final transformed = List<Message>.of(history);
    for (final entry in replacedByMessage.entries) {
      transformed[entry.key] = _replacement(
        history[entry.key],
        entry.value,
        metadata: metadataByMessage[entry.key],
      );
    }
    return HistoryImagePruneResult(
      messages: List<Message>.unmodifiable(transformed),
      changed: true,
      retainedImageBytes: retainedImageBytes,
      skippedBlocks: skippedBlocks,
    );
  }

  /// Provider-visible copy of [history] with every out-of-window image payload
  /// omitted.
  ///
  /// This never mutates [history], never writes a reference, and never removes a
  /// durable reference: it only replaces pixels the model no longer needs with
  /// [prunedHistoryImageMarker]. Returns the exact input list when nothing is out
  /// of window, so the common turn allocates nothing.
  static List<Message> projectForModel(
    List<Message> history, {
    int recentCompletedTurns = retainedCompletedImageTurns,
    int maxRetainedBytes = maxRetainedHistoryImageBytes,
  }) {
    // `show_image` pictures are for the user only: their pixels never enter a
    // model request, in any window. The block is removed (not marked), so the
    // model reads only the handler's short shown-to-user text. Canonical
    // history keeps the block for the Client/history projections.
    final shown = _shownImageIndexes(history);
    final plan = _plan(history, recentCompletedTurns, maxRetainedBytes);
    if (plan.targets.isEmpty && shown.isEmpty) return history;
    final byMessage = <int, Set<int>>{};
    for (final target in plan.targets) {
      byMessage
          .putIfAbsent(target.messageIndex, () => <int>{})
          .add(target.blockIndex);
    }
    final projected = List<Message>.of(history);
    for (final entry in byMessage.entries) {
      projected[entry.key] = _replacement(history[entry.key], entry.value);
    }
    for (final index in shown) {
      final result = projected[index].toolResult!;
      projected[index] = projected[index].copyWith(
        toolResult: ToolExecutionResult(
          schemaVersion: result.schemaVersion,
          blocks: [
            for (final block in result.blocks)
              if (block is! ToolImageBlock) block,
          ],
          isError: result.isError,
          errorCode: result.errorCode,
        ),
      );
    }
    return List<Message>.unmodifiable(projected);
  }

  static Set<int> _shownImageIndexes(List<Message> history) {
    final nameByCallId = <String, String>{};
    for (final message in history) {
      for (final call in message.toolCalls ?? const []) {
        nameByCallId[call.id] = call.name;
      }
    }
    return {
      for (var i = 0; i < history.length; i++)
        if (history[i].toolResult?.blocks.any((b) => b is ToolImageBlock) ==
                true &&
            nameByCallId[
                    history[i].toolCallId ??
                        history[i].metadata?['tool_call_id']?.toString()] ==
                'show_image')
          i,
    };
  }

  static Message _replacement(
    Message message,
    Set<int> blockIndexes, {
    Map<String, dynamic>? metadata,
  }) {
    final result = message.toolResult!;
    final blocks = <ToolResultBlock>[
      for (var index = 0; index < result.blocks.length; index++)
        if (blockIndexes.contains(index))
          ToolTextBlock(text: prunedHistoryImageMarker)
        else
          result.blocks[index],
    ];
    final replacement = ToolExecutionResult(
      schemaVersion: result.schemaVersion,
      blocks: blocks,
      isError: result.isError,
      errorCode: result.errorCode,
    );
    return message.copyWith(toolResult: replacement, metadata: metadata);
  }

  static _ImagePrunePlan _plan(
    List<Message> history,
    int recentCompletedTurns,
    int maxRetainedBytes,
  ) {
    if (recentCompletedTurns < 0 || maxRetainedBytes < 0) {
      throw ArgumentError('History image retention limits must be non-negative');
    }

    final completedTurnByMessage = List<int?>.filled(history.length, null);
    var turnStart = 0;
    var completedTurns = 0;
    for (var index = 0; index < history.length; index++) {
      if (!_isCompletedAssistant(history[index])) continue;
      for (var member = turnStart; member <= index; member++) {
        completedTurnByMessage[member] = completedTurns;
      }
      completedTurns++;
      turnStart = index + 1;
    }

    final targets = <({int messageIndex, int blockIndex})>{};
    final retained =
        <({int messageIndex, int blockIndex, int bytes, int turn})>[];
    final oldestPreservedTurn = completedTurns - recentCompletedTurns;
    for (var messageIndex = 0; messageIndex < history.length; messageIndex++) {
      final result = history[messageIndex].toolResult;
      if (result == null) continue;
      final turn = completedTurnByMessage[messageIndex];
      for (
        var blockIndex = 0;
        blockIndex < result.blocks.length;
        blockIndex++
      ) {
        final block = result.blocks[blockIndex];
        if (block is! ToolImageBlock) continue;
        if (turn != null && turn < oldestPreservedTurn) {
          targets.add((messageIndex: messageIndex, blockIndex: blockIndex));
        } else {
          retained.add((
            messageIndex: messageIndex,
            blockIndex: blockIndex,
            bytes: _decodedBytes(block.dataBase64),
            turn: turn ?? completedTurns,
          ));
        }
      }
    }

    var retainedImageBytes = retained.fold<int>(
      0,
      (sum, image) => sum + image.bytes,
    );
    for (final image in retained) {
      if (retainedImageBytes <= maxRetainedBytes) break;
      // Images in the uncompleted current loop are never eligible for the cap.
      if (completedTurnByMessage[image.messageIndex] == null) continue;
      targets.add((
        messageIndex: image.messageIndex,
        blockIndex: image.blockIndex,
      ));
      retainedImageBytes -= image.bytes;
    }
    return _ImagePrunePlan(
      targets: targets,
      retainedImageBytes: retainedImageBytes,
    );
  }

  static bool _isCompletedAssistant(Message message) =>
      message.role == MessageRole.assistant &&
      (message.toolCalls == null || message.toolCalls!.isEmpty);

  static PersistedToolImageMedia? _persistedAt(
    Message message,
    int blockIndex,
  ) {
    for (final media in PersistedToolImageMedia.readFromMetadata(
      message.metadata,
    )) {
      if (media.blockIndex == blockIndex) return media;
    }
    return null;
  }

  static int _decodedBytes(String base64) {
    final padding = base64.endsWith('==')
        ? 2
        : base64.endsWith('=')
        ? 1
        : 0;
    return (base64.length * 3 ~/ 4) - padding;
  }
}

final class _ImagePrunePlan {
  const _ImagePrunePlan({
    required this.targets,
    required this.retainedImageBytes,
  });

  final Set<({int messageIndex, int blockIndex})> targets;
  final int retainedImageBytes;
}
