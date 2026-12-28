import 'dart:convert';

import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/translators/agent_to_canonical.dart';
import 'package:test/test.dart';

/// G4 of task 252ab: the moved call's background state is additive metadata on
/// the existing `tool_result` event. The event type, the terminal status and
/// every field an older reader knows stay exactly as they are; an older reader
/// simply ignores the new key.
Map<String, dynamic> _backgroundBlock() => {
  'state': 'running',
  'task_id': 'task-1',
  'moved_at': '2026-12-23T10:00:00.000Z',
};

GatewayResponse _toolStart({Map<String, dynamic>? metadata}) =>
    GatewayResponse(
      sessionId: 'session-252ab',
      message: Message(
        role: MessageRole.tool,
        content: '{"command":"sleep 10"}',
        metadata: metadata,
      ),
      toolName: 'shell_execute',
      toolCallId: 'call-bg-1',
      isToolUse: true,
    );

GatewayResponse _toolResult({Map<String, dynamic>? metadata}) =>
    GatewayResponse(
      sessionId: 'session-252ab',
      message: Message(
        role: MessageRole.tool,
        content: 'partial output',
        metadata: metadata,
      ),
      toolName: 'shell_execute',
      toolCallId: 'call-bg-1',
      isToolResult: true,
    );

/// The pre-background reader contract: it resolves the terminal event from the
/// fields that existed before this task and never looks at unknown keys.
Map<String, Object?> _legacyToolResultView(CanonicalEvent event) => {
  'type': event.type,
  'tool': event.payload['tool'],
  'output': event.payload['output'],
  'isError': event.payload['isError'],
  'status': event.payload['status'],
  'tool_call_id': event.payload['tool_call_id'],
};

void main() {
  group('AgentToCanonical tool_use background move metadata', () {
    test('projects background_move false only onto a blocked start event', () {
      final blocked = AgentToCanonical.translate(
        _toolStart(metadata: {'background_move': false}),
      );
      final allowed = AgentToCanonical.translate(_toolStart());

      expect(blocked.type, 'tool_use');
      expect(blocked.payload['background_move'], isFalse);
      expect(allowed.payload.containsKey('background_move'), isFalse);
      expect(allowed.payload['status'], 'running');
    });
  });

  group('AgentToCanonical tool_result background metadata', () {
    test('projects the background block onto the terminal payload', () {
      final event = AgentToCanonical.translate(
        _toolResult(metadata: {'background': _backgroundBlock()}),
      );

      expect(event.type, 'tool_result');
      expect(event.payload['background'], _backgroundBlock());
    });

    test('an older reader sees the same terminal event without the key', () {
      final withBlock = AgentToCanonical.translate(
        _toolResult(metadata: {'background': _backgroundBlock()}),
      );
      final withoutBlock = AgentToCanonical.translate(_toolResult());

      expect(
        _legacyToolResultView(withBlock),
        _legacyToolResultView(withoutBlock),
        reason: 'the additive key changes nothing the old reader resolves',
      );
      expect(withBlock.payload['status'], withoutBlock.payload['status']);
      expect(withBlock.type, withoutBlock.type);
    });

    test('the open payload survives a JSON round trip for both readers', () {
      final encoded = jsonEncode(
        AgentToCanonical.translate(
          _toolResult(metadata: {'background': _backgroundBlock()}),
        ).toJson(),
      );

      final decoded = CanonicalEvent.fromJson(
        jsonDecode(encoded) as Map<String, dynamic>,
      );
      expect(decoded.type, 'tool_result');
      expect(decoded.payload['background'], _backgroundBlock());
      expect(_legacyToolResultView(decoded)['status'], 'done');
    });
  });
}
