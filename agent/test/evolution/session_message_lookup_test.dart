import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/session_message_lookup.dart';
import 'package:test/test.dart';

void main() {
  const sessionId = 'lookup-session';
  late AgentStateDatabase state;
  late SessionMessageLookup lookup;

  setUp(() {
    state = AgentStateDatabase.inMemory();
    lookup = SessionMessageLookup(state);
    state.db.execute(
      '''
      INSERT INTO sessions (session_id, model, created_at, updated_at)
      VALUES (?, ?, ?, ?)
      ''',
      [sessionId, 'model', '2026-09-14', '2026-09-14'],
    );
  });

  tearDown(() => state.dispose());

  void insert(
    Message message, {
    String? requestId,
    String? runId,
    String? turnId,
  }) {
    MessageHistoryIdentity.persist(state.db, sessionId, message);
    final id = MessageHistoryIdentity.read(message).messageId;
    state.db.execute(
      '''
      UPDATE messages SET request_id = ?, run_id = ?, turn_id = ?
      WHERE session_id = ? AND message_id = ?
      ''',
      [requestId, runId, turnId, sessionId, id],
    );
  }

  test('column identity wins over a newer legacy JSON row', () {
    insert(
      Message(
        role: MessageRole.user,
        content: 'column',
        metadata: {'message_id': 'column-row', 'turn_id': 't1'},
      ),
      requestId: 'req-1',
    );
    insert(
      Message(
        role: MessageRole.user,
        content: 'legacy newer',
        metadata: {
          'message_id': 'legacy-row',
          'request_id': 'req-1',
          'turn_id': 't2',
        },
      ),
    );
    final found = lookup.findDurableMessage(
      sessionId: sessionId,
      role: MessageRole.user,
      requestId: 'req-1',
    );
    expect(found?.content, 'column');
    expect(lookup.decodedRows, 1);
  });

  test('legacy JSON fallback finds a row when the column is absent', () {
    insert(
      Message(
        role: MessageRole.user,
        content: 'legacy',
        metadata: {
          'message_id': 'legacy-row',
          'request_id': 'req-legacy',
          'turn_id': 't2',
        },
      ),
    );
    final found = lookup.findDurableMessage(
      sessionId: sessionId,
      role: MessageRole.user,
      requestId: 'req-legacy',
    );
    expect(found?.content, 'legacy');
  });

  test('malformed required candidate throws typed corruption', () {
    state.db.execute(
      '''
      INSERT INTO messages (session_id, data, message_id, request_id, history_status)
      VALUES (?, ?, ?, ?, 'active')
      ''',
      [sessionId, 'not-json', 'bad-row', 'req-bad'],
    );
    expect(
      () => lookup.findDurableMessage(
        sessionId: sessionId,
        role: MessageRole.user,
        requestId: 'req-bad',
      ),
      throwsA(isA<SessionHistoryCorruption>()),
    );
  });

  test('malformed unrelated row is ignored', () {
    insert(
      Message(
        role: MessageRole.user,
        content: 'good',
        metadata: {'message_id': 'good-row', 'turn_id': 't1'},
      ),
      requestId: 'req-good',
    );
    state.db.execute(
      '''
      INSERT INTO messages (session_id, data, message_id, request_id, history_status)
      VALUES (?, ?, ?, ?, 'active')
      ''',
      [sessionId, 'not-json', 'bad-other', 'req-other'],
    );
    final found = lookup.findDurableMessage(
      sessionId: sessionId,
      role: MessageRole.user,
      requestId: 'req-good',
    );
    expect(found?.content, 'good');
    expect(lookup.decodedRows, 1);
  });

  test('terminal assistant lookup never returns a tool assistant', () {
    insert(
      Message(
        role: MessageRole.assistant,
        content: 'final',
        metadata: {'message_id': 'final-assistant', 'run_id': 'run-1'},
      ),
      runId: 'run-1',
    );
    insert(
      Message(
        role: MessageRole.assistant,
        content: 'calling tool',
        toolCalls: [ToolCall(id: 'call-1', name: 'tool', arguments: {})],
        metadata: {'message_id': 'tool-assistant', 'run_id': 'run-1'},
      ),
      runId: 'run-1',
    );
    final found = lookup.findTerminalAssistant(
      sessionId: sessionId,
      workItemId: 'work-1',
      runId: 'run-1',
    );
    expect(found?.content, 'final');
    expect(lookup.decodedRows, 2);
  });

  test('latest turn id prefers column then guarded legacy JSON', () {
    insert(
      Message(
        role: MessageRole.user,
        content: 'legacy',
        metadata: {'message_id': 'legacy-turn', 'turn_id': 'turn-legacy'},
      ),
    );
    expect(lookup.findLatestDurableTurnId(sessionId), 'turn-legacy');
    insert(
      Message(
        role: MessageRole.user,
        content: 'column',
        metadata: {'message_id': 'column-turn', 'turn_id': 'turn-column'},
      ),
      turnId: 'turn-column',
    );
    expect(lookup.findLatestDurableTurnId(sessionId), 'turn-column');
  });
}
