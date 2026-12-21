// A stored row that cannot be decoded must not livelock the backfill, must not
// make the fallback read path throw, and must never let a session publish
// completeness over rows a rebuild did not cover.
//
// Every case here is behavioural: the run must terminate, the healthy session
// must still become searchable from the projection, the deferred session must
// keep answering exactly as it did before the rebuild, and the next pass must
// retry it rather than skip it forever.

import 'dart:convert';
import 'dart:io';

import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/models/session_search.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/search/search_projection_backfill.dart';
import 'package:sanad_agent/evolution/search/session_search_projection.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

/// A legacy database: history exists and nothing is projected.
void _clearProjection(AgentStateDatabase state) {
  state.db.execute('DELETE FROM search_surfaces');
  state.db.execute('DELETE FROM search_projection_state');
}

void main() {
  late Directory root;
  late AgentStateDatabase state;
  late SessionDB db;

  setUp(() {
    root = Directory.systemTemp.createTempSync('search-blocked');
    setSanadStateHomeOverride('${root.path}/state');
    state = AgentStateDatabase.externalFile('${root.path}/state.db');
    db = SessionDB.fromState(state);
    final at = DateTime.utc(2026, 1, 1);
    for (final id in ['corrupt', 'healthy']) {
      db.saveSession(
        SessionState(
          sessionId: id,
          model: 'm',
          title: '$id notes',
          createdAt: at,
          updatedAt: at,
          lastUserMessageAt: at,
        ),
      );
      db.replaceMessages(id, [
        Message(role: MessageRole.user, content: 'needle $id body'),
        Message(role: MessageRole.assistant, content: 'needle $id answer'),
      ]);
    }
    // A legacy database: history exists and nothing is projected.
    _clearProjection(state);
  });

  tearDown(() async {
    await SearchProjectionBackfill.stopAll();
    db.dispose();
    setSanadStateHomeOverride(null);
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  /// A row whose stored payload is not valid JSON, exactly like a legacy row
  /// truncated by an interrupted write.
  void insertUndecodableRow(String sessionId) {
    state.db.execute(
      'INSERT INTO messages (session_id, data, history_status) '
      "VALUES (?, ?, 'active')",
      [sessionId, '{"role":'],
    );
  }

  int messageSurfaces(String sessionId) => state.db.select(
    'SELECT COUNT(*) AS c FROM search_surfaces '
    "WHERE session_id = ? AND surface_kind != 'title'",
    [sessionId],
  ).first['c'] as int;

  int? completeness(String sessionId) {
    final rows = state.db.select(
      'SELECT complete FROM search_projection_state WHERE session_id = ?',
      [sessionId],
    );
    if (rows.isEmpty) return null;
    return rows.first['complete'] as int;
  }

  List<String> hits(String query) => db
      .searchSessions(SessionSearchRequest(query: query, limit: 20))
      .hits
      .map(
        (hit) =>
            '${hit.session.sessionId}|${hit.matchKind.wireValue}|${hit.snippet}',
      )
      .toList(growable: false);

  test('a slice stops on an undecodable row and leaves no partial surface',
      () {
    insertUndecodableRow('corrupt');

    final slice = SearchProjectionWriter.rebuildSessionSlice(
      state.db,
      'corrupt',
      afterRowId: 0,
      maxMessages: 10,
      first: true,
    );

    expect(slice.blocked, isTrue, reason: 'the slice cannot advance');
    expect(slice.done, isFalse);
    expect(slice.afterRowId, 0, reason: 'a blocked slice never advances');
    expect(
      messageSurfaces('corrupt'),
      0,
      reason: 'a blocked attempt must not leave partial surfaces behind',
    );
  });

  test('the run defers the corrupt session, finishes the healthy one, and '
      'answers exactly as before', () async {
    insertUndecodableRow('corrupt');
    final before = hits('needle');

    final backfill = SearchProjectionBackfill(state, sliceMessages: 5);
    await backfill.runToCompletion().timeout(const Duration(seconds: 20));

    expect(backfill.skippedSessions, 1);
    expect(backfill.rebuiltSessions, 1);
    expect(
      backfill.slices,
      lessThan(20),
      reason: 'a blocked session must cost one bounded attempt, not a loop',
    );
    expect(completeness('corrupt'), anyOf(isNull, 0));
    expect(completeness('healthy'), 1);
    expect(
      hits('needle'),
      before,
      reason: 'deferring a session must not change any answer',
    );
  });

  test('the fallback still answers a session whose stored row is undecodable',
      () {
    insertUndecodableRow('corrupt');

    // The content of the decodable rows stays searchable ...
    expect(hits('needle corrupt body'), isNotEmpty);
    // ... the undecodable row contributes no match of its own ...
    expect(hits('"role"'), isEmpty);
    // ... and the read path never throws on it (the fallback is total).
    expect(hits('nothing-matches'), isEmpty);
  });

  test('the next run retries a deferred session and projects it once the row '
      'is readable again', () async {
    insertUndecodableRow('corrupt');
    final first = SearchProjectionBackfill(state, sliceMessages: 5);
    await first.runToCompletion().timeout(const Duration(seconds: 20));
    expect(first.skippedSessions, 1);

    // A new process start retries it: the watermark was never published.
    final second = SearchProjectionBackfill(state, sliceMessages: 5);
    await second.runToCompletion().timeout(const Duration(seconds: 20));
    expect(second.skippedSessions, 1);
    expect(second.rebuiltSessions, 0);
    expect(completeness('corrupt'), anyOf(isNull, 0));

    // Repairing the payload is all that stands between it and projection. The
    // replacement has no needle of its own, so parity is exact.
    final before = hits('needle');
    state.db.execute(
      "UPDATE messages SET data = ? WHERE session_id = 'corrupt' AND data = ?",
      [jsonEncode({'role': 'assistant', 'content': 'repaired row'}), '{"role":'],
    );

    final third = SearchProjectionBackfill(state, sliceMessages: 5);
    await third.runToCompletion().timeout(const Duration(seconds: 20));
    expect(third.skippedSessions, 0);
    expect(third.rebuiltSessions, 1);
    expect(completeness('corrupt'), 1);
    expect(hits('needle'), before);
  });

  test('completeness is never published over a row the rebuild did not cover',
      () async {
    // A longer session, rebuilt in several slices, with a write landing between
    // two of them from a second connection — the shape of the publish window the
    // in-transaction validation exists to close.
    final id = 'healthy';
    db.replaceMessages(id, [
      for (var m = 0; m < 40; m++)
        Message(
          role: m.isEven ? MessageRole.user : MessageRole.assistant,
          content: 'needle slice $m',
        ),
    ]);
    _clearProjection(state);
    final reader = sqlite3.open(state.databasePath!);
    addTearDown(reader.dispose);
    var wrote = false;

    final backfill = SearchProjectionBackfill(
      state,
      sliceMessages: 8,
      yieldToEventLoop: () async {
        if (!wrote) {
          wrote = true;
          state.db.execute(
            'INSERT INTO messages (session_id, data, history_status) '
            'VALUES (?, ?, ?)',
            [
              id,
              jsonEncode({
                'role': 'user',
                'content': 'zzuniquezz tail',
              }),
              'active',
            ],
          );
        }
        await Future<void>.delayed(Duration.zero);
      },
    );
    await backfill.runToCompletion().timeout(const Duration(seconds: 30));

    expect(wrote, isTrue, reason: 'the fixture must write mid-rebuild');
    expect(
      hits('zzuniquezz'),
      isNotEmpty,
      reason: 'a mid-rebuild append must never become unsearchable',
    );
    final complete = completeness('healthy');
    if (complete == 1) {
      // If completeness was published, the row must be behind it: this read runs
      // on a separate connection after the rebuild, exactly like the daemon's
      // search worker.
      final projected = reader.select(
        'SELECT COUNT(*) AS c FROM search_surfaces '
        'WHERE session_id = ? AND normalized_text LIKE ?',
        [id, '%zzuniquezz%'],
      ).first['c'] as int;
      expect(
        projected,
        greaterThan(0),
        reason: 'complete = 1 may never hide a row',
      );
    }
  });
}
