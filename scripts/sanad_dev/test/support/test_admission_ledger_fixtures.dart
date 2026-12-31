import 'dart:io';

import 'package:sanad_dev/sanad_dev_cli.dart';

const int admissionGib = 1024 * 1024 * 1024;

const TestAdmissionProposal admissionProposal = TestAdmissionProposal(
  kind: 'probe',
  ceiling: 1,
);

/// One throwaway admission ledger rooted at [root], with a probe cost table
/// and injectable capacity, retry, clock and process evidence.
TestAdmissionLedger admissionLedger(
  Directory root, {
  int cores = 10,
  double load = 0,
  int free = 12 * admissionGib,
  int total = 16 * admissionGib,
  int costCores = 1,
  int costMemory = admissionGib,
  int costConcurrency = 1,
  int? pressure,
  TestAdmissionRetry retry = const TestAdmissionRetry(
    attempts: 1,
    delay: Duration.zero,
  ),
  Future<void> Function(Duration duration)? sleep,
  DateTime Function()? now,
  TestAdmissionProcessProbe? probe,
  TestAdmissionEscapedWorkProbe? escapedWorkProbe,
  Future<String?> Function(int pid)? processIdentity,
}) => TestAdmissionLedger(
  root: TestAdmissionLedgerRoot(root.path),
  readCapacity: () => TestQueueSystemCapacity(
    cpuCores: cores,
    loadAverage: load,
    freeMemoryBytes: free,
    totalMemoryBytes: total,
    memoryPressureLevel: pressure,
  ),
  costTable: TestAdmissionCostTable(
    costs: {
      'probe': TestAdmissionCost(
        kind: 'probe',
        cores: costCores,
        memoryBytes: costMemory,
        testerConcurrency: costConcurrency,
      ),
    },
  ),
  retry: retry,
  sleep: sleep ?? (_) async {},
  now: now,
  probe:
      probe ?? (target, {group = false}) => TestAdmissionProcessState.alive,
  escapedWorkProbe:
      escapedWorkProbe ?? (_) async => TestAdmissionProcessState.gone,
  processIdentity: processIdentity ?? (_) async => null,
);

/// The run ids currently reserved in [admission]'s ledger.
Future<List<String>> reservationIds(TestAdmissionLedger admission) async =>
    (await admission.snapshot()).reservations
        .map((entry) => entry.runId)
        .toList();
