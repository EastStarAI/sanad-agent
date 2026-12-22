import 'dart:convert';
import 'dart:io';

import 'package:sanad_dev/sanad_dev_cli.dart';

const int _gib = 1024 * 1024 * 1024;

/// Multi-process probe for the admission ledger.
///
/// `admit` takes one reservation with injected capacity, prints one JSON
/// result line, holds, and releases. `churn` admits and releases in a loop so a
/// parent can kill it mid-transaction and inspect the durable ledger.
Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln('usage: probe admit|churn --root <dir> ...');
    exitCode = 64;
    return;
  }
  final command = args.first;
  final options = _options(args.skip(1).toList());
  switch (command) {
    case 'admit':
      await _admit(options);
    case 'churn':
      await _churn(options);
    default:
      stderr.writeln('unknown command: $command');
      exitCode = 64;
  }
}

Future<void> _admit(Map<String, String> options) async {
  final ledger = _ledger(options);
  final startAt = int.tryParse(options['start-at'] ?? '');
  if (startAt != null) {
    final wait = startAt - DateTime.now().millisecondsSinceEpoch;
    if (wait > 0) await Future<void>.delayed(Duration(milliseconds: wait));
  }
  final runId = options['run'] ?? 'probe';
  final outcome = await ledger.admit(
    runId: runId,
    kind: options['kind'] ?? 'runner',
    proposals: const [TestAdmissionProposal(kind: 'probe', ceiling: 1)],
    processGroupId: int.tryParse(options['pgid'] ?? ''),
    workMarker: options['marker'],
  );
  final grantedAt = DateTime.now().millisecondsSinceEpoch;
  final snapshot = await ledger.snapshot();
  final hold = int.tryParse(options['hold'] ?? '') ?? 0;
  if (hold > 0) await Future<void>.delayed(Duration(milliseconds: hold));
  await outcome.lease?.release();
  stdout.writeln(
    jsonEncode({
      'run': runId,
      'admitted': outcome.admitted,
      'cores': outcome.lease?.cores ?? 0,
      'memory': outcome.lease?.memoryBytes ?? 0,
      'outstanding_cores': snapshot.outstanding.cores,
      'outstanding_memory': snapshot.outstanding.memoryBytes,
      'reservations': snapshot.reservations.length,
      'wait': outcome.waitReason,
      'attempts': outcome.attempts,
      'ts_grant': grantedAt,
      'ts_release': DateTime.now().millisecondsSinceEpoch,
    }),
  );
  await stdout.flush();
}

Future<void> _churn(Map<String, String> options) async {
  final ledger = _ledger(options);
  final iterations = int.tryParse(options['iterations'] ?? '') ?? 100000;
  for (var index = 0; index < iterations; index++) {
    final outcome = await ledger.admit(
      runId: 'churn-$index',
      kind: 'runner',
      proposals: const [TestAdmissionProposal(kind: 'probe', ceiling: 1)],
    );
    await outcome.lease?.release();
  }
}

TestAdmissionLedger _ledger(Map<String, String> options) {
  final costCores = int.tryParse(options['cost-cores'] ?? '') ?? 1;
  final costMemory = int.tryParse(options['cost-memory'] ?? '') ?? _gib;
  return TestAdmissionLedger(
    root: TestAdmissionLedgerRoot(options['root'] ?? ''),
    readCapacity: () => TestQueueSystemCapacity(
      cpuCores: int.tryParse(options['cores'] ?? '') ?? 10,
      loadAverage: double.tryParse(options['load'] ?? '') ?? 0,
      freeMemoryBytes: int.tryParse(options['free'] ?? '') ?? 12 * _gib,
      totalMemoryBytes: int.tryParse(options['total'] ?? '') ?? 16 * _gib,
      memoryPressureLevel: int.tryParse(options['pressure'] ?? ''),
    ),
    costTable: TestAdmissionCostTable(
      costs: {
        'probe': TestAdmissionCost(
          kind: 'probe',
          cores: costCores,
          memoryBytes: costMemory,
        ),
      },
    ),
    retry: TestAdmissionRetry(
      attempts: int.tryParse(options['attempts'] ?? '') ?? 1,
      delay: Duration(milliseconds: int.tryParse(options['delay'] ?? '') ?? 20),
    ),
  );
}

Map<String, String> _options(List<String> args) {
  final options = <String, String>{};
  for (var index = 0; index < args.length; index++) {
    final arg = args[index];
    if (!arg.startsWith('--')) continue;
    final key = arg.substring(2);
    final value = index + 1 < args.length ? args[index + 1] : '';
    options[key] = value;
    index++;
  }
  return options;
}
