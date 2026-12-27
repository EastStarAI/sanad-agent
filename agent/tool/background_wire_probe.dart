/// Emits the real Agent wire output for the joint background test.
///
/// The Client's joint test runs this script with its own Dart SDK and decodes
/// stdout with the real Client mapper, so neither side is a checked-in fixture.
/// Run it by hand with: `cd agent && fvm dart run tool/background_wire_probe.dart`
library;

import 'dart:convert';
import 'dart:io';

import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/evolution/compaction/model_context_projection.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/session_history/session_history_projector.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_gateway_behavior.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/translators/agent_to_canonical.dart';
import 'package:sanad_agent/interfaces/runtime/background_result_delivery.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';

GatewayResponse _toolResult({Map<String, dynamic>? metadata}) =>
    GatewayResponse(
      sessionId: 'joint-session',
      message: Message(
        role: MessageRole.tool,
        content: 'partial output',
        metadata: metadata,
      ),
      toolName: 'shell_execute',
      toolCallId: 'call-joint',
      isToolResult: true,
    );

/// The command name and payload fields of one Client background request.
///
/// The runtime bridge ingress owns acceptance
/// ([SanadGatewayBehavior.backgroundToolCommands]); the payload keys are the
/// contract the dispatcher reads plus the request id it answers.
Map<String, dynamic> _commandShape(String command) => {
  'command': command,
  'accepted': SanadGatewayBehavior.backgroundToolCommands.contains(command),
  'fields': const ['request_id', 'session_id', 'tool_call_id'],
};

BackgroundToolTaskRecord _task(
  String taskId,
  String toolCallId,
  BackgroundToolTaskStatus status,
) => BackgroundToolTaskRecord(
  taskId: taskId,
  sessionId: 'joint-session',
  toolCallId: toolCallId,
  toolName: 'shell_execute',
  runId: 'run-joint',
  generation: 1,
  status: status,
  movedAt: DateTime.utc(2026, 12, 23, 10, 0, 30),
  deadlineAt: DateTime.utc(2026, 12, 23, 11),
  createdAt: DateTime.utc(2026, 12, 23, 10, 0, 30),
  updatedAt: DateTime.utc(2026, 12, 23, 10, 0, 30),
);

/// A real history answer: the real projector reads durable task rows and
/// persisted tool messages, exactly as the gateway's history handler does.
List<Map<String, dynamic>> _historyRows() {
  final tasks = [
    _task('task-joint', 'call-joint', BackgroundToolTaskStatus.running),
    _task('task-wait', 'call-wait', BackgroundToolTaskStatus.awaitingUser),
    _task('task-done', 'call-done', BackgroundToolTaskStatus.delivered),
  ];
  final projector = SessionHistoryProjector(
    toolCallOriginLookup: (sessionId, {required toolCallId, String? turnId}) =>
        null,
    backgroundBlocksLookup: (sessionId) => {
      for (final task in tasks) task.toolCallId: task.toEventBlock(),
    },
  );
  PersistedMessage assistant(String callId) => PersistedMessage(
    rowId: 0,
    message: Message(
      role: MessageRole.assistant,
      content: 'Calling',
      toolCalls: [ToolCall(id: callId, name: 'shell_execute', arguments: {})],
    ),
  );
  PersistedMessage tool(String callId) => PersistedMessage(
    rowId: 0,
    message: Message(
      role: MessageRole.tool,
      content: 'partial output',
      toolCallId: callId,
      metadata: {
        'started_at': '2026-12-23T10:00:00.000Z',
        'status': 'running',
      },
    ),
  );
  // The durable second entry, shaped by the real delivery owner.
  PersistedMessage secondEntry() => PersistedMessage(
    rowId: 0,
    message: Message(
      role: MessageRole.user,
      content:
          'Background task task-done finished.\n'
          'Tool: shell_execute\n'
          'Command: sleep 10\n'
          'Output:\nDONE',
      metadata: {
        'message_id': BackgroundResultDeliveryService.messageIdFor('task-done'),
        'origin_kind': 'background_result',
        'background_task_id': 'task-done',
        'background_task_status': 'done',
        'background_tool_name': 'shell_execute',
        'background_tool_arguments': {'command': 'sleep 10'},
        'received_at': '2026-12-23T10:02:00.000Z',
      },
    ),
  );
  final projection = projector.project(
    sessionId: 'joint-session',
    persistedMessages: [
      assistant('call-joint'),
      tool('call-joint'),
      assistant('call-wait'),
      tool('call-wait'),
      assistant('call-done'),
      tool('call-done'),
      secondEntry(),
    ],
    followingMessage: null,
    baseTime: DateTime.utc(2026, 12, 23, 10),
    sessionMetadata: null,
    activeContinuation: const {},
  );
  return projection.messages;
}

/// The two card answers an old Client sends, accepted by the real bridge.
///
/// A pre-background Client answers a permission card with `allowed` and
/// `scope` and a question card with `answer`, never any background field.
Future<Map<String, dynamic>> _oldClientCardAnswers() async {
  final bridge = PlatformRuntimeBridge();
  bridge.attachResponseSink((_) {});
  final permissionPending = bridge.requestToolPermission(
    sessionId: 'joint-session',
    payload: const {
      'request_id': 'perm-old-client',
      'session_id': 'joint-session',
      'tool_call_id': 'call-old-permission',
      'tool_name': 'shell_execute',
      'tool_input': {'command': 'pwd'},
      'scope': 'once',
    },
  );
  final questionPending = bridge.requestToolPermission(
    sessionId: 'joint-session',
    payload: const {
      'request_id': 'ask-old-client',
      'session_id': 'joint-session',
      'tool_call_id': 'call-old-question',
      'tool_name': 'system_ask_user',
      'questions': [
        {
          'question': 'Pick one',
          'options': [
            {'label': 'one'},
          ],
        },
      ],
      'scope': 'once',
    },
  );
  await Future<void>.delayed(Duration.zero);
  final permissionOutcome = await bridge.handlePermissionResponse(
    CanonicalEvent(
      type: CanonicalEventTypes.toolPermissionResponse,
      sessionId: 'joint-session',
      payload: const {
        'session_id': 'joint-session',
        'request_id': 'perm-old-client',
        'allowed': true,
        'scope': 'once',
      },
    ),
  );
  final permissionDecision = await permissionPending.timeout(
    const Duration(seconds: 2),
  );
  final questionOutcome = await bridge.handlePermissionResponse(
    CanonicalEvent(
      type: CanonicalEventTypes.toolPermissionResponse,
      sessionId: 'joint-session',
      payload: const {
        'session_id': 'joint-session',
        'request_id': 'ask-old-client',
        'answer': 'one',
      },
    ),
  );
  final questionDecision = await questionPending.timeout(
    const Duration(seconds: 2),
  );
  return {
    'permission': {
      'accepted': permissionOutcome.isSuccess,
      'allowed': permissionDecision['allowed'] == true,
    },
    'question': {
      'accepted': questionOutcome.isSuccess,
      'answer': questionDecision['answer'],
    },
  };
}

void main() async {
  final block = {
    'state': 'running',
    'task_id': 'task-joint',
    'moved_at': '2026-12-23T10:00:30.000Z',
    'deadline_at': '2026-12-23T11:00:00.000Z',
  };
  Map<String, dynamic> secondEntry(BackgroundToolTaskStatus status) =>
      BackgroundResultDeliveryService.secondEntryEvent(
        sessionId: 'joint-session',
        taskId: 'task-joint',
        taskStatus: status.storageName,
        content: 'Background task task-joint ended.',
        timestamp: '2026-12-23T10:01:00.000Z',
        toolName: 'shell_execute',
        toolArguments: const {'command': 'sleep 10'},
      ).toJson();
  final oldAgent = AgentCapabilities(displayName: 'Old Agent').toJson();
  stdout.write(
    jsonEncode({
      'moved': AgentToCanonical.translate(
        _toolResult(metadata: {'background': block}),
      ).toJson(),
      'plain': AgentToCanonical.translate(_toolResult()).toJson(),
      'history': _historyRows(),
      'background_result': secondEntry(BackgroundToolTaskStatus.done),
      'background_result_timed_out': secondEntry(
        BackgroundToolTaskStatus.timedOut,
      ),
      'capabilities': {'old_agent': oldAgent},
      'old_client_cards': await _oldClientCardAnswers(),
      'commands': {
        'background': _commandShape(
          CanonicalEventTypes.toolBackgroundRequest,
        ),
        'cancel': _commandShape(CanonicalEventTypes.toolCancelRequest),
      },
    }),
  );
}
