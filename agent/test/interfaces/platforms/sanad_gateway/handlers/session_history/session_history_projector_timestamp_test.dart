import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/evolution/compaction/model_context_projection.dart';
import 'package:sanad_agent/evolution/db/session_message_repository.dart';
import 'package:sanad_agent/evolution/models/session_route_transition.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/session_history/history_row_placement.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/session_history/session_history_projector.dart';
import 'package:sanad_agent/interfaces/runtime/background_result_delivery.dart';
import 'package:test/test.dart';

OriginatingToolCallContext? _noToolOrigin(
  String sessionId, {
  required String toolCallId,
  String? turnId,
}) => null;

void expectUtcWireInstant(Object? value, {DateTime? expectedUtc}) {
  expect(value, isA<String>(), reason: 'wire instant must be an ISO string');
  final text = value as String;
  expect(text, endsWith('Z'), reason: 'wire instant must end in UTC Z: $text');
  final parsed = DateTime.parse(text);
  expect(parsed.isUtc, isTrue);
  if (expectedUtc != null) {
    expect(parsed, expectedUtc.toUtc());
  }
}

void main() {
  group('SessionHistoryProjector wire instants', () {
    test('synthetic and metadata instants are UTC with Z', () {
      const projector = SessionHistoryProjector(
        toolCallOriginLookup: _noToolOrigin,
      );
      final baseTime = DateTime(2026, 11, 13, 14, 50, 20);
      final receivedLocal = DateTime(2026, 11, 13, 14, 51, 0);
      final startedLocal = DateTime(2026, 11, 13, 14, 51, 1);
      final terminalLocal = DateTime(2026, 11, 13, 14, 51, 6);
      final receivedNaive = receivedLocal.toIso8601String();
      expect(receivedNaive, isNot(endsWith('Z')));

      final projection = projector.project(
        sessionId: 'session-1',
        persistedMessages: [
          PersistedMessage(
            rowId: 1,
            message: Message(
              role: MessageRole.user,
              content: 'Hello',
              metadata: {'received_at': receivedNaive},
            ),
          ),
          PersistedMessage(
            rowId: 2,
            message: Message(
              role: MessageRole.assistant,
              content: 'Planning',
              toolCalls: [
                ToolCall(id: 'call-1', name: 'shell_execute', arguments: {}),
              ],
              metadata: {'run_id': 'run-1', 'model_step_id': 'step-1'},
            ),
          ),
          PersistedMessage(
            rowId: 3,
            message: Message(
              role: MessageRole.tool,
              content: 'quota reached Ask the user to resolve this before trying again.',
              toolCallId: 'call-1',
              metadata: {
                'display_error': 'quota reached',
                'started_at': startedLocal.toIso8601String(),
                'terminal_at': terminalLocal.toIso8601String(),
                'runtime_ms': 5000,
                'run_id': 'run-1',
                'model_step_id': 'step-1',
                'steer_messages': [
                  {
                    'text': 'steer text',
                    'received_at': receivedNaive,
                    'message_id': 'steer-message-1',
                    'turn_id': 'turn-1',
                    'request_id': 'request-1',
                  },
                ],
              },
            ),
          ),
          PersistedMessage(
            rowId: 4,
            message: Message(
              role: MessageRole.assistant,
              content: 'Done',
              metadata: {'run_id': 'run-1', 'model_step_id': 'step-1'},
            ),
          ),
        ],
        followingMessage: null,
        baseTime: baseTime,
        sessionMetadata: null,
        activeContinuation: const {},
      );

      final rows = projection.messages;
      expect(rows, isNotEmpty);
      for (final row in rows) {
        expectUtcWireInstant(row['created_at']);
        for (final key in const ['started_at', 'terminal_at']) {
          if (row[key] != null) {
            expectUtcWireInstant(row[key]);
          }
        }
        final metadata = row['metadata'];
        if (metadata is Map && metadata['received_at'] != null) {
          expectUtcWireInstant(metadata['received_at']);
        }
      }

      final rootUser = rows.firstWhere(
        (row) => row['type'] == 'user_message' && row['input_kind'] != 'steer',
      );
      expectUtcWireInstant(
        rootUser['created_at'],
        expectedUtc: receivedLocal.toUtc(),
      );

      final toolUse = rows.firstWhere((row) => row['type'] == 'tool_use');
      expectUtcWireInstant(
        toolUse['started_at'],
        expectedUtc: startedLocal.toUtc(),
      );
      expectUtcWireInstant(
        toolUse['terminal_at'],
        expectedUtc: terminalLocal.toUtc(),
      );
      expectUtcWireInstant(
        toolUse['created_at'],
        expectedUtc: startedLocal.toUtc(),
      );

      final toolResult = rows.firstWhere((row) => row['type'] == 'tool_result');
      expectUtcWireInstant(
        toolResult['started_at'],
        expectedUtc: startedLocal.toUtc(),
      );
      expectUtcWireInstant(
        toolResult['terminal_at'],
        expectedUtc: terminalLocal.toUtc(),
      );
      expectUtcWireInstant(
        toolResult['created_at'],
        expectedUtc: terminalLocal.toUtc(),
      );
      expect(toolResult['runtime_ms'], 5000);
      expect(toolResult['displayError'], 'quota reached');
      expect(toolResult['output'], contains('Ask the user to resolve this'));

      final thought = rows.firstWhere((row) => row['type'] == 'thought');
      expectUtcWireInstant(
        thought['created_at'],
        expectedUtc: baseTime.add(const Duration(seconds: 2)).toUtc(),
      );

      final finalAnswer = rows.firstWhere(
        (row) => row['type'] == 'final_answer',
      );
      expectUtcWireInstant(finalAnswer['created_at']);

      final steer = rows.firstWhere(
        (row) => row['type'] == 'user_message' && row['input_kind'] == 'steer',
      );
      expectUtcWireInstant(
        steer['created_at'],
        expectedUtc: receivedLocal.toUtc(),
      );
      final steerMetadata = steer['metadata'] as Map;
      expectUtcWireInstant(
        steerMetadata['received_at'],
        expectedUtc: receivedLocal.toUtc(),
      );
    });

    test('synthetic baseTime rows stay UTC with Z for a local baseTime', () {
      const projector = SessionHistoryProjector(
        toolCallOriginLookup: _noToolOrigin,
      );
      final baseTime = DateTime(2026, 11, 13, 14, 50, 20);

      final projection = projector.project(
        sessionId: 'session-1',
        persistedMessages: [
          PersistedMessage(
            rowId: 1,
            message: Message(role: MessageRole.user, content: 'Hello'),
          ),
          PersistedMessage(
            rowId: 2,
            message: Message(role: MessageRole.assistant, content: 'Done'),
          ),
        ],
        followingMessage: null,
        baseTime: baseTime,
        sessionMetadata: null,
        activeContinuation: const {},
      );

      for (final row in projection.messages) {
        expectUtcWireInstant(row['created_at']);
      }
    });
  });

  group('History row placement wire instants', () {
    test('route transition row encodes a local createdAt as UTC with Z', () {
      final local = DateTime(2026, 11, 13, 14, 50, 20);
      final row = routeTransitionHistoryRow(
        SessionRouteTransition(
          sessionId: 'session-1',
          routeRevision: 2,
          eventId: 'event-1',
          source: SessionRouteSource.autoFailover,
          previousProviderInstanceId: 'provider-1',
          providerInstanceId: 'provider-2',
          model: 'model-2',
          reason: 'rate_limit',
          requestId: 'request-1',
          createdAt: local,
        ),
      );

      expectUtcWireInstant(row['created_at'], expectedUtc: local.toUtc());
    });
  });

  group('SessionHistoryProjector background two appearances', () {
    test('projects the background block on tool_result and preserves machine origin metadata', () {
      const movedAt = '2026-12-23T10:00:30.000Z';
      final projector = SessionHistoryProjector(
        toolCallOriginLookup: _noToolOrigin,
        backgroundBlocksLookup: (sessionId) => sessionId == 'session-1'
            ? {
                'call-bg': {
                  'state': 'delivered',
                  'task_id': 'task-bg-1',
                  'moved_at': movedAt,
                },
              }
            : const {},
      );
      final projection = projector.project(
        sessionId: 'session-1',
        persistedMessages: [
          PersistedMessage(
            rowId: 1,
            message: Message(
              role: MessageRole.assistant,
              content: '',
              toolCalls: [
                ToolCall(
                  id: 'call-bg',
                  name: 'shell_execute',
                  arguments: const {'command': 'sleep 5'},
                ),
              ],
            ),
          ),
          PersistedMessage(
            rowId: 2,
            message: Message(
              role: MessageRole.tool,
              toolCallId: 'call-bg',
              content: 'Still running in the background as task task-bg-1.',
              metadata: const {
                'tool_call_id': 'call-bg',
                'is_error': false,
                'terminal_at': movedAt,
              },
            ),
          ),
          PersistedMessage(
            rowId: 3,
            message: Message(
              role: MessageRole.user,
              content: 'Background task task-bg-1 finished.',
              metadata: const {
                'message_id': 'background:task-bg-1',
                'origin_kind': 'background_result',
                'background_task_id': 'task-bg-1',
                'background_task_status': 'done',
                'received_at': '2026-12-23T10:01:00.000Z',
              },
            ),
          ),
        ],
        followingMessage: null,
        baseTime: DateTime.utc(2026, 12, 23, 10),
        sessionMetadata: null,
        activeContinuation: const {},
      );

      final toolResult = projection.messages.firstWhere(
        (row) => row['type'] == 'tool_result',
      );
      expect(toolResult['background'], {
        'state': 'delivered',
        'task_id': 'task-bg-1',
        'moved_at': movedAt,
      });

      final secondEntry = projection.messages.firstWhere(
        (row) => row['type'] == 'background_result',
      );
      final meta = secondEntry['metadata'] as Map;
      // The live event and the reloaded row share one id and one set of
      // fields: a Client folds them into a single entry.
      final live = BackgroundResultDeliveryService.secondEntryEvent(
        sessionId: 'session-1',
        taskId: 'task-bg-1',
        taskStatus: 'done',
        content: 'Background task task-bg-1 finished.',
        timestamp: '2026-12-23T10:01:00.000Z',
      );
      expect(secondEntry['type'], live.type);
      for (final field in (live.payload['metadata'] as Map).entries) {
        expect(meta[field.key], field.value, reason: field.key);
      }
      expect(meta['message_id'], 'background:task-bg-1');
      expect(meta['background_task_id'], 'task-bg-1');
      expect(meta['background_task_status'], 'done');
      // The machine entry is never projected as a user row: a reader that does
      // not know `background_result` ignores it instead of showing a bubble.
      expect(
        projection.messages.any(
          (row) => row['type'] == 'user_message',
        ),
        isFalse,
      );
    });
  });

  test('a still-running call reports background_move false from the active checkpoint', () {
    const projector = SessionHistoryProjector(
      toolCallOriginLookup: _noToolOrigin,
    );
    final projection = projector.project(
      sessionId: 'session-1',
      persistedMessages: [
        PersistedMessage(
          rowId: 1,
          message: Message(
            role: MessageRole.assistant,
            content: 'Running',
            toolCalls: [
              ToolCall(id: 'call-1', name: 'shell_execute', arguments: const {}),
            ],
          ),
        ),
      ],
      followingMessage: null,
      baseTime: DateTime.utc(2026, 12, 23, 10),
      sessionMetadata: null,
      activeContinuation: const {
        'currently_executing_tools': ['call-1'],
        'tool_started_at': {'call-1': '2026-12-23T10:00:00.000Z'},
        'tool_background_move': {'call-1': false},
      },
    );

    final row = projection.messages.singleWhere(
      (entry) => entry['type'] == 'tool_use',
    );
    expect(row['status'], 'running');
    expect(row['background_move'], isFalse);

    final allowed = projector.project(
      sessionId: 'session-1',
      persistedMessages: [
        PersistedMessage(
          rowId: 1,
          message: Message(
            role: MessageRole.assistant,
            content: 'Running',
            toolCalls: [
              ToolCall(id: 'call-1', name: 'shell_execute', arguments: const {}),
            ],
          ),
        ),
      ],
      followingMessage: null,
      baseTime: DateTime.utc(2026, 12, 23, 10),
      sessionMetadata: null,
      activeContinuation: const {
        'currently_executing_tools': ['call-1'],
      },
    );
    final allowedRow = allowed.messages.singleWhere(
      (entry) => entry['type'] == 'tool_use',
    );
    expect(allowedRow.containsKey('background_move'), isFalse);
  });

  test('projects additive execution_started on a running call with progress evidence', () {
    const projector = SessionHistoryProjector(toolCallOriginLookup: _noToolOrigin);
    Map<String, dynamic> project(Map<String, dynamic> progress) {
      final projection = projector.project(
        sessionId: 'session-1',
        persistedMessages: [
          PersistedMessage(
            rowId: 1,
            message: Message(
              role: MessageRole.assistant,
              content: 'Running',
              toolCalls: [
                ToolCall(
                  id: 'call-1',
                  name: 'generate_image',
                  arguments: const {'prompt': 'forest'},
                ),
              ],
            ),
          ),
        ],
        followingMessage: null,
        baseTime: DateTime.utc(2026, 12, 23, 10),
        sessionMetadata: null,
        activeContinuation: {
          'currently_executing_tools': ['call-1'],
          'executing_tool_progress': {'call-1': progress},
        },
      );
      return projection.messages.singleWhere((entry) => entry['type'] == 'tool_use');
    }

    final started = project(const {
      'tool_name': 'generate_image',
      'execution_started': true,
    });
    expect(started['status'], 'running');
    expect(started['execution_started'], isTrue);

    final awaiting = project(const {
      'tool_name': 'generate_image',
      'request_sent': true,
    });
    expect(awaiting['status'], 'running');
    expect(awaiting.containsKey('execution_started'), isFalse);
  });

}
