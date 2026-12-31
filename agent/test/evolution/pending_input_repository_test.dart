import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:sanad_agent/evolution/attachments/attachment_store.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/pending_steer_send_now_coordinator.dart';
import 'package:sanad_agent/evolution/db/runtime/session_execution_state_coordinator.dart';
import 'package:sanad_agent/evolution/models/pending_steer_record.dart';
import 'package:sanad_agent/evolution/models/session_execution_snapshot.dart';
import 'package:test/test.dart';

void main() {
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository runtime;
  late Directory tempDir;
  late AttachmentStore attachments;

  setUp(() async {
    state = AgentStateDatabase.inMemory();
    tempDir = await Directory.systemTemp.createTemp(
      'pending-input-recovery-',
    );
    attachments = AttachmentStore(state, stateHome: tempDir.path);
    await attachments.initialize();
    runtime = PersistedRuntimeStateRepository(
      state.db,
      attachmentStore: attachments,
    );
  });

  tearDown(() async {
    state.dispose();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  Future<String> stageAttachment(
    String sessionId,
    String admissionId,
    String name, {
    String? createdAt,
    List<int>? bytes,
  }) async {
    final content = bytes ?? List<int>.generate(8, (i) => i + name.length);
    final upload = await attachments.create(
      fileName: name,
      expectedSize: content.length,
      expectedSha256: sha256.convert(content).toString(),
    );
    await attachments.write(upload, content);
    final attachment = await attachments.commit(
      upload,
      sessionId: sessionId,
      admissionId: admissionId,
    );
    if (createdAt != null) {
      state.db.execute(
        'UPDATE user_attachments SET created_at = ? '
        'WHERE attachment_id = ?',
        [createdAt, attachment.id],
      );
    }
    return attachment.id;
  }

  void markAttachmentAttached(
    String sessionId,
    String attachmentId,
    String messageId,
  ) {
    state.db.execute(
      'INSERT INTO messages (session_id, data, message_id) VALUES (?, ?, ?)',
      [sessionId, '{"role":"user","content":"prior"}', messageId],
    );
    state.db.execute(
      "UPDATE user_attachments SET status = 'attached', message_id = ? "
      'WHERE attachment_id = ?',
      [messageId, attachmentId],
    );
  }

  void seedSession(String sessionId) {
    state.db.execute(
      'INSERT INTO sessions (session_id, model, created_at, updated_at) '
      'VALUES (?, ?, ?, ?)',
      [sessionId, 'test-model', '2026-07-15', '2026-07-15'],
    );
  }

  test(
    'cancel and delivery reservation resolve to one authoritative winner',
    () {
      seedSession('session-race');
      runtime.pendingInputs.insertPending(
        sessionId: 'session-race',
        requestId: 'request-1',
        runId: 'run-1',
        generation: 3,
        text: 'change direction',
        receivedAt: DateTime.utc(2026, 7, 15, 10),
      );

      final reserved = runtime.pendingInputs.reserve(
        sessionId: 'session-race',
        requestId: 'request-1',
        runId: 'run-1',
        generation: 3,
      );
      expect(reserved.outcome, PendingSteerReserveOutcome.reserved);
      expect(reserved.record!.state, PendingSteerState.delivering);
      expect(reserved.record!.revision, 2);

      final cancelled = runtime.pendingInputs.cancel(
        sessionId: 'session-race',
        requestId: 'request-1',
        runId: 'run-1',
        generation: 3,
      );
      expect(cancelled.outcome, PendingSteerCancelOutcome.deliveryInProgress);
      expect(cancelled.record!.revision, 2);

      final delivered = runtime.pendingInputs.markDelivered(
        sessionId: 'session-race',
        requestId: 'request-1',
        runId: 'run-1',
        generation: 3,
        messageId: 'steer-message-1',
        turnId: 'turn-1',
        anchorMessageId: 'tool-message-1',
        anchorToolCallId: 'tool-call-1',
        historyRevision: 8,
      );
      expect(delivered!.state, PendingSteerState.delivered);
      expect(delivered.revision, 3);
      expect(delivered.messageId, 'steer-message-1');
      expect(delivered.turnId, 'turn-1');
      expect(delivered.anchorMessageId, 'tool-message-1');
      expect(delivered.anchorToolCallId, 'tool-call-1');
      expect(delivered.historyRevision, 8);
    },
  );

  test(
    'reserve and markPromoted resolve to one CAS winner in both orders',
    () {
      seedSession('session-cas-reserve-first');
      runtime.pendingInputs.insertPending(
        sessionId: 'session-cas-reserve-first',
        requestId: 'request-cas',
        runId: 'run-cas',
        generation: 1,
        text: 'reserve first',
        receivedAt: DateTime.utc(2026, 7, 15, 10),
      );
      final reserveFirstOriginal = runtime.pendingInputs.find(
        'session-cas-reserve-first',
        'request-cas',
      )!;
      final reserved = runtime.pendingInputs.reserve(
        sessionId: 'session-cas-reserve-first',
        requestId: 'request-cas',
        runId: 'run-cas',
        generation: 1,
      );
      expect(reserved.outcome, PendingSteerReserveOutcome.reserved);
      final promotedAfterReserve = runtime.pendingInputs.markPromoted(
        sessionId: 'session-cas-reserve-first',
        requestId: 'request-cas',
        commandRequestId: 'cmd-cas-reserve-first',
        messageId: 'promoted-message-should-not-win',
        turnId: 'promoted-turn-should-not-win',
        historyRevision: 2,
      );
      expect(promotedAfterReserve, isNull);
      final reserveWinner = runtime.pendingInputs.find(
        'session-cas-reserve-first',
        'request-cas',
      )!;
      expect(reserveWinner.state, PendingSteerState.delivering);
      expect(reserveWinner.revision, 2);
      expect(reserveWinner.messageId, reserveFirstOriginal.messageId);
      expect(reserveWinner.sendNowRequestId, isNull);
      expect(reserveWinner.deliveryMode, isNull);

      seedSession('session-cas-promote-first');
      runtime.pendingInputs.insertPending(
        sessionId: 'session-cas-promote-first',
        requestId: 'request-cas',
        runId: 'run-cas',
        generation: 1,
        text: 'promote first',
        receivedAt: DateTime.utc(2026, 7, 15, 10),
      );
      final promoted = runtime.pendingInputs.markPromoted(
        sessionId: 'session-cas-promote-first',
        requestId: 'request-cas',
        commandRequestId: 'cmd-cas-promote-first',
        messageId: 'promoted-message',
        turnId: 'promoted-turn',
        historyRevision: 3,
      );
      expect(promoted, isNotNull);
      expect(promoted!.state, PendingSteerState.delivered);
      expect(promoted.deliveryMode, 'user_row');
      expect(promoted.messageId, 'promoted-message');
      expect(promoted.turnId, 'promoted-turn');
      expect(promoted.historyRevision, 3);
      expect(promoted.sendNowRequestId, 'cmd-cas-promote-first');
      final reserveAfterPromote = runtime.pendingInputs.reserve(
        sessionId: 'session-cas-promote-first',
        requestId: 'request-cas',
        runId: 'run-cas',
        generation: 1,
      );
      expect(reserveAfterPromote.outcome, PendingSteerReserveOutcome.alreadyDelivered);
      expect(reserveAfterPromote.record!.state, PendingSteerState.delivered);
      expect(reserveAfterPromote.record!.messageId, 'promoted-message');
      expect(reserveAfterPromote.record!.revision, promoted.revision);
    },
  );

  test(
    'delivery placement rolls back with its owning aggregate transaction',
    () {
      seedSession('session-atomic');
      runtime.pendingInputs.insertPending(
        sessionId: 'session-atomic',
        requestId: 'request-atomic',
        runId: 'run-atomic',
        generation: 1,
        text: 'atomic steer',
        receivedAt: DateTime.utc(2026, 7, 15, 10),
      );
      runtime.pendingInputs.reserve(
        sessionId: 'session-atomic',
        requestId: 'request-atomic',
        runId: 'run-atomic',
        generation: 1,
      );

      expect(
        () => state.transaction((transaction) {
          runtime.pendingInputs.markDelivered(
            sessionId: 'session-atomic',
            requestId: 'request-atomic',
            runId: 'run-atomic',
            generation: 1,
            messageId: 'message-atomic',
            turnId: 'turn-atomic',
            anchorToolCallId: 'tool-atomic',
            historyRevision: 2,
            transaction: transaction,
          );
          throw StateError('rollback aggregate');
        }),
        throwsStateError,
      );

      final record = runtime.pendingInputs.find(
        'session-atomic',
        'request-atomic',
      )!;
      expect(record.state, PendingSteerState.delivering);
      expect(record.messageId, isNotNull);
      expect(record.messageId, isNotEmpty);
      expect(record.historyRevision, isNull);
    },
  );

  test('failed history persistence releases delivery without losing text', () {
    seedSession('session-failure');
    runtime.pendingInputs.insertPending(
      sessionId: 'session-failure',
      requestId: 'request-failure',
      runId: 'run-failure',
      generation: 1,
      text: 'do not lose me',
      receivedAt: DateTime.utc(2026, 7, 15, 11),
    );
    runtime.pendingInputs.reserve(
      sessionId: 'session-failure',
      requestId: 'request-failure',
      runId: 'run-failure',
      generation: 1,
    );

    final released = runtime.pendingInputs.releaseDeliveryAfterFailure(
      sessionId: 'session-failure',
      requestId: 'request-failure',
      runId: 'run-failure',
      generation: 1,
    );
    expect(released!.state, PendingSteerState.pending);
    expect(released.text, 'do not lose me');
    expect(released.revision, 3);
  });

  test(
    'queued promotion cancels durable queue row and creates pending steer',
    () {
      seedSession('session-promotion');
      runtime.executionState.enqueueWorkItem(
        workItemId: 'active-work',
        sessionId: 'session-promotion',
        requestId: 'active-request',
        state: SessionWorkState.running,
      );
      expect(
        runtime.bindRunOwnership(
          sessionId: 'session-promotion',
          workItemId: 'active-work',
          runId: 'run-active',
          generation: 4,
        ),
        isTrue,
      );
      runtime.executionState.enqueueWorkItem(
        workItemId: 'queued-work',
        sessionId: 'session-promotion',
        requestId: 'queued-request',
        payload: const {'message': 'queued text'},
      );

      final result = runtime.executionState.promoteQueuedToPendingSteer(
        sessionId: 'session-promotion',
        requestId: 'queued-request',
        runId: 'run-active',
        generation: 4,
        text: 'queued text',
        receivedAt: DateTime.utc(2026, 7, 15, 12),
      );

      expect(result.outcome, QueueMutationOutcome.promoted);
      expect(
        runtime.workItems.findWorkItem('queued-work')!.state,
        SessionWorkState.cancelled,
      );
      expect(result.pendingSteer!.state, PendingSteerState.pending);
      expect(
        runtime.executionSnapshots.getSnapshot('session-promotion').requestId,
        'active-request',
      );
    },
  );

  test(
    'run_command marker persists on pending steer and queued promotion across restart',
    () {
      const markerSession = 'session-marker-pending';
      seedSession(markerSession);
      runtime.pendingInputs.insertPending(
        sessionId: markerSession,
        requestId: 'req-marked-direct',
        runId: 'run-active',
        generation: 1,
        text: 'marked direct steer',
        receivedAt: DateTime.utc(2026, 7, 15, 10),
        runCommandTurn: true,
      );
      runtime.pendingInputs.insertPending(
        sessionId: markerSession,
        requestId: 'req-unmarked-direct',
        runId: 'run-active',
        generation: 1,
        text: 'unmarked direct steer',
        receivedAt: DateTime.utc(2026, 7, 15, 10, 1),
      );

      const promotionSession = 'session-marker-promotion';
      seedSession(promotionSession);
      runtime.executionState.enqueueWorkItem(
        workItemId: 'marked-active-work',
        sessionId: promotionSession,
        requestId: 'marked-active-request',
        state: SessionWorkState.running,
      );
      expect(
        runtime.bindRunOwnership(
          sessionId: promotionSession,
          workItemId: 'marked-active-work',
          runId: 'run-marked',
          generation: 3,
        ),
        isTrue,
      );
      runtime.executionState.enqueueWorkItem(
        workItemId: 'marked-queued-work',
        sessionId: promotionSession,
        requestId: 'req-marked-queued',
        payload: const {
          'message': 'marked queued',
          'eventMetadata': {
            'payload': {
              'session_metadata': {'run_command': true},
            },
          },
        },
      );
      final promoted = runtime.executionState.promoteQueuedToPendingSteer(
        sessionId: promotionSession,
        requestId: 'req-marked-queued',
        runId: 'run-marked',
        generation: 3,
        text: 'marked queued',
        receivedAt: DateTime.utc(2026, 7, 15, 11),
        runCommandTurn: true,
      );
      expect(promoted.outcome, QueueMutationOutcome.promoted);
      expect(promoted.pendingSteer!.runCommandTurn, isTrue);

      final restarted = PersistedRuntimeStateRepository(state.db);
      expect(
        restarted.pendingInputs.find(markerSession, 'req-marked-direct')!
            .runCommandTurn,
        isTrue,
      );
      expect(
        restarted.pendingInputs.find(markerSession, 'req-unmarked-direct')!
            .runCommandTurn,
        isFalse,
      );
      expect(
        restarted.pendingInputs.find(promotionSession, 'req-marked-queued')!
            .runCommandTurn,
        isTrue,
      );
    },
  );

  test(
    'stop capture orders pending before FIFO queue and survives until ack',
    () {
      seedSession('session-stop');
      runtime.pendingInputs.insertPending(
        sessionId: 'session-stop',
        requestId: 'pending-a',
        runId: 'run-stop',
        generation: 1,
        text: 'A',
        receivedAt: DateTime.utc(2026, 7, 15, 8),
      );
      runtime.executionState.enqueueWorkItem(
        workItemId: 'queued-c',
        sessionId: 'session-stop',
        requestId: 'queued-c',
        payload: const {'message': 'C'},
      );
      runtime.executionState.enqueueWorkItem(
        workItemId: 'queued-d',
        sessionId: 'session-stop',
        requestId: 'queued-d',
        payload: const {'message': 'D'},
      );

      final outcome = runtime.executionState.captureStopRecovery(
        sessionId: 'session-stop',
        stopRequestId: 'stop-1',
        recoveryOwnerToken: 'owner-stop-1',
      )!;
      expect(outcome.items.map((item) => item.text), ['A', 'C', 'D']);
      expect(outcome.items.map((item) => item.source), [
        'pending_steer',
        'queued',
        'queued',
      ]);
      expect(outcome.toPayload(), isNot(contains('claimed_by')));
      expect(runtime.pendingInputs.findStopOutcome('stop-1'), isNotNull);
      expect(
        runtime.pendingInputs.acknowledgeStopOutcome(
          'session-stop',
          'stop-1',
          recoveryOwnerToken: 'wrong-owner',
        ),
        isFalse,
      );
      expect(
        runtime.pendingInputs.acknowledgeStopOutcome(
          'session-stop',
          'stop-1',
          recoveryOwnerToken: 'owner-stop-1',
        ),
        isTrue,
      );
      expect(
        runtime.pendingInputs.findStopOutcome('stop-1')!.isAcknowledged,
        isTrue,
      );
      expect(runtime.pendingInputs.findStopOutcome('stop-1')!.items, isEmpty);
    },
  );

  test(
    'stop capture orders out-of-timestamp pending steers by receipt before FIFO queue',
    () {
      seedSession('session-stop-order');
      runtime.pendingInputs.insertPending(
        sessionId: 'session-stop-order',
        requestId: 'pending-late',
        runId: 'run-stop',
        generation: 1,
        text: 'Later receipt',
        receivedAt: DateTime.utc(2026, 7, 15, 8, 5),
      );
      runtime.pendingInputs.insertPending(
        sessionId: 'session-stop-order',
        requestId: 'pending-early',
        runId: 'run-stop',
        generation: 1,
        text: 'Earlier receipt',
        receivedAt: DateTime.utc(2026, 7, 15, 8, 1),
      );
      runtime.executionState.enqueueWorkItem(
        workItemId: 'queued-first',
        sessionId: 'session-stop-order',
        requestId: 'queued-first',
        payload: const {'message': 'Queued first'},
      );
      runtime.executionState.enqueueWorkItem(
        workItemId: 'queued-second',
        sessionId: 'session-stop-order',
        requestId: 'queued-second',
        payload: const {'message': 'Queued second'},
      );

      final outcome = runtime.executionState.captureStopRecovery(
        sessionId: 'session-stop-order',
        stopRequestId: 'stop-order',
        recoveryOwnerToken: 'owner-stop-order',
      )!;
      expect(outcome.items.map((item) => item.text).toList(), [
        'Earlier receipt',
        'Later receipt',
        'Queued first',
        'Queued second',
      ]);
      expect(outcome.items.map((item) => item.source).toList(), [
        'pending_steer',
        'pending_steer',
        'queued',
        'queued',
      ]);
    },
  );

  test(
    'stop recovery attaches ordered staged files and omits attached files',
    () async {
      seedSession('session-stop-files');
      final sketchId = await stageAttachment(
        'session-stop-files',
        'pending-a',
        'sketch.png',
        createdAt: '2026-07-15T07:00:00.000Z',
      );
      final notesId = await stageAttachment(
        'session-stop-files',
        'pending-a',
        'notes.pdf',
        createdAt: '2026-07-15T07:00:01.000Z',
      );
      final attachedId = await stageAttachment(
        'session-stop-files',
        'pending-a',
        'already-sent.png',
        createdAt: '2026-07-15T06:00:00.000Z',
      );
      final queuedId = await stageAttachment(
        'session-stop-files',
        'queued-c',
        'queued.png',
      );
      markAttachmentAttached(
        'session-stop-files',
        attachedId,
        'prior-message',
      );
      runtime.pendingInputs.insertPending(
        sessionId: 'session-stop-files',
        requestId: 'pending-a',
        runId: 'run-stop',
        generation: 1,
        text: 'A',
        receivedAt: DateTime.utc(2026, 7, 15, 8),
        attachmentIds: [sketchId, notesId],
      );
      runtime.executionState.enqueueWorkItem(
        workItemId: 'queued-c',
        sessionId: 'session-stop-files',
        requestId: 'queued-c',
        payload: const {'message': 'C'},
      );

      final outcome = runtime.executionState.captureStopRecovery(
        sessionId: 'session-stop-files',
        stopRequestId: 'stop-files',
        recoveryOwnerToken: 'owner-files',
      )!;

      expect(outcome.items.map((item) => item.text), ['A', 'C']);
      final pendingItem = outcome.items.first;
      expect(
        pendingItem.attachments.map((item) => item.id),
        [sketchId, notesId],
      );
      expect(
        pendingItem.attachments.map((item) => item.safeName),
        ['sketch.png', 'notes.pdf'],
      );
      final queuedAttachment = outcome.items[1].attachments.single;
      expect(queuedAttachment.id, queuedId);
      expect(queuedAttachment.safeName, 'queued.png');
      expect(queuedAttachment.mimeType, isNotEmpty);
      expect(queuedAttachment.kind, isNotEmpty);
      expect(queuedAttachment.byteSize, greaterThan(0));
      final payloadItems = outcome.toPayload()['items'] as List;
      final payloadPending = Map<String, dynamic>.from(
        payloadItems.first as Map,
      );
      for (final attachment in [...pendingItem.attachments, queuedAttachment]) {
        final row = state.db.select(
          'SELECT media_id, sha256 FROM user_attachments '
          'WHERE attachment_id = ?',
          [attachment.id],
        ).single;
        expect(attachment.mediaId, isNotEmpty);
        expect(attachment.mediaId, row['media_id']);
        expect(attachment.sha256, row['sha256']);
      }
      expect(payloadPending['attachments'], [
        for (final attachment in pendingItem.attachments)
          {
            'attachment_id': attachment.id,
            'safe_name': attachment.safeName,
            'mime_type': attachment.mimeType,
            'kind': attachment.kind,
            'byte_size': attachment.byteSize,
            'media_id': attachment.mediaId,
            'sha256': attachment.sha256,
          },
      ]);
      expect(
        runtime.pendingInputs
            .find('session-stop-files', 'pending-a')!
            .attachmentIds,
        [sketchId, notesId],
        reason: 'Stop recovery keeps the recovered row attachment ids',
      );
    },
  );

  test(
    'pending-delete recovery carries staged files and keeps attachment ids',
    () async {
      seedSession('session-delete-files');
      final deleteId = await stageAttachment(
        'session-delete-files',
        'pending-delete',
        'delete.pdf',
      );
      runtime.pendingInputs.insertPending(
        sessionId: 'session-delete-files',
        requestId: 'pending-delete',
        runId: 'run-delete',
        generation: 1,
        text: 'Delete me',
        receivedAt: DateTime.utc(2026, 7, 15, 9),
        attachmentIds: [deleteId],
      );

      final capture = runtime.executionState.stopDraftRecovery
          .capturePendingSteerDelete(
            sessionId: 'session-delete-files',
            targetRequestId: 'pending-delete',
            commandRequestId: 'cmd-pending-delete',
            runId: 'run-delete',
            generation: 1,
            recoveryOwnerToken: 'owner-delete',
          );

      expect(capture.mutation.outcome, PendingSteerCancelOutcome.cancelled);
      final outcome = capture.recoveryOutcome!;
      expect(outcome.recoveryReason, 'pending_delete');
      final item = outcome.items.single;
      expect(item.attachments.single.id, deleteId);
      expect(item.attachments.single.safeName, 'delete.pdf');
      final payloadItems = outcome.toPayload()['items'] as List;
      expect(
        ((payloadItems.single as Map)['attachments'] as List)
            .single['attachment_id'],
        deleteId,
      );
      final descriptor = Map<String, dynamic>.from(
        ((payloadItems.single as Map)['attachments'] as List).single as Map,
      );
      expect(descriptor['media_id'], item.attachments.single.mediaId);
      expect(descriptor['media_id'], isNotEmpty);
      expect(descriptor['sha256'], item.attachments.single.sha256);
      final staged = attachments.findStagedAttachmentByMediaId(
        sessionId: 'session-delete-files',
        mediaId: item.attachments.single.mediaId,
      );
      expect(
        staged,
        isNotNull,
        reason: 'A deleted pending file stays readable for the composer',
      );
      expect(await attachments.readVerifiedAttachment(staged!), isNotNull);
      final cancelled = runtime.pendingInputs.find(
        'session-delete-files',
        'pending-delete',
      )!;
      expect(cancelled.state, PendingSteerState.cancelled);
      expect(cancelled.attachmentIds, [deleteId]);
    },
  );

  test(
    'restart recovery carries staged files and keeps recovered attachment ids',
    () async {
      seedSession('session-restart-files');
      final restartId = await stageAttachment(
        'session-restart-files',
        'pending-restart-files',
        'restart.png',
      );
      runtime.pendingInputs.insertPending(
        sessionId: 'session-restart-files',
        requestId: 'pending-restart-files',
        runId: 'old-run',
        generation: 2,
        text: 'recover my file',
        receivedAt: DateTime.utc(2026, 7, 15, 13),
        attachmentIds: [restartId],
      );

      final restarted = PersistedRuntimeStateRepository(
        state.db,
        attachmentStore: attachments,
      );
      final outcomes = restarted.pendingInputs.reconcileAfterRestart();
      expect(outcomes, hasLength(1));
      final recovery = outcomes.single;
      expect(recovery.recoveryReason, 'daemon_restart');
      expect(recovery.items.single.attachments.single.id, restartId);
      expect(
        recovery.items.single.attachments.single.safeName,
        'restart.png',
      );
      expect(recovery.toPayload()['items'], isEmpty);
      final recovered = restarted.pendingInputs.find(
        'session-restart-files',
        'pending-restart-files',
      )!;
      expect(recovered.state, PendingSteerState.recovered);
      expect(recovered.attachmentIds, [restartId]);

      final claimed = restarted.pendingInputs.claimStopOutcome(
        sessionId: 'session-restart-files',
        stopRequestId: recovery.stopRequestId,
        claimantId: 'client-1',
      );
      expect(claimed, isNotNull);
      final payloadItem =
          claimed!.toPayload()['items'] as List;
      expect(
        ((payloadItem.single as Map)['attachments'] as List)
            .single['attachment_id'],
        restartId,
      );
      expect(
        ((payloadItem.single as Map)['attachments'] as List)
            .single['media_id'],
        isNotEmpty,
      );
    },
  );

  test(
    'restart recovery omits media identity when a staged payload was removed',
    () async {
      seedSession('session-restart-missing');
      final missingId = await stageAttachment(
        'session-restart-missing',
        'pending-restart-missing',
        'gone.png',
      );
      final relativePath =
          state.db.select(
                'SELECT relative_path FROM user_attachments '
                'WHERE attachment_id = ?',
                [missingId],
              ).single['relative_path']
              as String;
      final payload = File(
        '${tempDir.path}/${AttachmentStore.storageDirectoryName}/$relativePath',
      );
      expect(payload.existsSync(), isTrue);
      await payload.delete();
      runtime.pendingInputs.insertPending(
        sessionId: 'session-restart-missing',
        requestId: 'pending-restart-missing',
        runId: 'old-run',
        generation: 2,
        text: 'recover my missing file',
        receivedAt: DateTime.utc(2026, 7, 15, 13),
        attachmentIds: [missingId],
      );

      final restarted = PersistedRuntimeStateRepository(
        state.db,
        attachmentStore: attachments,
      );
      final recovery = restarted.pendingInputs
          .reconcileAfterRestart()
          .single;
      final recoveredDescriptor = recovery.items.single.attachments.single;
      expect(recoveredDescriptor.id, missingId);
      expect(recoveredDescriptor.mediaId, isEmpty);
      expect(recoveredDescriptor.sha256, isEmpty);

      final claimed = restarted.pendingInputs.claimStopOutcome(
        sessionId: 'session-restart-missing',
        stopRequestId: recovery.stopRequestId,
        claimantId: 'client-1',
      );
      final descriptor = Map<String, dynamic>.from(
        (((claimed!.toPayload()['items'] as List).single as Map)['attachments']
                as List)
            .single as Map,
      );
      expect(descriptor['attachment_id'], missingId);
      expect(descriptor.containsKey('media_id'), isFalse);
      expect(descriptor.containsKey('sha256'), isFalse);
    },
  );

  test(
    'failed delivery during stop appends attachments and preserves ids',
    () async {
      seedSession('session-stop-append');
      final appendId = await stageAttachment(
        'session-stop-append',
        'pending-append',
        'append.png',
      );
      runtime.pendingInputs.insertPending(
        sessionId: 'session-stop-append',
        requestId: 'pending-append',
        runId: 'run-append',
        generation: 3,
        text: 'failed delivery during stop',
        receivedAt: DateTime.utc(2026, 7, 15, 14),
        attachmentIds: [appendId],
      );
      runtime.pendingInputs.saveStopOutcome(
        sessionId: 'session-stop-append',
        stopRequestId: 'stop-append',
        items: const [],
        recoveryOwnerToken: 'owner-append',
      );
      final reserved = runtime.pendingInputs.reserve(
        sessionId: 'session-stop-append',
        requestId: 'pending-append',
        runId: 'run-append',
        generation: 3,
      );
      expect(reserved.outcome, PendingSteerReserveOutcome.reserved);
      runtime.executionSnapshots.updateSnapshot(
        sessionId: 'session-stop-append',
        state: SessionExecutionState.stopping,
        workItemId: 'root-work',
        requestId: 'root-request',
      );

      final released = runtime.pendingInputs.releaseDeliveryAfterFailure(
        sessionId: 'session-stop-append',
        requestId: 'pending-append',
        runId: 'run-append',
        generation: 3,
      )!;

      expect(released.state, PendingSteerState.recovered);
      expect(released.attachmentIds, [appendId]);
      final outcome = runtime.pendingInputs.findStopOutcome('stop-append')!;
      expect(outcome.items.single.requestId, 'pending-append');
      expect(outcome.items.single.attachments.single.id, appendId);
      final payloadItem =
          (outcome.toPayload()['items'] as List).single as Map;
      expect(
        (payloadItem['attachments'] as List).single['attachment_id'],
        appendId,
      );
    },
  );

  test(
    'restart converts an unowned pending steer into durable draft recovery',
    () {
      seedSession('session-restart');
      runtime.pendingInputs.insertPending(
        sessionId: 'session-restart',
        requestId: 'pending-restart',
        runId: 'old-run',
        generation: 7,
        text: 'recover after restart',
        receivedAt: DateTime.utc(2026, 7, 15, 13),
      );

      final restarted = PersistedRuntimeStateRepository(state.db);
      final outcomes = restarted.pendingInputs.reconcileAfterRestart();

      expect(outcomes, hasLength(1));
      expect(outcomes.single.items.single.text, 'recover after restart');
      expect(outcomes.single.recoveryReason, 'daemon_restart');
      expect(outcomes.single.toPayload()['claim_required'], isTrue);
      expect(outcomes.single.toPayload()['items'], isEmpty);
      final claimed = restarted.pendingInputs.claimStopOutcome(
        sessionId: 'session-restart',
        stopRequestId: outcomes.single.stopRequestId,
        claimantId: 'claim-command-1',
      );
      expect(claimed, isNotNull);
      expect(claimed!.toPayload()['claim_required'], isFalse);
      expect(claimed.toPayload()['claimed_by'], 'claim-command-1');
      expect(claimed.items.single.text, 'recover after restart');
      expect(
        restarted.pendingInputs.claimStopOutcome(
          sessionId: 'session-restart',
          stopRequestId: outcomes.single.stopRequestId,
          claimantId: 'claim-command-2',
        ),
        isNull,
      );
      final stored = restarted.pendingInputs.findStopOutcome(
        outcomes.single.stopRequestId,
      )!;
      expect(stored.toPayload()['claim_required'], isTrue);
      expect(stored.toPayload()['items'], isEmpty);
      expect(stored.toPayload(), isNot(contains('claimed_by')));
      expect(
        restarted.pendingInputs.acknowledgeStopOutcome(
          'session-restart',
          outcomes.single.stopRequestId,
          claimantId: 'claim-command-2',
        ),
        isFalse,
      );
      expect(
        restarted.pendingInputs
            .findStopOutcome(outcomes.single.stopRequestId)!
            .isAcknowledged,
        isFalse,
      );
      expect(
        restarted.pendingInputs.acknowledgeStopOutcome(
          'session-restart',
          outcomes.single.stopRequestId,
          claimantId: 'claim-command-1',
        ),
        isTrue,
      );
      expect(
        restarted.pendingInputs
            .findStopOutcome(outcomes.single.stopRequestId)!
            .items,
        isEmpty,
      );
      expect(
        restarted.pendingInputs
            .find('session-restart', 'pending-restart')!
            .state,
        PendingSteerState.recovered,
      );
      expect(restarted.pendingInputs.reconcileAfterRestart(), isEmpty);
    },
  );

  test(
    'pending steer persists ordered attachment ids across lifecycle and restart recovery',
    () {
      seedSession('session-attachment-ids');
      final inserted = runtime.pendingInputs.insertPending(
        sessionId: 'session-attachment-ids',
        requestId: 'request-attachment-1',
        runId: 'run-1',
        generation: 2,
        text: 'inspect the file',
        receivedAt: DateTime.utc(2026, 12, 17, 10),
        attachmentIds: const ['attachment-a', 'attachment-b', 'attachment-a'],
      );
      expect(inserted.attachmentIds, ['attachment-a', 'attachment-b']);
      expect(inserted.toPayload()['attachment_ids'], [
        'attachment-a',
        'attachment-b',
      ]);

      final reserved = runtime.pendingInputs.reserve(
        sessionId: 'session-attachment-ids',
        requestId: 'request-attachment-1',
        runId: 'run-1',
        generation: 2,
      );
      expect(reserved.record!.attachmentIds, ['attachment-a', 'attachment-b']);

      final delivered = runtime.pendingInputs.markDelivered(
        sessionId: 'session-attachment-ids',
        requestId: 'request-attachment-1',
        runId: 'run-1',
        generation: 2,
        messageId: 'message-attachment-1',
        turnId: 'turn-1',
        historyRevision: 4,
        deliveryMode: 'user_row',
      );
      expect(delivered!.attachmentIds, ['attachment-a', 'attachment-b']);
      expect(delivered.toPayload()['attachment_ids'], [
        'attachment-a',
        'attachment-b',
      ]);

      runtime.pendingInputs.insertPending(
        sessionId: 'session-attachment-ids',
        requestId: 'request-attachment-2',
        runId: 'run-1',
        generation: 2,
        text: 'recover the file',
        receivedAt: DateTime.utc(2026, 12, 17, 11),
        attachmentIds: const ['attachment-c'],
      );
      final restarted = PersistedRuntimeStateRepository(state.db);
      final outcomes = restarted.pendingInputs.reconcileAfterRestart();
      final recovered = restarted.pendingInputs.find(
        'session-attachment-ids',
        'request-attachment-2',
      )!;
      expect(recovered.state, PendingSteerState.recovered);
      expect(recovered.attachmentIds, ['attachment-c']);
      expect(outcomes, hasLength(1));
      expect(outcomes.single.items.single.requestId, 'request-attachment-2');
    },
  );

  test(
    'pending attachment descriptors stay ordered and public on pending and delivered snapshots',
    () async {
      seedSession('session-attachment-descriptors');
      final imageId = await stageAttachment(
        'session-attachment-descriptors',
        'request-descriptors',
        'sketch.png',
        bytes: const [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a],
      );
      final fileId = await stageAttachment(
        'session-attachment-descriptors',
        'request-descriptors',
        'notes.pdf',
        bytes: const [0x25, 0x50, 0x44, 0x46, 0x2d, 0x31, 0x2e, 0x34],
      );
      final inserted = runtime.pendingInputs.insertPending(
        sessionId: 'session-attachment-descriptors',
        requestId: 'request-descriptors',
        runId: 'run-1',
        generation: 1,
        text: 'inspect the files',
        receivedAt: DateTime.utc(2026, 12, 17, 10),
        attachmentIds: [imageId, fileId],
      );
      final descriptors = (inserted.toPayload()['attachments'] as List)
          .cast<Map<String, dynamic>>();
      expect(descriptors.map((row) => row['id']), [imageId, fileId]);
      expect(descriptors.map((row) => row['kind']), ['image', 'file']);
      expect(descriptors.map((row) => row['mimeType']), [
        'image/png',
        'application/pdf',
      ]);
      expect(descriptors.map((row) => row['safeName']), [
        'sketch.png',
        'notes.pdf',
      ]);
      expect(descriptors.every((row) => row['status'] == 'available'), isTrue);
      expect(
        descriptors.every(
          (row) =>
              !row.containsKey('agentLocalReference') &&
              !row.containsKey('relative_path'),
        ),
        isTrue,
      );
      expect(
        runtime.pendingInputs
            .find('session-attachment-descriptors', 'request-descriptors')!
            .toPayload()['attachments'],
        descriptors,
      );
      expect(
        runtime.pendingInputs
            .findForSession('session-attachment-descriptors')
            .single
            .toPayload()['attachments'],
        descriptors,
      );

      runtime.pendingInputs.reserve(
        sessionId: 'session-attachment-descriptors',
        requestId: 'request-descriptors',
        runId: 'run-1',
        generation: 1,
      );
      final delivered = runtime.pendingInputs.markDelivered(
        sessionId: 'session-attachment-descriptors',
        requestId: 'request-descriptors',
        runId: 'run-1',
        generation: 1,
        messageId: 'message-descriptors',
        turnId: 'turn-1',
        historyRevision: 2,
        deliveryMode: 'user_row',
      )!;
      expect(delivered.toPayload()['attachments'], descriptors);
    },
  );

  group('manual compaction pending rows across restart', () {
    test(
      'unpromoted manual pending row recovers as draft and is never injected',
      () {
        seedSession('session-manual-unpromoted');
        runtime.pendingInputs.insertPending(
          sessionId: 'session-manual-unpromoted',
          requestId: 'req-manual-draft',
          runId: 'cmp-manual-1',
          generation: 0,
          text: 'hold until compaction ends',
          receivedAt: DateTime.utc(2026, 12, 22, 10),
        );
        runtime.executionSnapshots.updateSnapshot(
          sessionId: 'session-manual-unpromoted',
          state: SessionExecutionState.running,
          requestId: 'cmp-req-1',
          turnStartedAt: DateTime.utc(2026, 12, 22, 10),
        );

        final restarted = PersistedRuntimeStateRepository.fromState(state);
        final outcomes = restarted.pendingInputs.reconcileAfterRestart();
        final row = restarted.pendingInputs.find(
          'session-manual-unpromoted',
          'req-manual-draft',
        )!;
        expect(outcomes, hasLength(1));
        expect(outcomes.single.recoveryReason, 'daemon_restart');
        expect(outcomes.single.items.single.text, 'hold until compaction ends');
        expect(row.state, PendingSteerState.recovered);
        expect(
          restarted.findQueuedWorkItems('session-manual-unpromoted'),
          isEmpty,
        );
        expect(
          restarted.findActiveWorkItem('session-manual-unpromoted'),
          isNull,
        );
        expect(
          state.db.select(
            'SELECT * FROM messages WHERE session_id = ?',
            ['session-manual-unpromoted'],
          ),
          isEmpty,
        );
      },
    );

    test(
      'committed manual promoted batch restores as ordinary queued work once',
      () {
        seedSession('session-manual-promoted');
        final inserted = runtime.pendingInputs.insertPending(
          sessionId: 'session-manual-promoted',
          requestId: 'req-manual-promoted',
          runId: 'cmp-manual-2',
          generation: 0,
          text: 'run right after compaction',
          receivedAt: DateTime.utc(2026, 12, 22, 10),
        );
        final coordinator = PendingSteerSendNowCoordinator(
          state: state,
          pendingInputs: runtime.pendingInputs,
          workItems: runtime.workItems,
          executionState: runtime.executionState,
        );
        final commit = coordinator.promote(
          sessionId: 'session-manual-promoted',
          messageId: inserted.messageId!,
          commandRequestId: 'cmd-send-now-manual',
          activeWorkItemIds: const [],
          compactionCancelled: true,
        );
        expect(commit.promoted, isTrue);

        final restarted = PersistedRuntimeStateRepository.fromState(state);
        expect(restarted.pendingInputs.reconcileAfterRestart(), isEmpty);
        final row = restarted.pendingInputs.find(
          'session-manual-promoted',
          'req-manual-promoted',
        )!;
        expect(row.state, PendingSteerState.delivered);
        expect(
          restarted.findActiveWorkItem('session-manual-promoted'),
          isNull,
        );
        final queued = restarted.findQueuedWorkItems(
          'session-manual-promoted',
        );
        expect(queued, hasLength(1));
        expect(queued.single.workItemId, commit.dispatch!.workItemId);
        expect(
          restarted.executionSnapshots
              .getSnapshot('session-manual-promoted')
              .state,
          SessionExecutionState.queued,
        );
      },
    );
  });
}
