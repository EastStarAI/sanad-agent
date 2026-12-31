import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/conversations/data/mappers/unified_device_mapper.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_command_gateway.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_event_handler.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/pending_steer_record.dart';
import 'package:sanad_client/features/conversations/domain/models/pending_steer_send_now_result.dart';
import 'package:sanad_client/features/conversations/domain/models/stop_draft_recovery.dart';
import 'package:sanad_client/features/conversations/domain/stores/device_conversation_store.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../mocks/mock_socket_service.dart';

void main() {
  late FakeSanadSocketService socket;
  late SocketConversationCommandGateway gateway;
  late DeviceConfig device;
  late DeviceConversationStore store;
  late ConversationEventHandler handler;
  late List<String> replayHydrationRequests;

  setUp(() {
    socket = FakeSanadSocketService()..setConnected(true);
    device = DeviceConfig(
      id: 'agent-1',
      name: 'SanadAgent',
      metadata: const {'cloud_device_id': 'cloud-agent-1'},
    );
    gateway = SocketConversationCommandGateway(
      config: device,
      controller: socket,
    );
    store = DeviceConversationStore()..activateSession('session-1');
    replayHydrationRequests = [];
    handler = ConversationEventHandler(
      device: device,
      gateway: gateway,
      conversationStore: store,
      mapper: UnifiedDeviceMapper(),
      onReplayTailHydrationRequired: (sessionId) async {
        replayHydrationRequests.add(sessionId);
      },
    );
  });

  tearDown(() {
    handler.dispose();
    gateway.dispose();
    store.dispose();
    socket.dispose();
  });

  test('applies streaming events for the active session', () async {
    socket.eventRouter.routeEvent(
      _envelope('final_answer', {
        'content': 'answer',
        'session_id': 'session-1',
      }),
    );
    await Future<void>.delayed(Duration.zero);

    expect(store.currentMessages.single.kind, EventKind.finalAnswer);
    expect(store.currentMessages.single.text, 'answer');
  });

  test('accepts merged cloud identity and rejects another device', () async {
    socket.eventRouter.routeEvent({
      ..._envelope('final_answer', {
        'content': 'cloud answer',
        'session_id': 'session-1',
      }),
      'device_id': 'cloud-agent-1',
    });
    await Future<void>.delayed(Duration.zero);

    expect(store.currentMessages.single.text, 'cloud answer');

    handler.handleIncomingEvent({
      ..._envelope('final_answer', {
        'content': 'foreign answer',
        'session_id': 'session-1',
      }),
      'device_id': 'another-agent',
    });

    expect(store.currentMessages, hasLength(1));
    expect(store.currentMessages.single.text, 'cloud answer');
  });

  test('accepted replay without a local boundary requests authoritative tail hydration', () async {
    socket.eventRouter.routeEvent(
      _envelope('session.turn_replay_result', {
        'session_id': 'session-1',
        'target_request_id': 'missing-request',
        'target_message_id': 'missing-message',
        'target_turn_id': 'missing-turn',
        'replacement_message_id': 'replacement-message',
        'replacement_turn_id': 'replacement-turn',
        'history_revision': 5,
        'outcome': 'accepted',
      }),
    );
    await Future<void>.delayed(Duration.zero);

    expect(replayHydrationRequests, ['session-1']);
  });

  test('accepted replay with a visible shared-turn sibling and absent target requests hydration', () async {
    socket.eventRouter.routeEvent(
      _envelope('user_message', {
        'content': 'batch root A',
        'status': 'done',
        'session_id': 'session-1',
        'event_id': 'evt-root-a',
        'request_id': 'request-a',
        'message_id': 'message-a',
        'turn_id': 'turn-shared',
        'input_kind': 'root_turn',
        'replay_eligible': true,
      }),
    );
    await Future<void>.delayed(Duration.zero);
    expect(store.currentMessages.map((event) => event.requestId), ['request-a']);

    socket.eventRouter.routeEvent(
      _envelope('session.turn_replay_result', {
        'session_id': 'session-1',
        'target_request_id': 'request-b',
        'target_message_id': 'message-b',
        'target_turn_id': 'turn-shared',
        'replacement_message_id': 'replacement-message',
        'replacement_turn_id': 'replacement-turn',
        'history_revision': 6,
        'outcome': 'accepted',
      }),
    );
    await Future<void>.delayed(Duration.zero);

    expect(replayHydrationRequests, ['session-1']);
    expect(store.currentMessages.map((event) => event.requestId), ['request-a']);
    expect(
      store.currentMessages.where((event) => event.messageId == 'message-b'),
      isEmpty,
    );
  });

  test('accepted replay with ambiguous exact root matches requests hydration', () async {
    for (final row in const [
      ('evt-root-1', 'message-1', 'turn-shared'),
      ('evt-root-2', 'message-2', 'turn-shared'),
    ]) {
      socket.eventRouter.routeEvent(
        _envelope('user_message', {
          'content': 'ambiguous ${row.$2}',
          'status': 'done',
          'session_id': 'session-1',
          'event_id': row.$1,
          'request_id': 'request-ambiguous',
          'message_id': row.$2,
          'turn_id': row.$3,
          'input_kind': 'root_turn',
          'replay_eligible': true,
        }),
      );
    }
    await Future<void>.delayed(Duration.zero);
    expect(store.currentMessages, hasLength(2));

    socket.eventRouter.routeEvent(
      _envelope('session.turn_replay_result', {
        'session_id': 'session-1',
        'target_request_id': 'request-ambiguous',
        'target_turn_id': 'turn-shared',
        'replacement_message_id': 'replacement-message',
        'replacement_turn_id': 'replacement-turn',
        'history_revision': 7,
        'outcome': 'accepted',
      }),
    );
    await Future<void>.delayed(Duration.zero);

    expect(replayHydrationRequests, ['session-1']);
    expect(
      store.currentMessages.map((event) => event.messageId),
      ['message-1', 'message-2'],
    );
  });

  test('tracks background execution only from an authoritative snapshot', () async {
    socket.eventRouter.routeEvent(
      _envelope('thought_stream', {
        'content': 'background',
        'session_id': 'session-2',
      }),
    );
    socket.eventRouter.routeEvent(
      _executionEnvelope('session-2', state: 'running', revision: 1),
    );
    await Future<void>.delayed(Duration.zero);

    expect(store.currentMessages, isEmpty);
    expect(store.isSessionProcessing('session-2'), isTrue);
  });

  test('compaction lifecycle updates only its active session timeline', () async {
    for (final status in ['started', 'completed', 'failed']) {
      socket.eventRouter.routeEvent(
        _envelope('context_compaction.$status', {
          'session_id': 'session-2',
          'compaction_id': 'background-compaction-$status',
          'trigger': 'manual',
          'status': status,
          'started_at': '2026-09-01T05:00:00.000Z',
          if (status != 'started') 'completed_at': '2026-09-01T05:00:01.000Z',
        }),
      );
    }
    await Future<void>.delayed(Duration.zero);

    expect(store.currentMessages, isEmpty);

    socket.eventRouter.routeEvent(
      _envelope('context_compaction.completed', {
        'session_id': 'session-1',
        'compaction_id': 'active-compaction',
        'trigger': 'manual',
        'status': 'completed',
        'started_at': '2026-09-01T05:00:01.000Z',
        'completed_at': '2026-09-01T05:00:02.000Z',
      }),
    );
    await Future<void>.delayed(Duration.zero);

    expect(store.currentMessages, hasLength(1));
    expect(
      store.currentMessages.single.metadata,
      containsPair('compaction_id', 'active-compaction'),
    );
  });

  test('stopped removes only the active model step and preserves completed thoughts', () async {
    socket.eventRouter.routeEvent(
      _envelope('thought_stream', {
        'content': 'completed first thought',
        'session_id': 'session-1',
        'run_id': 'run-1',
        'model_step_id': 'step-1',
      }),
    );
    socket.eventRouter.routeEvent(
      _envelope('tool_use', {
        'tool': 'lookup',
        'input': '{}',
        'session_id': 'session-1',
        'run_id': 'run-1',
        'model_step_id': 'step-1',
        'tool_call_id': 'tool-1',
      }),
    );
    socket.eventRouter.routeEvent(
      _envelope('thought_stream', {
        'content': 'unfinished second thought',
        'session_id': 'session-1',
        'run_id': 'run-1',
        'model_step_id': 'step-2',
      }),
    );
    socket.eventRouter.routeEvent(
      _envelope('stopped', {
        'session_id': 'session-1',
        'run_id': 'run-1',
        'model_step_id': 'step-2',
      }),
    );
    await Future<void>.delayed(Duration.zero);

    final thoughts = store.currentMessages.where((event) => event.kind == EventKind.thinking).toList();
    expect(thoughts, hasLength(1));
    expect(thoughts.single.modelStepId, 'step-1');
    expect(thoughts.single.status, EventStatus.done);
    expect(store.isCurrentConversationProcessing, isFalse);
  });

  test('stopped shows the answer text the user saw as a stopped reply', () async {
    handler.handleIncomingEvent(
      _envelope('thought_stream', {
        'content': 'partial answer',
        'session_id': 'session-1',
        'run_id': 'run-1',
        'model_step_id': 'step-1',
      }),
    );
    handler.handleIncomingEvent(
      _envelope('stopped', {
        'session_id': 'session-1',
        'run_id': 'run-1',
        'model_step_id': 'step-1',
        'stopped_reply': {
          'content': 'partial answer',
          'message_id': 'msg-stopped',
          'turn_id': 'turn-1',
          'run_id': 'run-1',
          'model_step_id': 'step-1',
          'history_status': 'active',
          'timestamp': '2026-12-30T10:00:00Z',
        },
      }),
    );
    await Future<void>.delayed(Duration.zero);

    expect(
      store.currentMessages.where((event) => event.kind == EventKind.thinking),
      isEmpty,
      reason: 'the running stream row is replaced by the stored stopped reply',
    );
    final reply = store.currentMessages.last;
    expect(reply.kind, EventKind.finalAnswer);
    expect(reply.text, 'partial answer');
    expect(reply.isStoppedReply, isTrue);
    expect(reply.messageId, 'msg-stopped');
    expect(reply.turnId, 'turn-1');
  });

  test('stopped keeps the pending cards its payload names as background-owned', () {
    handler.handleIncomingEvent(
      _envelope('tool_permission_request', {
        'session_id': 'session-1',
        'request_id': 'perm-bg',
        'tool_name': 'shell_execute',
      }),
    );
    handler.handleIncomingEvent(
      _envelope('tool_permission_request', {
        'session_id': 'session-1',
        'request_id': 'perm-fg',
        'tool_name': 'shell_execute',
      }),
    );
    expect(
      store.attentionStateFor('session-1').pendingSuspendedRequests.map((r) => r.requestId).toList(),
      ['perm-bg', 'perm-fg'],
    );

    final seqBeforeStop = store.pendingRequestSeq;
    handler.handleIncomingEvent(
      _envelope('stopped', {
        'session_id': 'session-1',
        'run_id': 'run-1',
        'kept_request_ids': ['perm-bg'],
      }),
    );

    expect(
      store.attentionStateFor('session-1').pendingSuspendedRequests.map((r) => r.requestId).toList(),
      ['perm-bg'],
    );

    // An in-flight snapshot read before the Stop cannot revive the cleared card.
    store.hydrateSessionState({
      'pending_permission_request_ids': ['perm-bg', 'perm-fg'],
      'pending_permission_request': {
        'session_id': 'session-1',
        'request_id': 'perm-fg',
        'tool_name': 'shell_execute',
      },
    }, sessionId: 'session-1', pendingStateSeq: seqBeforeStop);
    expect(
      store.attentionStateFor('session-1').pendingSuspendedRequests.map((r) => r.requestId).toList(),
      ['perm-bg'],
    );
  });

  test('stopped without kept ids still clears every pending card', () {
    handler.handleIncomingEvent(
      _envelope('tool_permission_request', {
        'session_id': 'session-1',
        'request_id': 'perm-1',
        'tool_name': 'shell_execute',
      }),
    );

    handler.handleIncomingEvent(
      _envelope('stopped', {
        'session_id': 'session-1',
        'run_id': 'run-1',
      }),
    );

    expect(store.attentionStateFor('session-1').pendingSuspendedRequests, isEmpty);
  });

  test('stopped without partial content removes active streaming bubble', () async {
    socket.eventRouter.routeEvent(
      _envelope('thought_stream', {
        'content': 'partial that should disappear',
        'session_id': 'session-1',
        'run_id': 'run-1',
        'model_step_id': 'step-1',
      }),
    );
    socket.eventRouter.routeEvent(
      _envelope('stopped', {
        'session_id': 'session-1',
        'run_id': 'run-1',
        'model_step_id': 'step-1',
      }),
    );
    await Future<void>.delayed(Duration.zero);

    expect(store.currentMessages.any((event) => event.kind == EventKind.thinking), isFalse);
    expect(store.isCurrentConversationProcessing, isFalse);
  });

  test('recovery-only stopped event preserves completed conversation thoughts', () async {
    socket.eventRouter.routeEvent(
      _envelope('thought', {
        'content': 'persisted thought',
        'session_id': 'session-1',
        'run_id': 'run-1',
        'model_step_id': 'step-1',
      }),
    );
    socket.eventRouter.routeEvent(
      _envelope('stopped', {'session_id': 'session-1'}),
    );
    await Future<void>.delayed(Duration.zero);

    final thoughts = store.currentMessages.where(
      (event) => event.kind == EventKind.thinking,
    );
    expect(thoughts.single.modelStepId, 'step-1');
    expect(thoughts.single.status, EventStatus.done);
  });

  test('stopped clears processing for a client-created session before session_created arrives', () async {
    store.activateSession('client-session-1');
    store.updateProcessingState('thought_stream', 'client-session-1');

    socket.eventRouter.routeEvent(
      _envelope('stopped', {
        'session_id': 'client-session-1',
      }),
    );
    await Future<void>.delayed(Duration.zero);

    expect(store.isCurrentConversationProcessing, isFalse);
  });

  test('preserves restart claim metadata on stop draft recovery', () async {
    final recoveryFuture = store.stopRecoveries.first;
    socket.eventRouter.routeEvent(
      _envelope('session.stop_draft_recovery', {
        'session_id': 'session-1',
        'stop_request_id': 'restart-stop-1',
        'recovery_reason': 'daemon_restart',
        'claim_required': false,
        'claimed_by': 'claim-1',
        'items': [
          {
            'request_id': 'message-1',
            'source': 'queued',
            'text': 'recover me',
            'received_at': '2026-07-15T10:30:00Z',
          },
        ],
      }),
    );

    final StopDraftRecovery recovery = await recoveryFuture;
    expect(recovery.recoveryReason, 'daemon_restart');
    expect(recovery.claimRequired, isFalse);
    expect(recovery.claimedBy, 'claim-1');
    expect(recovery.inputs.single.text, 'recover me');
  });

  test('stop draft recovery clears queued messages for the session', () async {
    // Seed a queued message in the store.
    store.apply(
      CanonicalEvent(
        id: 'queued-1',
        kind: EventKind.userMessage,
        text: 'queued message',
        sessionId: 'session-1',
        metadata: {'queued': true, 'request_id': 'message-1'},
        timestamp: DateTime.parse('2026-07-15T10:30:00Z'),
      ),
    );
    expect(store.currentQueuedMessages, hasLength(1));

    final recoveryFuture = store.stopRecoveries.first;
    socket.eventRouter.routeEvent(
      _envelope('session.stop_draft_recovery', {
        'session_id': 'session-1',
        'stop_request_id': 'stop-1',
        'items': [
          {
            'request_id': 'message-1',
            'source': 'queued',
            'text': 'queued message',
            'received_at': '2026-07-15T10:30:00Z',
          },
        ],
      }),
    );
    await recoveryFuture;

    expect(store.currentQueuedMessages, isEmpty);
  });

  test('pending delete recovery preserves queued messages and removes only its pending steer', () async {
    store.apply(
      CanonicalEvent(
        id: 'queued-keep',
        kind: EventKind.userMessage,
        text: 'queued message',
        sessionId: 'session-1',
        metadata: {'queued': true, 'request_id': 'queued-request'},
        timestamp: DateTime.parse('2026-07-15T10:30:00Z'),
      ),
    );
    socket.eventRouter.routeEvent(
      _envelope('session.pending_steer_changed', {
        'session_id': 'session-1',
        'request_id': 'pending-delete-1',
        'run_id': 'run-1',
        'generation': 1,
        'text': 'delete me into the draft',
        'received_at': '2026-07-15T10:00:00Z',
        'state': 'pending',
        'revision': 1,
      }),
    );
    await Future<void>.delayed(Duration.zero);
    expect(store.currentMessages.single.id, 'user_pending-delete-1');
    expect(store.currentQueuedMessages, hasLength(1));

    final recoveryFuture = store.stopRecoveries.first;
    socket.eventRouter.routeEvent(
      _envelope('session.stop_draft_recovery', {
        'session_id': 'session-1',
        'stop_request_id': 'delete-command-1',
        'recovery_reason': 'pending_delete',
        'claim_required': false,
        'items': [
          {
            'request_id': 'pending-delete-1',
            'source': 'pending_steer',
            'text': 'delete me into the draft',
            'received_at': '2026-07-15T10:00:00Z',
          },
        ],
      }),
    );
    final recovery = await recoveryFuture;

    expect(recovery.recoveryReason, 'pending_delete');
    expect(recovery.inputs.single.source, 'pending_steer');
    expect(recovery.inputs.single.text, 'delete me into the draft');
    expect(store.currentMessages, isEmpty);
    expect(store.currentQueuedMessages, hasLength(1));
    expect(store.currentQueuedMessages.single.requestId, 'queued-request');
  });

  test('stop draft recovery removes its pending steer bubble and blocks stale replay', () async {
    Map<String, dynamic> pendingSteerPayload({required int revision}) => {
      'session_id': 'session-1',
      'request_id': 'pending-1',
      'run_id': 'run-1',
      'generation': 1,
      'text': 'return me to the composer',
      'received_at': '2026-07-15T10:00:00Z',
      'state': 'pending',
      'revision': revision,
    };

    socket.eventRouter.routeEvent(
      _envelope(
        'session.pending_steer_changed',
        pendingSteerPayload(revision: 1),
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(store.currentMessages.single.id, 'user_pending-1');

    final recoveryFuture = store.stopRecoveries.first;
    socket.eventRouter.routeEvent(
      _envelope('session.stop_draft_recovery', {
        'session_id': 'session-1',
        'stop_request_id': 'stop-1',
        'items': [
          {
            'request_id': 'pending-1',
            'source': 'pending_steer',
            'text': 'return me to the composer',
            'received_at': '2026-07-15T10:00:00Z',
          },
        ],
      }),
    );
    final recovery = await recoveryFuture;

    expect(recovery.inputs.single.requestId, 'pending-1');
    expect(store.currentMessages, isEmpty);

    socket.eventRouter.routeEvent(
      _envelope(
        'session.pending_steer_changed',
        pendingSteerPayload(revision: 2),
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(store.currentMessages, isEmpty);
  });

  test('error removes the active streaming bubble when no partial snapshot is rendered', () async {
    socket.eventRouter.routeEvent(
      _envelope('thought_stream', {
        'content': 'partial',
        'session_id': 'session-1',
        'run_id': 'run-1',
      }),
    );
    socket.eventRouter.routeEvent(
      _envelope('error', {
        'content': 'boom',
        'session_id': 'session-1',
        'run_id': 'run-1',
      }),
    );
    await Future<void>.delayed(Duration.zero);

    expect(store.currentMessages.any((event) => event.kind == EventKind.thinking), isFalse);
    expect(store.currentMessages.single.kind, EventKind.error);
  });

  test('authoritative permission resolution clears the matching request', () async {
    socket.eventRouter.routeEvent(
      _envelope('tool_permission_request', {
        'session_id': 'session-1',
        'request_id': 'permission-1',
        'tool_name': 'system_ask_user',
      }),
    );
    await Future<void>.delayed(Duration.zero);
    expect(store.currentPendingSuspendedRequest?.requestId, 'permission-1');

    socket.eventRouter.routeEvent(
      _envelope('tool_permission_resolved', {
        'session_id': 'session-1',
        'request_id': 'permission-1',
        'outcome': 'already_resolved',
      }),
    );
    await Future<void>.delayed(Duration.zero);

    expect(store.currentPendingSuspendedRequest, isNull);
  });

  test(
    'keys pending requests by request id, orders by created_at, deduplicates reconnect, and resolves individually',
    () async {
      socket.eventRouter.routeEvent(
        _envelope('tool_permission_request', {
          'session_id': 'session-1',
          'request_id': 'req-new',
          'tool_name': 'shell_execute',
          'created_at': '2026-12-22T10:02:00Z',
        }),
      );
      socket.eventRouter.routeEvent(
        _envelope('tool_permission_request', {
          'session_id': 'session-1',
          'request_id': 'req-old',
          'tool_name': 'system_ask_user',
          'created_at': '2026-12-22T10:01:00Z',
        }),
      );
      // Reconnect re-delivering an existing id without timestamp keeps one entry and its timestamp.
      socket.eventRouter.routeEvent(
        _envelope('tool_permission_request', {
          'session_id': 'session-1',
          'request_id': 'req-old',
          'tool_name': 'system_ask_user',
        }),
      );
      // Old Agent request with no created_at appends after timestamped requests in arrival order.
      socket.eventRouter.routeEvent(
        _envelope('tool_permission_request', {
          'session_id': 'session-1',
          'request_id': 'req-legacy-1',
          'tool_name': 'system_request_secret',
        }),
      );
      socket.eventRouter.routeEvent(
        _envelope('tool_permission_request', {
          'session_id': 'session-1',
          'request_id': 'req-legacy-2',
          'tool_name': 'shell_execute',
        }),
      );
      await Future<void>.delayed(Duration.zero);

      expect(
        store.attentionStateFor('session-1').pendingSuspendedRequests.map((r) => r.requestId).toList(),
        ['req-old', 'req-new', 'req-legacy-1', 'req-legacy-2'],
      );
      expect(store.currentPendingSuspendedRequest?.requestId, 'req-old');

      socket.eventRouter.routeEvent(
        _envelope('tool_permission_resolved', {
          'session_id': 'session-1',
          'request_id': 'req-old',
          'outcome': 'allowed',
        }),
      );
      await Future<void>.delayed(Duration.zero);

      expect(
        store.attentionStateFor('session-1').pendingSuspendedRequests.map((r) => r.requestId).toList(),
        ['req-new', 'req-legacy-1', 'req-legacy-2'],
      );
      expect(store.currentPendingSuspendedRequest?.requestId, 'req-new');
    },
  );

  test(
    'tool_result without permission request_id and cloud events of another agent keep pending permission request',
    () async {
      socket.eventRouter.routeEvent(
        _envelope('tool_use', {
          'tool': 'read_file',
          'input': '{"path":"rp-test/fixtures/text.txt"}',
          'status': 'running',
          'session_id': 'session-1',
          'run_id': 'run-hosts',
          'model_step_id': 'step-1',
          'tool_call_id': 'call-text',
        }),
      );
      socket.eventRouter.routeEvent(
        _envelope('tool_use', {
          'tool': 'read_file',
          'input': '{"path":"/etc/hosts"}',
          'status': 'running',
          'session_id': 'session-1',
          'run_id': 'run-hosts',
          'model_step_id': 'step-1',
          'tool_call_id': 'call-hosts',
        }),
      );
      // Local 10-field envelope emitted by WebSocketSessionChannel / buildAgentEventEnvelope.
      socket.eventRouter.routeEvent({
        'message_type': 'event',
        'type': 'device_event',
        'device_id': 'agent-1',
        'hardware_id': 'agent-1',
        'event': 'tool_permission_request',
        'session_id': 'session-1',
        'request_id': 'permission-hosts-1',
        'event_id': 'evt-perm-hosts-1',
        'delivery': {'scope': 'platform_family', 'target': 'sanad_client'},
        'payload': {
          'request_id': 'permission-hosts-1',
          'session_id': 'session-1',
          'tool_name': 'read_file',
          'permission_class': 'filesystem_read',
          'scope': 'once',
          'workspace_id': 'ws-1',
          'workspace_name': 'corpus-sandbox',
          'workspace_path': '/repo',
          'tool_input': {'path': '/etc/hosts'},
          'tool': {'name': 'read_file'},
        },
      });
      // Cloud copy (9 fields) of another Agent's event using the same session id.
      socket.eventRouter.routeEvent({
        'message_type': 'event',
        'type': 'device_event',
        'device_id': 'other-agent',
        'event': 'tool_result',
        'session_id': 'session-1',
        'event_id': 'evt-cloud-other-1',
        'delivery': {'scope': 'platform_family', 'target': 'sanad_client'},
        'created_at': '2026-12-23T03:09:09Z',
        'payload': {
          'tool': 'read_file',
          'output': 'ok',
          'status': 'done',
          'session_id': 'session-1',
          'tool_call_id': 'call-other',
        },
      });
      await Future<void>.delayed(Duration.zero);
      expect(
        store.currentMessages.any((event) => event.tool?['tool_call_id'] == 'call-other'),
        isFalse,
      );
      // Sibling tool_result emitted by AgentToCanonical.translate (no request_id).
      socket.eventRouter.routeEvent(
        _envelope('tool_result', {
          'tool': 'read_file',
          'output': 'hello',
          'isError': false,
          'status': 'done',
          'session_id': 'session-1',
          'run_id': 'run-hosts',
          'model_step_id': 'step-1',
          'tool_call_id': 'call-text',
        }),
      );
      await Future<void>.delayed(Duration.zero);

      expect(
        store.attentionStateFor('session-1').pendingSuspendedRequests.map((r) => r.requestId).toList(),
        ['permission-hosts-1'],
      );
      expect(store.currentPendingSuspendedRequest?.requestId, 'permission-hosts-1');

      // Only explicit resolution clears it.
      socket.eventRouter.routeEvent(
        _envelope('tool_permission_resolved', {
          'session_id': 'session-1',
          'request_id': 'permission-hosts-1',
          'outcome': 'cancelled',
        }),
      );
      await Future<void>.delayed(Duration.zero);
      expect(store.attentionStateFor('session-1').pendingSuspendedRequests, isEmpty);
    },
  );

  test('final answer with only a message id clears requests on an older Agent', () {
    handler.handleIncomingEvent(
      _envelope('tool_permission_request', {
        'session_id': 'session-1',
        'request_id': 'permission-1',
        'tool_name': 'read_file',
      }),
    );
    expect(store.currentPendingSuspendedRequest?.requestId, 'permission-1');

    handler.handleIncomingEvent(
      _envelope('final_answer', {
        'session_id': 'session-1',
        'id': 'msg_123',
        'content': 'Finished',
        'status': 'done',
      }),
    );

    expect(store.currentPendingSuspendedRequest, isNull);
  });

  test('reconnect history reconciles against complete pending_permission_request_ids and ignores legacy singleton', () {
    handler.handleIncomingEvent(
      _envelope('tool_permission_request', {
        'session_id': 'session-1',
        'request_id': 'req-a',
        'tool_name': 'read_file',
        'created_at': '2026-12-23T03:00:00Z',
      }),
    );
    handler.handleIncomingEvent(
      _envelope('tool_permission_request', {
        'session_id': 'session-1',
        'request_id': 'req-b',
        'tool_name': 'shell_execute',
        'created_at': '2026-12-23T03:01:00Z',
      }),
    );

    // Old single-request snapshot without pending_permission_request_ids must not evict req-a.
    store.hydrateSessionState({
      'pending_permission_request': {
        'session_id': 'session-1',
        'request_id': 'req-b',
        'tool_name': 'shell_execute',
      },
    }, sessionId: 'session-1');
    expect(
      store.attentionStateFor('session-1').pendingSuspendedRequests.map((r) => r.requestId).toList(),
      ['req-a', 'req-b'],
    );

    // Complete list removes req-a (answered offline) while preserving req-b and its createdAt.
    store.hydrateSessionState({
      'pending_permission_request_ids': ['req-b'],
      'pending_permission_request': {
        'session_id': 'session-1',
        'request_id': 'req-b',
        'tool_name': 'shell_execute',
      },
    }, sessionId: 'session-1');
    final remaining = store.attentionStateFor('session-1').pendingSuspendedRequests;
    expect(remaining.map((r) => r.requestId).toList(), ['req-b']);
    expect(remaining.single.createdAt?.toUtc().toIso8601String(), '2026-12-23T03:01:00.000Z');
  });

  test('a complete pending ids snapshot keeps a card whose call a live background task owns', () async {
    // The call moved to the background and its task still waits for the user.
    socket.eventRouter.routeEvent({
      ..._envelope('tool_use', {
        'session_id': 'session-1',
        'tool': 'shell_execute',
        'input': {'command': 'sleep 10'},
        'status': 'running',
        'tool_call_id': 'call-bg',
      }),
      'background': {
        'state': 'awaiting_user',
        'task_id': 'task-bg',
        'moved_at': '2026-12-23T13:15:47Z',
      },
    });
    socket.eventRouter.routeEvent(
      _envelope('tool_permission_request', {
        'session_id': 'session-1',
        'request_id': 'perm-bg',
        'tool_call_id': 'call-bg',
        'tool_name': 'shell_execute',
        'created_at': '2026-12-23T13:15:17Z',
      }),
    );
    await Future<void>.delayed(Duration.zero);
    expect(
      store.attentionStateFor('session-1').pendingSuspendedRequests.map((r) => r.requestId).toList(),
      ['perm-bg'],
    );

    // A complete snapshot read while the task waits omits the card.
    store.hydrateSessionState({
      'session_id': 'session-1',
      'pending_permission_request_ids': <String>[],
      'pending_permission_request': null,
    }, sessionId: 'session-1');

    expect(
      store.attentionStateFor('session-1').pendingSuspendedRequests.map((r) => r.requestId).toList(),
      ['perm-bg'],
      reason: 'the Agent still waits on the task, so its card stays answerable',
    );

    // The durable second entry ends the task's ownership.
    socket.eventRouter.routeEvent({
      ..._envelope('user_message', {
        'session_id': 'session-1',
        'content': 'Background task task-bg finished.',
      }),
      'origin_kind': 'background_result',
      'background_task_id': 'task-bg',
      'background_task_status': 'done',
    });
    await Future<void>.delayed(Duration.zero);

    expect(store.attentionStateFor('session-1').pendingSuspendedRequests, isEmpty);
  });

  test('resolving one waiting card moves only its awaiting_user row to running until background_result settles it', () async {
    final movedAt = DateTime.utc(2026, 12, 23, 18, 15).toIso8601String();
    for (final n in [1, 2]) {
      socket.eventRouter.routeEvent(
        _envelope('tool_result', {
          'session_id': 'session-1',
          'tool_call_id': 'call-$n',
          'tool': 'system_ask_user',
          'output': 'Still running in background as task-$n.',
          'isError': false,
          'background': {
            'state': 'awaiting_user',
            'task_id': 'task-$n',
            'moved_at': movedAt,
          },
        }),
      );
      socket.eventRouter.routeEvent(
        _envelope('tool_permission_request', {
          'session_id': 'session-1',
          'request_id': 'req-$n',
          'tool_call_id': 'call-$n',
          'tool_name': 'system_ask_user',
        }),
      );
    }
    await Future<void>.delayed(Duration.zero);

    String? stateOf(String callId) => store.currentMessages
        .firstWhere((e) => e.toolCallId == callId)
        .background
        ?.state;

    expect(stateOf('call-1'), 'awaiting_user');
    expect(stateOf('call-2'), 'awaiting_user');

    socket.eventRouter.routeEvent(
      _envelope('tool_permission_resolved', {
        'session_id': 'session-1',
        'request_id': 'req-1',
        'outcome': 'resolved',
      }),
    );
    await Future<void>.delayed(Duration.zero);

    expect(stateOf('call-1'), 'running');
    expect(stateOf('call-2'), 'awaiting_user');
    expect(
      store.attentionStateFor('session-1').pendingSuspendedRequests.map((r) => r.requestId).toList(),
      ['req-2'],
    );

    socket.eventRouter.routeEvent({
      ..._envelope('background_result', {
        'session_id': 'session-1',
        'content': 'Background task task-1 finished.',
      }),
      'origin_kind': 'background_result',
      'background_task_id': 'task-1',
      'background_task_status': 'done',
    });
    await Future<void>.delayed(Duration.zero);

    expect(stateOf('call-1'), 'done');
    expect(stateOf('call-2'), 'awaiting_user');
  });

  test('one authoritative read builds every waiting card of the session', () async {
    store.hydrateSessionState({
      'session_id': 'session-1',
      'pending_permission_request_ids': ['req-a', 'req-b'],
      'pending_permission_request': {
        'session_id': 'session-1',
        'request_id': 'req-a',
        'tool_name': 'shell_execute',
      },
      'pending_permission_requests': [
        {'session_id': 'session-1', 'request_id': 'req-a', 'tool_name': 'shell_execute'},
        {
          'session_id': 'session-1',
          'request_id': 'req-b',
          'tool_name': 'system_ask_user',
          'tool_call_id': 'call-b',
          'tool_input': {'question': 'Which one?'},
        },
      ],
    }, sessionId: 'session-1');

    final cards = store.attentionStateFor('session-1').pendingSuspendedRequests;
    expect(cards.map((r) => r.requestId).toList(), ['req-a', 'req-b']);
    expect(cards.last.toolCallId, 'call-b');
    expect(cards.last.toolInput['question'], 'Which one?');
  });

  test('runtime blocked notice does not change authoritative execution', () async {
    socket.eventRouter.routeEvent(
      _executionEnvelope('session-1', state: 'running', revision: 1),
    );

    socket.eventRouter.routeEvent(
      _envelope('session.runtime_notice', {
        'session_id': 'session-1',
        'status': 'blocked',
        'reason': 'network_error',
        'title': 'Connection failed',
      }),
    );
    await Future<void>.delayed(Duration.zero);

    expect(store.isCurrentConversationProcessing, isTrue);
    expect(store.isSessionProcessing('session-1'), isTrue);
    expect(store.currentRuntimeNotice?.title, 'Connection failed');
    expect(store.currentRuntimeNotice?.reason, 'network_error');
  });

  test('resuming snapshot restores processing independently of notices', () async {
    socket.eventRouter.routeEvent(
      _envelope('session.runtime_notice', {
        'session_id': 'session-1',
        'status': 'blocked',
        'reason': 'network_error',
      }),
    );
    socket.eventRouter.routeEvent(
      _executionEnvelope('session-1', state: 'resuming', revision: 1),
    );
    socket.eventRouter.routeEvent(
      _envelope('session.runtime_notice', {
        'session_id': 'session-1',
        'status': 'resuming',
      }),
    );
    await Future<void>.delayed(Duration.zero);

    expect(store.isCurrentConversationProcessing, isTrue);
    expect(store.isSessionProcessing('session-1'), isTrue);
    expect(store.currentRuntimeNotice?.status, 'resuming');
  });

  test('runtime notice cleared removes the active runtime banner state', () async {
    socket.eventRouter.routeEvent(
      _envelope('session.runtime_notice', {
        'session_id': 'session-1',
        'status': 'waiting',
        'reason': 'provider_rate_limit',
        'title': 'Rate limit reached',
      }),
    );
    socket.eventRouter.routeEvent(
      _envelope('session.runtime_notice_cleared', {
        'session_id': 'session-1',
        'status': 'cleared',
      }),
    );
    await Future<void>.delayed(Duration.zero);

    expect(store.currentRuntimeNotice, isNull);
  });

  test('stopped clears the runtime notice fallback state for the session', () async {
    socket.eventRouter.routeEvent(
      _envelope('session.runtime_notice', {
        'session_id': 'session-1',
        'status': 'waiting',
        'reason': 'provider_rate_limit',
        'title': 'Rate limit reached',
      }),
    );
    socket.eventRouter.routeEvent(
      _envelope('stopped', {
        'session_id': 'session-1',
      }),
    );
    await Future<void>.delayed(Duration.zero);

    expect(store.currentRuntimeNotice, isNull);
  });

  test('ignores events for a different agent id', () async {
    socket.eventRouter.routeEvent({
      'device_id': 'other-agent',
      'event': 'final_answer',
      'payload': {
        'content': 'not mine',
        'session_id': 'session-1',
      },
    });
    await Future<void>.delayed(Duration.zero);

    expect(store.currentMessages, isEmpty);
  });

  test('same-revision live auto-failover enriches list route and renders once across transports', () async {
    store.hydrateSessionState({
      'session_id': 'session-1',
      'provider_instance_id': 'provider-new',
      'model': 'glm-5.2-exact',
      'route_revision': 4,
      'route_updated_at': '2026-07-15T10:00:00Z',
    }, sessionId: 'session-1');
    final confirmation = _envelope('session_preferences_updated', {
      'session_id': 'session-1',
      'source': 'auto_failover',
      'previous_provider_instance_id': 'provider-old',
      'provider_instance_id': 'provider-new',
      'model': 'glm-5.2-exact',
      'reason': 'provider_rate_limit',
      'route_revision': 4,
      'route_updated_at': '2026-07-15T10:00:00Z',
      'event_id': 'route-event-4',
    });

    socket.eventRouter.routeEvent(confirmation);
    socket.eventRouter.routeEvent(confirmation);
    await Future<void>.delayed(Duration.zero);

    expect(store.currentRouteSnapshots['session-1']?.source.name, 'autoFailover');
    expect(store.currentMessages, hasLength(1));
    expect(store.currentMessages.single.kind, EventKind.informational);
    expect(store.currentMessages.single.text, contains('provider-old'));
    expect(store.currentMessages.single.text, contains('provider-new'));
    expect(store.currentMessages.single.text, contains('provider rate limit'));
    expect(store.currentMessages.single.text, contains('glm-5.2-exact'));
  });

  test('history and live route transition share logical dedupe identity', () async {
    final mapper = UnifiedDeviceMapper();
    final history = mapper.mapHistory([
      {
        'id': 'persisted-route-id',
        'type': 'session_route_transition',
        'session_id': 'session-1',
        'source': 'auto_failover',
        'previous_provider_instance_id': 'provider-old',
        'provider_instance_id': 'provider-new',
        'model': 'glm-5.2-exact',
        'reason': 'provider_rate_limit',
        'route_revision': 5,
        'created_at': '2026-07-15T10:00:00Z',
      },
    ]);
    store.setHistory(history);
    final live = mapper.mapLiveEvent({
      'event': 'session_route_transition',
      'payload': {
        'event_id': 'cloud-copy-id',
        'session_id': 'session-1',
        'source': 'auto_failover',
        'previous_provider_instance_id': 'provider-old',
        'provider_instance_id': 'provider-new',
        'model': 'glm-5.2-exact',
        'reason': 'provider_rate_limit',
        'route_revision': 5,
        'created_at': '2026-07-15T10:00:00Z',
      },
    });
    store.apply(live!);

    expect(store.currentMessages, hasLength(1));
    expect(store.currentMessages.single.id, 'route_session-1_5');
  });

  test('pending steer lifecycle is revision ordered and reuses one user bubble', () async {
    socket.eventRouter.routeEvent(
      _envelope('session.pending_steer_changed', {
        'session_id': 'session-1',
        'request_id': 'raw-1',
        'run_id': 'run-1',
        'generation': 3,
        'text': 'follow up',
        'received_at': '2026-07-15T10:00:00Z',
        'state': 'pending',
        'revision': 2,
      }),
    );
    socket.eventRouter.routeEvent(
      _envelope('session.pending_steer_changed', {
        'session_id': 'session-1',
        'request_id': 'raw-1',
        'run_id': 'run-1',
        'generation': 3,
        'text': 'stale text',
        'received_at': '2026-07-15T10:00:00Z',
        'state': 'pending',
        'revision': 1,
      }),
    );
    await Future<void>.delayed(Duration.zero);

    expect(store.currentMessages, hasLength(1));
    expect(store.currentMessages.single.id, 'user_raw-1');
    expect(store.currentMessages.single.text, 'follow up');
    expect(store.currentMessages.single.metadata?['pending_steer_state'], 'pending');

    socket.eventRouter.routeEvent(
      _envelope('session.pending_steer_changed', {
        'session_id': 'session-1',
        'request_id': 'raw-1',
        'run_id': 'run-1',
        'generation': 3,
        'text': 'follow up',
        'received_at': '2026-07-15T10:00:00Z',
        'state': 'delivered',
        'revision': 3,
      }),
    );
    await Future<void>.delayed(Duration.zero);

    expect(store.currentMessages, hasLength(1));
    expect(store.currentMessages.single.metadata?['pending_steer_state'], 'delivered');
  });

  test('hydrated delivered steer waits for its older history page', () async {
    store.setHistory(
      [
        CanonicalEvent(
          id: 'tail-final',
          kind: EventKind.finalAnswer,
          text: 'tail',
          timestamp: DateTime.utc(2026, 7, 15, 10, 1),
          sessionId: 'session-1',
        ),
      ],
      hasMore: true,
      nextCursor: 'older-page',
    );
    socket.eventRouter.routeEvent(
      _envelope('session.pending_steer_changed', {
        'session_id': 'session-1',
        'request_id': 'steer-older-page',
        'run_id': 'run-1',
        'generation': 1,
        'text': 'older steer',
        'received_at': '2026-07-15T10:00:00Z',
        'state': 'delivered',
        'revision': 2,
        'message_id': 'steer-message-older',
        'turn_id': 'turn-1',
        'anchor_message_id': 'anchor-older',
        'history_revision': 8,
      }),
    );
    await Future<void>.delayed(Duration.zero);

    expect(store.currentMessages.map((event) => event.id), ['tail-final']);

    final changed = store.prependHistory(
      [
        CanonicalEvent(
          id: 'history-steer-older',
          kind: EventKind.userMessage,
          text: 'older steer',
          timestamp: DateTime.utc(2026, 7, 15, 10),
          sessionId: 'session-1',
          runId: 'run-1',
          metadata: const {
            'request_id': 'steer-older-page',
            'message_id': 'steer-message-older',
            'turn_id': 'turn-1',
            'input_kind': 'steer',
          },
        ),
      ],
      hasMore: false,
      nextCursor: null,
      requestedCursor: 'older-page',
    );

    expect(changed, isTrue);
    expect(store.currentMessages.map((event) => event.id), [
      'history-steer-older',
      'tail-final',
    ]);
    expect(
      store.currentMessages.first.metadata?['pending_steer_state'],
      'delivered',
    );
  });

  test('pending steer follows live activity then settles after its durable anchor', () async {
    socket.eventRouter.routeEvent(
      _envelope('session.pending_steer_changed', {
        'session_id': 'session-1',
        'request_id': 'steer-order',
        'run_id': 'run-1',
        'generation': 1,
        'text': 'change direction',
        'received_at': '2026-07-15T10:00:00Z',
        'state': 'pending',
        'revision': 1,
      }),
    );
    for (final toolId in ['tool-1', 'tool-2']) {
      socket.eventRouter.routeEvent(
        _envelope('tool_use', {
          'tool': 'shell_execute',
          'input': toolId,
          'session_id': 'session-1',
          'run_id': 'run-1',
          'turn_id': 'turn-1',
          'model_step_id': 'step-1',
          'tool_call_id': toolId,
        }),
      );
    }
    await Future<void>.delayed(Duration.zero);
    expect(store.currentMessages.last.requestId, 'steer-order');

    final delivered = _envelope('session.pending_steer_changed', {
      'session_id': 'session-1',
      'request_id': 'steer-order',
      'run_id': 'run-1',
      'generation': 1,
      'text': 'change direction',
      'received_at': '2026-07-15T10:00:00Z',
      'state': 'delivered',
      'revision': 2,
      'message_id': 'steer-message-1',
      'turn_id': 'turn-1',
      'anchor_tool_call_id': 'tool-1',
      'history_revision': 9,
    });
    socket.eventRouter.routeEvent(delivered);
    socket.eventRouter.routeEvent(delivered);
    await Future<void>.delayed(Duration.zero);

    expect(
      store.currentMessages.map((event) => event.id),
      ['tool_tool-1', 'user_steer-order', 'tool_tool-2'],
    );
    final steer = store.currentMessages[1];
    expect(steer.messageId, 'steer-message-1');
    expect(steer.turnId, 'turn-1');
    expect(steer.metadata?['history_revision'], 9);
    expect(
      store.currentMessages.where((event) => event.requestId == 'steer-order'),
      hasLength(1),
    );
  });

  test('delivered steers sharing one anchor preserve receive order', () async {
    socket.eventRouter.routeEvent(
      _envelope('tool_use', {
        'tool': 'shell_execute',
        'session_id': 'session-1',
        'run_id': 'run-1',
        'turn_id': 'turn-1',
        'model_step_id': 'step-1',
        'tool_call_id': 'tool-shared',
      }),
    );
    for (final entry in [
      ('steer-first', 'first', '2026-07-15T10:00:00Z'),
      ('steer-second', 'second', '2026-07-15T10:00:01Z'),
    ]) {
      socket.eventRouter.routeEvent(
        _envelope('session.pending_steer_changed', {
          'session_id': 'session-1',
          'request_id': entry.$1,
          'run_id': 'run-1',
          'generation': 1,
          'text': entry.$2,
          'received_at': entry.$3,
          'state': 'pending',
          'revision': 1,
        }),
      );
    }
    for (final entry in [
      ('steer-first', 'first', '2026-07-15T10:00:00Z', 'message-first'),
      ('steer-second', 'second', '2026-07-15T10:00:01Z', 'message-second'),
    ]) {
      socket.eventRouter.routeEvent(
        _envelope('session.pending_steer_changed', {
          'session_id': 'session-1',
          'request_id': entry.$1,
          'run_id': 'run-1',
          'generation': 1,
          'text': entry.$2,
          'received_at': entry.$3,
          'state': 'delivered',
          'revision': 2,
          'message_id': entry.$4,
          'turn_id': 'turn-1',
          'anchor_tool_call_id': 'tool-shared',
          'history_revision': 10,
        }),
      );
    }
    socket.eventRouter.routeEvent(
      _envelope('final_answer', {
        'session_id': 'session-1',
        'run_id': 'run-1',
        'turn_id': 'turn-1',
        'model_step_id': 'step-2',
        'content': 'done',
      }),
    );
    await Future<void>.delayed(Duration.zero);

    expect(
      store.currentMessages.map((event) => event.requestId ?? event.id),
      ['tool_tool-shared', 'steer-first', 'steer-second', 'answer_step-2'],
    );
  });

  test('delivered steer preserves order when a newer anchor is not loaded', () async {
    Map<String, dynamic> steerPayload({
      required int revision,
      required String anchorToolCallId,
    }) => {
      'session_id': 'session-1',
      'request_id': 'steer-missing-anchor',
      'run_id': 'run-1',
      'generation': 1,
      'text': 'stay anchored',
      'received_at': '2026-07-15T10:00:00Z',
      'state': revision == 1 ? 'pending' : 'delivered',
      'revision': revision,
      if (revision > 1) ...{
        'message_id': 'steer-message-missing-anchor',
        'turn_id': 'turn-1',
        'anchor_tool_call_id': anchorToolCallId,
        'history_revision': revision + 7,
      },
    };

    socket.eventRouter.routeEvent(
      _envelope(
        'session.pending_steer_changed',
        steerPayload(revision: 1, anchorToolCallId: 'tool-1'),
      ),
    );
    socket.eventRouter.routeEvent(
      _envelope('tool_use', {
        'tool': 'shell_execute',
        'session_id': 'session-1',
        'run_id': 'run-1',
        'turn_id': 'turn-1',
        'model_step_id': 'step-1',
        'tool_call_id': 'tool-1',
      }),
    );
    socket.eventRouter.routeEvent(
      _envelope(
        'session.pending_steer_changed',
        steerPayload(revision: 2, anchorToolCallId: 'tool-1'),
      ),
    );
    socket.eventRouter.routeEvent(
      _envelope('tool_use', {
        'tool': 'shell_execute',
        'session_id': 'session-1',
        'run_id': 'run-1',
        'turn_id': 'turn-1',
        'model_step_id': 'step-1',
        'tool_call_id': 'tool-2',
      }),
    );
    socket.eventRouter.routeEvent(
      _envelope(
        'session.pending_steer_changed',
        steerPayload(revision: 3, anchorToolCallId: 'tool-not-loaded'),
      ),
    );
    await Future<void>.delayed(Duration.zero);

    expect(
      store.currentMessages.map((event) => event.id),
      [
        'tool_tool-1',
        'user_steer-missing-anchor',
        'tool_tool-2',
      ],
    );
  });

  test('cancelled pending steer is removed only by authoritative lifecycle', () async {
    for (final state in ['pending', 'cancelled']) {
      socket.eventRouter.routeEvent(
        _envelope('session.pending_steer_changed', {
          'session_id': 'session-1',
          'request_id': 'raw-cancel',
          'run_id': 'run-1',
          'generation': 1,
          'text': 'remove me',
          'received_at': '2026-07-15T10:00:00Z',
          'state': state,
          'revision': state == 'pending' ? 1 : 2,
        }),
      );
      await Future<void>.delayed(Duration.zero);
      expect(store.currentMessages.isEmpty, state == 'cancelled');
    }
  });

  test('queued delete result consumes daemon outcome and removes the row', () async {
    store.setQueuedMessages([
      CanonicalEvent(
        id: 'user-queued-delete',
        kind: EventKind.userMessage,
        text: 'remove me',
        timestamp: DateTime.utc(2026, 9, 1),
        sessionId: 'session-1',
        metadata: const {
          'request_id': 'queued-delete-request',
          'queued': true,
        },
      ),
    ]);

    socket.eventRouter.routeEvent(
      _envelope('session.queued_message_delete_result', {
        'session_id': 'session-1',
        'target_request_id': 'queued-delete-request',
        'outcome': 'deleted',
      }),
    );
    await Future<void>.delayed(Duration.zero);

    expect(store.currentQueuedMessages, isEmpty);
  });

  test('queue-to-steer terminal rejection restores controls without hiding the row', () async {
    store.setQueuedMessages([
      CanonicalEvent(
        id: 'queued-steer-row',
        kind: EventKind.userMessage,
        text: 'keep me queued',
        timestamp: DateTime.utc(2026, 9, 1),
        sessionId: 'session-1',
        metadata: const {'request_id': 'queued-steer', 'queued': true},
      ),
    ]);

    socket.eventRouter.routeEvent(
      _envelope('session.queued_message_steer_result', {
        'session_id': 'session-1',
        'target_request_id': 'queued-steer',
        'command_request_id': 'promote-command',
        'outcome': 'stale_owner',
      }),
    );
    await Future<void>.delayed(Duration.zero);

    expect(store.currentQueuedMessages, hasLength(1));
    expect(
      store.currentQueuedMessages.single.metadata?['queue_mutation_outcome'],
      'stale_owner',
    );
  });

  test('background pending steer lifecycle never leaks into the active conversation', () async {
    socket.eventRouter.routeEvent(
      _envelope('session.pending_steer_changed', {
        'session_id': 'session-1',
        'request_id': 'background-steer',
        'run_id': 'run-1',
        'generation': 1,
        'text': 'belongs to the first session',
        'received_at': '2026-07-15T10:00:00Z',
        'state': 'pending',
        'revision': 1,
      }),
    );
    await Future<void>.delayed(Duration.zero);
    expect(store.currentMessages.single.id, 'user_background-steer');

    store.activateSession('session-2');
    socket.eventRouter.routeEvent(
      _envelope('session.pending_steer_changed', {
        'session_id': 'session-1',
        'request_id': 'background-steer',
        'run_id': 'run-1',
        'generation': 1,
        'text': 'belongs to the first session',
        'received_at': '2026-07-15T10:00:00Z',
        'state': 'delivered',
        'revision': 2,
      }),
    );
    socket.eventRouter.routeEvent(
      _envelope('session.pending_steer_cancel_result', {
        'session_id': 'session-1',
        'target_request_id': 'background-steer',
        'outcome': 'already_delivered',
      }),
    );
    await Future<void>.delayed(Duration.zero);

    expect(store.currentMessages, isEmpty);
    expect(
      store.snapshot.pendingSteers['session-1']?['background-steer']?.state,
      PendingSteerState.delivered,
    );
  });

  test('tool_result cancelled closes running tool without spinner state', () async {
    socket.eventRouter.routeEvent(
      _envelope('tool_use', {
        'tool': 'shell_execute',
        'input': '{"command":"sleep 30"}',
        'session_id': 'session-1',
        'run_id': 'run-cancel',
        'model_step_id': 'step-1',
        'tool_call_id': 'tool-cancel-1',
      }),
    );
    socket.eventRouter.routeEvent(
      _envelope('tool_result', {
        'tool': 'shell_execute',
        'output': 'Command cancelled by user.',
        'status': 'cancelled',
        'isError': true,
        'session_id': 'session-1',
        'run_id': 'run-cancel',
        'model_step_id': 'step-1',
        'tool_call_id': 'tool-cancel-1',
      }),
    );
    await Future<void>.delayed(Duration.zero);

    final tool = store.currentMessages.singleWhere(
      (event) => event.kind == EventKind.toolCall,
    );
    expect(tool.status, EventStatus.cancelled);
    expect(tool.toolOutput, 'Command cancelled by user.');
  });

  test('stopped cancels running tools for the same run as defensive fallback', () async {
    socket.eventRouter.routeEvent(
      _envelope('tool_use', {
        'tool': 'shell_execute',
        'input': '{"command":"sleep 30"}',
        'session_id': 'session-1',
        'run_id': 'run-stop',
        'model_step_id': 'step-1',
        'tool_call_id': 'tool-stop-1',
      }),
    );
    socket.eventRouter.routeEvent(
      _envelope('stopped', {
        'session_id': 'session-1',
        'run_id': 'run-stop',
        'model_step_id': 'step-1',
      }),
    );
    await Future<void>.delayed(Duration.zero);

    final tool = store.currentMessages.singleWhere(
      (event) => event.kind == EventKind.toolCall,
    );
    expect(tool.status, EventStatus.cancelled);
    expect(tool.toolOutput, 'Command cancelled by user.');
  });

  test('stopped fallback leaves running tools from another run untouched', () async {
    for (final entry in [('run-stop', 'tool-stop'), ('run-other', 'tool-other')]) {
      socket.eventRouter.routeEvent(
        _envelope('tool_use', {
          'tool': 'shell_execute',
          'input': '{"command":"sleep 30"}',
          'session_id': 'session-1',
          'run_id': entry.$1,
          'model_step_id': 'step-${entry.$2}',
          'tool_call_id': entry.$2,
        }),
      );
    }
    socket.eventRouter.routeEvent(
      _envelope('stopped', {
        'session_id': 'session-1',
        'run_id': 'run-stop',
        'model_step_id': 'step-tool-stop',
      }),
    );
    await Future<void>.delayed(Duration.zero);

    expect(
      store.currentMessages.singleWhere((event) => event.toolCallId == 'tool-stop').status,
      EventStatus.cancelled,
    );
    expect(
      store.currentMessages.singleWhere((event) => event.toolCallId == 'tool-other').status,
      EventStatus.running,
    );
  });

  test('authoritative cancellation enriches fallback and blocks late timeout', () async {
    socket.eventRouter.routeEvent(
      _envelope('tool_use', {
        'tool': 'shell_execute',
        'input': '{"command":"sleep 30"}',
        'session_id': 'session-1',
        'run_id': 'run-stop',
        'model_step_id': 'step-1',
        'tool_call_id': 'tool-stop',
      }),
    );
    socket.eventRouter.routeEvent(
      _envelope('stopped', {
        'session_id': 'session-1',
        'run_id': 'run-stop',
        'model_step_id': 'step-1',
      }),
    );
    socket.eventRouter.routeEvent(
      _envelope('tool_result', {
        'tool': 'shell_execute',
        'output': 'Command cancelled by user.',
        'status': 'cancelled',
        'session_id': 'session-1',
        'run_id': 'run-stop',
        'model_step_id': 'step-1',
        'tool_call_id': 'tool-stop',
        'generation': 5,
        'revision': 50,
        'reason': 'user_stop',
        'terminal_at': '2026-08-29T00:00:01Z',
      }),
    );
    socket.eventRouter.routeEvent(
      _envelope('tool_result', {
        'tool': 'shell_execute',
        'output': 'Command timed out.',
        'status': 'error',
        'session_id': 'session-1',
        'run_id': 'run-stop',
        'model_step_id': 'step-1',
        'tool_call_id': 'tool-stop',
      }),
    );
    await Future<void>.delayed(Duration.zero);

    final tool = store.currentMessages.single;
    expect(tool.status, EventStatus.cancelled);
    expect(tool.toolOutput, 'Command cancelled by user.');
    expect(tool.generation, 5);
    expect(tool.revision, 50);
    expect(tool.metadata, containsPair('reason', 'user_stop'));
  });

  // F1 (Task 125 round 2): a turn that is refused before it starts is never
  // persisted by the daemon, so the conversation's own history can never carry
  // its answer. The refusal must stay visible instead of disappearing the next
  // time the conversation swaps in authoritative history.
  group('typed refusal visibility', () {
    const refusalRequestId = 'request-refused';

    void emitRefusal() {
      socket.eventRouter.routeEvent(
        _envelope('final_answer', {
          'content': 'Error: Bad state: Workspace folder is unavailable.',
          'status': 'done',
          'session_id': 'session-1',
          'request_id': refusalRequestId,
          'run_id': 'run-refused',
          'error_code': 'turn_failed',
        }),
      );
    }

    test('a typed refusal keeps its code and survives an empty history swap', () async {
      emitRefusal();
      await Future<void>.delayed(Duration.zero);

      expect(store.currentMessages.single.kind, EventKind.finalAnswer);
      expect(store.currentMessages.single.metadata, containsPair('error_code', 'turn_failed'));

      // The daemon persisted nothing for this turn: the authoritative history
      // of the session is empty.
      store.setHistory(const []);

      expect(
        store.currentMessages,
        hasLength(1),
        reason: 'the refused turn is the user’s only record of the send',
      );
      expect(
        store.currentMessages.single.text,
        'Error: Bad state: Workspace folder is unavailable.',
      );
    });

    test('an accepted user message after the refusal drops the retained turn', () async {
      emitRefusal();
      await Future<void>.delayed(Duration.zero);

      socket.eventRouter.routeEvent(
        _envelope('user_message', {
          'content': 'Reply with exactly: G2-S1-MSG2',
          'status': 'done',
          'session_id': 'session-1',
          'request_id': 'request-follow-up',
          'message_id': 'message-2',
          'turn_id': 'turn-2',
          'input_kind': 'root_turn',
          'replay_eligible': true,
        }),
      );
      await Future<void>.delayed(Duration.zero);

      store.setHistory(const []);

      expect(
        store.currentMessages.where((event) => event.kind == EventKind.finalAnswer),
        isEmpty,
        reason: 'the conversation moved on, so the refusal is superseded',
      );
    });
  });

  group('pending steer send-now reconciliation', () {
    Map<String, dynamic> pendingChanged({
      required String state,
      required int revision,
      String requestId = 'steer-1',
      String messageId = 'message-1',
      String turnId = 'turn-promoted',
      String? deliveryMode,
      int? historyRevision,
    }) => _envelope('session.pending_steer_changed', {
      'session_id': 'session-1',
      'request_id': requestId,
      'run_id': 'run-1',
      'generation': 3,
      'text': 'move now',
      'received_at': '2026-07-15T10:00:00Z',
      'state': state,
      'revision': revision,
      'message_id': messageId,
      'turn_id': turnId,
      if (deliveryMode != null) 'delivery_mode': deliveryMode,
      if (historyRevision != null) 'history_revision': historyRevision,
    });

    Map<String, dynamic> rootUserRow({
      int? historyRevision,
      String content = 'move now',
      String requestId = 'steer-1',
      String messageId = 'message-1',
      String turnId = 'turn-promoted',
    }) => _envelope('user_message', {
      'content': content,
      'status': 'done',
      'session_id': 'session-1',
      'request_id': requestId,
      'message_id': messageId,
      'turn_id': turnId,
      'input_kind': 'root_turn',
      'history_status': 'active',
      'replay_eligible': true,
      if (historyRevision != null) 'history_revision': historyRevision,
    });

    Map<String, dynamic> resultEvent({
      required String outcome,
      String requestId = 'command-1',
      String targetMessageId = 'message-1',
      List<Map<String, dynamic>>? promoted,
      Map<String, dynamic>? error,
    }) => _envelope('session.pending_steer_send_now_result', {
      'request_id': requestId,
      'session_id': 'session-1',
      'target_message_id': targetMessageId,
      'outcome': outcome,
      'stopped_tool_call_ids': const <String>[],
      'promoted':
          promoted ??
          (outcome == 'promoted'
              ? const <Map<String, dynamic>>[
                  {
                    'message_id': 'message-1',
                    'turn_id': 'turn-promoted',
                    'request_id': 'steer-1',
                    'role': 'user',
                    'input_kind': 'root_turn',
                    'replay_eligible': true,
                  },
                ]
              : const <Map<String, dynamic>>[]),
      if (error != null) 'error': error,
    });

    Future<void> routePromotedTwoTurnTimeline() async {
      socket.eventRouter.routeEvent(
        pendingChanged(
          state: 'pending',
          revision: 1,
          requestId: 'steer-1',
          messageId: 'message-1',
          turnId: 'turn-1',
        ),
      );
      socket.eventRouter.routeEvent(
        pendingChanged(
          state: 'pending',
          revision: 1,
          requestId: 'steer-2',
          messageId: 'message-2',
          turnId: 'turn-2',
        ),
      );
      await Future<void>.delayed(Duration.zero);

      socket.eventRouter.routeEvent(
        pendingChanged(
          state: 'delivered',
          revision: 2,
          requestId: 'steer-1',
          messageId: 'message-1',
          turnId: 'turn-1',
          deliveryMode: 'user_row',
        ),
      );
      socket.eventRouter.routeEvent(
        pendingChanged(
          state: 'delivered',
          revision: 2,
          requestId: 'steer-2',
          messageId: 'message-2',
          turnId: 'turn-2',
          deliveryMode: 'user_row',
        ),
      );
      await Future<void>.delayed(Duration.zero);

      socket.eventRouter.routeEvent(
        rootUserRow(
          content: 'STEER-U1',
          requestId: 'steer-1',
          messageId: 'message-1',
          turnId: 'turn-1',
        ),
      );
      socket.eventRouter.routeEvent(
        rootUserRow(
          content: 'STEER-U2',
          requestId: 'steer-2',
          messageId: 'message-2',
          turnId: 'turn-2',
        ),
      );
      await Future<void>.delayed(Duration.zero);

      socket.eventRouter.routeEvent(
        resultEvent(
          outcome: 'promoted',
          targetMessageId: 'message-1',
          promoted: const <Map<String, dynamic>>[
            {
              'message_id': 'message-1',
              'turn_id': 'turn-1',
              'request_id': 'steer-1',
              'role': 'user',
              'input_kind': 'root_turn',
              'replay_eligible': true,
            },
            {
              'message_id': 'message-2',
              'turn_id': 'turn-2',
              'request_id': 'steer-2',
              'role': 'user',
              'input_kind': 'root_turn',
              'replay_eligible': true,
            },
          ],
        ),
      );
      await Future<void>.delayed(Duration.zero);

      socket.eventRouter.routeEvent(
        _envelope('final_answer', {
          'content': 'STEER-U1-ACK',
          'session_id': 'session-1',
          'run_id': 'run-1',
          'turn_id': 'turn-1',
          'model_step_id': 'step-1',
          'status': 'done',
        }),
      );
      socket.eventRouter.routeEvent(
        _envelope('final_answer', {
          'content': 'STEER-U2-ACK',
          'session_id': 'session-1',
          'run_id': 'run-2',
          'turn_id': 'turn-2',
          'model_step_id': 'step-2',
          'status': 'done',
        }),
      );
      await Future<void>.delayed(Duration.zero);
    }

    test('promoted roots and their answers stay grouped per root live', () async {
      await routePromotedTwoTurnTimeline();

      expect(
        store.currentMessages.map((event) => event.text).toList(),
        ['STEER-U1', 'STEER-U1-ACK', 'STEER-U2', 'STEER-U2-ACK'],
      );
    });

    test('accepted replay on the latest promoted root keeps the earlier turn answer', () async {
      await routePromotedTwoTurnTimeline();

      socket.eventRouter.routeEvent(
        _envelope('session.turn_replay_result', {
          'session_id': 'session-1',
          'target_request_id': 'steer-2',
          'target_message_id': 'message-2',
          'target_turn_id': 'turn-2',
          'replacement_message_id': 'replacement-message',
          'replacement_turn_id': 'replacement-turn',
          'history_revision': 9,
          'outcome': 'accepted',
        }),
      );
      await Future<void>.delayed(Duration.zero);

      expect(
        store.currentMessages.map((event) => event.text).toList(),
        ['STEER-U1', 'STEER-U1-ACK'],
      );
      expect(replayHydrationRequests, isEmpty);
    });

    test('promotion keeps transient row until durable root arrives and preserves metadata', () async {
      socket.eventRouter.routeEvent(pendingChanged(state: 'pending', revision: 1));
      await Future<void>.delayed(Duration.zero);
      expect(store.currentMessages.single.id, 'user_steer-1');

      final results = <PendingSteerSendNowResult>[];
      final subscription = store.pendingSteerSendNowResults.listen(results.add);
      addTearDown(subscription.cancel);

      socket.eventRouter.routeEvent(
        pendingChanged(state: 'delivered', revision: 2, deliveryMode: 'user_row'),
      );
      await Future<void>.delayed(Duration.zero);
      expect(store.currentMessages, hasLength(1));
      expect(store.currentMessages.single.id, 'user_steer-1');
      expect(store.currentMessages.single.metadata?['pending_steer_state'], 'delivered');

      socket.eventRouter.routeEvent(rootUserRow());
      await Future<void>.delayed(Duration.zero);
      expect(store.currentMessages, hasLength(1));
      expect(store.currentMessages.single.inputKind, 'root_turn');
      expect(store.currentMessages.single.id, 'user_steer-1');

      socket.eventRouter.routeEvent(resultEvent(outcome: 'promoted'));
      await Future<void>.delayed(Duration.zero);

      expect(results.single.outcome, PendingSteerSendNowOutcome.promoted);
      expect(results.single.promoted.single.messageId, 'message-1');
      expect(store.currentMessages, hasLength(1));
      final row = store.currentMessages.single;
      expect(row.kind, EventKind.userMessage);
      expect(row.messageId, 'message-1');
      expect(row.turnId, 'turn-promoted');
      expect(row.inputKind, 'root_turn');
      expect(row.metadata?['replay_eligible'], isTrue);
      expect(row.isReplayableRootTurn, isTrue);

      // A late lifecycle replay must not overwrite the durable root row with
      // legacy steer metadata.
      socket.eventRouter.routeEvent(
        pendingChanged(state: 'delivered', revision: 3, deliveryMode: 'user_row'),
      );
      await Future<void>.delayed(Duration.zero);
      expect(store.currentMessages, hasLength(1));
      expect(store.currentMessages.single.inputKind, 'root_turn');
      expect(store.currentMessages.single.metadata?['replay_eligible'], isTrue);
    });

    test(
      'normal steer delivery keeps the canonical user row live without reload',
      () async {
        socket.eventRouter.routeEvent(
          pendingChanged(state: 'pending', revision: 1),
        );
        await Future<void>.delayed(Duration.zero);
        expect(store.currentMessages.single.id, 'user_steer-1');

        socket.eventRouter.routeEvent(
          pendingChanged(
            state: 'delivered',
            revision: 2,
            deliveryMode: 'user_row',
            historyRevision: 7,
          ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(store.currentMessages, hasLength(1));
        expect(store.currentMessages.single.id, 'user_steer-1');
        expect(store.currentMessages.single.metadata?['pending_steer_state'], 'delivered');

        socket.eventRouter.routeEvent(rootUserRow(historyRevision: 7));
        await Future<void>.delayed(Duration.zero);
        expect(store.currentMessages, hasLength(1));
        expect(store.currentMessages.single.inputKind, 'root_turn');
        expect(store.currentMessages.single.id, 'user_steer-1');
        final row = store.currentMessages.single;
        expect(row.kind, EventKind.userMessage);
        expect(row.text, 'move now');
        expect(row.id, 'user_steer-1');
        expect(row.requestId, 'steer-1');
        expect(row.messageId, 'message-1');
        expect(row.turnId, 'turn-promoted');
        expect(row.inputKind, 'root_turn');
        expect(row.metadata?['history_revision'], 7);
        expect(row.metadata?['replay_eligible'], isTrue);
        expect(row.isReplayableRootTurn, isTrue);

        socket.eventRouter.routeEvent(
          _envelope('final_answer', {
            'content': 'answered the steer',
            'session_id': 'session-1',
            'run_id': 'run-1',
          }),
        );
        await Future<void>.delayed(Duration.zero);
        expect(
          store.currentMessages.where((event) => event.kind == EventKind.userMessage).single.id,
          'user_steer-1',
        );
        expect(replayHydrationRequests, isEmpty);
      },
    );

    test('error and malformed results keep the pending row retryable', () async {
      socket.eventRouter.routeEvent(pendingChanged(state: 'pending', revision: 1));
      await Future<void>.delayed(Duration.zero);

      final results = <PendingSteerSendNowResult>[];
      final subscription = store.pendingSteerSendNowResults.listen(results.add);
      addTearDown(subscription.cancel);

      // An older client or a newer daemon outcome it does not know is ignored
      // without corrupting the current projection.
      socket.eventRouter.routeEvent(resultEvent(outcome: 'future_outcome'));
      await Future<void>.delayed(Duration.zero);
      expect(results, isEmpty);
      expect(store.currentMessages, hasLength(1));

      socket.eventRouter.routeEvent(
        resultEvent(
          outcome: 'error',
          error: const {
            'code': 'storage_unavailable',
            'message': 'Could not persist the transition.',
          },
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(results.single.outcome, PendingSteerSendNowOutcome.error);
      expect(results.single.errorCode, 'storage_unavailable');
      expect(store.currentMessages.single.metadata?['pending_steer_state'], 'pending');
      expect(store.currentMessages.single.id, 'user_steer-1');
    });

    test('no-op result settles the pending row without mutating anything else', () async {
      socket.eventRouter.routeEvent(pendingChanged(state: 'pending', revision: 1));
      await Future<void>.delayed(Duration.zero);

      socket.eventRouter.routeEvent(resultEvent(outcome: 'not_found'));
      await Future<void>.delayed(Duration.zero);

      expect(store.currentMessages, isEmpty);
    });
  });
}

Map<String, dynamic> _envelope(String event, Map<String, dynamic> payload) => {
  'device_id': 'agent-1',
  'event': event,
  'payload': payload,
};

Map<String, dynamic> _executionEnvelope(
  String sessionId, {
  required String state,
  required int revision,
}) => _envelope('session.execution_state_changed', {
  'session_id': sessionId,
  'state': state,
  'work_item_id': state == 'idle' ? null : 'work-$sessionId',
  'request_id': state == 'idle' ? null : 'request-$sessionId',
  'revision': revision,
  'updated_at': '2026-07-15T10:30:00Z',
});
