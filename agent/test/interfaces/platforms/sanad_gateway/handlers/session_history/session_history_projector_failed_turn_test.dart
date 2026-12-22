import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/evolution/compaction/model_context_projection.dart';
import 'package:sanad_agent/evolution/compaction/model_projection_builder.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/compaction_boundary_repository.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/db/session_history_revision_repository.dart';
import 'package:sanad_agent/evolution/db/terminal_assistant_classifier.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/session_history/session_history_projector.dart';
import 'package:test/test.dart';

OriginatingToolCallContext? _noToolOrigin(
  String sessionId, {
  required String toolCallId,
  String? turnId,
}) => null;

void main() {
  const failedMetadata = <String, dynamic>{
    'display_kind': 'failed_turn',
    'message_id': 'failed-1',
    'turn_id': 'turn-1',
    'history_status': 'active',
    'request_id': 'req-1',
    'replies_to_message_id': 'root-1',
    'provider_instance_id': 'inst-1',
    'provider_display_name': 'Provider One',
    'model': 'model-1',
    'reason': 'invalid_request',
    'retryable': true,
    'title': 'Provider request failed',
    'message': 'Provider request failed.',
    'provider_message': 'Invalid request: the request envelope was rejected.',
    'actions': ['retry', 'change_provider'],
    'created_at': '2026-12-17T10:00:00+02:00',
  };

  test(
    'projects a stored failed_turn row with descriptor, identity, metadata, '
    'and UTC created_at',
    () {
      const projector = SessionHistoryProjector(
        toolCallOriginLookup: _noToolOrigin,
      );
      final projection = projector.project(
        sessionId: 'session-1',
        persistedMessages: [
          PersistedMessage(
            rowId: 1,
            message: Message(
              role: MessageRole.user,
              content: 'Run the failing provider call',
              metadata: const {
                'message_id': 'root-1',
                'turn_id': 'turn-1',
                'input_kind': 'root_turn',
                'history_status': 'active',
                'request_id': 'req-1',
                'received_at': '2026-12-17T09:59:59.000Z',
              },
            ),
          ),
          PersistedMessage(
            rowId: 2,
            message: Message(
              role: MessageRole.assistant,
              content: 'Provider request failed.',
              metadata: failedMetadata,
            ),
          ),
          PersistedMessage(
            rowId: 3,
            message: Message(
              role: MessageRole.user,
              content: 'Try the next message',
              metadata: const {
                'message_id': 'root-2',
                'turn_id': 'turn-2',
                'input_kind': 'root_turn',
                'history_status': 'active',
                'request_id': 'req-2',
              },
            ),
          ),
        ],
        followingMessage: null,
        baseTime: DateTime.utc(2026, 12, 17, 9),
        sessionMetadata: null,
        activeContinuation: const {},
      );

      final rows = projection.messages;
      final failed = rows.firstWhere((row) => row['type'] == 'failed_turn');
      expect(failed['sender'], 'ai');
      expect(failed['content'], 'Provider request failed.');
      expect(failed['request_id'], 'req-1');
      expect(failed['replies_to_message_id'], 'root-1');
      expect(failed['provider_instance_id'], 'inst-1');
      expect(failed['provider_display_name'], 'Provider One');
      expect(failed['model'], 'model-1');
      expect(failed['reason'], 'invalid_request');
      expect(failed['retryable'], isTrue);
      expect(failed['title'], 'Provider request failed');
      expect(failed['message'], 'Provider request failed.');
      expect(
        failed['provider_message'],
        'Invalid request: the request envelope was rejected.',
      );
      expect(failed['actions'], ['retry', 'change_provider']);
      expect(failed['message_id'], 'failed-1');
      expect(failed['turn_id'], 'turn-1');
      expect(failed['history_status'], 'active');
      expect(failed['replay_eligible'], isFalse);
      expect(
        failed['created_at'],
        DateTime.utc(2026, 12, 17, 8).toIso8601String(),
      );
      expect(failed['event_id'], isNotNull);
      expect(failed['source_message_row_id'], 2);
      final metadata = failed['metadata'] as Map<String, dynamic>;
      expect(metadata['display_kind'], 'failed_turn');
      expect(
        metadata['created_at'],
        DateTime.utc(2026, 12, 17, 8).toIso8601String(),
      );
      expect(
        rows.where((row) => row['type'] == 'final_answer'),
        isEmpty,
        reason: 'a failed_turn row is never a terminal final answer',
      );
      final failedIndex = rows.indexOf(failed);
      final nextUserIndex = rows.indexWhere(
        (row) => row['message_id'] == 'root-2',
      );
      expect(nextUserIndex, greaterThan(failedIndex));
    },
  );

  test(
    'stored failed_turn row is display-only and stripped from the provider '
    'projection',
    () {
      final state = AgentStateDatabase.inMemory();
      final sessions = SessionDB.fromState(state);
      final boundaries = CompactionBoundaryRepository(
        state,
        SessionHistoryRevisionRepository(state),
      );
      addTearDown(() {
        sessions.dispose();
        state.dispose();
      });
      final now = DateTime.utc(2026, 12, 17, 9);
      sessions.saveSession(
        SessionState(
          sessionId: 'session-1',
          model: 'model-1',
          createdAt: now,
          updatedAt: now,
          lastUserMessageAt: now,
        ),
      );
      final failed = Message(
        role: MessageRole.assistant,
        content: 'Provider request failed.',
        metadata: failedMetadata,
      );
      sessions.replaceMessages('session-1', [
        Message(role: MessageRole.user, content: 'Run it'),
        failed,
        Message(role: MessageRole.assistant, content: 'Recovered answer'),
      ]);

      final stored = sessions
          .getMessages('session-1')
          .where(MessageHistoryIdentity.isDisplayOnlyFailedTurn)
          .single;
      expect(MessageHistoryIdentity.isDisplayOnlyFailedTurn(stored), isTrue);
      expect(TerminalAssistantClassifier.isTerminal(stored, next: null), isFalse);

      final projection = ModelProjectionBuilder(
        sessions: sessions,
        boundaries: boundaries,
      ).buildForSession('session-1');
      expect(
        projection.conversationMessages.any(
          (message) =>
              message.content?.contains('Provider request failed') ?? false,
        ),
        isFalse,
        reason: 'the display-only failed row must never reach the provider',
      );
      expect(
        projection.conversationMessages.map((message) => message.content),
        containsAll(<String>['Run it', 'Recovered answer']),
      );
    },
  );

  test(
    'hydrated partial plus notice, no final answer, ordered provider context',
    () {
      final state = AgentStateDatabase.inMemory();
      final sessions = SessionDB.fromState(state);
      final boundaries = CompactionBoundaryRepository(
        state,
        SessionHistoryRevisionRepository(state),
      );
      final runtime = PersistedRuntimeStateRepository.fromState(state);
      addTearDown(() {
        sessions.dispose();
        state.dispose();
      });
      final now = DateTime.utc(2026, 12, 17, 10);
      sessions.saveSession(
        SessionState(
          sessionId: 'session-1',
          model: 'model-1',
          createdAt: now,
          updatedAt: now,
          lastUserMessageAt: now,
        ),
      );
      sessions.replaceMessages('session-1', [
        Message(role: MessageRole.user, content: 'Run it'),
        Message(
          role: MessageRole.assistant,
          content: '',
          toolCalls: [
            ToolCall(id: 'call-1', name: 'shell_execute', arguments: const {}),
          ],
        ),
        Message(
          role: MessageRole.tool,
          content: 'tool output',
          toolCallId: 'call-1',
        ),
        Message(
          role: MessageRole.assistant,
          content: 'partial answer',
          metadata: const {'interrupted': true, 'run_id': 'run-1'},
        ),
      ]);
      runtime.upsertNotice(
        sessionId: 'session-1',
        requestId: 'req-1',
        runId: 'run-1',
        status: 'blocked',
        reason: 'overloaded',
        title: 'Provider overloaded',
        message: 'The provider overloaded after streaming.',
        actions: const ['stop', 'retry', 'changeProvider'],
      );

      final stored = sessions.getMessages('session-1');
      final partial = stored.last;
      expect(
        TerminalAssistantClassifier.isTerminal(partial, next: null),
        isFalse,
        reason: 'hydrated interrupted text is never the final answer',
      );

      final projection = const SessionHistoryProjector(
        toolCallOriginLookup: _noToolOrigin,
      ).project(
        sessionId: 'session-1',
        persistedMessages: [
          for (var i = 0; i < stored.length; i++)
            PersistedMessage(rowId: i + 1, message: stored[i]),
        ],
        followingMessage: null,
        baseTime: now,
        sessionMetadata: null,
        activeContinuation: const {},
      );
      expect(
        projection.messages.where((row) => row['type'] == 'final_answer'),
        isEmpty,
        reason: 'a partial plus a notice has no final answer',
      );

      final provider = ModelProjectionBuilder(
        sessions: sessions,
        boundaries: boundaries,
      ).buildForSession('session-1').conversationMessages;
      final contents = [
        for (final message in provider)
          if ((message.content ?? '').isNotEmpty) message.content!,
      ];
      expect(contents, ['Run it', 'tool output', 'partial answer']);
      final toolIndex = provider.indexWhere(
        (message) => message.role == MessageRole.tool,
      );
      final callIndex = provider.indexWhere(
        (message) =>
            message.role == MessageRole.assistant &&
            (message.toolCalls ?? const <ToolCall>[]).isNotEmpty,
      );
      final partialIndex = provider.indexWhere(
        (message) => message.content == 'partial answer',
      );
      expect(callIndex, isNonNegative);
      expect(toolIndex, greaterThan(callIndex));
      expect(partialIndex, greaterThan(toolIndex));
      expect(
        contents.where((text) => text == 'partial answer'),
        hasLength(1),
        reason: 'the partial is carried exactly once',
      );
    },
  );
}
