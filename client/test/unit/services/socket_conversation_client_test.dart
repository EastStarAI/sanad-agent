import 'dart:async';
import 'package:fake_async/fake_async.dart';
import 'package:logging/logging.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/conversations/data/clients/session_pulse_reconciler.dart';
import 'package:sanad_client/features/conversations/data/clients/socket_conversation_client.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/session_query.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_file_content.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/fake_socket.dart';

void main() {
  late FakeSanadSocketService socket;
  late SocketConversationClient client;

  setUp(() {
    socket = FakeSanadSocketService()..setConnected(true);
    final resolver = createTestResolver(cloudSocket: socket, localSocket: socket);
    client = SocketConversationClient(
      config: DeviceConfig(id: 'agent-1', name: 'SanadAgent', isOnline: true),
      socketService: socket,
      capabilitiesStore: DeviceCapabilitiesStore(resolver),
    );
    client.activateSession('session-1');
  });

  tearDown(() {
    client.dispose();
    socket.dispose();
  });

  String requestIdOf(Map<String, dynamic> command) =>
      (command['payload'] as Map<String, dynamic>)['request_id'] as String;

  List<Map<String, dynamic>> commandsNamed(String name) =>
      socket.capturedCommands.where((entry) => entry['command'] == name).toList();

  void replySessions(String requestId, List<Map<String, dynamic>> sessions) {
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'sessions_list',
      'request_id': requestId,
      'payload': {'request_id': requestId, 'sessions': sessions},
    });
  }

  void replyHistory(String requestId, List<Map<String, dynamic>> messages) {
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'request_id': requestId,
      'payload': {
        'request_id': requestId,
        'messages': messages,
        'has_more': false,
        'has_newer': false,
        'displayed_history_generation': 0,
      },
    });
  }

  void replyError(String requestId) {
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'error',
      'request_id': requestId,
      'payload': {'request_id': requestId, 'code': 'internal', 'message': 'failed'},
    });
  }

  Map<String, dynamic> finalAnswerRow(String content, {int id = 1}) => {
    'id': id,
    'sender': 'ai',
    'type': 'final_answer',
    'content': content,
    'created_at': '2026-07-12T04:48:25Z',
  };

  Map<String, dynamic> sessionRow(String id, String title) => {
    'id': id,
    'device_id': 'agent-1',
    'title': title,
  };

  Future<void> seedUnresolvedActiveSession(String sessionId) async {
    // A route-restored placeholder activates the session but its initial
    // hydration never succeeds, so the resync must stay list-first.
    final load = client.loadSessionHistory(sessionId);
    await Future<void>.delayed(Duration.zero);
    replyError(requestIdOf(commandsNamed('get_session_history').last));
    await expectLater(load, throwsStateError);
    socket.clearCaptured();
  }

  /// Hydrates the default snapshot the way a cold start does, then clears the
  /// captured log so a test observes only the requests its own action issues.
  Future<void> hydrateDefaultSnapshot() async {
    final fetch = client.getSessions();
    await Future<void>.delayed(Duration.zero);
    final request = socket.capturedCommands.where((entry) => entry['command'] == 'get_sessions').single;
    final requestId = (request['payload'] as Map)['request_id'] as String;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'sessions_list',
      'request_id': requestId,
      'payload': {
        'request_id': requestId,
        'sessions': [
          {'id': 'session-1', 'device_id': 'agent-1', 'title': 'Open conversation'},
        ],
      },
    });
    await fetch;
    socket.clearCaptured();
  }

  ({FakeSanadSocketService socket, SocketConversationClient client, DeviceCapabilitiesStore capabilities})
  createReconciledClient({bool localTransport = false}) {
    final reconciledSocket = FakeSanadSocketService(hardwareId: 'agent-1', isLocalTransport: localTransport)
      ..setConnected(true)
      ..autoCapabilitiesPayload = const {
        'background_tools_v1': {'version': 1, 'tools': ['shell_execute'], 'task_source': 1},
      };
    final resolver = createTestResolver(cloudSocket: reconciledSocket, localSocket: reconciledSocket);
    final capabilities = DeviceCapabilitiesStore(resolver);
    final reconciledClient = SocketConversationClient(
      config: DeviceConfig(id: 'agent-1', name: 'SanadAgent', isOnline: true),
      socketService: reconciledSocket,
      capabilitiesStore: capabilities,
    );
    return (socket: reconciledSocket, client: reconciledClient, capabilities: capabilities);
  }

  void routeBackgroundCounts(FakeSanadSocketService target, String sessionId, int running) {
    target.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session.background_tasks_changed',
      'payload': {
        'session_id': sessionId,
        'background_tasks': {'running': running, 'awaiting': 0},
      },
    });
  }

  void replyBackgroundList(
    FakeSanadSocketService target,
    Map<String, dynamic> command,
    List<Map<String, dynamic>> live,
  ) {
    final requestId = requestIdOf(command);
    target.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'background_tasks_list',
      'request_id': requestId,
      'payload': {
        'request_id': requestId,
        'session_id': (command['payload'] as Map)['session_id'],
        'live': live,
        'finished': const <Map<String, dynamic>>[],
        'has_more': false,
      },
    });
  }

  void routeExecutionState(FakeSanadSocketService target, String sessionId, String state, int revision) {
    target.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session.execution_state_changed',
      'session_id': sessionId,
      'payload': {
        'session_id': sessionId,
        'state': state,
        'revision': revision,
        'request_id': 'req-$revision',
        'work_item_id': 'wi-$revision',
        'updated_at': '2026-12-30T00:00:00Z',
      },
    });
  }

  for (final local in [false, true]) {
    test(
      'a missed background zero event clears the pulse without a reconnect (${local ? 'local' : 'remote'})',
      () {
        fakeAsync((async) {
          final setup = createReconciledClient(localTransport: local);
          async.flushMicrotasks();
          final socket = setup.socket;
          final reconciled = setup.client;
          expect(setup.capabilities.getForAgent('agent-1').supportsBackgroundTaskSource, isTrue);
          socket.clearCaptured();

          routeBackgroundCounts(socket, 'session-2', 1);
          async.flushMicrotasks();
          expect(reconciled.currentAttentionStates['session-2']?.showsBackgroundPulse, isTrue);

          // A failed read never clears the pulse.
          async.elapse(SessionPulseReconciler.interval);
          final firstCheck = socket.capturedCommands.where((c) => c['command'] == 'get_background_tasks').single;
          expect((firstCheck['payload'] as Map)['session_id'], 'session-2');
          expect((firstCheck['payload'] as Map)['limit'], 1);
          reconciled.activateSession('session-2');
          socket.eventRouter.routeEvent({
            'device_id': 'agent-1',
            'event': 'error',
            'session_id': 'session-2',
            'request_id': requestIdOf(firstCheck),
            'payload': {'code': 'device_offline', 'message': 'Agent is offline'},
          });
          async.flushMicrotasks();
          expect(reconciled.currentMessages, isEmpty);
          expect(reconciled.currentAttentionStates['session-2']?.showsBackgroundPulse, isTrue);

          // The next authoritative read clears it and stops the check.
          async.elapse(SessionPulseReconciler.interval);
          final secondCheck = socket.capturedCommands.where((c) => c['command'] == 'get_background_tasks').last;
          replyBackgroundList(socket, secondCheck, const []);
          async.flushMicrotasks();
          expect(reconciled.currentAttentionStates['session-2']?.showsBackgroundPulse ?? false, isFalse);
          socket.clearCaptured();
          async.elapse(SessionPulseReconciler.interval * 3);
          expect(socket.capturedCommands, isEmpty);

          reconciled.dispose();
          setup.capabilities.dispose();
          socket.dispose();
        });
      },
    );

    test('a missed turn-end event clears the running pulse without a reconnect (${local ? 'local' : 'remote'})', () {
      fakeAsync((async) {
        final setup = createReconciledClient(localTransport: local);
        async.flushMicrotasks();
        final socket = setup.socket;
        final reconciled = setup.client;
        socket.clearCaptured();

        routeExecutionState(socket, 'session-2', 'running', 1);
        async.flushMicrotasks();
        expect(reconciled.currentAttentionStates['session-2']?.showsWorkingPulse, isTrue);

        async.elapse(SessionPulseReconciler.interval);
        final first = socket.capturedCommands.where((c) => c['command'] == 'get_session_status').single;
        routeExecutionState(socket, 'session-2', 'running', 3);
        async.flushMicrotasks();
        socket.eventRouter.routeEvent({
          'device_id': 'agent-1',
          'event': 'session_status',
          'request_id': requestIdOf(first),
          'payload': {
            'execution_snapshot': {'session_id': 'session-2', 'state': 'idle', 'revision': 2},
          },
        });
        async.flushMicrotasks();
        expect(reconciled.currentAttentionStates['session-2']?.showsWorkingPulse, isTrue);
        async.elapse(SessionPulseReconciler.interval);
        final check = socket.capturedCommands.where((c) => c['command'] == 'get_session_status').last;
        final requestId = requestIdOf(check);
        expect((check['payload'] as Map)['session_id'], 'session-2');
        socket.eventRouter.routeEvent({
          'device_id': 'agent-1',
          'event': 'session_status',
          'request_id': requestId,
          'payload': {
            'request_id': requestId,
            'session_id': 'session-2',
            'execution_snapshot': {'session_id': 'session-2', 'state': 'idle', 'revision': 4},
          },
        });
        async.flushMicrotasks();
        expect(reconciled.currentAttentionStates['session-2']?.showsWorkingPulse, isFalse);
        expect(reconciled.isSessionProcessing('session-2'), isFalse);

        socket.clearCaptured();
        async.elapse(SessionPulseReconciler.interval * 3);
        expect(socket.capturedCommands, isEmpty);

        reconciled.dispose();
        setup.capabilities.dispose();
        socket.dispose();
      });
    });
  }

  test('a background task that really runs keeps its pulse and stays checked', () {
    fakeAsync((async) {
      final setup = createReconciledClient();
      async.flushMicrotasks();
      final socket = setup.socket;
      final reconciled = setup.client;
      socket.clearCaptured();

      routeBackgroundCounts(socket, 'session-2', 1);
      async.flushMicrotasks();

      async.elapse(SessionPulseReconciler.interval);
      final firstCheck = socket.capturedCommands.where((c) => c['command'] == 'get_background_tasks').single;
      replyBackgroundList(socket, firstCheck, const [
        {'task_id': 'task-1', 'state': 'running', 'tool_name': 'shell_execute'},
      ]);
      async.flushMicrotasks();
      expect(reconciled.currentAttentionStates['session-2']?.showsBackgroundPulse, isTrue);

      async.elapse(SessionPulseReconciler.interval);
      expect(socket.capturedCommands.where((c) => c['command'] == 'get_background_tasks'), hasLength(2));

      reconciled.dispose();
      setup.capabilities.dispose();
      socket.dispose();
    });
  });

  test('no pulse check requests are issued while no row pulses', () {
    fakeAsync((async) {
      final setup = createReconciledClient();
      async.flushMicrotasks();
      final socket = setup.socket;
      final reconciled = setup.client;
      socket.clearCaptured();

      routeExecutionState(socket, 'session-2', 'idle', 1);
      async.flushMicrotasks();
      async.elapse(SessionPulseReconciler.interval * 3);
      expect(socket.capturedCommands, isEmpty);

      // The same watcher does start once a row pulses.
      routeBackgroundCounts(socket, 'session-2', 1);
      async.flushMicrotasks();
      async.elapse(SessionPulseReconciler.interval);
      expect(socket.capturedCommands.where((c) => c['command'] == 'get_background_tasks'), hasLength(1));

      reconciled.dispose();
      setup.capabilities.dispose();
      socket.dispose();
    });
  });

  test('an answer older than a live summary received meanwhile is discarded', () {
    fakeAsync((async) {
      final setup = createReconciledClient();
      async.flushMicrotasks();
      final socket = setup.socket;
      final reconciled = setup.client;
      socket.clearCaptured();

      routeBackgroundCounts(socket, 'session-2', 1);
      async.flushMicrotasks();
      async.elapse(SessionPulseReconciler.interval);
      final check = socket.capturedCommands.where((c) => c['command'] == 'get_background_tasks').single;

      routeBackgroundCounts(socket, 'session-2', 2);
      async.flushMicrotasks();
      replyBackgroundList(socket, check, const []);
      async.flushMicrotasks();
      expect(reconciled.currentAttentionStates['session-2']?.backgroundSummary.running, 2);

      reconciled.dispose();
      setup.capabilities.dispose();
      socket.dispose();
    });
  });

  test('pulse checks are serial and pause while the remote Agent is offline', () {
    fakeAsync((async) {
      final setup = createReconciledClient();
      final socket = setup.socket;
      final reconciled = setup.client;
      async.flushMicrotasks();
      socket.clearCaptured();
      routeBackgroundCounts(socket, 'session-2', 1);
      routeBackgroundCounts(socket, 'session-3', 1);
      async.flushMicrotasks();

      reconciled.updateConfig(reconciled.config.copyWith(isOnline: false));
      async.elapse(SessionPulseReconciler.interval * 3);
      expect(socket.capturedCommands, isEmpty);
      expect(reconciled.currentAttentionStates['session-2']?.showsWorkingPulse, isTrue);

      reconciled.updateConfig(reconciled.config.copyWith(isOnline: true));
      async.elapse(SessionPulseReconciler.interval);
      final first = socket.capturedCommands.single;
      expect((first['payload'] as Map)['session_id'], 'session-2');
      replyBackgroundList(socket, first, const []);
      async.flushMicrotasks();
      final second = socket.capturedCommands[1];
      expect((second['payload'] as Map)['session_id'], 'session-3');
      replyBackgroundList(socket, second, const []);
      async.flushMicrotasks();
      async.elapse(SessionPulseReconciler.interval * 3);
      expect(socket.capturedCommands, hasLength(2));

      reconciled.dispose();
      setup.capabilities.dispose();
      socket.dispose();
    });
  });

  test('an older sessions list does not restore a pulse cleared by a live event', () {
    fakeAsync((async) {
      final setup = createReconciledClient();
      final socket = setup.socket;
      final reconciled = setup.client;
      async.flushMicrotasks();
      socket.clearCaptured();
      routeBackgroundCounts(socket, 'session-2', 1);
      async.flushMicrotasks();
      unawaited(reconciled.getSessions());
      final request = socket.capturedCommands.single;
      routeBackgroundCounts(socket, 'session-2', 0);
      async.flushMicrotasks();
      socket.eventRouter.routeEvent({
        'device_id': 'agent-1',
        'event': 'sessions_list',
        'payload': {
          'request_id': requestIdOf(request),
          'sessions': [
            {'id': 'session-2', 'title': 'Stopped', 'background_tasks': {'running': 1}},
          ],
        },
      });
      async.flushMicrotasks();
      expect(reconciled.currentAttentionStates['session-2']?.showsWorkingPulse ?? false, isFalse);

      reconciled.dispose();
      setup.capabilities.dispose();
      socket.dispose();
    });
  });

  test('opening a conversation hydrates execution and its remaining pulse is checked', () {
    fakeAsync((async) {
      final setup = createReconciledClient();
      async.flushMicrotasks();
      final socket = setup.socket;
      final reconciled = setup.client;
      reconciled.activateSession('session-1');
      routeBackgroundCounts(socket, 'session-1', 1);
      routeExecutionState(socket, 'session-1', 'running', 1);
      async.flushMicrotasks();
      expect(reconciled.currentAttentionStates['session-1']?.showsBackgroundPulse, isFalse);
      expect(reconciled.currentAttentionStates['session-1']?.showsWorkingPulse, isTrue);
      socket.clearCaptured();

      unawaited(reconciled.loadSessionHistory('session-1'));
      async.flushMicrotasks();
      final history = socket.capturedCommands.where((c) => c['command'] == 'get_session_history').single;
      final historyRequestId = requestIdOf(history);
      socket.eventRouter.routeEvent({
        'device_id': 'agent-1',
        'event': 'session_history',
        'request_id': historyRequestId,
        'payload': {
          'request_id': historyRequestId,
          'session_id': 'session-1',
          'messages': const [],
          'has_more': false,
          'has_newer': false,
          'displayed_history_generation': 0,
          'execution_snapshot': {'session_id': 'session-1', 'state': 'idle', 'revision': 2},
        },
      });
      async.flushMicrotasks();
      expect(reconciled.currentAttentionStates['session-1']?.showsBackgroundPulse, isTrue);
      expect(socket.capturedCommands.where((c) => c['command'] == 'get_background_tasks'), isEmpty);
      async.elapse(SessionPulseReconciler.interval);
      final background = socket.capturedCommands.where((c) => c['command'] == 'get_background_tasks').single;
      expect((background['payload'] as Map)['session_id'], 'session-1');
      replyBackgroundList(socket, background, const []);
      async.flushMicrotasks();
      expect(reconciled.currentAttentionStates['session-1']?.showsWorkingPulse, isFalse);

      reconciled.dispose();
      setup.capabilities.dispose();
      socket.dispose();
    });
  });

  test('sendMessage waits for the daemon user event and sends think command', () async {
    await client.sendMessage('hello', sessionId: 'session-1', workspaceId: 'workspace-1');

    expect(client.currentMessages, isEmpty);
    final thinkCommand = socket.capturedCommands.where((entry) => entry['command'] == 'think').single;
    expect(thinkCommand['command'], 'think');
    expect((thinkCommand['payload'] as Map)['workspace_id'], 'workspace-1');
  });

  test('an unadvertised Agent resolves unsupported without a request', () async {
    final result = await client.readWorkspaceFile(
      'session-1',
      workspaceId: 'workspace-1',
      path: 'notes.txt',
    );

    expect(result.state, WorkspaceFileReadState.unsupported);
    expect(result.path, 'notes.txt');
    expect(result.content, isEmpty);
    expect(commandsNamed('read_workspace_file'), isEmpty);
  });

  test('daemon user events move a queued message into the main conversation', () async {
    await client.sendMessage('follow up', sessionId: 'session-1');
    final thinkCommand = socket.capturedCommands.where((entry) => entry['command'] == 'think').single;
    final requestId = (thinkCommand['payload'] as Map<String, dynamic>)['request_id'] as String;

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'user_message',
      'session_id': 'session-1',
      'request_id': requestId,
      'payload': {
        'content': 'follow up',
        'request_id': requestId,
        'metadata': {
          'queued': true,
          'request_id': requestId,
        },
      },
    });
    await Future<void>.delayed(Duration.zero);

    expect(client.currentMessages, isEmpty);
    expect(client.currentQueuedMessages.single.text, 'follow up');

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'user_message',
      'session_id': 'session-1',
      'request_id': requestId,
      'payload': {
        'content': 'follow up',
        'request_id': requestId,
        'metadata': {
          'request_id': requestId,
        },
      },
    });
    await Future<void>.delayed(Duration.zero);

    expect(client.currentQueuedMessages, isEmpty);
    expect(client.currentMessages.single.kind, EventKind.userMessage);
    expect(client.currentMessages.single.text, 'follow up');
  });

  test('socket events update the conversation store', () async {
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'final_answer',
      'payload': {
        'content': 'done',
        'session_id': 'session-1',
      },
    });
    await Future<void>.delayed(Duration.zero);

    expect(client.currentMessages.single.kind, EventKind.finalAnswer);
    expect(client.currentMessages.single.text, 'done');
  });

  test('tool_permission_request updates pending suspended state', () async {
    DeviceSuspendedRequest? latest;
    final sub = client.pendingSuspendedRequest.listen((value) => latest = value);

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'tool_permission_request',
      'session_id': 'session-1',
      'payload': {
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
    });
    await Future<void>.delayed(Duration.zero);

    expect(client.currentPendingSuspendedRequest?.requestId, 'permission-1');
    expect(latest?.toolName, 'shell_execute');
    await sub.cancel();
  });

  test('tool_permission_request preserves the elicitation form and masks secret-looking fields', () async {
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'tool_permission_request',
      'session_id': 'session-1',
      'payload': {
        'request_id': 'elicit-1',
        'session_id': 'session-1',
        'tool_name': 'mcp_elicitation',
        'permission_class': 'mcp_elicitation',
        'scope': 'once',
        'server_name': 'gmail',
        'elicitation': {
          'server_name': 'gmail',
          'message': 'Send the prepared email?',
          'fields': [
            {
              'name': 'recipient',
              'type': 'string',
              'title': 'Recipient',
              'format': 'email',
              'required': true,
              'masked': false,
            },
            {
              'name': 'access_token',
              'type': 'string',
              'title': 'Token',
              'required': false,
              'masked': false,
            },
          ],
        },
      },
    });
    await Future<void>.delayed(Duration.zero);

    final pending = client.currentPendingSuspendedRequest;
    expect(pending, isNotNull);
    expect(pending!.isElicitationRequest, isTrue);
    expect(pending.elicitationServerName, 'gmail');
    expect(pending.elicitationMessage, 'Send the prepared email?');
    expect(pending.elicitationFields.map((field) => field.name), ['recipient', 'access_token']);
    expect(pending.elicitationFields.first.required, isTrue);
    expect(pending.elicitationFields.last.masked, isTrue);
  });

  test('reuses the hydrated sessions snapshot instead of refetching immediately', () async {
    final first = client.getSessions();
    await Future<void>.delayed(Duration.zero);

    final request = socket.capturedCommands.where((entry) => entry['command'] == 'get_sessions').single;
    final requestId = (request['payload'] as Map)['request_id'] as String;

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'sessions_list',
      'request_id': requestId,
      'payload': {
        'request_id': requestId,
        'sessions': [
          {
            'id': 'session-1',
            'device_id': 'agent-1',
            'title': 'Cached session',
          },
        ],
      },
    });

    await first;

    final second = await client.getSessions();

    expect(second.sessions, hasLength(1));
    expect(second.sessions.single.id, 'session-1');
    expect(socket.capturedCommands.where((entry) => entry['command'] == 'get_sessions'), hasLength(1));
  });

  test('updates the sessions stream on successful fetch', () async {
    final sessionsFuture = client.getSessions();
    await Future<void>.delayed(Duration.zero);

    final request = socket.capturedCommands.where((entry) => entry['command'] == 'get_sessions').single;
    final requestId = (request['payload'] as Map)['request_id'] as String;

    final streamFuture = client.sessions.first;

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'sessions_list',
      'request_id': requestId,
      'payload': {
        'request_id': requestId,
        'sessions': [
          {
            'id': 'session-1',
            'device_id': 'agent-1',
            'title': 'Stream session',
          },
        ],
      },
    });

    await sessionsFuture;
    final streamResult = await streamFuture;

    expect(streamResult, hasLength(1));
    expect(streamResult.single.title, 'Stream session');
  });

  test('successful fetch emits sessions list only once', () async {
    var emissionCount = 0;
    final sub = client.sessions.listen((_) => emissionCount += 1);

    final sessionsFuture = client.getSessions();
    await Future<void>.delayed(Duration.zero);

    final request = socket.capturedCommands.where((entry) => entry['command'] == 'get_sessions').single;
    final requestId = (request['payload'] as Map)['request_id'] as String;

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'sessions_list',
      'request_id': requestId,
      'payload': {
        'request_id': requestId,
        'sessions': [
          {
            'id': 'session-1',
            'device_id': 'agent-1',
            'title': 'Single emission session',
          },
        ],
      },
    });

    await sessionsFuture;
    await Future<void>.delayed(Duration.zero);

    expect(emissionCount, 1);
    await sub.cancel();
  });

  test(
    'reconnect replaces stale cached sessions with the authoritative daemon snapshot and hydrates active history',
    () async {
      final initial = client.getSessions();
      await Future<void>.delayed(Duration.zero);
      final initialCommand = socket.capturedCommands.where((entry) => entry['command'] == 'get_sessions').single;
      final initialRequestId = (initialCommand['payload'] as Map)['request_id'] as String;
      socket.eventRouter.routeEvent({
        'device_id': 'agent-1',
        'event': 'sessions_list',
        'request_id': initialRequestId,
        'payload': {
          'request_id': initialRequestId,
          'sessions': [
            {
              'id': 'session-1',
              'device_id': 'agent-1',
              'title': 'Visible before restart',
            },
          ],
        },
      });
      await initial;
      socket.clearCaptured();

      socket.setConnected(false);
      await Future<void>.delayed(Duration.zero);
      socket.setConnected(true);
      await Future<void>.delayed(Duration.zero);
      final synchronization = client.synchronizeAfterReconnect();
      await Future<void>.delayed(Duration.zero);

      final sessionsCommand = socket.capturedCommands.where((entry) => entry['command'] == 'get_sessions').single;
      final sessionsRequestId = (sessionsCommand['payload'] as Map)['request_id'] as String;
      final sessionsEmission = client.sessions.first;
      socket.eventRouter.routeEvent({
        'device_id': 'agent-1',
        'event': 'sessions_list',
        'request_id': sessionsRequestId,
        'payload': {
          'request_id': sessionsRequestId,
          'sessions': [
            {
              'id': 'session-2',
              'device_id': 'agent-1',
              'title': 'Authoritative after reconnect',
            },
          ],
        },
      });

      final reconciledSessions = await sessionsEmission;
      expect(reconciledSessions, hasLength(1));
      expect(reconciledSessions.single.id, 'session-2');
      await Future<void>.delayed(Duration.zero);

      final historyCommand = socket.capturedCommands.where((entry) => entry['command'] == 'get_session_history').single;
      final historyRequestId = (historyCommand['payload'] as Map)['request_id'] as String;
      socket.eventRouter.routeEvent({
        'device_id': 'agent-1',
        'event': 'session_history',
        'request_id': historyRequestId,
        'payload': {
          'request_id': historyRequestId,
          'messages': [
            {
              'id': 1,
              'sender': 'ai',
              'type': 'final_answer',
              'content': 'Completed while disconnected',
              'created_at': '2026-07-12T04:48:25Z',
            },
          ],
        },
      });

      await synchronization;
      expect(client.currentMessages.single.text, 'Completed while disconnected');
    },
  );

  test('a re-sync supersedes an unanswered reconnect request and hydrates the open conversation (Task 124)', () async {
    // The first reconnect request raced the device re-announce: it stays
    // unanswered for the life of the old attempt.
    final stale = client.synchronizeAfterReconnect();
    await Future<void>.delayed(Duration.zero);
    expect(socket.capturedCommands.where((entry) => entry['command'] == 'get_sessions'), hasLength(1));
    socket.clearCaptured();

    final resync = client.synchronizeAfterReconnect();
    await Future<void>.delayed(Duration.zero);
    final sessionsCommands = socket.capturedCommands.where((entry) => entry['command'] == 'get_sessions').toList();
    expect(sessionsCommands, hasLength(1), reason: 'the re-sync must not join the stale in-flight request');
    final requestId = (sessionsCommands.single['payload'] as Map)['request_id'] as String;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'sessions_list',
      'request_id': requestId,
      'payload': {
        'request_id': requestId,
        'sessions': [
          {'id': 'session-1', 'device_id': 'agent-1', 'title': 'Open conversation'},
        ],
      },
    });
    await Future<void>.delayed(Duration.zero);

    final historyCommand = socket.capturedCommands.where((entry) => entry['command'] == 'get_session_history').single;
    final historyRequestId = (historyCommand['payload'] as Map)['request_id'] as String;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'request_id': historyRequestId,
      'payload': {
        'request_id': historyRequestId,
        'messages': [
          {
            'id': 1,
            'sender': 'ai',
            'type': 'final_answer',
            'content': 'Finished during the reconnect',
            'created_at': '2026-10-21T10:00:00Z',
          },
        ],
      },
    });
    await resync;
    expect(client.currentMessages.single.text, 'Finished during the reconnect');
    unawaited(stale.catchError((Object _) {}));
  });

  test(
    'default getSessions stops after one bounded page and never chains a cursor',
    () async {
      final fetch = client.getSessions();
      await Future<void>.delayed(Duration.zero);

      final firstRequest = socket.capturedCommands.where((entry) => entry['command'] == 'get_sessions').single;
      final firstPayload = firstRequest['payload'] as Map<String, dynamic>;
      expect(firstPayload['limit'], 100);
      expect(firstPayload['cursor'], isNull);

      // The daemon reports more rows, but the default query is bounded: the
      // continuation must never be requested.
      final firstRequestId = firstPayload['request_id'] as String;
      socket.eventRouter.routeEvent({
        'device_id': 'agent-1',
        'event': 'sessions_list',
        'request_id': firstRequestId,
        'payload': {
          'request_id': firstRequestId,
          'sessions': List.generate(
            2,
            (index) => {
              'id': 'session-page1-$index',
              'device_id': 'agent-1',
              'title': 'Page 1 - $index',
            },
          ),
          'has_more': true,
          'next_cursor': 'cursor-2',
        },
      });

      final result = await fetch;
      await Future<void>.delayed(Duration.zero);

      final requests = socket.capturedCommands.where((entry) => entry['command'] == 'get_sessions').toList();
      expect(requests, hasLength(1), reason: 'the default query must never chain a cursor');
      expect(
        requests.where((entry) => (entry['payload'] as Map).containsKey('cursor')),
        isEmpty,
      );
      expect(result.sessions.map((session) => session.id), [
        'session-page1-0',
        'session-page1-1',
      ]);
      expect(result.hasMore, isFalse);
      expect(result.nextCursor, isNull);
    },
  );

  test('a canonical user_message issues zero get_sessions', () async {
    // The retired fetch only ran while a default snapshot existed, so hydrating
    // one first is the exact pre-fix trigger.
    await hydrateDefaultSnapshot();

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'user_message',
      'session_id': 'session-1',
      'payload': {'content': 'hello', 'session_id': 'session-1'},
    });
    await Future<void>.delayed(Duration.zero);

    expect(
      socket.capturedCommands.where((entry) => entry['command'] == 'get_sessions'),
      isEmpty,
      reason: 'the local projection and the canonical event already applied the bump',
    );
  });

  test('sending in an existing conversation issues zero get_sessions', () async {
    await hydrateDefaultSnapshot();

    final send = client.sendMessage('hello', sessionId: 'session-1');
    final think = socket.capturedCommands.where((entry) => entry['command'] == 'think').single;
    final requestId = (think['payload'] as Map)['request_id'] as String;

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'user_message',
      'session_id': 'session-1',
      'request_id': requestId,
      'payload': {'content': 'hello', 'request_id': requestId, 'session_id': 'session-1'},
    });
    await send;

    expect(socket.capturedCommands.where((entry) => entry['command'] == 'think'), hasLength(1));
    expect(socket.capturedCommands.where((entry) => entry['command'] == 'get_sessions'), isEmpty);
  });

  test('a new-conversation send issues zero get_sessions', () async {
    await hydrateDefaultSnapshot();

    final creation = client.createSession(title: 'Fresh', workspaceId: 'workspace-1');
    final create = socket.capturedCommands.where((entry) => entry['command'] == 'create_session').single;
    final createRequestId = (create['payload'] as Map)['request_id'] as String;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_created',
      'payload': {
        'request_id': createRequestId,
        'session_id': 'session-new',
        'device_id': 'agent-1',
        'title': 'Fresh',
        'workspace_id': 'workspace-1',
      },
    });
    await creation;

    final send = client.sendMessage('first message', sessionId: 'session-new');
    final think = socket.capturedCommands.where((entry) => entry['command'] == 'think').single;
    final thinkRequestId = (think['payload'] as Map)['request_id'] as String;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'user_message',
      'session_id': 'session-new',
      'request_id': thinkRequestId,
      'payload': {'content': 'first message', 'request_id': thinkRequestId, 'session_id': 'session-new'},
    });
    await send;
    await Future<void>.delayed(Duration.zero);

    expect(
      socket.capturedCommands.where((entry) => entry['command'] == 'get_sessions'),
      isEmpty,
      reason: 'creating and sending never walks the session corpus',
    );
  });

  test('canonical session_created, session_updated, and session_deleted issue zero get_sessions', () async {
    for (final eventName in ['session_created', 'session_updated', 'session_deleted']) {
      socket.clearCaptured();
      socket.eventRouter.routeEvent({
        'device_id': 'agent-1',
        'event': eventName,
        'payload': {
          'session_id': 'session-1',
          'device_id': 'agent-1',
          'title': 'Renamed',
        },
      });
      await Future<void>.delayed(Duration.zero);

      expect(
        socket.capturedCommands.where((entry) => entry['command'] == 'get_sessions'),
        isEmpty,
        reason: '$eventName invalidates the snapshot without fetching the corpus',
      );
    }
  });

  test('returns cached sessions when getSessions request fails', () async {
    // 1. Hydrate cache first
    final first = client.getSessions();
    await Future<void>.delayed(Duration.zero);

    final request1 = socket.capturedCommands.where((entry) => entry['command'] == 'get_sessions').first;
    final requestId1 = (request1['payload'] as Map)['request_id'] as String;

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'sessions_list',
      'request_id': requestId1,
      'payload': {
        'request_id': requestId1,
        'sessions': [
          {
            'id': 'session-1',
            'device_id': 'agent-1',
            'title': 'Cached session',
          },
        ],
      },
    });
    await first;

    socket.clearCaptured();

    // 2. Start a new request
    final second = client.refreshSessions();
    await Future<void>.delayed(Duration.zero);

    // 3. Replace the transport so disposing the old gateway fails the pending
    // request immediately. Rebinding the identical socket is intentionally a
    // no-op and would make this test wait for the production request timeout.
    final replacementSocket = FakeSanadSocketService()..setConnected(true);
    addTearDown(replacementSocket.dispose);
    client.updateSocketService(replacementSocket);

    // 4. Await the second future, it should return the cached list
    final secondResult = await second;
    expect(secondResult.sessions, hasLength(1));
    expect(secondResult.sessions.single.title, 'Cached session');
  });

  test('filtered workspace queries do not replace the default sessions stream', () async {
    final globalFetch = client.getSessions();
    await Future<void>.delayed(Duration.zero);
    final globalRequest = socket.capturedCommands.where((entry) => entry['command'] == 'get_sessions').single;
    final globalRequestId = (globalRequest['payload'] as Map)['request_id'] as String;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'sessions_list',
      'request_id': globalRequestId,
      'payload': {
        'request_id': globalRequestId,
        'sessions': [
          {
            'id': 'session-global',
            'device_id': 'agent-1',
            'title': 'Global session',
          },
        ],
      },
    });
    await globalFetch;

    socket.clearCaptured();

    final streamResultFuture = client.sessions.first;
    final filteredResult = client.getSessions(
      query: SessionQueryRequest(workspaceId: 'workspace-a', limit: 2),
    );
    await Future<void>.delayed(Duration.zero);
    final filteredRequest = socket.capturedCommands.where((entry) => entry['command'] == 'get_sessions').single;
    final filteredRequestId = (filteredRequest['payload'] as Map)['request_id'] as String;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'sessions_list',
      'request_id': filteredRequestId,
      'payload': {
        'request_id': filteredRequestId,
        'sessions': [
          {
            'id': 'session-workspace',
            'device_id': 'agent-1',
            'title': 'Workspace session',
          },
        ],
        'has_more': true,
        'next_cursor': 'cursor-2',
      },
    });

    final filtered = await filteredResult;
    expect(filtered.sessions.single.id, 'session-workspace');
    expect(filtered.hasMore, isTrue);
    expect(filtered.nextCursor, 'cursor-2');

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'sessions_list',
      'payload': {
        'sessions': [
          {
            'id': 'session-global',
            'device_id': 'agent-1',
            'title': 'Global session',
          },
        ],
      },
    });
    final streamResult = await streamResultFuture;
    expect(streamResult.single.id, 'session-global');
  });

  test('different query identities do not reuse the default cache', () async {
    final hydrated = client.getSessions();
    await Future<void>.delayed(Duration.zero);
    final request = socket.capturedCommands.where((entry) => entry['command'] == 'get_sessions').single;
    final requestId = (request['payload'] as Map)['request_id'] as String;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'sessions_list',
      'request_id': requestId,
      'payload': {
        'request_id': requestId,
        'sessions': [
          {
            'id': 'session-default',
            'device_id': 'agent-1',
            'title': 'Default session',
          },
        ],
      },
    });
    await hydrated;

    final filtered = client.getSessions(
      query: SessionQueryRequest(unscopedOnly: true),
    );
    await Future<void>.delayed(Duration.zero);
    final filteredRequest = socket.capturedCommands.where((entry) => entry['command'] == 'get_sessions').last;
    final filteredPayload = filteredRequest['payload'] as Map<String, dynamic>;
    expect(filteredPayload['unscoped_only'], isTrue);

    final filteredRequestId = filteredPayload['request_id'] as String;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'sessions_list',
      'request_id': filteredRequestId,
      'payload': {
        'request_id': filteredRequestId,
        'sessions': const [],
      },
    });

    final filteredResult = await filtered;
    expect(filteredResult.sessions, isEmpty);
  });

  test(
    'an explicit unfiltered page never poisons the legacy all-sessions cache',
    () async {
      final paged = client.getSessions(
        query: SessionQueryRequest(limit: 1),
      );
      await Future<void>.delayed(Duration.zero);
      final pagedCommand = socket.capturedCommands.where((entry) => entry['command'] == 'get_sessions').single;
      final pagedRequestId = (pagedCommand['payload'] as Map)['request_id'] as String;
      socket.eventRouter.routeEvent({
        'device_id': 'agent-1',
        'event': 'sessions_list',
        'request_id': pagedRequestId,
        'payload': {
          'request_id': pagedRequestId,
          'sessions': [
            {
              'id': 'session-first-page',
              'device_id': 'agent-1',
              'title': 'First page only',
            },
          ],
          'has_more': true,
          'next_cursor': 'legacy-must-not-reuse-this',
        },
      });
      expect((await paged).hasMore, isTrue);

      socket.clearCaptured();
      final legacy = client.getSessions();
      await Future<void>.delayed(Duration.zero);
      final legacyCommand = socket.capturedCommands.where((entry) => entry['command'] == 'get_sessions').single;
      final legacyRequestId = (legacyCommand['payload'] as Map)['request_id'] as String;
      socket.eventRouter.routeEvent({
        'device_id': 'agent-1',
        'event': 'sessions_list',
        'request_id': legacyRequestId,
        'payload': {
          'request_id': legacyRequestId,
          'sessions': [
            {
              'id': 'session-authoritative-legacy',
              'device_id': 'agent-1',
              'title': 'Authoritative legacy result',
            },
          ],
          'has_more': false,
        },
      });

      final result = await legacy;
      expect(result.sessions.single.id, 'session-authoritative-legacy');
    },
  );

  test('identical concurrent session queries share one transport request', () async {
    final query = SessionQueryRequest(workspaceId: 'workspace-a', limit: 6);
    final first = client.getSessions(query: query);
    final second = client.getSessions(query: query);
    await Future<void>.delayed(Duration.zero);

    final commands = socket.capturedCommands.where((entry) => entry['command'] == 'get_sessions').toList();
    expect(commands, hasLength(1));
    final requestId = (commands.single['payload'] as Map)['request_id'] as String;
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'sessions_list',
      'request_id': requestId,
      'payload': {
        'request_id': requestId,
        'sessions': [
          {
            'id': 'session-shared-request',
            'device_id': 'agent-1',
            'title': 'Shared request',
          },
        ],
        'has_more': false,
      },
    });

    expect((await first).sessions.single.id, 'session-shared-request');
    expect((await second).sessions.single.id, 'session-shared-request');
  });

  test('open conversation history is issued before any session-list reply', () async {
    socket.clearCaptured();
    final sync = client.synchronizeAfterReconnect();
    await Future<void>.delayed(Duration.zero);

    expect(commandsNamed('get_sessions'), hasLength(1));
    final historyId = requestIdOf(commandsNamed('get_session_history').single);
    replyHistory(historyId, [finalAnswerRow('Refreshed while list pending')]);
    await Future<void>.delayed(Duration.zero);

    expect(client.currentMessages.single.text, 'Refreshed while list pending');
    expect(commandsNamed('get_sessions'), hasLength(1));
    replySessions(requestIdOf(commandsNamed('get_sessions').single), [
      sessionRow('session-1', 'Open conversation'),
    ]);
    await sync;
    expect(commandsNamed('get_sessions'), hasLength(1));
  });

  test('history hydration resolves the open session so the next resume refreshes it concurrently', () async {
    final load = client.loadSessionHistory('session-open');
    await Future<void>.delayed(Duration.zero);
    expect(commandsNamed('get_session_history'), hasLength(1));
    replyHistory(requestIdOf(commandsNamed('get_session_history').single), const []);
    await load;
    socket.clearCaptured();

    final sync = client.synchronizeAfterReconnect();
    await Future<void>.delayed(Duration.zero);

    expect(commandsNamed('get_sessions'), hasLength(1));
    expect(
      commandsNamed('get_session_history'),
      hasLength(1),
      reason: 'a hydrated open conversation must refresh history concurrently with the list',
    );
    replySessions(requestIdOf(commandsNamed('get_sessions').single), [
      sessionRow('session-open', 'Open conversation'),
    ]);
    replyHistory(requestIdOf(commandsNamed('get_session_history').single), const []);
    await sync;
  });

  test('the resync resolved-set survives a concurrent snapshot generation bump', () async {
    await seedUnresolvedActiveSession('placeholder-bump');
    final firstSync = client.synchronizeAfterReconnect();
    await Future<void>.delayed(Duration.zero);
    final firstListId = requestIdOf(commandsNamed('get_sessions').single);

    // A canonical session change invalidates the shared snapshot while the
    // default list request is still in flight, moving the default generation.
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_updated',
      'payload': {'session_id': 'placeholder-bump', 'title': 'Updated'},
    });
    await Future<void>.delayed(Duration.zero);

    replySessions(firstListId, [sessionRow('placeholder-bump', 'Authoritative summary')]);
    await Future<void>.delayed(Duration.zero);
    replyError(requestIdOf(commandsNamed('get_session_history').single));
    await firstSync;
    socket.clearCaptured();

    final secondSync = client.synchronizeAfterReconnect();
    await Future<void>.delayed(Duration.zero);
    expect(commandsNamed('get_sessions'), hasLength(1));
    expect(
      commandsNamed('get_session_history'),
      hasLength(1),
      reason: 'a stale-generation list reply must still mark its sessions resolved',
    );
    replySessions(requestIdOf(commandsNamed('get_sessions').single), [
      sessionRow('placeholder-bump', 'Authoritative summary'),
    ]);
    replyHistory(requestIdOf(commandsNamed('get_session_history').single), const []);
    await secondSync;
  });

  test('the resume decision logs one bounded content-free line naming the path', () async {
    final lines = <String>[];
    final subscription = Logger('ConversationResyncCoordinator').onRecord.listen((record) {
      if (record.level == Level.INFO) lines.add(record.message);
    });

    socket.clearCaptured();
    final concurrent = client.synchronizeAfterReconnect();
    await Future<void>.delayed(Duration.zero);
    replySessions(requestIdOf(commandsNamed('get_sessions').single), [
      sessionRow('session-1', 'Open conversation'),
    ]);
    replyHistory(requestIdOf(commandsNamed('get_session_history').single), const []);
    await concurrent;

    expect(lines, hasLength(1));
    expect(lines.single, contains('decision=concurrent'));
    expect(lines.single, contains('active=present'));
    expect(lines.single, contains('connected=true'));
    expect(lines.single, contains('resolved=true'));
    expect(lines.single, contains('gate=none'));
    expect(lines.single, isNot(contains('session-1')));

    await seedUnresolvedActiveSession('placeholder-diag');
    lines.clear();
    final listFirst = client.synchronizeAfterReconnect();
    await Future<void>.delayed(Duration.zero);
    expect(lines, hasLength(1));
    expect(lines.single, contains('decision=list_first'));
    expect(lines.single, contains('resolved=false'));
    expect(lines.single, contains('gate=unresolved'));
    expect(lines.single, isNot(contains('placeholder-diag')));
    replySessions(requestIdOf(commandsNamed('get_sessions').single), [
      sessionRow('placeholder-diag', 'Authoritative summary'),
    ]);
    await Future<void>.delayed(Duration.zero);
    replyHistory(requestIdOf(commandsNamed('get_session_history').single), const []);
    await listFirst;

    await subscription.cancel();
  });

  test('a failed session-list request does not suppress the open conversation refresh', () async {
    socket.clearCaptured();
    final sync = client.synchronizeAfterReconnect();
    await Future<void>.delayed(Duration.zero);
    final listId = requestIdOf(commandsNamed('get_sessions').single);
    final historyId = requestIdOf(commandsNamed('get_session_history').single);

    replyError(listId);
    await Future<void>.delayed(Duration.zero);
    replyHistory(historyId, [finalAnswerRow('History survived list failure')]);
    await sync;

    expect(client.currentMessages.single.text, 'History survived list failure');
    expect(commandsNamed('get_sessions'), hasLength(1));
  });

  test('a failed history response does not suppress the session-list refresh', () async {
    socket.clearCaptured();
    final sync = client.synchronizeAfterReconnect();
    final waiter = client.awaitOpenHistoryRefresh('session-1');
    await Future<void>.delayed(Duration.zero);
    final historyId = requestIdOf(commandsNamed('get_session_history').single);
    final listId = requestIdOf(commandsNamed('get_sessions').single);
    final sessionsEmission = client.sessions.first;

    replyError(historyId);
    await expectLater(waiter, throwsStateError);
    replySessions(listId, [sessionRow('session-2', 'Published despite history failure')]);
    final sessions = await sessionsEmission;
    await sync;

    expect(sessions.single.id, 'session-2');
    expect(client.currentMessages, isEmpty);
  });

  test('a superseded re-sync cannot resurrect an older history window', () async {
    socket.clearCaptured();
    final firstSync = client.synchronizeAfterReconnect();
    await Future<void>.delayed(Duration.zero);
    final firstHistoryId = requestIdOf(commandsNamed('get_session_history').single);

    final secondSync = client.synchronizeAfterReconnect();
    final secondWaiter = client.awaitOpenHistoryRefresh('session-1');
    await Future<void>.delayed(Duration.zero);
    final histories = commandsNamed('get_session_history');
    final lists = commandsNamed('get_sessions');
    expect(histories, hasLength(2));
    expect(lists, hasLength(2));
    final secondHistoryId = requestIdOf(histories.last);

    replyHistory(firstHistoryId, [finalAnswerRow('Stale window')]);
    await Future<void>.delayed(Duration.zero);
    expect(client.currentMessages, isEmpty, reason: 'the superseded window must be dropped');

    replySessions(requestIdOf(lists.first), [sessionRow('session-1', 'Old list')]);
    await firstSync;
    replySessions(requestIdOf(lists.last), [sessionRow('session-1', 'Current list')]);
    replyHistory(secondHistoryId, [finalAnswerRow('Newer window')]);
    await secondWaiter;
    await secondSync;

    expect(client.currentMessages.single.text, 'Newer window');
    expect(commandsNamed('get_session_history'), hasLength(2));
  });

  test('a superseded re-sync ignores a stale history error and stale list reply', () async {
    socket.clearCaptured();
    final firstSync = client.synchronizeAfterReconnect();
    await Future<void>.delayed(Duration.zero);
    final firstHistoryId = requestIdOf(commandsNamed('get_session_history').single);

    final secondSync = client.synchronizeAfterReconnect();
    final secondWaiter = client.awaitOpenHistoryRefresh('session-1');
    await Future<void>.delayed(Duration.zero);
    final histories = commandsNamed('get_session_history');
    final lists = commandsNamed('get_sessions');
    final secondHistoryId = requestIdOf(histories.last);

    replyError(firstHistoryId);
    replySessions(requestIdOf(lists.first), [sessionRow('session-1', 'Stale list')]);
    await Future<void>.delayed(Duration.zero);
    await firstSync;
    expect(commandsNamed('get_session_history'), hasLength(2));

    replySessions(requestIdOf(lists.last), [sessionRow('session-1', 'Current list')]);
    replyHistory(secondHistoryId, [finalAnswerRow('Still succeeds')]);
    await secondWaiter;
    await secondSync;

    expect(client.currentMessages.single.text, 'Still succeeds');
    expect(commandsNamed('get_sessions'), hasLength(2));
  });

  test('an unresolved identity placeholder resolves list-first before refreshing history', () async {
    await seedUnresolvedActiveSession('placeholder-1');
    final sync = client.synchronizeAfterReconnect();
    await Future<void>.delayed(Duration.zero);
    expect(commandsNamed('get_session_history'), isEmpty);
    final listId = requestIdOf(commandsNamed('get_sessions').single);
    final sessionsEmission = client.sessions.first;

    replySessions(listId, [sessionRow('placeholder-1', 'Authoritative summary')]);
    final sessions = await sessionsEmission;
    await Future<void>.delayed(Duration.zero);
    expect(sessions.single.title, 'Authoritative summary');
    final historyId = requestIdOf(commandsNamed('get_session_history').single);
    replyHistory(historyId, [finalAnswerRow('Resolved then refreshed')]);
    await sync;

    expect(client.currentMessages.single.text, 'Resolved then refreshed');
  });

  test('an unresolved identity placeholder still refreshes history after a failed session list', () async {
    await seedUnresolvedActiveSession('placeholder-2');
    final sync = client.synchronizeAfterReconnect();
    await Future<void>.delayed(Duration.zero);
    expect(commandsNamed('get_session_history'), isEmpty);
    final listId = requestIdOf(commandsNamed('get_sessions').single);

    replyError(listId);
    await Future<void>.delayed(Duration.zero);
    final historyId = requestIdOf(commandsNamed('get_session_history').single);
    replyHistory(historyId, [finalAnswerRow('History after failed list')]);
    await sync;

    expect(client.currentMessages.single.text, 'History after failed list');
  });

  test('a stale session-list reply from a superseded placeholder re-sync triggers no duplicate history', () async {
    await seedUnresolvedActiveSession('placeholder-3');
    final firstSync = client.synchronizeAfterReconnect();
    await Future<void>.delayed(Duration.zero);
    final firstListId = requestIdOf(commandsNamed('get_sessions').single);
    socket.clearCaptured();

    final secondSync = client.synchronizeAfterReconnect();
    await Future<void>.delayed(Duration.zero);
    final secondListId = requestIdOf(commandsNamed('get_sessions').single);
    replySessions(firstListId, [sessionRow('placeholder-3', 'Stale list')]);
    await Future<void>.delayed(Duration.zero);
    expect(commandsNamed('get_session_history'), isEmpty);

    replySessions(secondListId, [sessionRow('placeholder-3', 'Current list')]);
    await Future<void>.delayed(Duration.zero);
    final historyId = requestIdOf(commandsNamed('get_session_history').single);
    replyHistory(historyId, [finalAnswerRow('Only one history')]);
    await secondSync;
    await firstSync;

    expect(client.currentMessages.single.text, 'Only one history');
    expect(commandsNamed('get_session_history'), hasLength(1));
  });

  test('open history retry issues only reconcile-tail history and respects the active guard', () async {
    socket.clearCaptured();
    await client.retryOpenConversationHistoryRefresh('session-2');
    expect(commandsNamed('get_sessions'), isEmpty);
    expect(commandsNamed('get_session_history'), isEmpty);

    final retry = client.retryOpenConversationHistoryRefresh('session-1');
    await Future<void>.delayed(Duration.zero);
    expect(commandsNamed('get_sessions'), isEmpty);
    final historyId = requestIdOf(commandsNamed('get_session_history').single);
    replyHistory(historyId, [finalAnswerRow('Retry history')]);
    await retry;
    expect(client.currentMessages.single.text, 'Retry history');

    socket.clearCaptured();
    final failedRetry = client.retryOpenConversationHistoryRefresh('session-1');
    await Future<void>.delayed(Duration.zero);
    expect(commandsNamed('get_sessions'), isEmpty);
    replyError(requestIdOf(commandsNamed('get_session_history').single));
    await expectLater(failedRetry, throwsStateError);
  });

  test('a scoped section refresh does not discard an in-flight default list reply', () async {
    socket.clearCaptured();
    final published = <List<String>>[];
    final subscription = client.sessions.listen(
      (sessions) => published.add(sessions.map((session) => session.id).toList()),
    );
    final defaultFetch = client.getSessions();
    await Future<void>.delayed(Duration.zero);
    final defaultPayload = (commandsNamed('get_sessions').single['payload'] as Map).cast<String, dynamic>();
    expect(defaultPayload['limit'], 100);
    expect(defaultPayload.containsKey('unscoped_only'), isFalse);
    final defaultRequestId = defaultPayload['request_id'] as String;

    // A scoped unscoped section refresh starts while the default request is
    // still in flight; it must not supersede the default snapshot.
    final scopedRefresh = client.refreshSessions(
      query: SessionQueryRequest(unscopedOnly: true, limit: 6),
    );
    await Future<void>.delayed(Duration.zero);
    final scopedRequests = commandsNamed('get_sessions');
    expect(scopedRequests, hasLength(2));
    final scopedPayload = (scopedRequests.last['payload'] as Map).cast<String, dynamic>();
    expect(scopedPayload['unscoped_only'], isTrue);
    expect(scopedPayload['limit'], 6);

    replySessions(scopedPayload['request_id'] as String, [sessionRow('scoped-1', 'Scoped')]);
    expect((await scopedRefresh).sessions.single.id, 'scoped-1');

    replySessions(defaultRequestId, [sessionRow('default-1', 'Default')]);
    expect((await defaultFetch).sessions.single.id, 'default-1');
    await Future<void>.delayed(Duration.zero);

    expect(published, [
      ['default-1'],
    ]);

    socket.clearCaptured();
    final cachedFetch = client.getSessions();
    await Future<void>.delayed(Duration.zero);
    expect(commandsNamed('get_sessions'), isEmpty);
    expect((await cachedFetch).sessions.single.id, 'default-1');
    await subscription.cancel();
  });

  test('a scoped refresh supersedes only its own in-flight query identity', () async {
    socket.clearCaptured();
    final queryA = SessionQueryRequest(workspaceId: 'workspace-a', limit: 6);
    final queryB = SessionQueryRequest(workspaceId: 'workspace-b', limit: 6);
    final firstA = client.getSessions(query: queryA);
    final firstB = client.getSessions(query: queryB);
    await Future<void>.delayed(Duration.zero);
    final initialRequests = commandsNamed('get_sessions');
    expect(initialRequests, hasLength(2));
    final requestAId = requestIdOf(
      initialRequests.firstWhere((entry) => (entry['payload'] as Map)['workspace_id'] == 'workspace-a'),
    );
    final requestBId = requestIdOf(
      initialRequests.firstWhere((entry) => (entry['payload'] as Map)['workspace_id'] == 'workspace-b'),
    );

    final refreshedA = client.refreshSessions(query: queryA);
    await Future<void>.delayed(Duration.zero);
    final refreshedRequests = commandsNamed('get_sessions');
    expect(refreshedRequests, hasLength(3));
    final refreshedPayload = (refreshedRequests.last['payload'] as Map).cast<String, dynamic>();
    expect(refreshedPayload['workspace_id'], 'workspace-a');
    final refreshedAId = refreshedPayload['request_id'] as String;

    // The superseded A reply still resolves its caller but is never cached.
    replySessions(requestAId, [sessionRow('stale-a', 'Stale A')]);
    expect((await firstA).sessions.single.id, 'stale-a');

    // The unrelated in-flight B query is untouched and still caches its page.
    replySessions(requestBId, [sessionRow('b-session', 'B')]);
    expect((await firstB).sessions.single.id, 'b-session');

    replySessions(refreshedAId, [sessionRow('fresh-a', 'Fresh A')]);
    expect((await refreshedA).sessions.single.id, 'fresh-a');

    socket.clearCaptured();
    expect((await client.getSessions(query: queryB)).sessions.single.id, 'b-session');
    expect((await client.getSessions(query: queryA)).sessions.single.id, 'fresh-a');
    expect(commandsNamed('get_sessions'), isEmpty);
  });

  test('older Agent tool_result refreshes pending state once without clearing cards itself', () async {
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'tool_permission_request',
      'session_id': 'session-1',
      'request_id': 'req-a',
      'payload': {
        'session_id': 'session-1',
        'request_id': 'req-a',
        'tool_name': 'read_file',
      },
    });
    await Future<void>.delayed(Duration.zero);
    expect(client.currentPendingSuspendedRequest?.requestId, 'req-a');
    socket.clearCaptured();

    // A burst of sibling tool_results must coalesce into one authoritative refresh
    // and never clear the pending card locally.
    for (final callId in ['call-1', 'call-2']) {
      socket.eventRouter.routeEvent({
        'device_id': 'agent-1',
        'event': 'tool_result',
        'session_id': 'session-1',
        'payload': {
          'session_id': 'session-1',
          'tool': 'read_file',
          'tool_call_id': callId,
          'output': 'ok',
          'status': 'done',
        },
      });
    }
    await Future<void>.delayed(Duration.zero);
    expect(client.currentPendingSuspendedRequest?.requestId, 'req-a');
    final refreshes = commandsNamed('get_session_history');
    expect(refreshes, hasLength(1));

    // When the older Agent reports no open request, the stale card clears.
    final refreshId = requestIdOf(refreshes.single);
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'request_id': refreshId,
      'payload': {
        'request_id': refreshId,
        'session_id': 'session-1',
        'messages': const [],
        'has_more': false,
        'has_newer': false,
        'pending_permission_request': null,
      },
    });
    await Future<void>.delayed(Duration.zero);
    expect(client.currentPendingSuspendedRequest, isNull);
  });

  test('current Agent keeps live card on refresh and stops refreshing after tool_permission_resolved', () async {
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'tool_permission_request',
      'session_id': 'session-1',
      'request_id': 'req-live',
      'payload': {
        'session_id': 'session-1',
        'request_id': 'req-live',
        'tool_name': 'read_file',
      },
    });
    await Future<void>.delayed(Duration.zero);
    socket.clearCaptured();

    // Before the first tool_permission_resolved, a sibling tool_result refreshes once
    // and the current Agent's complete list keeps the live card visible.
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'tool_result',
      'session_id': 'session-1',
      'payload': {
        'session_id': 'session-1',
        'tool': 'read_file',
        'tool_call_id': 'call-sibling',
        'output': 'ok',
        'status': 'done',
      },
    });
    await Future<void>.delayed(Duration.zero);
    final refreshes = commandsNamed('get_session_history');
    expect(refreshes, hasLength(1));
    final refreshId = requestIdOf(refreshes.single);
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'request_id': refreshId,
      'payload': {
        'request_id': refreshId,
        'session_id': 'session-1',
        'messages': const [],
        'has_more': false,
        'has_newer': false,
        'pending_permission_request_ids': ['req-live'],
        'pending_permission_request': {
          'session_id': 'session-1',
          'request_id': 'req-live',
          'tool_name': 'read_file',
        },
      },
    });
    await Future<void>.delayed(Duration.zero);
    expect(client.currentPendingSuspendedRequest?.requestId, 'req-live');

    // Once tool_permission_resolved is seen, future tool_results issue no refresh.
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'tool_permission_resolved',
      'session_id': 'session-1',
      'request_id': 'req-live',
      'payload': {'session_id': 'session-1', 'request_id': 'req-live', 'outcome': 'resolved'},
    });
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'tool_permission_request',
      'session_id': 'session-1',
      'request_id': 'req-second',
      'payload': {
        'session_id': 'session-1',
        'request_id': 'req-second',
        'tool_name': 'shell_execute',
      },
    });
    await Future<void>.delayed(Duration.zero);
    socket.clearCaptured();

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'tool_result',
      'session_id': 'session-1',
      'payload': {
        'session_id': 'session-1',
        'tool': 'read_file',
        'tool_call_id': 'call-after',
        'output': 'ok',
        'status': 'done',
      },
    });
    await Future<void>.delayed(Duration.zero);
    expect(commandsNamed('get_session_history'), isEmpty);
    expect(client.currentPendingSuspendedRequest?.requestId, 'req-second');

    // A cloud Agent can re-announce without reconnecting the Client socket.
    final resync = client.synchronizeAfterReconnect();
    replySessions(requestIdOf(commandsNamed('get_sessions').single), [sessionRow('session-1', 'Open')]);
    replyHistory(requestIdOf(commandsNamed('get_session_history').single), const []);
    await resync;
    socket.clearCaptured();
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'tool_result',
      'session_id': 'session-1',
      'payload': {
        'tool': 'read_file',
        'tool_call_id': 'call-after-reannounce',
        'output': 'ok',
        'status': 'done',
      },
    });
    await Future<void>.delayed(Duration.zero);
    final afterReannounce = commandsNamed('get_session_history');
    expect(afterReannounce, hasLength(1));
    replyHistory(requestIdOf(afterReannounce.single), const []);
    await Future<void>.delayed(Duration.zero);
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'tool_permission_resolved',
      'session_id': 'session-1',
      'request_id': 'req-unrelated',
      'payload': {'outcome': 'resolved'},
    });
    await Future<void>.delayed(Duration.zero);
    socket.clearCaptured();

    // Reconnecting the same socket can reach an older Agent after a downgrade.
    socket.setConnected(false);
    socket.setConnected(true);
    await Future<void>.delayed(Duration.zero);
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'tool_result',
      'session_id': 'session-1',
      'payload': {
        'session_id': 'session-1',
        'tool': 'read_file',
        'tool_call_id': 'call-after-reconnect',
        'output': 'ok',
        'status': 'done',
      },
    });
    await Future<void>.delayed(Duration.zero);
    expect(commandsNamed('get_session_history'), hasLength(1));
  });

  test('sibling tool_result starts history, live resolution clears card, and older reply does not restore it', () async {
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'tool_permission_request',
      'session_id': 'session-1',
      'request_id': 'req-race',
      'payload': {
        'session_id': 'session-1',
        'request_id': 'req-race',
        'tool_name': 'read_file',
      },
    });
    await Future<void>.delayed(Duration.zero);
    socket.clearCaptured();

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'tool_result',
      'session_id': 'session-1',
      'payload': {
        'session_id': 'session-1',
        'tool': 'read_file',
        'tool_call_id': 'call-sibling',
        'output': 'ok',
        'status': 'done',
      },
    });
    await Future<void>.delayed(Duration.zero);
    final refreshId = requestIdOf(commandsNamed('get_session_history').single);

    // Clear arrives live before the history reply returns.
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'tool_permission_resolved',
      'session_id': 'session-1',
      'request_id': 'req-race',
      'payload': {'session_id': 'session-1', 'request_id': 'req-race', 'outcome': 'resolved'},
    });
    await Future<void>.delayed(Duration.zero);
    expect(client.currentPendingSuspendedRequest, isNull);

    // Older reply carrying req-race as singleton must not bring the card back.
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'request_id': refreshId,
      'payload': {
        'request_id': refreshId,
        'session_id': 'session-1',
        'messages': const [],
        'has_more': false,
        'has_newer': false,
        'pending_permission_request': {
          'session_id': 'session-1',
          'request_id': 'req-race',
          'tool_name': 'read_file',
        },
      },
    });
    await Future<void>.delayed(Duration.zero);

    expect(client.currentPendingSuspendedRequest, isNull);
  });

  test('older Agent runs one bounded retry when a later tool_result arrives during an inconclusive refresh', () async {
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'tool_permission_request',
      'session_id': 'session-1',
      'request_id': 'req-a',
      'payload': {
        'session_id': 'session-1',
        'request_id': 'req-a',
        'tool_name': 'read_file',
      },
    });
    await Future<void>.delayed(Duration.zero);
    socket.clearCaptured();

    // First sibling result starts refresh #1.
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'tool_result',
      'session_id': 'session-1',
      'payload': {
        'session_id': 'session-1',
        'tool': 'read_file',
        'tool_call_id': 'call-1',
        'output': 'ok',
        'status': 'done',
      },
    });
    await Future<void>.delayed(Duration.zero);
    expect(commandsNamed('get_session_history'), hasLength(1));
    final firstRefreshId = requestIdOf(commandsNamed('get_session_history').single);

    // Result after req-a was answered elsewhere arrives before refresh #1 replies.
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'tool_result',
      'session_id': 'session-1',
      'payload': {
        'session_id': 'session-1',
        'tool': 'read_file',
        'tool_call_id': 'call-a',
        'output': 'ok',
        'status': 'done',
      },
    });
    await Future<void>.delayed(Duration.zero);
    expect(commandsNamed('get_session_history'), hasLength(1));

    // Refresh #1 took its snapshot before req-a was answered, so it still reports req-a.
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'request_id': firstRefreshId,
      'payload': {
        'request_id': firstRefreshId,
        'session_id': 'session-1',
        'messages': const [],
        'has_more': false,
        'has_newer': false,
        'pending_permission_request': {
          'session_id': 'session-1',
          'request_id': 'req-a',
          'tool_name': 'read_file',
        },
      },
    });
    await Future<void>.delayed(Duration.zero);

    // Exactly one bounded retry fires after the inconclusive reply.
    final allRefreshes = commandsNamed('get_session_history');
    expect(allRefreshes, hasLength(2));
    final retryRefreshId = requestIdOf(allRefreshes.last);

    // Even if more results arrive during the retry and the retry is still open,
    // no third refresh is chained automatically.
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'tool_result',
      'session_id': 'session-1',
      'payload': {
        'session_id': 'session-1',
        'tool': 'read_file',
        'tool_call_id': 'call-extra',
        'output': 'ok',
        'status': 'done',
      },
    });
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'request_id': retryRefreshId,
      'payload': {
        'request_id': retryRefreshId,
        'session_id': 'session-1',
        'messages': const [],
        'has_more': false,
        'has_newer': false,
        'pending_permission_request': null,
      },
    });
    await Future<void>.delayed(Duration.zero);

    expect(commandsNamed('get_session_history'), hasLength(2));
    expect(client.currentPendingSuspendedRequest, isNull);
  });

  test('older Agent retry stops at one even when the retry reply still reports a pending request', () async {
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'tool_permission_request',
      'session_id': 'session-1',
      'request_id': 'req-open',
      'payload': {
        'session_id': 'session-1',
        'request_id': 'req-open',
        'tool_name': 'read_file',
      },
    });
    await Future<void>.delayed(Duration.zero);
    socket.clearCaptured();

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'tool_result',
      'session_id': 'session-1',
      'payload': {
        'session_id': 'session-1',
        'tool': 'read_file',
        'tool_call_id': 'call-1',
        'output': 'ok',
        'status': 'done',
      },
    });
    await Future<void>.delayed(Duration.zero);
    final firstRefreshId = requestIdOf(commandsNamed('get_session_history').single);

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'tool_result',
      'session_id': 'session-1',
      'payload': {
        'session_id': 'session-1',
        'tool': 'read_file',
        'tool_call_id': 'call-2',
        'output': 'ok',
        'status': 'done',
      },
    });
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'request_id': firstRefreshId,
      'payload': {
        'request_id': firstRefreshId,
        'session_id': 'session-1',
        'messages': const [],
        'has_more': false,
        'has_newer': false,
        'pending_permission_request': {
          'session_id': 'session-1',
          'request_id': 'req-open',
          'tool_name': 'read_file',
        },
      },
    });
    await Future<void>.delayed(Duration.zero);
    final retryRefreshId = requestIdOf(commandsNamed('get_session_history').last);
    expect(commandsNamed('get_session_history'), hasLength(2));

    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'tool_result',
      'session_id': 'session-1',
      'payload': {
        'session_id': 'session-1',
        'tool': 'read_file',
        'tool_call_id': 'call-3',
        'output': 'ok',
        'status': 'done',
      },
    });
    socket.eventRouter.routeEvent({
      'device_id': 'agent-1',
      'event': 'session_history',
      'request_id': retryRefreshId,
      'payload': {
        'request_id': retryRefreshId,
        'session_id': 'session-1',
        'messages': const [],
        'has_more': false,
        'has_newer': false,
        'pending_permission_request': {
          'session_id': 'session-1',
          'request_id': 'req-open',
          'tool_name': 'read_file',
        },
      },
    });
    await Future<void>.delayed(Duration.zero);

    expect(commandsNamed('get_session_history'), hasLength(2));
    expect(client.currentPendingSuspendedRequest?.requestId, 'req-open');
  });
}
