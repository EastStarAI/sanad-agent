import 'package:mockito/mockito.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/compaction/model_context_projection.dart';
import 'package:sanad_agent/evolution/models/session_history_page.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/session_query_handler.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
import 'package:test/test.dart';

import '../../interfaces_test.mocks.dart';

/// 639b: the history envelope is a metadata + page read.
///
/// The envelope previously hydrated the whole session (`getSession`) only to
/// read session metadata and the fork marker, then read the bounded page
/// separately. These tests count the full-history call and prove the envelope
/// is built without it while keeping fork, metadata, cursor/revision, and
/// missing-session parity.
void main() {
  late MockSessionManager sessions;
  late SessionQueryHandler handler;
  late SessionState session;
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository persisted;

  setUp(() async {
    await getIt.reset();
    SessionManager.resetForTesting();
    final now = DateTime.utc(2026, 12, 18, 10);
    session = SessionState(
      sessionId: 'session-1',
      model: 'gpt-4o',
      providerId: 'provider-1',
      title: 'History session',
      workspaceId: 'workspace-1',
      createdAt: now,
      updatedAt: now,
      lastUserMessageAt: now,
      historyRevision: 7,
      forkSequence: 1,
      parentSessionId: 'parent-session',
      forkedFromMessageId: 'm-parent-final',
      forkedFromTurnId: 'turn-parent',
      lineageId: 'lineage-1',
    );
    sessions = MockSessionManager();
    final sessionDb = MockSessionDB();
    when(sessions.db).thenReturn(sessionDb);
    when(
      sessionDb.findOriginatingToolCall(
        any,
        toolCallId: anyNamed('toolCallId'),
        turnId: anyNamed('turnId'),
      ),
    ).thenReturn(null);
    when(sessions.getSessionRecord(any)).thenAnswer((invocation) {
      final id = invocation.positionalArguments.first as String;
      return id == session.sessionId ? session : null;
    });
    when(sessions.getSession(any)).thenThrow(
      StateError('history envelope must not hydrate full history'),
    );
    when(sessions.getSessionMetadata(any)).thenAnswer((invocation) {
      final id = invocation.positionalArguments.first as String;
      return id == session.sessionId
          ? <String, dynamic>{
              'workspace_name': 'Workspace',
              'context_tokens': 123,
              'context_usage': const <String, dynamic>{
                'input_tokens': 120,
                'output_tokens': 5,
                'total_tokens': 125,
                'context_window_tokens': 128000,
                'model_id': 'gpt-4o',
              },
            }
          : null;
    });
    when(sessions.listSuspendedCheckpoints(status: anyNamed('status')))
        .thenReturn(const []);
    when(sessions.getInFlightSnapshot(any)).thenReturn(null);
    when(sessions.lastActiveForkCopiedRowId(any)).thenReturn(null);
    state = AgentStateDatabase.inMemory();
    SessionDB.fromState(state).saveSession(session);
    persisted = PersistedRuntimeStateRepository.fromState(state);
    persisted.executionState.enqueueWorkItem(
      workItemId: 'wi-session-1',
      sessionId: session.sessionId,
      requestId: 'req-turn-1',
      modelId: 'gpt-4o',
      state: SessionWorkState.running,
      continuationMetadata: const {
        'currently_executing_tools': ['tool-call-1'],
        'tool_started_at': {'tool-call-1': '2026-12-18T10:00:00.000Z'},
      },
    );
    persisted.pendingInputs.insertPending(
      sessionId: session.sessionId,
      requestId: 'req-steer-1',
      runId: 'run-steer-1',
      generation: 1,
      text: 'queued steer text',
      receivedAt: DateTime.utc(2026, 12, 18, 10, 1),
    );
    persisted.upsertNotice(
      sessionId: session.sessionId,
      requestId: 'req-turn-1',
      runId: 'run-turn-1',
      status: 'waiting',
      reason: 'upstream_rate_limit',
      severity: 'warning',
      title: 'Rate limit',
      message: 'Retrying automatically in 30s (attempt 1 of 3).',
      retryAttempt: 1,
      retryBudget: 3,
      resumeAt: DateTime.utc(2026, 12, 18, 10, 2).toIso8601String(),
      actions: const ['stop'],
    );
    when(
      sessions.getPersistedMessagePage(
        any,
        limit: anyNamed('limit'),
        cursor: anyNamed('cursor'),
        anchorRowId: anyNamed('anchorRowId'),
      ),
    ).thenAnswer((invocation) {
      final id = invocation.positionalArguments.first as String;
      if (id != session.sessionId) {
        return const SessionHistoryPage(
          messages: <PersistedMessage>[],
          hasMore: false,
          nextCursor: null,
          historyRevision: 0,
        );
      }
      final anchorRowId = invocation.namedArguments[#anchorRowId] as int?;
      final cursor = invocation.namedArguments[#cursor] as String?;
      final isTail = anchorRowId == null && cursor == null;
      return SessionHistoryPage(
        messages: [
          PersistedMessage(
            rowId: 10,
            message: Message(
              role: MessageRole.user,
              content: 'seed question',
              metadata: const {
                'message_id': 'm-u1',
                'turn_id': 'turn-1',
                'request_id': 'req-1',
                'input_kind': MessageHistoryIdentity.rootTurn,
              },
            ),
          ),
          PersistedMessage(
            rowId: 11,
            message: Message(
              role: MessageRole.assistant,
              content: 'seed answer',
              metadata: const {'message_id': 'm-a1', 'turn_id': 'turn-1'},
            ),
          ),
        ],
        hasMore: isTail,
        nextCursor: isTail ? 'cursor-1' : null,
        historyRevision: 7,
        displayedHistoryGeneration: 2,
      );
    });
    handler = SessionQueryHandler(
      sessionManager: sessions,
      bridge: _EnvelopeBridge(),
      persistedState: persisted,
    );
  });

  tearDown(() async {
    await getIt.reset();
    SessionManager.resetForTesting();
    state.dispose();
  });

  Map<String, dynamic> history(
    String sessionId, {
    Map<String, dynamic> payload = const {},
  }) {
    final envelope = handler.buildHistoryEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.getSessionHistory,
        sessionId: sessionId,
        payload: {'request_id': 'history-1', ...payload},
      ),
    );
    return Map<String, dynamic>.from(envelope['payload'] as Map);
  }

  test('fork metadata and session fields come from the record, not history',
      () {
    final payload = history(session.sessionId);
    expect(payload['fork_sequence'], 1);
    expect(payload['parent_session_id'], 'parent-session');
    expect(payload['forked_from_message_id'], 'm-parent-final');
    expect(payload['forked_from_turn_id'], 'turn-parent');
    expect(payload['lineage_id'], 'lineage-1');
    expect(payload['title'], 'History session');
    expect(payload['history_revision'], 7);
    expect(payload['displayed_history_generation'], 2);
    expect(payload['workspace_name'], 'Workspace');
    final contextUsage = Map<String, dynamic>.from(
      payload['context_usage'] as Map,
    );
    expect(contextUsage['input_tokens'], 120);
    expect(contextUsage['total_tokens'], 125);
    expect(contextUsage['context_window_tokens'], 128000);
    final snapshot = Map<String, dynamic>.from(
      payload['execution_snapshot'] as Map,
    );
    expect(snapshot['state'], 'running');
    expect(snapshot['work_item_id'], 'wi-session-1');
    final steers = (payload['pending_steers'] as List)
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList();
    expect(steers.single['request_id'], 'req-steer-1');
    final notice = Map<String, dynamic>.from(
      payload['runtime_notice'] as Map,
    );
    expect(notice['status'], 'waiting');
    expect(notice['retry_attempt'], 1);
    final rows = (payload['messages'] as List)
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList();
    final forkRows = rows
        .where((row) => row['type'] == CanonicalEventTypes.sessionForked)
        .toList();
    expect(forkRows, hasLength(1));
    expect(forkRows.single['event_id'], 'fork_session-1');
    expect(
      forkRows.single['metadata']['lineage_id'],
      'lineage-1',
    );
    verifyNever(sessions.getSession(any));
  });

  test('cursor and revision travel through the page read', () {
    final cursor = SessionHistoryCursor(
      sessionId: session.sessionId,
      beforeRowId: 11,
      historyRevision: 7,
      boundaryFingerprint: '0' * 32,
    ).encode();
    final older = history(
      session.sessionId,
      payload: {'cursor': cursor, 'limit': 2},
    );
    expect(older['next_cursor'], isNull);
    expect(older['history_revision'], 7);
    expect(older['page_kind'], 'older');
    expect(older['context_usage'], isNull);
    expect(older['execution_snapshot'], isNull);
    expect(older['pending_steers'], isNull);
    expect(older['runtime_notice'], isNull);
    expect(older.containsKey('pending_permission_request_ids'), isFalse);
    verify(
      sessions.getPersistedMessagePage(
        session.sessionId,
        limit: 2,
        cursor: cursor,
        anchorRowId: null,
      ),
    ).called(1);
    verifyNever(sessions.getSession(any));
  });

  test(
    'explicit persisted context reports the metadata map, never a row-derived value',
    () {
      when(sessions.getPersistedMessagePage(
        any,
        limit: anyNamed('limit'),
        cursor: anyNamed('cursor'),
        anchorRowId: anyNamed('anchorRowId'),
      )).thenAnswer((invocation) {
        return SessionHistoryPage(
          messages: [
            PersistedMessage(
              rowId: 12,
              message: Message(
                role: MessageRole.assistant,
                content: 'row-derived answer',
                metadata: const {
                  'message_id': 'm-a2',
                  'turn_id': 'turn-2',
                  'context_usage': {
                    'input_tokens': 999,
                    'context_window_tokens': 1000,
                  },
                },
              ),
            ),
          ],
          hasMore: false,
          nextCursor: null,
          historyRevision: 7,
        );
      });

      final plain = history(session.sessionId, payload: {'limit': 1});
      expect((plain['context_usage'] as Map)['input_tokens'], 120);

      final persisted = history(
        session.sessionId,
        payload: {'limit': 1, 'include_persisted_context': true},
      );
      final persistedUsage = Map<String, dynamic>.from(
        persisted['context_usage'] as Map,
      );
      expect(persistedUsage['input_tokens'], 120);
      expect(persistedUsage['total_tokens'], 125);
      expect(persisted['context_usage_source'], 'persisted_metadata');
      final metadata = Map<String, dynamic>.from(
        persisted['metadata'] as Map,
      );
      expect(
        (metadata['context_usage'] as Map)['input_tokens'],
        120,
        reason: 'the session metadata override must carry the persisted map',
      );
    },
  );

  test(
    'explicit persisted context omits the value when metadata has none',
    () {
      when(sessions.getSessionMetadata(any)).thenReturn(
        const <String, dynamic>{'workspace_name': 'Workspace'},
      );
      final persisted = history(
        session.sessionId,
        payload: {'limit': 1, 'include_persisted_context': true},
      );
      expect(persisted.containsKey('context_usage'), isFalse);
      expect(persisted.containsKey('context_usage_source'), isFalse);
    },
  );

  test('missing session still answers an empty tail without hydration', () {
    final payload = history('missing-session');
    expect(payload['messages'], isEmpty);
    expect(payload['history_revision'], 0);
    expect(payload['has_more'], isFalse);
    expect(payload['page_kind'], 'tail');
    expect(payload['pending_permission_request_ids'], isEmpty);
    verifyNever(sessions.getSession(any));
  });

  test('tail history carries complete deduplicated pending_permission_request_ids', () {
    final now = DateTime.utc(2026, 12, 23, 3);
    when(sessions.listSuspendedCheckpoints(status: 'awaiting_permission'))
        .thenReturn([
          SuspendedCheckpoint(
            checkpointId: 'cp-1',
            sessionId: session.sessionId,
            requestId: 'req-b',
            toolCallId: 'call-b',
            toolName: 'read_file',
            status: 'awaiting_permission',
            toolArguments: const {},
            permissionPayload: const {'request_id': 'req-b', 'tool_name': 'read_file'},
            createdAt: now,
            updatedAt: now,
          ),
          SuspendedCheckpoint(
            checkpointId: 'cp-dup',
            sessionId: session.sessionId,
            requestId: 'req-b',
            toolCallId: 'call-b2',
            toolName: 'read_file',
            status: 'awaiting_permission',
            toolArguments: const {},
            permissionPayload: const {'request_id': 'req-b', 'tool_name': 'read_file'},
            createdAt: now,
            updatedAt: now,
          ),
          SuspendedCheckpoint(
            checkpointId: 'cp-other',
            sessionId: 'other-session',
            requestId: 'req-other',
            toolCallId: 'call-other',
            toolName: 'read_file',
            status: 'awaiting_permission',
            toolArguments: const {},
            permissionPayload: const {'request_id': 'req-other', 'tool_name': 'read_file'},
            createdAt: now,
            updatedAt: now,
          ),
          SuspendedCheckpoint(
            checkpointId: 'cp-c',
            sessionId: session.sessionId,
            requestId: 'req-c',
            toolCallId: 'call-c',
            toolName: 'shell_execute',
            status: 'awaiting_permission',
            toolArguments: const {},
            permissionPayload: const {'request_id': 'req-c', 'tool_name': 'shell_execute'},
            createdAt: now,
            updatedAt: now,
          ),
        ]);

    final payload = history(session.sessionId);
    expect(payload['pending_permission_request_ids'], ['req-b', 'req-c']);
    expect((payload['pending_permission_request'] as Map)['request_id'], 'req-b');
    final requests = (payload['pending_permission_requests'] as List)
        .cast<Map<String, dynamic>>();
    expect(requests.map((request) => request['request_id']), ['req-b', 'req-c']);
    expect(requests.last['tool_name'], 'shell_execute');
  });
}

class _EnvelopeBridge extends SanadProtocolBridge {
  @override
  Map<String, dynamic> buildAgentEventEnvelope(CanonicalEvent canonicalEvent) {
    return {
      'event': canonicalEvent.type,
      'payload': canonicalEvent.payload,
      'session_id': canonicalEvent.sessionId,
    };
  }
}
