import 'package:sanad_agent/core/models/llm_finish_reason.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:test/test.dart';

import 'turn_stage_trace_review_fixture.dart';

const int _rows = 486;

List<Message> _longHistory() => List<Message>.generate(_rows, (index) {
  final turn = index ~/ 2 + 1;
  final isUser = index.isEven;
  return Message(
    role: isUser ? MessageRole.user : MessageRole.assistant,
    content: '${isUser ? 'u' : 'a'}$turn',
    finishReason: LLMFinishReason.stop,
    metadata: {
      'message_id': 'seed-${isUser ? 'u' : 'a'}-$turn',
      'turn_id': 'seed-t-$turn',
      if (isUser) 'request_id': 'seed-req-$turn',
      if (isUser) 'input_kind': 'root_turn',
    },
  );
});

Map<String, String> _fields(String line) {
  final fields = <String, String>{};
  for (final token in line.split(' ').skip(1)) {
    final separator = token.indexOf('=');
    if (separator <= 0) continue;
    fields[token.substring(0, separator)] = token.substring(separator + 1);
  }
  return fields;
}

List<(String, Map<String, String>)> _parsedStages(List<String> lines) {
  final parsed = <(String, Map<String, String>)>[];
  for (final line in lines) {
    if (!line.startsWith('turn_stage ')) continue;
    final fields = _fields(line);
    parsed.add((fields['stage']!, fields));
  }
  return parsed;
}

void main() {
  test(
    'admission durable lookups stay bounded on a long session history',
    () async {
      final harness = await TurnTraceTestHarness.create(
        traceEnabled: true,
        mcpServerCount: 0,
        mcpDelay: Duration.zero,
        initialMessages: _longHistory(),
        adapter: TurnTraceTestAdapter('answer'),
      );
      final capture = TurnTraceTestLogCapture();
      try {
        await harness.orchestrator.handleEvent(
          harness.buildEvent(
            requestId: 'req-lookup-cold',
            message: 'cold turn',
          ),
        );
        await Future<void>.delayed(Duration.zero);

        final parsed = _parsedStages(capture.lines);
        final preLookup = parsed
            .firstWhere((entry) => entry.$1 == 'find_durable_message')
            .$2;
        final postLookup = parsed
            .firstWhere((entry) => entry.$1 == 'post_commit_lookup')
            .$2;

        expect(
          int.parse(preLookup['rows']!),
          lessThanOrEqualTo(1),
          reason: 'pre-admission lookup must not scan the full history',
        );
        // The idle admission already stored the root row before the executor
        // looks it up, so the bounded pre-lookup now finds it.
        expect(preLookup['found'], equals('true'));
        expect(
          int.parse(postLookup['rows']!),
          lessThanOrEqualTo(1),
          reason: 'post-commit lookup must not scan the full history',
        );
        expect(postLookup['found'], equals('true'));
      } finally {
        await capture.dispose();
        await harness.dispose();
      }
    },
  );

  group('bounded durable lookups keep full-history parity', () {
    late AgentStateDatabase state;
    late SessionDB db;

    SessionState session(String id) {
      final now = DateTime.parse('2026-08-30T00:00:00Z');
      return SessionState(
        sessionId: id,
        model: 'model',
        createdAt: now,
        updatedAt: now,
      );
    }

    /// The pre-639b admission scan, kept as the parity oracle.
    Message? legacyFindDurableMessage(
      List<Message> messages, {
      required MessageRole role,
      String? requestId,
      String? runId,
    }) {
      for (final message in messages.reversed) {
        if (message.role != role) continue;
        final metadata = message.metadata;
        if (requestId != null && metadata?['request_id'] == requestId) {
          return message;
        }
        if (runId != null && metadata?['run_id'] == runId) return message;
      }
      return null;
    }

    String? legacyLatestTurnId(List<Message> messages) {
      for (final message in messages.reversed) {
        final turnId = MessageHistoryIdentity.read(message).turnId;
        if (turnId.isNotEmpty) return turnId;
      }
      return null;
    }

    void expectParity(String sessionId, {String? requestId, String? runId}) {
      final all = db.getMessages(sessionId);
      expect(
        db
            .messageRepository
            .latestActiveDurableMessage(
              sessionId: sessionId,
              role: MessageRole.assistant,
              runId: runId,
            )
            ?.metadata,
        legacyFindDurableMessage(
          all,
          role: MessageRole.assistant,
          runId: runId,
        )?.metadata,
      );
      expect(
        db.messageRepository.latestActiveTurnId(sessionId),
        legacyLatestTurnId(all),
      );
    }

    setUp(() {
      state = AgentStateDatabase.inMemory();
      db = SessionDB.fromState(state);
    });

    tearDown(() {
      db.dispose();
      state.dispose();
    });

    test('request_id and run_id return the newest matching active row', () {
      db.saveSession(session('s-identity'));
      db.replaceMessages('s-identity', [
        Message(
          role: MessageRole.user,
          content: 'first',
          metadata: const {
            'message_id': 'm-u1',
            'turn_id': 'turn-1',
            'request_id': 'req-1',
            'input_kind': 'root_turn',
          },
        ),
        Message(
          role: MessageRole.assistant,
          content: 'first answer',
          finishReason: LLMFinishReason.stop,
          metadata: const {
            'message_id': 'm-a1',
            'turn_id': 'turn-1',
            'run_id': 'run-1',
          },
        ),
        Message(
          role: MessageRole.user,
          content: 'second',
          metadata: const {
            'message_id': 'm-u2',
            'turn_id': 'turn-2',
            'request_id': 'req-2',
            'input_kind': 'root_turn',
          },
        ),
        Message(
          role: MessageRole.assistant,
          content: 'second answer',
          finishReason: LLMFinishReason.stop,
          metadata: const {
            'message_id': 'm-a2',
            'turn_id': 'turn-2',
            'run_id': 'run-2',
          },
        ),
      ]);

      final repo = db.messageRepository;
      expect(
        repo
            .latestActiveDurableMessage(
              sessionId: 's-identity',
              role: MessageRole.user,
              requestId: 'req-1',
            )!
            .metadata?['message_id'],
        'm-u1',
      );
      expect(
        repo
            .latestActiveDurableMessage(
              sessionId: 's-identity',
              role: MessageRole.assistant,
              runId: 'run-1',
            )!
            .metadata?['message_id'],
        'm-a1',
      );
      expect(
        repo
            .latestActiveDurableMessage(
              sessionId: 's-identity',
              role: MessageRole.assistant,
              runId: 'missing-run',
            ),
        isNull,
      );
      expect(repo.latestActiveTurnId('s-identity'), 'turn-2');
      expectParity('s-identity', runId: 'run-2');
    });

    test('superseded rows never satisfy either bounded lookup', () {
      db.saveSession(session('s-superseded'));
      db.replaceMessages('s-superseded', [
        Message(
          role: MessageRole.user,
          content: 'older',
          metadata: const {
            'message_id': 'm-old',
            'turn_id': 'turn-old',
            'request_id': 'req-old',
            'input_kind': 'root_turn',
          },
        ),
        Message(
          role: MessageRole.assistant,
          content: 'older answer',
          metadata: const {
            'message_id': 'm-old-a',
            'turn_id': 'turn-old',
            'run_id': 'run-old',
          },
        ),
      ]);
      state.db.execute(
        "UPDATE messages SET history_status = 'superseded' "
        'WHERE session_id = ?',
        ['s-superseded'],
      );
      final repo = db.messageRepository;
      expect(
        repo.latestActiveDurableMessage(
          sessionId: 's-superseded',
          role: MessageRole.user,
          requestId: 'req-old',
        ),
        isNull,
      );
      expect(
        repo.latestActiveDurableMessage(
          sessionId: 's-superseded',
          role: MessageRole.assistant,
          runId: 'run-old',
        ),
        isNull,
      );
      expect(repo.latestActiveTurnId('s-superseded'), isNull);
      expectParity('s-superseded', runId: 'run-old');
    });

    test('legacy column-less rows match their stored metadata', () {
      db.saveSession(session('s-legacy'));
      state.db.execute(
        '''
        INSERT INTO messages (session_id, data, history_status)
        VALUES (?, ?, 'active'), (?, ?, 'active')
        ''',
        [
          's-legacy',
          '{"role":"user","content":"legacy root","metadata":'
              '{"message_id":"m-legacy","turn_id":"turn-legacy",'
              '"request_id":"req-legacy","input_kind":"root_turn"}}',
          's-legacy',
          '{"role":"assistant","content":"legacy answer","metadata":'
              '{"message_id":"m-legacy-a","turn_id":"turn-legacy",'
              '"run_id":"run-legacy"}}',
        ],
      );
      final repo = db.messageRepository;
      final foundUser = repo.latestActiveDurableMessage(
        sessionId: 's-legacy',
        role: MessageRole.user,
        requestId: 'req-legacy',
      );
      expect(foundUser?.metadata?['message_id'], 'm-legacy');
      expect(foundUser?.metadata?['turn_id'], 'turn-legacy');
      expect(
        repo
            .latestActiveDurableMessage(
              sessionId: 's-legacy',
              role: MessageRole.assistant,
              runId: 'run-legacy',
            )!
            .metadata?['message_id'],
        'm-legacy-a',
      );
      expect(repo.latestActiveTurnId('s-legacy'), 'turn-legacy');
      expectParity('s-legacy', runId: 'run-legacy');
    });

    test('identity columns outrank stale JSON metadata like row decoding', () {
      db.saveSession(session('s-column'));
      db.replaceMessages('s-column', [
        Message(
          role: MessageRole.user,
          content: 'root',
          metadata: const {
            'message_id': 'm-col-u',
            'turn_id': 'turn-col',
            'request_id': 'req-column',
            'input_kind': 'root_turn',
          },
        ),
        Message(
          role: MessageRole.assistant,
          content: 'answer',
          metadata: const {
            'message_id': 'm-col-a',
            'turn_id': 'turn-col',
            'run_id': 'run-column',
          },
        ),
      ]);
      state.db.execute(
        '''
        UPDATE messages
        SET request_id = 'req-overridden', turn_id = 'turn-column',
            data = json_set(data, '\$.metadata.request_id', 'req-stale')
        WHERE session_id = ? AND message_id = 'm-col-u'
        ''',
        ['s-column'],
      );
      state.db.execute(
        '''
        UPDATE messages
        SET turn_id = 'turn-column',
            data = json_set(data, '\$.metadata.turn_id', 'turn-stale')
        WHERE session_id = ? AND message_id = 'm-col-a'
        ''',
        ['s-column'],
      );
      final repo = db.messageRepository;
      expect(
        repo.latestActiveDurableMessage(
          sessionId: 's-column',
          role: MessageRole.user,
          requestId: 'req-overridden',
        )?.metadata?['message_id'],
        'm-col-u',
      );
      expect(
        repo.latestActiveDurableMessage(
          sessionId: 's-column',
          role: MessageRole.user,
          requestId: 'req-stale',
        ),
        isNull,
      );
      expect(repo.latestActiveTurnId('s-column'), 'turn-column');
      expectParity('s-column');
    });

    test(
      'legacy column-less boolean turn id keeps Dart string parity, not SQL 1/0',
      () {
        db.saveSession(session('s-legacy-bool'));
        state.db.execute(
          '''
          INSERT INTO messages (session_id, data, history_status)
          VALUES (?, ?, 'active'), (?, ?, 'active')
          ''',
          [
            's-legacy-bool',
            '{"role":"user","content":"legacy bool","metadata":'
                '{"message_id":"m-bool-u","turn_id":true}}',
            's-legacy-bool',
            '{"role":"assistant","content":"legacy false","metadata":'
                '{"message_id":"m-bool-a","turn_id":false}}',
          ],
        );
        final repo = db.messageRepository;
        expect(repo.latestActiveTurnId('s-legacy-bool'), 'false');
        expect(
          db.getMessages('s-legacy-bool').last.metadata?['turn_id'],
          false,
          reason: 'the SQL column stays unset on this legacy row',
        );
        expect(repo.latestActiveTurnId('s-legacy-bool'), isNot('0'));
        expectParity('s-legacy-bool');
      },
    );

    test(
      'legacy column-less boolean turn id on the newest row beats SQL 1/0',
      () {
        db.saveSession(session('s-legacy-bool-newest'));
        state.db.execute(
          '''
          INSERT INTO messages (session_id, data, history_status)
          VALUES (?, ?, 'active')
          ''',
          [
            's-legacy-bool-newest',
            '{"role":"assistant","content":"legacy true","metadata":'
                '{"message_id":"m-bool-true","turn_id":true}}',
          ],
        );
        expect(
          db.messageRepository.latestActiveTurnId('s-legacy-bool-newest'),
          'true',
        );
        expect(
          db.messageRepository.latestActiveTurnId('s-legacy-bool-newest'),
          isNot('1'),
        );
        expectParity('s-legacy-bool-newest');
      },
    );

    test('legacy rows without any turn id fall back to null', () {
      db.saveSession(session('s-no-turn'));
      state.db.execute(
        '''
        INSERT INTO messages (session_id, data, history_status)
        VALUES (?, ?, 'active')
        ''',
        ['s-no-turn', '{"role":"user","content":"bare"}'],
      );
      expect(
        db.messageRepository.latestActiveTurnId('s-no-turn'),
        isNull,
      );
      expect(
        db.messageRepository.latestActiveDurableMessage(
          sessionId: 's-no-turn',
          role: MessageRole.user,
          requestId: 'any',
        ),
        isNull,
      );
    });
  });
}
