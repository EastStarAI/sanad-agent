import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/data/mappers/tool_execution_started_mapper.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_state.dart';

void main() {
  group('ConversationState streaming text merging', () {
    test('does not drop delta chunks whose text is a prefix of accumulated text in auto mode', () {
      final state = ConversationState(thinkingStreamMode: ThinkingStreamMode.auto);

      // Start with text that begins with '**'
      state.apply(
        CanonicalEvent(
          id: 'thinking_1',
          kind: EventKind.thinking,
          status: EventStatus.running,
          text: '**23 سبتمبر، 01:43:50 UTC:** انتهى المنفذ السابق بمهلة تشغيل `timeout` ورمز ',
          timestamp: DateTime.now(),
        ),
      );

      // Next chunk is '**' (to start bolding 124)
      state.apply(
        CanonicalEvent(
          id: 'thinking_1',
          kind: EventKind.thinking,
          status: EventStatus.running,
          text: '**',
          timestamp: DateTime.now(),
        ),
      );

      expect(
        state.events.single.text,
        '**23 سبتمبر، 01:43:50 UTC:** انتهى المنفذ السابق بمهلة تشغيل `timeout` ورمز **',
      );

      // Next chunk is '124'
      state.apply(
        CanonicalEvent(
          id: 'thinking_1',
          kind: EventKind.thinking,
          status: EventStatus.running,
          text: '124',
          timestamp: DateTime.now(),
        ),
      );

      // Next chunk is '**' (to close bolding 124)
      state.apply(
        CanonicalEvent(
          id: 'thinking_1',
          kind: EventKind.thinking,
          status: EventStatus.running,
          text: '**',
          timestamp: DateTime.now(),
        ),
      );

      expect(
        state.events.single.text,
        '**23 سبتمبر، 01:43:50 UTC:** انتهى المنفذ السابق بمهلة تشغيل `timeout` ورمز **124**',
      );
    });

    test('supports cumulative snapshot stream where incoming starts with existing', () {
      final state = ConversationState(thinkingStreamMode: ThinkingStreamMode.auto);

      state.apply(
        CanonicalEvent(
          id: 'thinking_1',
          kind: EventKind.thinking,
          status: EventStatus.running,
          text: 'Hello',
          timestamp: DateTime.now(),
        ),
      );

      state.apply(
        CanonicalEvent(
          id: 'thinking_1',
          kind: EventKind.thinking,
          status: EventStatus.running,
          text: 'Hello World',
          timestamp: DateTime.now(),
        ),
      );

      expect(state.events.single.text, 'Hello World');
    });

    test('delta mode strictly appends incoming text', () {
      final state = ConversationState(thinkingStreamMode: ThinkingStreamMode.delta);

      state.apply(
        CanonicalEvent(
          id: 'thinking_1',
          kind: EventKind.thinking,
          status: EventStatus.running,
          text: 'Part 1: ',
          timestamp: DateTime.now(),
        ),
      );

      state.apply(
        CanonicalEvent(
          id: 'thinking_1',
          kind: EventKind.thinking,
          status: EventStatus.running,
          text: 'Part ',
          timestamp: DateTime.now(),
        ),
      );

      expect(state.events.single.text, 'Part 1: Part ');
    });
  });

  group('ConversationState tool execution merging', () {
    test('preserves start timestamp and computes runtimeMs when tool_result merges into running tool_use', () {
      final state = ConversationState();
      final startTime = DateTime(2026, 1, 1, 10, 0, 0);
      final finishTime = DateTime(2026, 1, 1, 10, 0, 3); // 3 seconds later

      // tool_use arrives (running)
      state.apply(
        CanonicalEvent(
          id: 'call_1',
          toolCallId: 'call_1',
          kind: EventKind.toolCall,
          status: EventStatus.running,
          tool: {'name': 'shell_execute', 'input': {'command': 'ls'}},
          timestamp: startTime,
        ),
      );

      expect(state.events.single.status, EventStatus.running);
      expect(state.events.single.runtimeMs, isNull);
      expect(state.events.single.timestamp, startTime);

      // tool_result arrives (done)
      state.apply(
        CanonicalEvent(
          id: 'call_1',
          toolCallId: 'call_1',
          kind: EventKind.toolCall,
          status: EventStatus.done,
          tool: {'output': 'files.txt'},
          timestamp: finishTime,
        ),
      );

      final merged = state.events.single;
      expect(merged.status, EventStatus.done);
      expect(merged.timestamp, startTime); // start timestamp preserved!
      expect(merged.runtimeMs, 3000); // 3000ms computed!
      expect(merged.tool?['name'], 'shell_execute');
      expect(merged.tool?['output'], 'files.txt');
    });

    test(
      'a moved placeholder accepts its matching task terminal background state',
      () {
        final state = ConversationState();
        final movedAt = DateTime(2026, 1, 1, 10, 0, 0);
        // The real first entry: a completed tool result that already carries
        // `isError: false` and the task's nonterminal background state.
        state.apply(
          CanonicalEvent(
            id: 'call-1-first-entry',
            toolCallId: 'call-1',
            kind: EventKind.toolCall,
            status: EventStatus.done,
            tool: const {
              'name': 'system_ask_user',
              'isError': false,
              'output': 'Still running in the background as task task-1.',
            },
            timestamp: movedAt,
            metadata: const {
              'background': {'state': 'awaiting_user', 'task_id': 'task-1'},
            },
          ),
        );
        // The real result of the same call: equally terminal, with the task's
        // terminal state and the answer the model received.
        state.apply(
          CanonicalEvent(
            id: 'call-1-real-result',
            toolCallId: 'call-1',
            kind: EventKind.toolCall,
            status: EventStatus.done,
            tool: const {'isError': false, 'output': 'README.md'},
            timestamp: movedAt.add(const Duration(seconds: 2)),
            metadata: const {
              'background': {'state': 'done', 'task_id': 'task-1'},
            },
          ),
        );

        final settled = state.events.single;
        expect(settled.background?.state, 'done');
        expect(settled.tool?['output'], 'README.md');

        // Ordinary tool precedence stays: a terminal row that already carries
        // an error flag is not enriched by another versionless terminal result
        // of a different task.
        state.apply(
          CanonicalEvent(
            id: 'stale-result',
            toolCallId: 'call-1',
            kind: EventKind.toolCall,
            status: EventStatus.done,
            tool: const {'isError': false, 'output': 'stale output'},
            timestamp: movedAt.add(const Duration(seconds: 3)),
            metadata: const {
              'background': {'state': 'done', 'task_id': 'task-2'},
            },
          ),
        );
        expect(state.events.single.tool?['output'], 'README.md');
        expect(state.events.single.background?.taskId, 'task-1');
      },
    );

    test(
      'a foreign task terminal state never replaces a live moved task',
      () {
        final state = ConversationState();
        final movedAt = DateTime(2026, 1, 1, 10, 0, 0);
        state.apply(
          CanonicalEvent(
            id: 'call-1-first-entry',
            toolCallId: 'call-1',
            kind: EventKind.toolCall,
            status: EventStatus.done,
            tool: const {
              'name': 'shell_execute',
              'isError': false,
              'output': 'Still running in the background as task task-1.',
            },
            timestamp: movedAt,
            metadata: const {
              'background': {'state': 'running', 'task_id': 'task-1'},
            },
          ),
        );
        // Ordinary precedence accepts a terminal error over the versionless
        // row, but the block belongs to task-1, which is still live.
        state.apply(
          CanonicalEvent(
            id: 'foreign-result',
            toolCallId: 'call-1',
            kind: EventKind.toolCall,
            status: EventStatus.error,
            tool: const {'isError': true, 'output': 'foreign task failed'},
            timestamp: movedAt.add(const Duration(seconds: 2)),
            metadata: const {
              'background': {'state': 'error', 'task_id': 'task-2'},
            },
          ),
        );

        final row = state.events.single;
        expect(row.background?.taskId, 'task-1');
        expect(row.background?.state, 'running');
      },
    );
  });

  test('an additive execution_started event folds into the running tool row', () {
    final state = ConversationState();
    final ts = DateTime.utc(2026, 12, 31);
    final live = toolExecutionStartedEvent(
      const {
        'session_id': 'session-1',
        'tool_call_id': 'call-1',
        'tool': 'generate_image',
        'run_id': 'run-1',
      },
    );
    expect(live, isNotNull);
    expect(live!.id, 'tool_call-1');
    expect(live.status, EventStatus.running);
    expect(live.tool?['execution_started'], isTrue);

    state.apply(
      CanonicalEvent(
        id: 'tool_call-1',
        kind: EventKind.toolCall,
        status: EventStatus.running,
        text: '',
        tool: {'name': 'generate_image', 'input': '{"prompt":"forest"}'},
        toolCallId: 'call-1',
        sessionId: 'session-1',
        timestamp: ts,
      ),
    );
    state.apply(live);
    final row = state.events.single;
    expect(row.tool?['execution_started'], isTrue);
    expect(row.tool?['input'], '{"prompt":"forest"}');
    expect(row.status, EventStatus.running);
  });

}
