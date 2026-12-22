
import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:test/test.dart';

const int _gib = 1024 * 1024 * 1024;

void main() {
  group('admission decision', () {
    TestQueueSystemCapacity capacity({
      int cores = 10,
      double load = 0,
      int available = 12 * _gib,
      int total = 16 * _gib,
      int? pressure,
      List<String> problems = const [],
    }) => TestQueueSystemCapacity(
      cpuCores: cores,
      loadAverage: load,
      freeMemoryBytes: available,
      totalMemoryBytes: total,
      memoryPressureLevel: pressure,
      problems: problems,
    );

    test(
      'idle 10-core/16 GiB with 12 GiB available grants four 2 GiB workers',
      () {
        final decision = decideTestAdmission(
          capacity: capacity(),
          costTable: testAdmissionDefaultCostTable,
          proposals: const [TestAdmissionProposal(kind: 'client')],
        );
        expect(decision.admitted, isTrue);
        // 8.8 GiB after reserve fits four 2 GiB workers: two runs at the
        // measured tester concurrency 2.
        expect(decision.workers, 4);
        expect(decision.runs, 2);
        expect(decision.testerConcurrency, 2);
      },
    );

    test('load-bound machine grants four nominal one-core slots', () {
      final decision = decideTestAdmission(
        capacity: capacity(load: 6),
        costTable: const TestAdmissionCostTable(
          costs: {
            'agent': TestAdmissionCost(
              kind: 'agent',
              cores: 1,
              memoryBytes: 2 * _gib,
            ),
          },
        ),
        proposals: const [TestAdmissionProposal(kind: 'agent')],
      );
      expect(decision.cpuBudget, 4);
      expect(decision.runs, 4);
    });

    test('4 GiB after reserve grants two 2 GiB workers with enough CPU', () {
      // 4 GiB + the 3.2 GiB reserve leaves exactly 4 GiB of budget.
      final decision = decideTestAdmission(
        capacity: capacity(available: 4 * _gib + 3435973837),
        costTable: const TestAdmissionCostTable(
          costs: {
            'client': TestAdmissionCost(
              kind: 'client',
              cores: 1,
              memoryBytes: 2 * _gib,
            ),
          },
        ),
        proposals: const [TestAdmissionProposal(kind: 'client')],
      );
      expect(decision.memoryBudget, 4 * _gib);
      expect(decision.workers, 2);
    });

    test('memory reserve is proportional with a 2 GiB floor', () {
      // 20% of 16 GiB is the 3435973837 bytes recorded in queue jobs 38/40;
      // a small machine keeps the 2 GiB floor instead of 20% of its memory.
      final sixteen = decideTestAdmission(
        capacity: capacity(available: 12 * _gib, total: 16 * _gib),
        costTable: testAdmissionDefaultCostTable,
        proposals: const [],
      );
      expect(sixteen.memoryReserveBytes, 3435973837);
      final eight = decideTestAdmission(
        capacity: capacity(available: 6 * _gib, total: 8 * _gib),
        costTable: testAdmissionDefaultCostTable,
        proposals: const [],
      );
      expect(eight.memoryReserveBytes, 2 * _gib);
    });

    test('below reserve, malformed or unknown readings deny with a reason', () {
      final below = decideTestAdmission(
        capacity: capacity(available: 2 * _gib),
        costTable: testAdmissionDefaultCostTable,
        proposals: const [TestAdmissionProposal(kind: 'client')],
      );
      expect(below.admitted, isFalse);
      expect(below.waitReason, contains('memory-exhausted'));
      // A denial still reports the real budgets it measured.
      expect(below.cpuBudget, 10);
      expect(below.memoryBudget, 0);
      expect(below.memoryReserveBytes, 3435973837);

      final unknown = decideTestAdmission(
        capacity: const TestQueueSystemCapacity(
          cpuCores: 10,
          loadAverage: null,
          freeMemoryBytes: null,
          totalMemoryBytes: null,
          problems: ['probe-failed'],
        ),
        costTable: testAdmissionDefaultCostTable,
        proposals: const [TestAdmissionProposal(kind: 'client')],
      );
      expect(unknown.admitted, isFalse);
      expect(unknown.waitReason, contains('capacity-unavailable'));
    });

    test('no minimum of one worker is forced when nothing fits', () {
      final decision = decideTestAdmission(
        capacity: capacity(cores: 1, load: 1),
        costTable: testAdmissionDefaultCostTable,
        proposals: const [TestAdmissionProposal(kind: 'client')],
      );
      expect(decision.runs, 0);
      expect(decision.workers, 0);
      expect(decision.waitReason, contains('cpu-exhausted'));
    });

    test(
      'mixed costs fit as a sum and unsupported cost never takes a grant',
      () {
        final decision = decideTestAdmission(
          capacity: capacity(cores: 5, available: 12 * _gib),
          costTable: const TestAdmissionCostTable(
            costs: {
              'client': TestAdmissionCost(
                kind: 'client',
                cores: 2,
                memoryBytes: 2 * _gib,
              ),
              'agent': TestAdmissionCost(
                kind: 'agent',
                cores: 1,
                memoryBytes: 1 * _gib,
              ),
              'unbounded': TestAdmissionCost(
                kind: 'unbounded',
                cores: 1,
                memoryBytes: 1 * _gib,
                bounded: false,
              ),
            },
          ),
          proposals: const [
            TestAdmissionProposal(kind: 'client', ceiling: 2),
            TestAdmissionProposal(kind: 'agent', ceiling: 2),
            TestAdmissionProposal(kind: 'unbounded'),
            TestAdmissionProposal(kind: 'missing'),
          ],
        );
        expect(decision.grants.map((grant) => grant.kind), ['client', 'agent']);
        expect(decision.waitReason, contains('unsupported-cost:unbounded'));
        expect(decision.waitReason, contains('unsupported-cost:missing'));
      },
    );

    test('the measured tester concurrency is charged before admission', () {
      TestAdmissionDecision sample(int concurrency) => decideTestAdmission(
        capacity: capacity(),
        costTable: TestAdmissionCostTable(
          costs: {
            'client': TestAdmissionCost(
              kind: 'client',
              cores: 1,
              memoryBytes: 2 * _gib,
              testerConcurrency: concurrency,
            ),
          },
        ),
        proposals: const [TestAdmissionProposal(kind: 'client')],
      );

      expect(sample(1).runs, 4);
      expect(sample(2).runs, 2);
      expect(sample(2).testerConcurrency, 2);
    });

    test('reservations are charged in full and never added back', () {
      TestAdmissionDecision sample(TestAdmissionReservation reservations) =>
          decideTestAdmission(
            capacity: capacity(),
            costTable: testAdmissionDefaultCostTable,
            reservations: reservations,
            proposals: const [TestAdmissionProposal(kind: 'client')],
          );

      final free = sample(const TestAdmissionReservation());
      final reserved = sample(
        const TestAdmissionReservation(cores: 4, memoryBytes: 4 * _gib),
      );
      expect(reserved.cpuBudget, free.cpuBudget - 4);
      expect(reserved.memoryBudget, free.memoryBudget - 4 * _gib);
      expect(reserved.workers, lessThan(free.workers));
      expect(reserved.describe(), contains('reserved_memory=${4 * _gib}'));
    });

    test('critical memory pressure vetoes admission with nominal headroom', () {
      final decision = decideTestAdmission(
        capacity: capacity(pressure: 4),
        costTable: testAdmissionDefaultCostTable,
        proposals: const [TestAdmissionProposal(kind: 'client')],
      );
      expect(decision.admitted, isFalse);
      expect(decision.waitReason, contains('memory-pressure-4'));
    });

    test('level 2 pressure admits exactly one run when nothing runs', () {
      final decision = decideTestAdmission(
        capacity: capacity(pressure: 2),
        costTable: testAdmissionDefaultCostTable,
        proposals: const [TestAdmissionProposal(kind: 'client')],
      );
      // The budget would fit two runs; level 2 holds it to one.
      expect(decision.admitted, isTrue);
      expect(decision.runs, 1);
    });

    test('level 2 pressure waits while another run is outstanding', () {
      final decision = decideTestAdmission(
        capacity: capacity(pressure: 2),
        costTable: testAdmissionDefaultCostTable,
        reservations: const TestAdmissionReservation(
          cores: 1,
          memoryBytes: _gib,
        ),
        proposals: const [TestAdmissionProposal(kind: 'client')],
      );
      expect(decision.admitted, isFalse);
      expect(decision.waitReason, contains('memory-pressure-2'));
      expect(decision.waitReason, contains('one run at a time'));
    });

    test('level 2 pressure without enough memory still refuses', () {
      final decision = decideTestAdmission(
        capacity: capacity(available: 2 * _gib, pressure: 2),
        costTable: testAdmissionDefaultCostTable,
        proposals: const [TestAdmissionProposal(kind: 'client')],
      );
      expect(decision.admitted, isFalse);
      expect(decision.waitReason, contains('memory-exhausted'));
    });

    test('level 1 pressure is unchanged', () {
      for (final pressure in [null, 1]) {
        final decision = decideTestAdmission(
          capacity: capacity(pressure: pressure),
          costTable: testAdmissionDefaultCostTable,
          proposals: const [TestAdmissionProposal(kind: 'client')],
        );
        expect(decision.runs, 2);
      }
    });

    test('a waiting request may resample; a grant is immutable', () {
      var available = 3 * _gib;
      final admission = TestQueueExecutionAdmission(
        readCapacity: () => capacity(available: available),
        costTable: testAdmissionDefaultCostTable,
        proposals: const [TestAdmissionProposal(kind: 'client')],
      );

      final denied = admission.resolve();
      expect(denied.admitted, isFalse);
      expect(admission.reads, 1);

      available = 12 * _gib;
      final granted = admission.resolve();
      expect(granted.admitted, isTrue);
      expect(admission.reads, 2);

      available = 3 * _gib;
      final again = admission.resolve();
      expect(again.workers, granted.workers);
      expect(admission.reads, 2);
    });

    test('bounded retry stops after its attempt budget', () async {
      var samples = 0;
      final decision = await waitForTestAdmission(
        sample: () {
          samples++;
          return decideTestAdmission(
            capacity: capacity(available: 0),
            costTable: testAdmissionDefaultCostTable,
            proposals: const [TestAdmissionProposal(kind: 'client')],
          );
        },
        retry: const TestAdmissionRetry(attempts: 3, delay: Duration.zero),
        sleep: (_) async {},
      );
      expect(samples, 3);
      expect(decision.admitted, isFalse);
    });

    test('queue execution maps a decision and reports denial', () {
      final idle = chooseTestQueueShardExecution(
        cpuCores: 10,
        loadAverage: 0.2,
        freeMemoryBytes: 12 * _gib,
        totalMemoryBytes: 16 * _gib,
      );
      expect(idle.denied, isFalse);
      expect(idle.concurrency, 4);
      expect(idle.runLanesSequentially, isFalse);

      final denied = chooseTestQueueShardExecution(
        cpuCores: 10,
        loadAverage: 0.2,
        freeMemoryBytes: 1 * _gib,
        totalMemoryBytes: 16 * _gib,
      );
      expect(denied.denied, isTrue);
      expect(denied.concurrency, 0);
      expect(denied.waitReason, isNotEmpty);
    });
  });

}
