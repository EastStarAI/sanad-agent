import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:test/test.dart';

void main() {
  late AgentStateDatabase state;
  late SessionManager sessions;

  setUp(() {
    state = AgentStateDatabase.inMemory();
    getIt.allowReassignment = true;
    getIt.registerSingleton<AgentStateDatabase>(state);
    SessionManager.resetForTesting();
    sessions = SessionManager();
  });

  tearDown(() {
    getIt.reset();
    SessionManager.resetForTesting();
    state.dispose();
  });

  test('exact-base delta appends before idle and next read is a cache hit', () {
    final session = sessions.createSession('model');
    final user = Message(
      role: MessageRole.user,
      content: 'hi',
      metadata: {'message_id': 'm-user', 'turn_id': 't-1'},
    );
    final write = sessions.saveSessionHistory(session.sessionId, [user])!;
    expect(write.committedRevision, 1);

    final assistant = Message(
      role: MessageRole.assistant,
      content: 'done',
      metadata: {
        'message_id': 'm-final',
        'turn_id': 't-1',
        'run_id': 'run-1',
        'terminal_work_item_id': 'w-1',
      },
    );
    final applied = sessions.applyCommittedHistoryDelta(
      sessionId: session.sessionId,
      expectedBaseRevision: write.committedRevision,
      committedRevision: write.committedRevision + 1,
      committedAssistant: assistant,
    );
    expect(applied, isTrue);
    state.db.execute(
      'UPDATE sessions SET history_revision = ? WHERE session_id = ?',
      [write.committedRevision + 1, session.sessionId],
    );
    SessionHistoryReadInfo? read;
    final loaded = sessions.getSession(
      session.sessionId,
      onHistoryRead: (info) => read = info,
    );
    expect(read?.cacheHit, isTrue);
    expect(loaded!.messages.map((m) => m.content), ['hi', 'done']);
  });

  test('stamp delta replaces exact final identity only at matching base', () {
    final session = sessions.createSession('model');
    final user = Message(
      role: MessageRole.user,
      content: 'hi',
      metadata: {'message_id': 'm-user', 'turn_id': 't-1'},
    );
    final streamed = Message(
      role: MessageRole.assistant,
      content: '',
      metadata: {'message_id': 'm-final', 'turn_id': 't-1', 'run_id': 'run-1'},
    );
    final write = sessions.saveSessionHistory(session.sessionId, [
      user,
      streamed,
    ])!;
    final stamped = streamed.copyWith(
      content: 'answer',
      metadata: {
        ...?streamed.metadata,
        'terminal_work_item_id': 'w-1',
      },
    );
    expect(
      sessions.applyCommittedHistoryDelta(
        sessionId: session.sessionId,
        expectedBaseRevision: write.committedRevision,
        committedRevision: write.committedRevision + 1,
        committedAssistant: stamped,
        stampTargetMessageId: 'm-final',
      ),
      isTrue,
    );
    state.db.execute(
      'UPDATE sessions SET history_revision = ? WHERE session_id = ?',
      [write.committedRevision + 1, session.sessionId],
    );
    SessionHistoryReadInfo? read;
    final loaded = sessions.getSession(
      session.sessionId,
      onHistoryRead: (info) => read = info,
    );
    expect(read?.cacheHit, isTrue);
    expect(loaded!.messages.last.content, 'answer');
    expect(
      MessageHistoryIdentity.read(loaded.messages.last).messageId,
      'm-final',
    );

    expect(
      sessions.applyCommittedHistoryDelta(
        sessionId: session.sessionId,
        expectedBaseRevision: 999,
        committedRevision: 1000,
        committedAssistant: stamped,
        stampTargetMessageId: 'm-final',
      ),
      isFalse,
    );
    SessionHistoryReadInfo? afterMismatch;
    sessions.getSession(
      session.sessionId,
      onHistoryRead: (info) => afterMismatch = info,
    );
    expect(afterMismatch?.cacheHit, isFalse);
  });

  test('unseen snapshot is never created by a committed delta', () {
    final session = sessions.createSession('model');
    final assistant = Message(
      role: MessageRole.assistant,
      content: 'unseen final',
      metadata: {'message_id': 'm-final', 'run_id': 'run-1'},
    );
    expect(
      sessions.applyCommittedHistoryDelta(
        sessionId: session.sessionId,
        expectedBaseRevision: 0,
        committedRevision: 1,
        committedAssistant: assistant,
      ),
      isFalse,
    );
    SessionHistoryReadInfo? read;
    final loaded = sessions.getSession(
      session.sessionId,
      onHistoryRead: (info) => read = info,
    );
    expect(read?.cacheHit, isFalse);
    expect(loaded!.messages, isEmpty);
  });

  test('exact-base replay replaces duplicate identity without appending twice', () {
    final session = sessions.createSession('model');
    final user = Message(
      role: MessageRole.user,
      content: 'hi',
      metadata: {'message_id': 'm-user'},
    );
    final write = sessions.saveSessionHistory(session.sessionId, [user])!;
    final first = Message(
      role: MessageRole.assistant,
      content: 'first',
      metadata: {'message_id': 'm-final', 'run_id': 'run-1'},
    );
    final second = Message(
      role: MessageRole.assistant,
      content: 'replayed',
      metadata: {'message_id': 'm-final', 'run_id': 'run-1'},
    );
    expect(
      sessions.applyCommittedHistoryDelta(
        sessionId: session.sessionId,
        expectedBaseRevision: write.committedRevision,
        committedRevision: write.committedRevision + 1,
        committedAssistant: first,
      ),
      isTrue,
    );
    state.db.execute(
      'UPDATE sessions SET history_revision = ? WHERE session_id = ?',
      [write.committedRevision + 1, session.sessionId],
    );
    expect(
      sessions.applyCommittedHistoryDelta(
        sessionId: session.sessionId,
        expectedBaseRevision: write.committedRevision + 1,
        committedRevision: write.committedRevision + 2,
        committedAssistant: second,
      ),
      isTrue,
    );
    state.db.execute(
      'UPDATE sessions SET history_revision = ? WHERE session_id = ?',
      [write.committedRevision + 2, session.sessionId],
    );
    SessionHistoryReadInfo? read;
    final loaded = sessions.getSession(
      session.sessionId,
      onHistoryRead: (info) => read = info,
    );
    expect(read?.cacheHit, isTrue);
    expect(loaded!.messages.map((m) => m.content), ['hi', 'replayed']);
  });

  test('stamp target missing invalidates cache and next read observes storage', () {
    final session = sessions.createSession('model');
    final user = Message(
      role: MessageRole.user,
      content: 'hi',
      metadata: {'message_id': 'm-user'},
    );
    final streamed = Message(
      role: MessageRole.assistant,
      content: '',
      metadata: {'message_id': 'm-real', 'run_id': 'run-1'},
    );
    final write = sessions.saveSessionHistory(
      session.sessionId,
      [user, streamed],
    )!;
    final stamped = streamed.copyWith(
      content: 'final',
      metadata: {...?streamed.metadata, 'terminal_work_item_id': 'w-1'},
    );
    expect(
      sessions.applyCommittedHistoryDelta(
        sessionId: session.sessionId,
        expectedBaseRevision: write.committedRevision,
        committedRevision: write.committedRevision + 1,
        committedAssistant: stamped,
        stampTargetMessageId: 'missing-id',
      ),
      isFalse,
    );
    SessionHistoryReadInfo? read;
    final loaded = sessions.getSession(
      session.sessionId,
      onHistoryRead: (info) => read = info,
    );
    expect(read?.cacheHit, isFalse);
    expect(loaded!.messages.last.content, '');
    expect(loaded.messages.last.metadata?['terminal_work_item_id'], isNull);
  });

  test('failed commit never leaves phantom cached assistant', () {
    final session = sessions.createSession('model');
    final user = Message(
      role: MessageRole.user,
      content: 'hi',
      metadata: {'message_id': 'm-user'},
    );
    final write = sessions.saveSessionHistory(session.sessionId, [user])!;
    final assistant = Message(
      role: MessageRole.assistant,
      content: 'phantom',
      metadata: {'message_id': 'm-final', 'run_id': 'run-1'},
    );
    expect(
      sessions.applyCommittedHistoryDelta(
        sessionId: session.sessionId,
        expectedBaseRevision: write.committedRevision,
        committedRevision: write.committedRevision + 1,
        committedAssistant: assistant,
      ),
      isTrue,
    );
    // Simulate a failed commit: the database revision did not advance.
    SessionHistoryReadInfo? read;
    final loaded = sessions.getSession(
      session.sessionId,
      onHistoryRead: (info) => read = info,
    );
    expect(read?.cacheHit, isFalse);
    expect(loaded!.messages.map((m) => m.content), ['hi']);
  });

  test('malformed committed assistant invalidates cache without throwing', () {
    final session = sessions.createSession('model');
    final user = Message(
      role: MessageRole.user,
      content: 'hi',
      metadata: {'message_id': 'm-user'},
    );
    final write = sessions.saveSessionHistory(session.sessionId, [user])!;
    final malformed = Message(
      role: MessageRole.assistant,
      content: 'no id',
      metadata: const {'run_id': 'run-1'},
    );
    expect(
      sessions.applyCommittedHistoryDelta(
        sessionId: session.sessionId,
        expectedBaseRevision: write.committedRevision,
        committedRevision: write.committedRevision + 1,
        committedAssistant: malformed,
      ),
      isFalse,
    );
    SessionHistoryReadInfo? read;
    final loaded = sessions.getSession(
      session.sessionId,
      onHistoryRead: (info) => read = info,
    );
    expect(read?.cacheHit, isFalse);
    expect(loaded!.messages.map((m) => m.content), ['hi']);
  });
}
