import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/pending_steer_record.dart';
import 'package:sanad_client/features/conversations/domain/stores/device_conversation_store.dart';

void main() {
  late DeviceConversationStore store;

  setUp(() {
    store = DeviceConversationStore()..activateSession('session-x');
  });

  tearDown(() {
    store.dispose();
  });

  test('delivered steer while away disappears from the map and view on hydration', () {
    store.applyPendingSteer(_steer(state: PendingSteerState.pending, revision: 1));
    expect(store.currentMessages.single.id, 'user_steer-1');

    store.activateSession('session-y');
    store.applyPendingSteer(
      _steer(
        state: PendingSteerState.delivered,
        revision: 2,
        messageId: 'steer-message-1',
      ),
    );
    store.activateSession('session-x');

    final durable = _durableUserRow(
      id: 'history:session-x:10:user_message:1',
      requestId: 'steer-1',
    );
    store.setHistory([durable]);
    store.hydratePendingSteers(const [], sessionId: 'session-x');

    expect(store.snapshot.pendingSteers['session-x'], isNull);
    expect(
      store.currentMessages.where((event) => event.kind == EventKind.userMessage).map((e) => e.id),
      [durable.id],
    );

    // A later reconcile must not re-project the absent steer.
    store.apply(
      _durableUserRow(
        id: 'history:session-x:11:user_message:0',
        requestId: 'other-request',
        text: 'next',
      ),
    );
    expect(
      store.currentMessages
          .where((event) => event.kind == EventKind.userMessage)
          .where((event) => event.requestId == 'steer-1')
          .map((event) => event.id),
      [durable.id],
    );
  });

  test('missed delivery is removed on hydration and a later reconcile cannot resurrect it', () {
    store.applyPendingSteer(_steer(state: PendingSteerState.pending, revision: 1));
    store.activateSession('session-y');
    store.activateSession('session-x');

    final durable = _durableUserRow(
      id: 'history:session-x:10:user_message:1',
    );
    store.setHistory([durable]);
    store.hydratePendingSteers(const [], sessionId: 'session-x');

    expect(store.snapshot.pendingSteers['session-x'], isNull);
    expect(
      store.currentMessages.where((event) => event.kind == EventKind.userMessage).map((e) => e.id),
      [durable.id],
    );

    store.apply(
      _durableUserRow(
        id: 'history:session-x:11:user_message:0',
        requestId: 'other-request',
        text: 'next',
      ),
    );
    expect(
      store.currentMessages
          .where((event) => event.kind == EventKind.userMessage)
          .where((event) => event.text == 'change direction' || event.id == 'user_steer-1')
          .map((event) => event.id),
      [durable.id],
    );
  });

  test('delivering steer absent from the snapshot is removed from the map and view', () {
    store.applyPendingSteer(_steer(state: PendingSteerState.pending, revision: 1));
    store.activateSession('session-y');
    store.applyPendingSteer(_steer(state: PendingSteerState.delivering, revision: 2));
    store.activateSession('session-x');

    final durable = _durableUserRow(
      id: 'history:session-x:10:user_message:1',
      requestId: 'steer-1',
    );
    store.setHistory([durable]);
    // A delivering row left a transient copy in retained history before the
    // authoritative snapshot replaced it.
    store.hydratePendingSteers(const [], sessionId: 'session-x');

    expect(store.snapshot.pendingSteers['session-x'], isNull);
    expect(
      store.currentMessages.where((event) => event.kind == EventKind.userMessage).map((e) => e.id),
      [durable.id],
    );
  });

  test('hydration keeps a pending steer listed by the snapshot without touching other sessions', () {
    store.activateSession('session-y');
    store.applyPendingSteer(_steer(sessionId: 'session-y', requestId: 'steer-y'));
    store.activateSession('session-x');
    store.applyPendingSteer(_steer(state: PendingSteerState.pending, revision: 1));

    store.hydratePendingSteers(
      [_steer(state: PendingSteerState.delivering, revision: 2)],
      sessionId: 'session-x',
    );

    expect(store.snapshot.pendingSteers['session-x']?['steer-1']?.state, PendingSteerState.delivering);
    expect(store.snapshot.pendingSteers['session-y']?['steer-y']?.state, PendingSteerState.pending);
    expect(store.currentMessages.single.id, 'user_steer-1');
  });

  test('lifecycle-first delivered user_row keeps transient row until canonical root replaces it', () {
    store.applyPendingSteer(_steer(state: PendingSteerState.pending, revision: 1));
    expect(store.currentMessages.single.id, 'user_steer-1');

    store.applyPendingSteer(
      _steer(
        state: PendingSteerState.delivered,
        revision: 2,
        messageId: 'steer-message-1',
        deliveryMode: 'user_row',
      ),
    );
    expect(
      store.currentMessages.where((event) => event.requestId == 'steer-1').map((event) => event.id),
      ['user_steer-1'],
    );
    expect(store.currentMessages.single.metadata?['pending_steer_state'], 'delivered');

    final durable = _durableUserRow(
      id: 'history:session-x:10:user_message:1',
      requestId: 'steer-1',
      rootTurn: true,
    );
    store.apply(durable);
    expect(
      store.currentMessages.where((event) => event.requestId == 'steer-1').map((event) => event.id),
      [durable.id],
    );
    expect(store.currentMessages.single.inputKind, 'root_turn');
    expect(store.currentMessages.single.isReplayableRootTurn, isTrue);
  });
}

PendingSteerRecord _steer({
  String sessionId = 'session-x',
  String requestId = 'steer-1',
  PendingSteerState state = PendingSteerState.pending,
  int revision = 1,
  String text = 'change direction',
  String? messageId,
  String? deliveryMode,
}) => PendingSteerRecord(
  sessionId: sessionId,
  requestId: requestId,
  runId: 'run-1',
  generation: 1,
  text: text,
  receivedAt: DateTime.utc(2026, 12, 17, 10),
  state: state,
  revision: revision,
  updatedAt: DateTime.utc(2026, 12, 17, 10),
  messageId: messageId,
  turnId: state == PendingSteerState.delivered ? 'turn-1' : null,
  deliveryMode: deliveryMode,
);

CanonicalEvent _durableUserRow({
  required String id,
  String? requestId,
  String text = 'change direction',
  bool rootTurn = false,
}) => CanonicalEvent(
  id: id,
  kind: EventKind.userMessage,
  text: text,
  timestamp: DateTime.utc(2026, 12, 17, 10),
  sessionId: 'session-x',
  runId: 'run-1',
  metadata: {
    'input_kind': rootTurn ? 'root_turn' : 'steer',
    if (rootTurn) 'replay_eligible': true,
    if (rootTurn) 'message_id': 'message-1',
    if (rootTurn) 'turn_id': 'turn-1',
    if (requestId != null) 'request_id': requestId,
  },
);
