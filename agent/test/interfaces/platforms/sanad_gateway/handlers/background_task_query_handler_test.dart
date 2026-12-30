// Task 927: the Agent is the Client's background task source. These tests pin
// the two reads (a session's live + one page of finished tasks, one task's
// output) over the durable task rows and the live registry, never over the
// loaded history window.
library;

import 'dart:async';
import 'dart:convert';

import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/engine/runtime/machine_entry_appender.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/evolution/models/session_history_page.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/background_task_query_handler.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/background_result_delivery.dart';
import 'package:test/test.dart';

/// No idle delivery may run while the deferred window is open.
class _NoAppender implements MachineEntryAppender {
  @override
  Future<void> appendMachineEntry(Message message) async =>
      throw StateError('unexpected delivery');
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

void main() {
  late AgentStateDatabase state;
  late SessionManager sessions;
  late PersistedRuntimeStateRepository persisted;
  late ToolBackgroundRegistry registry;
  late BackgroundTaskQueryHandler handler;
  late String sessionId;
  late String otherSessionId;

  setUp(() async {
    await getIt.reset();
    SessionManager.resetForTesting();
    state = AgentStateDatabase.inMemory();
    getIt.registerSingleton<AgentStateDatabase>(state);
    sessions = SessionManager();
    persisted = PersistedRuntimeStateRepository.fromState(state);
    registry = ToolBackgroundRegistry(repository: persisted.backgroundTasks);
    handler = BackgroundTaskQueryHandler(
      sessionManager: sessions,
      bridge: _EnvelopeBridge(),
      persistedState: persisted,
      backgroundTasks: registry,
    );
    sessionId = sessions.createSession('model-927').sessionId;
    otherSessionId = sessions.createSession('model-927').sessionId;
  });

  tearDown(() async {
    SessionManager.resetForTesting();
    await getIt.reset();
  });

  CanonicalEvent listEvent({
    String? forSession,
    String requestId = 'req-list',
    Object? limit,
    Object? cursor,
  }) => CanonicalEvent(
    type: CanonicalEventTypes.getBackgroundTasks,
    sessionId: forSession ?? sessionId,
    payload: {
      'request_id': requestId,
      'session_id': forSession ?? sessionId,
      'limit': ?limit,
      'cursor': ?cursor,
    },
  );

  Map<String, dynamic> payloadOf(Map<String, dynamic> envelope) =>
      Map<String, dynamic>.from(envelope['payload'] as Map);

  BackgroundToolTask moveLiveTask({
    String toolCallId = 'call-live',
    String toolName = 'shell_execute',
    String forSession = '',
    Map<String, dynamic> arguments = const {
      'command': 'sleep 300',
      'description': 'run the server',
    },
  }) {
    final task = registry.register(
      sessionId: forSession.isEmpty ? sessionId : forSession,
      toolCall: ToolCall(
        id: toolCallId,
        name: toolName,
        arguments: arguments,
      ),
      runId: 'run-1',
      generation: 1,
    );
    registry.move(task, future: Completer<ToolExecutionResult>().future);
    return task;
  }

  /// One delivered task: its durable row plus the second entry it delivered.
  void addFinishedTask({
    required String taskId,
    required DateTime at,
    DateTime? movedAt,
    String forSession = '',
    String toolName = 'shell_execute',
    Map<String, dynamic>? arguments,
    int? runtimeMs,
    String status = 'done',
    String body = 'Background task finished.\nTool: shell_execute\n\nOutput:\n'
        'listening on :3000',
  }) {
    final owner = forSession.isEmpty ? sessionId : forSession;
    persisted.backgroundTasks.insertTask(
      BackgroundToolTaskRecord(
        taskId: taskId,
        sessionId: owner,
        toolCallId: 'call-$taskId',
        toolName: toolName,
        runId: 'run-1',
        generation: 1,
        status: BackgroundToolTaskStatus.delivered,
        movedAt: movedAt ?? at.subtract(const Duration(minutes: 1)),
        resultMessageId: 'background:$taskId',
        createdAt: movedAt ?? at.subtract(const Duration(minutes: 1)),
        updatedAt: at,
      ),
    );
    MessageHistoryIdentity.persist(
      state.db,
      owner,
      Message(
        role: MessageRole.user,
        content: body,
        metadata: {
          'message_id': 'background:$taskId',
          'origin_kind': MessageHistoryIdentity.backgroundResultOriginKind,
          'background_task_id': taskId,
          'background_task_status': status,
          'background_tool_name': toolName,
          'background_tool_arguments': ?arguments,
          'background_runtime_ms': ?runtimeMs,
        },
      ),
    );
  }

  /// Settles one task whose second entry stays owed (a compaction holds
  /// delivery), the ordinary window while a turn is active.
  Future<({BackgroundTaskQueryHandler handler, String taskId})>
  settleWithOwedEntry({String resultText = 'listening on :3000'}) async {
    final delivery = BackgroundResultDeliveryService(
      repository: () => persisted.backgroundTasks,
      serializeOperation: <T>(String sessionId, Future<T> Function() action) =>
          action(),
      runnerFor: (_) => _NoAppender(),
      activeRunnerFor: (_) => null,
      isSessionBusy: (_) => false,
      isCompacting: (_) => true,
      hasQueued: (_) => false,
      drainQueue: (_) {},
      startWake: (_, _, _) async {},
      retryAfterCompaction: (_, _) {},
    );
    final query = BackgroundTaskQueryHandler(
      sessionManager: sessions,
      bridge: _EnvelopeBridge(),
      persistedState: persisted,
      backgroundTasks: registry,
      delivery: delivery,
    );
    const arguments = {
      'command': 'serve --port 3000',
      'description': 'run the server',
    };
    final task = registry.register(
      sessionId: sessionId,
      toolCall: ToolCall(
        id: 'call-window',
        name: 'shell_execute',
        arguments: arguments,
      ),
      runId: 'run-1',
      generation: 1,
    );
    registry.move(task, future: Completer<ToolExecutionResult>().future);
    persisted.backgroundTasks.transition(
      taskId: task.taskId,
      to: BackgroundToolTaskStatus.done,
      at: DateTime.utc(2026, 12, 28, 12),
    );
    delivery.onTaskSettled(
      task,
      ToolExecutionResult.text(resultText),
      BackgroundToolTaskStatus.done,
      runtime: const Duration(milliseconds: 1500),
    );
    await Future<void>.delayed(Duration.zero);
    return (handler: query, taskId: task.taskId);
  }

  group('a session\'s task list', () {
    test('a task that moved 100 messages ago still runs, so it is listed', () {
      final task = moveLiveTask();
      MessageHistoryIdentity.persist(
        state.db,
        sessionId,
        Message(
          role: MessageRole.tool,
          toolCallId: task.toolCallId,
          content: 'Still running in the background as task ${task.taskId}.',
        ),
      );
      for (var index = 0; index < 105; index++) {
        MessageHistoryIdentity.persist(
          state.db,
          sessionId,
          Message(role: MessageRole.assistant, content: 'turn $index'),
        );
      }
      // The first entry is outside the loaded tail page: the history window
      // cannot name the task, the durable source still does.
      final tail = sessions.getPersistedMessagePage(
        sessionId,
        limit: defaultSessionHistoryPageSize,
      );
      expect(
        tail.messages.any((persisted) => persisted.message.toolCallId == task.toolCallId),
        isFalse,
      );

      final payload = payloadOf(
        handler.buildListEnvelope(listEvent()),
      );
      final live = (payload[BackgroundTaskSourceWire.liveKey] as List)
          .cast<Map<String, dynamic>>();
      expect(live, hasLength(1));
      expect(live.single[BackgroundTaskSourceWire.taskId], task.taskId);
      expect(live.single[BackgroundTaskSourceWire.toolCallId], task.toolCallId);
      expect(live.single[BackgroundTaskSourceWire.state], 'running');
      expect(live.single[BackgroundTaskSourceWire.arguments], {
        'command': 'sleep 300',
        'description': 'run the server',
      });
      expect(live.single[BackgroundTaskSourceWire.startedAt], isNotEmpty);
      expect(live.single[BackgroundTaskSourceWire.movedAt], isNotEmpty);
      expect(
        live.single.containsKey(BackgroundTaskSourceWire.finishedAt),
        isFalse,
      );
      // The task's own tool row is not on the tail page, yet the live array
      // still names it from the durable row and the registry.
      expect(payload[BackgroundTaskSourceWire.finishedKey], isEmpty);
      expect(task.isMoved, isTrue);
    });

    test('25 finished tasks page 10, 10 and 5, newest first, each once', () {
      final base = DateTime.utc(2026, 12, 28, 8);
      for (var index = 0; index < 25; index++) {
        addFinishedTask(
          taskId: 'task-f$index',
          at: base.add(Duration(minutes: index)),
          arguments: {'command': 'echo $index'},
        );
      }
      final seen = <String>[];
      String? cursor;
      final pageSizes = <int>[];
      while (true) {
        final payload = payloadOf(
          handler.buildListEnvelope(listEvent(cursor: cursor)),
        );
        final finished = (payload[BackgroundTaskSourceWire.finishedKey] as List)
            .cast<Map<String, dynamic>>();
        pageSizes.add(finished.length);
        seen.addAll(
          finished.map((item) => item[BackgroundTaskSourceWire.taskId] as String),
        );
        if (payload[BackgroundTaskSourceWire.hasMoreKey] != true) {
          expect(payload.containsKey(BackgroundTaskSourceWire.nextCursorKey), isFalse);
          break;
        }
        cursor = payload[BackgroundTaskSourceWire.nextCursorKey] as String;
      }

      expect(pageSizes, [10, 10, 5]);
      expect(seen, hasLength(25));
      expect(seen.toSet(), hasLength(25));
      expect(
        seen,
        [for (var index = 24; index >= 0; index--) 'task-f$index'],
      );
    });

    test('a finished item carries its delivered state, runtime and arguments', () {
      final finishedAt = DateTime.utc(2026, 12, 28, 11, 2);
      final movedAt = finishedAt.subtract(const Duration(minutes: 4));
      addFinishedTask(
        taskId: 'task-done',
        at: finishedAt,
        movedAt: movedAt,
        arguments: const {'command': 'npm run dev', 'description': 'dev server'},
        runtimeMs: 300000,
        status: 'done',
      );

      final payload = payloadOf(handler.buildListEnvelope(listEvent()));
      final item =
          ((payload[BackgroundTaskSourceWire.finishedKey] as List).single
              as Map<String, dynamic>);

      expect(item[BackgroundTaskSourceWire.taskId], 'task-done');
      expect(item[BackgroundTaskSourceWire.toolCallId], 'call-task-done');
      expect(item[BackgroundTaskSourceWire.toolName], 'shell_execute');
      expect(item[BackgroundTaskSourceWire.state], 'done');
      expect(item[BackgroundTaskSourceWire.arguments], {
        'command': 'npm run dev',
        'description': 'dev server',
      });
      expect(item[BackgroundTaskSourceWire.runtimeMs], 300000);
      expect(
        item[BackgroundTaskSourceWire.finishedAt],
        '2026-12-28T11:02:00.000Z',
      );
      expect(
        item[BackgroundTaskSourceWire.movedAt],
        '2026-12-28T10:58:00.000Z',
      );
      expect(
        item[BackgroundTaskSourceWire.startedAt],
        '2026-12-28T10:57:00.000Z',
        reason: 'the call start is the finish minus the delivered runtime',
      );
      expect(
        item.keys.toSet().difference({
          ...BackgroundTaskSourceWire.requiredItemKeys,
          ...BackgroundTaskSourceWire.optionalItemKeys,
        }),
        isEmpty,
      );
    });

    test('finished holds shell tasks only, full pages across two pages', () {
      final base = DateTime.utc(2026, 12, 28, 8);
      final shellIds = <String>[];
      final interactiveIds = <String>[];
      // Every third finish is a question or a secret request.
      for (var index = 0; index < 25; index++) {
        final at = base.add(Duration(minutes: index));
        if (index % 3 == 1) {
          final id = 'task-asked-$index';
          interactiveIds.add(id);
          addFinishedTask(
            taskId: id,
            at: at,
            toolName: index.isEven
                ? 'system_ask_user'
                : 'system_request_secret',
            body: 'answered',
          );
        } else {
          final id = 'task-shell-$index';
          shellIds.add(id);
          addFinishedTask(taskId: id, at: at, runtimeMs: 1000);
        }
      }
      moveLiveTask(
        toolCallId: 'call-question',
        toolName: 'system_ask_user',
        arguments: const {'question': 'Which branch?'},
      );
      moveLiveTask(
        toolCallId: 'call-secret',
        toolName: 'system_request_secret',
        arguments: const {'fields': <Object>[]},
      );
      final waiting = moveLiveTask(toolCallId: 'call-waiting');
      registry.markAwaitingUser(waiting.taskId);

      final first = payloadOf(handler.buildListEnvelope(listEvent(limit: 10)));
      final firstFinished = (first[BackgroundTaskSourceWire.finishedKey] as List)
          .cast<Map<String, dynamic>>();
      expect(
        firstFinished.map(
          (item) => item[BackgroundTaskSourceWire.taskId],
        ),
        shellIds.reversed.take(10),
      );
      expect(first[BackgroundTaskSourceWire.hasMoreKey], isTrue);
      final cursor = first[BackgroundTaskSourceWire.nextCursorKey];
      expect(cursor, isA<String>());
      expect(
        firstFinished.every(
          (item) => item[BackgroundTaskSourceWire.toolName] == 'shell_execute',
        ),
        isTrue,
      );
      final liveNames = (first[BackgroundTaskSourceWire.liveKey] as List)
          .cast<Map<String, dynamic>>()
          .map((item) => item[BackgroundTaskSourceWire.toolName]);
      expect(liveNames, containsAll(<String>[
        'shell_execute',
        'system_ask_user',
        'system_request_secret',
      ]));

      persisted.backgroundTasks.transition(
        taskId: waiting.taskId,
        to: BackgroundToolTaskStatus.done,
        at: base.add(const Duration(hours: 1)),
      );
      final refreshed = payloadOf(handler.buildListEnvelope(listEvent(limit: 10)));
      expect((refreshed['finished'] as List).first['task_id'], waiting.taskId);
      expect((refreshed['live'] as List).map((item) => item['task_id']),
          isNot(contains(waiting.taskId)));

      final second = payloadOf(
        handler.buildListEnvelope(listEvent(limit: 10, cursor: cursor)),
      );
      final secondFinished =
          (second[BackgroundTaskSourceWire.finishedKey] as List)
              .cast<Map<String, dynamic>>();
      expect(
        secondFinished.map(
          (item) => item[BackgroundTaskSourceWire.taskId],
        ),
        shellIds.reversed.skip(10),
      );
      expect(secondFinished, hasLength(7));
      expect(second[BackgroundTaskSourceWire.hasMoreKey], isFalse);
      expect(
        second.containsKey(BackgroundTaskSourceWire.nextCursorKey),
        isFalse,
      );
      final listed = {
        ...firstFinished.map((item) => item[BackgroundTaskSourceWire.taskId]),
        ...secondFinished.map((item) => item[BackgroundTaskSourceWire.taskId]),
      };
      expect(listed.intersection(interactiveIds.toSet()), isEmpty);
      expect(listed, hasLength(shellIds.length));
    });

    test('a settled task whose entry is owed lists its state and arguments', () async {
      final pending = await settleWithOwedEntry();

      final payload = payloadOf(pending.handler.buildListEnvelope(listEvent()));
      final item =
          ((payload[BackgroundTaskSourceWire.finishedKey] as List).single
              as Map<String, dynamic>);

      expect(item[BackgroundTaskSourceWire.state], 'done');
      expect(item[BackgroundTaskSourceWire.arguments], {
        'command': 'serve --port 3000',
        'description': 'run the server',
      });
      expect(item[BackgroundTaskSourceWire.runtimeMs], 1500);
      expect(
        item[BackgroundTaskSourceWire.startedAt],
        '2026-12-28T11:59:58.500Z',
        reason: 'the call start is the finish minus the settled runtime',
      );
    });

    test('a cursor of another session is refused and a bad limit is typed', () {
      addFinishedTask(taskId: 'task-one', at: DateTime.utc(2026, 12, 28, 8));
      addFinishedTask(taskId: 'task-two', at: DateTime.utc(2026, 12, 28, 9));
      final first = payloadOf(
        handler.buildListEnvelope(listEvent(limit: 1)),
      );
      final cursor = first[BackgroundTaskSourceWire.nextCursorKey];
      expect(cursor, isA<String>());

      final wrongSession = payloadOf(
        handler.buildListEnvelope(
          listEvent(forSession: otherSessionId, cursor: cursor),
        ),
      );
      expect(wrongSession['error']['code'], 'invalid_cursor');

      final badLimit = payloadOf(
        handler.buildListEnvelope(listEvent(limit: 0)),
      );
      expect(badLimit['error']['code'], 'invalid_limit');

      final noSession = payloadOf(
        handler.buildListEnvelope(
          CanonicalEvent(
            type: CanonicalEventTypes.getBackgroundTasks,
            payload: const {'request_id': 'req-no-session'},
          ),
        ),
      );
      expect(noSession['error']['code'], 'invalid_request');
    });

    test('a secret request in the background carries names only, never a value', () {
      moveLiveTask(
        toolCallId: 'call-secret',
        toolName: 'system_request_secret',
        arguments: {
          'fields': [
            {
              'name': 'GITHUB_TOKEN',
              'label': 'GitHub token',
              'description': 'from the CI page',
            },
          ],
          'reason': 'push to the repository',
        },
      );

      final payload = payloadOf(handler.buildListEnvelope(listEvent()));
      final live = (payload[BackgroundTaskSourceWire.liveKey] as List).single
          as Map<String, dynamic>;
      expect(live[BackgroundTaskSourceWire.arguments], {
        'fields': ['GITHUB_TOKEN'],
      });
      expect(
        payload.toString(),
        isNot(contains('GitHub token')),
        reason: 'a label or a value the user would type never leaves the card',
      );
    });
  });

  group('one task\'s output', () {
    test('a running task answers its latest partial output, bounded to the tail', () {
      final task = moveLiveTask();
      registry.recordProgress(task.taskId, {
        'stdout': 'build line\n${'x' * 9000}END',
      });

      final payload = payloadOf(
        handler.buildOutputEnvelope(
          CanonicalEvent(
            type: CanonicalEventTypes.getBackgroundTaskOutput,
            sessionId: sessionId,
            payload: {
              'request_id': 'req-out',
              'session_id': sessionId,
              'task_id': task.taskId,
            },
          ),
        ),
      );

      expect(payload[BackgroundTaskSourceWire.state], 'running');
      expect(payload[BackgroundTaskSourceWire.taskId], task.taskId);
      final output = payload[BackgroundTaskSourceWire.output] as String;
      expect(output.length, BackgroundTaskQueryHandler.maxOutputChars);
      expect(output.endsWith('END'), isTrue);
      expect(payload[BackgroundTaskSourceWire.truncated], isTrue);
    });

    test('a settled task whose entry is owed still answers its output', () async {
      final pending = await settleWithOwedEntry();

      final payload = payloadOf(
        pending.handler.buildOutputEnvelope(
          CanonicalEvent(
            type: CanonicalEventTypes.getBackgroundTaskOutput,
            sessionId: sessionId,
            payload: {
              'request_id': 'req-owed',
              'session_id': sessionId,
              'task_id': pending.taskId,
            },
          ),
        ),
      );

      expect(payload[BackgroundTaskSourceWire.state], 'done');
      expect(payload[BackgroundTaskSourceWire.output], 'listening on :3000');
      expect(payload.containsKey(BackgroundTaskSourceWire.truncated), isFalse);
    });

    test('a settled task whose entry is owed keeps the same output bound', () async {
      final pending = await settleWithOwedEntry(
        resultText: 'build line\n${'x' * 9000}END',
      );

      final payload = payloadOf(
        pending.handler.buildOutputEnvelope(
          CanonicalEvent(
            type: CanonicalEventTypes.getBackgroundTaskOutput,
            sessionId: sessionId,
            payload: {'session_id': sessionId, 'task_id': pending.taskId},
          ),
        ),
      );

      final output = payload[BackgroundTaskSourceWire.output] as String;
      expect(output.length, BackgroundTaskQueryHandler.maxOutputChars);
      expect(output.endsWith('END'), isTrue);
      expect(payload[BackgroundTaskSourceWire.truncated], isTrue);
    });

    test(
      'a finished shell task keeps its JSON envelope and bounds only its output',
      () {
        final at = DateTime.utc(2026, 12, 28, 12);
        final stderr =
            'diagnostic ${'x' * 30}😀'
            '${'ي' * (BackgroundTaskQueryHandler.maxOutputChars - 12)}END';
        final hugeOutput = 'build starts\nSTDERR:\n$stderr';
        final envelope = jsonEncode({
          'output': hugeOutput,
          'duration_ms': 25,
          'exit_code': 0,
        });
        addFinishedTask(
          taskId: 'task-json-envelope',
          at: at,
          body:
              'Background task task-json-envelope finished.\n'
              'Tool: shell_execute\n\nOutput:\n$envelope',
        );

        final payload = payloadOf(
          handler.buildOutputEnvelope(
            CanonicalEvent(
              type: CanonicalEventTypes.getBackgroundTaskOutput,
              sessionId: sessionId,
              payload: {
                'request_id': 'req-json-envelope',
                'session_id': sessionId,
                'task_id': 'task-json-envelope',
              },
            ),
          ),
        );

        final output = payload[BackgroundTaskSourceWire.output] as String;
        final decoded = jsonDecode(output) as Map<String, dynamic>;
        expect(decoded['duration_ms'], 25);
        expect(decoded['exit_code'], 0);
        final inner = decoded['output'] as String;
        expect(
          inner.length,
          lessThanOrEqualTo(BackgroundTaskQueryHandler.maxOutputChars),
        );
        expect(
          inner,
          'STDERR:\n${'ي' * (BackgroundTaskQueryHandler.maxOutputChars - 12)}END',
        );
        expect(
          payload[BackgroundTaskSourceWire.truncated],
          isTrue,
          reason: 'the wire marks that the extracted output was cut',
        );
      },
    );

    test('a finished task answers its delivered result after a restart', () {
      final at = DateTime.utc(2026, 12, 28, 12);
      addFinishedTask(
        taskId: 'task-restart',
        at: at,
        runtimeMs: 12000,
        body: 'Background task task-restart finished.\nTool: shell_execute\n'
            'Command: npm test\nOutput:\n3 tests passed',
      );
      // A restarted daemon has no live registry entry to read.
      final restarted = BackgroundTaskQueryHandler(
        sessionManager: sessions,
        bridge: _EnvelopeBridge(),
        persistedState: persisted,
      );

      final payload = payloadOf(
        restarted.buildOutputEnvelope(
          CanonicalEvent(
            type: CanonicalEventTypes.getBackgroundTaskOutput,
            sessionId: sessionId,
            payload: {
              'request_id': 'req-restart',
              'session_id': sessionId,
              'task_id': 'task-restart',
            },
          ),
        ),
      );

      expect(payload[BackgroundTaskSourceWire.state], 'done');
      expect(payload[BackgroundTaskSourceWire.output], '3 tests passed');
      expect(payload.containsKey(BackgroundTaskSourceWire.truncated), isFalse);
    });

    test('a question card answer is its entry text, never a section', () {
      addFinishedTask(
        taskId: 'task-question',
        at: DateTime.utc(2026, 12, 28, 12),
        toolName: 'system_ask_user',
        status: 'done',
        body: 'Which branch should I deploy?',
      );

      final payload = payloadOf(
        handler.buildOutputEnvelope(
          CanonicalEvent(
            type: CanonicalEventTypes.getBackgroundTaskOutput,
            sessionId: sessionId,
            payload: {'session_id': sessionId, 'task_id': 'task-question'},
          ),
        ),
      );

      expect(
        payload[BackgroundTaskSourceWire.output],
        'Which branch should I deploy?',
      );
    });

    test('output cannot outlive a deleted conversation', () {
      final task = moveLiveTask();
      registry.recordProgress(task.taskId, {'stdout': 'old output'});
      sessions.deleteSession(sessionId);
      final payload = payloadOf(
        handler.buildOutputEnvelope(CanonicalEvent(
          type: CanonicalEventTypes.getBackgroundTaskOutput,
          sessionId: sessionId,
          payload: {'task_id': task.taskId},
        )),
      );
      expect(payload['error']?['code'], 'task_not_found');
    });

    test('a finished permission denial returns its recorded result', () {
      const refusal = 'Permission denied by user.';
      addFinishedTask(
        taskId: 'task-denied',
        at: DateTime.utc(2026, 12, 28, 12),
        status: 'error',
        body: refusal,
      );
      final payload = payloadOf(
        handler.buildOutputEnvelope(CanonicalEvent(
          type: CanonicalEventTypes.getBackgroundTaskOutput,
          sessionId: sessionId,
          payload: {'task_id': 'task-denied'},
        )),
      );
      expect(payload['output'], refusal);
    });

    test('a task of another session is not found, in either read', () {
      final foreign = moveLiveTask(
        toolCallId: 'call-foreign',
        forSession: otherSessionId,
      );
      addFinishedTask(
        taskId: 'task-foreign',
        at: DateTime.utc(2026, 12, 28, 9),
        forSession: otherSessionId,
      );

      final list = payloadOf(handler.buildListEnvelope(listEvent()));
      expect(list[BackgroundTaskSourceWire.liveKey], isEmpty);
      expect(list[BackgroundTaskSourceWire.finishedKey], isEmpty);

      final output = payloadOf(
        handler.buildOutputEnvelope(
          CanonicalEvent(
            type: CanonicalEventTypes.getBackgroundTaskOutput,
            sessionId: sessionId,
            payload: {'session_id': sessionId, 'task_id': foreign.taskId},
          ),
        ),
      );
      expect(output['error']['code'], 'task_not_found');

      final finished = payloadOf(
        handler.buildOutputEnvelope(
          CanonicalEvent(
            type: CanonicalEventTypes.getBackgroundTaskOutput,
            sessionId: sessionId,
            payload: {'session_id': sessionId, 'task_id': 'task-foreign'},
          ),
        ),
      );
      expect(finished['error']['code'], 'task_not_found');
    });
  });
}
