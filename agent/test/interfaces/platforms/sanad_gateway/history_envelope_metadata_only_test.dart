import 'package:mockito/mockito.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/compaction/model_context_projection.dart';
import 'package:sanad_agent/evolution/models/session_history_page.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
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
          ? <String, dynamic>{'workspace_name': 'Workspace', 'context_tokens': 123}
          : null;
    });
    when(sessions.listSuspendedCheckpoints(status: anyNamed('status')))
        .thenReturn(const []);
    when(sessions.getInFlightSnapshot(any)).thenReturn(null);
    when(sessions.lastActiveForkCopiedRowId(any)).thenReturn(null);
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
    );
  });

  tearDown(() async {
    await getIt.reset();
    SessionManager.resetForTesting();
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

  test('missing session still answers an empty tail without hydration', () {
    final payload = history('missing-session');
    expect(payload['messages'], isEmpty);
    expect(payload['history_revision'], 0);
    expect(payload['has_more'], isFalse);
    expect(payload['page_kind'], 'tail');
    verifyNever(sessions.getSession(any));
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
