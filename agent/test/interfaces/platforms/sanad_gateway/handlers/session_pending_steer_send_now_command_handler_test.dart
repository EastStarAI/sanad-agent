import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/session_pending_steer_send_now_command_handler.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:test/test.dart';

import '../../../../support/in_memory_auth_manager.dart';

void main() {
  setUp(() async {
    await getIt.reset();
    registerInMemoryAuthManager();
  });

  tearDown(getIt.reset);
  CanonicalEvent command({
    String? sessionId = 'session-1',
    Map<String, dynamic> payload = const {},
  }) => CanonicalEvent(
    type: CanonicalEventTypes.sessionPendingSteerSendNow,
    sessionId: sessionId,
    payload: payload,
  );

  test('valid thin payload delegates one atomic transition and emits no duplicate result', () async {
    final orchestrator = _RecordingOrchestrator();
    final handler = SessionPendingSteerSendNowCommandHandler(
      orchestrator: orchestrator,
    );
    final envelopes = <Map<String, dynamic>>[];

    await handler.handle(
      command(
        payload: {
          'request_id': 'send-now-1',
          'session_id': 'session-1',
          'message_id': 'message-1',
          'text': 'must be ignored',
          'attachments': ['forbidden'],
          'stop': true,
          'steer': true,
          'draft_recovery': true,
          'resend': true,
        },
      ),
      (envelope) async => envelopes.add(envelope),
    );

    expect(orchestrator.calls, [
      {
        'session_id': 'session-1',
        'message_id': 'message-1',
        'request_id': 'send-now-1',
      },
    ]);
    expect(envelopes, isEmpty);
  });

  test('missing or blank identities reject with invalid_request without touching text', () async {
    final orchestrator = _RecordingOrchestrator();
    final handler = SessionPendingSteerSendNowCommandHandler(
      orchestrator: orchestrator,
    );
    final invalidCases = [
      command(
        payload: const {
          'request_id': 'r',
          'session_id': 's',
        },
      ),
      command(
        sessionId: null,
        payload: const {'request_id': 'r', 'message_id': 'm'},
      ),
      command(
        payload: const {'session_id': 's', 'message_id': 'm'},
      ),
      command(
        payload: const {
          'request_id': ' ',
          'session_id': 's',
          'message_id': 'm',
        },
      ),
    ];
    for (final event in invalidCases) {
      final envelopes = <Map<String, dynamic>>[];
      await handler.handle(
        event,
        (envelope) async => envelopes.add(envelope),
      );
      final envelope = envelopes.single;
      final result = envelope['payload'] as Map<String, dynamic>;
      expect(envelope['event'], CanonicalEventTypes.sessionPendingSteerSendNowResult);
      expect(result['outcome'], 'error');
      expect(
        (result['error'] as Map<String, dynamic>)['code'],
        'invalid_request',
      );
      expect(result['stopped_tool_call_ids'], isEmpty);
      expect(result['promoted'], isEmpty);
    }
    expect(orchestrator.calls, isEmpty);

    final envelopes = <Map<String, dynamic>>[];
    await handler.handle(
      command(
        sessionId: null,
        payload: const {
          'request_id': 'r',
          'session_id': 's',
          'message_id': 'm',
          'text': 'secret-should-not-leak',
          'attachments': ['forbidden'],
          'stop': true,
          'steer': true,
          'draft_recovery': true,
          'resend': true,
        },
      ),
      (envelope) async => envelopes.add(envelope),
    );
    // Extra fields are ignored: only the three thin identities matter.
    expect(envelopes, isEmpty);
    expect(orchestrator.calls.single, {
      'session_id': 's',
      'message_id': 'm',
      'request_id': 'r',
    });
  });

  test('missing runtime support emits pending_steer_unsupported', () async {
    final handler = SessionPendingSteerSendNowCommandHandler();
    final envelopes = <Map<String, dynamic>>[];

    await handler.handle(
      command(
        payload: {
          'request_id': 'send-now-1',
          'session_id': 'session-1',
          'message_id': 'message-1',
        },
      ),
      (envelope) async => envelopes.add(envelope),
    );

    final envelope = envelopes.single;
    final result = envelope['payload'] as Map<String, dynamic>;
    expect(envelope['event'], CanonicalEventTypes.sessionPendingSteerSendNowResult);
    expect(result['request_id'], 'send-now-1');
    expect(result['session_id'], 'session-1');
    expect(result['target_message_id'], 'message-1');
    expect(result['outcome'], 'error');
    expect(
      (result['error'] as Map<String, dynamic>)['code'],
      'pending_steer_unsupported',
    );
    expect(result['promoted'], isEmpty);
    expect(result.containsKey('text'), isFalse);
  });
}

class _RecordingOrchestrator extends SessionRunOrchestrator {
  final List<Map<String, String>> calls = [];

  @override
  Future<void> sendPendingSteerNow({
    required String sessionId,
    required String messageId,
    required String requestId,
  }) async {
    calls.add({
      'session_id': sessionId,
      'message_id': messageId,
      'request_id': requestId,
    });
  }

  @override
  Future<void> requestStop(
    String sessionId, {
    bool forceEmitStopped = false,
    String? stopRequestId,
    String? recoveryOwnerToken,
    String? stopRunId,
    bool preserveInteractiveWait = false,
  }) async {}

  @override
  Future<void> handleEvent(GatewayEvent event) async {}
}
