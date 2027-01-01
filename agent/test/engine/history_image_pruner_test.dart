import 'dart:convert';

import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/persisted_tool_media.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/engine/adapters/tool_result_wire_codec.dart';
import 'package:sanad_agent/engine/context/compaction_token_estimator.dart';
import 'package:sanad_agent/engine/history_image_pruner.dart';
import 'package:test/test.dart';

void main() {
  Message imageResult(
    String id, {
    List<int> bytes = const [1, 2, 3],
    bool isError = false,
    bool clientOnly = false,
  }) => Message(
    role: MessageRole.tool,
    toolCallId: id,
    metadata: {'tool_call_id': id, 'is_error': isError},
    toolResult: ToolExecutionResult(
      blocks: [
        ToolTextBlock(text: 'before-$id'),
        ToolImageBlock(
          dataBase64: base64.encode(bytes),
          mimeType: 'image/png',
          width: 1,
          height: 1,
          detail: ToolImageDetail.high,
          clientOnly: clientOnly,
        ),
        ToolTextBlock(text: 'after-$id'),
      ],
      isError: isError,
      errorCode: isError ? ToolResultErrorCode.processingFailed : null,
    ),
  );

  Message completedAssistant() =>
      Message(role: MessageRole.assistant, content: 'done');

  /// Reference a verified durable store would have recorded for [blockIndex].
  PersistedToolImageMedia durableRef(int blockIndex) => PersistedToolImageMedia(
    mediaId: '${'a' * 62}${blockIndex.toString().padLeft(2, '0')}',
    mimeType: 'image/png',
    width: 1,
    height: 1,
    blockIndex: blockIndex,
    sha256: 'b' * 64,
    sizeBytes: 3,
  );

  PersistPrunedImage persistAll() =>
      (messageIndex, blockIndex, block) => durableRef(blockIndex);

  test('defaults lock three completed turns and a 24 MiB cap', () {
    expect(retainedCompletedImageTurns, 3);
    expect(maxRetainedHistoryImageBytes, 24 * 1024 * 1024);
  });

  test('model projection omits older images and preserves exact shape', () {
    final old = imageResult('old', isError: true);
    final recent1 = imageResult('recent-1');
    final recent2 = imageResult('recent-2');
    final recent3 = imageResult('recent-3');
    final history = [
      old,
      completedAssistant(),
      recent1,
      completedAssistant(),
      recent2,
      completedAssistant(),
      recent3,
      completedAssistant(),
    ];

    final projected = HistoryImagePruner.projectForModel(history);
    final pruned = projected.first;

    expect(projected, isNot(same(history)));
    expect(pruned.toolCallId, old.toolCallId);
    expect(pruned.metadata, old.metadata);
    expect(pruned.toolResult!.isError, isTrue);
    expect(pruned.toolResult!.errorCode, ToolResultErrorCode.processingFailed);
    expect(pruned.toolResult!.blocks.map((block) => block.toJson()).toList(), [
      {'type': 'text', 'text': 'before-old'},
      {'type': 'text', 'text': prunedHistoryImageMarker},
      {'type': 'text', 'text': 'after-old'},
    ]);
    for (final index in [2, 4, 6]) {
      expect(projected[index].toolResult!.blocks[1], isA<ToolImageBlock>());
    }
    // The canonical row keeps its payload: only the request copy is bounded.
    expect(history.first.toolResult!.blocks[1], isA<ToolImageBlock>());
    expect(
      jsonEncode(history.first.toJson()),
      contains(base64.encode(const [1, 2, 3])),
    );
  });

  test(
    'model projection strips shown pictures in any window, keeps viewed',
    () {
      final history = [
        Message(
          role: MessageRole.assistant,
          toolCalls: [
            ToolCall(id: 'show-1', name: 'show_image', arguments: const {}),
            ToolCall(id: 'view-1', name: 'view_image', arguments: const {}),
          ],
        ),
        imageResult('view-1'),
        Message.fromJson(imageResult('show-1', clientOnly: true).toJson()),
        completedAssistant(),
      ];
      final projected = HistoryImagePruner.projectForModel(
        history,
        maxRetainedBytes: 3,
      );
      expect(
        projected[2].toolResult!.blocks.whereType<ToolImageBlock>(),
        isEmpty,
      );
      expect(
        projected[2].toolResult!.displayText,
        'before-show-1\nafter-show-1',
      );
      expect(
        projected[1].toolResult!.blocks.whereType<ToolImageBlock>(),
        hasLength(1),
      );
      // Canonical history keeps the shown pixels for the user.
      expect(
        history[2].toolResult!.blocks.whereType<ToolImageBlock>(),
        hasLength(1),
      );
    },
  );

  test('an isolated shown result has no provider image or media cost', () {
    final shown = Message.fromJson(
      imageResult('show-1', clientOnly: true).toJson(),
    );
    expect(ToolResultWireCodec.hasImages([shown]), isFalse);
    expect(ToolResultWireCodec.responsesOutput(shown), shown.content);
    expect(ToolResultWireCodec.anthropicContent(shown), shown.content);
    expect(CompactionTokenEstimator.estimateMediaTokens([shown]), 0);
  });

  test('canonical prune records the durable reference it replaced', () {
    final old = imageResult('old', isError: true);
    final history = [
      old,
      completedAssistant(),
      imageResult('recent-1'),
      completedAssistant(),
      imageResult('recent-2'),
      completedAssistant(),
      imageResult('recent-3'),
      completedAssistant(),
    ];

    final result = HistoryImagePruner.prune(
      history,
      persistImage: persistAll(),
    );
    final pruned = result.messages.first;
    final refs = PersistedToolImageMedia.readFromMetadata(pruned.metadata);

    expect(result.changed, isTrue);
    expect(pruned.toolCallId, old.toolCallId);
    expect(pruned.toolResult!.errorCode, ToolResultErrorCode.processingFailed);
    expect(refs, hasLength(1));
    expect(refs.single.blockIndex, 1);
    expect(pruned.toolResult!.blocks[1].toJson(), {
      'type': 'text',
      'text': prunedHistoryImageMarker,
    });
    expect(
      jsonEncode(pruned.toJson()),
      isNot(contains(base64.encode(const [1, 2, 3]))),
    );
  });

  test('canonical prune keeps inline bytes when no durable copy exists', () {
    final history = [
      imageResult('old'),
      completedAssistant(),
      completedAssistant(),
      completedAssistant(),
      completedAssistant(),
    ];

    for (final persist in <PersistPrunedImage?>[
      null,
      (messageIndex, blockIndex, block) => null,
      (messageIndex, blockIndex, block) =>
          throw StateError('store unavailable'),
    ]) {
      final result = HistoryImagePruner.prune(history, persistImage: persist);

      expect(result.changed, isFalse);
      expect(
        result.messages.first.toolResult!.blocks[1],
        isA<ToolImageBlock>(),
      );
      expect(
        jsonEncode(result.messages.first.toJson()),
        contains(base64.encode(const [1, 2, 3])),
      );
      expect(
        PersistedToolImageMedia.readFromMetadata(
          result.messages.first.metadata,
        ),
        isEmpty,
      );
      // The surviving copy still counts against the window, which is the
      // accepted cost of never destroying a displayed image.
      expect(result.retainedImageBytes, 3);
    }
  });

  test('assistant tool calls do not count as completed turns', () {
    final image = imageResult('loop');
    final history = [
      image,
      Message(
        role: MessageRole.assistant,
        toolCalls: [ToolCall(id: 'next', name: 'read', arguments: const {})],
      ),
      Message(
        role: MessageRole.tool,
        toolCallId: 'next',
        toolResult: ToolExecutionResult.text('next result'),
      ),
      completedAssistant(),
      completedAssistant(),
      completedAssistant(),
    ];

    final projected = HistoryImagePruner.projectForModel(history);
    final result = HistoryImagePruner.prune(
      history,
      persistImage: persistAll(),
    );

    expect(identical(projected, history), isTrue);
    expect(result.changed, isFalse);
    expect(result.messages.first.toolResult!.blocks[1], isA<ToolImageBlock>());
  });

  test(
    'byte cap prunes completed images oldest-first but protects current loop',
    () {
      final oldest = imageResult('oldest');
      final newer = imageResult('newer');
      final current = imageResult('current');
      final history = [
        oldest,
        completedAssistant(),
        newer,
        completedAssistant(),
        current,
      ];
      final projected = HistoryImagePruner.projectForModel(
        history,
        recentCompletedTurns: 3,
        maxRetainedBytes: 4,
      );
      final result = HistoryImagePruner.prune(
        history,
        recentCompletedTurns: 3,
        maxRetainedBytes: 4,
        persistImage: persistAll(),
      );

      expect(projected[0].toolResult!.blocks[1].toJson(), {
        'type': 'text',
        'text': prunedHistoryImageMarker,
      });
      expect(projected[2].toolResult!.blocks[1].toJson(), {
        'type': 'text',
        'text': prunedHistoryImageMarker,
      });
      expect(projected[4].toolResult!.blocks[1], isA<ToolImageBlock>());
      expect(result.changed, isTrue);
      expect(result.messages[0].toolResult!.blocks[1].toJson(), {
        'type': 'text',
        'text': prunedHistoryImageMarker,
      });
      expect(result.messages[2].toolResult!.blocks[1].toJson(), {
        'type': 'text',
        'text': prunedHistoryImageMarker,
      });
      expect(result.messages[4].toolResult!.blocks[1], isA<ToolImageBlock>());
      expect(result.retainedImageBytes, 3);
    },
  );

  test(
    'a stale recorded reference never costs the surviving inline payload',
    () {
      final ref = durableRef(1);
      final stale = Message(
        role: MessageRole.tool,
        toolCallId: 'stale',
        metadata: {
          'tool_call_id': 'stale',
          PersistedToolImageMedia.metadataKey: [ref.toJson()],
        },
        toolResult: imageResult('stale').toolResult,
      );
      final history = [
        stale,
        completedAssistant(),
        completedAssistant(),
        completedAssistant(),
        completedAssistant(),
      ];

      final skipped = HistoryImagePruner.prune(
        history,
        verifyPersisted: (messageIndex, media) => false,
        persistImage: (messageIndex, blockIndex, block) => null,
      );
      expect(skipped.changed, isFalse);
      expect(skipped.skippedBlocks, 1);
      expect(
        skipped.messages.first.toolResult!.blocks[1],
        isA<ToolImageBlock>(),
      );
      expect(skipped.messages.first.metadata, stale.metadata);

      final recovered = HistoryImagePruner.prune(
        history,
        verifyPersisted: (messageIndex, media) => false,
        persistImage: (messageIndex, blockIndex, block) =>
            durableRef(blockIndex),
      );
      expect(recovered.changed, isTrue);
      expect(recovered.skippedBlocks, 0);
      expect(recovered.messages.first.toolResult!.blocks[1].toJson(), {
        'type': 'text',
        'text': prunedHistoryImageMarker,
      });
      expect(
        PersistedToolImageMedia.readFromMetadata(
          recovered.messages.first.metadata,
        ).single.mediaId,
        ref.mediaId,
      );
    },
  );

  test('unreadable metadata keeps bytes and never drops sibling entries', () {
    final metadata = <String, dynamic>{
      'tool_call_id': 'corrupt',
      'keep_me': 'sibling-value',
      PersistedToolImageMedia.metadataKey: [
        durableRef(1).toJson(),
        {'media_id': 'not-a-digest'},
      ],
    };
    final message = Message(
      role: MessageRole.tool,
      toolCallId: 'corrupt',
      metadata: metadata,
      toolResult: imageResult('corrupt').toolResult,
    );
    final history = [
      message,
      completedAssistant(),
      completedAssistant(),
      completedAssistant(),
      completedAssistant(),
    ];

    final result = HistoryImagePruner.prune(
      history,
      verifyPersisted: (messageIndex, media) => true,
      persistImage: (messageIndex, blockIndex, block) =>
          throw StateError('must not rewrite unreadable metadata'),
    );

    expect(result.changed, isFalse);
    expect(result.skippedBlocks, 1);
    expect(result.messages.first.toolResult!.blocks[1], isA<ToolImageBlock>());
    expect(result.messages.first.metadata, metadata);
    expect(result.messages.first.metadata!['keep_me'], 'sibling-value');
  });

  test('transform is idempotent and leaves corrupt marker text unchanged', () {
    final first = HistoryImagePruner.prune(
      [imageResult('old'), completedAssistant()],
      recentCompletedTurns: 0,
      persistImage: persistAll(),
    );
    final withCorruptMarker = [
      ...first.messages,
      Message(
        role: MessageRole.tool,
        toolCallId: 'corrupt',
        toolResult: ToolExecutionResult.text(
          '[Tool result unavailable: stored rich result is corrupt.]',
          isError: true,
          errorCode: ToolResultErrorCode.executionFailed,
        ),
      ),
    ];

    final second = HistoryImagePruner.prune(
      withCorruptMarker,
      recentCompletedTurns: 0,
      persistImage: (messageIndex, blockIndex, block) =>
          throw StateError('must not persist twice'),
    );

    expect(second.changed, isFalse);
    expect(
      second.messages.map((message) => message.toJson()).toList(),
      withCorruptMarker.map((message) => message.toJson()).toList(),
    );
  });
}
