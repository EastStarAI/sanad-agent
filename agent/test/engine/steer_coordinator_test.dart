import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/user_attachment.dart';
import 'package:sanad_agent/engine/runtime/steer_coordinator.dart';
import 'package:sanad_agent/evolution/attachments/attachment_store.dart';
import 'package:sanad_agent/evolution/attachments/steer_attachment_claim.dart';
import 'package:test/test.dart';

void main() {
  test(
    'late steer save failure rolls back history and keeps buffered text',
    () {
      final coordinator = SteerCoordinator(sessionId: 'session-1');
      coordinator.steerEvent(
        'keep this',
        requestId: 'request-1',
        receivedAt: DateTime.utc(2026, 7, 15),
      );
      final callbacks = _FailingCallbacks([]);

      expect(
        () => coordinator.appendPendingSteersAsUserMessages(callbacks),
        throwsStateError,
      );
      expect(callbacks.history, isEmpty);
      expect(callbacks.released, ['request-1']);
      expect(coordinator.snapshot().single.text, 'keep this');
    },
  );

  test('tool steer save failure restores original tool message', () {
    final coordinator = SteerCoordinator(sessionId: 'session-2');
    coordinator.steerEvent(
      'change direction',
      requestId: 'request-2',
      receivedAt: DateTime.utc(2026, 7, 15),
    );
    final callbacks = _FailingCallbacks([
      Message(
        role: MessageRole.tool,
        content: 'original result',
        metadata: {'original': true},
      ),
    ]);

    expect(() => coordinator.drainPreApiSteer(callbacks), throwsStateError);
    expect(callbacks.history.single.content, 'original result');
    expect(callbacks.history.single.metadata, {'original': true});
    expect(callbacks.released, ['request-2']);
    expect(coordinator.snapshot(), hasLength(1));
  });

  test(
    'attachment-only steer keeps ordered attachment ids and requires an identity',
    () {
      final coordinator = SteerCoordinator(sessionId: 'session-attachment');
      coordinator.steerEvent(
        '',
        requestId: 'request-attachment',
        receivedAt: DateTime.utc(2026, 12, 17),
        attachmentIds: const ['attachment-b', 'attachment-a', 'attachment-b', ' '],
      );
      final steer = coordinator.snapshot().single;
      expect(steer.text, isEmpty);
      expect(steer.attachmentIds, ['attachment-b', 'attachment-a']);
      expect(steer.hasAttachments, isTrue);
      expect(steer.toMetadata()['attachment_ids'], [
        'attachment-b',
        'attachment-a',
      ]);
      expect(
        () => coordinator.steerEvent(
          'no identity',
          attachmentIds: const ['attachment-x'],
        ),
        throwsStateError,
      );
    },
  );

  test('attachment steer delivers one root row with loaded attachments', () {
    final coordinator = SteerCoordinator(sessionId: 'session-attach-row');
    coordinator.steerEvent(
      'inspect files',
      requestId: 'request-attach-row',
      receivedAt: DateTime.utc(2026, 12, 17),
      attachmentIds: const ['attachment-b', 'attachment-a'],
    );
    final callbacks = _CapturingCallbacks(
      supportsAttachmentSteerDelivery: true,
      loader: (steer) => [
        _attachment('attachment-b'),
        _attachment('attachment-a'),
      ],
    );

    expect(coordinator.appendPendingSteersAsUserMessages(callbacks), 1);
    expect(callbacks.history, hasLength(1));
    final row = callbacks.history.single;
    expect(row.role, MessageRole.user);
    expect(row.content, 'inspect files');
    expect(row.attachments.map((attachment) => attachment.id), [
      'attachment-b',
      'attachment-a',
    ]);
    expect(row.metadata?['request_id'], 'request-attach-row');
    expect(callbacks.reserved.single.requestId, 'request-attach-row');
    expect(callbacks.commits.single.single.anchorIndex, 0);
    expect(callbacks.released, isEmpty);
    expect(coordinator.snapshot(), isEmpty);
  });

  test(
    'attachment steer stays pending when no atomic commit owner exists',
    () {
      final coordinator = SteerCoordinator(sessionId: 'session-attach-owner');
      coordinator.steerEvent(
        'needs owner',
        requestId: 'request-attach-owner',
        attachmentIds: const ['attachment-1'],
      );
      final callbacks = _CapturingCallbacks();

      expect(coordinator.appendPendingSteersAsUserMessages(callbacks), 0);
      expect(callbacks.history, isEmpty);
      expect(callbacks.reserved, isEmpty);
      expect(callbacks.released, isEmpty);
      expect(coordinator.snapshot().single.requestId, 'request-attach-owner');
    },
  );

  test(
    'attachment steer claim refusal rolls back rows and keeps the steer pending',
    () {
      final coordinator = SteerCoordinator(sessionId: 'session-attach-refuse');
      coordinator.steerEvent(
        'keep pending',
        requestId: 'request-attach-refuse',
        attachmentIds: const ['attachment-1'],
      );
      final callbacks = _CapturingCallbacks(
        supportsAttachmentSteerDelivery: true,
        loader: (steer) => [_attachment('attachment-1')],
        commitError: const AttachmentStoreException(
          AttachmentStoreErrorCode.ownershipMismatch,
        ),
      );

      expect(coordinator.appendPendingSteersAsUserMessages(callbacks), 0);
      expect(callbacks.history, isEmpty);
      expect(callbacks.released, ['request-attach-refuse']);
      expect(coordinator.snapshot().single.requestId, 'request-attach-refuse');
    },
  );

  test(
    'attachment steer row mismatch is local and keeps the steer pending',
    () {
      final coordinator = SteerCoordinator(sessionId: 'session-attach-mismatch');
      coordinator.steerEvent(
        'keep pending mismatch',
        requestId: 'request-attach-mismatch',
        attachmentIds: const ['attachment-1'],
      );
      final callbacks = _CapturingCallbacks(
        supportsAttachmentSteerDelivery: true,
        loader: (steer) {
          throw const SteerAttachmentClaimException('row_order');
        },
      );

      expect(coordinator.appendPendingSteersAsUserMessages(callbacks), 0);
      expect(callbacks.history, isEmpty);
      expect(callbacks.released, ['request-attach-mismatch']);
      expect(coordinator.snapshot().single.requestId, 'request-attach-mismatch');
    },
  );

  test('late steer stages assistant supersession in the same commit', () {
    final coordinator = SteerCoordinator(sessionId: 'session-late-stage');
    coordinator.steerEvent(
      'late correction',
      requestId: 'request-late-stage',
      receivedAt: DateTime.utc(2026, 12, 17),
    );
    final callbacks = _CapturingCallbacks(
      initialHistory: [
        Message(
          role: MessageRole.assistant,
          content: 'terminal answer',
          metadata: const {'existing': true},
        ),
      ],
    );

    expect(coordinator.appendPendingSteersAsUserMessages(callbacks), 1);
    expect(callbacks.assistantSupersededAtCommit, isTrue);
    expect(callbacks.history.first.metadata, const {
      'existing': true,
      'superseded_by_steer': true,
    });
    expect(
      callbacks.history.last.metadata?['request_id'],
      'request-late-stage',
    );
  });

  test('late steer commit failure restores prior assistant metadata', () {
    final coordinator = SteerCoordinator(sessionId: 'session-late-restore');
    coordinator.steerEvent(
      'keep pending late',
      requestId: 'request-late-restore',
      receivedAt: DateTime.utc(2026, 12, 17),
    );
    final callbacks = _CapturingCallbacks(
      initialHistory: [
        Message(
          role: MessageRole.assistant,
          content: 'prior answer',
          metadata: const {'existing': true},
        ),
      ],
      commitError: StateError('persistence failed'),
    );

    expect(
      () => coordinator.appendPendingSteersAsUserMessages(callbacks),
      throwsStateError,
    );
    expect(callbacks.history, hasLength(1));
    expect(callbacks.history.single.metadata, const {'existing': true});
    expect(callbacks.released, ['request-late-restore']);
    expect(coordinator.snapshot().single.requestId, 'request-late-restore');
  });

  test('post-compaction rows keep the completed assistant answer', () {
    final coordinator = SteerCoordinator(sessionId: 'session-boundary');
    coordinator.steerEvent(
      'continue after compaction',
      requestId: 'request-boundary',
      receivedAt: DateTime.utc(2026, 12, 15),
    );
    final callbacks = _CapturingCallbacks(
      initialHistory: [
        Message(
          role: MessageRole.assistant,
          content: 'completed answer',
          metadata: const {'existing': true},
        ),
      ],
    );

    expect(coordinator.appendPendingSteersAsUserRows(callbacks), 1);
    expect(
      callbacks.assistantSupersededAtCommit,
      isFalse,
      reason: 'the after-assistant supersession variant is not the boundary',
    );
    expect(callbacks.history.first.metadata, const {'existing': true});
    expect(callbacks.history.last.content, 'continue after compaction');
  });

  test(
    'ordinary steer delivery isolates a bad attachment steer from valid text '
    'and attachment steers',
    () {
      final coordinator = SteerCoordinator(sessionId: 'session-isolate');
      coordinator.steerEvent(
        'bad file steer',
        requestId: 'request-bad-file',
        attachmentIds: const ['attachment-bad'],
      );
      coordinator.steerEvent(
        'valid text steer',
        requestId: 'request-valid-text',
      );
      coordinator.steerEvent(
        'valid file steer',
        requestId: 'request-valid-file',
        attachmentIds: const ['attachment-good'],
      );
      final callbacks = _CapturingCallbacks(
        supportsAttachmentSteerDelivery: true,
        loader: (steer) => [_attachment(steer.attachmentIds.single)],
        commitErrorFor: (steer) => steer.requestId == 'request-bad-file'
            ? StateError('claim failed')
            : null,
      );

      expect(coordinator.appendPendingSteersAsUserRows(callbacks), 2);
      expect(
        callbacks.history.map((message) => message.content).toList(),
        ['valid text steer', 'valid file steer'],
      );
      expect(
        callbacks.history.last.attachments.single.id,
        'attachment-good',
      );
      expect(callbacks.released, ['request-bad-file']);
      expect(coordinator.snapshot().single.requestId, 'request-bad-file');
    },
  );
}

UserAttachment _attachment(String id) => UserAttachment(
  id: id,
  safeName: '$id.png',
  mimeType: 'image/png',
  sizeBytes: 8,
  sha256: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
  kind: UserAttachmentKind.image,
  agentLocalReference: 'attachments/$id/payload',
  mediaId: 'media-$id',
);

class _CapturingCallbacks extends SteerCallbacks {
  final List<Message> history = [];
  final List<PendingSteer> reserved = [];
  final List<String> released = [];
  final List<List<PendingSteerPlacement>> commits = [];
  bool assistantSupersededAtCommit = false;
  @override
  final bool supportsAttachmentSteerDelivery;
  final List<UserAttachment> Function(PendingSteer steer)? loader;
  final Object? commitError;
  final Object? Function(PendingSteer steer)? commitErrorFor;

  _CapturingCallbacks({
    List<Message> initialHistory = const [],
    this.supportsAttachmentSteerDelivery = false,
    this.loader,
    this.commitError,
    this.commitErrorFor,
  }) {
    history.addAll(initialHistory);
  }

  @override
  int get currentTurnStartIndex => 0;

  @override
  int get historyLength => history.length;

  @override
  void addUserMessage(Message message) => history.add(message);

  @override
  int lastAssistantIndex() => history.lastIndexWhere(
    (message) => message.role == MessageRole.assistant,
  );

  @override
  String? messageContentAt(int index) => history[index].content;

  @override
  Map<String, dynamic>? messageMetadataAt(int index) => history[index].metadata;

  @override
  MessageRole messageRoleAt(int index) => history[index].role;

  @override
  List<UserAttachment> loadPendingSteerAttachments(PendingSteer steer) =>
      loader?.call(steer) ?? const [];

  @override
  void releasePendingSteerAfterDeliveryFailure(PendingSteer steer) {
    released.add(steer.requestId!);
  }

  @override
  bool reservePendingSteer(PendingSteer steer) {
    reserved.add(steer);
    return true;
  }

  @override
  void rollbackAddedUserMessages(int count) {
    history.removeRange(history.length - count, history.length);
  }

  @override
  void commitPendingSteerDelivery(List<PendingSteerPlacement> placements) {
    for (final placement in placements) {
      final error = commitErrorFor?.call(placement.steer) ?? commitError;
      if (error != null) throw error;
    }
    assistantSupersededAtCommit =
        assistantSupersededAtCommit ||
        history.any(
          (message) =>
              message.role == MessageRole.assistant &&
              message.metadata?['superseded_by_steer'] == true,
        );
    commits.add(placements);
  }

  @override
  void updateMessage(
    int index, {
    String? content,
    Map<String, dynamic>? metadata,
  }) {
    final current = history[index];
    history[index] = current.copyWith(
      content: content ?? current.content,
      metadata: metadata ?? current.metadata,
    );
  }

  @override
  void restoreMessageMetadata(int index, Map<String, dynamic>? metadata) {
    history[index] = _messageWithMetadata(history[index], metadata);
  }
}

class _FailingCallbacks extends SteerCallbacks {
  final List<Message> history;
  final List<String> released = [];

  _FailingCallbacks(this.history);

  @override
  int get currentTurnStartIndex => 0;

  @override
  int get historyLength => history.length;

  @override
  void addUserMessage(Message message) => history.add(message);

  @override
  int lastAssistantIndex() => history.lastIndexWhere(
    (message) => message.role == MessageRole.assistant,
  );

  @override
  String? messageContentAt(int index) => history[index].content;

  @override
  Map<String, dynamic>? messageMetadataAt(int index) => history[index].metadata;

  @override
  MessageRole messageRoleAt(int index) => history[index].role;

  @override
  void releasePendingSteerAfterDeliveryFailure(PendingSteer steer) {
    released.add(steer.requestId!);
  }

  @override
  bool reservePendingSteer(PendingSteer steer) => true;

  @override
  void rollbackAddedUserMessages(int count) {
    history.removeRange(history.length - count, history.length);
  }

  @override
  void commitPendingSteerDelivery(List<PendingSteerPlacement> placements) =>
      throw StateError('persistence failed');

  @override
  void updateMessage(
    int index, {
    String? content,
    Map<String, dynamic>? metadata,
  }) {
    final current = history[index];
    history[index] = current.copyWith(
      content: content ?? current.content,
      metadata: metadata ?? current.metadata,
    );
  }

  @override
  void restoreMessageMetadata(int index, Map<String, dynamic>? metadata) {
    history[index] = _messageWithMetadata(history[index], metadata);
  }
}

Message _messageWithMetadata(Message message, Map<String, dynamic>? metadata) {
  return Message(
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
