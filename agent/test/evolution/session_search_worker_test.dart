// The worker isolate itself: spawn, handshake, read-only connection, result
// transfer, and reuse across searches.

import 'dart:io';

import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/models/session_search.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/search/session_search_executor.dart';
import 'package:test/test.dart';

void main() {
  late Directory temp;
  late AgentStateDatabase state;
  late SessionDB db;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('sanad-search-worker');
    setSanadHomeOverride(temp.path);
    state = AgentStateDatabase();
    db = SessionDB.fromState(state);
    final at = DateTime.utc(2026, 1, 1);
    db.saveSession(
      SessionState(
        sessionId: 'worker-1',
        model: 'model-1',
        title: 'worker title',
        createdAt: at,
        updatedAt: at,
        lastUserMessageAt: at,
      ),
    );
    db.replaceMessages('worker-1', [
      Message(role: MessageRole.user, content: 'needle in the body'),
      Message(role: MessageRole.assistant, content: 'needle answer'),
    ]);
  });

  tearDown(() async {
    db.dispose();
    setSanadHomeOverride(null);
    if (temp.existsSync()) await temp.delete(recursive: true);
  });

  test('a search runs on its own isolate and returns the same hits', () async {
    final inline = await InlineSessionSearchExecutor(
      state.db,
    ).search(SessionSearchRequest(query: 'needle'));
    final path = state.databasePath;
    expect(path, isNotNull);

    final executor = IsolateSessionSearchExecutor(path!);
    try {
      final first = await executor.search(
        SessionSearchRequest(query: 'needle'),
      );
      final second = await executor.search(
        SessionSearchRequest(query: 'needle'),
      );

      String describe(SessionSearchResult result) => [
        for (final hit in result.hits)
          '${hit.session.sessionId}|${hit.matchKind.wireValue}|'
              '${hit.snippet}|${hit.anchorEventId}',
      ].join('\n');

      expect(describe(first), describe(inline));
      expect(describe(second), describe(inline));
      expect(first.hasMore, isFalse);
      expect(first.nextCursor, isNull);
    } finally {
      await executor.dispose();
    }
  });

  test('a no-match query completes with an empty result', () async {
    final executor = IsolateSessionSearchExecutor(state.databasePath!);
    try {
      final result = await executor.search(
        SessionSearchRequest(query: 'nothing-matches'),
      );
      expect(result.hits, isEmpty);
      expect(result.hasMore, isFalse);
    } finally {
      await executor.dispose();
    }
  });

  test('a search after disposal fails fast', () async {
    final executor = IsolateSessionSearchExecutor(state.databasePath!);
    await executor.dispose();
    await expectLater(
      executor.search(SessionSearchRequest(query: 'needle')),
      throwsA(isA<SearchFailedException>()),
    );
  });
}
