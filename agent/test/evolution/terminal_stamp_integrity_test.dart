// Task 111 G2: a committed terminal stamp survives later session-history
// rewrites made from a runner's in-memory (or cached) copy of the history.

import 'package:get_it/get_it.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/session_execution_state_coordinator.dart';
import 'package:sanad_agent/evolution/db/session_fork_copy.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:test/test.dart';

void main() {
  late AgentStateDatabase state;
  late SessionManager sessions;
  late PersistedRuntimeStateRepository repo;

  setUp(() {
    GetIt.I.reset();
    SessionManager.resetForTesting();
    state = AgentStateDatabase.inMemory();
    GetIt.I.registerSingleton<AgentStateDatabase>(state);
    sessions = SessionManager();
    repo = PersistedRuntimeStateRepository(state.db);
  });

  tearDown(() {
    SessionManager.resetForTesting();
    GetIt.I.reset();
  });

  /// Runs one turn through the same order the turn executor uses: the runner
  /// saves the reply with its statistics, then the owner commits the terminal.
  String commitTurn(
    String sessionId, {
    required String suffix,
    String? ingressReceivedAt,
    String? proposedCompletion,
  }) {
    final item = repo.admitWorkItem(
      workItemId: 'w-$suffix',
      sessionId: sessionId,
      requestId: 'req-$suffix',
    );
    expect(
      repo.bindRunOwnership(
        sessionId: sessionId,
        workItemId: item.workItemId,
        runId: 'run-$suffix',
        generation: 1,
      ),
      isTrue,
    );
    final history = sessions.getSession(sessionId)!.messages.toList()
      ..add(
        Message(
          role: MessageRole.user,
          content: 'question $suffix',
          metadata: {'request_id': 'req-$suffix'},
        ),
      )
      ..add(
        Message(
          role: MessageRole.assistant,
          content: 'answer $suffix',
          metadata: {
            'run_id': 'run-$suffix',
            'usage': const {'input_tokens': 3, 'output_tokens': 5},
            'received_at': ?ingressReceivedAt,
            'completed_at': ?proposedCompletion,
          },
        ),
      );
    sessions.saveSessionHistory(sessionId, history);
    final outcome = repo.commitTerminal(
      sessionId: sessionId,
      workItemId: item.workItemId,
      runId: 'run-$suffix',
      generation: 1,
      assistantResult: Message(
        role: MessageRole.assistant,
        content: 'answer $suffix',
        metadata: {
          'run_id': 'run-$suffix',
          'received_at': ?ingressReceivedAt,
          'completed_at': ?proposedCompletion,
        },
      ),
    );
    expect(outcome, TerminalCommitOutcome.committed);
    return item.workItemId;
  }

  Message durableAnswer(String sessionId, String suffix) => sessions.db
      .getMessages(sessionId)
      .singleWhere(
        (m) => m.role == MessageRole.assistant && m.content == 'answer $suffix',
      );

  test('a reload after the terminal commit observes the stamp', () {
    final sessionId = sessions.createSession('test-model').sessionId;
    final workItemId = commitTurn(sessionId, suffix: 'a');

    final reloaded = sessions
        .getSession(sessionId)!
        .messages
        .singleWhere((m) => m.role == MessageRole.assistant);
    expect(reloaded.metadata?['terminal_work_item_id'], workItemId);
  });

  test('the next turn history rewrite keeps the previous terminal stamp', () {
    final sessionId = sessions.createSession('test-model').sessionId;
    final firstWorkItem = commitTurn(sessionId, suffix: 'a');
    final secondWorkItem = commitTurn(sessionId, suffix: 'b');

    final first = durableAnswer(sessionId, 'a');
    expect(first.metadata?['terminal_work_item_id'], firstWorkItem);
    expect(first.metadata?['terminal_generation'], 1);
    expect(first.metadata?['usage'], isNotNull);
    expect(
      durableAnswer(sessionId, 'b').metadata?['terminal_work_item_id'],
      secondWorkItem,
    );
  });

  test('a rewrite from a stale in-memory copy cannot erase the stamp', () {
    final sessionId = sessions.createSession('test-model').sessionId;
    // A runner that captured history before the commit still holds the
    // unstamped copy of the reply.
    final staleCopy = sessions.getSession(sessionId)!.messages.toList();
    final workItemId = commitTurn(sessionId, suffix: 'a');
    final committed = durableAnswer(sessionId, 'a');
    final committedAt = committed.metadata?['completed_at'];
    expect(committedAt, isA<String>());
    final unstampedRunnerHistory = sessions.db
        .getMessages(sessionId)
        .map(
          (m) => m.role == MessageRole.assistant
              ? m.copyWith(
                  metadata: Map<String, dynamic>.of(m.metadata!)
                    ..remove('terminal_work_item_id')
                    ..remove('terminal_generation')
                    ..remove('completed_at'),
                )
              : m,
        )
        .toList();
    expect(staleCopy, isEmpty);

    sessions.saveSessionHistory(sessionId, unstampedRunnerHistory);

    final answer = durableAnswer(sessionId, 'a');
    expect(answer.metadata?['terminal_work_item_id'], workItemId);
    expect(answer.metadata?['terminal_generation'], 1);
    expect(answer.metadata?['completed_at'], committedAt);
  });

  test(
    'terminal commit stamps its own completed_at, never the ingress time',
    () {
      final sessionId = sessions.createSession('test-model').sessionId;
      // The user's send 2026-12-31T16:23:59Z rides turn metadata onto the
      // assistant row (received_at); the reply completes after the commit
      // samples its own clock, in a later minute.
      const ingress = '2026-12-31T16:23:59.000Z';
      final before = DateTime.now().toUtc();
      commitTurn(
        sessionId,
        suffix: 'b',
        ingressReceivedAt: ingress,
        proposedCompletion: '2026-01-01T00:00:00.000Z',
      );
      final after = DateTime.now().toUtc();

      final answer = durableAnswer(sessionId, 'b');
      final completedText = answer.metadata?['completed_at'] as String?;
      expect(completedText, isNotNull);
      expect(completedText, isNot(ingress));
      final completed = DateTime.parse(completedText!);
      expect(completed.isUtc, isTrue);
      expect(
        completed.isBefore(before.subtract(const Duration(seconds: 1))),
        isFalse,
      );
      expect(completed.isAfter(after.add(const Duration(seconds: 1))), isFalse);
    },
  );

  test('completion instant survives rewrite, repeated commit and fork', () {
    final sessionId = sessions.createSession('test-model').sessionId;
    final workItemId = commitTurn(sessionId, suffix: 'c');
    final committedAt = durableAnswer(sessionId, 'c').metadata?['completed_at'];
    expect(committedAt, isA<String>());

    // A rewrite whose copy already carries the terminal stamp but lost the
    // completion instant keeps the stored instant (no resampling).
    final stampedWithoutCompletion = sessions.db
        .getMessages(sessionId)
        .map(
          (m) => m.role == MessageRole.assistant
              ? m.copyWith(
                  metadata: Map<String, dynamic>.of(m.metadata!)
                    ..remove('completed_at'),
                )
              : m,
        )
        .toList();
    sessions.saveSessionHistory(sessionId, stampedWithoutCompletion);
    expect(
      durableAnswer(sessionId, 'c').metadata?['completed_at'],
      committedAt,
    );

    // A repeated terminal commit is a stale-owner no-op and resamples
    // nothing.
    final repeated = repo.commitTerminal(
      sessionId: sessionId,
      workItemId: workItemId,
      runId: 'run-c',
      generation: 1,
      assistantResult: Message(
        role: MessageRole.assistant,
        content: 'answer c',
        metadata: const {'run_id': 'run-c'},
      ),
    );
    expect(repeated, TerminalCommitOutcome.staleOwner);
    expect(
      durableAnswer(sessionId, 'c').metadata?['completed_at'],
      committedAt,
    );

    // A fork copy rewrites identity but keeps the stored instant.
    final forked = SessionForkCopy.rewritePrefix([
      durableAnswer(sessionId, 'c'),
    ]).single;
    expect(forked.metadata?['completed_at'], committedAt);
  });
}
