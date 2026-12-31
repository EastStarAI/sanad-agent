// Card 773: every reply footer must show that reply's own completion time
// after history is read again, not the conversation's first-message minute.
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/evolution/compaction/model_context_projection.dart';
import 'package:sanad_agent/evolution/db/session_message_repository.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/session_history/session_history_projector.dart';
import 'package:test/test.dart';

OriginatingToolCallContext? _noToolOrigin(
  String sessionId, {
  required String toolCallId,
  String? turnId,
}) => null;

const _projector = SessionHistoryProjector(toolCallOriginLookup: _noToolOrigin);

PersistedMessage _user(int rowId, String id, String at) => PersistedMessage(
  rowId: rowId,
  message: Message(
    role: MessageRole.user,
    content: 'msg $id',
    metadata: {'received_at': at, 'message_id': id},
  ),
);

PersistedMessage _reply(
  int rowId,
  String id, {
  String? at,
  String? receivedAt,
  Map<String, dynamic> extra = const {},
}) =>
    PersistedMessage(
      rowId: rowId,
      message: Message(
        role: MessageRole.assistant,
        content: 'reply $id',
        metadata: {
          'completed_at': ?at,
          'received_at': ?receivedAt,
          'message_id': id,
          'run_id': 'run-$id',
          'model_step_id': 'step-$id',
          ...extra,
        },
      ),
    );

List<Map<String, dynamic>> _project(List<PersistedMessage> rows) => _projector
    .project(
      sessionId: 'session-1',
      persistedMessages: rows,
      followingMessage: null,
      baseTime: DateTime.utc(2026, 12, 31, 16, 23),
      sessionMetadata: null,
      activeContinuation: const {},
    )
    .messages;

void main() {
  test('final_answer rows keep their stored completion time, in order', () {
    final rows = _project([
      _user(1, 'u1', '2026-12-31T16:24:00.000Z'),
      _reply(2, 'a1', at: '2026-12-31T16:24:30.000Z'),
      _user(3, 'u2', '2026-12-31T16:26:00.000Z'),
      _reply(4, 'a2', at: '2026-12-31T16:26:30.000Z'),
      _user(5, 'u3', '2026-12-31T16:33:00.000Z'),
      _reply(6, 'a3', at: '2026-12-31T16:33:20.000Z'),
    ]);

    expect(rows.map((row) => row['type']).toList(), [
      'user_message',
      'final_answer',
      'user_message',
      'final_answer',
      'user_message',
      'final_answer',
    ]);
    final replies = rows.where((row) => row['type'] == 'final_answer').toList();
    expect(replies.map((row) => row['created_at']).toList(), [
      '2026-12-31T16:24:30.000Z',
      '2026-12-31T16:26:30.000Z',
      '2026-12-31T16:33:20.000Z',
    ]);
  });

  test('legacy reply without a stored time keeps the synthetic fallback', () {
    final rows = _project([
      _user(1, 'u1', '2026-12-31T16:24:00.000Z'),
      _reply(2, 'a1'),
    ]);

    final reply = rows.singleWhere((row) => row['type'] == 'final_answer');
    expect(reply['created_at'], '2026-12-31T16:23:02.000Z');
  });

  test('an ingress received_at on an ordinary reply is not its footer time', () {
    // received_at on an assistant row is the user's send time copied in by
    // request metadata: sent 16:23:59, completed (completed_at) 16:24:00.
    final rows = _project([
      _user(1, 'u1', '2026-12-31T16:23:59.000Z'),
      _reply(
        2,
        'a1',
        at: '2026-12-31T16:24:00.000Z',
        receivedAt: '2026-12-31T16:23:59.000Z',
      ),
      _user(3, 'u2', '2026-12-31T16:26:00.000Z'),
      _reply(4, 'a2', receivedAt: '2026-12-31T16:25:59.000Z'),
    ]);

    final replies =
        rows.where((row) => row['type'] == 'final_answer').toList();
    expect(replies[0]['created_at'], '2026-12-31T16:24:00.000Z');
    // Without completed_at the ingress time never counts: synthetic fallback.
    expect(replies[1]['created_at'], '2026-12-31T16:23:04.000Z');
  });

  test('a stopped partial reply is a final_answer with its stored time', () {
    final rows = _project([
      _user(1, 'u1', '2026-12-31T16:24:00.000Z'),
      _reply(
        2,
        'a1',
        at: '2026-12-31T16:24:45.000Z',
        extra: const {'stopped': true},
      ),
    ]);

    final reply = rows.singleWhere((row) => row['type'] == 'final_answer');
    expect(reply['created_at'], '2026-12-31T16:24:45.000Z');
    expect(reply['metadata'], {'stopped': true});
  });

  test('an interrupted partial reply keeps its stored time as a thought', () {
    final rows = _project([
      _user(1, 'u1', '2026-12-31T16:24:00.000Z'),
      // The partial writer's own stamp: received_at counts here because its
      // provenance is the reply's own partial time, not the request.
      _reply(
        2,
        'a1',
        receivedAt: '2026-12-31T16:25:10.000Z',
        extra: const {'interrupted': true},
      ),
      _user(3, 'u2', '2026-12-31T16:26:00.000Z'),
    ]);

    final thought = rows.singleWhere((row) => row['type'] == 'thought');
    expect(thought['created_at'], '2026-12-31T16:25:10.000Z');
  });

  test('tool rows and a steered message keep their places around a reply', () {
    final rows = _project([
      _user(1, 'u1', '2026-12-31T16:24:00.000Z'),
      PersistedMessage(
        rowId: 2,
        message: Message(
          role: MessageRole.assistant,
          content: 'Checking',
          toolCalls: [
            ToolCall(id: 'call-1', name: 'shell_execute', arguments: const {}),
          ],
          metadata: const {'run_id': 'run-a1', 'model_step_id': 'step-a1'},
        ),
      ),
      PersistedMessage(
        rowId: 3,
        message: Message(
          role: MessageRole.tool,
          content: 'ok',
          toolCallId: 'call-1',
          metadata: const {
            'started_at': '2026-12-31T16:24:05.000Z',
            'terminal_at': '2026-12-31T16:24:06.000Z',
            'run_id': 'run-a1',
            'model_step_id': 'step-a1',
            'steer_messages': [
              {
                'text': 'steer meanwhile',
                'received_at': '2026-12-31T16:24:10.000Z',
                'message_id': 'steer-1',
                'turn_id': 'turn-a1',
                'request_id': 'req-steer-1',
              },
            ],
          },
        ),
      ),
      _reply(4, 'a1', at: '2026-12-31T16:24:30.000Z'),
      _user(5, 'u2', '2026-12-31T16:26:00.000Z'),
    ]);

    expect(rows.map((row) => row['type']).toList(), [
      'user_message',
      'thought',
      'tool_use',
      'tool_result',
      'user_message',
      'final_answer',
      'user_message',
    ]);
    final reply = rows.singleWhere((row) => row['type'] == 'final_answer');
    expect(reply['created_at'], '2026-12-31T16:24:30.000Z');
    final steer = rows.firstWhere(
      (row) =>
          row['type'] == 'user_message' &&
          (row['metadata'] as Map?)?['input_kind'] == 'steer',
    );
    expect(steer['created_at'], '2026-12-31T16:24:10.000Z');
  });
}
