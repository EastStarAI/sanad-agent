import 'dart:async';
import 'dart:convert';

import 'package:logging/logging.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_elicitation.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:test/test.dart';

Map<String, dynamic> _rawParams() => {
  'mode': 'form',
  'message': 'Send the prepared email?',
  'requestedSchema': {
    'type': 'object',
    'properties': {
      'recipient': {'type': 'string', 'title': 'Recipient', 'format': 'email'},
      'confirm': {'type': 'boolean', 'title': 'Confirm'},
      'access_token': {'type': 'string', 'format': 'password'},
    },
    'required': ['recipient'],
  },
};

Map<String, dynamic> _payload({String requestId = 'elicit-1'}) {
  final request = McpElicitationRequest.parseParams(
    _rawParams(),
    serverName: 'gmail',
  ).request!;
  return {
    'request_id': requestId,
    ...request.toPayload(workspaceId: 'workspace-1'),
  };
}

void main() {
  const secretValue = 'dummy-elicitation-secret-546';
  late PlatformRuntimeBridge bridge;
  late List<GatewayResponse> responses;

  setUp(() {
    bridge = PlatformRuntimeBridge();
    responses = <GatewayResponse>[];
    bridge.attachResponseSink(responses.add);
  });

  Map<String, dynamic> responsePayloadFrom(GatewayResponse response) =>
      Map<String, dynamic>.from(
        (response.message.metadata!['canonical_payload'] as Map),
      );

  group('PlatformRuntimeBridge MCP elicitation', () {
    test('matching session response resolves the waiter with typed values and no value in events or logs', () async {
      final capturedLogs = <String>[];
      final sub = Logger.root.onRecord.listen(
        (record) => capturedLogs.add('${record.message} ${record.error ?? ''}'),
      );
      addTearDown(sub.cancel);

      final pending = bridge.requestElicitationPermission(
        sessionId: 'session-1',
        payload: _payload(),
      );
      await Future<void>.delayed(Duration.zero);

      expect(responses, hasLength(1));
      final requestEvent = responsePayloadFrom(responses.first);
      expect(
        responses.first.message.metadata!['canonical_event_type'],
        CanonicalEventTypes.toolPermissionRequest,
      );
      expect(requestEvent['session_id'], 'session-1');
      expect(requestEvent['request_id'], 'elicit-1');
      expect(requestEvent['elicitation'], isMap);
      expect(jsonEncode([for (final r in responses) r.message.metadata?['canonical_payload']]), isNot(contains(secretValue)));

      final outcome = await bridge.handlePermissionResponse(
        CanonicalEvent(
          type: CanonicalEventTypes.toolPermissionResponse,
          sessionId: 'session-1',
          payload: {
            'session_id': 'session-1',
            'request_id': 'elicit-1',
            'elicitation_action': 'accept',
            'elicitation_content': {
              'recipient': 'person@example.com',
              'confirm': true,
              'access_token': secretValue,
            },
          },
        ),
      );

      expect(outcome.isSuccess, isTrue, reason: outcome.errorMessage);
      final decision = await pending;
      expect(decision['elicitation_action'], 'accept');
      expect(decision['elicitation_content'], {
        'recipient': 'person@example.com',
        'confirm': true,
        'access_token': secretValue,
      });

      expect(responses, hasLength(2));
      final resolution = responsePayloadFrom(responses.last);
      expect(
        responses.last.message.metadata!['canonical_event_type'],
        CanonicalEventTypes.toolPermissionResolved,
      );
      expect(resolution['outcome'], 'resolved');
      expect(resolution.containsKey('elicitation_content'), isFalse);
      expect(jsonEncode([for (final r in responses) r.message.metadata?['canonical_payload']]), isNot(contains(secretValue)));
      expect(capturedLogs.join('\n'), isNot(contains(secretValue)));

      final duplicate = await bridge.handlePermissionResponse(
        CanonicalEvent(
          type: CanonicalEventTypes.toolPermissionResponse,
          sessionId: 'session-1',
          payload: {
            'session_id': 'session-1',
            'request_id': 'elicit-1',
            'elicitation_action': 'accept',
            'elicitation_content': {
              'recipient': 'person@example.com',
              'access_token': secretValue,
            },
          },
        ),
      );
      expect(duplicate.isSuccess, isFalse);
      expect(duplicate.errorCode, 'ALREADY_RESOLVED');
      expect(jsonEncode([for (final r in responses) r.message.metadata?['canonical_payload']]), isNot(contains(secretValue)));
    });

    test('cross-session answer is rejected without consuming the pending request', () async {
      var completed = false;
      final pending = bridge.requestElicitationPermission(
        sessionId: 'session-alpha',
        payload: _payload(requestId: 'elicit-cross'),
      )..then((_) => completed = true);
      await Future<void>.delayed(Duration.zero);

      final wrongSession = await bridge.handlePermissionResponse(
        CanonicalEvent(
          type: CanonicalEventTypes.toolPermissionResponse,
          sessionId: 'session-beta',
          payload: {
            'session_id': 'session-beta',
            'request_id': 'elicit-cross',
            'elicitation_action': 'accept',
            'elicitation_content': {'recipient': 'person@example.com'},
          },
        ),
      );
      expect(wrongSession.isSuccess, isFalse);
      expect(wrongSession.outcome, 'cross_session_mismatch');
      expect(wrongSession.errorCode, 'CROSS_SESSION_MISMATCH');
      await Future<void>.delayed(Duration.zero);
      expect(completed, isFalse);

      final rightSession = await bridge.handlePermissionResponse(
        CanonicalEvent(
          type: CanonicalEventTypes.toolPermissionResponse,
          sessionId: 'session-alpha',
          payload: {
            'session_id': 'session-alpha',
            'request_id': 'elicit-cross',
            'elicitation_action': 'decline',
          },
        ),
      );
      expect(rightSession.isSuccess, isTrue, reason: rightSession.errorMessage);
      final decision = await pending;
      expect(decision['elicitation_action'], 'decline');
    });

    test('malformed accept is refused and leaves the request pending for a valid decision', () async {
      final pending = bridge.requestElicitationPermission(
        sessionId: 'session-1',
        payload: _payload(requestId: 'elicit-invalid'),
      );
      await Future<void>.delayed(Duration.zero);

      for (final body in <Map<String, dynamic>>[
        {'elicitation_action': 'accept'},
        {
          'elicitation_action': 'accept',
          'elicitation_content': <String, dynamic>{},
        },
        {
          'elicitation_action': 'accept',
          'elicitation_content': {'confirm': true},
        },
        {
          'elicitation_action': 'accept',
          'elicitation_content': {
            'recipient': 'not-an-email',
            'access_token': secretValue,
          },
        },
        {'allowed': true, 'decision': 'allow'},
      ]) {
        final outcome = await bridge.handlePermissionResponse(
          CanonicalEvent(
            type: CanonicalEventTypes.toolPermissionResponse,
            sessionId: 'session-1',
            payload: {
              'session_id': 'session-1',
              'request_id': 'elicit-invalid',
              ...body,
            },
          ),
        );
        expect(outcome.isSuccess, isFalse, reason: body.toString());
        expect(outcome.outcome, 'invalid_decision');
      }

      final valid = await bridge.handlePermissionResponse(
        CanonicalEvent(
          type: CanonicalEventTypes.toolPermissionResponse,
          sessionId: 'session-1',
          payload: const {
            'session_id': 'session-1',
            'request_id': 'elicit-invalid',
            'elicitation_action': 'cancel',
          },
        ),
      );
      expect(valid.isSuccess, isTrue, reason: valid.errorMessage);
      final decision = await pending;
      expect(decision['elicitation_action'], 'cancel');
    });

    test('timeout declines by timing out and emits a value-free timed_out resolution', () async {
      final pending = bridge.requestElicitationPermission(
        sessionId: 'session-1',
        payload: _payload(requestId: 'elicit-timeout'),
        timeout: const Duration(milliseconds: 25),
      );
      await expectLater(pending, throwsA(isA<TimeoutException>()));

      expect(responses, hasLength(2));
      final resolution = responsePayloadFrom(responses.last);
      expect(
        responses.last.message.metadata!['canonical_event_type'],
        CanonicalEventTypes.toolPermissionResolved,
      );
      expect(resolution['outcome'], 'timed_out');
      expect(resolution['request_id'], 'elicit-timeout');
      expect(jsonEncode([for (final r in responses) r.message.metadata?['canonical_payload']]), isNot(contains(secretValue)));
    });

    test('decline discards any submitted content instead of forwarding it', () async {
      final pending = bridge.requestElicitationPermission(
        sessionId: 'session-1',
        payload: _payload(requestId: 'elicit-decline-content'),
      );
      await Future<void>.delayed(Duration.zero);
      final outcome = await bridge.handlePermissionResponse(
        CanonicalEvent(
          type: CanonicalEventTypes.toolPermissionResponse,
          sessionId: 'session-1',
          payload: {
            'session_id': 'session-1',
            'request_id': 'elicit-decline-content',
            'elicitation_action': 'decline',
            'elicitation_content': {'access_token': secretValue},
          },
        ),
      );
      expect(outcome.isSuccess, isTrue, reason: outcome.errorMessage);
      final decision = await pending;
      expect(decision, {'elicitation_action': 'decline'});
      expect(jsonEncode([for (final r in responses) r.message.metadata?['canonical_payload']]), isNot(contains(secretValue)));
    });

    test('manager timeout reaches bridge and clears with timed_out before declining', () async {
      final manager = McpRuntimeManager(
        elicitationTimeout: const Duration(milliseconds: 25),
        elicitationPresenter: ({
          required String sessionId,
          required Map<String, dynamic> payload,
          required Duration? timeout,
        }) => bridge.requestElicitationPermission(
          sessionId: sessionId,
          payload: payload,
          timeout: timeout,
        ),
      );
      addTearDown(manager.dispose);

      final result = await manager.debugHandleElicitationRequest(
        serverName: 'gmail',
        params: _rawParams(),
        context: ToolContext(
          sessionId: 'session-1',
          metadata: const {
            'workspace': {'id': 'workspace-1'},
          },
        ),
      );
      expect(result, McpElicitation.declineResult());
      expect(responses, hasLength(2));
      final resolution = responsePayloadFrom(responses.last);
      expect(
        responses.last.message.metadata!['canonical_event_type'],
        CanonicalEventTypes.toolPermissionResolved,
      );
      expect(resolution['outcome'], 'timed_out');
      expect(jsonEncode([for (final r in responses) r.message.metadata?['canonical_payload']]), isNot(contains(secretValue)));
    });

    test('invalid elicitation payload is rejected before any event is emitted', () async {
      final pending = bridge.requestElicitationPermission(
        sessionId: 'session-1',
        payload: {
          'tool_name': McpElicitation.toolName,
          'request_id': 'elicit-bad',
          'elicitation': {
            'server_name': 'gmail',
            'message': 'Bad form',
            'fields': 'not-a-list',
          },
        },
      );
      await expectLater(pending, throwsA(isA<StateError>()));
      expect(responses, isEmpty);
    });

    test('zero-field confirmation accepts empty content and resolves without values', () async {
      final pending = bridge.requestElicitationPermission(
        sessionId: 'session-1',
        payload: {
          'tool_name': McpElicitation.toolName,
          'request_id': 'elicit-zero',
          'elicitation': {
            'server_name': 'gmail',
            'message': 'Send the prepared email?',
            'fields': <dynamic>[],
          },
        },
      );
      await Future<void>.delayed(Duration.zero);
      expect(responses, hasLength(1));

      final outcome = await bridge.handlePermissionResponse(
        CanonicalEvent(
          type: CanonicalEventTypes.toolPermissionResponse,
          sessionId: 'session-1',
          payload: const {
            'session_id': 'session-1',
            'request_id': 'elicit-zero',
            'elicitation_action': 'accept',
          },
        ),
      );
      expect(outcome.isSuccess, isTrue, reason: outcome.errorMessage);
      final decision = await pending;
      expect(decision['elicitation_action'], 'accept');
      expect(decision['elicitation_content'], <String, dynamic>{});
      expect(responses, hasLength(2));
      expect(
        responses.last.message.metadata!['canonical_event_type'],
        CanonicalEventTypes.toolPermissionResolved,
      );
    });

    test('answer reaches the owning tool flow and is not sent to another session', () async {
      final manager = McpRuntimeManager(
        elicitationTimeout: const Duration(seconds: 2),
        elicitationPresenter: ({
          required String sessionId,
          required Map<String, dynamic> payload,
          required Duration? timeout,
        }) => bridge.requestElicitationPermission(
          sessionId: sessionId,
          payload: payload,
          timeout: timeout,
        ),
      );
      addTearDown(manager.dispose);

      final handlerFuture = manager.debugHandleElicitationRequest(
        serverName: 'gmail',
        params: _rawParams(),
        context: ToolContext(
          sessionId: 'session-1',
          metadata: const {
            'workspace': {'id': 'workspace-1'},
          },
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(responses, hasLength(1));
      final requestEvent = responsePayloadFrom(responses.first);
      expect(requestEvent['session_id'], 'session-1');
      expect(requestEvent['workspace_id'], 'workspace-1');
      final requestId = requestEvent['request_id'] as String;

      final wrong = await bridge.handlePermissionResponse(
        CanonicalEvent(
          type: CanonicalEventTypes.toolPermissionResponse,
          sessionId: 'session-2',
          payload: {
            'session_id': 'session-2',
            'request_id': requestId,
            'elicitation_action': 'accept',
            'elicitation_content': {'recipient': 'other@example.com'},
          },
        ),
      );
      expect(wrong.isSuccess, isFalse);
      expect(wrong.errorCode, 'CROSS_SESSION_MISMATCH');

      final right = await bridge.handlePermissionResponse(
        CanonicalEvent(
          type: CanonicalEventTypes.toolPermissionResponse,
          sessionId: 'session-1',
          payload: {
            'session_id': 'session-1',
            'request_id': requestId,
            'elicitation_action': 'accept',
            'elicitation_content': {
              'recipient': 'person@example.com',
              'confirm': true,
              'access_token': secretValue,
            },
          },
        ),
      );
      expect(right.isSuccess, isTrue, reason: right.errorMessage);

      final result = await handlerFuture;
      expect(result, {
        'action': 'accept',
        'content': {
          'recipient': 'person@example.com',
          'confirm': true,
          'access_token': secretValue,
        },
      });
      expect(jsonEncode([for (final r in responses) r.message.metadata?['canonical_payload']]), isNot(contains(secretValue)));
    });

    test('live pending elicitation projects its payload and cancellation emits one cancelled outcome', () async {
      final pending = bridge.requestElicitationPermission(
        sessionId: 'session-live',
        payload: _payload(requestId: 'elicit-live'),
      );
      await Future<void>.delayed(Duration.zero);

      final projected = bridge.pendingPermissionRequestForSession('session-live');
      expect(projected, isNotNull);
      expect(projected!['request_id'], 'elicit-live');
      expect(projected['session_id'], 'session-live');
      expect(projected['elicitation'], isMap);
      expect(bridge.pendingPermissionSessionIds, contains('session-live'));

      await bridge.cancelPendingElicitationPermissions(sessionId: 'session-live');
      final decision = await pending;
      await Future<void>.delayed(Duration.zero);

      expect(decision, {'elicitation_action': 'decline'});
      expect(bridge.pendingPermissionRequestForSession('session-live'), isNull);
      expect(bridge.pendingPermissionSessionIds, isNot(contains('session-live')));
      final resolutions = responses
          .where(
            (response) =>
                response.message.metadata?['canonical_event_type'] ==
                CanonicalEventTypes.toolPermissionResolved,
          )
          .toList(growable: false);
      expect(resolutions, hasLength(1));
      final payload = responsePayloadFrom(resolutions.single);
      expect(payload['outcome'], 'cancelled');
      expect(payload['request_id'], 'elicit-live');

      final late = await bridge.handlePermissionResponse(
        CanonicalEvent(
          type: CanonicalEventTypes.toolPermissionResponse,
          sessionId: 'session-live',
          payload: const {
            'session_id': 'session-live',
            'request_id': 'elicit-live',
            'elicitation_action': 'accept',
          },
        ),
      );
      expect(late.isSuccess, isFalse);
      expect(late.errorCode, 'ALREADY_RESOLVED');
    });

    test('elicitation cancellation leaves an ordinary wait pending until all waits are cancelled', () async {
      final ordinary = bridge.requestToolPermission(
        sessionId: 'session-mixed',
        payload: const {
          'request_id': 'perm-mixed',
          'tool_name': 'run_terminal_command',
          'permission_class': 'elevated',
        },
      );
      final elicitation = bridge.requestElicitationPermission(
        sessionId: 'session-mixed',
        payload: _payload(requestId: 'elicit-mixed'),
      );
      await Future<void>.delayed(Duration.zero);

      expect(
        bridge.pendingPermissionRequestForSession('session-mixed')?['request_id'],
        'perm-mixed',
      );
      expect(
        bridge.pendingPermissionRequestIdsForSession('session-mixed'),
        ['perm-mixed', 'elicit-mixed'],
      );
      await bridge.cancelPendingElicitationPermissions(
        sessionId: 'session-mixed',
      );
      expect(await elicitation, {'elicitation_action': 'decline'});
      expect(
        bridge.pendingPermissionRequestForSession('session-mixed')?['request_id'],
        'perm-mixed',
      );
      expect(
        bridge.pendingPermissionRequestIdsForSession('session-mixed'),
        ['perm-mixed'],
      );

      await bridge.cancelPendingPermissionRequests(sessionId: 'session-mixed');
      final decision = await ordinary;
      await Future<void>.delayed(Duration.zero);
      expect(decision, {
        'allowed': false,
        'decision': 'deny',
        'scope': 'once',
        'cancelled': true,
      });
      expect(bridge.pendingPermissionRequestForSession('session-mixed'), isNull);
      expect(bridge.pendingPermissionRequestIdsForSession('session-mixed'), isEmpty);
      final cancelledResolutions = responses
          .where(
            (response) =>
                response.message.metadata?['canonical_event_type'] ==
                    CanonicalEventTypes.toolPermissionResolved &&
                responsePayloadFrom(response)['outcome'] == 'cancelled',
          )
          .toList(growable: false);
      expect(cancelledResolutions, hasLength(2));
    });
  });
}
