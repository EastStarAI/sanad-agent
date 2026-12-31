import 'dart:async';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/conversation_draft.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/stop_draft_recovery.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_tool_runtime_context.dart';

import '../../helpers/fake_conversation_repository.dart';
import '../../helpers/fake_device_preferences_repository.dart';
import '../../helpers/fake_device_repository.dart';
import '../../helpers/fake_socket.dart';

void main() {
  late FakeSanadSocketService socket;
  late FakeDeviceRepository agentRepository;
  late FakeDeviceClientRegistry agentClientRegistry;
  late TestDeviceCubit agentCubit;
  late FakeConversationRepository conversationRepository;
  late ConversationCacheStore conversationCacheStore;
  late ConversationCacheRepository conversationCacheRepository;
  late FakeDevicePreferencesRepository preferencesRepository;
  late DeviceCapabilitiesStore capabilitiesStore;
  late WorkspaceToolRuntimeContext workspaceRuntimeContext;
  late DeviceConfig agent1;
  late DeviceConfig agent2;
  late Session session;
  late Session session2;
  late SessionCubit sessionCubit;
  late SessionMessagesCubit messagesCubit;
  var cacheFlushCalls = 0;
  var failCacheFlush = false;
  Completer<void>? cacheFlushGate;

  Future<void> waitFor(bool Function() condition, {String? reason}) async {
    for (var i = 0; i < 500; i++) {
      if (condition()) return;
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    fail('Timed out waiting${reason == null ? '' : ' for $reason'}');
  }

  setUp(() {
    socket = FakeSanadSocketService();
    socket.setConnected(true);
    agentRepository = FakeDeviceRepository();
    agentClientRegistry = FakeDeviceClientRegistry();
    agentCubit = TestDeviceCubit(
      socketService: socket,
      agentRepository: agentRepository,
      agentClientRegistry: agentClientRegistry,
    );
    conversationRepository = FakeConversationRepository();
    conversationCacheStore = ConversationCacheStore();
    cacheFlushCalls = 0;
    failCacheFlush = false;
    cacheFlushGate = null;
    conversationCacheRepository = ConversationCacheRepository(
      cache: conversationCacheStore,
      transport: conversationRepository,
      flushPersistence: () async {
        cacheFlushCalls++;
        await cacheFlushGate?.future;
        if (failCacheFlush) {
          throw StateError('Simulated cache flush failure');
        }
      },
    );
    preferencesRepository = FakeDevicePreferencesRepository();
    final resolver = createTestResolver(cloudSocket: socket, localSocket: socket);
    capabilitiesStore = DeviceCapabilitiesStore(resolver);
    workspaceRuntimeContext = WorkspaceToolRuntimeContext();

    agent1 = DeviceConfig(id: 'agent-1', name: 'Agent 1', isOnline: true);
    agent2 = DeviceConfig(id: 'agent-2', name: 'Agent 2', isOnline: true);
    agentRepository.seedAgents([agent1, agent2], activeAgentId: agent1.id);

    session = Session(
      id: 'session-1',
      title: 'Session 1',
      deviceId: agent1.id,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    session2 = Session(
      id: 'session-2',
      title: 'Session 2',
      deviceId: agent1.id,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    conversationRepository.seedSessions(agent1, [session, session2]);

    agentCubit.emitState(DeviceActive(activeAgent: agent1, agents: [agent1, agent2]));
    sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      conversationCacheRepository: conversationCacheRepository,
    );
    messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      conversationCacheRepository: conversationCacheRepository,
      preferencesRepository: preferencesRepository,
      capabilitiesStore: capabilitiesStore,
      workspaceRuntimeContext: workspaceRuntimeContext,
    );
  });

  tearDown(() async {
    await messagesCubit.close();
    await sessionCubit.close();
    await agentCubit.close();
    socket.dispose();
  });

  group('SessionMessagesCubit stop recovery acknowledgment', () {
    test('does not leak subscriptions across multiple agent state switches and acknowledges exactly once', () async {
      await sessionCubit.selectSession(session);
      await Future<void>.delayed(Duration.zero);

      // Simulate switching active agents back and forth 10 times
      for (var i = 0; i < 10; i++) {
        agentCubit.emitState(DeviceActive(activeAgent: agent2, agents: [agent1, agent2]));
        await Future<void>.delayed(Duration.zero);
        agentCubit.emitState(DeviceActive(activeAgent: agent1, agents: [agent1, agent2]));
        await Future<void>.delayed(Duration.zero);
      }

      // Mark stop pending in cache with an owner token
      const stopRequestId = 'stop-req-1';
      const ownerToken = 'token-123';
      await conversationCacheRepository.markStopRecoveryPendingAndFlush(
        agent1.id,
        session.id,
        stopRequestId,
        ownerToken: ownerToken,
      );

      // Emit a single stop draft recovery event
      conversationRepository.emitStopRecovery(
        StopDraftRecovery(
          sessionId: session.id,
          stopRequestId: stopRequestId,
          recoveryReason: 'user_stop',
          inputs: const [
            RecoveredInput(
              requestId: 'user-input-1',
              source: 'pending_steer',
              text: 'Recovered draft text',
              receivedAt: null,
            ),
          ],
        ),
      );
      await Future<void>.delayed(Duration.zero);

      // Verification: exactly ONE acknowledgment sent, NOT 11 or 21!
      expect(conversationRepository.acknowledgeStopRecoveryCalls, equals(1));
      expect(conversationRepository.acknowledgedStopRecoveries.length, equals(1));
      expect(conversationRepository.acknowledgedStopRecoveries.first['stopRequestId'], equals(stopRequestId));
      expect(conversationRepository.acknowledgedStopRecoveries.first['recoveryOwnerToken'], equals(ownerToken));
    });

    test('deduplicates duplicate in-flight stop recovery events with same stopRequestId', () async {
      await sessionCubit.selectSession(session);
      await Future<void>.delayed(Duration.zero);

      const stopRequestId = 'stop-req-2';
      const ownerToken = 'token-456';
      await conversationCacheRepository.markStopRecoveryPendingAndFlush(
        agent1.id,
        session.id,
        stopRequestId,
        ownerToken: ownerToken,
      );

      final recovery = StopDraftRecovery(
        sessionId: session.id,
        stopRequestId: stopRequestId,
        recoveryReason: 'user_stop',
        inputs: const [
          RecoveredInput(
            requestId: 'user-input-2',
            source: 'pending_steer',
            text: 'Draft text',
            receivedAt: null,
          ),
        ],
      );

      final gate = Completer<void>();
      conversationRepository.acknowledgeStopRecoveryGate = gate;
      conversationRepository.emitStopRecovery(recovery);
      await waitFor(
        () => conversationRepository.acknowledgeStopRecoveryCalls == 1,
        reason: 'first in-flight owner ack',
      );

      // Emit duplicate events while the first attempt is still in flight.
      conversationRepository.emitStopRecovery(recovery);
      conversationRepository.emitStopRecovery(recovery);
      await Future<void>.delayed(Duration.zero);
      expect(conversationRepository.acknowledgeStopRecoveryCalls, equals(1));

      conversationRepository.acknowledgeStopRecoveryGate = null;
      gate.complete();
      await waitFor(
        () => conversationRepository.acknowledgedStopRecoveries.isNotEmpty,
        reason: 'first owner ack settles',
      );
      expect(conversationRepository.acknowledgeStopRecoveryCalls, equals(1));
    });

    test('acknowledges an owned already-applied user_stop recovery by token and resends on redelivery', () async {
      await sessionCubit.selectSession(session);
      await Future<void>.delayed(Duration.zero);

      const stopRequestId = 'stop-req-3';
      const ownerToken = 'token-789';
      await conversationCacheRepository.markStopRecoveryPendingAndFlush(
        agent1.id,
        session.id,
        stopRequestId,
        ownerToken: ownerToken,
      );

      // Post-flush/pre-ack snapshot: applied once, owner token still persisted.
      await conversationCacheRepository.prependStopRecoveryAndFlush(
        agent1.id,
        session.id,
        stopRequestId: stopRequestId,
        texts: ['Previously applied'],
        requestIds: const [],
      );

      conversationRepository.acknowledgeStopRecoveryCalls = 0;

      final recovery = StopDraftRecovery(
        sessionId: session.id,
        stopRequestId: stopRequestId,
        recoveryReason: 'user_stop',
        inputs: const [
          RecoveredInput(
            requestId: 'user-input-3',
            source: 'pending_steer',
            text: 'Late duplicate draft text',
            receivedAt: null,
          ),
        ],
      );
      conversationRepository.emitStopRecovery(recovery);
      await waitFor(
        () => conversationRepository.acknowledgeStopRecoveryCalls == 1,
        reason: 'owned already-applied user_stop acknowledgment',
      );

      expect(
        conversationCacheRepository.sessionDraft(agent1.id, session.id)!.text,
        'Previously applied',
      );
      expect(
        conversationRepository.acknowledgedStopRecoveries.single['recoveryOwnerToken'],
        ownerToken,
      );

      conversationRepository.emitStopRecovery(recovery);
      await waitFor(
        () => conversationRepository.acknowledgeStopRecoveryCalls == 2,
        reason: 'redelivered owned user_stop acknowledgment',
      );
      expect(conversationRepository.acknowledgedStopRecoveries, hasLength(2));
      expect(
        conversationRepository.acknowledgedStopRecoveries
            .every((entry) => entry['recoveryOwnerToken'] == ownerToken),
        isTrue,
      );
      expect(
        conversationCacheRepository.sessionDraft(agent1.id, session.id)!.text,
        'Previously applied',
      );
      expect(
        conversationCacheRepository.sessionDraft(agent1.id, session.id)!
            .stopRecoveryOwnerTokens[stopRequestId],
        ownerToken,
      );
    });
  });

  group('SessionMessagesCubit pending steer delete recovery', () {
    test('cancelPendingSteer persists its recovery marker before sending the command', () async {
      await sessionCubit.selectSession(session);
      await Future<void>.delayed(Duration.zero);

      Map<String, String?>? sentRequest;
      var markerAtSend = false;
      var flushesAtSend = 0;
      conversationRepository.beforeCancelPendingSteer = (request) async {
        sentRequest = request;
        final draft = conversationCacheRepository.sessionDraft(agent1.id, session.id);
        final commandId = request['command_request_id'];
        final ownerToken = request['recovery_owner_token'];
        markerAtSend =
            commandId != null &&
            ownerToken != null &&
            draft?.pendingStopRecoveryIds.contains(commandId) == true &&
            draft?.stopRecoveryOwnerTokens[commandId] == ownerToken;
        flushesAtSend = cacheFlushCalls;
      };
      final flushesBefore = cacheFlushCalls;

      await messagesCubit.cancelPendingSteer(requestId: 'steer-1');

      expect(sentRequest, isNotNull);
      final request = sentRequest!;
      expect(request['request_id'], 'steer-1');
      expect(request['session_id'], session.id);
      expect(request['command_request_id'], isNotNull);
      expect(request['command_request_id'], isNotEmpty);
      expect(request['recovery_owner_token'], isNotNull);
      expect(request['recovery_owner_token'], isNotEmpty);
      expect(request['command_request_id'], isNot(request['recovery_owner_token']));
      expect(markerAtSend, isTrue);
      expect(flushesAtSend, greaterThan(flushesBefore));
      expect(messagesCubit.state.pendingSteerCancellationRequestIds, contains('steer-1'));
    });

    test('disconnected pending delete clears the persisted owner marker and intent', () async {
      await sessionCubit.selectSession(session);
      await Future<void>.delayed(Duration.zero);
      conversationRepository.cancelPendingSteerDisconnected = true;

      await messagesCubit.cancelPendingSteer(requestId: 'steer-disconnected');

      final draft = conversationCacheRepository.sessionDraft(agent1.id, session.id);
      expect(draft?.pendingStopRecoveryIds ?? const <String>{}, isEmpty);
      expect(draft?.stopRecoveryOwnerTokens ?? const <String, String>{}, isEmpty);
      expect(messagesCubit.state.pendingSteerCancellationRequestIds, isNot(contains('steer-disconnected')));
    });

    test('deleteQueuedMessage persists its recovery marker before sending and ignores a second click', () async {
      await sessionCubit.selectSession(session);
      await Future<void>.delayed(Duration.zero);

      final gate = Completer<void>();
      Map<String, String?>? sentRequest;
      var markerAtSend = false;
      conversationRepository.beforeDeleteQueuedMessage = (request) async {
        sentRequest = request;
        final draft = conversationCacheRepository.sessionDraft(agent1.id, session.id);
        final commandId = request['command_request_id'];
        final ownerToken = request['recovery_owner_token'];
        markerAtSend =
            commandId != null &&
            ownerToken != null &&
            draft?.pendingStopRecoveryIds.contains(commandId) == true &&
            draft?.stopRecoveryOwnerTokens[commandId] == ownerToken;
        await gate.future;
      };

      final flush = cacheFlushGate = Completer<void>();
      final first = messagesCubit.deleteQueuedMessage(requestId: 'queued-1');
      final second = messagesCubit.deleteQueuedMessage(requestId: 'queued-1');
      expect(conversationRepository.deleteQueuedMessageRequests, isEmpty);
      flush.complete();
      await waitFor(() => sentRequest != null, reason: 'queued delete sent');
      gate.complete();
      await Future.wait([first, second]);
      expect(conversationRepository.deleteQueuedMessageRequests, hasLength(1));

      expect(sentRequest, isNotNull);
      final request = sentRequest!;
      expect(request['request_id'], 'queued-1');
      expect(request['session_id'], session.id);
      expect(request['command_request_id'], isNotNull);
      expect(request['command_request_id'], isNotEmpty);
      expect(request['recovery_owner_token'], isNotNull);
      expect(request['recovery_owner_token'], isNotEmpty);
      expect(request['command_request_id'], isNot(request['recovery_owner_token']));
      expect(markerAtSend, isTrue);
      expect(messagesCubit.state.queuedMutationRequestIds, contains('queued-1'));
    });

    test('disconnected queued delete clears the persisted owner marker and intent', () async {
      await sessionCubit.selectSession(session);
      await Future<void>.delayed(Duration.zero);
      conversationRepository.deleteQueuedMessageDisconnected = true;

      await messagesCubit.deleteQueuedMessage(requestId: 'queued-disconnected');

      expect(
        conversationRepository.deleteQueuedMessageRequests.single['recovery_owner_token'],
        isNotNull,
      );
      final draft = conversationCacheRepository.sessionDraft(agent1.id, session.id);
      expect(draft?.pendingStopRecoveryIds ?? const <String>{}, isEmpty);
      expect(draft?.stopRecoveryOwnerTokens ?? const <String, String>{}, isEmpty);
      expect(messagesCubit.state.queuedMutationRequestIds, isNot(contains('queued-disconnected')));
    });

    test('recovery merges with the current editor text before acknowledging', () async {
      await sessionCubit.selectSession(session);
      await Future<void>.delayed(Duration.zero);
      conversationCacheRepository.setSessionDraft(
        agent1.id,
        session.id,
        ConversationDraft.empty().copyWith(text: 'saved words'),
      );
      const stopRequestId = 'editor-merge-cmd';
      const ownerToken = 'editor-merge-owner';
      await conversationCacheRepository.markStopRecoveryPendingAndFlush(
        agent1.id,
        session.id,
        stopRequestId,
        ownerToken: ownerToken,
      );

      String? appliedText;
      var acksAtApply = -1;
      messagesCubit.interventionCoordinator.registerStopRecoveryEditor(
        currentText: (sessionId) => sessionId == session.id ? 'saved words typed just now' : null,
        applyText: (sessionId, text) {
          appliedText = text;
          acksAtApply = conversationRepository.acknowledgeStopRecoveryCalls;
        },
      );
      final recovery = StopDraftRecovery(
        sessionId: session.id,
        stopRequestId: stopRequestId,
        recoveryReason: 'pending_delete',
        inputs: const [
          RecoveredInput(
            requestId: 'req-queued-merge',
            source: 'queued',
            text: 'recovered queued words',
            receivedAt: null,
          ),
        ],
      );
      conversationRepository.emitStopRecovery(recovery);
      await waitFor(
        () => conversationRepository.acknowledgeStopRecoveryCalls == 1,
        reason: 'editor-merged recovery acknowledged',
      );

      final draft = conversationCacheRepository.sessionDraft(agent1.id, session.id)!;
      expect(draft.text, 'recovered queued words\nsaved words typed just now');
      expect(appliedText, draft.text);
      expect(acksAtApply, 0, reason: 'the merge reached the editor before any acknowledgment');
      expect(draft.stopRecoveryOwnerTokens[stopRequestId], ownerToken);
      expect(draft.appliedStopRecoveryIds, contains(stopRequestId));

      // A redelivery while retained re-acknowledges but prepends nothing again.
      conversationRepository.emitStopRecovery(recovery);
      await waitFor(
        () => conversationRepository.acknowledgeStopRecoveryCalls == 2,
        reason: 'redelivered editor-merged recovery re-acknowledged',
      );
      expect(
        conversationCacheRepository.sessionDraft(agent1.id, session.id)!.text,
        'recovered queued words\nsaved words typed just now',
      );
    });

    test('pending_delete recovery prepends deleted text once, acknowledges by token, and re-acks redelivery', () async {
      await sessionCubit.selectSession(session);
      await Future<void>.delayed(Duration.zero);
      conversationCacheRepository.setSessionDraft(
        agent1.id,
        session.id,
        ConversationDraft.empty().copyWith(text: 'E'),
      );
      const stopRequestId = 'delete-cmd-1';
      const ownerToken = 'delete-owner-1';
      await conversationCacheRepository.markStopRecoveryPendingAndFlush(
        agent1.id,
        session.id,
        stopRequestId,
        ownerToken: ownerToken,
      );

      final recovery = StopDraftRecovery(
        sessionId: session.id,
        stopRequestId: stopRequestId,
        recoveryReason: 'pending_delete',
        inputs: const [
          RecoveredInput(
            requestId: 'steer-1',
            source: 'pending_steer',
            text: 'U1',
            receivedAt: null,
          ),
        ],
      );
      conversationRepository.emitStopRecovery(recovery);
      await waitFor(
        () => conversationRepository.acknowledgeStopRecoveryCalls == 1,
        reason: 'pending delete recovery acknowledgment',
      );

      final draft = conversationCacheRepository.sessionDraft(agent1.id, session.id)!;
      expect(draft.text, 'U1\nE');
      expect(draft.appliedStopRecoveryIds, contains(stopRequestId));
      expect(draft.stopRecoveryOwnerTokens[stopRequestId], ownerToken);
      expect(conversationRepository.acknowledgedStopRecoveries.single, {
        'sessionId': session.id,
        'stopRequestId': stopRequestId,
        'claimantId': null,
        'recoveryOwnerToken': ownerToken,
      });

      conversationRepository.emitStopRecovery(recovery);
      await waitFor(
        () => conversationRepository.acknowledgeStopRecoveryCalls == 2,
        reason: 'redelivered pending_delete acknowledgment',
      );
      expect(
        conversationCacheRepository.sessionDraft(agent1.id, session.id)!.text,
        'U1\nE',
      );
      expect('U1'.allMatches(draft.text).length, 1);
    });

    test('pending_delete recovery ignores an outcome this client does not own', () async {
      await sessionCubit.selectSession(session);
      await Future<void>.delayed(Duration.zero);
      conversationCacheRepository.setSessionDraft(
        agent1.id,
        session.id,
        ConversationDraft.empty().copyWith(text: 'E'),
      );
      await conversationCacheRepository.markStopRecoveryPendingAndFlush(
        agent1.id,
        session.id,
        'another-command',
        ownerToken: 'another-owner',
      );

      conversationRepository.emitStopRecovery(
        const StopDraftRecovery(
          sessionId: 'session-1',
          stopRequestId: 'foreign-delete-cmd',
          recoveryReason: 'pending_delete',
          inputs: [
            RecoveredInput(
              requestId: 'steer-1',
              source: 'pending_steer',
              text: 'Foreign text',
              receivedAt: null,
            ),
          ],
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(
        conversationCacheRepository.sessionDraft(agent1.id, session.id)!.text,
        'E',
      );
      expect(conversationRepository.acknowledgeStopRecoveryCalls, 0);
    });

    test('pending_delete recovery updates its target draft while another conversation is selected', () async {
      await sessionCubit.selectSession(session2);
      await Future<void>.delayed(Duration.zero);
      conversationCacheRepository.setSessionDraft(
        agent1.id,
        session2.id,
        ConversationDraft.empty().copyWith(text: 'current conversation draft'),
      );
      conversationCacheRepository.setSessionDraft(
        agent1.id,
        session.id,
        ConversationDraft.empty().copyWith(text: 'E'),
      );
      const stopRequestId = 'delete-cmd-background';
      const ownerToken = 'delete-owner-background';
      await conversationCacheRepository.markStopRecoveryPendingAndFlush(
        agent1.id,
        session.id,
        stopRequestId,
        ownerToken: ownerToken,
      );

      conversationRepository.emitStopRecovery(
        StopDraftRecovery(
          sessionId: session.id,
          stopRequestId: stopRequestId,
          recoveryReason: 'pending_delete',
          inputs: const [
            RecoveredInput(
              requestId: 'steer-bg',
              source: 'pending_steer',
              text: 'U1',
              receivedAt: null,
            ),
          ],
        ),
      );
      await waitFor(
        () => conversationRepository.acknowledgeStopRecoveryCalls == 1,
        reason: 'background pending delete acknowledgment',
      );

      expect(
        conversationCacheRepository.sessionDraft(agent1.id, session.id)!.text,
        'U1\nE',
      );
      expect(
        conversationCacheRepository.sessionDraft(agent1.id, session2.id)!.text,
        'current conversation draft',
      );
      expect(messagesCubit.state.activeSessionId, session2.id);
      expect(conversationRepository.acknowledgedStopRecoveries.single['sessionId'], session.id);
      expect(conversationRepository.acknowledgedStopRecoveries.single['recoveryOwnerToken'], ownerToken);
    });

    test('pending_delete recovery applies while no conversation is selected', () async {
      conversationCacheRepository.setSessionDraft(
        agent1.id,
        session.id,
        ConversationDraft.empty().copyWith(text: 'E'),
      );
      await conversationCacheRepository.markStopRecoveryPendingAndFlush(
        agent1.id,
        session.id,
        'delete-cmd-none',
        ownerToken: 'delete-owner-none',
      );

      conversationRepository.emitStopRecovery(
        const StopDraftRecovery(
          sessionId: 'session-1',
          stopRequestId: 'delete-cmd-none',
          recoveryReason: 'pending_delete',
          inputs: [
            RecoveredInput(
              requestId: 'steer-none',
              source: 'pending_steer',
              text: 'U1',
              receivedAt: null,
            ),
          ],
        ),
      );
      await waitFor(
        () => conversationRepository.acknowledgeStopRecoveryCalls == 1,
        reason: 'no-selection pending delete acknowledgment',
      );

      expect(
        conversationCacheRepository.sessionDraft(agent1.id, session.id)!.text,
        'U1\nE',
      );
      expect(messagesCubit.state.activeSessionId, isNull);
      expect(conversationRepository.acknowledgedStopRecoveries.single['recoveryOwnerToken'], 'delete-owner-none');
    });

    test('restart before opening restores a persisted pending delete exactly once on history load', () async {
      conversationCacheRepository.setSessionDraft(
        agent1.id,
        session.id,
        ConversationDraft.empty().copyWith(text: 'E'),
      );
      const stopRequestId = 'delete-cmd-restart';
      const ownerToken = 'delete-owner-restart';
      await conversationCacheRepository.markStopRecoveryPendingAndFlush(
        agent1.id,
        session.id,
        stopRequestId,
        ownerToken: ownerToken,
      );

      await messagesCubit.close();
      await sessionCubit.close();
      sessionCubit = SessionCubit(
        agentCubit: agentCubit,
        socketService: socket,
        conversationRepository: conversationRepository,
        conversationCacheRepository: conversationCacheRepository,
      );
      messagesCubit = SessionMessagesCubit(
        agentCubit: agentCubit,
        sessionCubit: sessionCubit,
        conversationRepository: conversationRepository,
        conversationCacheRepository: conversationCacheRepository,
        preferencesRepository: preferencesRepository,
        capabilitiesStore: capabilitiesStore,
        workspaceRuntimeContext: workspaceRuntimeContext,
      );
      var deliveredRecovery = false;
      conversationRepository.onLoadSessionHistory = (agent, sessionId) async {
        if (sessionId == session.id && !deliveredRecovery) {
          deliveredRecovery = true;
          conversationRepository.emitStopRecovery(
            StopDraftRecovery(
              sessionId: session.id,
              stopRequestId: stopRequestId,
              recoveryReason: 'pending_delete',
              inputs: const [
                RecoveredInput(
                  requestId: 'steer-restart',
                  source: 'pending_steer',
                  text: 'U1',
                  receivedAt: null,
                ),
              ],
            ),
          );
        }
      };

      await sessionCubit.selectSession(session);
      await waitFor(
        () => conversationRepository.acknowledgeStopRecoveryCalls == 1,
        reason: 'restart history pending delete acknowledgment',
      );
      expect(
        conversationCacheRepository.sessionDraft(agent1.id, session.id)!.text,
        'U1\nE',
      );
      expect(conversationRepository.acknowledgedStopRecoveries.single['recoveryOwnerToken'], ownerToken);

      await sessionCubit.selectSession(session2);
      await sessionCubit.selectSession(session);
      await waitFor(
        () => conversationRepository.loadedHistorySessionIds.where((id) => id == session.id).length >= 2,
        reason: 'second history load after reopen',
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        conversationCacheRepository.sessionDraft(agent1.id, session.id)!.text,
        'U1\nE',
      );
      expect(conversationRepository.acknowledgeStopRecoveryCalls, 1);
    });

    test('reconstructed Client retries owner ack from post-flush pre-ack snapshot without a second prepend', () async {
      conversationCacheRepository.setSessionDraft(
        agent1.id,
        session.id,
        ConversationDraft.empty().copyWith(text: 'E'),
      );
      const stopRequestId = 'delete-cmd-post-flush';
      const ownerToken = 'delete-owner-post-flush';
      await conversationCacheRepository.markStopRecoveryPendingAndFlush(
        agent1.id,
        session.id,
        stopRequestId,
        ownerToken: ownerToken,
      );
      await conversationCacheRepository.prependStopRecoveryAndFlush(
        agent1.id,
        session.id,
        stopRequestId: stopRequestId,
        texts: const ['U1'],
        requestIds: const [],
      );
      final snapshot = conversationCacheRepository.sessionDraft(agent1.id, session.id)!;
      expect(snapshot.text, 'U1\nE');
      expect(snapshot.appliedStopRecoveryIds, contains(stopRequestId));
      expect(snapshot.stopRecoveryOwnerTokens[stopRequestId], ownerToken);

      await messagesCubit.close();
      await sessionCubit.close();
      sessionCubit = SessionCubit(
        agentCubit: agentCubit,
        socketService: socket,
        conversationRepository: conversationRepository,
        conversationCacheRepository: conversationCacheRepository,
      );
      messagesCubit = SessionMessagesCubit(
        agentCubit: agentCubit,
        sessionCubit: sessionCubit,
        conversationRepository: conversationRepository,
        conversationCacheRepository: conversationCacheRepository,
        preferencesRepository: preferencesRepository,
        capabilitiesStore: capabilitiesStore,
        workspaceRuntimeContext: workspaceRuntimeContext,
      );
      var deliveredRecovery = false;
      conversationRepository.onLoadSessionHistory = (agent, sessionId) async {
        if (sessionId != session.id || deliveredRecovery) return;
        deliveredRecovery = true;
        conversationRepository.emitStopRecovery(
          StopDraftRecovery(
            sessionId: session.id,
            stopRequestId: stopRequestId,
            recoveryReason: 'pending_delete',
            inputs: const [
              RecoveredInput(
                requestId: 'steer-post-flush',
                source: 'pending_steer',
                text: 'U1',
                receivedAt: null,
              ),
            ],
          ),
        );
      };

      await sessionCubit.selectSession(session);
      for (
        var i = 0;
        i < 250 && conversationRepository.acknowledgeStopRecoveryCalls == 0;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }

      expect(conversationRepository.acknowledgeStopRecoveryCalls, 1);
      expect(
        conversationCacheRepository.sessionDraft(agent1.id, session.id)!.text,
        'U1\nE',
      );
      expect(conversationRepository.acknowledgedStopRecoveries.single['recoveryOwnerToken'], ownerToken);
      expect(
        conversationCacheRepository.sessionDraft(agent1.id, session.id)!
            .stopRecoveryOwnerTokens[stopRequestId],
        ownerToken,
      );

      conversationRepository.emitStopRecovery(
        StopDraftRecovery(
          sessionId: session.id,
          stopRequestId: stopRequestId,
          recoveryReason: 'pending_delete',
          inputs: const [
            RecoveredInput(
              requestId: 'steer-post-flush',
              source: 'pending_steer',
              text: 'U1',
              receivedAt: null,
            ),
          ],
        ),
      );
      await waitFor(
        () => conversationRepository.acknowledgeStopRecoveryCalls == 2,
        reason: 'reconstructed Client redelivery acknowledgment',
      );
      expect(
        conversationCacheRepository.sessionDraft(agent1.id, session.id)!.text,
        'U1\nE',
      );
      expect('U1'.allMatches('U1\nE').length, 1);
    });

    test('unsuccessful owner ack retains token and releases the in-flight guard for redelivery', () async {
      await sessionCubit.selectSession(session);
      await Future<void>.delayed(Duration.zero);
      conversationCacheRepository.setSessionDraft(
        agent1.id,
        session.id,
        ConversationDraft.empty().copyWith(text: 'E'),
      );
      const stopRequestId = 'delete-cmd-failed-ack';
      const ownerToken = 'delete-owner-failed-ack';
      await conversationCacheRepository.markStopRecoveryPendingAndFlush(
        agent1.id,
        session.id,
        stopRequestId,
        ownerToken: ownerToken,
      );
      conversationRepository.acknowledgeStopRecoverySucceeds = false;
      final recovery = StopDraftRecovery(
        sessionId: session.id,
        stopRequestId: stopRequestId,
        recoveryReason: 'pending_delete',
        inputs: const [
          RecoveredInput(
            requestId: 'steer-failed-ack',
            source: 'pending_steer',
            text: 'U1',
            receivedAt: null,
          ),
        ],
      );

      conversationRepository.emitStopRecovery(recovery);
      await waitFor(
        () => conversationRepository.acknowledgeStopRecoveryCalls == 1,
        reason: 'first unsuccessful owner ack attempt',
      );
      var draft = conversationCacheRepository.sessionDraft(agent1.id, session.id)!;
      expect(draft.text, 'U1\nE');
      expect(draft.stopRecoveryOwnerTokens[stopRequestId], ownerToken);
      expect(conversationRepository.acknowledgedStopRecoveries, isEmpty);

      conversationRepository.acknowledgeStopRecoverySucceeds = true;
      conversationRepository.emitStopRecovery(recovery);
      await waitFor(
        () => conversationRepository.acknowledgeStopRecoveryCalls == 2,
        reason: 'retry after in-flight guard release',
      );

      draft = conversationCacheRepository.sessionDraft(agent1.id, session.id)!;
      expect(draft.text, 'U1\nE');
      expect(conversationRepository.acknowledgedStopRecoveries.single['recoveryOwnerToken'], ownerToken);
      expect(draft.stopRecoveryOwnerTokens[stopRequestId], ownerToken);
    });

    test('redelivered pending_delete outcome after local ack dispatch re-sends owner ack', () async {
      await sessionCubit.selectSession(session);
      await Future<void>.delayed(Duration.zero);
      conversationCacheRepository.setSessionDraft(
        agent1.id,
        session.id,
        ConversationDraft.empty().copyWith(text: 'E'),
      );
      const stopRequestId = 'delete-cmd-uncommitted-ack';
      const ownerToken = 'delete-owner-uncommitted-ack';
      await conversationCacheRepository.markStopRecoveryPendingAndFlush(
        agent1.id,
        session.id,
        stopRequestId,
        ownerToken: ownerToken,
      );
      final recovery = StopDraftRecovery(
        sessionId: session.id,
        stopRequestId: stopRequestId,
        recoveryReason: 'pending_delete',
        inputs: const [
          RecoveredInput(
            requestId: 'steer-uncommitted-ack',
            source: 'pending_steer',
            text: 'U1',
            receivedAt: null,
          ),
        ],
      );

      conversationRepository.emitStopRecovery(recovery);
      await waitFor(
        () => conversationRepository.acknowledgeStopRecoveryCalls == 1,
        reason: 'local owner ack dispatch',
      );

      conversationRepository.emitStopRecovery(recovery);
      for (
        var i = 0;
        i < 125 && conversationRepository.acknowledgeStopRecoveryCalls < 2;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }

      expect(conversationRepository.acknowledgeStopRecoveryCalls, 2);
      expect(conversationRepository.acknowledgedStopRecoveries, hasLength(2));
      expect(
        conversationRepository.acknowledgedStopRecoveries
            .every((entry) => entry['recoveryOwnerToken'] == ownerToken),
        isTrue,
      );
      final draft = conversationCacheRepository.sessionDraft(agent1.id, session.id)!;
      expect(draft.text, 'U1\nE');
      expect('U1'.allMatches(draft.text).length, 1);
      expect(draft.stopRecoveryOwnerTokens[stopRequestId], ownerToken);
    });

    test('failed draft flush blocks ack and redelivery flushes before acking once', () async {
      await sessionCubit.selectSession(session);
      await Future<void>.delayed(Duration.zero);
      conversationCacheRepository.setSessionDraft(
        agent1.id,
        session.id,
        ConversationDraft.empty().copyWith(text: 'E'),
      );
      const stopRequestId = 'delete-cmd-failed-flush';
      const ownerToken = 'delete-owner-failed-flush';
      await conversationCacheRepository.markStopRecoveryPendingAndFlush(
        agent1.id,
        session.id,
        stopRequestId,
        ownerToken: ownerToken,
      );
      failCacheFlush = true;
      final recovery = StopDraftRecovery(
        sessionId: session.id,
        stopRequestId: stopRequestId,
        recoveryReason: 'pending_delete',
        inputs: const [
          RecoveredInput(
            requestId: 'steer-failed-flush',
            source: 'pending_steer',
            text: 'U1',
            receivedAt: null,
          ),
        ],
      );

      conversationRepository.emitStopRecovery(recovery);
      await waitFor(
        () => cacheFlushCalls >= 2,
        reason: 'first failed draft flush',
      );
      expect(conversationRepository.acknowledgeStopRecoveryCalls, 0);
      expect(
        conversationCacheRepository.sessionDraft(agent1.id, session.id)!.text,
        'U1\nE',
      );

      conversationRepository.emitStopRecovery(recovery);
      for (
        var i = 0;
        i < 125 &&
            conversationRepository.acknowledgeStopRecoveryCalls == 0 &&
            cacheFlushCalls < 3;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      expect(conversationRepository.acknowledgeStopRecoveryCalls, 0);

      failCacheFlush = false;
      conversationRepository.emitStopRecovery(recovery);
      await waitFor(
        () => conversationRepository.acknowledgeStopRecoveryCalls == 1,
        reason: 'owner ack after successful redelivery flush',
      );

      expect(cacheFlushCalls, greaterThanOrEqualTo(4));
      final draft = conversationCacheRepository.sessionDraft(agent1.id, session.id)!;
      expect(draft.text, 'U1\nE');
      expect('U1'.allMatches(draft.text).length, 1);
      expect(draft.appliedStopRecoveryIds, contains(stopRequestId));
      expect(conversationRepository.acknowledgedStopRecoveries.single['recoveryOwnerToken'], ownerToken);
    });

    test('authoritative history absence clears the retained owner token and stops redelivery acks', () async {
      await sessionCubit.selectSession(session);
      await Future<void>.delayed(Duration.zero);
      conversationCacheRepository.setSessionDraft(
        agent1.id,
        session.id,
        ConversationDraft.empty().copyWith(text: 'E'),
      );
      const stopRequestId = 'delete-cmd-authoritative-clear';
      const ownerToken = 'delete-owner-authoritative-clear';
      await conversationCacheRepository.markStopRecoveryPendingAndFlush(
        agent1.id,
        session.id,
        stopRequestId,
        ownerToken: ownerToken,
      );
      final recovery = StopDraftRecovery(
        sessionId: session.id,
        stopRequestId: stopRequestId,
        recoveryReason: 'pending_delete',
        inputs: const [
          RecoveredInput(
            requestId: 'steer-authoritative-clear',
            source: 'pending_steer',
            text: 'U1',
            receivedAt: null,
          ),
        ],
      );
      conversationRepository.emitStopRecovery(recovery);
      await waitFor(
        () => conversationRepository.acknowledgeStopRecoveryCalls == 1,
        reason: 'initial owner ack dispatch',
      );

      conversationRepository.emitStopRecoveryHistory(
        session.id,
        stopRequestId: stopRequestId,
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        conversationCacheRepository.sessionDraft(agent1.id, session.id)!
            .stopRecoveryOwnerTokens[stopRequestId],
        ownerToken,
      );

      conversationRepository.emitStopRecoveryHistory(session.id);
      await waitFor(
        () => !conversationCacheRepository
            .sessionDraft(agent1.id, session.id)!
            .stopRecoveryOwnerTokens
            .containsKey(stopRequestId),
        reason: 'authoritative history clears owner token',
      );
      expect(
        conversationCacheRepository.sessionDraft(agent1.id, session.id)!.text,
        'U1\nE',
      );

      conversationRepository.emitStopRecovery(recovery);
      await Future<void>.delayed(Duration.zero);
      expect(conversationRepository.acknowledgeStopRecoveryCalls, 1);
      expect(
        conversationCacheRepository.sessionDraft(agent1.id, session.id)!.text,
        'U1\nE',
      );
    });

    test('overlapping outcomes retain older applied tokens until authoritative history is empty', () async {
      await sessionCubit.selectSession(session);
      await Future<void>.delayed(Duration.zero);
      conversationCacheRepository.setSessionDraft(
        agent1.id,
        session.id,
        ConversationDraft.empty().copyWith(text: 'E'),
      );
      const stopRequestIdA = 'delete-cmd-overlap-a';
      const ownerTokenA = 'delete-owner-overlap-a';
      const stopRequestIdB = 'delete-cmd-overlap-b';
      const ownerTokenB = 'delete-owner-overlap-b';
      await conversationCacheRepository.markStopRecoveryPendingAndFlush(
        agent1.id,
        session.id,
        stopRequestIdA,
        ownerToken: ownerTokenA,
      );
      await conversationCacheRepository.markStopRecoveryPendingAndFlush(
        agent1.id,
        session.id,
        stopRequestIdB,
        ownerToken: ownerTokenB,
      );
      final recoveryA = StopDraftRecovery(
        sessionId: session.id,
        stopRequestId: stopRequestIdA,
        recoveryReason: 'pending_delete',
        inputs: const [
          RecoveredInput(
            requestId: 'steer-overlap-a',
            source: 'pending_steer',
            text: 'U1',
            receivedAt: null,
          ),
        ],
      );
      final recoveryB = StopDraftRecovery(
        sessionId: session.id,
        stopRequestId: stopRequestIdB,
        recoveryReason: 'pending_delete',
        inputs: const [
          RecoveredInput(
            requestId: 'steer-overlap-b',
            source: 'pending_steer',
            text: 'U2',
            receivedAt: null,
          ),
        ],
      );
      conversationRepository.emitStopRecovery(recoveryA);
      await waitFor(
        () => conversationRepository.acknowledgeStopRecoveryCalls == 1,
        reason: 'A local owner ack dispatch',
      );
      conversationRepository.emitStopRecovery(recoveryB);
      await waitFor(
        () => conversationRepository.acknowledgeStopRecoveryCalls == 2,
        reason: 'B local owner ack dispatch',
      );

      conversationRepository.emitStopRecoveryHistory(
        session.id,
        stopRequestId: stopRequestIdB,
      );
      await Future<void>.delayed(Duration.zero);
      var draft = conversationCacheRepository.sessionDraft(agent1.id, session.id)!;
      expect(draft.stopRecoveryOwnerTokens[stopRequestIdA], ownerTokenA);
      expect(draft.stopRecoveryOwnerTokens[stopRequestIdB], ownerTokenB);

      conversationRepository.emitStopRecoveryHistory(
        session.id,
        stopRequestId: stopRequestIdA,
      );
      await Future<void>.delayed(Duration.zero);
      conversationRepository.emitStopRecovery(recoveryA);
      await waitFor(
        () => conversationRepository.acknowledgeStopRecoveryCalls == 3,
        reason: 'retry of A with its original owner token',
      );
      draft = conversationCacheRepository.sessionDraft(agent1.id, session.id)!;
      expect(conversationRepository.acknowledgedStopRecoveries.last['stopRequestId'], stopRequestIdA);
      expect(
        conversationRepository.acknowledgedStopRecoveries.last['recoveryOwnerToken'],
        ownerTokenA,
      );
      expect(draft.stopRecoveryOwnerTokens[stopRequestIdA], ownerTokenA);
      expect(draft.stopRecoveryOwnerTokens[stopRequestIdB], ownerTokenB);
      expect(draft.text, 'U2\nU1\nE');
      expect(
        draft.appliedStopRecoveryIds,
        containsAll([stopRequestIdA, stopRequestIdB]),
      );

      conversationRepository.emitStopRecoveryHistory(session.id);
      await waitFor(
        () {
          final remaining = conversationCacheRepository
              .sessionDraft(agent1.id, session.id)!
              .stopRecoveryOwnerTokens;
          return !remaining.containsKey(stopRequestIdA) &&
              !remaining.containsKey(stopRequestIdB);
        },
        reason: 'empty authoritative history clears retained tokens',
      );
      draft = conversationCacheRepository.sessionDraft(agent1.id, session.id)!;
      expect(draft.stopRecoveryOwnerTokens, isEmpty);
      expect(conversationRepository.acknowledgeStopRecoveryCalls, 3);
    });

    test('pending_delete recovery hands its staged file to the composer scope once', () async {
      final bytes = Uint8List.fromList([1, 2, 3]);
      final loader = _FakeAttachmentMediaLoader()
        ..bytesByMediaId['media-1'] = bytes;
      final inputCubit = ConversationInputCubit(
        messagesCubit: messagesCubit,
        attachmentMediaLoaderFor: (_) => loader,
      );
      addTearDown(inputCubit.close);
      socket.autoCapabilitiesPayload = const {
        'supports_attachments': true,
      };
      await capabilitiesStore.ensureFreshForAgent(agent1, force: true);
      await sessionCubit.selectSession(session);
      await Future<void>.delayed(Duration.zero);
      const commandRequestId = 'delete-cmd-files';
      const ownerToken = 'owner-token-files';
      await conversationCacheRepository.markStopRecoveryPendingAndFlush(
        agent1.id,
        session.id,
        commandRequestId,
        ownerToken: ownerToken,
      );
      final recovery = StopDraftRecovery.fromJson({
        'session_id': session.id,
        'stop_request_id': commandRequestId,
        'recovery_reason': 'pending_delete',
        'items': [
          {
            'request_id': 'steer-1',
            'source': 'pending_steer',
            'text': 'Steer with files',
            'received_at': '2026-12-17T10:00:00.000Z',
            'attachments': [
              {
                'attachment_id': 'attachment-1',
                'safe_name': 'photo.png',
                'mime_type': 'image/png',
                'kind': 'image',
                'byte_size': bytes.length,
                'media_id': 'media-1',
                'sha256': sha256.convert(bytes).toString(),
              },
            ],
          },
        ],
      });
      conversationRepository.emitStopRecovery(recovery);
      final scope = ConversationInputCubit.draftScopeKey(deviceId: agent1.id, sessionId: session.id);
      await waitFor(
        () => inputCubit.scopedDraftAttachments(scope).any((attachment) => attachment.status == DraftAttachmentStatus.ready),
        reason: 'the recovered file reaches the draft scope',
      );
      final restored = inputCubit.scopedDraftAttachments(scope).single;
      expect(restored.name, 'photo.png');
      expect(restored.status, DraftAttachmentStatus.ready);
      expect(restored.bytes, bytes);

      conversationRepository.emitStopRecovery(recovery);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(inputCubit.scopedDraftAttachments(scope), hasLength(1));
    });

    test('user_stop recovery hands its staged file to the composer scope once', () async {
      final bytes = Uint8List.fromList([4, 5, 6]);
      final loader = _FakeAttachmentMediaLoader()
        ..bytesByMediaId['media-stop-1'] = bytes;
      final inputCubit = ConversationInputCubit(
        messagesCubit: messagesCubit,
        attachmentMediaLoaderFor: (_) => loader,
      );
      addTearDown(inputCubit.close);
      socket.autoCapabilitiesPayload = const {
        'supports_attachments': true,
      };
      await capabilitiesStore.ensureFreshForAgent(agent1, force: true);
      await sessionCubit.selectSession(session);
      await Future<void>.delayed(Duration.zero);
      const stopRequestId = 'stop-cmd-files';
      const ownerToken = 'stop-owner-files';
      await conversationCacheRepository.markStopRecoveryPendingAndFlush(
        agent1.id,
        session.id,
        stopRequestId,
        ownerToken: ownerToken,
      );
      final recovery = StopDraftRecovery.fromJson({
        'session_id': session.id,
        'stop_request_id': stopRequestId,
        'recovery_reason': 'user_stop',
        'items': [
          {
            'request_id': 'steer-stop-1',
            'source': 'pending_steer',
            'text': 'Stopped with files',
            'received_at': '2026-12-17T10:00:00.000Z',
            'attachments': [
              {
                'attachment_id': 'attachment-stop-1',
                'safe_name': 'notes.pdf',
                'mime_type': 'application/pdf',
                'kind': 'file',
                'byte_size': bytes.length,
                'media_id': 'media-stop-1',
                'sha256': sha256.convert(bytes).toString(),
              },
            ],
          },
        ],
      });
      conversationRepository.emitStopRecovery(recovery);
      final scope = ConversationInputCubit.draftScopeKey(deviceId: agent1.id, sessionId: session.id);
      await waitFor(
        () => inputCubit.scopedDraftAttachments(scope).any((attachment) => attachment.status == DraftAttachmentStatus.ready),
        reason: 'the user_stop recovered file reaches the draft scope',
      );
      final restored = inputCubit.scopedDraftAttachments(scope).single;
      expect(restored.name, 'notes.pdf');
      expect(restored.status, DraftAttachmentStatus.ready);
      expect(restored.bytes, bytes);
      await waitFor(
        () => conversationRepository.acknowledgeStopRecoveryCalls == 1,
        reason: 'user_stop acknowledgment',
      );
      expect(conversationRepository.acknowledgedStopRecoveries.single, {
        'sessionId': session.id,
        'stopRequestId': stopRequestId,
        'claimantId': null,
        'recoveryOwnerToken': ownerToken,
      });
      expect(
        conversationCacheRepository.sessionDraft(agent1.id, session.id)!.text,
        'Stopped with files',
      );

      conversationRepository.emitStopRecovery(recovery);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(inputCubit.scopedDraftAttachments(scope), hasLength(1));
    });
  });
}

class _FakeAttachmentMediaLoader implements UserAttachmentMediaLoader {
  final Map<String, Uint8List> bytesByMediaId = {};

  @override
  ViewImageMediaLoad loadAttachment({
    required UserMessageAttachment attachment,
    required String sessionId,
  }) {
    final bytes = bytesByMediaId[attachment.mediaId];
    return ViewImageMediaLoad(
      bytes: bytes == null ? Future<Uint8List>.error(const FormatException('gone')) : Future.value(bytes),
      cancel: () {},
    );
  }
}
