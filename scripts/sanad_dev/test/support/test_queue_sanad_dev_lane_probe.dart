import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';

const _idleCapacity = TestQueueSystemCapacity(
  cpuCores: 4,
  loadAverage: 0.1,
  freeMemoryBytes: 8 * 1024 * 1024 * 1024,
  totalMemoryBytes: 16 * 1024 * 1024 * 1024,
);

/// Runs the production sanad-dev lane against a fake `fvm` on PATH and writes
/// the invocation boundary evidence to a JSON file for the owning test.
Future<void> main(List<String> args) async {
  final root = args[0];
  final resultPath = args[1];
  final fakeLogPath = args[2];
  final tmpRoot = args[3];
  final baseSha = args[4];
  final candidateSha = args[5];
  final context = TestQueueContext(
    workspaceRoot: root,
    primaryRoot: root,
    commonDir: p.join(root, '.git'),
  );
  await setTestQueueTmpRoot(context, tmpRoot);
  final logs = <String>[];
  // Throwaway ledger root: the live ledger under the real user home is never
  // touched by a test.
  final admissionRoot = await Directory.systemTemp.createTemp(
    'sanad-admission-',
  );
  final TestQueueLaneOutcome outcome;
  try {
    outcome = await executeTestQueueLanes(
      context: context,
      job: TestQueueJob(
        id: 11,
        branch: 'feat',
        requestedLanes: const ['sanad-dev'],
        status: 'running',
        enqueuedAt: '',
        base: baseSha,
        candidate: candidateSha,
      ),
      candidateWorktree: context.candidateWorktreePath,
      baseSha: baseSha,
      candidateSha: candidateSha,
      lanes: const ['sanad-dev'],
      log: logs.add,
      admissionLedger: TestAdmissionLedger(
        root: TestAdmissionLedgerRoot(admissionRoot.path),
        readCapacity: () => _idleCapacity,
        retry: const TestAdmissionRetry(attempts: 1),
        sleep: (_) async {},
      ),
    );
  } finally {
    await admissionRoot.delete(recursive: true);
  }
  final invocations = await File(fakeLogPath).exists()
      ? await File(fakeLogPath).readAsLines()
      : const <String>[];
  await File(resultPath).writeAsString(
    jsonEncode({
      'passed': outcome.passed,
      'flakes': [for (final flake in outcome.flakes) flake.file],
      'failingFiles': outcome.failingFiles,
      'invocations': invocations,
      'logs': logs,
    }),
  );
}
