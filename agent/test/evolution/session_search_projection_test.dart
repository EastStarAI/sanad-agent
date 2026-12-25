// Write-time search projection: semantics, parity with the pinned legacy
// statement, maintenance on every write path, and resumable backfill.
//
// Fixtures are synthetic and tiny. They pin behaviour only; no timing claim is
// made here (that belongs to the operator benchmark on a real copy).

import 'dart:async';
import 'dart:convert';

import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/schema/search_projection_schema.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/db/sqlite_transaction.dart';
import 'package:sanad_agent/evolution/models/session_search.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/search/search_projection_backfill.dart';
import 'package:sanad_agent/evolution/search/session_search_projection.dart';
import 'package:sanad_agent/evolution/search/session_search_query.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late AgentStateDatabase state;
  late SessionDB db;

  setUp(() {
    state = AgentStateDatabase.inMemory();
    db = SessionDB.fromState(state);
  });

  tearDown(() {
    db.dispose();
  });

  // ── fixtures ──────────────────────────────────────────────────────────────

  void saveSession(String id, {String? title, bool lastUserMessage = true}) {
    final at = DateTime.utc(2026, 1, 1);
    db.saveSession(
      SessionState(
        sessionId: id,
        model: 'model-1',
        title: title,
        createdAt: at,
        updatedAt: at,
        lastUserMessageAt: lastUserMessage ? at : null,
      ),
    );
  }

  Message user(String text, {Map<String, dynamic>? metadata}) =>
      Message(role: MessageRole.user, content: text, metadata: metadata);

  Message assistant(
    String? content, {
    String? thought,
    String? reasoning,
    List<ToolCall>? toolCalls,
    Map<String, dynamic>? metadata,
  }) => Message(
    role: MessageRole.assistant,
    content: content,
    thought: thought,
    reasoning: reasoning,
    toolCalls: toolCalls,
    metadata: metadata,
  );

  /// Turns [id] into a session the projection has never seen, exactly like a
  /// database written before the projection existed.
  void makeLegacy(String id) {
    state.db.execute('DELETE FROM search_surfaces WHERE session_id = ?', [id]);
    state.db.execute(
      'DELETE FROM search_projection_state WHERE session_id = ?',
      [id],
    );
  }

  void project(String id) {
    expect(
      SearchProjectionWriter.rebuildSession(state.db, id),
      isTrue,
      reason: 'the fixture payload must decode',
    );
  }

  void projectAll() {
    for (final row in state.db.select('SELECT session_id FROM sessions')) {
      project(row['session_id'] as String);
    }
  }

  List<Map<String, Object?>> surfacesOf(String sessionId) => state.db
      .select(
        '''
        SELECT surface_kind, anchor_ordinal, candidate_priority, source_field,
               normalized_text
        FROM search_surfaces WHERE session_id = ?
        ORDER BY surface_kind, anchor_ordinal
        ''',
        [sessionId],
      )
      .map((row) => row.cast<String, Object?>())
      .toList(growable: false);

  List<String> sessionIds(SessionSearchResult result) => [
    for (final hit in result.hits) hit.session.sessionId,
  ];

  String describe(SessionSearchResult result) => [
    for (final hit in result.hits)
      '${hit.session.sessionId}|${hit.matchKind.wireValue}|'
          '${hit.snippet ?? ''}|${hit.anchorEventId ?? ''}',
  ].join('\n');

  // ── the one surface definition ────────────────────────────────────────────

  group('surface definition', () {
    test('a terminal assistant answer is a final_answer surface', () {
      saveSession('s1');
      db.replaceMessages('s1', [user('question'), assistant('alpha answer')]);

      expect(surfacesOf('s1'), [
        {
          'surface_kind': 'final_answer',
          'anchor_ordinal': 0,
          'candidate_priority': 0,
          'source_field': 'content',
          'normalized_text': 'alpha answer',
        },
        {
          'surface_kind': 'user_message',
          'anchor_ordinal': 0,
          'candidate_priority': 1,
          'source_field': 'content',
          'normalized_text': 'question',
        },
      ]);
    });

    test('appending a second assistant reply flips the first to a thought '
        'surface, in place', () {
      saveSession('s1');
      db.replaceMessages('s1', [user('question'), assistant('alpha answer')]);
      db.replaceMessages('s1', [
        user('question'),
        assistant('alpha answer'),
        assistant('beta answer'),
      ]);

      final surfaces = surfacesOf('s1');
      expect(
        surfaces.where((row) => row['surface_kind'] == 'final_answer').length,
        1,
        reason: 'only the newest unstamped reply is terminal',
      );
      expect(
        surfaces
            .where((row) => row['normalized_text'] == 'alpha answer')
            .single['surface_kind'],
        'thought',
      );
      expect(
        surfaces
            .where((row) => row['normalized_text'] == 'alpha answer')
            .single['candidate_priority'],
        3,
      );
    });

    test('a steer row after a reply is not a root user input', () {
      // The classifier's next-row CASE yields 0 for a steer row, so the reply is
      // no longer terminal. The projection must reproduce that rule exactly,
      // even though the reviewer matrix expected the opposite.
      saveSession('s1');
      db.replaceMessages('s1', [user('question'), assistant('alpha answer')]);
      db.replaceMessages('s1', [
        user('question'),
        assistant('alpha answer'),
        user('more', metadata: {'input_kind': 'steer'}),
      ]);

      expect(
        surfacesOf('s1')
            .where((row) => row['normalized_text'] == 'alpha answer')
            .single['surface_kind'],
        'thought',
      );
    });

    test('a stamped reply stays terminal whatever follows', () {
      saveSession('s1');
      db.replaceMessages('s1', [
        user('question'),
        assistant('alpha answer', metadata: {'terminal_work_item_id': 'w1'}),
        assistant('later'),
      ]);

      expect(
        surfacesOf('s1')
            .where((row) => row['normalized_text'] == 'alpha answer')
            .single['surface_kind'],
        'final_answer',
      );
    });

    test('superseded rows and steer-superseded rows have no surface', () {
      saveSession('s1');
      db.replaceMessages('s1', [user('question'), assistant('alpha answer')]);
      final row = state.db.select(
        '''SELECT id FROM messages WHERE message_id = (
             SELECT message_id FROM messages
             WHERE session_id = 's1' ORDER BY id DESC LIMIT 1)''',
      );
      expect(row, isNotEmpty);
      final history = db.getMessages('s1').map((message) {
        if (message.role != MessageRole.assistant) return message;
        return message.copyWith(
          metadata: {
            ...?message.metadata,
            'history_status': 'superseded',
            'superseded_by_steer': 1,
          },
        );
      }).toList();
      db.replaceMessages('s1', history);
      expect(
        surfacesOf(
          's1',
        ).where((entry) => entry['surface_kind'] != 'title').length,
        1,
        reason: 'only the user row stays searchable',
      );
    });

    test(
      'a visible thought and a final answer are two surfaces of one row',
      () {
        saveSession('s1');
        db.replaceMessages('s1', [
          user('question'),
          assistant('alpha answer', thought: 'gamma thought'),
        ]);

        final surfaces = surfacesOf('s1');
        expect(
          surfaces.where((row) => row['surface_kind'] == 'thought').length,
          1,
        );
        expect(
          surfaces.where((row) => row['surface_kind'] == 'final_answer').length,
          1,
        );
      },
    );

    test('tool-calling assistant rows expose their thought or content', () {
      saveSession('s1');
      db.replaceMessages('s1', [
        user('question'),
        assistant(
          'delta body',
          toolCalls: [
            ToolCall(id: 'call-1', name: 'tool', arguments: const {}),
          ],
        ),
      ]);

      expect(surfacesOf('s1'), contains(isA<Map<String, Object?>>()));
      expect(
        surfacesOf('s1').where((row) => row['normalized_text'] == 'delta body'),
        hasLength(1),
      );
    });
  });

  // ── delete and rewrite maintenance ────────────────────────────────────────

  group('history maintenance', () {
    test('a suffix delete re-derives the new tail as terminal', () {
      saveSession('s1');
      db.replaceMessages('s1', [
        user('question'),
        assistant('alpha answer'),
        assistant('beta answer'),
      ]);
      db.replaceMessages('s1', [user('question'), assistant('alpha answer')]);

      expect(
        surfacesOf('s1')
            .where((row) => row['normalized_text'] == 'alpha answer')
            .single['surface_kind'],
        'final_answer',
      );
    });

    test('clearing the active history removes every message surface', () {
      saveSession('s1', title: 'kept title');
      db.replaceMessages('s1', [user('question'), assistant('alpha answer')]);
      db.messages.upsertMessageList('s1', const []);

      expect(
        surfacesOf('s1').where((row) => row['surface_kind'] != 'title'),
        isEmpty,
      );
      expect(
        surfacesOf('s1').where((row) => row['surface_kind'] == 'title'),
        hasLength(1),
        reason: 'the title is session scoped and outlives history',
      );
    });

    test('an in-place rewrite replaces exactly one surface row', () {
      saveSession('s1');
      db.replaceMessages('s1', [user('question'), assistant('alpha answer')]);
      final before = surfacesOf('s1').length;

      final rewritten = db.getMessages('s1');
      rewritten[1] = assistant('epsilon answer');
      db.replaceMessages('s1', rewritten);

      final after = surfacesOf('s1');
      expect(after, hasLength(before));
      expect(
        after.any((row) => row['normalized_text'] == 'epsilon answer'),
        isTrue,
      );
      expect(
        after.any((row) => row['normalized_text'] == 'alpha answer'),
        isFalse,
      );
      expect(
        state.db.select(
          'SELECT COUNT(*) AS c FROM search_surfaces WHERE session_id = ?',
          ['s1'],
        ).first['c'],
        after.length,
        reason: 'no orphan and no duplicate row',
      );
    });

    test('a rewrite with identical payload writes no surface change', () {
      saveSession('s1');
      db.replaceMessages('s1', [user('question'), assistant('alpha answer')]);
      final before =
          state.db.select(
                'SELECT COUNT(*) AS c FROM search_surfaces WHERE session_id = ?',
                ['s1'],
              ).first['c']
              as int;
      final changesBefore =
          state.db.select('SELECT total_changes() AS c').first['c'] as int;

      db.replaceMessages('s1', db.getMessages('s1'));

      expect(
        state.db.select(
          'SELECT COUNT(*) AS c FROM search_surfaces WHERE session_id = ?',
          ['s1'],
        ).first['c'],
        before,
      );
      expect(
        state.db.select('SELECT total_changes() AS c').first['c'] as int,
        changesBefore + 1,
        reason:
            'the JSON-equality guard skips every row write; the only change '
            'left is the pre-existing history-revision bump',
      );
    });

    test('one append writes one surface set and at most one predecessor', () {
      saveSession('s1');
      db.replaceMessages('s1', [user('question')]);
      final changesBefore =
          state.db.select('SELECT total_changes() AS c').first['c'] as int;

      db.replaceMessages('s1', [user('question'), assistant('alpha answer')]);

      final delta =
          (state.db.select('SELECT total_changes() AS c').first['c'] as int) -
          changesBefore;
      // One message row, one assistant surface, and the history-revision bump.
      // The predecessor is a user row whose surfaces never depend on terminality,
      // so the append writes nothing for it.
      expect(delta, 3);
    });
  });

  // ── titles ────────────────────────────────────────────────────────────────

  group('title surfaces', () {
    test('saving, renaming, and clearing a title keep one title row', () {
      saveSession('s1', title: 'Release Notes');
      expect(surfacesOf('s1').single['normalized_text'], 'release notes');

      db.updateSessionTitle('s1', 'خطة الإطلاق');
      expect(surfacesOf('s1').single['normalized_text'], 'خطة الإطلاق');

      db.updateSessionTitle('s1', '   ');
      expect(surfacesOf('s1'), isEmpty);
    });

    test('a title-only match has no snippet and no anchor', () {
      saveSession('s1', title: 'Release Notes');
      db.replaceMessages('s1', [user('unrelated body')]);
      db.searchSessions(SessionSearchRequest(query: 'notes'));

      final hit = db
          .searchSessions(SessionSearchRequest(query: 'notes'))
          .hits
          .single;
      expect(hit.matchKind, SessionSearchMatchKind.title);
      expect(hit.snippet, isNull);
      expect(hit.anchorEventId, isNull);
    });

    test('a title and content match ranks above a content-only match', () {
      saveSession('title-match', title: 'zeta plan');
      db.replaceMessages('title-match', [user('body')]);
      saveSession('content-match', title: 'other');
      db.replaceMessages('content-match', [user('zeta body')]);

      final hits = db.searchSessions(SessionSearchRequest(query: 'zeta')).hits;
      expect(hits.map((hit) => hit.session.sessionId), [
        'title-match',
        'content-match',
      ]);
      expect(hits.first.matchKind, SessionSearchMatchKind.title);
      expect(hits.last.matchKind, SessionSearchMatchKind.content);
    });
  });

  // ── parity with the pinned legacy statement ───────────────────────────────

  group('legacy parity', () {
    late List<String> queries;

    setUp(() {
      queries = [
        'alpha',
        'release',
        'لي',
        'خطة',
        'ال',
        'thought',
        'nothing-matches-this',
        'AD',
      ];

      saveSession('s-terminal', title: 'Release Notes');
      db.replaceMessages('s-terminal', [
        user('AD alpha question'),
        assistant('alpha final release answer', thought: 'alpha thought'),
      ]);

      saveSession('s-arabic', title: 'خطة الإطلاق');
      db.replaceMessages('s-arabic', [
        user('مرحبا لي'),
        assistant('المستخدم alpha'),
      ]);

      saveSession('s-legacy-row', title: 'legacy');
      db.replaceMessages('s-legacy-row', [
        user('alpha in the tail'),
        assistant('alpha tail reply', reasoning: 'hidden alpha reasoning'),
      ]);

      saveSession('s-no-user-time', title: 'ordering', lastUserMessage: false);
      db.replaceMessages('s-no-user-time', [user('alpha ordering')]);

      saveSession('s-tools', title: 'tools');
      db.replaceMessages('s-tools', [
        user('alpha tools'),
        assistant(
          'alpha tool body',
          thought: 'alpha tool thought',
          toolCalls: [
            ToolCall(id: 'c1', name: 'tool', arguments: const {'q': 'alpha'}),
          ],
        ),
      ]);
    });

    void makeLegacySessions() {
      for (final id in [
        's-terminal',
        's-arabic',
        's-legacy-row',
        's-no-user-time',
        's-tools',
      ]) {
        makeLegacy(id);
      }
    }

    test('both arms return identical hits for every query shape', () {
      for (final query in queries) {
        for (final limit in [1, 2, 3, 20]) {
          makeLegacy('s-terminal');
          makeLegacy('s-arabic');
          makeLegacy('s-legacy-row');
          makeLegacy('s-no-user-time');
          makeLegacy('s-tools');
          final legacy = db.searchSessions(
            SessionSearchRequest(query: query, limit: limit),
          );

          projectAll();
          final projected = db.searchSessions(
            SessionSearchRequest(query: query, limit: limit),
          );

          expect(
            describe(projected),
            describe(legacy),
            reason: 'query "$query" limit $limit must not depend on the arm',
          );
          expect(projected.hasMore, legacy.hasMore);
          expect(projected.nextCursor, legacy.nextCursor);
        }
      }
    });

    test('both arms pick the same ranked row and surface, ordinal included',
        () {
      // The two statements break ties differently on paper: the pinned one by
      // `(id DESC, candidate_priority ASC)`, the projection by
      // `(message_row_id DESC, candidate_priority ASC, anchor_ordinal ASC,
      // surface_id ASC)`. This pins the choice itself, including the surface
      // ordinal inside one message row, which a hit-only comparison cannot see.
      final engine = SessionSearchQueryEngine(state.db);
      String tuple(Map<String, Object?> row) => [
        row['session_id'],
        row['match_rank'],
        row['match_row_id'],
        row['match_anchor_kind'],
        row['match_anchor_ordinal'],
        row['order_at'],
      ].join('|');

      for (final query in queries) {
        for (final limit in [1, 3, 20]) {
          makeLegacySessions();
          final legacy = engine
              .selectRows(SessionSearchRequest(query: query, limit: limit))
              .map(tuple)
              .toList(growable: false);

          projectAll();
          final projected = engine
              .selectRows(SessionSearchRequest(query: query, limit: limit))
              .map(tuple)
              .toList(growable: false);

          expect(
            projected,
            legacy,
            reason: 'query "$query" limit $limit',
          );
        }
      }
    });

    test('the surface ordinal never overrides candidate priority', () {
      saveSession('s-two-surfaces');
      db.replaceMessages('s-two-surfaces', [
        user('needle question'),
        assistant('needle body text', thought: 'needle thought text'),
        // A steer row continues the turn, so the reply above stays
        // non-terminal and keeps its body as a second, lower-ranked surface.
        user('needle steer', metadata: {'input_kind': 'steer'}),
      ]);
      final engine = SessionSearchQueryEngine(state.db);

      // One row carries two surfaces: the visible thought at ordinal 0 with
      // priority 2, and the non-terminal body at ordinal 1 with priority 3.
      final stored = state.db
          .select(
            'SELECT anchor_ordinal, candidate_priority FROM search_surfaces '
            'WHERE session_id = ? AND message_row_id = (SELECT MIN(id) FROM '
            "messages WHERE session_id = ? AND "
            "json_extract(data, '\$.role') = 'assistant') "
            'ORDER BY anchor_ordinal',
            ['s-two-surfaces', 's-two-surfaces'],
          )
          .map((row) => row.cast<String, Object?>())
          .toList(growable: false);
      expect([for (final surface in stored) surface['anchor_ordinal']], [0, 1]);
      expect(
        [for (final surface in stored) surface['candidate_priority']],
        [2, 3],
      );

      for (final (query, ordinal) in [
        ('needle thought', 0),
        ('needle body', 1),
      ]) {
        makeLegacy('s-two-surfaces');
        final legacy = engine
            .selectRows(SessionSearchRequest(query: query))
            .single;
        project('s-two-surfaces');
        final projected = engine
            .selectRows(SessionSearchRequest(query: query))
            .single;
        expect(projected['match_row_id'], legacy['match_row_id']);
        expect(projected['match_anchor_ordinal'], ordinal);
        expect(legacy['match_anchor_ordinal'], ordinal);
      }
    });

    test('a mixed database (some sessions projected) equals a fully '
        'projected one', () {
      makeLegacy('s-terminal');
      makeLegacy('s-tools');
      project('s-arabic');
      project('s-legacy-row');
      project('s-no-user-time');
      final mixed = [
        for (final query in queries)
          describe(db.searchSessions(SessionSearchRequest(query: query))),
      ];

      projectAll();
      final projected = [
        for (final query in queries)
          describe(db.searchSessions(SessionSearchRequest(query: query))),
      ];

      expect(projected, mixed);
    });

    test('cursor pages stay ordered, disjoint, and query-bound', () {
      projectAll();
      final first = db.searchSessions(
        SessionSearchRequest(query: 'alpha', limit: 2),
      );
      expect(first.hasMore, isTrue);
      final second = db.searchSessions(
        SessionSearchRequest(
          query: 'alpha',
          limit: 2,
          cursor: first.nextCursor,
        ),
      );
      final third = db.searchSessions(
        SessionSearchRequest(
          query: 'alpha',
          limit: 2,
          cursor: second.nextCursor,
        ),
      );
      final walked = [
        ...sessionIds(first),
        ...sessionIds(second),
        ...sessionIds(third),
      ];
      expect(walked.toSet(), hasLength(walked.length));
      expect(walked, [
        ...sessionIds(
          db.searchSessions(SessionSearchRequest(query: 'alpha', limit: 20)),
        ),
      ]);
      expect(
        () => db.searchSessions(
          SessionSearchRequest(
            query: 'beta',
            limit: 2,
            cursor: first.nextCursor,
          ),
        ),
        throwsArgumentError,
      );
    });

    test('order_at falls back to created_at', () {
      projectAll();
      final hits = db
          .searchSessions(SessionSearchRequest(query: 'alpha ordering'))
          .hits;
      expect(hits.single.session.sessionId, 's-no-user-time');
    });
  });

  // ── snippets ──────────────────────────────────────────────────────────────

  group('snippets', () {
    test('the snippet highlights the raw surface, not the normalized copy', () {
      saveSession('s1');
      db.replaceMessages('s1', [
        user('ignored'),
        assistant('The Alpha  Release   ANSWER'),
      ]);
      final hit = db
          .searchSessions(SessionSearchRequest(query: 'alpha release'))
          .hits
          .single;
      expect(hit.snippet, contains('Alpha'));
      expect(
        hit.snippet,
        isNot(contains('alpha release')),
        reason: 'the snippet keeps the message casing, not the normalized one',
      );
    });

    test('a thought match re-reads the thought field', () {
      saveSession('s1');
      db.replaceMessages('s1', [
        user('ignored'),
        assistant('final body', thought: 'Theta Thought'),
      ]);
      final hit = db
          .searchSessions(SessionSearchRequest(query: 'theta'))
          .hits
          .single;
      expect(hit.snippet, contains('Theta Thought'));
    });

    test('Arabic diacritics are preserved, never folded', () {
      saveSession('s1');
      db.replaceMessages('s1', [user('مُحَمَّدٌ هنا')]);
      project('s1');

      expect(
        db.searchSessions(SessionSearchRequest(query: 'مُحَمَّدٌ')).hits,
        hasLength(1),
      );
      expect(
        db.searchSessions(SessionSearchRequest(query: 'محمد')).hits,
        isEmpty,
        reason: 'folding diacritics would be a product change',
      );
    });

    test('a two-character Arabic needle and a two-character latin needle '
        'both match through the scan', () {
      saveSession('s-arabic');
      db.replaceMessages('s-arabic', [user('مرحبا لي')]);
      saveSession('s-latin');
      db.replaceMessages('s-latin', [user('AD alpha')]);
      projectAll();

      expect(sessionIds(db.searchSessions(SessionSearchRequest(query: 'لي'))), [
        's-arabic',
      ]);
      expect(sessionIds(db.searchSessions(SessionSearchRequest(query: 'ad'))), [
        's-latin',
      ]);
    });
  });

  // ── privacy ───────────────────────────────────────────────────────────────

  group('privacy', () {
    test('reasoning, tool payloads, and system text are unreachable', () {
      saveSession('s1');
      db.replaceMessages('s1', [
        Message(role: MessageRole.system, content: 'system secret omega'),
        user('visible body'),
        assistant(
          'visible answer',
          reasoning: 'reasoning secret omega',
          toolCalls: [
            ToolCall(
              id: 'c1',
              name: 'tool',
              arguments: const {'arg': 'tool secret omega'},
            ),
          ],
        ),
      ]);
      projectAll();

      expect(
        db.searchSessions(SessionSearchRequest(query: 'omega')).hits,
        isEmpty,
      );
    });

    test('the projection table has no column for hidden payloads', () {
      final columns = state.db
          .select('PRAGMA table_info(${SearchProjectionSchema.surfacesTable})')
          .map((row) => row['name'] as String)
          .toSet();
      expect(columns, {
        'surface_id',
        'session_id',
        'message_row_id',
        'surface_kind',
        'anchor_ordinal',
        'candidate_priority',
        'normalized_text',
        'source_field',
      });
    });
  });

  // ── progressive, resumable backfill ───────────────────────────────────────

  group('backfill', () {
    test('a legacy database is correct before, during, and after', () async {
      for (final id in ['b1', 'b2', 'b3']) {
        saveSession(id, title: 'title $id');
        db.replaceMessages(id, [user('needle $id')]);
        makeLegacy(id);
      }

      final before = describe(
        db.searchSessions(SessionSearchRequest(query: 'needle')),
      );
      expect(before.split('\n'), hasLength(3));

      final backfill = SearchProjectionBackfill(state, chunkSize: 1);
      expect(await backfill.runToCompletion(), 3);
      expect(
        describe(db.searchSessions(SessionSearchRequest(query: 'needle'))),
        before,
      );
      expect(SearchProjectionWriter.hasIncompleteSessions(state.db), isFalse);
      expect(
        state.db.select('SELECT COUNT(*) AS c FROM search_surfaces').first['c'],
        6,
        reason: 'three titles and three messages, no duplicates',
      );
    });

    test('an interrupted run resumes without duplicating rows', () async {
      for (final id in ['c1', 'c2', 'c3', 'c4']) {
        saveSession(id);
        db.replaceMessages(id, [user('needle $id')]);
        makeLegacy(id);
      }
      final expected = describe(
        db.searchSessions(SessionSearchRequest(query: 'needle')),
      );

      var yields = 0;
      final interrupted = SearchProjectionBackfill(
        state,
        chunkSize: 1,
        yieldToEventLoop: () async {
          yields++;
          if (yields == 2) {
            // Simulates a shutdown between chunks: the committed chunk stays,
            // the rest is still unindexed.
            throw _SimulatedCrash();
          }
          await Future<void>.delayed(Duration.zero);
        },
      );
      await expectLater(
        interrupted.runToCompletion(),
        throwsA(isA<_SimulatedCrash>()),
      );
      expect(
        state.db
            .select(
              'SELECT COUNT(*) AS c FROM search_projection_state '
              'WHERE complete = 1',
            )
            .first['c'],
        2,
      );
      expect(
        describe(db.searchSessions(SessionSearchRequest(query: 'needle'))),
        expected,
        reason: 'the fallback keeps the unindexed tail searchable',
      );

      final resumed = SearchProjectionBackfill(state, chunkSize: 1);
      expect(await resumed.runToCompletion(), 2);
      expect(
        describe(db.searchSessions(SessionSearchRequest(query: 'needle'))),
        expected,
      );
      expect(
        state.db.select('SELECT COUNT(*) AS c FROM search_surfaces').first['c'],
        4,
        reason: 'a resume rebuilds, never duplicates',
      );
    });

    test('a new session is complete from its first write', () {
      saveSession('fresh');
      expect(SearchProjectionWriter.hasIncompleteSessions(state.db), isFalse);
      db.replaceMessages('fresh', [user('needle')]);
      expect(
        db.searchSessions(SessionSearchRequest(query: 'needle')).hits,
        hasLength(1),
      );
    });
  });

  // ── non-append inserts ────────────────────────────────────────────────────

  group('non-append inserts', () {
    String sqlTuple(Map<String, Object?> row) =>
        '${row['match_row_id']}|${row['match_anchor_kind']}|'
        '${row['match_anchor_ordinal']}|${row['match_rank']}|'
        '${row['session_id']}';

    test('an insert below the session maximum re-derives its successor row', () {
      saveSession('gap', title: 'gap');
      db.replaceMessages('gap', [
        user('needle first'),
        assistant('needle reply'),
        user('needle steer', metadata: {'input_kind': 'steer'}),
        assistant('needle final'),
      ]);
      // The reply sits before a steer row, so it is not terminal: the pinned
      // statement only ends a turn when the next active row is a root user.
      final replyRow = state.db
          .select(
            "SELECT id FROM messages WHERE session_id = 'gap' AND "
            "json_extract(data, '\$.role') = 'assistant' AND "
            "json_extract(data, '\$.content') = 'needle reply'",
          )
          .first['id'] as int;
      final tailId = state.db
          .select(
            "SELECT MAX(id) AS m FROM messages WHERE session_id = 'gap'",
          )
          .first['m'] as int;

      // Remove the reply to open a hole below the newest row, then write a healed
      // reply into that hole: an importer does exactly this when it replays a
      // turn, and the id it lands on is not the session maximum.
      state.db.execute('DELETE FROM search_surfaces WHERE message_row_id = ?', [
        replyRow,
      ]);
      state.db.execute('DELETE FROM messages WHERE id = ?', [replyRow]);
      SearchProjectionWriter.repairPredecessor(
        state.db,
        sessionId: 'gap',
        beforeRowId: replyRow,
      );
      final healed = assistant(
        'needle healed reply',
        metadata: {'message_id': 'healed', 'turn_id': 't1'},
      );
      state.db.execute(
        'INSERT INTO messages (id, session_id, data, message_id, turn_id, '
        'history_status) VALUES (?, \'gap\', ?, \'healed\', \'t1\', \'active\')',
        [replyRow, jsonEncode(healed.toJson())],
      );
      expect(replyRow, lessThan(tailId));

      SqliteTransaction.runVoid(
        state.db,
        () => SearchProjectionWriter.syncRow(
          state.db,
          sessionId: 'gap',
          rowId: replyRow,
          message: healed,
          freshInsert: true,
        ),
      );

      // The row is followed by a steer row, so the pinned statement sees it as
      // a non-terminal body, never as a final answer. A writer that assumed
      // "insert is newest" would have written a final_answer surface here.
      final healedSurfaces = state.db
          .select(
            'SELECT surface_kind, candidate_priority FROM search_surfaces '
            'WHERE message_row_id = ?',
            [replyRow],
          )
          .map((row) => row.cast<String, Object?>())
          .toList(growable: false);
      expect(
        healedSurfaces.map((surface) => surface['surface_kind']),
        ['thought'],
      );
      expect(healedSurfaces.single['candidate_priority'], 3);
      final written = surfacesOf('gap')
          .where((surface) => surface['surface_kind'] != 'title')
          .toList(growable: false);

      final engine = SessionSearchQueryEngine(state.db);
      final incremental = engine
          .selectRows(SessionSearchRequest(query: 'healed'))
          .map(sqlTuple)
          .toList(growable: false);

      // An incremental write and a full rebuild must be indistinguishable.
      makeLegacy('gap');
      project('gap');
      expect(
        surfacesOf('gap')
            .where((surface) => surface['surface_kind'] != 'title')
            .toList(growable: false),
        written,
      );
      expect(
        engine
            .selectRows(SessionSearchRequest(query: 'healed'))
            .map(sqlTuple)
            .toList(growable: false),
        incremental,
      );
    });
  });

  // ── the two arms agree ────────────────────────────────────────────────────

  group('fallback arm', () {
    /// Every hit of [query], as one comparable string per hit.
    List<String> hitsFor(String query, {int limit = 20}) => db
        .searchSessions(SessionSearchRequest(query: query, limit: limit))
        .hits
        .map(
          (hit) =>
              '${hit.session.sessionId}|${hit.matchKind}|'
              '${hit.anchorEventId}|${hit.snippet}',
        )
        .toList(growable: false);

    /// The same fixture answered twice: once with every session projected (the
    /// SQL arm) and once with none of them (the Dart fallback arm). The two
    /// must agree on hits, rank, anchor, snippet, and order for every query.
    void expectArmsAgree(List<String> queries) {
      final projected = {
        for (final query in queries) query: hitsFor(query),
      };
      state.db.execute('DELETE FROM search_surfaces');
      state.db.execute('DELETE FROM search_projection_state');
      for (final query in queries) {
        expect(
          hitsFor(query),
          projected[query],
          reason: 'fallback differs from the projection for "$query"',
        );
      }
      projectAll();
      for (final query in queries) {
        expect(
          hitsFor(query),
          projected[query],
          reason: 're-projection changed "$query"',
        );
      }
    }

    test('every shape matches the projection exactly', () {
      saveSession('fb-upper', title: 'Release NOTES');
      db.replaceMessages('fb-upper', [
        user('ALPHA beta gamma'),
        assistant('ANSWER with ALPHA inside', thought: 'THOUGHT alpha'),
      ]);
      saveSession('fb-space', title: 'spaced');
      db.replaceMessages('fb-space', [
        user('alpha    beta\tgamma'),
        assistant('alpha\nbeta reply'),
      ]);
      saveSession('fb-arabic', title: 'خطة الإطلاق');
      db.replaceMessages('fb-arabic', [
        user('مرحبا لي'),
        assistant('الإطلاق الإصدار'),
      ]);
      saveSession('fb-arabic-diacritics', title: 'إطلاق');
      db.replaceMessages('fb-arabic-diacritics', [user('مَرْحَبًا')]);
      saveSession('fb-small', title: 'ab');
      db.replaceMessages('fb-small', [user('ab cd'), assistant('a b c')]);
      saveSession('fb-reasoning', title: 'hidden');
      db.replaceMessages('fb-reasoning', [
        user('nothing here'),
        assistant('plain reply', reasoning: 'alpha hidden'),
      ]);
      saveSession('fb-tool', title: 'tooled');
      db.replaceMessages('fb-tool', [
        user('alpha tool question'),
        assistant(
          'alpha tool body',
          toolCalls: [
            ToolCall(id: 'c1', name: 'tool', arguments: const {'q': 'alpha'}),
          ],
        ),
      ]);
      saveSession('fb-null-title');
      db.replaceMessages('fb-null-title', [user('alpha untitled')]);
      projectAll();

      expectArmsAgree(const [
        'alpha',
        'ALPHA',
        'alpha beta',
        'beta   gamma',
        'مرحبا',
        'لي',
        'الإطلاق',
        'مرحبا',
        'a',
        'ab',
        'cd',
        'hidden',
        'tool',
        'nothing-matches-me',
        'alpha tool',
        'release notes',
      ]);
    });

    test('a cursor page is identical from either arm', () {
      for (var index = 0; index < 6; index++) {
        saveSession('fb-page-$index', title: 'page $index');
        db.replaceMessages('fb-page-$index', [user('alpha page $index')]);
      }
      projectAll();
      final full = db.searchSessions(
        SessionSearchRequest(query: 'alpha', limit: 20),
      );
      state.db.execute('DELETE FROM search_surfaces');
      state.db.execute('DELETE FROM search_projection_state');
      final paged = <String>[];
      String? cursor;
      do {
        final page = db.searchSessions(
          SessionSearchRequest(query: 'alpha', limit: 2, cursor: cursor),
        );
        paged.addAll(page.hits.map((hit) => hit.session.sessionId));
        cursor = page.nextCursor;
        if (!page.hasMore) break;
      } while (cursor != null);
      expect(paged, full.hits.map((hit) => hit.session.sessionId).toList());
    });

    test('the fallback reads only the fields the definition reads', () {
      // A message whose reasoning contains the needle must not become a hit:
      // the projection never stored it, so the fallback must not invent it.
      saveSession('fb-only-reasoning', title: 'quiet');
      db.replaceMessages('fb-only-reasoning', [
        user('nothing visible'),
        assistant('plain answer', reasoning: 'alpha lives only here'),
      ]);
      expect(hitsFor('alpha'), isEmpty);
    });
  });

  // ── phase accounting ──────────────────────────────────────────────────────

  group('phase timings', () {
    test('counts what the fallback reads and never a value', () {
      saveSession('pt-one', title: 'alpha notes');
      db.replaceMessages('pt-one', [
        user('alpha one'),
        assistant('alpha two'),
      ]);
      saveSession('pt-two');
      db.replaceMessages('pt-two', [user('alpha three')]);
      // Writes project themselves; drop the projection to measure the fallback.
      state.db.execute('DELETE FROM search_surfaces');
      state.db.execute('DELETE FROM search_projection_state');
      final timings = SearchPhaseTimings();
      final engine = SessionSearchQueryEngine(state.db)..timings = timings;
      final result = engine.search(
        SessionSearchRequest(query: 'alpha', limit: 20),
      );

      expect(result.hits, hasLength(2));
      expect(timings.queries, 1);
      expect(timings.incompleteSessions, 2);
      expect(timings.messagesRead, 3);
      expect(timings.candidateRows, 2);
      expect(timings.projectionMicros, greaterThanOrEqualTo(0));
      expect(timings.totalMicros, greaterThanOrEqualTo(0));

      // Nothing in the sink can name a session, a term, or a field.
      final json = timings.toJson();
      expect(json.keys, isNotEmpty);
      for (final value in json.values) {
        expect(value, anyOf(isA<int>(), isA<double>()));
      }
    });

    test('costs nothing when no sink is attached', () {
      saveSession('pt-none');
      db.replaceMessages('pt-none', [user('alpha')]);
      final engine = SessionSearchQueryEngine(state.db);
      expect(engine.timings, isNull);
      expect(
        engine
            .search(SessionSearchRequest(query: 'alpha'))
            .hits
            .map((hit) => hit.session.sessionId),
        ['pt-none'],
      );
    });

    test('a projected session is answered without the fallback counters',
        () {
      saveSession('pt-projected');
      db.replaceMessages('pt-projected', [user('alpha projected')]);
      project('pt-projected');
      final timings = SearchPhaseTimings();
      SessionSearchQueryEngine(state.db)
        ..timings = timings
        ..search(SessionSearchRequest(query: 'alpha'));
      expect(timings.incompleteSessions, 0);
      expect(timings.messagesRead, 0);
      expect(timings.candidateRows, 1);
    });
  });

  // ── write atomicity ───────────────────────────────────────────────────────

  group('write atomicity', () {
    void rejectSurfaceWrites() {
      state.db.execute('''
        CREATE TRIGGER reject_surface_insert BEFORE INSERT ON search_surfaces
        BEGIN
          SELECT RAISE(ABORT, 'surface write rejected');
        END;
        ''');
    }

    test('a rejected surface write leaves no committed message row', () {
      saveSession('atomic');
      rejectSurfaceWrites();
      expect(
        () => MessageHistoryIdentity.persist(
          state.db,
          'atomic',
          user('needle atomic'),
        ),
        throwsA(isA<SqliteException>()),
      );
      expect(
        state.db
            .select("SELECT COUNT(*) AS c FROM messages WHERE session_id = 'atomic'")
            .first['c'],
        0,
        reason: 'the row and its projection are one unit',
      );

      // The connection is still usable: the failure rolled back one unit only.
      state.db.execute('DROP TRIGGER reject_surface_insert');
      MessageHistoryIdentity.persist(state.db, 'atomic', user('needle atomic'));
      expect(
        state.db
            .select("SELECT COUNT(*) AS c FROM messages WHERE session_id = 'atomic'")
            .first['c'],
        1,
      );
    });

    test('a rejected title surface leaves the stored title unchanged', () {
      saveSession('atomic-title', title: 'first title');
      rejectSurfaceWrites();
      expect(
        () => db.updateSessionTitle('atomic-title', 'second title'),
        throwsA(isA<SqliteException>()),
      );
      final stored = state.db
          .select("SELECT title FROM sessions WHERE session_id = 'atomic-title'")
          .first['title'];
      expect(stored, 'first title');
    });
  });

  group('machine entries', () {
    test('are not a searchable surface', () {
      final machine = Message(
        role: MessageRole.user,
        content: 'Background task t finished; output: needle',
        metadata: const {
          'message_id': 'background:t',
          MessageHistoryIdentity.originKindKey:
              MessageHistoryIdentity.backgroundResultOriginKind,
        },
      );

      expect(SearchSurfaceDefinition.forMessage(machine, next: null), isEmpty);
    });
  });
}

class _SimulatedCrash implements Exception {}
