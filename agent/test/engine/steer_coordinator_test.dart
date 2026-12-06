import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/user_attachment.dart';
import 'package:sanad_agent/engine/runtime/steer_coordinator.dart';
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
      final callbacks = _FailingCallbacks([], commitError: true);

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
    ], commitError: true);

    expect(() => coordinator.drainPreApiSteer(callbacks), throwsStateError);
    expect(callbacks.history.single.content, 'original result');
    expect(callbacks.history.single.metadata, {'original': true});
    expect(callbacks.released, ['request-2']);
    expect(coordinator.snapshot(), hasLength(1));
  });

  test(
    'text-only prefix rides the tool marker and the attachment barrier keeps order',
    () {
      final coordinator = SteerCoordinator(sessionId: 'session-3');
      coordinator.steerEvent(
        'first text',
        requestId: 'req-1',
        receivedAt: DateTime.utc(2026, 7, 15, 10, 0),
      );
      coordinator.steerEvent(
        'second with file',
        requestId: 'req-2',
        receivedAt: DateTime.utc(2026, 7, 15, 10, 1),
        attachmentIds: const ['attachment-2'],
      );
      coordinator.steerEvent(
        'third text behind the barrier',
        requestId: 'req-3',
        receivedAt: DateTime.utc(2026, 7, 15, 10, 2),
      );
      final callbacks = _FailingCallbacks([
        Message(role: MessageRole.tool, content: 'tool output'),
      ]);

      coordinator.applyPendingSteerToToolResults(1, callbacks);

      // The leading text-only run rides the tool result; the attachment steer
      // and the text behind it are standalone rows after the batch.
      final toolContent = callbacks.history.first.content!;
      expect(toolContent, contains('first text'));
      expect(toolContent, isNot(contains('second with file')));
      expect(toolContent, isNot(contains('third text behind the barrier')));
      final rows = callbacks.history.skip(1).toList(growable: false);
      expect(rows.map((message) => message.content), [
        'second with file',
        'third text behind the barrier',
      ]);
      expect(rows.first.attachments.single.id, 'attachment-2');
      expect(rows.last.attachments, isEmpty);
      expect(
        callbacks.placements.map((placement) => placement.anchorIndex),
        [0, 1, 2],
      );
      expect(callbacks.history[1].metadata?['request_id'], 'req-2');
      expect(callbacks.history[1].metadata?['steer'], isTrue);
      expect(coordinator.snapshot(), isEmpty);
    },
  );

  test('attachment head never smears into the tool result', () {
    final coordinator = SteerCoordinator(sessionId: 'session-4');
    coordinator.steerEvent(
      'file first',
      requestId: 'req-file',
      receivedAt: DateTime.utc(2026, 7, 15),
      attachmentIds: const ['attachment-file'],
    );
    coordinator.steerEvent(
      'text behind',
      requestId: 'req-text',
      receivedAt: DateTime.utc(2026, 7, 15, 0, 1),
    );
    final callbacks = _FailingCallbacks([
      Message(
        role: MessageRole.tool,
        content: 'byte identical tool output',
        metadata: const {'original': true},
      ),
    ]);

    coordinator.applyPendingSteerToToolResults(1, callbacks);

    expect(callbacks.history.first.content, 'byte identical tool output');
    expect(callbacks.history.first.metadata, {'original': true});
    expect(
      callbacks.history.skip(1).map((message) => message.content),
      ['file first', 'text behind'],
    );
    expect(callbacks.history[1].attachments.single.id, 'attachment-file');
  });

  test('pre-API drain never crosses the attachment barrier or a later row', () {
    final coordinator = SteerCoordinator(sessionId: 'session-5');
    coordinator.steerEvent(
      'wait for the batch',
      requestId: 'req-wait',
      receivedAt: DateTime.utc(2026, 7, 15),
      attachmentIds: const ['attachment-wait'],
    );
    final attachmentHeadCallbacks = _FailingCallbacks([
      Message(role: MessageRole.tool, content: 'tool output'),
    ]);

    coordinator.drainPreApiSteer(attachmentHeadCallbacks);

    expect(attachmentHeadCallbacks.history.single.content, 'tool output');
    expect(attachmentHeadCallbacks.placements, isEmpty);
    expect(coordinator.snapshot(), hasLength(1));

    final textBehind = SteerCoordinator(sessionId: 'session-6');
    textBehind.steerEvent(
      'later text',
      requestId: 'req-later',
      receivedAt: DateTime.utc(2026, 7, 15),
    );
    final rowAfterTool = _FailingCallbacks([
      Message(role: MessageRole.tool, content: 'tool output'),
      Message(
        role: MessageRole.user,
        content: 'delivered attachment steer',
        metadata: const {'steer': true, 'request_id': 'req-earlier'},
      ),
    ]);

    textBehind.drainPreApiSteer(rowAfterTool);

    expect(rowAfterTool.history.first.content, 'tool output');
    expect(rowAfterTool.placements, isEmpty);
    expect(textBehind.snapshot(), hasLength(1));
  });

  test(
    'attachment steer is refused without an atomic commit owner and stays pending',
    () {
      final coordinator = SteerCoordinator(sessionId: 'session-7');
      coordinator.steerEvent(
        'keep my file',
        requestId: 'req-unowned',
        receivedAt: DateTime.utc(2026, 7, 15),
        attachmentIds: const ['attachment-unowned'],
      );
      final callbacks = _FailingCallbacks(
        [Message(role: MessageRole.tool, content: 'tool output')],
        supportsAttachmentSteerDelivery: false,
      );

      final delivered = coordinator.appendPendingSteersAsUserMessages(callbacks);

      expect(delivered, 0);
      expect(callbacks.history, hasLength(1));
      expect(callbacks.placements, isEmpty);
      expect(callbacks.released, isEmpty);
      expect(coordinator.snapshot().single.requestId, 'req-unowned');
    },
  );

  test('attachment load failure keeps the turn alive and releases input', () {
    final coordinator = SteerCoordinator(sessionId: 'session-8');
    coordinator.steerEvent(
      'lost file',
      requestId: 'req-lost',
      receivedAt: DateTime.utc(2026, 7, 15),
      attachmentIds: const ['attachment-lost'],
    );
    final callbacks = _FailingCallbacks(
      [Message(role: MessageRole.tool, content: 'tool output')],
      attachmentLoadError: true,
    );

    expect(
      () => coordinator.applyPendingSteerToToolResults(1, callbacks),
      returnsNormally,
    );
    expect(callbacks.history, hasLength(1));
    expect(callbacks.history.single.content, 'tool output');
    expect(callbacks.released, ['req-lost']);
    expect(callbacks.placements, isEmpty);
    expect(coordinator.snapshot(), hasLength(1));
  });

  test('attachment steer requires an admission identity', () {
    final coordinator = SteerCoordinator(sessionId: 'session-9');

    expect(
      () => coordinator.steerEvent(
        'orphan file',
        attachmentIds: const ['attachment-orphan'],
      ),
      throwsStateError,
    );
    expect(coordinator.snapshot(), isEmpty);
  });
}

class _FailingCallbacks implements SteerCallbacks {
  final List<Message> history;
  final List<String> released = [];
  final List<PendingSteerPlacement> placements = [];
  final bool attachmentLoadError;

  _FailingCallbacks(
    this.history, {
    bool supportsAttachmentSteerDelivery = true,
    this.attachmentLoadError = false,
    this.commitError = false,
  }) : _supportsAttachmentSteerDelivery = supportsAttachmentSteerDelivery;

  final bool _supportsAttachmentSteerDelivery;
  final bool commitError;

  @override
  bool get supportsAttachmentSteerDelivery => _supportsAttachmentSteerDelivery;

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
  bool isSteerMessageAt(int index) =>
      history[index].metadata?['steer'] == true ||
      history[index].metadata?['input_kind'] == 'steer';

  @override
  List<UserAttachment> loadPendingSteerAttachments(PendingSteer steer) {
    if (attachmentLoadError) {
      throw StateError('attachment admission is inconsistent');
    }
    return [
      for (final id in steer.attachmentIds)
        UserAttachment(
          id: id,
          mediaId: 'media-$id',
          safeName: 'file-$id.png',
          mimeType: 'image/png',
          sizeBytes: 4,
          sha256: 'a' * 64,
          kind: UserAttachmentKind.image,
          agentLocalReference: 'attachments/$id/payload',
        ),
    ];
  }

  @override
  void releasePendingSteerAfterDeliveryFailure(PendingSteer steer) {
    released.add(steer.requestId!);
  }

  @override
  bool reservePendingSteer(PendingSteer steer) => true;

  @override
  void rollbackAddedUserMessages(int count) {
    if (count <= 0) return;
    history.removeRange(history.length - count, history.length);
  }

  @override
  void commitPendingSteerDelivery(List<PendingSteerPlacement> placements) {
    if (commitError) throw StateError('persistence failed');
    this.placements.addAll(placements);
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
}
