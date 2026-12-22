import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/session_attention_state.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/restored_acceptance_reconciliation.dart';

import '../../helpers/fake_conversation_repository.dart';

/// A Client restart restores a send's acceptance wait from the persisted
/// draft. The daemon's state is the authority that says whether that request
/// is still live, so the reconciler must keep a request the daemon holds and
/// end one it no longer knows.
void main() {
  const deviceId = 'agent-1';
  const sessionId = 'session-1';

  late ConversationCacheStore store;
  late ConversationCacheRepository draftRepository;
  late FakeConversationRepository transport;
  late StreamController<ConversationInputState> states;
  late StreamSubscription<ConversationInputState> subscription;
  late List<CanonicalEvent> currentMessages;

  CanonicalEvent event(
    EventKind kind, {
    String? requestId,
    Map<String, dynamic>? metadata,
  }) => CanonicalEvent(
    id: '${kind.name}-${requestId ?? 'none'}',
    kind: kind,
    text: 'row',
    timestamp: DateTime(2026, 1, 1),
    metadata: {
      if (requestId != null) 'request_id': requestId,
      ...?metadata,
    },
  );

  SessionAttentionState attentionWithOwner(String requestId) =>
      SessionAttentionState(
        sessionId: sessionId,
        executionSnapshot: SessionExecutionSnapshot(
          sessionId: sessionId,
          state: SessionExecutionState.blocked,
          workItemId: 'work-1',
          requestId: requestId,
          revision: 1,
          updatedAt: DateTime(2026, 1, 1),
        ),
        runtimeNotice: null,
        pendingSuspendedRequest: null,
      );

  setUp(() {
    currentMessages = const [];
    store = ConversationCacheStore();
    transport = FakeConversationRepository();
    draftRepository = ConversationCacheRepository(
      cache: store,
      transport: transport,
    );
    states = StreamController<ConversationInputState>.broadcast();
    subscription = subscribeToRestoredAcceptanceReconciliation(
      states: states.stream,
      draftRepository: draftRepository,
      deviceId: () => deviceId,
      sessionId: () => sessionId,
      messages: () => currentMessages,
    );
  });

  tearDown(() async {
    await subscription.cancel();
    await states.close();
    await transport.dispose();
    store.dispose();
  });

  Future<void> settle() async {
    for (var i = 0; i < 4; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  String? pendingRequestId() =>
      draftRepository.sessionDraft(deviceId, sessionId)?.pendingRequestId;

  Future<void> publish({
    List<CanonicalEvent> messages = const [],
    List<CanonicalEvent> queuedMessages = const [],
    SessionAttentionState? attention,
    String activeSessionId = sessionId,
  }) async {
    currentMessages = messages;
    states.add(
      ConversationInputState(
        activeSessionId: activeSessionId,
        queuedMessages: queuedMessages,
        attentionState: attention,
        executionSnapshot: attention?.executionSnapshot,
      ),
    );
    await settle();
  }

  test('a restored acceptance the daemon no longer knows is released', () async {
    draftRepository.markSessionDraftAwaitingAcceptance(
      deviceId,
      sessionId,
      'req-refused',
    );

    await publish(messages: [event(EventKind.finalAnswer)]);

    expect(
      pendingRequestId(),
      isNull,
      reason: 'nothing in the daemon state holds this request any more',
    );
  });

  test('a restored acceptance the daemon still queues keeps waiting', () async {
    draftRepository.markSessionDraftAwaitingAcceptance(
      deviceId,
      sessionId,
      'req-queued',
    );

    await publish(
      messages: [event(EventKind.finalAnswer)],
      queuedMessages: [event(EventKind.userMessage, requestId: 'req-queued')],
    );

    expect(pendingRequestId(), 'req-queued');
  });

  test('a restored acceptance the daemon still owns keeps waiting', () async {
    draftRepository.markSessionDraftAwaitingAcceptance(
      deviceId,
      sessionId,
      'req-owner',
    );

    await publish(attention: attentionWithOwner('req-owner'));

    expect(pendingRequestId(), 'req-owner');
  });

  test('an accepted row clears the restored draft like the live acceptance', () async {
    draftRepository.markSessionDraftAwaitingAcceptance(
      deviceId,
      sessionId,
      'req-accepted',
    );

    await publish(
      messages: [event(EventKind.userMessage, requestId: 'req-accepted')],
    );

    expect(
      draftRepository.sessionDraft(deviceId, sessionId),
      isNull,
      reason: 'the daemon accepted the message, so its wait is satisfied',
    );
  });

  test('another session never releases this session draft', () async {
    draftRepository.markSessionDraftAwaitingAcceptance(
      deviceId,
      sessionId,
      'req-refused',
    );

    await publish(
      messages: [event(EventKind.finalAnswer)],
      activeSessionId: 'session-2',
    );

    expect(pendingRequestId(), 'req-refused');
  });
}
