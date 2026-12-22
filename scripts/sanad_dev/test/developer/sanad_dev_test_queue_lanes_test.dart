import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';
import 'package:test/test.dart';

const int _gib = 1024 * 1024 * 1024;

const _laneInputs = '''
glob all .github/workflows/*
glob all scripts/ci/*
glob native-stt agent/lib/infrastructure/stt/*
entry native-stt agent/test/stt/smoke_test.dart
entry sanad-dev scripts/sanad_dev/test/cli/bootstrap_test.dart
entry sanad-dev scripts/sanad_dev/test/infrastructure/terminal_test.dart
glob sanad-dev scripts/sanad_dev/*
glob sanad-dev scripts/sanad-dev
''';

Future<ProcessResult> _git(String cwd, List<String> args) =>
    Process.run('git', ['-C', cwd, ...args]);

Future<void> _initRepo(String dir) async {
  await _git(dir, ['init']);
  await _git(dir, ['config', 'user.name', 'Test']);
  await _git(dir, ['config', 'user.email', 'test@example.com']);
  await _git(dir, ['config', 'commit.gpgsign', 'false']);
}

void main() {
  group('lane classification', () {
    test('agent change enables agent and supervisor lanes', () {
      final selection = classifyTestQueueLanes(
        changedPaths: ['agent/lib/core/a.dart'],
        laneInputs: _laneInputs,
      );
      expect(selection.everyLane, isFalse);
      expect(selection.lanes, ['agent', 'supervisor']);
    });

    test('client change enables only the client lane', () {
      final selection = classifyTestQueueLanes(
        changedPaths: ['client/lib/features/a.dart'],
        laneInputs: _laneInputs,
      );
      expect(selection.lanes, ['client']);
    });

    test('docs change enables only the docs lane', () {
      final selection = classifyTestQueueLanes(
        changedPaths: ['docs/product/a.md'],
        laneInputs: _laneInputs,
      );
      expect(selection.lanes, ['docs']);
    });

    test('sanad-dev glob enables the sanad-dev lane', () {
      final selection = classifyTestQueueLanes(
        changedPaths: ['scripts/sanad_dev/lib/src/cli/cli.dart'],
        laneInputs: _laneInputs,
      );
      expect(selection.lanes, ['sanad-dev']);
    });

    test('all trigger enables every lane', () {
      final selection = classifyTestQueueLanes(
        changedPaths: ['.github/workflows/ci.yml'],
        laneInputs: _laneInputs,
      );
      expect(selection.everyLane, isTrue);
      expect(selection.lanes, testQueueLaneOrder);
    });

    test('native-stt change also enables agent lanes', () {
      final selection = classifyTestQueueLanes(
        changedPaths: ['agent/lib/infrastructure/stt/x.dart'],
        laneInputs: _laneInputs,
      );
      expect(
        selection.lanes,
        containsAll(['agent', 'supervisor', 'native-stt']),
      );
    });

    test('unmatched path falls back to every lane', () {
      final selection = classifyTestQueueLanes(
        changedPaths: ['Makefile'],
        laneInputs: _laneInputs,
      );
      expect(selection.everyLane, isTrue);
      expect(selection.lanes, testQueueLaneOrder);
    });

    test('release-only change selects governance lane', () {
      final selection = classifyTestQueueLanes(
        changedPaths: ['scripts/install.sh'],
        laneInputs: _laneInputs,
      );
      expect(selection.lanes, ['docs']);
      expect(selection.everyLane, isFalse);
    });

    test('missing manifest fails closed to every lane', () {
      final selection = classifyTestQueueLanes(
        changedPaths: ['docs/product/a.md'],
        laneInputs: null,
      );
      expect(selection.everyLane, isTrue);
      expect(selection.lanes, testQueueLaneOrder);
    });

    test('test entries exclude provisioning tools', () {
      final parsed = parseTestQueueLaneInputs('''
entry native-stt agent/test/stt/smoke_test.dart
entry native-stt agent/tool/ensure_native_stt.dart
''');
      expect(testQueueLaneTestEntries(parsed, 'native-stt', 'agent/'), [
        'test/stt/smoke_test.dart',
      ]);
    });

    test('client web predicate matches any client input', () {
      expect(testQueueTouchesClientWeb(['client/web/index.dart']), isTrue);
      expect(
        testQueueTouchesClientWeb(['client/test/web/guard_test.dart']),
        isTrue,
      );
      expect(testQueueTouchesClientWeb(['client/lib/core/theme.dart']), isTrue);
      expect(
        testQueueTouchesClientWeb(['shared/auth_lock/lib/a.dart']),
        isTrue,
      );
      expect(testQueueTouchesClientWeb(['docs/product/a.md']), isFalse);
    });

    test('governance commands include offline release integrity checks', () {
      final joined = testQueueDocsGovernanceCommands()
          .map((command) => command.join(' '))
          .join('\n');
      expect(joined, contains('test_workflow_fork_guards.sh'));
      expect(joined, contains('check_workflow_fork_guards.rb'));
      expect(joined, contains('Select and verify validated candidate'));
      expect(joined, contains('RELEASE_CANDIDATE_PROMOTION'));
      expect(joined, contains('promote_release_candidate.sh'));
      expect(joined, contains('--deny-self-hosted-runners'));
      expect(joined, contains('Create immutable Draft candidate'));
      expect(joined, contains('.ticketContents[]'));
    });

    test(
      'native lane plans fallback entries and gates on whisper and sherpa',
      () async {
        expect(
          testQueueNativeTestEntries(null),
          testQueueFallbackNativeTestEntries,
        );
        expect(
          testQueueNativeTestEntries(
            'entry native-stt agent/test/stt/only_test.dart\n'
            'entry native-stt agent/tool/ensure_native_stt.dart\n',
          ),
          ['test/stt/only_test.dart'],
        );
        final tag = testQueueNativeTargetTag();
        if (tag == null) return;
        final dir = await Directory.systemTemp.createTemp(
          'sanad-queue-native-',
        );
        addTearDown(() => dir.delete(recursive: true));
        final os = tag.split('-').first;
        final shim = os == 'macos'
            ? 'libsanad_whisper.dylib'
            : 'libsanad_whisper.so';
        final nativeDir = p.join(dir.path, 'agent', 'native', tag);
        final shimFile = File(p.join(nativeDir, shim));
        await shimFile.parent.create(recursive: true);
        await shimFile.writeAsString('shim');
        final sherpaDir = p.join(nativeDir, 'sherpa');
        final sherpaFile = File(
          p.join(sherpaDir, testQueueSherpaFirstLibrary()),
        );
        await sherpaFile.parent.create(recursive: true);
        await sherpaFile.writeAsString('sherpa');
        final complete = discoverTestQueueNativePrerequisites(
          dir.path,
          dir.path,
          environment: const {},
        );
        expect(complete.complete, isTrue);
        expect(complete.whisperLibraryPath, shimFile.path);
        expect(complete.sherpaDirectory, sherpaDir);
        await sherpaFile.delete();
        final missingSherpa = discoverTestQueueNativePrerequisites(
          dir.path,
          dir.path,
          environment: const {},
        );
        expect(missingSherpa.whisperLibraryPath, shimFile.path);
        expect(missingSherpa.sherpaDirectory, isNull);
        expect(missingSherpa.complete, isFalse);
      },
    );

    test('glob star matches nested path segments', () {
      expect(
        testQueueGlobMatches(
          'scripts/sanad_dev/*',
          'scripts/sanad_dev/a/b.dart',
        ),
        isTrue,
      );
      expect(testQueueGlobMatches('agent/*', 'client/x.dart'), isFalse);
    });

    test('parses entry declarations per lane', () {
      final parsed = parseTestQueueLaneInputs(_laneInputs);
      expect(parsed.entries['sanad-dev'], [
        'scripts/sanad_dev/test/cli/bootstrap_test.dart',
        'scripts/sanad_dev/test/infrastructure/terminal_test.dart',
      ]);
      expect(parsed.entries['native-stt'], ['agent/test/stt/smoke_test.dart']);
    });

    test('explicit lanes parse, stay ordered, and reject unknown names', () {
      expect(parseTestQueueRequestedLanes('auto'), isNull);
      expect(parseTestQueueRequestedLanes(null), isNull);
      expect(parseTestQueueRequestedLanes('docs,client'), ['client', 'docs']);
      expect(parseTestQueueRequestedLanes('all'), testQueueLaneOrder);
      expect(
        () => parseTestQueueRequestedLanes('unknown'),
        throwsA(isA<TestQueueException>()),
      );
    });
  });

  group('lane selection from a temp git repository', () {
    late Directory repo;

    setUp(() async {
      repo = await Directory.systemTemp.createTemp('sanad-queue-lanes-');
      await _initRepo(repo.path);
      await Directory('${repo.path}/scripts/ci').create(recursive: true);
      await File(
        '${repo.path}/scripts/ci/lane_inputs.txt',
      ).writeAsString(_laneInputs);
      await _git(repo.path, ['add', '.']);
      await _git(repo.path, ['commit', '-m', 'base']);
      await _git(repo.path, ['branch', '-M', 'main']);
      await _git(repo.path, ['checkout', '-b', 'feat']);
      await Directory('${repo.path}/client/lib').create(recursive: true);
      await File('${repo.path}/client/lib/a.dart').writeAsString('// a\n');
      await _git(repo.path, ['add', '.']);
      await _git(repo.path, ['commit', '-m', 'client change']);
    });

    tearDown(() async {
      await repo.delete(recursive: true);
    });

    test('changed files from git diff select the client lane', () async {
      final diff = await _git(repo.path, [
        'diff',
        '--name-only',
        'main',
        'feat',
      ]);
      final changed = (diff.stdout as String)
          .split('\n')
          .where((line) => line.trim().isNotEmpty)
          .toList();
      final selection = classifyTestQueueLanes(
        changedPaths: changed,
        laneInputs: await File(
          '${repo.path}/scripts/ci/lane_inputs.txt',
        ).readAsString(),
      );
      expect(selection.lanes, ['client']);
    });
  });

  group('capacity reading', () {
    test('linux meminfo requires MemAvailable and never defaults to zero', () {
      final full = parseLinuxMeminfo('''
MemTotal:       16384000 kB
MemFree:         1000000 kB
MemAvailable:    8388608 kB
''');
      expect(full.total, 16384000 * 1024);
      expect(full.available, 8388608 * 1024);

      final missing = parseLinuxMeminfo(
        'MemTotal: 16384000 kB\nMemFree: 10 kB\n',
      );
      expect(missing.total, 16384000 * 1024);
      expect(missing.available, isNull);

      final malformed = parseLinuxMeminfo(
        'MemTotal: nope kB\nMemAvailable: nope kB\n',
      );
      expect(malformed.total, isNull);
      expect(malformed.available, isNull);
    });

    test('macos headroom is free plus inactive at the reported page size', () {
      final text = '''
Mach Virtual Memory Statistics: (page size of 16384 bytes)
Pages free:                               1000.
Pages active:                             2000.
Pages inactive:                           3000.
Pages speculative:                        4000.
Pages purgeable:                          5000.
''';
      expect(parseMacOsVmStatHeadroom(text), (1000 + 3000) * 16384);

      // A guessed page size is never used.
      expect(
        parseMacOsVmStatHeadroom('Pages free: 10.\nPages inactive: 20.'),
        isNull,
      );
      // A missing inactive count is unknown, not zero.
      expect(
        parseMacOsVmStatHeadroom(
          '(page size of 4096 bytes)\nPages free: 10.\n',
        ),
        isNull,
      );
    });

    // Recorded on the 10-core/16 GiB M4 host that refused queue jobs 38/40:
    // `vm_stat` above and `memory_pressure`'s "System-wide memory free
    // percentage: 45%" (kern.memorystatus_level = 45).
    const recordedMacOsVmStat = '''
Mach Virtual Memory Statistics: (page size of 16384 bytes)
Pages free:                                     7004.
Pages active:                                 279494.
Pages inactive:                               279612.
Pages speculative:                               502.
Pages throttled:                                   0.
Pages wired down:                             173575.
Pages purgeable:                               11038.
"Translation faults":                     1114286086.
Pages copy-on-write:                        67356076.
Pages zero filled:                         476564330.
Pages reactivated:                          78225847.
Pages purged:                               18818757.
File-backed pages:                            148457.
Anonymous pages:                              411151.
Pages stored in compressor:                   524141.
Pages occupied by compressor:                 274935.
''';

    test('macos available memory is the kernel figure over the floor', () {
      final floor = parseMacOsVmStatHeadroom(recordedMacOsVmStat);
      expect(floor, (7004 + 279612) * 16384);
      expect(
        macOsAvailableMemoryBytes(
          vmStatHeadroomBytes: floor,
          memoryStatusLevel: 45,
          totalMemoryBytes: 16 * _gib,
        ),
        16 * _gib * 45 ~/ 100,
      );
      // A stale-low or missing level never drops below the validated floor.
      expect(
        macOsAvailableMemoryBytes(
          vmStatHeadroomBytes: floor,
          memoryStatusLevel: 1,
          totalMemoryBytes: 16 * _gib,
        ),
        floor,
      );
      expect(
        macOsAvailableMemoryBytes(
          vmStatHeadroomBytes: floor,
          memoryStatusLevel: null,
          totalMemoryBytes: 16 * _gib,
        ),
        floor,
      );
      // Without a validated vm_stat reading the sample stays unknown; the
      // level alone is not accepted.
      expect(
        macOsAvailableMemoryBytes(
          vmStatHeadroomBytes: null,
          memoryStatusLevel: 45,
          totalMemoryBytes: 16 * _gib,
        ),
        isNull,
      );
      expect(parseMacOsMemoryStatusLevel('45'), 45);
      expect(parseMacOsMemoryStatusLevel('101'), isNull);
      expect(parseMacOsMemoryStatusLevel('bogus'), isNull);
    });

    test('jobs 38/40: the kernel figure admits what free+inactive refused', () {
      // Recorded refusal of queue job 40:
      //   admission waiting cpu=6 memory=792048435 memory_reserve=3435973837
      //   wait="no-capacity:agent"
      // The old probe reported free+inactive = 4228022272 bytes (258058 pages
      // at 16384); the split was not logged, so the recorded sum sits in
      // `Pages free`. memory_pressure recorded 38% at the low end of the
      // observed 38-48% range.
      const recordedAvailable = 792048435 + 3435973837;
      final pages = recordedAvailable ~/ 16384;
      final job40VmStat =
          '''
Mach Virtual Memory Statistics: (page size of 16384 bytes)
Pages free:                               $pages.
Pages inactive:                                 0.
''';
      final floor = parseMacOsVmStatHeadroom(job40VmStat);
      expect(floor, recordedAvailable);
      final available = macOsAvailableMemoryBytes(
        vmStatHeadroomBytes: floor,
        memoryStatusLevel: 38,
        totalMemoryBytes: 16 * _gib,
      );
      expect(available, 16 * _gib * 38 ~/ 100);

      TestQueueSystemCapacity capacity(int? bytes, {int? pressure}) =>
          TestQueueSystemCapacity(
            cpuCores: 10,
            loadAverage: 6,
            freeMemoryBytes: bytes,
            totalMemoryBytes: 16 * _gib,
            memoryPressureLevel: pressure,
          );
      const agent = [TestAdmissionProposal(kind: 'agent')];

      // Before: the recorded floor alone reproduces `no-capacity:agent`.
      final refused = decideTestAdmission(
        capacity: capacity(recordedAvailable),
        costTable: testAdmissionDefaultCostTable,
        proposals: agent,
      );
      expect(refused.admitted, isFalse);
      expect(refused.waitReason, contains('no-capacity:agent'));

      // After: the same recorded reading grants one Agent run.
      final granted = decideTestAdmission(
        capacity: capacity(available),
        costTable: testAdmissionDefaultCostTable,
        proposals: agent,
      );
      expect(granted.admitted, isTrue);
      expect(granted.runs, 1);

      // Job 38 recorded pressure level 2: the guard still vetoes on its own.
      final pressured = decideTestAdmission(
        capacity: capacity(available, pressure: 2),
        costTable: testAdmissionDefaultCostTable,
        proposals: agent,
      );
      expect(pressured.admitted, isFalse);
      expect(pressured.waitReason, 'capacity-unavailable: memory-pressure-2');
    });

    test('load average and memory pressure parse honestly', () {
      expect(parseLoadAverage('2.50 1.00 0.50 2/100 123'), 2.5);
      // Real macOS `sysctl -n vm.loadavg` shape.
      expect(parseLoadAverage('{ 3.97 4.20 3.44 }'), 3.97);
      expect(parseLoadAverage('{ nope 1 2 }'), isNull);
      expect(parseLoadAverage('not-a-load'), isNull);
      expect(parseLoadAverage('-1.0'), isNull);
      expect(parseMacOsMemoryPressureLevel('1'), 1);
      expect(parseMacOsMemoryPressureLevel('4'), 4);
      expect(parseMacOsMemoryPressureLevel('bogus'), isNull);
    });
  });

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

    test('memory pressure vetoes admission with nominal headroom', () {
      final decision = decideTestAdmission(
        capacity: capacity(pressure: 2),
        costTable: testAdmissionDefaultCostTable,
        proposals: const [TestAdmissionProposal(kind: 'client')],
      );
      expect(decision.admitted, isFalse);
      expect(decision.waitReason, contains('memory-pressure-2'));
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

  group('shard reporting and retry', () {
    test(
      'json reporter report maps failures and requires completeness',
      () async {
        final dir = await Directory.systemTemp.createTemp('sanad-queue-json-');
        addTearDown(() => dir.delete(recursive: true));
        final file = File('${dir.path}/report.jsonl');
        final events = [
          {
            'type': 'suite',
            'suite': {'id': 1, 'path': 'test/a_test.dart'},
          },
          {
            'type': 'suite',
            'suite': {'id': 2, 'path': 'test/b_test.dart'},
          },
          {
            'type': 'testStart',
            'test': {'id': 10, 'suiteID': 1},
          },
          {
            'type': 'testStart',
            'test': {'id': 11, 'suiteID': 2},
          },
          {'type': 'testDone', 'testID': 10, 'result': 'failure'},
          {'type': 'testDone', 'testID': 11, 'result': 'success'},
          {'type': 'done', 'success': false},
        ];
        await file.writeAsString(
          events.map((event) => jsonEncode(event)).join('\n'),
        );
        final report = await readTestQueueJsonReporterReport(
          file.path,
          plannedFiles: ['test/a_test.dart', 'test/b_test.dart'],
          workingDirectory: dir.path,
        );
        expect(report.complete, isTrue);
        expect(report.failures, ['test/a_test.dart']);

        final truncated = await readTestQueueJsonReporterReport(
          file.path,
          plannedFiles: ['test/a_test.dart', 'test/missing_test.dart'],
          workingDirectory: dir.path,
        );
        expect(truncated.complete, isFalse);
      },
    );

    test('failed file passes on retry and is recorded as flake', () async {
      final logs = <String>[];
      var retryJson = 0;
      final outcome = await runTestQueueShardWithRetry(
        files: ['test/a_test.dart', 'test/b_test.dart'],
        run: (files, jsonPath) async =>
            files.length > 1 ? 1 : (files.single == 'test/a_test.dart' ? 0 : 1),
        nextJsonPath: () => 'json-${++retryJson}',
        readReport: (jsonPath, planned) async => TestQueueReporterReport(
          complete: true,
          failures: jsonPath == 'json-1'
              ? const ['test/a_test.dart']
              : const [],
        ),
        log: logs.add,
        displayFile: (file) => 'agent/$file',
      );
      expect(outcome.passed, isTrue);
      expect(outcome.flakes, ['agent/test/a_test.dart']);
      expect(outcome.failingFiles, isEmpty);
    });

    test('persistent failure is reported with failing file', () async {
      var retryJson = 0;
      final outcome = await runTestQueueShardWithRetry(
        files: ['test/a_test.dart'],
        run: (files, jsonPath) async => 1,
        nextJsonPath: () => 'json-${++retryJson}',
        readReport: (jsonPath, planned) async => const TestQueueReporterReport(
          complete: true,
          failures: ['test/a_test.dart'],
        ),
        log: (_) {},
      );
      expect(outcome.passed, isFalse);
      expect(outcome.failingFiles, ['test/a_test.dart']);
      expect(outcome.flakes, isEmpty);
    });

    test('truncated shard is infra-failed without selective retry', () async {
      var runs = 0;
      var retryJson = 0;
      final outcome = await runTestQueueShardWithRetry(
        files: ['test/a_test.dart', 'test/b_test.dart'],
        run: (files, jsonPath) async {
          runs++;
          return 1;
        },
        nextJsonPath: () => 'json-${++retryJson}',
        readReport: (jsonPath, planned) async => const TestQueueReporterReport(
          complete: false,
          failures: ['test/a_test.dart'],
        ),
        log: (_) {},
      );
      expect(runs, 1);
      expect(outcome.passed, isFalse);
      expect(outcome.flakes, isEmpty);
    });
  });

  group('step environment', () {
    test(
      'defaults locale to UTF-8 while keeping an inherited UTF-8 locale',
      () {
        final fromC = testQueueStepEnvironment(
          inherited: {'PATH': '/bin', 'LANG': 'C', 'LC_ALL': 'C'},
          environment: {'SANAD_STT_REQUIRE_NATIVE': '1'},
        );
        expect(fromC['LANG'], 'en_US.UTF-8');
        expect(fromC['LC_ALL'], 'en_US.UTF-8');
        expect(fromC['PATH'], '/bin');
        expect(fromC['SANAD_STT_REQUIRE_NATIVE'], '1');

        final inheritedUtf8 = testQueueStepEnvironment(
          inherited: {'LANG': 'en_US.UTF-8', 'LC_ALL': 'C.UTF-8'},
        );
        expect(inheritedUtf8['LANG'], 'en_US.UTF-8');
        expect(inheritedUtf8['LC_ALL'], 'C.UTF-8');

        final mixed = testQueueStepEnvironment(
          inherited: {'LANG': 'C', 'LC_ALL': 'en_US.UTF-8'},
        );
        expect(mixed['LANG'], 'en_US.UTF-8');
        expect(mixed['LC_ALL'], 'en_US.UTF-8');
      },
    );

    test('lane step process carries the UTF-8 locale', () async {
      final logs = <String>[];
      final code = await runTestQueueProcess(
        command: ['/bin/sh', '-c', r'printf "%s|%s" "$LANG" "$LC_ALL"'],
        workingDirectory: Directory.systemTemp.path,
        environment: {'LANG': 'C', 'LC_ALL': 'C'},
        log: logs.add,
      );
      expect(code, 0);
      expect(logs.join('\n'), contains('en_US.UTF-8|en_US.UTF-8'));
    });
  });

  group('focused admission retry', () {
    test('a denied focused wait samples on the short ladder and reports the '
        'reason with elapsed and limit', () async {
      final start = DateTime.utc(2026, 12, 22);
      var clock = start;
      final sampleAt = <Duration>[];
      final notices = <String>[];
      var attempts = 0;
      final value = await waitForTestQueueAdmission<int>(
        attempt: () async {
          attempts++;
          sampleAt.add(clock.difference(start));
          if (attempts == 6) return (value: 7, waitReason: null);
          return (
            value: null,
            waitReason: 'memory-exhausted: no memory left after reserve',
          );
        },
        log: notices.add,
        policy: TestAdmissionWaitPolicy(
          initialDelay: testAdmissionFocusedInitialDelay,
          maxDelay: testAdmissionFocusedMaxDelay,
          sleep: (duration) async => clock = clock.add(duration),
          now: () => clock,
        ),
      );
      expect(value, 7);
      // 1 s doubling to the 3 s cap, not the queue's 2 s to 30 s ladder.
      expect(sampleAt, const [
        Duration.zero,
        Duration(seconds: 1),
        Duration(seconds: 3),
        Duration(seconds: 6),
        Duration(seconds: 9),
        Duration(seconds: 12),
      ]);
      expect(notices, hasLength(1));
      expect(notices.single, contains('0m00s of 10m00s'));
      expect(notices.single, contains('memory-exhausted'));
    });
  });
}
