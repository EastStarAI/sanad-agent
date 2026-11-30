import 'dart:convert';

import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/session_execution_state_coordinator.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/engine/runtime/tool_terminal_record.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/translators/agent_to_canonical.dart';
import 'package:test/test.dart';

void main() {
  group('ToolTerminalRecord', () {
    test('cancelled record round-trips through checkpoint output', () {
      final startedAt = DateTime.parse('2026-08-29T00:00:00Z');
      final record = ToolTerminalRecord.cancelled(
        sessionId: 'session-1',
        toolCallId: 'call-1',
        toolName: 'shell_execute',
        runId: 'run-1',
        generation: 2,
        revision: 42,
        startedAt: startedAt,
      );

      final output = record.toCheckpointOutput(
        arguments: const {'command': 'sleep 1'},
      );
      expect(
        jsonDecode(output['result'] as String),
        containsPair(
          ToolTerminalRecord.resultOutputKey,
          ToolTerminalRecord.cancelledMessage,
        ),
      );

      final restored = ToolTerminalRecord.fromCheckpointOutput(output);

      expect(restored, isNotNull);
      expect(restored!.status, ToolTerminalStatus.cancelled);
      expect(restored.sessionId, 'session-1');
      expect(restored.message, ToolTerminalRecord.cancelledMessage);
      expect(restored.revision, 42);
      expect(restored.startedAt, startedAt);
      expect(restored.isTerminalCancelled, isTrue);
    });

    test(
      'cancelled result carries integer duration_ms and cancelled_by_user',
      () {
        final record = ToolTerminalRecord.cancelled(
          sessionId: 'session-1',
          toolCallId: 'call-1',
          toolName: 'shell_execute',
          runId: 'run-1',
          generation: 2,
          revision: 42,
          startedAt: DateTime.parse('2026-08-29T00:00:00Z'),
        );
        final output = record.toCheckpointOutput(arguments: const {});
        final envelope =
            jsonDecode(output['result'] as String) as Map<String, dynamic>;

        expect(
          envelope.keys,
          unorderedEquals([
            ToolTerminalRecord.resultIsErrorKey,
            ToolTerminalRecord.resultOutputKey,
            ToolTerminalRecord.resultDurationKey,
            ToolTerminalRecord.resultTerminalReasonKey,
          ]),
        );
        expect(envelope[ToolTerminalRecord.resultIsErrorKey], isTrue);
        // The canonical phrase stays the output value; no prose is appended.
        expect(
          envelope[ToolTerminalRecord.resultOutputKey],
          ToolTerminalRecord.cancelledMessage,
        );
        expect(envelope[ToolTerminalRecord.resultDurationKey], isA<int>());
        expect(envelope[ToolTerminalRecord.resultDurationKey], greaterThan(0));
        expect(
          envelope[ToolTerminalRecord.resultTerminalReasonKey],
          'cancelled_by_user',
        );

        // The inverse restores the message and the duration the record had.
        final restored = ToolTerminalRecord.fromCheckpointOutput(output)!;
        expect(restored.message, ToolTerminalRecord.cancelledMessage);
        expect(restored.durationMs, record.durationMs);
        expect(restored.resultContent, record.resultContent);
      },
    );

    test(
      'interrupted record keeps its partial output and reports duration',
      () {
        const partial =
            'partial line\nThe execution was interrupted '
            'unexpectedly because the agent stopped.';
        final record = ToolTerminalRecord.interrupted(
          sessionId: 'session-3',
          toolCallId: 'call-3',
          toolName: 'shell_execute',
          runId: 'run-3',
          generation: 1,
          message: partial,
          cleanupOutcome: 'unknown_after_crash',
          startedAt: DateTime.parse('2026-08-29T00:00:00Z'),
        );
        final envelope =
            jsonDecode(record.resultContent) as Map<String, dynamic>;

        expect(envelope[ToolTerminalRecord.resultIsErrorKey], isTrue);
        expect(envelope[ToolTerminalRecord.resultOutputKey], partial);
        expect(
          envelope[ToolTerminalRecord.resultOutputKey],
          startsWith('partial'),
        );
        expect(envelope[ToolTerminalRecord.resultDurationKey], greaterThan(0));
        expect(
          envelope[ToolTerminalRecord.resultTerminalReasonKey],
          'daemon_interrupted',
        );

        final restored = ToolTerminalRecord.fromCheckpointOutput(
          record.toCheckpointOutput(arguments: const {}),
        )!;
        expect(restored.status, ToolTerminalStatus.interrupted);
        expect(restored.message, partial);
        expect(restored.durationMs, greaterThan(0));
      },
    );

    test('a completed terminal keeps its existing result shape', () {
      final record = ToolTerminalRecord(
        sessionId: 'session-4',
        toolCallId: 'call-4',
        toolName: 'shell_execute',
        runId: 'run-4',
        generation: 1,
        revision: 7,
        status: ToolTerminalStatus.done,
        reason: 'completed',
        message: 'hello world',
        isError: false,
        startedAt: DateTime.parse('2026-08-29T00:00:00Z'),
        terminalAt: DateTime.parse('2026-08-29T00:00:02Z'),
      );
      final output = record.toCheckpointOutput(arguments: const {});

      expect(output['result'], 'hello world');
      expect(record.resultContent, 'hello world');
      expect(
        ToolTerminalRecord.fromCheckpointOutput(output)!.message,
        'hello world',
      );
    });

    test('a completed record never re-reads a JSON result as an envelope', () {
      final toolPayload = jsonEncode({
        ToolTerminalRecord.resultIsErrorKey: false,
        ToolTerminalRecord.resultOutputKey: 'command stdout',
        ToolTerminalRecord.resultDurationKey: 5,
        ToolTerminalRecord.resultTerminalReasonKey: 'completed',
      });
      final record = ToolTerminalRecord(
        sessionId: 'session-5',
        toolCallId: 'call-5',
        toolName: 'shell_execute',
        runId: 'run-5',
        generation: 1,
        revision: 8,
        status: ToolTerminalStatus.done,
        reason: 'completed',
        message: toolPayload,
        isError: false,
        startedAt: DateTime.parse('2026-08-29T00:00:00Z'),
        terminalAt: DateTime.parse('2026-08-29T00:00:02Z'),
      );

      expect(
        ToolTerminalRecord.fromCheckpointOutput(
          record.toCheckpointOutput(arguments: const {}),
        )!.message,
        toolPayload,
      );
    });

    test('history metadata preserves cancelled status', () {
      final record = ToolTerminalRecord.cancelled(
        sessionId: 'session-2',
        toolCallId: 'call-2',
        toolName: 'shell_execute',
        runId: 'run-2',
        generation: 1,
      );

      final metadata = record.toHistoryMetadata(modelStepId: 'step-2');
      expect(metadata['status'], 'cancelled');
      expect(metadata['reason'], 'user_stop');
      expect(metadata['model_step_id'], 'step-2');
      expect(metadata['started_at'], isNotNull);
      expect(metadata['terminal_at'], isNotNull);
    });

    test('canonical live payload preserves the durable terminal identity', () {
      final record = ToolTerminalRecord.cancelled(
        sessionId: 'session-live',
        toolCallId: 'call-live',
        toolName: 'shell_execute',
        runId: 'run-live',
        modelStepId: 'step-live',
        generation: 3,
        revision: 17,
        startedAt: DateTime.parse('2026-08-29T00:00:00Z'),
        cleanupOutcome: 'cancelled',
      );
      final event = AgentToCanonical.translate(
        GatewayResponse(
          sessionId: 'session-live',
          message: Message(
            role: MessageRole.tool,
            content: record.resultContent,
            toolCallId: record.toolCallId,
            metadata: record.toHistoryMetadata(modelStepId: 'step-live'),
          ),
          runId: record.runId,
          turnId: 'turn-live',
          modelStepId: 'step-live',
          toolCallId: record.toolCallId,
          toolName: record.toolName,
          isToolResult: true,
          isToolError: true,
          isToolCancelled: true,
        ),
      );

      expect(event.payload, containsPair('turn_id', 'turn-live'));
      expect(event.payload, containsPair('status', 'cancelled'));
      expect(event.payload, containsPair('generation', 3));
      expect(event.payload, containsPair('revision', 17));
      expect(event.payload, containsPair('reason', 'user_stop'));
      expect(event.payload, containsPair('cleanup_outcome', 'cancelled'));
      // The gateway forwards the envelope verbatim to the client.
      expect(event.payload, containsPair('output', record.resultContent));
      expect(
        jsonDecode(event.payload['output'] as String),
        containsPair(ToolTerminalRecord.resultDurationKey, record.durationMs),
      );
      expect(event.payload['started_at'], record.startedAt.toIso8601String());
      expect(event.payload['terminal_at'], record.terminalAt.toIso8601String());
    });
  });

  group('durable cancelled terminal commit', () {
    late AgentStateDatabase state;
    late PersistedRuntimeStateRepository repository;

    setUp(() {
      state = AgentStateDatabase.inMemory();
      repository = PersistedRuntimeStateRepository.fromState(state);
      state.db.execute(
        "INSERT INTO sessions (session_id, model, created_at, updated_at) "
        "VALUES ('session-terminal', 'test-model', '2026-08-29', '2026-08-29')",
      );
      repository.insertWorkItem(
        SessionWorkItem(
          workItemId: 'work-terminal',
          sessionId: 'session-terminal',
          requestId: 'request-terminal',
          sequence: 1,
          state: SessionWorkState.running,
          attempt: 0,
          payload: const {'message': 'run'},
          continuationMetadata: const {
            'owner_run_id': 'run-terminal',
            'owner_generation': 4,
            'currently_executing_tools': ['call-terminal'],
            'tool_started_at': {'call-terminal': '2026-08-29T00:00:00.000Z'},
          },
          createdAt: DateTime.parse('2026-08-29T00:00:00Z'),
          updatedAt: DateTime.parse('2026-08-29T00:00:00Z'),
        ),
      );
    });

    tearDown(() => state.dispose());

    test(
      'validates owner and commits checkpoint plus history exactly once',
      () {
        final record = ToolTerminalRecord.cancelled(
          sessionId: 'session-terminal',
          toolCallId: 'call-terminal',
          toolName: 'shell_execute',
          runId: 'run-terminal',
          modelStepId: 'step-terminal',
          generation: 4,
          revision: 91,
          startedAt: DateTime.parse('2026-08-29T00:00:00Z'),
        );
        final output = record.toCheckpointOutput(
          arguments: const {'command': 'sleep 10'},
        );
        // The history message the stop path commits carries the envelope.
        final message = Message(
          role: MessageRole.tool,
          content: record.resultContent,
          toolCallId: record.toolCallId,
          metadata: record.toHistoryMetadata(modelStepId: 'step-terminal'),
        );

        final stale = repository.executionState.commitCancelledToolTerminals(
          sessionId: 'session-terminal',
          workItemId: 'work-terminal',
          runId: 'run-terminal',
          generation: 3,
          checkpointOutputs: {'call-terminal': output},
          historyMessages: {'call-terminal': message},
        );
        expect(stale.outcome, ToolTerminalCommitOutcome.staleOwner);
        expect(
          repository
              .findActiveWorkItem('session-terminal')!
              .continuationMetadata['completed_tool_outputs'],
          isNull,
        );

        final committed = repository.executionState
            .commitCancelledToolTerminals(
              sessionId: 'session-terminal',
              workItemId: 'work-terminal',
              runId: 'run-terminal',
              generation: 4,
              checkpointOutputs: {'call-terminal': output},
              historyMessages: {'call-terminal': message},
            );
        expect(committed.outcome, ToolTerminalCommitOutcome.committed);
        expect(committed.committedToolCallIds, ['call-terminal']);

        final metadata = repository
            .findActiveWorkItem('session-terminal')!
            .continuationMetadata;
        final persistedOutput =
            (metadata['completed_tool_outputs'] as Map)['call-terminal'] as Map;
        expect(persistedOutput['status'], 'cancelled');
        expect(persistedOutput['session_id'], 'session-terminal');
        expect(persistedOutput['model_step_id'], 'step-terminal');
        expect(persistedOutput['revision'], 91);
        expect(
          jsonDecode(persistedOutput['result'] as String),
          containsPair(
            ToolTerminalRecord.resultOutputKey,
            ToolTerminalRecord.cancelledMessage,
          ),
        );
        expect(metadata['currently_executing_tools'], isNull);
        expect(metadata['tool_started_at'], isNull);

        final history = SessionDB.fromState(
          state,
        ).getMessages('session-terminal');
        expect(history, hasLength(1));
        expect(history.single.content, record.resultContent);
        expect(
          jsonDecode(history.single.content!),
          containsPair(ToolTerminalRecord.resultDurationKey, record.durationMs),
        );

        // The durable record and the committed history agree on one envelope.
        final restored = ToolTerminalRecord.fromCheckpointOutput(
          Map<String, dynamic>.from(persistedOutput),
        )!;
        expect(restored.resultContent, record.resultContent);

        final repeated = repository.executionState.commitCancelledToolTerminals(
          sessionId: 'session-terminal',
          workItemId: 'work-terminal',
          runId: 'run-terminal',
          generation: 4,
          checkpointOutputs: {'call-terminal': output},
          historyMessages: {'call-terminal': message},
        );
        expect(repeated.outcome, ToolTerminalCommitOutcome.noChange);
        expect(
          SessionDB.fromState(state).getMessages('session-terminal'),
          hasLength(1),
        );
      },
    );
  });
}
