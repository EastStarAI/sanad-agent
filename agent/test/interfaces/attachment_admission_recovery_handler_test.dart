import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:sanad_agent/evolution/attachments/attachment_store.dart';
import 'package:sanad_agent/evolution/attachments/recovery_attachments.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/models/stop_recovery_outcome.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/attachment_admission_command_handler.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
import 'package:test/test.dart';

class _RecordingBridge extends SanadProtocolBridge {
  @override
  Map<String, dynamic> buildAgentEventEnvelope(CanonicalEvent event) => {
    'event': event.type,
    'session_id': event.sessionId,
    'payload': event.payload,
  };
}

void main() {
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository runtime;
  late AttachmentStore store;
  late AttachmentAdmissionCommandHandler handler;
  late Directory home;

  setUp(() async {
    state = AgentStateDatabase.inMemory();
    runtime = PersistedRuntimeStateRepository(state.db);
    home = Directory.systemTemp.createTempSync('recovery_handler_');
    store = AttachmentStore(state, stateHome: home.path);
    await store.initialize();
    handler = AttachmentAdmissionCommandHandler(
      store: store,
      bridge: _RecordingBridge(),
    );
    state.db.execute(
      'INSERT INTO sessions (session_id, model, created_at, updated_at) '
      'VALUES (?, ?, ?, ?)',
      ['session-a', 'test-model', '2026-07-15', '2026-07-15'],
    );
  });

  tearDown(() {
    state.dispose();
    if (home.existsSync()) home.deleteSync(recursive: true);
  });

  Future<String> stageFile(String admissionId, String name) async {
    final bytes = List<int>.generate(4, (i) => i);
    final upload = await store.create(
      fileName: name,
      expectedSize: bytes.length,
      expectedSha256: sha256.convert(bytes).toString(),
    );
    await store.write(upload, bytes);
    return (await store.commit(
      upload,
      sessionId: 'session-a',
      admissionId: admissionId,
    )).id;
  }

  String mintGrant(String stopRequestId, String sourceAdmissionId) {
    final saved = runtime.pendingInputs.saveStopOutcome(
      sessionId: 'session-a',
      stopRequestId: stopRequestId,
      claimRequired: true,
      recoveryOwnerToken: 'owner-token',
      items: [
        StopRecoveryItem(
          requestId: sourceAdmissionId,
          source: 'pending_steer',
          text: 'hello',
          receivedAt: DateTime.utc(2026, 7, 15, 10),
          attachments: recoveryAttachmentsForAdmission(
            state.db,
            sessionId: 'session-a',
            admissionId: sourceAdmissionId,
          ),
        ),
      ],
    );
    runtime.pendingInputs.acknowledgeStopOutcome(
      'session-a',
      saved.stopRequestId,
      recoveryOwnerToken: 'owner-token',
    );
    return state.db
        .select(
          'SELECT grant_id FROM attachment_recovery_grants '
          'WHERE source_admission_id = ?',
          [sourceAdmissionId],
        )
        .single['grant_id'] as String;
  }

  Future<Map<String, dynamic>> admit(
    Map<String, dynamic> payload,
  ) async {
    Map<String, dynamic>? envelope;
    await handler.handle(
      CanonicalEvent(
        type: 'attachment.admit',
        sessionId: 'session-a',
        payload: payload,
      ),
      (emitted) async => envelope = emitted,
    );
    return (envelope!['payload'] as Map).cast<String, dynamic>();
  }

  test('a recovery-only entry admits staged files without bytes', () async {
    final first = await stageFile('source-1', 'one.txt');
    final second = await stageFile('source-1', 'two.txt');
    final grantId = mintGrant('stop-1', 'source-1');

    final result = await admit({
      'request_id': 'request-2',
      'recovery_owner_token': 'owner-token',
      'attachments': [
        {
          'recovery': {'grant_id': grantId},
          'attachment_ids': [first, second],
        },
      ],
    });

    expect(result['outcome'], 'accepted');
    expect(result['attachment_ids'], [first, second]);
    final rows = state.db.select(
      'SELECT attachment_id FROM user_attachments '
      "WHERE admission_id = 'request-2'",
    );
    expect(rows.map((row) => row['attachment_id']).toSet(), {first, second});
  });

  test('wrong actor and malformed shapes are typed whole-admission refusals', () async {
    final first = await stageFile('source-1', 'one.txt');
    final grantId = mintGrant('stop-1', 'source-1');

    final wrongActor = await admit({
      'request_id': 'request-2',
      'recovery_owner_token': 'other-token',
      'attachments': [
        {
          'recovery': {'grant_id': grantId},
          'attachment_ids': [first],
        },
      ],
    });
    expect(wrongActor['outcome'], 'recovery_grant_invalid');

    // An old daemon sees any unknown key as invalid_request; the client keeps
    // the draft for both codes.
    final mixed = await admit({
      'request_id': 'request-3',
      'recovery_owner_token': 'owner-token',
      'attachments': [
        {
          'recovery': {'grant_id': grantId},
          'attachment_ids': [first],
          'data_base64': '',
        },
      ],
    });
    expect(mixed['outcome'], 'invalid_request');

    expect(
      state.db.select(
        'SELECT admission_id FROM user_attachments WHERE attachment_id = ?',
        [first],
      ).single['admission_id'],
      'source-1',
    );
    expect(
      state.db.select(
        'SELECT consumed_at FROM attachment_recovery_grants WHERE grant_id = ?',
        [grantId],
      ).single['consumed_at'],
      isNull,
    );
  });

  test('a duplicated grant in one command rolls the whole batch back', () async {
    final first = await stageFile('source-1', 'one.txt');
    final grantId = mintGrant('stop-1', 'source-1');

    final result = await admit({
      'request_id': 'request-2',
      'recovery_owner_token': 'owner-token',
      'attachments': [
        {
          'recovery': {'grant_id': grantId},
          'attachment_ids': [first],
        },
        {
          'recovery': {'grant_id': grantId},
          'attachment_ids': [first],
        },
      ],
    });

    expect(result['outcome'], 'recovery_grant_invalid');
    expect(
      state.db.select(
        'SELECT admission_id FROM user_attachments WHERE attachment_id = ?',
        [first],
      ).single['admission_id'],
      'source-1',
    );
    expect(
      state.db.select(
        'SELECT consumed_at FROM attachment_recovery_grants WHERE grant_id = ?',
        [grantId],
      ).single['consumed_at'],
      isNull,
    );
  });

  test('new bytes and recovered files keep entry order in one submit', () async {
    final recovered = await stageFile('source-1', 'old.txt');
    final grantId = mintGrant('stop-1', 'source-1');
    final bytes = utf8.encode('new');

    final result = await admit({
      'request_id': 'request-2',
      'recovery_owner_token': 'owner-token',
      'attachments': [
        {
          'name': 'new.txt',
          'size_bytes': bytes.length,
          'sha256': sha256.convert(bytes).toString(),
          'data_base64': base64Encode(bytes),
        },
        {
          'recovery': {'grant_id': grantId},
          'attachment_ids': [recovered],
        },
      ],
    });

    expect(result['outcome'], 'accepted');
    expect((result['attachment_ids'] as List).last, recovered);
  });

  test('a refused turn keeps the grant re-admittable', () async {
    final first = await stageFile('source-1', 'one.txt');
    final grantId = mintGrant('stop-1', 'source-1');

    Future<Map<String, dynamic>> submit(String requestId) => admit({
      'request_id': requestId,
      'recovery_owner_token': 'owner-token',
      'attachments': [
        {
          'recovery': {'grant_id': grantId},
          'attachment_ids': [first],
        },
      ],
    });

    expect((await submit('request-2'))['outcome'], 'accepted');
    // The daemon refused the turn (busy), the socket died before `think`, or
    // the reply was lost: nothing durable accepted request-2.
    expect(
      state.db.select(
        'SELECT consumed_at, reserved_by_request_id '
        'FROM attachment_recovery_grants WHERE grant_id = ?',
        [grantId],
      ).single['consumed_at'],
      isNull,
    );

    final retry = await submit('request-3');
    expect(
      retry['outcome'],
      'accepted',
      reason: 'a turn that never became durable must not burn the grant',
    );
    expect(retry['attachment_ids'], [first]);
    expect(
      state.db.select(
        'SELECT admitted.admission_id FROM user_attachments admitted '
        'WHERE admitted.attachment_id = ?',
        [first],
      ).single['admission_id'],
      'request-3',
    );
  });

  test('a durably accepted turn spends the grant exactly once', () async {
    final first = await stageFile('source-1', 'one.txt');
    final grantId = mintGrant('stop-1', 'source-1');

    final result = await admit({
      'request_id': 'request-2',
      'recovery_owner_token': 'owner-token',
      'attachments': [
        {
          'recovery': {'grant_id': grantId},
          'attachment_ids': [first],
        },
      ],
    });
    expect(result['outcome'], 'accepted');

    runtime.pendingInputs.insertPending(
      sessionId: 'session-a',
      requestId: 'request-2',
      runId: 'run-1',
      generation: 1,
      text: 'hello',
      receivedAt: DateTime.utc(2026, 7, 15, 10),
    );
    final consumed = state.db.select(
      'SELECT consumed_at, consumed_by_request_id '
      'FROM attachment_recovery_grants WHERE grant_id = ?',
      [grantId],
    ).single;
    expect(consumed['consumed_at'], isNotNull);
    expect(consumed['consumed_by_request_id'], 'request-2');

    final retry = await admit({
      'request_id': 'request-3',
      'recovery_owner_token': 'owner-token',
      'attachments': [
        {
          'recovery': {'grant_id': grantId},
          'attachment_ids': [first],
        },
      ],
    });
    expect(retry['outcome'], 'recovery_grant_invalid');
  });

  test('the aggregate limit spans every grant and byte entry', () async {
    final first = await stageFile('source-1', 'one.txt');
    final second = await stageFile('source-1', 'two.txt');
    final third = await stageFile('source-1', 'three.txt');
    final otherOne = await stageFile('source-2', 'four.txt');
    final otherTwo = await stageFile('source-2', 'five.txt');
    final firstGrant = mintGrant('stop-1', 'source-1');
    final secondGrant = mintGrant('stop-2', 'source-2');

    final refused = await admit({
      'request_id': 'request-2',
      'recovery_owner_token': 'owner-token',
      'attachments': [
        {
          'recovery': {'grant_id': firstGrant},
          'attachment_ids': [first, second, third],
        },
        {
          'recovery': {'grant_id': secondGrant},
          'attachment_ids': [otherOne, otherTwo],
        },
      ],
    });
    expect(refused['outcome'], 'recovery_limit_exceeded');
    // The refusal rolls the reservation back; no row or grant state is lost.
    expect(
      state.db
          .select(
            'SELECT admission_id FROM user_attachments WHERE attachment_id = ?',
            [first],
          )
          .single['admission_id'],
      'source-1',
    );
    expect(
      state.db.select(
        'SELECT consumed_at, reserved_by_request_id '
        'FROM attachment_recovery_grants WHERE grant_id = ?',
        [firstGrant],
      ).single['reserved_by_request_id'],
      isNull,
    );

    final retry = await admit({
      'request_id': 'request-3',
      'recovery_owner_token': 'owner-token',
      'attachments': [
        {
          'recovery': {'grant_id': firstGrant},
          'attachment_ids': [first, second, third],
        },
      ],
    });
    expect(retry['outcome'], 'accepted');
    expect(retry['attachment_ids'], [first, second, third]);
  });

  test('an old snapshot after re-admission resolves text only', () async {
    final first = await stageFile('source-1', 'one.txt');
    final grantId = mintGrant('stop-1', 'source-1');

    expect(
      (await admit({
        'request_id': 'request-2',
        'recovery_owner_token': 'owner-token',
        'attachments': [
          {
            'recovery': {'grant_id': grantId},
            'attachment_ids': [first],
          },
        ],
      }))['outcome'],
      'accepted',
    );

    // A later Stop built from the original snapshot may not re-list moved rows.
    expect(
      recoveryAttachmentsForAdmission(
        state.db,
        sessionId: 'session-a',
        admissionId: 'source-1',
      ),
      isEmpty,
    );
  });

  test('an expired reservation is a typed refusal and strands nothing new', () async {
    final first = await stageFile('source-1', 'one.txt');
    final grantId = mintGrant('stop-1', 'source-1');

    expect(
      (await admit({
        'request_id': 'request-2',
        'recovery_owner_token': 'owner-token',
        'attachments': [
          {
            'recovery': {'grant_id': grantId},
            'attachment_ids': [first],
          },
        ],
      }))['outcome'],
      'accepted',
    );
    // No durable acceptance happened, so the reservation is still open.
    state.db.execute(
      'UPDATE attachment_recovery_grants SET expires_at = ? WHERE grant_id = ?',
      [DateTime.utc(2000).toIso8601String(), grantId],
    );

    final expired = await admit({
      'request_id': 'request-3',
      'recovery_owner_token': 'owner-token',
      'attachments': [
        {
          'recovery': {'grant_id': grantId},
          'attachment_ids': [first],
        },
      ],
    });

    expect(expired['outcome'], 'recovery_grant_expired');
    expect(expired.containsKey('attachment_ids'), isFalse);
    // Precision: an expired grant never silently succeeds, never consumes, and
    // never moves or deletes the row it still reserves.
    final grant = state.db.select(
      'SELECT consumed_at, reserved_by_request_id '
      'FROM attachment_recovery_grants WHERE grant_id = ?',
      [grantId],
    ).single;
    expect(grant['consumed_at'], isNull);
    expect(grant['reserved_by_request_id'], 'request-2');
    expect(
      state.db
          .select(
            'SELECT admission_id FROM user_attachments WHERE attachment_id = ?',
            [first],
          )
          .single['admission_id'],
      'request-2',
    );
  });
}
