import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/compaction/model_context_projection.dart';
import 'package:sanad_agent/evolution/db/session_message_repository.dart';
import 'package:test/test.dart';

class _CountingMessages extends SessionMessageRepository {
  _CountingMessages(super.state);
  int persistedReads = 0;

  @override
  List<PersistedMessage> getPersistedMessages(
    String sessionId, {
    bool includeSuperseded = false,
  }) {
    persistedReads++;
    return super.getPersistedMessages(
      sessionId,
      includeSuperseded: includeSuperseded,
    );
  }
}

void main() {
  const sessionId = 'write-result-session';
  late AgentStateDatabase state;
  late _CountingMessages repo;

  Map<String, dynamic> meta(String id, {String? content}) => {
    'message_id': id,
    'turn_id': 'turn-1',
    'history_status': 'active',
  };

  setUp(() {
    state = AgentStateDatabase.inMemory();
    repo = _CountingMessages(state);
    state.db.execute(
      '''
      INSERT INTO sessions (session_id, model, created_at, updated_at)
      VALUES (?, ?, ?, ?)
      ''',
      [sessionId, 'model', '2026-09-14', '2026-09-14'],
    );
  });

  tearDown(() => state.dispose());

  test('no-op writes do not bump revision and build committed list in one read', () {
    final first = repo.writeMessages(sessionId, [
      Message(role: MessageRole.user, content: 'one', metadata: meta('m1')),
      Message(role: MessageRole.assistant, content: 'two', metadata: meta('m2')),
    ]);
    expect(first.baseRevision, 0);
    expect(first.committedRevision, 1);
    expect(first.changed, isTrue);
    expect(first.committedMessages.map((m) => m.content), ['one', 'two']);
    expect(repo.persistedReads, 1);

    final noop = repo.writeMessages(sessionId, [
      Message(role: MessageRole.user, content: 'one', metadata: meta('m1')),
      Message(role: MessageRole.assistant, content: 'two', metadata: meta('m2')),
    ]);
    expect(noop.baseRevision, 1);
    expect(noop.committedRevision, 1);
    expect(noop.changed, isFalse);
    expect(noop.changedMessageIds, isEmpty);
    expect(noop.committedMessages.length, 2);
    expect(repo.persistedReads, 2);
  });

  test('middle rewrite bumps displayed generation and reports changed identity', () {
    repo.writeMessages(sessionId, [
      Message(role: MessageRole.user, content: 'one', metadata: meta('m1')),
      Message(role: MessageRole.assistant, content: 'two', metadata: meta('m2')),
      Message(role: MessageRole.user, content: 'three', metadata: meta('m3')),
    ]);
    final rewritten = repo.writeMessages(sessionId, [
      Message(role: MessageRole.user, content: 'one', metadata: meta('m1')),
      Message(role: MessageRole.assistant, content: 'changed', metadata: meta('m2')),
      Message(role: MessageRole.user, content: 'three', metadata: meta('m3')),
    ]);
    expect(rewritten.baseRevision, 1);
    expect(rewritten.committedRevision, 2);
    expect(rewritten.changed, isTrue);
    expect(rewritten.rewritesDisplayedRows, isTrue);
    expect(rewritten.displayedGeneration, 1);
    expect(rewritten.changedMessageIds, {'m2'});
    expect(rewritten.committedMessages[1].content, 'changed');
    expect(repo.persistedReads, 2);
  });
}
