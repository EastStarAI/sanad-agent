import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/translators/agent_to_canonical.dart';
import 'package:test/test.dart';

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
  group('AgentToCanonical wire instants', () {
    test('final_answer timestamp is UTC with Z', () {
      final canonical = AgentToCanonical.translate(
        GatewayResponse(
          sessionId: 'session-1',
          message: Message(role: MessageRole.assistant, content: 'Done'),
          isComplete: true,
        ),
      );

      expect(canonical.type, 'final_answer');
      expectUtcWireInstant(canonical.payload['timestamp']);
    });

    test('final_answer prefers the stored completed_at over ingress received_at', () {
      final canonical = AgentToCanonical.translate(
        GatewayResponse(
          sessionId: 'session-1',
          message: Message(
            role: MessageRole.assistant,
            content: 'Done',
            metadata: const {
              'received_at': '2026-12-31T16:23:59.000Z',
              'completed_at': '2026-12-31T16:24:00.000Z',
            },
          ),
          isComplete: true,
        ),
      );

      expect(canonical.payload['timestamp'], '2026-12-31T16:24:00.000Z');
    });

    test('final_answer never publishes an ingress received_at as its time', () {
      final canonical = AgentToCanonical.translate(
        GatewayResponse(
          sessionId: 'session-1',
          message: Message(
            role: MessageRole.assistant,
            content: 'Done',
            metadata: const {'received_at': '2026-12-31T16:23:59.000Z'},
          ),
          isComplete: true,
        ),
      );

      expect(canonical.payload['timestamp'], isNot('2026-12-31T16:23:59.000Z'));
      expectUtcWireInstant(canonical.payload['timestamp']);
    });

    test('session_created fallback timestamps are UTC with Z', () {
      final canonical = AgentToCanonical.translate(
        GatewayResponse(
          sessionId: 'session-1',
          message: Message(role: MessageRole.assistant, content: 'New Chat'),
          isSessionCreated: true,
          isComplete: true,
        ),
      );

      expect(canonical.type, 'session_created');
      expectUtcWireInstant(canonical.payload['created_at']);
      expectUtcWireInstant(canonical.payload['updated_at']);
    });

    test('session_updated fallback timestamp is UTC with Z', () {
      final canonical = AgentToCanonical.translate(
        GatewayResponse(
          sessionId: 'session-1',
          message: Message(role: MessageRole.assistant, content: 'Renamed'),
          isSessionUpdated: true,
          isComplete: true,
        ),
      );

      expect(canonical.type, 'session_updated');
      expectUtcWireInstant(canonical.payload['updated_at']);
    });

    test('user_message without received_at emits a UTC timestamp', () {
      final canonical = AgentToCanonical.translate(
        GatewayResponse(
          sessionId: 'session-1',
          message: Message(role: MessageRole.user, content: 'Hello'),
          isComplete: true,
        ),
      );

      expect(canonical.type, 'user_message');
      expectUtcWireInstant(canonical.payload['timestamp']);
    });

    test('user_message normalizes a zone-less received_at to UTC', () {
      final local = DateTime(2026, 11, 13, 14, 50, 20, 123);
      final naive = local.toIso8601String();
      expect(naive, isNot(endsWith('Z')));

      final canonical = AgentToCanonical.translate(
        GatewayResponse(
          sessionId: 'session-1',
          message: Message(
            role: MessageRole.user,
            content: 'Hello',
            metadata: {'received_at': naive},
          ),
          isComplete: true,
        ),
      );

      expectUtcWireInstant(
        canonical.payload['timestamp'],
        expectedUtc: local.toUtc(),
      );
      expectUtcWireInstant(
        (canonical.payload['metadata'] as Map)['received_at'],
        expectedUtc: local.toUtc(),
      );
    });

    test('user_message preserves an explicit offset instant as UTC', () {
      final canonical = AgentToCanonical.translate(
        GatewayResponse(
          sessionId: 'session-1',
          message: Message(
            role: MessageRole.user,
            content: 'Hello',
            metadata: {'received_at': '2026-11-13T17:50:20.123+03:00'},
          ),
          isComplete: true,
        ),
      );

      expectUtcWireInstant(
        canonical.payload['timestamp'],
        expectedUtc: DateTime.utc(2026, 11, 13, 14, 50, 20, 123),
      );
    });

    test('tool_use normalizes zone-less started_at to UTC', () {
      final local = DateTime(2026, 11, 13, 14, 50, 21, 456);
      final naive = local.toIso8601String();

      final canonical = AgentToCanonical.translate(
        GatewayResponse(
          sessionId: 'session-1',
          message: Message(
            role: MessageRole.assistant,
            content: '{}',
            metadata: {'started_at': naive},
          ),
          isToolUse: true,
          toolName: 'shell_execute',
          toolCallId: 'call-1',
          isComplete: false,
        ),
      );

      expect(canonical.type, 'tool_use');
      expectUtcWireInstant(
        canonical.payload['started_at'],
        expectedUtc: local.toUtc(),
      );
    });

    test('tool_result normalizes zone-less timing metadata to UTC', () {
      final startedLocal = DateTime(2026, 11, 13, 14, 50, 21);
      final terminalLocal = DateTime(2026, 11, 13, 14, 50, 26);
      final metadata = {
        'display_error': 'quota reached',
        'started_at': startedLocal.toIso8601String(),
        'terminal_at': terminalLocal.toIso8601String(),
        'runtime_ms': 5000,
      };

      final canonical = AgentToCanonical.translate(
        GatewayResponse(
          sessionId: 'session-1',
          message: Message(
            role: MessageRole.tool,
            content: 'quota reached Ask the user to resolve this before trying again.',
            toolCallId: 'call-1',
            metadata: metadata,
          ),
          isToolResult: true,
          toolName: 'shell_execute',
          toolCallId: 'call-1',
        ),
      );

      expect(canonical.type, 'tool_result');
      expectUtcWireInstant(
        canonical.payload['started_at'],
        expectedUtc: startedLocal.toUtc(),
      );
      expectUtcWireInstant(
        canonical.payload['terminal_at'],
        expectedUtc: terminalLocal.toUtc(),
      );
      expect(canonical.payload['runtime_ms'], 5000);
      expect(canonical.payload['displayError'], 'quota reached');
      expect(
        canonical.payload['output'],
        'quota reached Ask the user to resolve this before trying again.',
      );
    });

    test('tool_use carries the Agent-resolved workspace path additively', () {
      final canonical = AgentToCanonical.translate(
        GatewayResponse(
          sessionId: 'session-1',
          message: Message(
            role: MessageRole.tool,
            content: '{"path":"/alias/repo/lib/a.dart"}',
            metadata: {'workspace_relative_path': 'lib/a.dart'},
          ),
          isToolUse: true,
          toolName: 'file_read',
          toolCallId: 'call-1',
          isComplete: false,
        ),
      );

      expect(canonical.type, 'tool_use');
      expect(canonical.payload['workspace_relative_path'], 'lib/a.dart');
    });

    test('tool_use without an Agent field keeps the old payload', () {
      final canonical = AgentToCanonical.translate(
        GatewayResponse(
          sessionId: 'session-1',
          message: Message(
            role: MessageRole.tool,
            content: '{"path":"lib/a.dart"}',
          ),
          isToolUse: true,
          toolName: 'file_read',
          toolCallId: 'call-1',
          isComplete: false,
        ),
      );

      expect(
        canonical.payload.containsKey('workspace_relative_path'),
        isFalse,
      );
    });
  });
}
