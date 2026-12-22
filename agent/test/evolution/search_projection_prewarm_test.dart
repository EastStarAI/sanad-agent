// Proactive prewarm contract.
//
// The claim under test is behavioural, not aspirational: the build starts when the
// daemon asks, it does not block the caller, it shares one run with the first
// search, it is bounded in chunks, and it leaves the database answering exactly
// the same hits throughout.

import 'dart:async';
import 'dart:io';

import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/models/session_search.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/search/search_projection_backfill.dart';
import 'package:sanad_agent/evolution/search/session_search_projection.dart';
import 'package:test/test.dart';

void main() {
  late Directory root;
  late AgentStateDatabase state;
  late SessionDB db;

  setUp(() {
    root = Directory.systemTemp.createTempSync('prewarm');
    setSanadStateHomeOverride('${root.path}/state');
    state = AgentStateDatabase.externalFile('${root.path}/state.db');
    db = SessionDB.fromState(state);
    final at = DateTime.utc(2026, 1, 1);
    for (var index = 0; index < 6; index++) {
      final id = 's$index';
      db.saveSession(
        SessionState(
          sessionId: id,
          model: 'm',
          title: 'session $index notes',
          createdAt: at,
          updatedAt: at,
          lastUserMessageAt: at,
        ),
      );
      db.replaceMessages(id, [
        Message(role: MessageRole.user, content: 'needle $index'),
        Message(role: MessageRole.assistant, content: 'answer $index'),
      ]);
    }
    // A legacy database: history exists but nothing is projected.
    state.db.execute('DELETE FROM search_surfaces');
    state.db.execute('DELETE FROM search_projection_state');
  });

  tearDown(() async {
    await SearchProjectionBackfill.stopAll();
    db.dispose();
    setSanadStateHomeOverride(null);
    root.deleteSync(recursive: true);
  });

  int pending() => state.db
      .select('''
        SELECT COUNT(*) AS c FROM sessions s
        LEFT JOIN search_projection_state p ON p.session_id = s.session_id
        WHERE p.session_id IS NULL OR p.complete = 0
        ''')
      .first['c'] as int;

  test('the prewarm starts a build and returns without waiting for it',
      () async {
    // Hold the build's first yield behind a gate the test controls, so the
    // assertion does not depend on how fast a loaded runner executes a chunk.
    final gate = Completer<void>();
    final reachedGate = Completer<void>();
    final backfill = SearchProjectionBackfill(
      state,
      chunkSize: 1,
      yieldToEventLoop: () {
        if (!reachedGate.isCompleted) reachedGate.complete();
        return gate.future;
      },
    );
    final gated = SessionRepository.withSearchBackfill(state, backfill);

    expect(SearchProjectionWriter.hasIncompleteSessions(state.db), isTrue);
    final started = gated.startSearchPrewarmBeforeNeed();
    expect(started, isTrue);
    expect(gate.isCompleted, isFalse);
    expect(
      pending(),
      greaterThan(0),
      reason: 'the readiness path must return before the build drains',
    );

    await reachedGate.future;
    expect(gate.isCompleted, isFalse);
    expect(backfill.isRunning, isTrue);
    expect(pending(), greaterThan(0));

    gate.complete();
    await backfill.ensureStarted();
    expect(pending(), 0);
  });

  test('the prewarm is single-flight with the first search', () async {
    expect(db.startSearchPrewarmBeforeNeed(), isTrue);
    // A search arriving immediately joins the same run instead of starting a
    // second build over the same database.
    expect(
      () => db.searchSessions(SessionSearchRequest(query: 'needle')),
      returnsNormally,
    );
    expect(db.startSearchPrewarmBeforeNeed(), isFalse);
  });

  test('prewarming leaves every search exact while it runs', () async {
    final before = db.searchSessions(
      SessionSearchRequest(query: 'needle', limit: 20),
    );
    final beforeHits = before.hits
        .map((hit) => '${hit.session.sessionId}|${hit.matchKind}|${hit.snippet}')
        .toList(growable: false);

    db.startSearchPrewarmBeforeNeed();
    // A search taken mid-prewarm must be exact: the projection arm and the
    // fallback arm agree by construction.
    final during = db.searchSessions(
      SessionSearchRequest(query: 'needle', limit: 20),
    );
    expect(
      during.hits
          .map((hit) => '${hit.session.sessionId}|${hit.matchKind}|${hit.snippet}')
          .toList(growable: false),
      beforeHits,
    );

    await SearchProjectionBackfill.stopAll();
  });

  /// Waits for the build to drain without cancelling it.
  ///
  /// `stopAll` cancels, and a slice-bounded build observes cancellation between
  /// slices, so it is not a completion signal.
  Future<void> drain() async {
    for (var attempt = 0; attempt < 400; attempt++) {
      if (!SearchProjectionWriter.hasIncompleteSessions(state.db)) return;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    fail('prewarm did not finish within the test budget');
  }

  test('prewarming ends with nothing left on the fallback', () async {
    expect(pending(), 6);
    db.startSearchPrewarmBeforeNeed();
    await drain();
    expect(pending(), 0);
    expect(SearchProjectionWriter.hasIncompleteSessions(state.db), isFalse);
  });

  test('a huge session is rebuilt in bounded slices, not one transaction',
      () async {
    // One session far larger than the slice budget: the old chunking would have
    // rebuilt it in a single transaction whose length is set by the data.
    final id = 'huge';
    db.saveSession(
      SessionState(
        sessionId: id,
        model: 'm',
        title: 'huge session',
        createdAt: DateTime.utc(2026, 1, 1),
        updatedAt: DateTime.utc(2026, 1, 1),
        lastUserMessageAt: DateTime.utc(2026, 1, 1),
      ),
    );
    db.replaceMessages(id, [
      for (var m = 0; m < 900; m++)
        Message(
          role: m.isEven ? MessageRole.user : MessageRole.assistant,
          content: 'needle bulk row $m',
        ),
    ]);
    final backfill = SearchProjectionBackfill(state, sliceMessages: 100);
    final rebuilt = await backfill.runToCompletion();

    expect(rebuilt, greaterThan(0));
    expect(
      backfill.maxSliceMicros,
      lessThan(400000),
      reason: 'no single write transaction may scale with session size',
    );
    // Every row still ends up represented, which is what bounded slices must not
    // trade away.
    final surfaces = state.db
        .select(
          'SELECT COUNT(*) AS c FROM search_surfaces WHERE session_id = ?',
          [id],
        )
        .first['c'] as int;
    expect(surfaces, greaterThan(800));
  });

  test('a partially rebuilt session is still exact, never partial results',
      () async {
    final id = 'split';
    db.saveSession(
      SessionState(
        sessionId: id,
        model: 'm',
        title: 'split session',
        createdAt: DateTime.utc(2026, 1, 1),
        updatedAt: DateTime.utc(2026, 1, 1),
        lastUserMessageAt: DateTime.utc(2026, 1, 1),
      ),
    );
    db.replaceMessages(id, [
      for (var m = 0; m < 40; m++)
        Message(
          role: m.isEven ? MessageRole.user : MessageRole.assistant,
          content: 'needle split $m',
        ),
    ]);
    // The write path projects a session as complete; start this one unprojected,
    // which is the state a legacy database is in.
    state.db.execute(
      'DELETE FROM search_surfaces WHERE session_id = ?',
      [id],
    );
    state.db.execute(
      'DELETE FROM search_projection_state WHERE session_id = ?',
      [id],
    );
    final before = db
        .searchSessions(SessionSearchRequest(query: 'needle split', limit: 20))
        .hits
        .map((hit) => '${hit.session.sessionId}|${hit.snippet}')
        .toList(growable: false);

    // One slice only: the session is left incomplete and partly written.
    final partial = SearchProjectionWriter.rebuildSessionSlice(
      state.db,
      id,
      afterRowId: 0,
      maxMessages: 10,
      first: true,
    );
    expect(partial.done, isFalse);
    final stateRows = state.db.select(
      'SELECT complete FROM search_projection_state WHERE session_id = ?',
      [id],
    );
    expect(
      stateRows.isEmpty || stateRows.first['complete'] == 0,
      isTrue,
      reason: 'completeness must not be claimed early',
    );

    final during = db
        .searchSessions(SessionSearchRequest(query: 'needle split', limit: 20))
        .hits
        .map((hit) => '${hit.session.sessionId}|${hit.snippet}')
        .toList(growable: false);
    expect(
      during,
      before,
      reason: 'an incomplete session must be served by the exact fallback',
    );

    // Finishing the session yields the same answer from the projection.
    var after = partial.afterRowId;
    var first = false;
    while (true) {
      final slice = SearchProjectionWriter.rebuildSessionSlice(
        state.db,
        id,
        afterRowId: after,
        maxMessages: 10,
        first: first,
      );
      first = false;
      after = slice.afterRowId;
      if (slice.done) break;
    }
    final finished = db
        .searchSessions(SessionSearchRequest(query: 'needle split', limit: 20))
        .hits
        .map((hit) => '${hit.session.sessionId}|${hit.snippet}')
        .toList(growable: false);
    expect(finished, before);
  });

  test('a session mutated mid-rebuild is never marked complete', () async {
    // The failure this guards: a row inserted while a multi-slice rebuild is
    // between slices is not visited by the remaining slices, so completeness
    // would hide it from every later search.
    final id = 'racing';
    db.saveSession(
      SessionState(
        sessionId: id,
        model: 'm',
        title: 'racing session',
        createdAt: DateTime.utc(2026, 1, 1),
        updatedAt: DateTime.utc(2026, 1, 1),
        lastUserMessageAt: DateTime.utc(2026, 1, 1),
      ),
    );
    db.replaceMessages(id, [
      for (var m = 0; m < 60; m++)
        Message(
          role: m.isEven ? MessageRole.user : MessageRole.assistant,
          content: 'needle racing $m',
        ),
    ]);
    state.db.execute('DELETE FROM search_surfaces WHERE session_id = ?', [id]);
    state.db.execute(
      'DELETE FROM search_projection_state WHERE session_id = ?',
      [id],
    );

    var mutated = false;
    final backfill = SearchProjectionBackfill(
      state,
      sliceMessages: 20,
      yieldToEventLoop: () async {
        if (!mutated) {
          mutated = true;
          db.replaceMessages(id, [
            ...db.getMessages(id),
            Message(role: MessageRole.user, content: 'needle racing late'),
          ]);
        }
        await Future<void>.delayed(Duration.zero);
      },
    );
    await backfill.runToCompletion();

    expect(mutated, isTrue, reason: 'the fixture must mutate mid-rebuild');
    expect(
      backfill.invalidatedSessions,
      greaterThan(0),
      reason: 'the rebuild must notice its session changed shape',
    );
    final stateRows = state.db.select(
      'SELECT complete FROM search_projection_state WHERE session_id = ?',
      [id],
    );
    expect(
      stateRows.isEmpty || stateRows.first['complete'] == 0,
      isTrue,
      reason: 'a session that changed mid-rebuild must not claim completeness',
    );
  });

  test('an in-memory database never starts a prewarm', () {
    final memory = SessionDB.fromState(AgentStateDatabase.inMemory());
    addTearDown(memory.dispose);
    expect(memory.startSearchPrewarmBeforeNeed(), isFalse);
  });

  test('a fully projected database starts nothing', () async {
    db.startSearchPrewarmBeforeNeed();
    await drain();
    expect(db.startSearchPrewarmBeforeNeed(), isFalse);
  });
}
