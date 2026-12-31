import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:socket_io_client/socket_io_client.dart' as io;
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/persisted_tool_media.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/core/models/user_attachment.dart';
import 'package:sanad_agent/core/models/view_image_media_metadata.dart';
import 'package:sanad_agent/engine/history_image_pruner.dart';
import 'package:sanad_agent/engine/runtime/tool_media_retention.dart';
import 'package:sanad_agent/evolution/attachments/attachment_store.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/session_fork_commit_repository.dart';
import 'package:sanad_agent/evolution/db/session_message_repository.dart';
import 'package:sanad_agent/evolution/db/session_repository.dart';
import 'package:sanad_agent/evolution/media/tool_result_media_store.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/hosted_binary_relay.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_daemon/local_media_stream_handler.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:test/test.dart';

// Independent deterministic fixture for Issue 533. It deliberately shares no
// helper file with the Issue 481 media-retrieval fixture, so neither task can
// silently weaken the other's evidence.

/// 1x1 PNG.
final Uint8List _pngBytes = base64.decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8'
  'z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

/// 1x1 JPEG, distinct bytes so two blocks never share an identity by accident.
final Uint8List _jpegBytes = base64.decode(
  '/9j/4AAQSkZJRgABAQEAYABgAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8U'
  'HRofHh0aHBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/wAALCAABAAEBARE'
  'A/8QAFAABAAAAAAAAAAAAAAAAAAAACf/EABQQAQAAAAAAAAAAAAAAAAAAAAD/2gAIAQEA'
  'AD8AKp//2Q==',
);

const String _pngSummary = 'Image loaded (1×1, image/png, auto).';
const String _jpegSummary = 'Image loaded (1×1, image/jpeg, auto).';

ToolImageBlock _pngBlock() => ToolImageBlock(
  dataBase64: base64.encode(_pngBytes),
  mimeType: 'image/png',
  width: 1,
  height: 1,
  detail: ToolImageDetail.auto,
);

ToolImageBlock _jpegBlock() => ToolImageBlock(
  dataBase64: base64.encode(_jpegBytes),
  mimeType: 'image/jpeg',
  width: 1,
  height: 1,
  detail: ToolImageDetail.auto,
);

Message _assistantWithCall(String callId) => Message(
  role: MessageRole.assistant,
  toolCalls: [ToolCall(id: callId, name: 'view_image', arguments: const {})],
);

Message _completedAssistant([String content = 'done']) =>
    Message(role: MessageRole.assistant, content: content);

/// Live tool result: summary text followed by the inline image payload.
Message _liveToolImage(
  String callId, {
  required String summary,
  ToolImageBlock? image,
  ToolImageBlock? secondImage,
}) => Message(
  role: MessageRole.tool,
  toolCallId: callId,
  metadata: {'tool_call_id': callId, 'is_error': false},
  toolResult: ToolExecutionResult(
    blocks: [
      ToolTextBlock(text: summary),
      ?image,
      if (secondImage != null) ToolTextBlock(text: 'between'),
      ?secondImage,
    ],
  ),
);

/// Canonical history after the pruner replaced the inline payload, keeping the
/// durable reference and the surrounding text.
Message _prunedToolImage(
  String callId,
  PersistedToolImageMedia ref, {
  required String summary,
}) => Message(
  role: MessageRole.tool,
  toolCallId: callId,
  metadata: {
    'tool_call_id': callId,
    'is_error': false,
    PersistedToolImageMedia.metadataKey: [ref.toJson()],
  },
  toolResult: ToolExecutionResult.text('$summary\n$prunedHistoryImageMarker'),
);

/// Persists [block] exactly as the runtime does: verified bytes first, then the
/// binary-free reference carrying the live media identity.
PersistedToolImageMedia _persistBlock(
  ToolResultMediaStore store,
  String sessionId,
  String callId,
  int blockIndex,
  ToolImageBlock block,
) {
  final ref = store.persistVerifiedSync(
    sessionId: sessionId,
    mediaId: ViewImageMediaMetadata.mediaIdFor(
      sessionId: sessionId,
      toolCallId: callId,
      blockIndex: blockIndex,
    ),
    bytes: base64.decode(block.dataBase64),
    mimeType: block.mimeType,
    width: block.width,
    height: block.height,
    blockIndex: blockIndex,
  );
  if (ref == null) throw StateError('fixture failed to persist media');
  return ref;
}

String _liveMediaId(String sessionId, String callId, [int blockIndex = 1]) =>
    ViewImageMediaMetadata.mediaIdFor(
      sessionId: sessionId,
      toolCallId: callId,
      blockIndex: blockIndex,
    );

final class _FakeSocket implements io.Socket {
  _FakeSocket() {
    _listeners = <String, List<Function>>{};
    _emitted = <(String, dynamic)>[];
  }

  late final Map<String, List<Function>> _listeners;
  late final List<(String, dynamic)> _emitted;

  List<(String, dynamic)> get emitted => _emitted;

  @override
  Function() on(String event, Function fn) {
    _listeners.putIfAbsent(event, () => []).add(fn);
    return () {};
  }

  @override
  void emit(String event, [dynamic data]) => _emitted.add((event, data));

  Future<void> receive(String event, dynamic data) async {
    for (final listener in _listeners[event] ?? const <Function>[]) {
      final result = Function.apply(listener, [data]);
      if (result is Future) await result;
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// Test seam: reads stay real, but every child copy is refused before writing.
final class _RefusingCopyStore extends ToolResultMediaStore {
  _RefusingCopyStore({super.state, super.stateHome});

  @override
  bool copyForForkSync({
    required String sourceSessionId,
    required String targetSessionId,
    required PersistedToolImageMedia media,
  }) => false;
}

/// Test seam: writes the child copy, then reports failure so rollback must clean
/// the file it promoted.
final class _LateFailingCopyStore extends ToolResultMediaStore {
  _LateFailingCopyStore({super.state, super.stateHome});

  @override
  bool copyForForkSync({
    required String sourceSessionId,
    required String targetSessionId,
    required PersistedToolImageMedia media,
  }) {
    super.copyForForkSync(
      sourceSessionId: sourceSessionId,
      targetSessionId: targetSessionId,
      media: media,
    );
    return false;
  }
}

void main() {
  late Directory tempDir;
  late AgentStateDatabase state;
  late ToolResultMediaStore mediaStore;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('sanad-533-media-');
    setSanadHomeOverride(tempDir.path);
    state = AgentStateDatabase();
    mediaStore = ToolResultMediaStore(state: state, stateHome: tempDir.path);
  });

  tearDown(() async {
    state.dispose();
    setSanadHomeOverride(null);
    if (tempDir.existsSync()) await tempDir.delete(recursive: true);
  });

  group('durable media store', () {
    test('stores verified bytes idempotently and rejects deceptive input', () {
      final mediaId = _liveMediaId('session-store', 'call-1');
      final first = mediaStore.persistVerifiedSync(
        sessionId: 'session-store',
        mediaId: mediaId,
        bytes: _pngBytes,
        mimeType: 'image/png',
        width: 1,
        height: 1,
        blockIndex: 1,
      );
      expect(first, isNotNull);
      expect(first!.sha256, sha256.convert(_pngBytes).toString());
      expect(first.sizeBytes, _pngBytes.length);

      final again = mediaStore.persistVerifiedSync(
        sessionId: 'session-store',
        mediaId: mediaId,
        bytes: _pngBytes,
        mimeType: 'image/png',
        width: 1,
        height: 1,
        blockIndex: 1,
      );
      expect(again?.sha256, first.sha256);

      // A declared MIME that disagrees with the bytes is never stored.
      expect(
        mediaStore.persistVerifiedSync(
          sessionId: 'session-store',
          mediaId: _liveMediaId('session-store', 'call-1', 2),
          bytes: _pngBytes,
          mimeType: 'image/jpeg',
          width: 1,
          height: 1,
          blockIndex: 2,
        ),
        isNull,
      );
      // Non-image bytes never become conversation media.
      expect(
        mediaStore.persistVerifiedSync(
          sessionId: 'session-store',
          mediaId: _liveMediaId('session-store', 'call-1', 3),
          bytes: utf8.encode('not an image'),
          mimeType: 'image/png',
          width: 1,
          height: 1,
          blockIndex: 3,
        ),
        isNull,
      );
      // A path-bearing session identity is refused instead of escaping the store.
      expect(
        mediaStore.persistVerifiedSync(
          sessionId: '../escape',
          mediaId: mediaId,
          bytes: _pngBytes,
          mimeType: 'image/png',
          width: 1,
          height: 1,
          blockIndex: 1,
        ),
        isNull,
      );
    });

    test('releases only the owning session and sweeps orphan directories', () {
      for (final sessionId in ['session-a', 'session-b', 'session-orphan']) {
        _persistBlock(mediaStore, sessionId, 'call-1', 1, _pngBlock());
      }
      final sessions = SessionRepository(
        state,
        SessionMessageRepository(state),
      );
      for (final sessionId in ['session-a', 'session-b']) {
        sessions.saveSession(
          SessionState(
            sessionId: sessionId,
            model: 'model-1',
            createdAt: DateTime.utc(2026),
            updatedAt: DateTime.utc(2026),
          ),
        );
      }
      final mediaRoot = Directory(
        '${tempDir.path}/${ToolResultMediaStore.storageDirectoryName}',
      );
      Set<String> sessionDirectories() => mediaRoot
          .listSync()
          .whereType<Directory>()
          .map((entity) => entity.path.split('/').last)
          .where((name) => name != '.partial')
          .toSet();
      expect(sessionDirectories(), {
        'session-a',
        'session-b',
        'session-orphan',
      });

      // An interrupted partial write never survives a sweep.
      Directory('${mediaRoot.path}/.partial').createSync();
      expect(mediaStore.cleanupOrphanedSessionsSync(), 1);
      expect(sessionDirectories(), {'session-a', 'session-b'});

      mediaStore.deleteSessionSync('session-a');
      expect(Directory('${mediaRoot.path}/session-a').existsSync(), isFalse);
      expect(Directory('${mediaRoot.path}/session-b').existsSync(), isTrue);
      // Idempotent.
      mediaStore.deleteSessionSync('session-a');
      expect(Directory('${mediaRoot.path}/session-b').existsSync(), isTrue);
    });
  });

  group('retention through pruning, reopen, and restart', () {
    test('turn-count pruning keeps the live identity resolvable', () async {
      const sessionId = 'session-turns';
      const callId = 'call-turns';
      final liveId = _liveMediaId(sessionId, callId);
      final live = _liveToolImage(
        callId,
        summary: _pngSummary,
        image: _pngBlock(),
      );
      expect(
        ViewImageMediaMetadata.project(
          sessionId: sessionId,
          toolName: 'view_image',
          toolCallId: callId,
          result: live.toolResult,
        )!.mediaId,
        liveId,
      );

      final history = <Message>[
        _assistantWithCall(callId),
        live,
        _completedAssistant('first'),
        _completedAssistant('second'),
        _completedAssistant('third'),
        _completedAssistant('fourth'),
      ];

      // No reference exists yet: this is the upgrade path where the pruner owns
      // the durable write for canonical history that predates retention.
      final result = HistoryImagePruner.prune(
        history,
        persistImage: (messageIndex, blockIndex, imageBlock) => _persistBlock(
          mediaStore,
          sessionId,
          callId,
          blockIndex,
          imageBlock,
        ),
      );
      expect(result.changed, isTrue);
      final pruned = result.messages[1];
      expect(pruned.toolResult!.blocks.whereType<ToolImageBlock>(), isEmpty);
      expect(
        jsonEncode(pruned.toJson()),
        isNot(contains(base64.encode(_pngBytes))),
      );
      final refs = PersistedToolImageMedia.readFromMetadata(pruned.metadata);
      expect(refs, hasLength(1));
      expect(refs.single.mediaId, liveId);

      final projection = ViewImageMediaProjection.project(
        sessionId: sessionId,
        toolName: 'view_image',
        toolCallId: callId,
        result: pruned.toolResult,
        persisted: refs,
      );
      expect(projection, isNotNull);
      expect(projection!.mediaId, liveId);
      expect(projection.availability, CanonicalMediaAvailability.available);
      expect(projection.mimeType, 'image/png');

      final resolved = await ViewImageMediaProjection.resolve(
        sessionId: sessionId,
        mediaId: liveId,
        messages: result.messages,
        mediaStore: mediaStore,
      );
      expect(resolved?.bytes, _pngBytes);

      // Idempotent: a second prune neither re-writes nor drops the reference.
      final again = HistoryImagePruner.prune(
        result.messages,
        persistImage: (messageIndex, blockIndex, imageBlock) =>
            throw StateError('must not persist twice'),
      );
      expect(again.changed, isFalse);
      expect(
        PersistedToolImageMedia.readFromMetadata(again.messages[1].metadata),
        hasLength(1),
      );
    });

    test('byte-cap pruning keeps media and bounds the model payload', () {
      const sessionId = 'session-cap';
      const firstCall = 'call-cap-1';
      const secondCall = 'call-cap-2';
      final history = <Message>[
        _assistantWithCall(firstCall),
        _liveToolImage(firstCall, summary: _pngSummary, image: _pngBlock()),
        _completedAssistant('first'),
        _assistantWithCall(secondCall),
        _liveToolImage(secondCall, summary: _pngSummary, image: _pngBlock()),
        _completedAssistant('second'),
      ];
      final result = HistoryImagePruner.prune(
        history,
        recentCompletedTurns: 3,
        maxRetainedBytes: 1,
        persistImage: (messageIndex, blockIndex, imageBlock) => _persistBlock(
          mediaStore,
          sessionId,
          history[messageIndex].toolCallId!,
          blockIndex,
          imageBlock,
        ),
      );
      expect(result.changed, isTrue);
      // The cap is tighter than one image, so both completed images leave the
      // model payload and both keep their own reference.
      expect(result.retainedImageBytes, 0);
      final firstRefs = PersistedToolImageMedia.readFromMetadata(
        result.messages[1].metadata,
      );
      expect(firstRefs, hasLength(1));
      expect(firstRefs.single.mediaId, _liveMediaId(sessionId, firstCall));
      final secondRefs = PersistedToolImageMedia.readFromMetadata(
        result.messages[4].metadata,
      );
      expect(secondRefs.single.mediaId, _liveMediaId(sessionId, secondCall));
      expect(
        result.messages[4].toolResult!.blocks.whereType<ToolImageBlock>(),
        isEmpty,
      );
    });

    test(
      'stable identity across multiple block layouts and every image',
      () async {
        const sessionId = 'session-layout';
        const callId = 'call-layout';
        final pngId = _liveMediaId(sessionId, callId);
        final jpegId = _liveMediaId(sessionId, callId, 3);
        expect(pngId, isNot(jpegId));

        final pruned = HistoryImagePruner.prune(
          [
            _assistantWithCall(callId),
            _liveToolImage(
              callId,
              summary: _pngSummary,
              image: _pngBlock(),
              secondImage: _jpegBlock(),
            ),
            _completedAssistant('a'),
            _completedAssistant('b'),
            _completedAssistant('c'),
            _completedAssistant('d'),
          ],
          persistImage: (messageIndex, blockIndex, imageBlock) => _persistBlock(
            mediaStore,
            sessionId,
            callId,
            blockIndex,
            imageBlock,
          ),
        );
        final refs = PersistedToolImageMedia.readFromMetadata(
          pruned.messages[1].metadata,
        );
        expect(refs.map((ref) => ref.mediaId).toSet(), {pngId, jpegId});
        expect(refs.map((ref) => ref.blockIndex), [1, 3]);

        // The card keeps the first (lowest-index) identity, and the second ref
        // stays independently retrievable by its own recorded identity.
        final card = ViewImageMediaProjection.project(
          sessionId: sessionId,
          toolName: 'view_image',
          toolCallId: callId,
          result: pruned.messages[1].toolResult,
          persisted: refs,
        );
        expect(card!.mediaId, pngId);
        final second = await ViewImageMediaProjection.resolve(
          sessionId: sessionId,
          mediaId: jpegId,
          messages: pruned.messages,
          mediaStore: mediaStore,
        );
        expect(second?.bytes, _jpegBytes);
        expect(second?.mimeType, 'image/jpeg');
      },
    );

    test('reopen and restart resolve from persisted JSON only', () async {
      const sessionId = 'session-restart';
      const callId = 'call-restart';
      final ref = _persistBlock(mediaStore, sessionId, callId, 1, _pngBlock());
      final canonical = _prunedToolImage(callId, ref, summary: _pngSummary);
      final toolCallOwner = _assistantWithCall(callId);

      // Only persisted JSON survives a restart; the store is re-created over the
      // same Home and never re-reads a source file.
      final reloaded = Message.fromJson(
        jsonDecode(jsonEncode(canonical.toJson())) as Map<String, dynamic>,
      );
      final restartedStore = ToolResultMediaStore(
        state: state,
        stateHome: tempDir.path,
      );
      final resolved = await ViewImageMediaProjection.resolve(
        sessionId: sessionId,
        mediaId: ref.mediaId,
        messages: [toolCallOwner, reloaded],
        mediaStore: restartedStore,
      );
      expect(resolved, isNotNull);
      expect(resolved!.bytes, _pngBytes);
      expect(resolved.mediaId, ref.mediaId);
      expect(resolved.availability, CanonicalMediaAvailability.available);

      // The same identity never resolves for another session, and resolution
      // does not depend on the originating tool-call pairing being present.
      final foreign = await ViewImageMediaProjection.resolve(
        sessionId: 'session-restart-other',
        mediaId: ref.mediaId,
        messages: [reloaded],
        mediaStore: restartedStore,
      );
      expect(foreign?.bytes, isNull);
    });

    test('pruned media is written for media tools only', () {
      const sessionId = 'session-tools';
      const mediaCall = 'call-view';
      const otherCall = 'call-read';
      final history = <Message>[
        _assistantWithCall(mediaCall),
        _liveToolImage(mediaCall, summary: _pngSummary, image: _pngBlock()),
        Message(
          role: MessageRole.assistant,
          toolCalls: [
            ToolCall(id: otherCall, name: 'read_file', arguments: const {}),
          ],
        ),
        _liveToolImage(otherCall, summary: _pngSummary, image: _pngBlock()),
        _completedAssistant('a'),
        _completedAssistant('b'),
        _completedAssistant('c'),
        _completedAssistant('d'),
      ];
      final result = pruneHistoryWithDurableMedia(
        history,
        sessionId: sessionId,
        mediaStore: mediaStore,
      );
      expect(result.changed, isTrue);
      // The media tool keeps a durable identity...
      expect(
        PersistedToolImageMedia.readFromMetadata(
          result.messages[1].metadata,
        ).single.mediaId,
        _liveMediaId(sessionId, mediaCall),
      );
      // ...while a non-media tool never claims a conversation media identity
      // and keeps its only copy: the destructive prune skips it.
      expect(
        PersistedToolImageMedia.readFromMetadata(result.messages[3].metadata),
        isEmpty,
      );
      expect(
        result.messages[3].toolResult!.blocks.whereType<ToolImageBlock>(),
        hasLength(1),
      );
      // The provider copy still omits both out-of-window payloads.
      final projected = HistoryImagePruner.projectForModel(result.messages);
      expect(
        projected[1].toolResult!.blocks.whereType<ToolImageBlock>(),
        isEmpty,
      );
      expect(
        projected[3].toolResult!.blocks.whereType<ToolImageBlock>(),
        isEmpty,
      );
      expect(
        jsonEncode(projected.map((message) => message.toJson()).toList()),
        isNot(contains(base64.encode(_pngBytes))),
      );
    });

    test(
      'an unavailable store keeps the only copy and bounds the request',
      () async {
        const sessionId = 'session-failure';
        const callId = 'call-failure';
        final liveId = _liveMediaId(sessionId, callId);
        File('${tempDir.path}/not-a-directory').createSync();
        final unwritable = ToolResultMediaStore(
          state: state,
          stateHome: '${tempDir.path}/not-a-directory',
        );
        expect(
          unwritable.persistVerifiedSync(
            sessionId: sessionId,
            mediaId: liveId,
            bytes: _pngBytes,
            mimeType: 'image/png',
            width: 1,
            height: 1,
            blockIndex: 1,
          ),
          isNull,
        );

        final history = <Message>[
          _assistantWithCall(callId),
          _liveToolImage(callId, summary: _pngSummary, image: _pngBlock()),
          _completedAssistant('a'),
          _completedAssistant('b'),
          _completedAssistant('c'),
          _completedAssistant('d'),
        ];
        final canonicalJson = jsonEncode(
          history.map((message) => message.toJson()).toList(),
        );

        // A store that rejects the write must never cost the only surviving
        // copy of a displayed image.
        final failed = pruneHistoryWithDurableMedia(
          history,
          sessionId: sessionId,
          mediaStore: unwritable,
        );
        expect(failed.changed, isFalse);
        expect(identical(failed.messages[1], history[1]), isTrue);
        expect(failed.messages[1].toolResult!.blocks[1], isA<ToolImageBlock>());
        expect(
          PersistedToolImageMedia.readFromMetadata(failed.messages[1].metadata),
          isEmpty,
        );
        final live = ViewImageMediaProjection.project(
          sessionId: sessionId,
          toolName: 'view_image',
          toolCallId: callId,
          result: failed.messages[1].toolResult,
        );
        expect(live!.mediaId, liveId);
        expect(live.availability, CanonicalMediaAvailability.available);
        expect(
          (await ViewImageMediaProjection.resolve(
            sessionId: sessionId,
            mediaId: liveId,
            messages: failed.messages,
            mediaStore: mediaStore,
          ))?.bytes,
          _pngBytes,
        );

        // The model request stays bounded and byte-free without the canonical
        // row changing, even though the retained copy crosses the window.
        final projected = HistoryImagePruner.projectForModel(history);
        expect(projected[1].toolResult!.blocks[1].toJson(), {
          'type': 'text',
          'text': prunedHistoryImageMarker,
        });
        expect(
          jsonEncode(projected.map((message) => message.toJson()).toList()),
          isNot(contains(base64.encode(_pngBytes))),
        );
        expect(
          jsonEncode(history.map((message) => message.toJson()).toList()),
          canonicalJson,
        );

        // With no store wired at all the same invariant holds.
        expect(getIt.isRegistered<ToolResultMediaStore>(), isFalse);
        final unwired = pruneHistoryWithDurableMedia(
          history,
          sessionId: sessionId,
        );
        expect(unwired.changed, isFalse);
        expect(unwired.messages[1].toolResult!.blocks[1], isA<ToolImageBlock>());

        // A later successful prune durably retains the same identity.
        final retained = pruneHistoryWithDurableMedia(
          history,
          sessionId: sessionId,
          mediaStore: mediaStore,
        );
        expect(retained.changed, isTrue);
        final refs = PersistedToolImageMedia.readFromMetadata(
          retained.messages[1].metadata,
        );
        expect(refs.single.mediaId, liveId);
        expect(
          jsonEncode(retained.messages[1].toJson()),
          isNot(contains(base64.encode(_pngBytes))),
        );
        final resolved = await ViewImageMediaProjection.resolve(
          sessionId: sessionId,
          mediaId: liveId,
          messages: retained.messages,
          mediaStore: mediaStore,
        );
        expect(resolved?.bytes, _pngBytes);
        expect(resolved?.availability, CanonicalMediaAvailability.available);
      },
    );

    test('a stale durable file is re-verified before inline bytes leave', () async {
      const sessionId = 'session-stale';
      const callId = 'call-stale';
      final liveId = _liveMediaId(sessionId, callId);
      final ref = _persistBlock(mediaStore, sessionId, callId, 1, _pngBlock());
      // Corrupt the stored bytes so the recorded reference no longer verifies.
      File(
        '${tempDir.path}/tool-media/$sessionId/${ref.mediaId}',
      ).writeAsBytesSync(const [9, 9, 9]);
      expect(
        mediaStore.readVerifiedSync(sessionId: sessionId, media: ref),
        isNull,
      );

      final inline = _liveToolImage(
        callId,
        summary: _pngSummary,
        image: _pngBlock(),
      );
      final message = inline.copyWith(
        metadata: {
          ...?inline.metadata,
          PersistedToolImageMedia.metadataKey: [ref.toJson()],
        },
      );
      final history = <Message>[
        _assistantWithCall(callId),
        message,
        _completedAssistant('a'),
        _completedAssistant('b'),
        _completedAssistant('c'),
        _completedAssistant('d'),
      ];

      // An unwritable store cannot restore the stale reference, so the inline
      // copy stays exactly as it was.
      File('${tempDir.path}/not-a-directory').createSync();
      final unwritable = ToolResultMediaStore(
        state: state,
        stateHome: '${tempDir.path}/not-a-directory',
      );
      final retained = pruneHistoryWithDurableMedia(
        history,
        sessionId: sessionId,
        mediaStore: unwritable,
      );
      expect(retained.changed, isFalse);
      expect(retained.skippedBlocks, 1);
      expect(retained.messages[1].toolResult!.blocks[1], isA<ToolImageBlock>());
      expect(retained.messages[1].metadata, message.metadata);

      // A working store re-persists the surviving inline bytes under the same
      // published identity before the inline copy leaves.
      final recovered = pruneHistoryWithDurableMedia(
        history,
        sessionId: sessionId,
        mediaStore: mediaStore,
      );
      expect(recovered.changed, isTrue);
      expect(
        recovered.messages[1].toolResult!.blocks.whereType<ToolImageBlock>(),
        isEmpty,
      );
      final resolved = await ViewImageMediaProjection.resolve(
        sessionId: sessionId,
        mediaId: liveId,
        messages: recovered.messages,
        mediaStore: mediaStore,
      );
      expect(resolved?.bytes, _pngBytes);
    });
  });

  group('authorized retrieval routes', () {
    Future<(int, List<int>, Map<String, String>)> fetchLocal({
      required String mediaId,
      String sessionId = 'session-route',
      String deviceId = 'device-1',
    }) async {
      final ref = _persistBlock(
        mediaStore,
        'session-route',
        'call-route',
        1,
        _pngBlock(),
      );
      final canonical = _prunedToolImage(
        'call-route',
        ref,
        summary: _pngSummary,
      );
      final handler = LocalMediaStreamHandler(
        localDeviceId: () => 'device-1',
        attachmentStore: () => AttachmentStore(state, stateHome: tempDir.path),
        viewImageMediaHistoryLoader: (requested) =>
            requested == 'session-route' ? [canonical] : const [],
        toolResultMediaStore: mediaStore,
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen(handler.handle);
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final uri =
          Uri.parse(
            'http://127.0.0.1:${server.port}/media/view-image/$mediaId',
          ).replace(
            queryParameters: {'session_id': sessionId, 'device_id': deviceId},
          );
      final response = await (await client.getUrl(uri)).close();
      final bytes = await response.fold<List<int>>(
        <int>[],
        (all, chunk) => all..addAll(chunk),
      );
      return (
        response.statusCode,
        bytes,
        {
          'content-type': response.headers.contentType?.mimeType ?? '',
          'cache-control':
              response.headers.value(HttpHeaders.cacheControlHeader) ?? '',
          'nosniff': response.headers.value('X-Content-Type-Options') ?? '',
        },
      );
    }

    test(
      'authenticated local route returns pruned bytes and nothing else',
      () async {
        final mediaId = _liveMediaId('session-route', 'call-route');
        final (status, bytes, headers) = await fetchLocal(mediaId: mediaId);
        expect(status, HttpStatus.ok);
        expect(bytes, _pngBytes);
        expect(headers['content-type'], 'image/png');
        expect(headers['cache-control'], 'private, no-store');
        expect(headers['nosniff'], 'nosniff');

        final (foreignDevice, foreignBytes, _) = await fetchLocal(
          mediaId: mediaId,
          deviceId: 'device-2',
        );
        expect(foreignDevice, HttpStatus.forbidden);
        expect(foreignBytes, isEmpty);

        final (foreignSession, foreignSessionBytes, _) = await fetchLocal(
          mediaId: mediaId,
          sessionId: 'session-route-other',
        );
        expect(foreignSession, HttpStatus.notFound);
        expect(foreignSessionBytes, isEmpty);
      },
    );

    test('hosted relay streams the same durable media identity', () async {
      final ref = _persistBlock(
        mediaStore,
        'session-hosted',
        'call-hosted',
        1,
        _jpegBlock(),
      );
      final history = [
        _prunedToolImage('call-hosted', ref, summary: _jpegSummary),
      ];
      final socket = _FakeSocket();
      HostedBinaryRelay(
        store: AttachmentStore(state, stateHome: tempDir.path),
        historyLoader: (sessionId) =>
            sessionId == 'session-hosted' ? history : const [],
        toolResultMediaStore: mediaStore,
      ).bind(socket);
      await socket.receive('conversation_media_fetch', {
        'version': 'v1',
        'route_id': 'route-533',
        'session_id': 'session-hosted',
        'media_id': ref.mediaId,
      });
      expect(socket.emitted.map((entry) => entry.$1), [
        'conversation_media_start',
        'conversation_media_chunk',
        'conversation_media_complete',
      ]);
      expect(
        (socket.emitted[1].$2 as Map<String, dynamic>)['data'],
        _jpegBytes,
      );

      // Without the durable store the same request is explicitly unavailable,
      // never a silent wrong-image answer.
      final barrenSocket = _FakeSocket();
      HostedBinaryRelay(
        store: AttachmentStore(state, stateHome: tempDir.path),
        historyLoader: (sessionId) =>
            sessionId == 'session-hosted' ? history : const [],
      ).bind(barrenSocket);
      await barrenSocket.receive('conversation_media_fetch', {
        'version': 'v1',
        'route_id': 'route-533-b',
        'session_id': 'session-hosted',
        'media_id': ref.mediaId,
      });
      expect(barrenSocket.emitted.single.$1, 'conversation_media_error');
      expect(
        (barrenSocket.emitted.single.$2 as Map<String, dynamic>)['error_code'],
        'unavailable',
      );
    });
  });

  group('fork and deletion ownership', () {
    late AttachmentStore attachments;
    late SessionRepository sessions;
    late SessionMessageRepository messages;

    setUp(() {
      attachments = AttachmentStore(state, stateHome: tempDir.path);
      messages = SessionMessageRepository(state);
      sessions = SessionRepository(state, messages);
    });

    Future<SessionForkCommit> forkConversation({
      required bool withStores,
      ToolResultMediaStore? forkMediaStore,
    }) async {
      const parentId = 'session-parent';
      sessions.saveSession(
        SessionState(
          sessionId: parentId,
          model: 'model-1',
          title: 'Parent',
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
        ),
      );
      final upload = await attachments.create(fileName: 'photo.png');
      await attachments.write(upload, _pngBytes);
      final staged = await attachments.commit(
        upload,
        sessionId: parentId,
        admissionId: 'req-parent-1',
      );
      final ref = _persistBlock(
        mediaStore,
        parentId,
        'call-parent',
        1,
        _pngBlock(),
      );
      final persisted = attachments.claimAdmissionAndPersist(
        sessionId: parentId,
        admissionId: 'req-parent-1',
        attachmentIds: [staged.id],
        persist: (transaction, admitted) =>
            messages.replaceMessagesInTransaction(parentId, [
              Message(
                role: MessageRole.user,
                content: 'look',
                attachments: admitted,
                metadata: {'request_id': 'req-parent-1'},
              ),
              _assistantWithCall('call-parent'),
              _prunedToolImage('call-parent', ref, summary: _pngSummary),
              Message(
                role: MessageRole.assistant,
                content: 'final answer',
                metadata: {'terminal_work_item_id': 'work-533'},
              ),
            ], transaction),
      );
      final answer = MessageHistoryIdentity.read(persisted.last);
      return SessionForkCommitRepository(
        state: state,
        sessions: sessions,
        messages: messages,
        attachmentStore: withStores ? () => attachments : null,
        toolResultMediaStore: withStores
            ? () => forkMediaStore ?? mediaStore
            : null,
      ).commitFork(
        sourceSessionId: parentId,
        requestId: 'fork-request-1',
        targetMessageId: answer.messageId,
        targetTurnId: answer.turnId,
      );
    }

    List<String> mediaSessionDirs() => Directory('${tempDir.path}/tool-media')
        .listSync()
        .whereType<Directory>()
        .map((directory) => directory.uri.pathSegments.lastWhere(
          (segment) => segment.isNotEmpty,
        ))
        .where((name) => !name.startsWith('.'))
        .toList()
      ..sort();

    List<String> attachmentDirs() => Directory('${tempDir.path}/attachments')
        .listSync()
        .whereType<Directory>()
        .map(
          (directory) =>
              directory.uri.pathSegments.lastWhere((segment) => segment.isNotEmpty),
        )
        .where((name) => !name.startsWith('.'))
        .toList()
      ..sort();

    List<String> sessionIds() => state.db
        .select('SELECT session_id FROM sessions ORDER BY session_id')
        .map((row) => row['session_id'] as String)
        .toList();

    List<PersistedToolImageMedia> mediaRefsIn(List<Message> history) => history
        .expand(
          (message) =>
              PersistedToolImageMedia.readFromMetadata(message.metadata),
        )
        .toList();

    test(
      'an unwired store refuses to publish a child it cannot back',
      () async {
        final fork = await forkConversation(withStores: false);

        expect(fork.outcome, SessionForkOutcome.mediaUnavailable);
        expect(fork.child, isNull);
        expect(sessionIds(), ['session-parent']);
        expect(mediaSessionDirs(), ['session-parent']);
        expect(attachmentDirs(), hasLength(1));

        // The parent keeps its exact bytes and its child-facing identities.
        final parentMessages = messages.getMessages('session-parent');
        expect(parentMessages, hasLength(4));
        expect(mediaRefsIn(parentMessages), hasLength(1));
        expect(
          (await resolveChildMedia(
            'session-parent',
            parentMessages,
            mediaStore,
          ))?.bytes,
          _pngBytes,
        );
        expect(
          await attachments.readVerifiedAttachment(
            parentMessages.expand((message) => message.attachments).single,
          ),
          _pngBytes,
        );
      },
    );

    test(
      'a refused child copy publishes no child and leaves the parent exact',
      () async {
        final fork = await forkConversation(
          withStores: true,
          forkMediaStore: _RefusingCopyStore(
            state: state,
            stateHome: tempDir.path,
          ),
        );

        expect(fork.outcome, SessionForkOutcome.mediaUnavailable);
        expect(fork.child, isNull);
        expect(sessionIds(), ['session-parent']);
        expect(mediaSessionDirs(), ['session-parent']);
        expect(attachmentDirs(), hasLength(1));
        final parentMessages = messages.getMessages('session-parent');
        expect(mediaRefsIn(parentMessages), hasLength(1));
        expect(
          (await resolveChildMedia(
            'session-parent',
            parentMessages,
            mediaStore,
          ))?.bytes,
          _pngBytes,
        );
      },
    );

    test(
      'a copy that fails after writing leaves no child-owned file behind',
      () async {
        final fork = await forkConversation(
          withStores: true,
          forkMediaStore: _LateFailingCopyStore(
            state: state,
            stateHome: tempDir.path,
          ),
        );

        expect(fork.outcome, SessionForkOutcome.mediaUnavailable);
        expect(fork.child, isNull);
        expect(sessionIds(), ['session-parent']);
        // The promoted child directory was released during rollback.
        expect(mediaSessionDirs(), ['session-parent']);
        expect(attachmentDirs(), hasLength(1));
        expect(
          (await resolveChildMedia(
            'session-parent',
            messages.getMessages('session-parent'),
            mediaStore,
          ))?.bytes,
          _pngBytes,
        );
      },
    );

    test(
      'an available attachment that cannot be adopted fails the fork',
      () async {
        const parentId = 'session-parent-attachment';
        sessions.saveSession(
          SessionState(
            sessionId: parentId,
            model: 'model-1',
            title: 'Parent',
            createdAt: DateTime.utc(2026),
            updatedAt: DateTime.utc(2026),
          ),
        );
        final upload = await attachments.create(fileName: 'photo.png');
        await attachments.write(upload, _pngBytes);
        final staged = await attachments.commit(
          upload,
          sessionId: parentId,
          admissionId: 'req-attachment-1',
        );
        final persisted = attachments.claimAdmissionAndPersist(
          sessionId: parentId,
          admissionId: 'req-attachment-1',
          attachmentIds: [staged.id],
          persist: (transaction, admitted) =>
              messages.replaceMessagesInTransaction(parentId, [
                Message(
                  role: MessageRole.user,
                  content: 'look',
                  attachments: admitted,
                  metadata: {'request_id': 'req-attachment-1'},
                ),
                Message(
                  role: MessageRole.assistant,
                  content: 'final answer',
                  metadata: {'terminal_work_item_id': 'work-533'},
                ),
              ], transaction),
        );
        // The ownership row still claims available while its bytes are gone.
        final attachment = persisted.first.attachments.single;
        await File(
          await attachments.resolvePath(
            sessionId: parentId,
            attachmentId: attachment.id,
          ),
        ).delete();
        final answer = MessageHistoryIdentity.read(persisted.last);
        final attachmentDirsBefore = attachmentDirs();

        final fork =
            SessionForkCommitRepository(
              state: state,
              sessions: sessions,
              messages: messages,
              attachmentStore: () => attachments,
              toolResultMediaStore: () => mediaStore,
            ).commitFork(
              sourceSessionId: parentId,
              requestId: 'fork-attachment-1',
              targetMessageId: answer.messageId,
              targetTurnId: answer.turnId,
            );

        expect(fork.outcome, SessionForkOutcome.mediaUnavailable);
        expect(fork.child, isNull);
        expect(sessionIds(), [parentId]);
        expect(attachmentDirs(), attachmentDirsBefore);
        expect(messages.getMessages(parentId), hasLength(2));
        expect(
          messages.getMessages(parentId).first.attachments.single.status,
          UserAttachmentStatus.available,
        );
      },
    );

    test(
      'fork adoption keeps child media after the parent is deleted',
      () async {
        final fork = await forkConversation(withStores: true);
        expect(fork.outcome, SessionForkOutcome.accepted);
        const parentId = 'session-parent';
        final childId = fork.child!.sessionId;
        final childMessages = messages.getMessages(childId);
        final childAttachment = childMessages
            .expand((message) => message.attachments)
            .single;
        expect(childAttachment.status, UserAttachmentStatus.available);
        expect(
          await attachments.readVerifiedAttachment(childAttachment),
          _pngBytes,
        );
        final refs = mediaRefsIn(childMessages);
        expect(refs, hasLength(1));
        expect(
          (await resolveChildMedia(childId, childMessages, mediaStore))?.bytes,
          _pngBytes,
        );

        attachments.deleteSessionSync(parentId);
        mediaStore.deleteSessionSync(parentId);
        sessions.deleteSession(parentId);

        final reloaded = messages.getMessages(childId);
        expect(
          await attachments.readVerifiedAttachment(
            reloaded.expand((message) => message.attachments).single,
          ),
          _pngBytes,
        );
        expect(
          (await resolveChildMedia(childId, reloaded, mediaStore))?.bytes,
          _pngBytes,
        );

        // The child still releases only its own bytes.
        attachments.deleteSessionSync(childId);
        expect(
          await attachments.readVerifiedAttachment(childAttachment),
          isNull,
        );
      },
    );

    test('a fork links its own copy of a generated picture', () async {
      const parentId = 'session-parent-link';
      final mediaId = _liveMediaId(parentId, 'call-link');
      mediaStore.persistVerifiedSync(
        sessionId: parentId,
        mediaId: mediaId,
        bytes: _pngBytes,
        mimeType: 'image/png',
        width: 1,
        height: 1,
        blockIndex: 1,
        generated: true,
      );
      final parentPath = mediaStore.filePath(parentId, mediaId);
      final parentLink = Uri.file(parentPath).toString();
      sessions.saveSession(
        SessionState(
          sessionId: parentId,
          model: 'model-1',
          title: 'Parent',
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
        ),
      );
      messages.replaceMessages(parentId, [
        _assistantWithCall('call-link'),
        _liveToolImage(
          'call-link',
          summary: 'Saved file: $parentLink',
          image: _pngBlock(),
        ),
        Message(
          role: MessageRole.assistant,
          content: 'final answer',
          metadata: {'terminal_work_item_id': 'work-533'},
        ),
      ]);
      final answer = MessageHistoryIdentity.read(
        messages.getMessages(parentId).last,
      );
      final fork =
          SessionForkCommitRepository(
            state: state,
            sessions: sessions,
            messages: messages,
            toolResultMediaStore: () => mediaStore,
          ).commitFork(
            sourceSessionId: parentId,
            requestId: 'fork-link-1',
            targetMessageId: answer.messageId,
            targetTurnId: answer.turnId,
          );
      final childId = fork.child!.sessionId;
      final childPath = mediaStore.generatedPicturePaths(childId).single;
      final text = messages.getMessages(childId)[1].toolResult!.displayText;
      expect(text, contains(Uri.file(childPath).toString()));
      expect(text, isNot(contains(parentLink)));
      mediaStore.deleteSessionSync(parentId);
      expect(File(childPath).readAsBytesSync(), _pngBytes);
    });

    test(
      'a fork of an unpruned image keeps its only copy in the child',
      () async {
        const parentId = 'session-parent-inline';
        const callId = 'call-inline';
        sessions.saveSession(
          SessionState(
            sessionId: parentId,
            model: 'model-1',
            title: 'Parent',
            createdAt: DateTime.utc(2026),
            updatedAt: DateTime.utc(2026),
          ),
        );
        messages.replaceMessages(parentId, [
          _assistantWithCall(callId),
          _liveToolImage(callId, summary: _pngSummary, image: _pngBlock()),
          Message(
            role: MessageRole.assistant,
            content: 'final answer',
            metadata: {'terminal_work_item_id': 'work-533'},
          ),
        ]);
        final answer = MessageHistoryIdentity.read(
          messages.getMessages(parentId).last,
        );
        final fork =
            SessionForkCommitRepository(
              state: state,
              sessions: sessions,
              messages: messages,
              attachmentStore: () => attachments,
              toolResultMediaStore: () => mediaStore,
            ).commitFork(
              sourceSessionId: parentId,
              requestId: 'fork-inline-1',
              targetMessageId: answer.messageId,
              targetTurnId: answer.turnId,
            );
        expect(fork.outcome, SessionForkOutcome.accepted);
        final childId = fork.child!.sessionId;
        final childMessages = messages.getMessages(childId);
        // The parent never pruned, so the child owns the inline payload itself.
        expect(childMessages[1].toolResult!.blocks[1], isA<ToolImageBlock>());
        expect(
          PersistedToolImageMedia.readFromMetadata(childMessages[1].metadata),
          isEmpty,
        );

        // Fork re-identifies the copied tool call, so the child publishes its
        // own live identity for the payload it now owns.
        final childCallId = childMessages[1].toolCallId!;
        expect(childCallId, isNot(callId));

        mediaStore.deleteSessionSync(parentId);
        attachments.deleteSessionSync(parentId);
        expect(
          (await ViewImageMediaProjection.resolve(
            sessionId: childId,
            mediaId: _liveMediaId(childId, childCallId),
            messages: childMessages,
            mediaStore: mediaStore,
          ))?.bytes,
          _pngBytes,
        );
      },
    );
  });
}

Future<CanonicalViewImageMedia?> resolveChildMedia(
  String childId,
  List<Message> messages,
  ToolResultMediaStore mediaStore,
) {
  final refs = messages
      .expand(
        (message) => PersistedToolImageMedia.readFromMetadata(message.metadata),
      )
      .toList();
  if (refs.isEmpty) return Future.value(null);
  return ViewImageMediaProjection.resolve(
    sessionId: childId,
    mediaId: refs.single.mediaId,
    messages: messages,
    mediaStore: mediaStore,
  );
}
