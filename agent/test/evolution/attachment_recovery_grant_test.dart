import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:sanad_agent/evolution/attachments/attachment_recovery_grant.dart';
import 'package:sanad_agent/evolution/attachments/attachment_store.dart';
import 'package:sanad_agent/evolution/attachments/recovery_attachments.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/models/stop_recovery_outcome.dart';
import 'package:test/test.dart';

void main() {
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository runtime;
  late AttachmentStore store;
  late Directory home;

  setUp(() async {
    state = AgentStateDatabase.inMemory();
    runtime = PersistedRuntimeStateRepository(state.db);
    home = Directory.systemTemp.createTempSync('recovery_grant_');
    store = AttachmentStore(state, stateHome: home.path);
    await store.initialize();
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

  Future<String> stageFile(
    String sessionId,
    String admissionId,
    String name,
  ) async {
    final bytes = List<int>.generate(8, (i) => i);
    final upload = await store.create(
      fileName: name,
      expectedSize: bytes.length,
      expectedSha256: sha256.convert(bytes).toString(),
    );
    await store.write(upload, bytes);
    final attachment = await store.commit(
      upload,
      sessionId: sessionId,
      admissionId: admissionId,
    );
    return attachment.id;
  }

  String mintGrant({
    required String stopRequestId,
    required String sourceAdmissionId,
    String sessionId = 'session-a',
    String owner = 'owner-token',
  }) {
    final saved = runtime.pendingInputs.saveStopOutcome(
      sessionId: sessionId,
      stopRequestId: stopRequestId,
      claimRequired: true,
      recoveryOwnerToken: owner,
      items: [
        StopRecoveryItem(
          requestId: sourceAdmissionId,
          source: 'pending_steer',
          text: 'hello',
          receivedAt: DateTime.utc(2026, 7, 15, 10),
          attachments: recoveryAttachmentsForAdmission(
            state.db,
            sessionId: sessionId,
            admissionId: sourceAdmissionId,
          ),
        ),
      ],
    );
    expect(
      runtime.pendingInputs.acknowledgeStopOutcome(
        sessionId,
        saved.stopRequestId,
        recoveryOwnerToken: owner,
      ),
      isTrue,
    );
    return state.db
        .select(
          'SELECT grant_id FROM attachment_recovery_grants '
          'WHERE session_id = ? AND source_admission_id = ?',
          [sessionId, sourceAdmissionId],
        )
        .single['grant_id'] as String;
  }

  test('acknowledgement mints a durable grant before wiping items', () async {
    final first = await stageFile('session-a', 'source-1', 'one.txt');
    final second = await stageFile('session-a', 'source-1', 'two.txt');
    final saved = runtime.pendingInputs.saveStopOutcome(
      sessionId: 'session-a',
      stopRequestId: 'stop-1',
      claimRequired: true,
      recoveryOwnerToken: 'owner-token',
      items: [
        StopRecoveryItem(
          requestId: 'source-1',
          source: 'pending_steer',
          text: 'hello',
          receivedAt: DateTime.utc(2026, 7, 15, 10),
          attachments: recoveryAttachmentsForAdmission(
            state.db,
            sessionId: 'session-a',
            admissionId: 'source-1',
          ),
        ),
      ],
    );

    expect(
      runtime.pendingInputs.acknowledgeStopOutcome(
        'session-a',
        saved.stopRequestId,
        recoveryOwnerToken: 'owner-token',
      ),
      isTrue,
    );
    final row = state.db.select(
      'SELECT items_json FROM session_stop_recovery_outcomes '
      'WHERE stop_request_id = ?',
      ['stop-1'],
    ).single;
    expect(row['items_json'], '[]');
    final grants = state.db.select(
      'SELECT attachment_ids_json, consumed_at FROM attachment_recovery_grants',
    );
    expect(grants.length, 1);
    expect(
      jsonDecode(grants.single['attachment_ids_json'] as String),
      [first, second],
    );
    expect(grants.single['consumed_at'], isNull);

    // Acknowledging again is idempotent and cannot mint a second grant.
    expect(
      runtime.pendingInputs.acknowledgeStopOutcome(
        'session-a',
        'stop-1',
        recoveryOwnerToken: 'owner-token',
      ),
      isTrue,
    );
    expect(
      state.db.select('SELECT grant_id FROM attachment_recovery_grants').length,
      1,
    );
  });

  test('kept files move without touching bytes and discards disappear', () async {
    final first = await stageFile('session-a', 'source-1', 'one.txt');
    final second = await stageFile('session-a', 'source-1', 'two.txt');
    final third = await stageFile('session-a', 'source-1', 'three.txt');
    final grantId = mintGrant(
      stopRequestId: 'stop-1',
      sourceAdmissionId: 'source-1',
    );
    final pathsBefore = {
      for (final row in state.db.select(
        'SELECT attachment_id, relative_path FROM user_attachments',
      ))
        row['attachment_id'] as String: row['relative_path'] as String,
    };

    final admitted = admitRecoveryGrants(
      state: state,
      store: store,
      sessionId: 'session-a',
      actorId: 'owner-token',
      targetAdmissionId: 'request-2',
      entries: [
        (grantId: grantId, keptIds: [first, third]),
      ],
    );
    expect(admitted.map((attachment) => attachment.id), [first, third]);
    final rows = state.db.select(
      'SELECT attachment_id, admission_id, relative_path, status '
      'FROM user_attachments ORDER BY attachment_id',
    );
    expect(rows.map((row) => row['attachment_id']).toSet(), {first, third});
    expect(rows.every((row) => row['admission_id'] == 'request-2'), isTrue);
    expect(rows.every((row) => row['status'] == 'staged'), isTrue);
    for (final row in rows) {
      expect(
        row['relative_path'],
        pathsBefore[row['attachment_id']],
        reason: 're-admission must not rewrite stored bytes',
      );
      expect(
        File('${home.path}/attachments/${row['relative_path']}').existsSync(),
        isTrue,
      );
    }
    expect(
      File('${home.path}/attachments/${pathsBefore[second]}').existsSync(),
      isFalse,
    );
    final grant = state.db.select(
      'SELECT consumed_at, consumed_by_request_id, reserved_by_request_id '
      'FROM attachment_recovery_grants WHERE grant_id = ?',
      [grantId],
    ).single;
    expect(
      grant['consumed_at'],
      isNull,
      reason: 'admission reserves; only a durably accepted turn consumes',
    );
    expect(grant['reserved_by_request_id'], 'request-2');

    // A retry before any durable acceptance re-reserves the same rows from the
    // previous reservation instead of failing, so a refused or lost turn is
    // recoverable.
    final retried = admitRecoveryGrants(
      state: state,
      store: store,
      sessionId: 'session-a',
      actorId: 'owner-token',
      targetAdmissionId: 'request-3',
      entries: [
        (grantId: grantId, keptIds: [first]),
      ],
    );
    expect(retried.map((attachment) => attachment.id), [first]);
    expect(
      state.db
          .select(
            'SELECT admission_id FROM user_attachments WHERE attachment_id = ?',
            [first],
          )
          .single['admission_id'],
      'request-3',
    );

    // Durably accepting the turn is what spends the grant.
    state.transaction((tx) {
      expect(
        consumeRecoveryReservations(
          tx,
          sessionId: 'session-a',
          requestId: 'request-3',
        ),
        1,
      );
      return null;
    });
    expect(
      () => admitRecoveryGrants(
        state: state,
        store: store,
        sessionId: 'session-a',
        actorId: 'owner-token',
        targetAdmissionId: 'request-4',
        entries: [
          (grantId: grantId, keptIds: [first]),
        ],
      ),
      throwsA(
        isA<RecoveryGrantFailure>().having(
          (failure) => failure.code,
          'code',
          recoveryGrantInvalid,
        ),
      ),
    );
  });

  test('wrong actor or session is refused without moving rows', () async {
    final first = await stageFile('session-a', 'source-1', 'one.txt');
    final grantId = mintGrant(
      stopRequestId: 'stop-1',
      sourceAdmissionId: 'source-1',
    );
    for (final attempt in [
      (sessionId: 'session-a', actorId: 'other-token', target: 'request-2'),
      (sessionId: 'session-b', actorId: 'owner-token', target: 'request-2'),
    ]) {
      expect(
        () => admitRecoveryGrants(
          state: state,
          store: store,
          sessionId: attempt.sessionId,
          actorId: attempt.actorId,
          targetAdmissionId: attempt.target,
          entries: [
            (grantId: grantId, keptIds: [first]),
          ],
        ),
        throwsA(
          isA<RecoveryGrantFailure>().having(
            (failure) => failure.code,
            'code',
            recoveryGrantInvalid,
          ),
        ),
      );
    }
    final row = state.db.select(
      'SELECT admission_id FROM user_attachments WHERE attachment_id = ?',
      [first],
    ).single;
    expect(row['admission_id'], 'source-1');
    expect(
      state.db.select(
        'SELECT consumed_at FROM attachment_recovery_grants WHERE grant_id = ?',
        [grantId],
      ).single['consumed_at'],
      isNull,
    );
  });

  test('expired grants are refused and keep their rows', () async {
    final first = await stageFile('session-a', 'source-1', 'one.txt');
    final grantId = mintGrant(
      stopRequestId: 'stop-1',
      sourceAdmissionId: 'source-1',
    );
    state.db.execute(
      'UPDATE attachment_recovery_grants SET expires_at = ? WHERE grant_id = ?',
      [
        DateTime.utc(2026, 7, 15).toIso8601String(),
        grantId,
      ],
    );

    expect(
      () => admitRecoveryGrants(
        state: state,
        store: store,
        sessionId: 'session-a',
        actorId: 'owner-token',
        targetAdmissionId: 'request-2',
        entries: [
          (grantId: grantId, keptIds: [first]),
        ],
      ),
      throwsA(
        isA<RecoveryGrantFailure>().having(
          (failure) => failure.code,
          'code',
          recoveryGrantExpired,
        ),
      ),
    );
  });

  test('kept must be the granted positional subset', () async {
    final first = await stageFile('session-a', 'source-1', 'one.txt');
    final second = await stageFile('session-a', 'source-1', 'two.txt');
    final grantId = mintGrant(
      stopRequestId: 'stop-1',
      sourceAdmissionId: 'source-1',
    );
    expect(
      () => admitRecoveryGrants(
        state: state,
        store: store,
        sessionId: 'session-a',
        actorId: 'owner-token',
        targetAdmissionId: 'request-2',
        entries: [
          (grantId: grantId, keptIds: [second, first]),
        ],
      ),
      throwsA(isA<RecoveryGrantFailure>()),
    );
    expect(
      () => admitRecoveryGrants(
        state: state,
        store: store,
        sessionId: 'session-a',
        actorId: 'owner-token',
        targetAdmissionId: 'request-2',
        entries: [
          (grantId: grantId, keptIds: [first, first]),
        ],
      ),
      throwsA(isA<RecoveryGrantFailure>()),
    );
  });

  test('files beyond the per-message limit are refused before moving', () async {
    for (var i = 0; i < 5; i++) {
      await stageFile('session-a', 'source-1', 'file-$i.txt');
    }
    final grantId = mintGrant(
      stopRequestId: 'stop-1',
      sourceAdmissionId: 'source-1',
    );
    final ids = state.db
        .select(
          'SELECT attachment_id FROM user_attachments '
          'WHERE admission_id = ? ORDER BY created_at, attachment_id',
          ['source-1'],
        )
        .map((row) => row['attachment_id'] as String)
        .toList();
    expect(
      () => admitRecoveryGrants(
        state: state,
        store: store,
        sessionId: 'session-a',
        actorId: 'owner-token',
        targetAdmissionId: 'request-2',
        entries: [
          (grantId: grantId, keptIds: ids),
        ],
      ),
      throwsA(
        isA<RecoveryGrantFailure>().having(
          (failure) => failure.code,
          'code',
          recoveryLimitExceeded,
        ),
      ),
    );
    expect(
      state.db.select(
        'SELECT admission_id FROM user_attachments WHERE status = ?',
        ['staged'],
      ).every((row) => row['admission_id'] == 'source-1'),
      isTrue,
    );
  });

  test('a row admitted after minting is an ownership mismatch', () async {
    final first = await stageFile('session-a', 'source-1', 'one.txt');
    final grantId = mintGrant(
      stopRequestId: 'stop-1',
      sourceAdmissionId: 'source-1',
    );
    await stageFile('session-a', 'source-1', 'late.txt');
    expect(
      () => admitRecoveryGrants(
        state: state,
        store: store,
        sessionId: 'session-a',
        actorId: 'owner-token',
        targetAdmissionId: 'request-2',
        entries: [
          (grantId: grantId, keptIds: [first]),
        ],
      ),
      throwsA(
        isA<RecoveryGrantFailure>().having(
          (failure) => failure.code,
          'code',
          recoveryOwnershipMismatch,
        ),
      ),
    );
  });

  test('a lost acknowledgement response replays identical grants', () async {
    await stageFile('session-a', 'source-1', 'one.txt');
    runtime.pendingInputs.saveStopOutcome(
      sessionId: 'session-a',
      stopRequestId: 'stop-replay',
      claimRequired: true,
      recoveryOwnerToken: 'owner-token',
      items: [
        StopRecoveryItem(
          requestId: 'source-1',
          source: 'pending_steer',
          text: 'hello',
          receivedAt: DateTime.utc(2026, 7, 15, 10),
          attachments: recoveryAttachmentsForAdmission(
            state.db,
            sessionId: 'session-a',
            admissionId: 'source-1',
          ),
        ),
      ],
    );

    final first = runtime.pendingInputs.acknowledgeStopOutcomeWithGrants(
      'session-a',
      'stop-replay',
      recoveryOwnerToken: 'owner-token',
    );
    final replay = runtime.pendingInputs.acknowledgeStopOutcomeWithGrants(
      'session-a',
      'stop-replay',
      recoveryOwnerToken: 'owner-token',
    );

    expect(first.acknowledged, isTrue);
    expect(first.grants, hasLength(1));
    expect(replay.acknowledged, isTrue);
    expect(
      replay.grants.map((grant) => grant.grantId),
      first.grants.map((grant) => grant.grantId),
    );
    expect(
      state.db.select('SELECT grant_id FROM attachment_recovery_grants').length,
      1,
    );
  });

  test('a different actor cannot acknowledge or read grants', () async {
    await stageFile('session-a', 'source-1', 'one.txt');
    runtime.pendingInputs.saveStopOutcome(
      sessionId: 'session-a',
      stopRequestId: 'stop-actor',
      claimRequired: true,
      recoveryOwnerToken: 'owner-token',
      items: [
        StopRecoveryItem(
          requestId: 'source-1',
          source: 'pending_steer',
          text: 'hello',
          receivedAt: DateTime.utc(2026, 7, 15, 10),
          attachments: recoveryAttachmentsForAdmission(
            state.db,
            sessionId: 'session-a',
            admissionId: 'source-1',
          ),
        ),
      ],
    );

    final denied = runtime.pendingInputs.acknowledgeStopOutcomeWithGrants(
      'session-a',
      'stop-actor',
      recoveryOwnerToken: 'other-token',
    );
    expect(denied.acknowledged, isFalse);
    expect(denied.grants, isEmpty);
    expect(
      state.db
          .select('SELECT grant_id FROM attachment_recovery_grants')
          .isEmpty,
      isTrue,
    );
  });

  test('two recovery entries are atomic and ordered', () async {
    final a = await stageFile('session-a', 'source-1', 'a.txt');
    final b = await stageFile('session-a', 'source-2', 'b.txt');
    final firstGrant = mintGrant(
      stopRequestId: 'stop-1',
      sourceAdmissionId: 'source-1',
    );
    final secondGrant = mintGrant(
      stopRequestId: 'stop-2',
      sourceAdmissionId: 'source-2',
    );
    final admitted = admitRecoveryGrants(
      state: state,
      store: store,
      sessionId: 'session-a',
      actorId: 'owner-token',
      targetAdmissionId: 'request-2',
      entries: [
        (grantId: firstGrant, keptIds: [a]),
        (grantId: secondGrant, keptIds: [b]),
      ],
    );
    expect(admitted.map((attachment) => attachment.id), [a, b]);
    expect(
      state.db.select(
        'SELECT attachment_id FROM user_attachments '
        "WHERE admission_id = 'request-2' ORDER BY attachment_id",
      ).length,
      2,
    );
  });
}
