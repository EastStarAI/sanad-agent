/// Emits the real Agent wire output for the joint background test.
///
/// The Client's joint test runs this script with its own Dart SDK and decodes
/// stdout with the real Client mapper, so neither side is a checked-in fixture.
/// Run it by hand with: `cd agent && fvm dart run tool/background_wire_probe.dart`
library;

import 'dart:convert';
import 'dart:io';

import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_command_translator.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/translators/agent_to_canonical.dart';
import 'package:sanad_agent/interfaces/runtime/background_result_delivery.dart';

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

/// The command name and payload fields the Agent's translator accepts for one
/// Client request, derived from the real translator rather than restated.
Map<String, dynamic> _commandShape(String command) {
  final event = CanonicalCommandTranslator.translate({
    'command': command,
    'payload': {
      'request_id': 'req-joint',
      'session_id': 'joint-session',
      'tool_call_id': 'call-joint',
    },
  });
  return {
    'command': command,
    'accepted': event != null,
    'type': event?.type,
    'fields': event?.payload.keys.toList(growable: false),
  };
}

void main() {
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
      ).toJson();
  stdout.write(
    jsonEncode({
      'moved': AgentToCanonical.translate(
        _toolResult(metadata: {'background': block}),
      ).toJson(),
      'plain': AgentToCanonical.translate(_toolResult()).toJson(),
      'background_result': secondEntry(BackgroundToolTaskStatus.done),
      'background_result_timed_out': secondEntry(
        BackgroundToolTaskStatus.timedOut,
      ),
      'commands': {
        'background': _commandShape(
          CanonicalEventTypes.toolBackgroundRequest,
        ),
        'cancel': _commandShape(CanonicalEventTypes.toolCancelRequest),
      },
    }),
  );
}
