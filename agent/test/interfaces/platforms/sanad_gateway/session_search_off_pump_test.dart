// Off-pump conversation search: the single-flight request rule and the
// asynchronous search envelope.
//
// The isolate itself is not started here: the rules that decide what runs, what
// is superseded, and how a failure reaches the handler are transport-free, and
// these tests drive them directly.

import 'dart:async';

import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/models/session_search.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/search/session_search_executor.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/session_query_handler.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
import 'package:test/test.dart';

final DateTime _at = DateTime.utc(2026, 1, 1);

void main() {
  group('single-flight queue', () {
    late List<SearchQueuedRequest> dispatched;
    late SearchDispatchQueue queue;

    setUp(() {
      dispatched = [];
      queue = SearchDispatchQueue(dispatch: dispatched.add);
    });

    SessionSearchRequest request(String query) =>
        SessionSearchRequest(query: query);

    SessionSearchResult emptyResult() =>
        const SessionSearchResult(hits: [], hasMore: false);

    test('only one request is in flight and only one waits', () async {
      final first = queue.submit(request('one'));
      final second = queue.submit(request('two'));
      final third = queue.submit(request('three'));

      expect(dispatched.map((entry) => entry.request.query), ['one']);
      expect(queue.isBusy, isTrue);
      expect(queue.pendingCount, 1);

      // The displaced request is answered with the typed outcome, not a result.
      await expectLater(second, throwsA(isA<SearchSupersededException>()));

      queue.settle(dispatched.single.id, emptyResult());
      await first;
      expect(dispatched.map((entry) => entry.request.query), ['one', 'three']);

      queue.settle(dispatched.last.id, emptyResult());
      await third;
      expect(queue.isBusy, isFalse);
      expect(queue.pendingCount, 0);
    });

    test('a rejected request releases the queue for the pending one', () async {
      final first = queue.submit(request('one'));
      final second = queue.submit(request('two'));

      queue.reject(dispatched.single.id, const SearchFailedException('boom'));
      await expectLater(first, throwsA(isA<SearchFailedException>()));
      expect(dispatched.map((entry) => entry.request.query), ['one', 'two']);

      queue.settle(dispatched.last.id, emptyResult());
      await second;
    });

    test('a worker loss fails every accepted request', () async {
      final first = queue.submit(request('one'));
      final second = queue.submit(request('two'));

      queue.failAll(const SearchFailedException('worker_exit'));

      await expectLater(first, throwsA(isA<SearchFailedException>()));
      await expectLater(second, throwsA(isA<SearchFailedException>()));
      expect(queue.isBusy, isFalse);
      expect(queue.pendingCount, 0);
    });

    test('a late result for a settled request is ignored', () async {
      final first = queue.submit(request('one'));
      queue.settle(dispatched.single.id, emptyResult());
      await first;
      queue.settle(dispatched.single.id, emptyResult());
      expect(queue.isBusy, isFalse);
    });
  });

  group('search envelope', () {
    late AgentStateDatabase state;
    late SessionManager sessions;
    late SessionQueryHandler handler;
    late _ControlledExecutor executor;

    setUp(() async {
      await getIt.reset();
      SessionManager.resetForTesting();
      state = AgentStateDatabase.inMemory();
      getIt.registerSingleton<AgentStateDatabase>(state);
      sessions = SessionManager();
      executor = _ControlledExecutor();
      handler = SessionQueryHandler(
        sessionManager: sessions,
        bridge: _EnvelopeBridge(),
        searchExecutor: executor,
      );
      final at = _at;
      sessions.db.saveSession(
        SessionState(
          sessionId: 's1',
          model: 'model-1',
          title: 'alpha title',
          createdAt: at,
          updatedAt: at,
          lastUserMessageAt: at,
        ),
      );
      sessions.db.replaceMessages('s1', [
        Message(role: MessageRole.user, content: 'alpha body'),
      ]);
    });

    tearDown(() async {
      SessionManager.resetForTesting();
      await getIt.reset();
    });

    CanonicalEvent searchEvent(String query, {String id = 'search-1'}) =>
        CanonicalEvent(
          type: CanonicalEventTypes.searchSessions,
          payload: {'request_id': id, 'query': query},
        );

    test(
      'the session list answers while the search is still outstanding',
      () async {
        final pending = handler.buildSearchEnvelopeAsync(searchEvent('alpha'));
        expect(executor.pending, 1);

        // A different query path is answered on the same handler while the search
        // future is incomplete; the search never blocks it.
        final list = handler.buildThreadsEnvelope(
          CanonicalEvent(
            type: CanonicalEventTypes.getSessions,
            payload: const {'request_id': 'list-1'},
          ),
        );
        expect((list['payload'] as Map)['sessions'], hasLength(1));

        executor.complete(
          SessionSearchResult(
            hits: [
              SessionSearchHit(
                session: SessionState(
                  sessionId: 's1',
                  model: 'model-1',
                  createdAt: _at,
                  updatedAt: _at,
                ),
                matchKind: SessionSearchMatchKind.content,
              ),
            ],
            hasMore: false,
          ),
        );
        final envelope = await pending;
        expect((envelope['payload'] as Map)['results'], hasLength(1));
      },
    );

    test('a superseded search answers with a typed empty result', () async {
      executor.error = const SearchSupersededException();
      final envelope = await handler.buildSearchEnvelopeAsync(
        searchEvent('alpha'),
      );
      final payload = envelope['payload'] as Map;
      expect(payload['results'], isEmpty);
      expect((payload['error'] as Map)['code'], 'search_superseded');
    });

    test('a worker failure answers with the generic failure code', () async {
      executor.error = const SearchFailedException('worker_exit');
      final envelope = await handler.buildSearchEnvelopeAsync(
        searchEvent('alpha'),
      );
      final payload = envelope['payload'] as Map;
      expect((payload['error'] as Map)['code'], 'session_search_failed');
    });

    test('an invalid request never reaches the executor', () async {
      final envelope = await handler.buildSearchEnvelopeAsync(
        CanonicalEvent(
          type: CanonicalEventTypes.searchSessions,
          payload: const {'request_id': 'bad', 'query': '   '},
        ),
      );
      expect(
        ((envelope['payload'] as Map)['error'] as Map)['code'],
        'invalid_search_request',
      );
      expect(executor.pending, 0);
    });
  });
}

class _ControlledExecutor implements SessionSearchExecutor {
  Completer<SessionSearchResult>? _completer;
  Object? error;
  int pending = 0;

  @override
  Future<SessionSearchResult> search(SessionSearchRequest request) {
    pending++;
    final failure = error;
    if (failure != null) return Future<SessionSearchResult>.error(failure);
    final completer = Completer<SessionSearchResult>();
    _completer = completer;
    return completer.future;
  }

  void complete(SessionSearchResult result) => _completer!.complete(result);

  @override
  Future<void> dispose() async {}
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
