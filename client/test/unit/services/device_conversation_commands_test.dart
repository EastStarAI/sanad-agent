import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'dart:async';

import 'package:fake_async/fake_async.dart';

import 'package:sanad_client/features/conversations/data/mappers/unified_device_mapper.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_command_gateway.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_commands.dart';
import 'package:sanad_client/features/conversations/domain/models/compaction_command_rejection.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_history_commands.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/suspended_request_response.dart';
import 'package:sanad_client/features/conversations/domain/models/runtime_notice.dart';
import 'package:sanad_client/features/conversations/domain/models/turn_replay_result.dart';
import 'package:sanad_client/features/conversations/domain/models/session_query.dart';
import 'package:sanad_client/features/conversations/domain/models/session_search.dart';
import 'package:sanad_client/features/conversations/domain/models/slash_command_entry.dart';
import 'package:sanad_client/features/conversations/domain/models/stop_draft_recovery.dart';
import 'package:sanad_client/features/conversations/domain/models/suspended_answer_failure.dart';
import 'package:sanad_client/features/conversations/domain/stores/device_conversation_store.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_command_failure.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_file_content.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_snapshot.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../mocks/mock_socket_service.dart';

void main() {
  late FakeSanadSocketService socket;
  late SocketConversationCommandGateway gateway;
  late DeviceConversationStore store;
  late ConversationCommands commands;

  setUp(() {
    socket = FakeSanadSocketService()..setConnected(true);
    gateway = SocketConversationCommandGateway(
      config: DeviceConfig(id: 'agent-1', name: 'SanadAgent'),
      controller: socket,
    );
    store = DeviceConversationStore();
    commands = ConversationCommands(gateway: gateway, conversationStore: store, mapper: UnifiedDeviceMapper());
  });

  tearDown(() {
    gateway.dispose();
    store.dispose();
    socket.dispose();
  });

  test('sendMessage waits for the daemon user event and sends think command', () async {
    await commands.sendMessage('hello', sessionId: 'session-1');

    expect(store.currentMessages, isEmpty);
    expect(store.currentQueuedMessages, isEmpty);
    expect(store.isSessionProcessing('session-1'), isFalse);
    expect(socket.capturedCommands.single['command'], 'think');
    expect((socket.capturedCommands.single['payload'] as Map)['message'], 'hello');
  });

  test('remote attachment send waits for hosted admission before think', () async {
    socket.hostedAdmissionCompleter = Completer<List<String>>();
    final send = commands.sendMessageWithAttachments(
      'inspect',
      sessionId: 'session-1',
      attachments: const [
        {
          'name': 'private.png',
          'mime_type': 'image/png',
          'size_bytes': 1,
          'sha256': 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          'data_base64': 'AA==',
        },
      ],
    );
    await Future<void>.delayed(Duration.zero);

    expect(socket.capturedHostedAttachments, hasLength(1));
    expect(socket.capturedCommands, isEmpty);

    socket.hostedAdmissionCompleter!.complete(['opaque-attachment']);
    await send;

    final command = socket.capturedCommands.single;
    expect(command['command'], 'think');
    final payload = command['payload'] as Map<String, dynamic>;
    expect(payload['attachment_ids'], ['opaque-attachment']);
    expect(payload.containsKey('attachments'), isFalse);
    expect(payload.toString(), isNot(contains('AA==')));
  });

  test('steerMessage preserves queued text and stable request identity', () async {
    await commands.steerMessage(
      'use the safer migration',
      requestId: 'queued-request-1',
      sessionId: 'session-1',
    );

    final command = socket.capturedCommands.single;
    expect(command['command'], 'steer');
    final payload = command['payload'] as Map<String, dynamic>;
    expect(payload['request_id'], 'queued-request-1');
    expect(payload['target_request_id'], 'queued-request-1');
    expect(payload['command_request_id'], startsWith('req_'));
    expect(payload['session_id'], 'session-1');
    expect(payload['message'], 'use the safer migration');
    expect(
      payload.containsKey('steer_only'),
      isFalse,
      reason:
          'the Client keeps the legacy delivery classification: it never opts '
          'into the daemon `steer_only` rejection',
    );
  });

  test('cancelPendingSteer sends additive owner token with the caller command id', () async {
    final commandRequestId = await commands.cancelPendingSteer(
      requestId: 'steer-1',
      sessionId: 'session-1',
      commandRequestId: 'cancel-command-1',
      recoveryOwnerToken: 'owner-secret-1',
    );

    expect(commandRequestId, 'cancel-command-1');
    final command = socket.capturedCommands.single;
    expect(command['command'], 'session.pending_steer_cancel');
    expect(command['payload'], {
      'session_id': 'session-1',
      'request_id': 'steer-1',
      'command_request_id': 'cancel-command-1',
      'recovery_owner_token': 'owner-secret-1',
    });
  });

  test('cancelPendingSteer without token preserves legacy wire fields', () async {
    final commandRequestId = await commands.cancelPendingSteer(
      requestId: 'steer-2',
      sessionId: 'session-1',
    );

    expect(commandRequestId, startsWith('req_'));
    final command = socket.capturedCommands.single;
    expect(command['command'], 'session.pending_steer_cancel');
    expect(command['payload'], {
      'session_id': 'session-1',
      'request_id': 'steer-2',
      'command_request_id': commandRequestId,
    });
  });

  test('sendPendingSteerNow emits one intent-only command with exact fields', () async {
    final acceptedRequestId = await commands.sendPendingSteerNow(
      sessionId: 'session-1',
      messageId: 'message-1',
      requestId: 'send-now-1',
    );

    expect(acceptedRequestId, 'send-now-1');
    expect(socket.capturedCommands, hasLength(1));
    final command = socket.capturedCommands.single;
    expect(command['command'], 'session.pending_steer_send_now');
    final payload = command['payload'] as Map<String, dynamic>;
    expect(payload.keys.toSet(), {'request_id', 'session_id', 'message_id'});
    expect(payload, {
      'request_id': 'send-now-1',
      'session_id': 'session-1',
      'message_id': 'message-1',
    });
    expect(command.toString(), isNot(contains('stop')));
    expect(command.toString(), isNot(contains('steer_only')));
    expect(command.toString(), isNot(contains('draft')));
  });

  test('sendPendingSteerNow sends nothing while disconnected', () async {
    socket.setConnected(false);

    final acceptedRequestId = await commands.sendPendingSteerNow(
      sessionId: 'session-1',
      messageId: 'message-1',
      requestId: 'send-now-1',
    );

    expect(acceptedRequestId, isNull);
    expect(socket.capturedCommands, isEmpty);
  });

  test('requestToolBackground emits one request naming the call', () async {
    final requestId = await commands.requestToolBackground(
      sessionId: 'session-1',
      toolCallId: 'call-1',
    );

    expect(requestId, isNotNull);
    final command = socket.capturedCommands.single;
    expect(command['command'], 'tool_background_request');
    final payload = command['payload'] as Map<String, dynamic>;
    expect(payload.keys.toSet(), {'request_id', 'session_id', 'tool_call_id'});
    expect(payload, {
      'request_id': requestId,
      'session_id': 'session-1',
      'tool_call_id': 'call-1',
    });
  });

  test('cancelToolCall emits one cancel request naming the call', () async {
    final requestId = await commands.cancelToolCall(
      sessionId: 'session-1',
      toolCallId: 'call-1',
    );

    expect(requestId, isNotNull);
    final command = socket.capturedCommands.single;
    expect(command['command'], 'tool_cancel_request');
    expect(command['payload'], {
      'request_id': requestId,
      'session_id': 'session-1',
      'tool_call_id': 'call-1',
    });
  });

  test('tool controls send nothing while disconnected or unnamed', () async {
    socket.setConnected(false);
    // An unreachable Agent is reported, never mistaken for a sent request.
    await expectLater(
      commands.requestToolBackground(
        sessionId: 'session-1',
        toolCallId: 'call-1',
      ),
      throwsStateError,
    );
    await expectLater(
      commands.cancelToolCall(
        sessionId: 'session-1',
        toolCallId: 'call-1',
      ),
      throwsStateError,
    );
    socket.setConnected(true);
    expect(
      await commands.cancelToolCall(sessionId: 'session-1', toolCallId: ''),
      isNull,
    );
    expect(socket.capturedCommands, isEmpty);
  });

  test('deleteSession fails when the daemon does not confirm deletion', () async {
    socket.setConnected(false);

    await expectLater(
      commands.deleteSession('session-1'),
      throwsA(isA<StateError>()),
    );
  });

  test('sendMessage includes explicit message-scoped preferences when provided', () async {
    await commands.sendMessage(
      'hello',
      sessionId: 'session-1',
      workspaceId: 'workspace-1',
      context: '# Workspace context\n - Working directory: /repo',
      model: 'gpt-4o',
      thinkingMode: 'precise',
    );

    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    expect(payload['workspace_id'], 'workspace-1');
    expect(payload['context'], contains('Working directory'));
    expect(payload['model'], 'gpt-4o');
    expect(payload['thinking_mode'], 'precise');
  });

  test('updateSessionPreferences sends an explicit empty thinking mode to clear it', () async {
    final future = commands.updateSessionPreferences(
      sessionId: 'session-1',
      providerId: 'provider-1',
      thinkingMode: '',
    );

    final command = socket.capturedCommands.single;
    expect(command['command'], 'update_session_preferences');
    final payload = command['payload'] as Map<String, dynamic>;
    expect(payload, containsPair('provider_instance_id', 'provider-1'));
    expect(payload.containsKey('provider_id'), isFalse);
    expect(payload, containsPair('thinking_mode', ''));

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_updated',
      'payload': {
        'request_id': payload['request_id'],
        'session_id': 'session-1',
        'thinking_mode': null,
      },
    });

    await future;
  });

  test('updateSessionPreferences sends only the notification switch when it is the only change', () async {
    final future = commands.updateSessionPreferences(
      sessionId: 'session-1',
      notificationsEnabled: false,
    );

    final command = socket.capturedCommands.single;
    expect(command['command'], 'update_session_preferences');
    final payload = command['payload'] as Map<String, dynamic>;
    expect(payload, containsPair('notifications_enabled', false));
    expect(
      payload.keys,
      unorderedEquals(['request_id', 'session_id', 'notifications_enabled']),
      reason: 'the switch never restates the route it did not change',
    );

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_updated',
      'payload': {
        'request_id': payload['request_id'],
        'session_id': 'session-1',
        'metadata': {'notifications_enabled': false},
      },
    });

    await future;
  });

  test('updateSessionPreferences fails when the Agent answers nothing', () async {
    socket.setConnected(false);

    await expectLater(
      commands.updateSessionPreferences(
        sessionId: 'session-1',
        notificationsEnabled: false,
      ),
      throwsA(isA<StateError>()),
    );
  });

  test('replayTurn sends the current route and explicit safety confirmation', () async {
    final future = commands.replayTurn(
      sessionId: 'session-1',
      targetRequestId: 'target-1',
      targetMessageId: 'message-1',
      targetTurnId: 'turn-1',
      expectedHistoryRevision: 4,
      action: TurnReplayAction.edit,
      message: 'edited text',
      providerInstanceId: 'provider-current',
      modelId: 'model-current',
      thinkingMode: 'deep',
      confirmedReplayUnsafe: true,
    );

    final command = socket.capturedCommands.single;
    final payload = command['payload'] as Map<String, dynamic>;
    expect(command['command'], 'session.turn_replay');
    expect(payload['target_request_id'], 'target-1');
    expect(payload['target_message_id'], 'message-1');
    expect(payload['target_turn_id'], 'turn-1');
    expect(payload['expected_history_revision'], 4);
    expect(payload['provider_instance_id'], 'provider-current');
    expect(payload['model_id'], 'model-current');
    expect(payload['thinking_mode'], 'deep');
    expect(payload['confirmed_replay_unsafe'], isTrue);
    expect(payload['confirmed_drop_steers'], isFalse);
    expect(payload.containsKey('require_latest_root'), isFalse);

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session.turn_replay_result',
      'payload': {
        'request_id': payload['request_id'],
        'outcome': 'accepted',
        'replay_safety': 'unsafe',
        'requires_confirmation': false,
      },
    });

    final result = await future;
    expect(result.isAccepted, isTrue);
    expect(result.safety, TurnReplaySafety.unsafe);
  });

  test('replayTurn sends latest-root precondition when requested', () async {
    final future = commands.replayTurn(
      sessionId: 'session-1',
      targetRequestId: 'target-1',
      targetMessageId: 'message-1',
      targetTurnId: 'turn-1',
      expectedHistoryRevision: 4,
      action: TurnReplayAction.retry,
      requireLatestRoot: true,
    );

    final command = socket.capturedCommands.single;
    final payload = command['payload'] as Map<String, dynamic>;
    expect(command['command'], 'session.turn_replay');
    expect(payload['require_latest_root'], isTrue);

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session.turn_replay_result',
      'payload': {
        'request_id': payload['request_id'],
        'outcome': 'not_latest_turn',
        'replay_safety': 'safe',
        'requires_confirmation': false,
      },
    });

    final result = await future;
    expect(result.outcome, 'not_latest_turn');
  });

  test('forkSession sends target identity only and returns the child', () async {
    final future = commands.forkSession(
      sessionId: 'session-1',
      targetMessageId: 'm-final',
      targetTurnId: 'turn-2',
    );

    final command = socket.capturedCommands.single;
    final payload = command['payload'] as Map<String, dynamic>;
    expect(command['command'], 'session.fork');
    expect(payload['session_id'], 'session-1');
    expect(payload['target_message_id'], 'm-final');
    expect(payload['target_turn_id'], 'turn-2');
    expect(payload.containsKey('messages'), isFalse);

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session.fork_result',
      'payload': {
        'request_id': payload['request_id'],
        'outcome': 'accepted',
        'child': {
          'session_id': 'child-1',
          'title': '(1) Refactor auth',
          'created_at': '2026-08-30T00:00:00Z',
          'updated_at': '2026-08-30T00:00:00Z',
        },
      },
    });

    final result = await future;
    expect(result.isAccepted, isTrue);
    expect(result.child?.id, 'child-1');
    expect(result.child?.title, '(1) Refactor auth');
    expect(result.child?.deviceId, 'agent-1');
  });

  test('getWorkspaces requests available workspaces', () async {
    final future = commands.getWorkspaces();

    expect(socket.capturedCommands.single['command'], 'list_workspaces');
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'workspaces_list',
      'payload': {
        'request_id': payload['request_id'],
        'workspaces': [
          {
            'id': 'workspace-1',
            'name': 'desktop-agent',
            'path': '/repo',
            'trust_state': 'trusted',
          },
        ],
      },
    });

    final workspaces = await future;

    expect(workspaces, hasLength(1));
    expect(workspaces.single.id, 'workspace-1');
    expect(workspaces.single.path, '/repo');
  });

  test('concurrent session queries use unique ids and match out-of-order responses', () async {
    final futures = [
      commands.getSessions(
        query: SessionQueryRequest(workspaceId: 'workspace-1', limit: 6),
      ),
      commands.getSessions(
        query: SessionQueryRequest(workspaceId: 'workspace-2', limit: 6),
      ),
      commands.getSessions(
        query: SessionQueryRequest(unscopedOnly: true, limit: 6),
      ),
    ];

    expect(socket.capturedCommands, hasLength(3));
    final requestIds = socket.capturedCommands
        .map((command) => (command['payload'] as Map<String, dynamic>)['request_id'] as String)
        .toList(growable: false);
    expect(requestIds.toSet(), hasLength(requestIds.length));

    for (final command in socket.capturedCommands.reversed) {
      final payload = command['payload'] as Map<String, dynamic>;
      final workspaceId = payload['workspace_id'] as String?;
      final sectionId = workspaceId ?? 'unscoped';
      socket.eventRouter.routeEvent({
        'device_id': 'agent-1',
        'event': 'sessions_list',
        'payload': {
          'request_id': payload['request_id'],
          'sessions': [
            {
              'id': 'session-$sectionId',
              'title': sectionId,
              if (workspaceId != null) 'workspace_id': workspaceId,
            },
          ],
        },
      });
    }

    final results = await Future.wait(futures);
    expect(results[0].sessions.single.id, 'session-workspace-1');
    expect(results[1].sessions.single.id, 'session-workspace-2');
    expect(results[2].sessions.single.id, 'session-unscoped');
  });

  test('a correlated sessions_list reply reconciles the sidebar background summary', () async {
    // A live counts event raised the pulse; the task then ended while the
    // Client was away, so the zero event was missed and only the reply carries
    // the truth (a zero summary is omitted from the row).
    store.applyBackgroundTaskSummary('session-1', {'running': 1, 'awaiting': 0});
    expect(store.attentionStateFor('session-1').showsBackgroundPulse, isTrue);

    final future = commands.getSessions();

    final request = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'sessions_list',
      'payload': {
        'request_id': request['request_id'],
        'sessions': [
          {'id': 'session-1', 'title': 'Stopped'},
          {'id': 'session-2', 'title': 'Working', 'background_tasks': {'running': 2, 'awaiting': 0}},
        ],
      },
    });

    await future;
    expect(store.attentionStateFor('session-1').showsBackgroundPulse, isFalse);
    expect(store.attentionStateFor('session-2').backgroundSummary.running, 2);
    expect(store.attentionStateFor('session-2').showsBackgroundPulse, isTrue);
  });

  test('searchSessions maps correlated result metadata and device identity', () async {
    final future = commands.searchSessions(query: 'needle', limit: 7);

    final command = socket.capturedCommands.single;
    expect(command['command'], 'search_sessions');
    final request = command['payload'] as Map<String, dynamic>;
    expect(request['query'], 'needle');
    expect(request['limit'], 7);
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_search_results',
      'payload': {
        'request_id': request['request_id'],
        'results': [
          {
            'session': {'id': 'session-search', 'title': 'Found'},
            'match_kind': 'content',
            'snippet': 'safe needle snippet',
            'anchor_event_id': 'history:session-search:3:user_message:0',
          },
        ],
        'next_cursor': 'cursor-2',
        'has_more': true,
      },
    });

    final page = await future;
    expect(page.hits.single.session.deviceId, 'agent-1');
    expect(page.hits.single.snippet, 'safe needle snippet');
    expect(page.hits.single.anchorEventId, 'history:session-search:3:user_message:0');
    expect(page.nextCursor, 'cursor-2');
    expect(page.hasMore, isTrue);
  });

  test('searchSlashCommands requests runtime-owned slash suggestions', () async {
    final future = commands.searchSlashCommands(query: 'tes', workspaceId: 'workspace-1');

    expect(socket.capturedCommands.single['command'], 'search_slash_commands');
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    expect(payload['query'], 'tes');
    expect(payload['workspace_id'], 'workspace-1');
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'slash_commands_list',
      'payload': {
        'request_id': payload['request_id'],
        'commands': [
          {
            'command': 'test-sanad-plugin',
            'description': 'Prompts the model to test a plugin',
            'source': 'skill',
            'type': 'skill',
          },
          {
            'command': 'compact',
            'description': 'Compact conversation context',
            'source': 'sanad-agent',
            'type': 'runtime_action',
          },
          {
            'command': 'future-command',
            'source': 'sanad-agent',
            'type': 'unknown_future_type',
          },
        ],
      },
    });

    final commandsList = await future;

    expect(commandsList, hasLength(2));
    expect(commandsList.first.command, 'test-sanad-plugin');
    expect(commandsList.first.sourceId, 'skill');
    expect(commandsList.last.type, SlashCommandType.runtimeAction);
    expect(commandsList.last.invocationText, '/compact');
  });

  test('browseWorkspaceTree requests runtime-owned file tree data', () async {
    store.activateSession('session-1');
    final future = commands.browseWorkspaceTree(path: '/repo/apps');

    expect(socket.capturedCommands.single['command'], 'browse_workspace_tree');
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    expect(payload['path'], '/repo/apps');
    expect(payload['session_id'], 'session-1');
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'workspace_tree',
      'payload': {
        'request_id': payload['request_id'],
        'workspace_id': '/repo',
        'root_path': '/repo',
        'path': '/repo/apps',
        'parent_path': '/repo',
        'entries': [
          {
            'name': 'sanad-client',
            'path': '/repo/apps/sanad-client',
            'relative_path': 'apps/sanad-client',
            'type': 'directory',
            'size': 0,
          },
        ],
        'truncated': false,
      },
    });

    final snapshot = await future;

    expect(snapshot, isA<WorkspaceTreeSnapshot>());
    expect(snapshot.path, '/repo/apps');
    expect(snapshot.parentPath, '/repo');
    expect(snapshot.entries.single.name, 'sanad-client');
    expect(snapshot.entries.single.isDirectory, isTrue);
  });

  test('readWorkspaceFile sends the bounded page request and decodes the reply', () async {
    final future = commands.readWorkspaceFile(
      sessionId: 'session-1',
      workspaceId: 'workspace-1',
      path: 'notes.txt',
      offset: 2,
      limit: 5,
      expectedRevision: 'rev-1',
    );

    final command = socket.capturedCommands.single;
    expect(command['command'], 'read_workspace_file');
    final payload = command['payload'] as Map<String, dynamic>;
    expect(payload['session_id'], 'session-1');
    expect(payload['workspace_id'], 'workspace-1');
    expect(payload['path'], 'notes.txt');
    expect(payload['offset'], 2);
    expect(payload['limit'], 5);
    expect(payload['expected_revision'], 'rev-1');
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'workspace_file_content',
      'payload': {
        'request_id': payload['request_id'],
        'content': 'hello',
        'size': 6,
        'modified_at': '2026-01-02T03:04:05.000Z',
        'binary': false,
        'redacted': false,
        'truncated': false,
        'next_offset': null,
        'revision': 'rev-2',
      },
    });

    final page = await future;
    expect(page.state, WorkspaceFileReadState.content);
    expect(page.content, 'hello');
    expect(page.revision, 'rev-2');
  });

  test('createWorkspace sends a name without a path for managed remote create', () async {
    final future = commands.createWorkspace(name: 'remote-notes');

    expect(socket.capturedCommands.single['command'], 'create_workspace');
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    expect(payload.containsKey('path'), isFalse);
    expect(payload['name'], 'remote-notes');
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'workspace_created',
      'payload': {
        'request_id': payload['request_id'],
        'workspace': {
          'id': 'workspace-2',
          'name': 'remote-notes',
          'path': '/home/sanad/workspaces/remote-notes',
          'trust_state': 'trusted',
        },
      },
    });

    final workspace = await future;
    expect(workspace.id, 'workspace-2');
    expect(workspace.name, 'remote-notes');
  });

  test('createWorkspace sends only the picked path for a remote browser pick', () async {
    final future = commands.createWorkspace(
      path: '/home/sanad/workspaces/acc-123/parent/picked',
    );

    expect(socket.capturedCommands.single['command'], 'create_workspace');
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    expect(payload['path'], '/home/sanad/workspaces/acc-123/parent/picked');
    expect(payload.containsKey('name'), isFalse);
    expect(payload.containsKey('description'), isFalse);
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'workspace_created',
      'payload': {
        'request_id': payload['request_id'],
        'workspace': {
          'id': 'workspace-3',
          'name': 'picked',
          'path': '/home/sanad/workspaces/acc-123/parent/picked',
        },
      },
    });

    final workspace = await future;
    expect(workspace.name, 'picked');
  });

  test('browseWorkspaceTree surfaces a coded daemon rejection', () async {
    final future = commands.browseWorkspaceTree(path: '/etc');
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'error',
      'payload': {
        'request_id': payload['request_id'],
        'code': 'path_not_allowed',
        'message': 'Failed to browse workspace: outside the root.',
      },
    });

    await expectLater(
      future,
      throwsA(
        isA<WorkspaceCommandFailure>().having(
          (error) => error.code,
          'code',
          WorkspaceCommandFailure.pathNotAllowed,
        ),
      ),
    );
  });

  test('folder rename surfaces workspace_in_use as a coded failure', () async {
    final future = commands.renameFolder(path: '/root/parent', newName: 'moved');
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'error',
      'payload': {
        'request_id': payload['request_id'],
        'code': 'workspace_in_use',
        'message': 'Failed to rename folder: in use.',
      },
    });

    await expectLater(
      future,
      throwsA(
        isA<WorkspaceCommandFailure>().having(
          (error) => error.code,
          'code',
          WorkspaceCommandFailure.workspaceInUse,
        ),
      ),
    );
  });

  group('a correlated Gateway error is a failure, never an empty success (Task 124 D7)', () {
    void replyError(String command) {
      final payload = socket.capturedCommands.lastWhere((entry) => entry['command'] == command)['payload'] as Map;
      socket.eventRouter.routeEvent({
        'device_id': 'agent-1',
        'event': 'error',
        'payload': {
          'request_id': payload['request_id'],
          'code': 'device_unavailable',
          'message': 'The device did not answer.',
        },
      });
    }

    test('getSessions throws instead of returning no conversations', () async {
      final future = commands.getSessions(query: SessionQueryRequest(unscopedOnly: true, limit: 6));
      replyError('get_sessions');
      await expectLater(future, throwsA(isA<StateError>()));
    });

    test('getWorkspaces throws instead of returning no workspaces', () async {
      final future = commands.getWorkspaces();
      replyError('list_workspaces');
      await expectLater(future, throwsA(isA<StateError>()));
    });

    test('searchSessions surfaces the coded rejection', () async {
      final future = commands.searchSessions(query: 'shell');
      replyError('search_sessions');
      await expectLater(
        future,
        throwsA(isA<SessionSearchException>().having((error) => error.code, 'code', 'device_unavailable')),
      );
    });

    test('searchSlashCommands throws instead of returning no commands', () async {
      final future = commands.searchSlashCommands(query: 'he');
      replyError('search_slash_commands');
      await expectLater(future, throwsA(isA<StateError>()));
    });

    test('loadSessionHistory throws and keeps no empty history', () async {
      final future = commands.loadSessionHistory('session-1');
      replyError('get_session_history');
      await expectLater(future, throwsA(isA<StateError>()));
      expect(store.currentMessages, isEmpty);
    });

    test('createSession and deleteSession throw on a rejection', () async {
      final created = commands.createSession(title: 'New');
      replyError('create_session');
      await expectLater(created, throwsA(isA<StateError>()));

      final deleted = commands.deleteSession('session-1');
      replyError('delete_session');
      await expectLater(deleted, throwsA(isA<StateError>()));
    });

    test('updateSessionPreferences throws on a rejection', () async {
      final future = commands.updateSessionPreferences(sessionId: 'session-1', model: 'model-a');
      replyError('update_session_preferences');
      await expectLater(future, throwsA(isA<StateError>()));
    });
  });

  test('createWorkspace sends path and returns the created workspace', () async {
    final future = commands.createWorkspace(path: '/repo', name: 'desktop-agent');

    expect(socket.capturedCommands.single['command'], 'create_workspace');
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    expect(payload['path'], '/repo');
    expect(payload['name'], 'desktop-agent');
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'workspace_created',
      'payload': {
        'request_id': payload['request_id'],
        'workspace': {
          'id': 'workspace-1',
          'name': 'desktop-agent',
          'path': '/repo',
          'trust_state': 'trusted',
        },
      },
    });

    final workspace = await future;

    expect(workspace.id, 'workspace-1');
    expect(workspace.name, 'desktop-agent');
  });

  test('workspace relocation sends the id and path, then retries with the preview ticket', () async {
    final future = commands.relocateWorkspace(
      workspaceId: ' ws-1 ',
      newPath: ' /root/acc/target ',
    );
    var command = socket.capturedCommands.single;
    expect(command['command'], 'workspace.relocate');
    var payload = command['payload'] as Map<String, dynamic>;
    // Change Path sends nothing but the workspace and the chosen folder.
    expect(payload.keys.toSet(), {'request_id', 'workspace_id', 'new_path'});
    expect(payload['workspace_id'], 'ws-1');
    expect(payload['new_path'], '/root/acc/target');

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'workspace.relocate.preview',
      'payload': {
        'request_id': payload['request_id'],
        'confirmation_token': 'ticket-1',
        'confirmation_fingerprint': 'fingerprint-1',
        'summary': {'workspace_id': 'ws-1'},
      },
    });
    await Future<void>.delayed(Duration.zero);

    expect(socket.capturedCommands, hasLength(2));
    command = socket.capturedCommands.last;
    payload = command['payload'] as Map<String, dynamic>;
    expect(command['command'], 'workspace.relocate');
    expect(payload['workspace_id'], 'ws-1');
    expect(payload['new_path'], '/root/acc/target');
    expect(payload['confirmation_token'], 'ticket-1');
    expect(payload['confirmation_fingerprint'], 'fingerprint-1');

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'workspace.relocated',
      'payload': {
        'request_id': payload['request_id'],
        'workspace': {
          'id': 'ws-1',
          'name': 'app',
          'path': '/root/acc/target',
        },
      },
    });

    final workspace = await future;
    expect(workspace.path, '/root/acc/target');
  });

  test('workspace relocation surfaces the correlated daemon error', () async {
    final future = commands.relocateWorkspace(
      workspaceId: 'workspace-1',
      newPath: '/repo/already-connected',
    );
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'error',
      'payload': {
        'request_id': payload['request_id'],
        'message': 'That folder is already connected to another workspace.',
      },
    });

    await expectLater(
      future,
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          'That folder is already connected to another workspace.',
        ),
      ),
    );
  });

  test('folder mutations send exact payloads and require matching acknowledgments', () async {
    final createFuture = commands.createFolder(
      parentPath: ' /repo ',
      name: ' child ',
    );
    var command = socket.capturedCommands.single;
    var payload = command['payload'] as Map<String, dynamic>;
    expect(command['command'], 'workspace.create_folder');
    expect(payload['parent_path'], '/repo');
    expect(payload['name'], 'child');
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'workspace.folder_created',
      'payload': {
        'request_id': payload['request_id'],
        'path': '/repo/child',
      },
    });
    await createFuture;

    socket.clearCaptured();
    final renameFuture = commands.renameFolder(
      path: '/repo/child',
      newName: 'renamed',
    );
    command = socket.capturedCommands.single;
    payload = command['payload'] as Map<String, dynamic>;
    expect(command['command'], 'workspace.rename_folder');
    expect(payload['path'], '/repo/child');
    expect(payload['new_name'], 'renamed');
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'workspace.folder_renamed',
      'payload': {
        'request_id': payload['request_id'],
        'path': '/repo/renamed',
      },
    });
    await renameFuture;

    socket.clearCaptured();
    final deleteFuture = commands.deleteFolder(path: '/repo/renamed');
    command = socket.capturedCommands.single;
    payload = command['payload'] as Map<String, dynamic>;
    expect(command['command'], 'workspace.delete_folder');
    expect(payload['path'], '/repo/renamed');
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'workspace.folder_deleted',
      'payload': {
        'request_id': payload['request_id'],
        'path': '/repo/renamed',
      },
    });
    await deleteFuture;
  });

  test('workspace removal requires the matching record-only acknowledgment', () async {
    final future = commands.removeWorkspace(workspaceId: ' workspace-1 ');
    final command = socket.capturedCommands.single;
    final payload = command['payload'] as Map<String, dynamic>;
    expect(command['command'], 'workspace.remove');
    expect(payload['workspace_id'], 'workspace-1');

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'workspace.removed',
      'payload': {
        'request_id': payload['request_id'],
        'workspace_id': 'workspace-1',
      },
    });

    await future;
  });

  test('folder mutation surfaces daemon errors and disconnected requests', () async {
    final future = commands.createFolder(parentPath: '/repo', name: 'taken');
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'error',
      'payload': {
        'request_id': payload['request_id'],
        'message': 'A folder with that name already exists.',
      },
    });

    await expectLater(
      future,
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('already exists'),
        ),
      ),
    );

    socket.setConnected(false);
    await expectLater(
      commands.deleteFolder(path: '/repo/taken'),
      throwsA(isA<StateError>()),
    );
  });

  test('createSession sends placeholder ownership and returns the created session', () async {
    final future = commands.createSession(
      title: 'Created',
      isTitlePlaceholder: true,
      workspaceId: 'workspace-1',
    );

    expect(socket.capturedCommands.single['command'], 'create_session');
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    expect(payload['title'], 'Created');
    expect(payload['title_is_placeholder'], isTrue);
    expect(payload['workspace_id'], 'workspace-1');
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_created',
      'payload': {
        'request_id': payload['request_id'],
        'session_id': 'session-1',
        'title': 'Created',
        'device_id': 'agent-1',
        'workspace_id': 'workspace-1',
        'workspace_name': 'desktop-agent',
        'workspace_path': '/repo',
        'created_at': '2026-01-01T00:00:00Z',
      },
    });

    final session = await future;

    expect(session.id, 'session-1');
    expect(session.workspaceId, 'workspace-1');
  });

  test('sendMessage creates a stable session id for a new conversation', () async {
    await commands.sendMessage('first draft message');

    final firstPayload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    final generatedSessionId = firstPayload['session_id'] as String?;

    expect(generatedSessionId, isNotNull);
    expect(generatedSessionId, isNotEmpty);
    expect(store.currentMessages, isEmpty);
    expect(store.currentSessionId, generatedSessionId);
  });

  test('sendMessage reuses generated session id until server confirms the session', () async {
    await commands.sendMessage('first draft message');
    final firstPayload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    final generatedSessionId = firstPayload['session_id'] as String;

    await commands.sendMessage('second draft message');

    final secondPayload = socket.capturedCommands.last['payload'] as Map<String, dynamic>;
    expect(secondPayload['session_id'], generatedSessionId);
    expect(store.currentMessages, isEmpty);
  });

  test('sendMessage leaves busy-session classification to the daemon', () async {
    await commands.sendMessage('first message', sessionId: 'session-1');
    socket.clearCaptured();

    await commands.sendMessage('second message while busy', sessionId: 'session-1');

    expect(store.currentMessages, isEmpty);
    expect(store.currentQueuedMessages, isEmpty);
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    expect(payload, isNot(contains('mode')));
  });

  test('sendMessage sends explicit queue intent while session is busy', () async {
    await commands.sendMessage('first message', sessionId: 'session-1');
    socket.clearCaptured();

    await commands.sendMessage(
      'queued follow-up message',
      sessionId: 'session-1',
      intent: MessageDeliveryIntent.queue,
    );

    expect(store.currentMessages, isEmpty);
    expect(store.currentQueuedMessages, isEmpty);
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    expect(payload['delivery_intent'], 'queue');
  });

  test('stop uses generated session id for a new conversation', () async {
    await commands.sendMessage('first draft message');
    final thinkPayload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    final generatedSessionId = thinkPayload['session_id'] as String;

    await commands.stop();

    expect(socket.capturedCommands.last['command'], 'stop');
    expect((socket.capturedCommands.last['payload'] as Map<String, dynamic>)['session_id'], generatedSessionId);
    expect(store.isCurrentConversationProcessing, isTrue);
  });

  test('loadSessionHistory requests history and updates the conversation store', () async {
    final future = commands.loadSessionHistory('session-1');

    expect(socket.capturedCommands.single['command'], 'get_session_history');
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': payload['request_id'],
        'messages': [
          {
            'id': 1,
            'sender': 'ai',
            'type': 'final_answer',
            'content': 'done',
            'created_at': '2026-01-01T00:00:00Z',
          },
        ],
      },
    });

    final history = await future;

    expect(history, hasLength(1));
    expect(store.currentMessages.single.kind, EventKind.finalAnswer);
    expect(store.currentMessages.single.text, 'done');
  });

  test('history hydration emits pending_delete stop recovery for a deleted pending steer', () async {
    store.activateSession('session-1');
    final recoveryFuture = store.stopRecoveries.first;
    final future = commands.loadSessionHistory('session-1');
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': payload['request_id'],
        'messages': const [],
        'pending_steers': const [],
        'stop_draft_recovery': {
          'session_id': 'session-1',
          'stop_request_id': 'delete-command-history',
          'recovery_reason': 'pending_delete',
          'claim_required': false,
          'items': [
            {
              'request_id': 'pending-history-1',
              'source': 'pending_steer',
              'text': 'Restore from history',
              'received_at': '2026-07-15T10:00:00Z',
            },
          ],
        },
      },
    });

    await future;
    final recovery = await recoveryFuture;
    expect(recovery.sessionId, 'session-1');
    expect(recovery.stopRequestId, 'delete-command-history');
    expect(recovery.recoveryReason, 'pending_delete');
    expect(recovery.claimRequired, isFalse);
    expect(recovery.inputs, hasLength(1));
    expect(recovery.inputs.single.requestId, 'pending-history-1');
    expect(recovery.inputs.single.source, 'pending_steer');
    expect(recovery.inputs.single.text, 'Restore from history');
  });

  test('history hydration records authoritative stop recovery presence and absence', () async {
    store.activateSession('session-1');
    final snapshots = <StopRecoveryHistorySnapshot>[];
    final subscription = store.stopRecoveryHistory.listen(snapshots.add);
    addTearDown(subscription.cancel);

    Future<void> hydrate({Map<String, dynamic>? stopRecovery}) async {
      final future = commands.loadSessionHistory('session-1');
      final payload = socket.capturedCommands.last['payload'] as Map<String, dynamic>;
      socket.eventRouter.routeEvent({
        'device_id': 'agent-1',
        'event': 'session_history',
        'payload': {
          'request_id': payload['request_id'],
          'messages': const [],
          'pending_steers': const [],
          if (stopRecovery != null) 'stop_draft_recovery': stopRecovery,
        },
      });
      await future;
      await Future<void>.delayed(Duration.zero);
    }

    await hydrate();
    expect(
      snapshots.last,
      const StopRecoveryHistorySnapshot(sessionId: 'session-1'),
    );

    snapshots.clear();
    await hydrate(
      stopRecovery: const {
        'session_id': 'session-1',
        'stop_request_id': 'delete-command-authority',
        'recovery_reason': 'pending_delete',
        'claim_required': false,
        'items': [
          {
            'request_id': 'pending-authority-1',
            'source': 'pending_steer',
            'text': 'Authoritative recovery',
          },
        ],
      },
    );
    expect(
      snapshots.last,
      const StopRecoveryHistorySnapshot(
        sessionId: 'session-1',
        stopRequestId: 'delete-command-authority',
      ),
    );
  });

  test('history hydration reconciles a delivered steer by request id', () async {
    Future<void> hydrateSteerHistory() async {
      final future = commands.loadSessionHistory('session-1');
      final payload = socket.capturedCommands.last['payload'] as Map<String, dynamic>;
      socket.eventRouter.routeEvent({
        'device_id': 'agent-1',
        'event': 'session_history',
        'payload': {
          'request_id': payload['request_id'],
          'has_more': false,
          'messages': [
            {
              'event_id': 'history:session-1:10:tool_result:0',
              'type': 'tool_result',
              'tool': 'shell_execute',
              'output': 'done',
              'status': 'done',
              'tool_call_id': 'tool-before-steer',
              'session_id': 'session-1',
              'created_at': '2026-09-02T13:59:58Z',
            },
            {
              'event_id': 'history:session-1:10:user_message:1',
              'type': 'user_message',
              'content': 'show the secret timestamps',
              'session_id': 'session-1',
              'request_id': 'steer-request-1',
              'created_at': '2026-09-02T13:59:59Z',
              'metadata': {
                'steer': true,
                'input_kind': 'steer',
                'request_id': 'steer-request-1',
              },
            },
            {
              'event_id': 'history:session-1:11:final_answer:0',
              'type': 'final_answer',
              'content': 'final response',
              'session_id': 'session-1',
              'created_at': '2026-09-02T14:00:10Z',
            },
          ],
          'pending_steers': [
            {
              'session_id': 'session-1',
              'request_id': 'steer-request-1',
              'run_id': 'run-1',
              'generation': 1,
              'text': 'show the secret timestamps',
              'received_at': '2026-09-02T13:59:59Z',
              'updated_at': '2026-09-02T14:00:10Z',
              'state': 'delivered',
              'revision': 3,
            },
          ],
        },
      });
      await future;
    }

    await hydrateSteerHistory();

    expect(store.currentMessages, hasLength(3));
    expect(store.currentMessages[1].id, 'history:session-1:10:user_message:1');
    expect(store.currentMessages[1].requestId, 'steer-request-1');
    expect(store.currentMessages[1].metadata?['pending_steer_state'], 'delivered');
    expect(
      store.currentMessages.where(
        (event) => event.kind == EventKind.userMessage && event.requestId == 'steer-request-1',
      ),
      hasLength(1),
    );

    socket.clearCaptured();
    final other = commands.loadSessionHistory('session-2');
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': payload['request_id'],
        'has_more': false,
        'messages': const [],
      },
    });
    await other;

    socket.clearCaptured();
    await hydrateSteerHistory();

    expect(store.currentMessages, hasLength(3));
    expect(store.currentMessages[1].id, 'history:session-1:10:user_message:1');
    expect(
      store.currentMessages.where(
        (event) => event.kind == EventKind.userMessage && event.requestId == 'steer-request-1',
      ),
      hasLength(1),
    );
  });

  test('loadOlderSessionHistory coalesces and prepends stable unique events', () async {
    final initial = commands.loadSessionHistory('session-1');
    final initialPayload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': initialPayload['request_id'],
        'has_more': true,
        'next_cursor': 'cursor-1',
        'messages': [
          {
            'id': 'history:session-1:2:user_message:0',
            'event_id': 'history:session-1:2:user_message:0',
            'type': 'user_message',
            'content': 'newer',
            'created_at': '2026-01-02T00:00:00Z',
          },
        ],
      },
    });
    await initial;
    socket.clearCaptured();

    final first = commands.loadOlderSessionHistory('session-1');
    final second = commands.loadOlderSessionHistory('session-1');

    expect(socket.capturedCommands, hasLength(1));
    final olderPayload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    expect(olderPayload['cursor'], 'cursor-1');
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': olderPayload['request_id'],
        'has_more': false,
        'messages': [
          {
            'id': 'history:session-1:1:user_message:0',
            'event_id': 'history:session-1:1:user_message:0',
            'type': 'user_message',
            'content': 'older',
            'created_at': '2026-01-01T00:00:00Z',
          },
          {
            'id': 'history:session-1:2:user_message:0',
            'event_id': 'history:session-1:2:user_message:0',
            'type': 'user_message',
            'content': 'newer duplicate',
            'created_at': '2026-01-02T00:00:00Z',
          },
        ],
      },
    });
    await Future.wait([first, second]);

    expect(store.currentMessages.map((event) => event.text), ['older', 'newer']);
    expect(store.historyHasMore, isFalse);
    expect(store.historyNextCursor, isNull);
  });

  test('older page merges tool-use into an existing terminal result', () async {
    final initial = commands.loadSessionHistory('session-1');
    var payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': payload['request_id'],
        'has_more': true,
        'next_cursor': 'tool-older',
        'messages': [
          {
            'type': 'tool_result',
            'tool': 'shell_execute',
            'output': '{"isError":false,"output":"done\\n"}',
            'status': 'done',
            'tool_call_id': 'call-result-first',
            'session_id': 'session-1',
            'created_at': '2026-09-02T00:00:01Z',
          },
        ],
      },
    });
    await initial;
    socket.clearCaptured();

    final older = commands.loadOlderSessionHistory('session-1');
    payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': payload['request_id'],
        'has_more': false,
        'messages': [
          {
            'type': 'tool_use',
            'tool': 'shell_execute',
            'input': {'command': 'echo done'},
            'status': 'done',
            'tool_call_id': 'call-result-first',
            'session_id': 'session-1',
            'created_at': '2026-09-02T00:00:00Z',
          },
        ],
      },
    });
    await older;

    expect(store.currentMessages, hasLength(1));
    expect(store.currentMessages.single.toolInput, {'command': 'echo done'});
    expect(
      store.currentMessages.single.toolOutput,
      '{"isError":false,"output":"done\\n"}',
    );
    expect(store.currentMessages.single.status, EventStatus.done);
  });

  test('complete loaded history survives session navigation and tail refresh', () async {
    store.activateSession('session-1');
    store.setHistory([
      CanonicalEvent(
        id: 'history:session-1:1:user_message:0',
        kind: EventKind.userMessage,
        text: 'oldest',
        timestamp: DateTime.utc(2026, 1, 1),
      ),
      CanonicalEvent(
        id: 'history:session-1:2:user_message:0',
        kind: EventKind.userMessage,
        text: 'newer',
        timestamp: DateTime.utc(2026, 1, 2),
      ),
    ]);

    final other = commands.loadSessionHistory('session-2');
    var payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': payload['request_id'],
        'messages': [_historyRow('other', 'other session')],
      },
    });
    await other;
    socket.clearCaptured();

    final restored = commands.loadSessionHistory('session-1');
    expect(store.currentMessages.map((event) => event.text), [
      'oldest',
      'newer',
    ]);
    payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': payload['request_id'],
        'has_more': true,
        'next_cursor': 'tail-cursor',
        'messages': [
          _historyRow('history:session-1:2:user_message:0', 'newer refreshed'),
          _historyRow('history:session-1:3:user_message:0', 'latest'),
        ],
      },
    });
    await restored;

    expect(store.currentMessages.map((event) => event.text), [
      'oldest',
      'newer refreshed',
      'latest',
    ]);
    expect(store.historyHasMore, isFalse);
    expect(store.historyNextCursor, isNull);
  });

  test('retained terminal result merges with both hydrated tool fragments', () async {
    store.activateSession('session-1');
    store.setHistory([
      CanonicalEvent(
        id: 'tool_call-hydration-race',
        kind: EventKind.toolCall,
        status: EventStatus.done,
        tool: const {
          'name': 'shell_execute',
          'output': '{"isError":false,"output":"153\\n/path\\n"}',
        },
        timestamp: DateTime.utc(2026, 9, 2, 0, 0, 1),
        toolCallId: 'call-hydration-race',
      ),
    ]);

    final history = commands.loadSessionHistory('session-1');
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': payload['request_id'],
        'has_more': false,
        'messages': [
          {
            'type': 'tool_use',
            'tool': 'shell_execute',
            'input': {'command': 'generate output'},
            'status': 'done',
            'tool_call_id': 'call-hydration-race',
            'session_id': 'session-1',
            'created_at': '2026-09-02T00:00:00Z',
          },
          {
            'type': 'tool_result',
            'tool': 'shell_execute',
            'output': '{"isError":false,"output":"153\\n/path\\n"}',
            'status': 'done',
            'tool_call_id': 'call-hydration-race',
            'session_id': 'session-1',
            'created_at': '2026-09-02T00:00:01Z',
          },
        ],
      },
    });
    await history;

    expect(store.currentMessages, hasLength(1));
    expect(store.currentMessages.single.toolInput, {
      'command': 'generate output',
    });
    expect(
      store.currentMessages.single.toolOutput,
      '{"isError":false,"output":"153\\n/path\\n"}',
    );
    expect(store.currentMessages.single.status, EventStatus.done);
  });

  test('anchored history sends the stable event id and replaces only on success', () async {
    final tail = commands.loadSessionHistory('session-1');
    var payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': payload['request_id'],
        'messages': [_historyRow('tail', 'tail')],
      },
    });
    await tail;
    socket.clearCaptured();

    final anchored = commands.loadAnchoredSessionHistory(
      'session-1',
      'history:session-1:42:user_message:0',
    );
    payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    expect(payload['anchor_event_id'], 'history:session-1:42:user_message:0');
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': payload['request_id'],
        'page_kind': 'anchor',
        'messages': [_historyRow('anchor', 'anchored')],
      },
    });
    await anchored;

    expect(store.currentMessages.single.text, 'anchored');
  });

  test('anchored history appends bounded newer pages without duplicates', () async {
    final anchored = commands.loadAnchoredSessionHistory(
      'session-1',
      'history:session-1:1:user_message:0',
    );
    var payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': payload['request_id'],
        'page_kind': 'anchor',
        'has_newer': true,
        'next_newer_cursor': 'newer-1',
        'messages': [_historyRow('event-1', 'first')],
      },
    });
    await anchored;
    socket.clearCaptured();

    final newer = commands.loadNewerSessionHistory('session-1');
    payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    expect(payload['cursor'], 'newer-1');
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': payload['request_id'],
        'page_kind': 'newer',
        'has_newer': false,
        'messages': [
          _historyRow('event-1', 'first duplicate'),
          _historyRow('event-2', 'second'),
        ],
      },
    });
    await newer;

    expect(store.currentMessages.map((event) => event.text), [
      'first duplicate',
      'second',
    ]);
    expect(store.historyHasNewer, isFalse);
    expect(store.historyNextNewerCursor, isNull);
  });

  test('newer page resolves a tool left running at the anchor boundary', () async {
    final anchored = commands.loadAnchoredSessionHistory(
      'session-1',
      'history:session-1:1:tool_use:0',
    );
    var payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': payload['request_id'],
        'has_newer': true,
        'next_newer_cursor': 'tool-newer',
        'messages': [
          {
            'id': 'tool-use',
            'type': 'tool_use',
            'tool': 'shell_execute',
            'input': {'command': 'echo done'},
            'tool_call_id': 'call-page-boundary',
            'model_step_id': 'step-boundary',
            'session_id': 'session-1',
            'created_at': '2026-09-01T00:00:00Z',
          },
        ],
      },
    });
    await anchored;
    expect(store.currentMessages.single.status, EventStatus.running);
    socket.clearCaptured();

    final newer = commands.loadNewerSessionHistory('session-1');
    payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': payload['request_id'],
        'has_newer': false,
        'messages': [
          {
            'id': 'tool-result',
            'type': 'tool_result',
            'tool': 'shell_execute',
            'output': 'done',
            'status': 'done',
            'tool_call_id': 'call-page-boundary',
            'model_step_id': 'step-boundary',
            'session_id': 'session-1',
            'created_at': '2026-09-01T00:00:01Z',
          },
        ],
      },
    });
    await newer;

    expect(store.currentMessages, hasLength(1));
    expect(store.currentMessages.single.status, EventStatus.done);
    expect(store.currentMessages.single.toolOutput, 'done');
  });

  test('older no-progress cursor exhausts pagination without a request loop', () async {
    final initial = commands.loadSessionHistory('session-1');
    var payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': payload['request_id'],
        'has_more': true,
        'next_cursor': 'same-cursor',
        'messages': [_historyRow('new', 'new')],
      },
    });
    await initial;
    socket.clearCaptured();

    final older = commands.loadOlderSessionHistory('session-1');
    payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': payload['request_id'],
        'has_more': true,
        'next_cursor': 'same-cursor',
        'messages': const [],
      },
    });
    await older;

    expect(store.historyHasMore, isFalse);
    socket.clearCaptured();
    await commands.loadOlderSessionHistory('session-1');
    expect(socket.capturedCommands, isEmpty);
  });

  test('loadSessionHistory restores in-flight snapshot and preserves newer live chunks', () async {
    final future = commands.loadSessionHistory('session-1');

    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;

    store.apply(
      CanonicalEvent(
        id: 'thinking_run-1',
        kind: EventKind.thinking,
        text: ' world',
        status: EventStatus.running,
        timestamp: DateTime.now(),
        sessionId: 'session-1',
        runId: 'run-1',
      ),
    );

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': payload['request_id'],
        'messages': [],
        'execution_snapshot': {
          'session_id': 'session-1',
          'state': 'running',
          'work_item_id': 'work-1',
          'request_id': 'request-1',
          'revision': 1,
          'updated_at': '2026-07-15T10:30:00Z',
        },
        'in_flight': {
          'type': 'thought_stream',
          'session_id': 'session-1',
          'run_id': 'run-1',
          'content': 'Hello',
          'timestamp': '2026-01-01T00:00:00Z',
        },
      },
    });

    await future;

    expect(store.currentMessages.single.kind, EventKind.thinking);
    expect(store.currentMessages.single.status, EventStatus.running);
    expect(store.currentMessages.single.text, 'Hello world');
    expect(store.isCurrentConversationProcessing, isTrue);
  });

  test('loadSessionHistory preserves a live terminal tool over stale running history', () async {
    final future = commands.loadSessionHistory('session-1');
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;

    store.apply(
      CanonicalEvent(
        id: 'tool_call-1',
        kind: EventKind.toolCall,
        status: EventStatus.done,
        tool: const {
          'name': 'file_read',
          'output': 'fresh completed output',
        },
        timestamp: DateTime.parse('2026-08-14T12:00:01Z'),
        sessionId: 'session-1',
        runId: 'run-1',
        toolCallId: 'call-1',
      ),
    );

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': payload['request_id'],
        'messages': [
          {
            'id': 1,
            'type': 'tool_call',
            'status': 'running',
            'tool_call_id': 'call-1',
            'run_id': 'run-1',
            'session_id': 'session-1',
            'tool': {
              'name': 'file_read',
              'input': {'path': 'README.md'},
            },
            'created_at': '2026-08-14T12:00:00Z',
          },
        ],
      },
    });

    await future;

    expect(store.currentMessages, hasLength(1));
    final tool = store.currentMessages.single;
    expect(tool.status, EventStatus.done);
    expect(tool.toolInput, {'path': 'README.md'});
    expect(tool.toolOutput, 'fresh completed output');
  });

  test('loadSessionHistory keeps live terminal tool output when done history tool_use has no result yet', () async {
    final future = commands.loadSessionHistory('session-1');
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;

    store.apply(
      CanonicalEvent(
        id: 'tool_call-1',
        kind: EventKind.toolCall,
        status: EventStatus.done,
        tool: const {
          'name': 'search_grep',
          'input': {'pattern': 'needle'},
          'output': 'needle.txt:1:match',
          'isError': false,
        },
        timestamp: DateTime.parse('2026-08-14T12:00:01Z'),
        sessionId: 'session-1',
        runId: 'run-1',
        toolCallId: 'call-1',
      ),
    );

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': payload['request_id'],
        'messages': [
          {
            'id': 1,
            'type': 'tool_use',
            'status': 'done',
            'tool_call_id': 'call-1',
            'run_id': 'run-1',
            'session_id': 'session-1',
            'tool': 'search_grep',
            'input': {'pattern': 'needle'},
            'created_at': '2026-08-14T12:00:00Z',
          },
        ],
      },
    });

    await future;

    expect(store.currentMessages, hasLength(1));
    final tool = store.currentMessages.single;
    expect(tool.status, EventStatus.done);
    expect(tool.toolInput, {'pattern': 'needle'});
    expect(tool.toolOutput, 'needle.txt:1:match');
  });

  test(
    'loadSessionHistory keeps a live completion merged into a visible row when done history has no result',
    () async {
      store.activateSession('session-1');
      store.setHistory([
        CanonicalEvent(
          id: 'tool_call-1',
          kind: EventKind.toolCall,
          status: EventStatus.running,
          tool: const {
            'name': 'search_grep',
            'input': {'pattern': 'needle'},
          },
          timestamp: DateTime.parse('2026-08-14T12:00:00Z'),
          sessionId: 'session-1',
          runId: 'run-1',
          toolCallId: 'call-1',
        ),
      ]);

      final future = commands.loadSessionHistory('session-1');
      final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;

      store.apply(
        CanonicalEvent(
          id: 'tool_call-1',
          kind: EventKind.toolCall,
          status: EventStatus.done,
          tool: const {
            'output': 'needle.txt:1:match',
            'isError': false,
          },
          timestamp: DateTime.parse('2026-08-14T12:00:01Z'),
          sessionId: 'session-1',
          runId: 'run-1',
          toolCallId: 'call-1',
        ),
      );

      socket.eventRouter.routeEvent({
        'device_id': 'agent-1',
        'event': 'session_history',
        'payload': {
          'request_id': payload['request_id'],
          'messages': [
            {
              'id': 1,
              'type': 'tool_use',
              'status': 'done',
              'tool_call_id': 'call-1',
              'run_id': 'run-1',
              'session_id': 'session-1',
              'tool': 'search_grep',
              'input': {'pattern': 'needle'},
              'created_at': '2026-08-14T12:00:00Z',
            },
          ],
        },
      });

      await future;

      expect(store.currentMessages, hasLength(1));
      final tool = store.currentMessages.single;
      expect(tool.status, EventStatus.done);
      expect(tool.toolInput, {'pattern': 'needle'});
      expect(tool.toolOutput, 'needle.txt:1:match');
    },
  );

  test('loadSessionHistory hydrates the durable cancelled projection', () async {
    final future = commands.loadSessionHistory('session-1');
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': payload['request_id'],
        'messages': [
          {
            'id': 1,
            'type': 'tool_use',
            'tool': 'shell_execute',
            'input': {'command': 'sleep 30'},
            'tool_call_id': 'call-cancelled',
            'model_step_id': 'step-1',
            'run_id': 'run-1',
            'session_id': 'session-1',
            'created_at': '2026-08-29T00:00:00Z',
          },
          {
            'id': 2,
            'type': 'tool_result',
            'tool': 'shell_execute',
            'output': 'Command cancelled by user.',
            'status': 'cancelled',
            'tool_call_id': 'call-cancelled',
            'model_step_id': 'step-1',
            'run_id': 'run-1',
            'session_id': 'session-1',
            'generation': 6,
            'revision': 60,
            'reason': 'user_stop',
            'started_at': '2026-08-29T00:00:00Z',
            'terminal_at': '2026-08-29T00:00:01Z',
            'cleanup_outcome': 'completed',
            'created_at': '2026-08-29T00:00:01Z',
          },
        ],
      },
    });

    final history = await future;
    final tool = history.single;
    expect(tool.status, EventStatus.cancelled);
    expect(tool.toolInput, {'command': 'sleep 30'});
    expect(tool.toolOutput, 'Command cancelled by user.');
    expect(tool.generation, 6);
    expect(tool.revision, 60);
    expect(tool.metadata, containsPair('reason', 'user_stop'));
    expect(tool.metadata, containsPair('cleanup_outcome', 'completed'));
  });

  test('loadSessionHistory reapplies a newer live terminal revision', () async {
    final future = commands.loadSessionHistory('session-1');
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;

    store.apply(
      CanonicalEvent(
        id: 'tool_call-1',
        kind: EventKind.toolCall,
        status: EventStatus.cancelled,
        tool: const {
          'name': 'shell_execute',
          'output': 'Command cancelled by user.',
        },
        timestamp: DateTime.parse('2026-08-29T00:00:02Z'),
        sessionId: 'session-1',
        runId: 'run-1',
        toolCallId: 'call-1',
        metadata: const {'generation': 3, 'revision': 30},
      ),
    );

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': payload['request_id'],
        'messages': [
          {
            'id': 1,
            'type': 'tool_result',
            'tool': 'shell_execute',
            'output': 'older timeout',
            'status': 'error',
            'tool_call_id': 'call-1',
            'run_id': 'run-1',
            'session_id': 'session-1',
            'generation': 3,
            'revision': 29,
            'created_at': '2026-08-29T00:00:01Z',
          },
        ],
      },
    });

    final history = await future;
    expect(history.single.status, EventStatus.cancelled);
    expect(history.single.toolOutput, 'Command cancelled by user.');
    expect(history.single.revision, 30);
  });

  test('A to B to A reconciles a live user message with durable history identity', () async {
    final sentAt = DateTime.parse('2026-07-12T04:48:20Z');
    store.activateSession('session-1');
    store.setHistory([
      CanonicalEvent(
        id: 'user_request-2',
        kind: EventKind.userMessage,
        text: 'Restart the agent',
        timestamp: sentAt,
        sessionId: 'session-1',
        metadata: const {
          'message_id': 'message-2',
          'request_id': 'request-2',
        },
      ),
    ]);
    store.activateSession('session-2');

    final future = commands.loadSessionHistory('session-1');
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': payload['request_id'],
        'messages': [
          {
            'id': 2,
            'event_id': 'history-event-2',
            'sender': 'user',
            'type': 'user_message',
            'content': 'Restart the agent',
            'message_id': 'message-2',
            'request_id': 'request-2',
            'session_id': 'session-1',
            'created_at': sentAt.toIso8601String(),
          },
        ],
      },
    });

    await future;

    final matching = store.currentMessages.where(
      (event) => event.messageId == 'message-2',
    );
    expect(matching, hasLength(1));
    expect(matching.single.eventId, 'history-event-2');

    store.activateSession('session-2');
    final secondReload = commands.loadSessionHistory('session-1');
    final secondPayload = socket.capturedCommands.last['payload'] as Map<String, dynamic>;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': secondPayload['request_id'],
        'messages': [
          {
            'id': 2,
            'event_id': 'history-event-2',
            'sender': 'user',
            'type': 'user_message',
            'content': 'Restart the agent',
            'message_id': 'message-2',
            'request_id': 'request-2',
            'session_id': 'session-1',
            'created_at': sentAt.toIso8601String(),
          },
        ],
      },
    });
    await secondReload;

    expect(
      store.currentMessages.where((event) => event.messageId == 'message-2'),
      hasLength(1),
    );
  });

  test('stop sends the active session id for the current conversation only', () async {
    await commands.sendMessage('hello', sessionId: 'session-1');
    store.applyExecutionPayload({
      'session_id': 'session-1',
      'state': 'running',
      'work_item_id': 'work-1',
      'request_id': 'request-1',
      'revision': 1,
      'updated_at': '2026-07-15T10:30:00Z',
    });
    await commands.stop(sessionId: 'session-1');

    expect(socket.capturedCommands.last['command'], 'stop');
    expect((socket.capturedCommands.last['payload'] as Map<String, dynamic>)['session_id'], 'session-1');
    expect(store.isCurrentConversationProcessing, isTrue);
  });

  test('stop and recovery ack keep user ownership token separate from request identity', () async {
    store.applyExecutionPayload({
      'session_id': 'session-1',
      'state': 'running',
      'work_item_id': 'work-1',
      'request_id': 'request-1',
      'revision': 1,
      'updated_at': '2026-07-15T10:30:00Z',
    });
    await commands.stop(
      sessionId: 'session-1',
      requestId: 'stop-1',
      recoveryOwnerToken: 'owner-secret-1',
    );
    await commands.acknowledgeStopRecovery(
      sessionId: 'session-1',
      stopRequestId: 'stop-1',
      recoveryOwnerToken: 'owner-secret-1',
    );

    expect((socket.capturedCommands.first['payload'] as Map)['request_id'], 'stop-1');
    expect(
      (socket.capturedCommands.first['payload'] as Map)['recovery_owner_token'],
      'owner-secret-1',
    );
    final ack = socket.capturedCommands.last;
    expect(ack['command'], 'session.stop_recovery_ack');
    expect(ack['payload'], {
      'session_id': 'session-1',
      'stop_request_id': 'stop-1',
      'recovery_owner_token': 'owner-secret-1',
    });
  });

  test('recovery ack returns false without sending while disconnected', () async {
    socket.setConnected(false);

    final acknowledged = await commands.acknowledgeStopRecovery(
      sessionId: 'session-1',
      stopRequestId: 'stop-disconnected',
      recoveryOwnerToken: 'owner-disconnected',
    );

    expect(acknowledged, isFalse);
    expect(socket.capturedCommands, isEmpty);
  });

  test('daemon restart recovery ack sends claimant_id without a user owner token', () async {
    await commands.acknowledgeStopRecovery(
      sessionId: 'session-1',
      stopRequestId: 'restart-stop-1',
      claimantId: 'claim-1',
    );

    final ack = socket.capturedCommands.single;
    expect(ack['command'], 'session.stop_recovery_ack');
    expect(ack['payload'], {
      'session_id': 'session-1',
      'stop_request_id': 'restart-stop-1',
      'claimant_id': 'claim-1',
    });
  });

  test('stop remains available during runtime waiting even when processing is already false', () async {
    store.activateSession('session-1');
    store.setRuntimeNotice(
      const RuntimeNotice(
        sessionId: 'session-1',
        requestId: 'req-wait',
        status: 'waiting',
        reason: 'provider_rate_limit',
        title: 'Rate limit reached',
        actions: ['stop'],
      ),
    );

    await commands.stop(sessionId: 'session-1');

    expect(socket.capturedCommands.last['command'], 'stop');
    expect((socket.capturedCommands.last['payload'] as Map<String, dynamic>)['session_id'], 'session-1');
    expect(store.currentRuntimeNotice?.status, 'waiting');
  });

  test('claimStopRecovery sends the stable stop id and returns the claim owner id', () async {
    final claimId = await commands.claimStopRecovery(
      sessionId: 'session-1',
      stopRequestId: 'restart-stop-1',
      commandRequestId: 'claim-owner-1',
    );

    expect(claimId, 'claim-owner-1');
    final command = socket.capturedCommands.single;
    expect(command['command'], 'session.stop_recovery_claim');
    expect(command['payload'], {
      'session_id': 'session-1',
      'stop_request_id': 'restart-stop-1',
      'command_request_id': claimId,
    });
  });

  test('retryRuntimeNotice sends provider_instance_id and model_id when present', () async {
    await commands.retryRuntimeNotice(
      sessionId: 'session-1',
      requestId: 'req-1',
      providerInstanceId: 'provider-2',
      modelId: 'glm-5.2',
    );

    final envelope = socket.capturedCommands.single;
    expect(envelope['device_id'], 'agent-1');
    expect(envelope['command'], 'session.runtime_retry');
    expect(envelope['payload'], {
      'session_id': 'session-1',
      'request_id': 'req-1',
      'provider_instance_id': 'provider-2',
      'model_id': 'glm-5.2',
    });
  });

  test('continueWithProvider sends provider_instance_id and model_id atomically', () async {
    await commands.continueWithProvider(
      sessionId: 'session-1',
      providerInstanceId: 'provider-2',
      requestId: 'req-2',
      modelId: 'glm-5.2',
    );

    final envelope = socket.capturedCommands.single;
    expect(envelope['device_id'], 'agent-1');
    expect(envelope['command'], 'session.runtime_continue_with_provider');
    expect(envelope['payload'], {
      'session_id': 'session-1',
      'provider_instance_id': 'provider-2',
      'request_id': 'req-2',
      'model_id': 'glm-5.2',
    });
  });

  test('loadSessionHistory restores a pending permission request', () async {
    final future = commands.loadSessionHistory('session-1');

    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': payload['request_id'],
        'messages': const [],
        'pending_permission_request': {
          'request_id': 'permission-1',
          'session_id': 'session-1',
          'tool_name': 'shell_execute',
          'permission_class': 'shell_execution',
          'scope': 'workspace',
          'workspace_id': 'workspace-1',
          'workspace_name': 'desktop-agent',
          'workspace_path': '/repo',
          'tool_input': {'command': 'echo hello'},
          'tool': {'name': 'shell_execute'},
        },
      },
    });

    await future;

    expect(store.currentPendingSuspendedRequest, isNotNull);
    expect(store.currentPendingSuspendedRequest?.requestId, 'permission-1');
  });

  test('loadSessionHistory reconciles stale pending ids while keeping in-flight live requests', () async {
    store.activateSession('session-1');
    store.setPendingSuspendedRequest(
      DeviceSuspendedRequest.fromJson({
        'request_id': 'req-stale',
        'session_id': 'session-1',
        'tool_name': 'read_file',
      }),
    );

    final future = commands.loadSessionHistory('session-1');
    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;

    // A brand-new live request arrives while get_session_history is in flight.
    store.setPendingSuspendedRequest(
      DeviceSuspendedRequest.fromJson({
        'request_id': 'req-live-inflight',
        'session_id': 'session-1',
        'tool_name': 'shell_execute',
      }),
    );

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': payload['request_id'],
        'messages': const [],
        'pending_permission_request_ids': ['req-still-open'],
        'pending_permission_request': {
          'request_id': 'req-still-open',
          'session_id': 'session-1',
          'tool_name': 'read_file',
        },
      },
    });

    await future;

    expect(
      store.attentionStateFor('session-1').pendingSuspendedRequests.map((r) => r.requestId).toSet(),
      {'req-still-open', 'req-live-inflight'},
    );
  });

  group('loadSessionHistory pending request race reconciliation across all suspended request kinds', () {
    final requestKinds = <({String label, Map<String, dynamic> Function(String requestId) build})>[
      (
        label: 'permission',
        build: (id) => {
          'request_id': id,
          'session_id': 'session-1',
          'tool_name': 'read_file',
          'permission_class': 'filesystem_read',
        },
      ),
      (
        label: 'clarification',
        build: (id) => {
          'request_id': id,
          'session_id': 'session-1',
          'tool_name': 'system_ask_user',
          'question': 'Continue?',
        },
      ),
      (
        label: 'secret',
        build: (id) => {
          'request_id': id,
          'session_id': 'session-1',
          'tool_name': 'system_request_secret',
          'fields': [
            {'name': 'API_KEY', 'label': 'API Key'},
          ],
        },
      ),
      (
        label: 'elicitation',
        build: (id) => {
          'request_id': id,
          'session_id': 'session-1',
          'tool_name': 'mcp_elicitation',
          'permission_class': 'mcp_elicitation',
          'elicitation': {'server_name': 'srv', 'message': 'Proceed?', 'fields': const []},
        },
      ),
    ];

    for (final kind in requestKinds) {
      test('${kind.label}: older history reply does not revive request after live clear', () async {
        store.activateSession('session-1');
        final requestId = 'req-${kind.label}-clear';
        store.setPendingSuspendedRequest(DeviceSuspendedRequest.fromJson(kind.build(requestId)));

        final historyFuture = commands.loadSessionHistory('session-1');
        final requestPayload = socket.capturedCommands.last['payload'] as Map<String, dynamic>;

        // Live targeted resolution clears the card while history is in flight.
        store.clearPendingSuspendedRequestForSession('session-1', requestId: requestId);
        expect(store.attentionStateFor('session-1').pendingSuspendedRequests, isEmpty);

        // Older snapshot carrying both complete list and singleton arrives after the clear.
        socket.eventRouter.routeEvent({
          'device_id': 'agent-1',
          'event': 'session_history',
          'payload': {
            'request_id': requestPayload['request_id'],
            'messages': const [],
            'pending_permission_request_ids': [requestId],
            'pending_permission_request': kind.build(requestId),
          },
        });
        await historyFuture;

        expect(store.attentionStateFor('session-1').pendingSuspendedRequests, isEmpty);
      });

      test('${kind.label}: older history reply does not revive request after live terminal clear', () async {
        store.activateSession('session-1');
        final requestId = 'req-${kind.label}-terminal';
        store.setPendingSuspendedRequest(DeviceSuspendedRequest.fromJson(kind.build(requestId)));

        final historyFuture = commands.loadSessionHistory('session-1');
        final requestPayload = socket.capturedCommands.last['payload'] as Map<String, dynamic>;

        // Terminal clear (stopped/final_answer/error) wipes the session while history is in flight.
        store.clearPendingSuspendedRequestForSession('session-1');

        socket.eventRouter.routeEvent({
          'device_id': 'agent-1',
          'event': 'session_history',
          'payload': {
            'request_id': requestPayload['request_id'],
            'messages': const [],
            'pending_permission_request': kind.build(requestId),
          },
        });
        await historyFuture;

        expect(store.attentionStateFor('session-1').pendingSuspendedRequests, isEmpty);
      });

      test('${kind.label}: older history reply does not evict live arrival', () async {
        store.activateSession('session-1');
        final requestId = 'req-${kind.label}-arrive';

        final historyFuture = commands.loadSessionHistory('session-1');
        final requestPayload = socket.capturedCommands.last['payload'] as Map<String, dynamic>;

        // Live request arrives while history is in flight.
        store.setPendingSuspendedRequest(DeviceSuspendedRequest.fromJson(kind.build(requestId)));

        socket.eventRouter.routeEvent({
          'device_id': 'agent-1',
          'event': 'session_history',
          'payload': {
            'request_id': requestPayload['request_id'],
            'messages': const [],
            'pending_permission_request_ids': const [],
            'pending_permission_request': null,
          },
        });
        await historyFuture;

        expect(
          store.attentionStateFor('session-1').pendingSuspendedRequests.map((r) => r.requestId).toList(),
          [requestId],
        );
      });

      test('${kind.label}: live clear then live re-arrival keeps new live request', () async {
        store.activateSession('session-1');
        final requestId = 'req-${kind.label}-reopen';
        store.setPendingSuspendedRequest(DeviceSuspendedRequest.fromJson(kind.build(requestId)));

        final historyFuture = commands.loadSessionHistory('session-1');
        final requestPayload = socket.capturedCommands.last['payload'] as Map<String, dynamic>;

        store.clearPendingSuspendedRequestForSession('session-1');
        store.setPendingSuspendedRequest(
          DeviceSuspendedRequest.fromJson({
            ...kind.build(requestId),
            'created_at': '2026-12-23T05:00:00Z',
          }),
        );

        socket.eventRouter.routeEvent({
          'device_id': 'agent-1',
          'event': 'session_history',
          'payload': {
            'request_id': requestPayload['request_id'],
            'messages': const [],
            'pending_permission_request': kind.build(requestId),
          },
        });
        await historyFuture;

        final pending = store.attentionStateFor('session-1').pendingSuspendedRequests;
        expect(pending.map((r) => r.requestId).toList(), [requestId]);
        expect(pending.single.createdAt?.toUtc().toIso8601String(), '2026-12-23T05:00:00.000Z');
      });
    }

    test('getSessions reply older than live clear does not revive request', () async {
      store.activateSession('session-1');
      store.setPendingSuspendedRequest(
        DeviceSuspendedRequest.fromJson({
          'request_id': 'req-session-list',
          'session_id': 'session-1',
          'tool_name': 'read_file',
        }),
      );

      final sessionsFuture = commands.getSessions();
      final requestPayload = socket.capturedCommands.last['payload'] as Map<String, dynamic>;

      store.clearPendingSuspendedRequestForSession('session-1', requestId: 'req-session-list');

      socket.eventRouter.routeEvent({
        'device_id': 'agent-1',
        'event': 'sessions_list',
        'request_id': requestPayload['request_id'],
        'payload': {
          'request_id': requestPayload['request_id'],
          'sessions': [
            {
              'id': 'session-1',
              'device_id': 'agent-1',
              'title': 'Open',
              'pending_permission_request': {
                'request_id': 'req-session-list',
                'session_id': 'session-1',
                'tool_name': 'read_file',
              },
            },
          ],
        },
      });
      await sessionsFuture;

      expect(store.attentionStateFor('session-1').pendingSuspendedRequests, isEmpty);
    });
  });

  test('loadSessionHistory restores runtime_notice and queued_messages from the daemon snapshot', () async {
    final future = commands.loadSessionHistory('session-1');

    final payload = socket.capturedCommands.single['payload'] as Map<String, dynamic>;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': payload['request_id'],
        'messages': const [],
        'queued_messages': [
          {
            'type': 'user_message',
            'content': 'Queued after wait',
            'session_id': 'session-1',
            'metadata': {
              'queued': true,
              'request_id': 'req-queued',
            },
            'timestamp': '2026-01-01T00:00:00Z',
          },
        ],
        'runtime_notice': {
          'session_id': 'session-1',
          'request_id': 'req-wait',
          'status': 'waiting',
          'reason': 'provider_rate_limit',
          'title': 'NVIDIA NIM rate limit reached',
          'retry_after_ms': 24000,
          'actions': ['stop', 'continue_with_provider'],
        },
      },
    });

    await future;

    expect(store.currentRuntimeNotice?.title, 'NVIDIA NIM rate limit reached');
    expect(store.currentRuntimeNotice?.status, 'waiting');
    expect(store.currentQueuedMessages, hasLength(1));
    expect(store.currentQueuedMessages.single.metadata?['request_id'], 'req-queued');
  });

  test('loadSessionHistory ignores a stale response after the user switches to another session', () async {
    final futureA = commands.loadSessionHistory('session-a');
    final requestA = socket.capturedCommands.last['payload'] as Map<String, dynamic>;

    final futureB = commands.loadSessionHistory('session-b');
    final requestB = socket.capturedCommands.last['payload'] as Map<String, dynamic>;

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': requestB['request_id'],
        'messages': [
          {
            'id': 1,
            'sender': 'ai',
            'type': 'final_answer',
            'content': 'session B',
            'created_at': '2026-01-01T00:00:00Z',
            'session_id': 'session-b',
          },
        ],
        'queued_messages': [
          {
            'type': 'user_message',
            'content': 'queued B',
            'session_id': 'session-b',
            'metadata': {'queued': true, 'request_id': 'req-b'},
          },
        ],
        'runtime_notice': {
          'session_id': 'session-b',
          'request_id': 'notice-b',
          'status': 'waiting',
          'reason': 'provider_rate_limit',
          'title': 'Waiting B',
          'actions': ['stop'],
        },
      },
    });
    await futureB;

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': requestA['request_id'],
        'messages': [
          {
            'id': 1,
            'sender': 'ai',
            'type': 'final_answer',
            'content': 'stale A',
            'created_at': '2026-01-01T00:00:00Z',
            'session_id': 'session-a',
          },
        ],
        'queued_messages': const [],
      },
    });
    await futureA;

    expect(store.currentSessionId, 'session-b');
    expect(store.currentMessages.single.text, 'session B');
    expect(store.currentQueuedMessages.single.text, 'queued B');
    expect(store.currentRuntimeNotice?.title, 'Waiting B');
  });

  test('loadSessionHistory rejects an older generation for the same session', () async {
    final olderFuture = commands.loadSessionHistory('session-1');
    final olderRequest = socket.capturedCommands.last['payload'] as Map<String, dynamic>;
    final newerFuture = commands.loadSessionHistory('session-1');
    final newerRequest = socket.capturedCommands.last['payload'] as Map<String, dynamic>;

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': newerRequest['request_id'],
        'messages': [
          {
            'id': 2,
            'sender': 'ai',
            'type': 'final_answer',
            'content': 'new snapshot',
            'created_at': '2026-01-01T00:00:02Z',
            'session_id': 'session-1',
          },
        ],
      },
    });
    await newerFuture;

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': olderRequest['request_id'],
        'messages': [
          {
            'id': 1,
            'sender': 'ai',
            'type': 'final_answer',
            'content': 'old snapshot',
            'created_at': '2026-01-01T00:00:01Z',
            'session_id': 'session-1',
          },
        ],
      },
    });
    await olderFuture;

    expect(store.currentMessages.single.text, 'new snapshot');
  });

  test('ConversationHistoryCommands rejects a stale generation for the same session', () async {
    final history = ConversationHistoryCommands(
      gateway: gateway,
      conversationStore: store,
      mapper: UnifiedDeviceMapper(),
    );
    final olderFuture = history.loadSessionHistory('session-1');
    final olderRequest = socket.capturedCommands.last['payload'] as Map<String, dynamic>;
    final newerFuture = history.loadSessionHistory('session-1');
    final newerRequest = socket.capturedCommands.last['payload'] as Map<String, dynamic>;

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': newerRequest['request_id'],
        'messages': [
          {
            'id': 2,
            'sender': 'ai',
            'type': 'final_answer',
            'content': 'new snapshot',
            'created_at': '2026-01-01T00:00:02Z',
            'session_id': 'session-1',
          },
        ],
      },
    });
    await newerFuture;

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': olderRequest['request_id'],
        'messages': [
          {
            'id': 1,
            'sender': 'ai',
            'type': 'final_answer',
            'content': 'old snapshot',
            'created_at': '2026-01-01T00:00:01Z',
            'session_id': 'session-1',
          },
        ],
      },
    });
    await olderFuture;

    expect(store.currentMessages.single.text, 'new snapshot');
  });

  test('loadSessionHistory keeps the newest active session when responses arrive out of order', () async {
    final futureA = commands.loadSessionHistory('session-a');
    final requestA = socket.capturedCommands[socket.capturedCommands.length - 1]['payload'] as Map<String, dynamic>;
    final futureB = commands.loadSessionHistory('session-b');
    final requestB = socket.capturedCommands[socket.capturedCommands.length - 1]['payload'] as Map<String, dynamic>;

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': requestA['request_id'],
        'messages': [
          {
            'id': 1,
            'sender': 'ai',
            'type': 'final_answer',
            'content': 'old A',
            'created_at': '2026-01-01T00:00:00Z',
            'session_id': 'session-a',
          },
        ],
      },
    });
    await futureA;

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'payload': {
        'request_id': requestB['request_id'],
        'messages': [
          {
            'id': 1,
            'sender': 'ai',
            'type': 'final_answer',
            'content': 'new B',
            'created_at': '2026-01-01T00:00:00Z',
            'session_id': 'session-b',
          },
        ],
      },
    });
    await futureB;

    expect(store.currentSessionId, 'session-b');
    expect(store.currentMessages.single.text, 'new B');
  });

  test('respondToSuspendedRequest uses device_command and waits for authoritative clear', () async {
    store.activateSession('session-1');
    store.setPendingSuspendedRequest(
      const DeviceSuspendedRequest(
        requestId: 'permission-1',
        sessionId: 'session-1',
        toolName: 'shell_execute',
        permissionClass: 'shell_execution',
        scope: 'workspace',
        workspaceId: 'workspace-1',
        workspaceName: 'desktop-agent',
        workspacePath: '/repo',
        toolInput: {'command': 'echo hello'},
        tool: {'name': 'shell_execute'},
      ),
    );

    await _answerAndConfirm(
      socket,
      () => commands.respondToSuspendedRequest(
        store.currentPendingSuspendedRequest!,
        const SuspendedRequestResponse(
          allow: false,
          scope: 'workspace',
          comment: 'Use ls instead',
        ),
      ),
    );

    final emitted = socket.capturedCommands.last;
    expect(emitted['device_id'], 'agent-1');
    expect(emitted['request_id'], isNotEmpty);
    expect(emitted['command'], 'tool_permission_response');
    expect(emitted['payload'], {
      'session_id': 'session-1',
      'request_id': 'permission-1',
      'allowed': false,
      'scope': 'workspace',
      'comment': 'Use ls instead',
    });
    expect(store.currentPendingSuspendedRequest, isNotNull);
  });

  test('a skipped request sends allowed false with decision skip', () async {
    store.activateSession('session-1');
    const request = DeviceSuspendedRequest(
      requestId: 'permission-2',
      sessionId: 'session-1',
      toolName: 'shell_execute',
      permissionClass: 'shell_execution',
      scope: 'once',
      workspaceId: 'workspace-1',
      workspaceName: 'desktop-agent',
      workspacePath: '/repo',
      toolInput: {'command': 'rm -rf build'},
      tool: {'name': 'shell_execute'},
    );

    await _answerAndConfirm(
      socket,
      () => commands.respondToSuspendedRequest(
        request,
        SuspendedRequestResponse.skip(request),
      ),
    );

    final emitted = socket.capturedCommands.last;
    expect(emitted['command'], 'tool_permission_response');
    expect(emitted['payload'], {
      'session_id': 'session-1',
      'request_id': 'permission-2',
      'allowed': false,
      'scope': 'once',
      'decision': 'skip',
    });
  });

  test('a skipped waiting request names the action each kind needs', () async {
    store.activateSession('session-1');
    const requests = <String, DeviceSuspendedRequest>{
      'question': DeviceSuspendedRequest(
        requestId: 'question-1',
        sessionId: 'session-1',
        toolName: 'system_ask_user',
        permissionClass: '',
        scope: 'once',
        workspaceId: null,
        workspaceName: null,
        workspacePath: null,
        toolInput: {},
        tool: {},
      ),
      'permission': DeviceSuspendedRequest(
        requestId: 'permission-3',
        sessionId: 'session-1',
        toolName: 'shell_execute',
        permissionClass: 'shell_execution',
        scope: 'once',
        workspaceId: null,
        workspaceName: null,
        workspacePath: null,
        toolInput: {},
        tool: {},
      ),
      'secret': DeviceSuspendedRequest(
        requestId: 'secret-2',
        sessionId: 'session-1',
        toolName: 'system_request_secret',
        permissionClass: '',
        scope: 'once',
        workspaceId: null,
        workspaceName: null,
        workspacePath: null,
        toolInput: {},
        tool: {},
      ),
      'elicitation': DeviceSuspendedRequest(
        requestId: 'elicit-3',
        sessionId: 'session-1',
        toolName: 'mcp_elicitation',
        permissionClass: 'mcp_elicitation',
        scope: 'once',
        workspaceId: null,
        workspaceName: null,
        workspacePath: null,
        toolInput: {},
        tool: {},
      ),
    };

    for (final entry in requests.entries) {
      await _answerAndConfirm(
        socket,
        () => commands.respondToSuspendedRequest(
          entry.value,
          SuspendedRequestResponse.skip(entry.value),
        ),
      );
      final payload = socket.capturedCommands.last['payload'] as Map<String, dynamic>;
      expect(payload['allowed'], isFalse, reason: entry.key);
      expect(payload['decision'], 'skip', reason: entry.key);
      // The Agent rejects an elicitation without one of its own actions, so a
      // skipped connector question declines instead of sending none.
      expect(
        payload['elicitation_action'],
        entry.key == 'elicitation' ? 'decline' : isNull,
        reason: entry.key,
      );
    }
  });

  test('an unreachable Agent leaves a suspended response unsent', () async {
    socket.setConnected(false);
    const request = DeviceSuspendedRequest(
      requestId: 'permission-4',
      sessionId: 'session-1',
      toolName: 'shell_execute',
      permissionClass: 'shell_execution',
      scope: 'once',
      workspaceId: null,
      workspaceName: null,
      workspacePath: null,
      toolInput: {},
      tool: {},
    );

    await expectLater(
      commands.respondToSuspendedRequest(
        request,
        SuspendedRequestResponse.skip(request),
      ),
      throwsStateError,
    );

    expect(socket.capturedCommands, isEmpty, reason: 'nothing was sent, so nothing may be claimed');
  });

  test('a secret response carries secret_values untrimmed and never an answer', () async {
    store.activateSession('session-1');
    const request = DeviceSuspendedRequest(
      requestId: 'secret-1',
      sessionId: 'session-1',
      toolName: 'system_request_secret',
      permissionClass: '',
      scope: 'once',
      workspaceId: null,
      workspaceName: null,
      workspacePath: null,
      toolInput: {},
      tool: {},
    );

    await _answerAndConfirm(
      socket,
      () => commands.respondToSuspendedRequest(
        request,
        const SuspendedRequestResponse(
          allow: true,
          secretValues: {'DEMO_TOKEN': ' dummy value '},
        ),
      ),
    );

    final emitted = socket.capturedCommands.last;
    expect(emitted['command'], 'tool_permission_response');
    expect(emitted['payload'], {
      'session_id': 'session-1',
      'request_id': 'secret-1',
      'allowed': true,
      'scope': 'once',
      'secret_values': {'DEMO_TOKEN': ' dummy value '},
    });
  });

  test('compactSession dispatches once, stays silent on timeout and rejects a busy reply', () {
    fakeAsync((async) {
      var timedOut = false;
      unawaited(commands.compactSession(sessionId: 'session-1').then((_) => timedOut = true));
      async.flushMicrotasks();
      expect(socket.capturedCommands, hasLength(1));
      expect(socket.capturedCommands.single['command'], 'session.compact');
      final firstRequestId = (socket.capturedCommands.single['payload'] as Map<String, dynamic>)['request_id'];

      async.elapse(const Duration(seconds: 10));
      expect(timedOut, isTrue, reason: 'an unacknowledged dispatch is never a failure');
      expect(socket.capturedCommands, hasLength(1), reason: 'a timeout never resends');

      Object? rejection;
      unawaited(
        commands.compactSession(sessionId: 'session-1').catchError((Object error) {
          rejection = error;
        }),
      );
      async.flushMicrotasks();
      expect(socket.capturedCommands, hasLength(2));
      final retryRequestId = (socket.capturedCommands.last['payload'] as Map<String, dynamic>)['request_id'];
      expect(retryRequestId, isNot(firstRequestId));
      socket.eventRouter.routeEvent({
        'device_id': 'agent-1',
        'event': 'session.compact_result',
        'payload': {
          'session_id': 'session-1',
          'request_id': retryRequestId,
          'outcome': 'session_busy',
          'failure_reason': 'session_busy',
        },
      });
      async.flushMicrotasks();
      expect(rejection, isA<CompactionCommandRejection>());
      expect(socket.capturedCommands, hasLength(2), reason: 'a rejection never resends');

      Object? tileRejection;
      var tileCompleted = false;
      unawaited(
        commands
            .compactSession(sessionId: 'session-1')
            .then(
              (_) => tileCompleted = true,
              onError: (Object error) {
                tileRejection = error;
              },
            ),
      );
      async.flushMicrotasks();
      final failedRequestId = (socket.capturedCommands.last['payload'] as Map<String, dynamic>)['request_id'];
      socket.eventRouter.routeEvent({
        'device_id': 'agent-1',
        'event': 'session.compact_result',
        'payload': {
          'session_id': 'session-1',
          'request_id': failedRequestId,
          'outcome': 'failed',
          'failure_reason': 'overflow',
          'compaction_id': 'cmp-1',
        },
      });
      async.flushMicrotasks();
      expect(tileCompleted, isTrue);
      expect(
        tileRejection,
        isNull,
        reason: 'a failed outcome with a compaction id already has its tile',
      );

      var noOpCompleted = false;
      unawaited(commands.compactSession(sessionId: 'session-1').then((_) => noOpCompleted = true));
      async.flushMicrotasks();
      final noOpRequestId = (socket.capturedCommands.last['payload'] as Map<String, dynamic>)['request_id'];
      socket.eventRouter.routeEvent({
        'device_id': 'agent-1',
        'event': 'session.compact_result',
        'payload': {
          'session_id': 'session-1',
          'request_id': noOpRequestId,
          'outcome': 'no_op',
        },
      });
      async.flushMicrotasks();
      expect(noOpCompleted, isTrue, reason: 'nothing to compact stays silent');
    });
  });

  test('an elicitation accept carries its action and values only in the response command', () async {
    store.activateSession('session-1');
    const request = DeviceSuspendedRequest(
      requestId: 'elicit-1',
      sessionId: 'session-1',
      toolName: 'mcp_elicitation',
      permissionClass: 'mcp_elicitation',
      scope: 'once',
      workspaceId: 'workspace-1',
      workspaceName: 'desktop-agent',
      workspacePath: '/repo',
      toolInput: {},
      tool: {},
    );

    await _answerAndConfirm(
      socket,
      () => commands.respondToSuspendedRequest(
        request,
        const SuspendedRequestResponse(
          allow: true,
          scope: 'once',
          elicitationAction: 'accept',
          elicitationContent: {
            'recipient': 'person@example.com',
            'access_token': 'dummy-secret-546',
          },
        ),
      ),
    );

    final emitted = socket.capturedCommands.last;
    expect(emitted['device_id'], 'agent-1');
    expect(emitted['command'], 'tool_permission_response');
    expect(emitted['payload'], {
      'session_id': 'session-1',
      'request_id': 'elicit-1',
      'allowed': true,
      'scope': 'once',
      'elicitation_action': 'accept',
      'elicitation_content': {
        'recipient': 'person@example.com',
        'access_token': 'dummy-secret-546',
      },
    });
  });

  test('elicitation decline and cancel never include submitted values', () async {
    store.activateSession('session-1');
    const request = DeviceSuspendedRequest(
      requestId: 'elicit-2',
      sessionId: 'session-1',
      toolName: 'mcp_elicitation',
      permissionClass: 'mcp_elicitation',
      scope: 'once',
      workspaceId: null,
      workspaceName: null,
      workspacePath: null,
      toolInput: {},
      tool: {},
    );

    for (final action in ['decline', 'cancel']) {
      await _answerAndConfirm(
        socket,
        () => commands.respondToSuspendedRequest(
          request,
          SuspendedRequestResponse(
            allow: false,
            scope: 'once',
            elicitationAction: action,
            elicitationContent: const {'access_token': 'dummy-secret-546'},
          ),
        ),
      );
      final payload = socket.capturedCommands.last['payload'] as Map<String, dynamic>;
      expect(payload, {
        'session_id': 'session-1',
        'request_id': 'elicit-2',
        'allowed': false,
        'scope': 'once',
        'elicitation_action': action,
      });
      expect(payload.containsKey('elicitation_content'), isFalse);
      expect(payload.toString(), isNot(contains('dummy-secret-546')));
    }
  });

  test('a folder refusal raises a coded failure and keeps the pending request', () async {
    store.activateSession('session-1');
    const request = DeviceSuspendedRequest(
      requestId: 'permission-missing',
      sessionId: 'session-1',
      toolName: 'shell_execute',
      permissionClass: 'shell_execution',
      scope: 'workspace',
      workspaceId: 'workspace-1',
      workspaceName: 'desktop-agent',
      workspacePath: '/missing',
      toolInput: {'command': 'echo hello'},
      tool: {'name': 'shell_execute'},
    );
    store.setPendingSuspendedRequest(request);

    final answer = commands.respondToSuspendedRequest(
      request,
      const SuspendedRequestResponse(allow: true),
    );
    await Future<void>.delayed(Duration.zero);
    final rpcId = socket.capturedCommands.last['request_id'];
    expect(rpcId, isA<String>());
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'message_type': 'error',
      'type': 'device_event',
      'request_id': rpcId,
      'payload': {
        'request_id': rpcId,
        'code': SuspendedAnswerFailure.workspaceUnavailable,
        'message': 'Execution root directory does not exist.',
      },
    });

    await expectLater(
      answer,
      throwsA(
        isA<SuspendedAnswerFailure>()
            .having((error) => error.code, 'code', SuspendedAnswerFailure.workspaceUnavailable)
            .having((error) => error.isWorkspaceUnavailable, 'workspace', isTrue),
      ),
    );
    expect(store.currentPendingSuspendedRequest, isNotNull);
  });
}

/// Answers the correlated permission request after the dispatch is observed.
Future<void> _answerAndConfirm(
  FakeSanadSocketService socket,
  Future<void> Function() answer,
) async {
  final future = answer();
  await Future<void>.delayed(Duration.zero);
  final rpcId = socket.capturedCommands.last['request_id'];
  socket.eventRouter.routeEvent({
    'device_id': 'agent-1',
    'event': 'tool_permission_resolved',
    'request_id': rpcId,
    'payload': {'request_id': rpcId, 'success': true},
  });
  await future;
}

Map<String, dynamic> _historyRow(String id, String content) => {
  'id': id,
  'event_id': id,
  'sender': 'user',
  'type': 'user_message',
  'content': content,
  'created_at': '2026-01-01T00:00:00Z',
  'session_id': 'session-1',
};
