import 'dart:convert';

import 'package:sanad_agent/core/di.dart';

import '../../core/models/message.dart';
import '../../core/models/persisted_tool_media.dart';
import '../../core/models/tool_execution_result.dart';
import '../../core/models/view_image_media_metadata.dart';
import '../../evolution/media/tool_result_media_store.dart';
import '../history_image_pruner.dart';

/// Prunes canonical tool-image history while keeping the conversation copy.
///
/// The inline payload leaves canonical history only after a media tool's image
/// is verified into the Agent-owned media store and the message records the
/// binary-free reference carrying the identity it published while live. When no
/// durable copy can be secured the inline payload is kept, and the provider
/// request is bounded by [HistoryImagePruner.projectForModel] instead. This
/// collaborator is the single owner of the durable step; `AgentRunner` only
/// delegates its existing post-persist prune call.
HistoryImagePruneResult pruneHistoryWithDurableMedia(
  List<Message> history, {
  required String sessionId,
  ToolResultMediaStore? mediaStore,
}) {
  final store = mediaStore ?? _registeredMediaStore();
  if (store == null) return HistoryImagePruner.prune(history);
  String? toolNameFor(String toolCallId) {
    for (final message in history) {
      for (final call in message.toolCalls ?? const []) {
        if (call.id == toolCallId) return call.name;
      }
    }
    return null;
  }

  return HistoryImagePruner.prune(
    history,
    verifyPersisted: (messageIndex, media) =>
        store.readVerifiedSync(sessionId: sessionId, media: media) != null,
    persistImage: (messageIndex, blockIndex, block) {
      if (messageIndex < 0 || messageIndex >= history.length) return null;
      final message = history[messageIndex];
      final toolCallId =
          message.toolCallId ?? message.metadata?['tool_call_id']?.toString();
      if (toolCallId == null ||
          !ViewImageMediaMetadata.isMediaTool(toolNameFor(toolCallId))) {
        return null;
      }
      return _persistBlock(
        store: store,
        sessionId: sessionId,
        toolCallId: toolCallId,
        blockIndex: blockIndex,
        block: block,
      );
    },
  );
}

/// Persists one image block under the exact identity the conversation already
/// published, or returns null when the bytes are not a verified supported image
/// or the store rejects the write. A null result leaves the inline payload in
/// canonical history, because the displayed image has no other surviving copy.
PersistedToolImageMedia? _persistBlock({
  required ToolResultMediaStore store,
  required String sessionId,
  required String toolCallId,
  required int blockIndex,
  required ToolImageBlock block,
}) {
  try {
    return store.persistVerifiedSync(
      sessionId: sessionId,
      mediaId: ViewImageMediaMetadata.mediaIdFor(
        sessionId: sessionId,
        toolCallId: toolCallId,
        blockIndex: blockIndex,
      ),
      bytes: base64.decode(block.dataBase64),
      mimeType: block.mimeType,
      width: block.width,
      height: block.height,
      blockIndex: blockIndex,
    );
  } on Object {
    return null;
  }
}

ToolResultMediaStore? _registeredMediaStore() =>
    getIt.isRegistered<ToolResultMediaStore>()
    ? getIt<ToolResultMediaStore>()
    : null;
