import 'dart:io';

import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:sanad_dev/src/infrastructure/secure_runtime_file.dart';
import 'package:test/test.dart';

import '../support/test_admission_ledger_fixtures.dart';

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('sanad-admission-pending-');
  });

  tearDown(() async {
    try {
      if (await root.exists()) await root.delete(recursive: true);
    } on Object {
      // Best-effort cleanup of a test-owned fixture.
    }
  });

  TestAdmissionLedgerDocument pendingDocument({
    required int pid,
    required String identity,
  }) => TestAdmissionLedgerDocument(
    nextTicket: 2,
    reservations: const [],
    pending: [
      TestAdmissionLedgerPending(
        ticket: 1,
        runId: 'waiting-run',
        kind: 'probe',
        minCores: 9,
        minMemoryBytes: 9 * admissionGib,
        requestedAt: DateTime.now(),
        ownerPid: pid,
        ownerIdentity: identity,
      ),
    ],
  );

  test('a pending ticket is dropped at once when its owner process is gone',
      () async {
    final ledgerRoot = TestAdmissionLedgerRoot(root.path);
    await secureRuntimeAtomicWrite(
      ledgerRoot.directory,
      ledgerRoot.ledgerFile,
      pendingDocument(pid: 555, identity: 'start-1 cmd').toJsonString(),
    );
    final admission = admissionLedger(
      root,
      probe: (target, {group = false}) => TestAdmissionProcessState.gone,
    );
    final outcome = await admission.admit(
      runId: 'runner',
      kind: 'probe',
      proposals: const [admissionProposal],
    );
    expect(outcome.admitted, isTrue, reason: '${outcome.waitReason}');
    expect((await admission.snapshot()).pending, isEmpty);
    await outcome.lease!.release();
  });

  test('a pending ticket whose pid was reused is dropped, a live owner keeps it',
      () async {
    final ledgerRoot = TestAdmissionLedgerRoot(root.path);
    await secureRuntimeAtomicWrite(
      ledgerRoot.directory,
      ledgerRoot.ledgerFile,
      pendingDocument(pid: 555, identity: 'start-1 cmd').toJsonString(),
    );
    var identity = 'start-2 other';
    final admission = admissionLedger(
      root,
      free: 13 * admissionGib,
      probe: (target, {group = false}) => TestAdmissionProcessState.alive,
      processIdentity: (target) async => target == 555 ? identity : null,
    );
    final reused = await admission.admit(
      runId: 'runner',
      kind: 'probe',
      proposals: const [admissionProposal],
    );
    expect(reused.admitted, isTrue, reason: '${reused.waitReason}');
    expect((await admission.snapshot()).pending, isEmpty);
    await reused.lease!.release();

    await secureRuntimeAtomicWrite(
      ledgerRoot.directory,
      ledgerRoot.ledgerFile,
      pendingDocument(pid: 555, identity: 'start-1 cmd').toJsonString(),
    );
    identity = 'start-1 cmd';
    final live = await admission.admit(
      runId: 'runner',
      kind: 'probe',
      proposals: const [admissionProposal],
    );
    expect(live.admitted, isFalse);
    expect(live.waitReason, contains('pending-order'));
    expect((await admission.snapshot()).pending, hasLength(1));
  });
}
