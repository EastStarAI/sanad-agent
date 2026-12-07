import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/recovered_attachment.dart';
import 'package:sanad_client/features/conversations/domain/models/recovered_draft_attachment.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/stop_draft_recovery.dart';
import 'package:sanad_client/features/conversations/domain/models/stop_recovery_ack_result.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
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
  late SessionCubit sessionCubit;
  late SessionMessagesCubit messagesCubit;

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
    conversationCacheRepository = ConversationCacheRepository(
      cache: conversationCacheStore,
      transport: conversationRepository,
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
    conversationRepository.seedSessions(agent1, [session]);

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

      // Emit duplicate events concurrently
      conversationRepository.emitStopRecovery(recovery);
      conversationRepository.emitStopRecovery(recovery);
      conversationRepository.emitStopRecovery(recovery);
      await Future<void>.delayed(Duration.zero);

      expect(conversationRepository.acknowledgeStopRecoveryCalls, equals(1));
    });

    test('ignores user_stop recovery if alreadyApplied in session draft', () async {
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

      // Pre-apply this stopRequestId
      await conversationCacheRepository.prependStopRecoveryAndFlush(
        agent1.id,
        session.id,
        stopRequestId: stopRequestId,
        texts: ['Previously applied'],
      );

      // Reset calls counter
      conversationRepository.acknowledgeStopRecoveryCalls = 0;

      conversationRepository.emitStopRecovery(
        StopDraftRecovery(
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
        ),
      );
      await Future<void>.delayed(Duration.zero);

      // Should be rejected because alreadyApplied == true
      expect(conversationRepository.acknowledgeStopRecoveryCalls, equals(0));
    });
  });

  group('SessionMessagesCubit stop recovery attempt failures', () {
    test('a Stop that throws clears its pending marker instead of pausing sends forever', () async {
      await sessionCubit.selectSession(session);
      await Future<void>.delayed(Duration.zero);
      conversationRepository.stopError = StateError('socket write failed');

      await messagesCubit.stop();

      final draft = conversationCacheRepository.sessionDraft(agent1.id, session.id);
      expect(draft?.pendingStopRecoveryIds ?? const <String>{}, isEmpty);
      expect(draft?.stopRecoveryOwnerTokens ?? const <String, String>{}, isEmpty);
    });

    test('a claim that throws can be retried when the recovery is redelivered', () async {
      await sessionCubit.selectSession(session);
      await Future<void>.delayed(Duration.zero);

      const stopRequestId = 'stop-requiring-claim';
      const recovery = StopDraftRecovery(
        sessionId: 'session-1',
        stopRequestId: stopRequestId,
        recoveryReason: 'daemon_restart',
        claimRequired: true,
        inputs: [
          RecoveredInput(
            requestId: 'user-input-claim',
            source: 'pending_steer',
            text: 'recover me',
            receivedAt: null,
          ),
        ],
      );

      conversationRepository.claimStopRecoveryError = StateError('socket write failed');
      conversationRepository.emitStopRecovery(recovery);
      await Future<void>.delayed(Duration.zero);

      expect(
        conversationCacheRepository
                .sessionDraft(agent1.id, session.id)
                ?.stopRecoveryClaimIds ??
            const <String, String>{},
        isEmpty,
        reason: 'an attempt that cannot settle must not suppress the next claim',
      );

      conversationRepository.claimStopRecoveryError = null;
      conversationRepository.emitStopRecovery(recovery);
      await Future<void>.delayed(Duration.zero);

      expect(
        conversationCacheRepository
            .sessionDraft(agent1.id, session.id)
            ?.stopRecoveryClaimIds
            .keys,
        contains(stopRequestId),
        reason: 'the redelivered recovery is claimed instead of being dropped',
      );
    });
  });

  group('SessionMessagesCubit correlated recovery grants', () {
    const stopRequestId = 'stop-req-files';
    const ownerToken = 'owner-files-1';

    Future<void> beginFileRecovery({
      List<RecoveredAttachment> attachments = const [
        RecoveredAttachment(
          id: 'att-1',
          safeName: 'report.pdf',
          mimeType: 'application/pdf',
          kind: 'file',
          byteSize: 1200,
        ),
      ],
    }) async {
      await sessionCubit.selectSession(session);
      await Future<void>.delayed(Duration.zero);
      await conversationCacheRepository.markStopRecoveryPendingAndFlush(
        agent1.id,
        session.id,
        stopRequestId,
        ownerToken: ownerToken,
      );
      conversationRepository.emitStopRecovery(
        StopDraftRecovery(
          sessionId: 'session-1',
          stopRequestId: stopRequestId,
          recoveryReason: 'user_stop',
          inputs: [
            RecoveredInput(
              requestId: 'user-input-files',
              source: 'pending_steer',
              text: 'explain this file',
              receivedAt: null,
              attachments: attachments,
            ),
          ],
        ),
      );
      await Future<void>.delayed(Duration.zero);
    }

    test('the acknowledgement keeps the actor until the grants arrive', () async {
      await beginFileRecovery();

      expect(conversationRepository.acknowledgeStopRecoveryCalls, equals(1));
      final surfaced = conversationCacheRepository.sessionDraft(
        agent1.id,
        session.id,
      )!;
      expect(surfaced.text, 'explain this file');
      expect(surfaced.recoveredAttachments, hasLength(1));
      expect(surfaced.recoveredAttachments.single.safeName, 'report.pdf');
      expect(
        surfaced.recoveredAttachments.single.isRestorable,
        isFalse,
        reason: 'no grant has been linked yet',
      );
      expect(
        surfaced.stopRecoveryOwnerTokens,
        {stopRequestId: ownerToken},
        reason: 'the admission actor is not discarded before it can be replayed',
      );

      conversationRepository.emitStopRecoveryAckResult(
        const StopRecoveryAckResult(
          sessionId: 'session-1',
          stopRequestId: stopRequestId,
          acknowledged: true,
          grants: [
            RecoveryGrantAssignment(
              grantId: 'grant-1',
              attachmentIds: ['att-1'],
            ),
          ],
        ),
      );
      await Future<void>.delayed(Duration.zero);

      final bound = conversationCacheRepository.sessionDraft(
        agent1.id,
        session.id,
      )!;
      expect(bound.recoveredAttachments.single.isRestorable, isTrue);
      expect(bound.recoveredAttachments.single.grantId, 'grant-1');
      expect(bound.recoveredAttachments.single.actorToken, ownerToken);
      expect(bound.recoveredAttachments.single.actorKind, RecoveredAttachmentActor.owner);
      expect(bound.stopRecoveryOwnerTokens, isEmpty);
      expect(bound.pendingStopRecoveryIds, isEmpty);
    });

    test('a refused acknowledgement keeps the text and the files', () async {
      await beginFileRecovery();

      conversationRepository.emitStopRecoveryAckResult(
        const StopRecoveryAckResult(
          sessionId: 'session-1',
          stopRequestId: stopRequestId,
          acknowledged: false,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      final draft = conversationCacheRepository.sessionDraft(
        agent1.id,
        session.id,
      )!;
      expect(draft.text, 'explain this file');
      expect(draft.recoveredAttachments, hasLength(1));
      expect(draft.recoveredAttachments.single.isRestorable, isFalse);
    });

    test('a grant that no longer matches a surfaced row retires authority only', () async {
      await beginFileRecovery();

      conversationRepository.emitStopRecoveryAckResult(
        const StopRecoveryAckResult(
          sessionId: 'session-1',
          stopRequestId: stopRequestId,
          acknowledged: true,
          grants: [
            RecoveryGrantAssignment(
              grantId: 'grant-1',
              attachmentIds: ['att-unknown'],
            ),
          ],
        ),
      );
      await Future<void>.delayed(Duration.zero);

      final draft = conversationCacheRepository.sessionDraft(
        agent1.id,
        session.id,
      )!;
      expect(draft.text, 'explain this file');
      expect(draft.recoveredAttachments, hasLength(1));
      expect(draft.recoveredAttachments.single.isRestorable, isFalse);
      expect(draft.stopRecoveryOwnerTokens, isEmpty);
    });

    test('removing a row while the acknowledgement is in flight binds the survivors', () async {
      await beginFileRecovery(
        attachments: const [
          RecoveredAttachment(
            id: 'att-1',
            safeName: 'report.pdf',
            mimeType: 'application/pdf',
            kind: 'file',
            byteSize: 1200,
          ),
          RecoveredAttachment(
            id: 'att-2',
            safeName: 'diagram.png',
            mimeType: 'image/png',
            kind: 'image',
            byteSize: 900,
          ),
        ],
      );
      expect(
        conversationCacheRepository
            .sessionDraft(agent1.id, session.id)
            ?.recoveredAttachments,
        hasLength(2),
      );

      await conversationCacheRepository.removeRecoveredAttachmentAndFlush(
        agent1.id,
        session.id,
        'att-1',
      );

      conversationRepository.emitStopRecoveryAckResult(
        const StopRecoveryAckResult(
          sessionId: 'session-1',
          stopRequestId: stopRequestId,
          acknowledged: true,
          grants: [
            RecoveryGrantAssignment(
              grantId: 'grant-1',
              attachmentIds: ['att-1', 'att-2'],
            ),
          ],
        ),
      );
      await Future<void>.delayed(Duration.zero);

      final draft = conversationCacheRepository.sessionDraft(
        agent1.id,
        session.id,
      )!;
      expect(
        draft.recoveredAttachments.map((row) => row.attachmentId),
        ['att-2'],
        reason: 'a row removed before the reply is never revived',
      );
      expect(draft.recoveredAttachments.single.isRestorable, isTrue);
      expect(draft.recoveredAttachments.single.grantId, 'grant-1');
      expect(draft.recoveredAttachments.single.actorToken, ownerToken);
      expect(draft.stopRecoveryOwnerTokens, isEmpty);
      expect(draft.pendingStopRecoveryIds, isEmpty);
    });
  });
}
