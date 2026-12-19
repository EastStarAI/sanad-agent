part of '../../sanad_dev_cli.dart';

/// Canonical local test-queue lane names in execution order.
const testQueueLaneOrder = <String>[
  'agent',
  'client',
  'supervisor',
  'sanad-dev',
  'native-stt',
  'docs',
];

/// Thrown for user-facing queue failures that should exit cleanly.
class TestQueueException implements Exception {
  const TestQueueException(this.message, {this.exitStatus = 1});

  final String message;
  final int exitStatus;

  @override
  String toString() => message;
}

/// Rejects the queue on Windows: it relies on POSIX process groups.
void ensureTestQueuePosixPlatform({bool? isWindows}) {
  if (isWindows ?? Platform.isWindows) {
    throw const TestQueueException(
      'sanad-dev test-queue is POSIX-only and is not supported on Windows.',
    );
  }
}

class TestQueueLaneInputs {
  const TestQueueLaneInputs({required this.globs, required this.entries});

  final Map<String, List<String>> globs;
  final Map<String, List<String>> entries;
}

/// Parses `scripts/ci/lane_inputs.txt` into per-lane glob and entry lists.
TestQueueLaneInputs parseTestQueueLaneInputs(String text) {
  final globs = <String, List<String>>{};
  final entries = <String, List<String>>{};
  for (final rawLine in text.split('\n')) {
    final line = rawLine.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    final parts = line.split(RegExp(r'\s+'));
    if (parts.length < 3) {
      throw const TestQueueException('Invalid lane_inputs.txt line.');
    }
    final kind = parts[0];
    final lane = parts[1];
    final value = parts.sublist(2).join(' ');
    if (kind == 'glob') {
      (globs[lane] ??= <String>[]).add(value);
    } else if (kind == 'entry') {
      (entries[lane] ??= <String>[]).add(value);
    } else {
      throw TestQueueException(
        'Invalid lane_inputs.txt kind "$kind" for lane "$lane".',
      );
    }
  }
  return TestQueueLaneInputs(globs: globs, entries: entries);
}

/// Bash `case`-style glob match where `*` also matches `/`.
bool testQueueGlobMatches(String pattern, String path) {
  final buffer = StringBuffer('^');
  for (var i = 0; i < pattern.length; i++) {
    final char = pattern[i];
    if (char == '*') {
      buffer.write('.*');
    } else if (char == '?') {
      buffer.write('.');
    } else {
      buffer.write(RegExp.escape(char));
    }
  }
  buffer.write(r'$');
  return RegExp(buffer.toString()).hasMatch(path);
}

bool _testQueueMatchesAny(String path, List<String> patterns) {
  for (final pattern in patterns) {
    if (testQueueGlobMatches(pattern, path)) return true;
  }
  return false;
}

class TestQueueLaneSelection {
  const TestQueueLaneSelection({required this.lanes, required this.everyLane});

  final List<String> lanes;
  final bool everyLane;
}

/// Applies the CI classifier to [changedPaths] using [laneInputs] text.
///
/// Mirrors the `classify` job of `ci.yml`: component path patterns, declared
/// lane input sets, the `all` trigger, and the unmatched-path fallback. A
/// missing manifest (`null`) fails closed to every lane.
TestQueueLaneSelection classifyTestQueueLanes({
  required List<String> changedPaths,
  required String? laneInputs,
}) {
  if (laneInputs == null) {
    return const TestQueueLaneSelection(
      lanes: testQueueLaneOrder,
      everyLane: true,
    );
  }
  TestQueueLaneInputs parsed;
  try {
    parsed = parseTestQueueLaneInputs(laneInputs);
  } on TestQueueException {
    return const TestQueueLaneSelection(
      lanes: testQueueLaneOrder,
      everyLane: true,
    );
  }
  final allPatterns = parsed.globs['all'] ?? const <String>[];
  final nativePatterns = parsed.globs['native-stt'] ?? const <String>[];
  final sanadDevPatterns = parsed.globs['sanad-dev'] ?? const <String>[];

  var agent = false;
  var client = false;
  var docs = false;
  var release = false;
  var security = false;
  var nativeInputs = false;
  var sanadDevInputs = false;
  var everyLane = false;

  for (final path in changedPaths) {
    if (_testQueueMatchesAny(path, const [
      'agent/*',
      '.agents/skills/*',
      'shared/auth_lock/*',
      'release/contract/*',
      'release/release-contract.json',
    ])) {
      agent = true;
    }
    if (_testQueueMatchesAny(path, const [
      'client/*',
      'shared/auth_lock/*',
      'release/contract/*',
      'release/release-contract.json',
      'agent/test/fixtures/cli_relay_grammar.json',
    ])) {
      client = true;
    }
    if (_testQueueMatchesAny(path, const [
      '*.md',
      'docs/*',
      '.vscode/*',
      '.agents/*',
      '.github/ISSUE_TEMPLATE/*',
      '.github/DISCUSSION_TEMPLATE/*',
      '.github/labels.yml',
      '.github/CODEOWNERS',
      '.github/PULL_REQUEST_TEMPLATE.md',
      'scripts/community/*',
    ])) {
      docs = true;
    }
    if (_testQueueMatchesAny(path, const [
      '.github/workflows/*',
      'release/*',
      'client/release/*',
      'agent/tool/release_*.dart',
      'scripts/release/*',
      'scripts/install.sh',
      'scripts/install.ps1',
    ])) {
      release = true;
    }
    if (_testQueueMatchesAny(path, const [
      'SECURITY.md',
      'docs/operations/code_signing_policy.md',
      'shared/auth_lock/*',
      'agent/lib/core/auth/*',
      'agent/lib/capabilities/permissions/*',
    ])) {
      security = true;
    }
    if (_testQueueMatchesAny(path, allPatterns)) everyLane = true;
    if (_testQueueMatchesAny(path, nativePatterns)) nativeInputs = true;
    if (_testQueueMatchesAny(path, sanadDevPatterns)) sanadDevInputs = true;
  }

  if (!(agent ||
      client ||
      docs ||
      release ||
      security ||
      nativeInputs ||
      sanadDevInputs)) {
    everyLane = true;
  }
  if (everyLane) {
    agent = true;
    client = true;
    docs = true;
    nativeInputs = true;
    sanadDevInputs = true;
  }

  final lanes = <String>[];
  if (agent) lanes.add('agent');
  if (client) lanes.add('client');
  if (agent) lanes.add('supervisor');
  if (sanadDevInputs) lanes.add('sanad-dev');
  if (nativeInputs) lanes.add('native-stt');
  // Release and security changes run the cheap offline governance checks.
  if (docs || release || security) lanes.add('docs');
  return TestQueueLaneSelection(lanes: lanes, everyLane: everyLane);
}

/// Declared test-file entries for [lane]; provisioning tools are excluded.
List<String> testQueueLaneTestEntries(
  TestQueueLaneInputs inputs,
  String lane,
  String prefix,
) {
  return (inputs.entries[lane] ?? const <String>[])
      .where((entry) => entry.endsWith('_test.dart'))
      .where((entry) => entry.startsWith(prefix))
      .map((entry) => entry.substring(prefix.length))
      .toList();
}

/// True when any changed path matches the declared native-stt inputs.
bool testQueueNativeInputsChanged({
  required List<String> changedPaths,
  required String? laneInputs,
}) {
  if (laneInputs == null) return changedPaths.isNotEmpty;
  TestQueueLaneInputs parsed;
  try {
    parsed = parseTestQueueLaneInputs(laneInputs);
  } on TestQueueException {
    return changedPaths.isNotEmpty;
  }
  final nativePatterns = parsed.globs['native-stt'] ?? const <String>[];
  final nativeEntries = parsed.entries['native-stt'] ?? const <String>[];
  for (final path in changedPaths) {
    if (_testQueueMatchesAny(path, nativePatterns)) return true;
    for (final entry in nativeEntries) {
      if (path == entry) return true;
    }
  }
  return false;
}

/// True when a change triggers CI's client-web job (any client input).
bool testQueueTouchesClientWeb(List<String> changedPaths) {
  for (final path in changedPaths) {
    if (_testQueueMatchesAny(path, const [
      'client/*',
      'shared/auth_lock/*',
      'release/contract/*',
      'release/release-contract.json',
      'agent/test/fixtures/cli_relay_grammar.json',
    ])) {
      return true;
    }
  }
  return false;
}

/// Parses `--lanes` into either `auto` or an explicit validated lane list.
List<String>? parseTestQueueRequestedLanes(String? raw) {
  if (raw == null || raw.trim().isEmpty || raw.trim() == 'auto') return null;
  final names = raw
      .split(',')
      .map((name) => name.trim())
      .where((name) => name.isNotEmpty)
      .toList();
  if (names.isEmpty) {
    throw const TestQueueException('--lanes requires auto or lane names.');
  }
  if (names.contains('all')) {
    return [...testQueueLaneOrder];
  }
  for (final name in names) {
    if (!testQueueLaneOrder.contains(name)) {
      throw TestQueueException(
        'Unknown lane "$name". Supported lanes: ${testQueueLaneOrder.join(', ')}.',
      );
    }
  }
  final ordered = testQueueLaneOrder.where(names.contains).toList();
  return ordered;
}

class TestQueueShardExecution {
  const TestQueueShardExecution({
    required this.concurrency,
    required this.nice,
    this.runLanesSequentially = false,
  });

  final int concurrency;
  final int nice;
  final bool runLanesSequentially;

  bool get useNice => nice > 0;
}

/// Samples machine capacity once for a job so a queue's own shards cannot make
/// later admission decisions look loaded.
class TestQueueExecutionAdmission {
  TestQueueExecutionAdmission({
    required TestQueueSystemCapacity Function() readCapacity,
  }) : _readCapacity = readCapacity;

  final TestQueueSystemCapacity Function() _readCapacity;
  TestQueueShardExecution? _decision;
  int _reads = 0;

  int get reads => _reads;

  TestQueueShardExecution resolve() {
    final existing = _decision;
    if (existing != null) return existing;
    _reads++;
    final capacity = _readCapacity();
    final decision = chooseTestQueueShardExecution(
      cpuCores: capacity.cpuCores,
      loadAverage: capacity.loadAverage,
      freeMemoryBytes: capacity.freeMemoryBytes,
      totalMemoryBytes: capacity.totalMemoryBytes,
    );
    _decision = decision;
    return decision;
  }
}

/// Idle admission runs independent lanes together; a loaded or constrained
/// machine keeps lanes sequential.
bool testQueueLanesRunConcurrently(TestQueueShardExecution execution) =>
    !execution.useNice && !execution.runLanesSequentially;

/// Groups lanes that can run in parallel when admission is idle.
///
/// Agent and native-stt share the agent package and its dependency resolution,
/// so they stay sequential inside one group; every other lane is independent.
List<List<String>> testQueueLaneConcurrencyGroups(List<String> lanes) {
  final groups = <List<String>>[];
  var agentGroupIndex = -1;
  for (final lane in lanes) {
    if (lane == 'agent' || lane == 'native-stt') {
      if (agentGroupIndex >= 0) {
        groups[agentGroupIndex].add(lane);
      } else {
        agentGroupIndex = groups.length;
        groups.add([lane]);
      }
    } else {
      groups.add([lane]);
    }
  }
  return groups;
}

/// Splits the admitted worker budget across concurrent lane groups.
///
/// The first group (normally the heavy agent/client lane) keeps every worker
/// left after each secondary group gets one, so total active test processes
/// never exceed the admission budget.
List<TestQueueShardExecution> testQueueLaneGroupExecutions(
  List<List<String>> groups,
  TestQueueShardExecution execution,
) {
  if (groups.length <= 1) {
    return [for (final _ in groups) execution];
  }
  final total = execution.concurrency < 1 ? 1 : execution.concurrency;
  final secondary = groups.length - 1;
  final primary = total > secondary ? total - secondary : 1;
  return [
    TestQueueShardExecution(concurrency: primary, nice: execution.nice),
    for (var index = 1; index < groups.length; index++)
      TestQueueShardExecution(concurrency: 1, nice: execution.nice),
  ];
}

/// Merges shard listings into one coverage-preserving file list.
List<String> mergeTestQueueShardFiles(
  Iterable<List<String>> shards, {
  Set<String> excludeFiles = const {},
}) {
  final files = <String>[];
  final seen = <String>{};
  for (final shard in shards) {
    for (final file in shard) {
      if (excludeFiles.contains(file)) continue;
      if (seen.add(file)) files.add(file);
    }
  }
  return files;
}

/// Command that runs the whole supervisor suite in one Node test process.
List<String> testQueueSupervisorCommand(
  List<String> files, {
  required int concurrency,
}) => [
  'node',
  '--test',
  '--test-concurrency=${concurrency < 1 ? 1 : concurrency}',
  ...files,
];

/// Extracts failed planned files from Node's spec or TAP output.
List<String> parseTestQueueNodeTestFailures(
  Iterable<String> lines, {
  required List<String> files,
}) {
  final planned = files.map(p.normalize).toSet();
  final failed = <String>{};
  final patterns = [
    RegExp(r'^\s*test at (.+?):\d+:\d+\s*$'),
    RegExp(r"^\s*location:\s*'(.+?):\d+:\d+'\s*$"),
  ];
  for (final chunk in lines) {
    for (final line in chunk.split('\n')) {
      for (final pattern in patterns) {
        final match = pattern.firstMatch(line);
        if (match == null) continue;
        var raw = match.group(1)!.trim();
        if (raw.startsWith('file://')) {
          try {
            raw = Uri.parse(raw).toFilePath();
          } on FormatException {
            continue;
          }
        }
        final normalized = p.normalize(raw);
        for (final file in planned) {
          if (normalized == file || normalized.endsWith('/$file')) {
            failed.add(file);
          }
        }
        break;
      }
    }
  }
  return failed.toList()..sort();
}

/// Chooses shard concurrency from current machine capacity.
///
/// An idle machine runs at full concurrency; a loaded or memory-constrained
/// machine runs one test worker under `nice 10`.
TestQueueShardExecution chooseTestQueueShardExecution({
  required int cpuCores,
  required double loadAverage,
  required int freeMemoryBytes,
  required int totalMemoryBytes,
}) {
  final cores = cpuCores < 1 ? 1 : cpuCores;
  final idleLoadThreshold = (cores * 0.5) < 1.0 ? 1.0 : cores * 0.5;
  final memoryConstrained =
      totalMemoryBytes > 0 &&
      (freeMemoryBytes / totalMemoryBytes) < 0.15;
  final busy = loadAverage >= idleLoadThreshold || memoryConstrained;
  if (busy) {
    return const TestQueueShardExecution(concurrency: 1, nice: 10);
  }
  if (loadAverage >= 1.0) {
    return TestQueueShardExecution(
      concurrency: cores,
      nice: 0,
      runLanesSequentially: true,
    );
  }
  return TestQueueShardExecution(concurrency: cores, nice: 0);
}

class TestQueueFlake {
  const TestQueueFlake({required this.lane, required this.file});

  final String lane;
  final String file;

  Map<String, dynamic> toJson() => {'lane': lane, 'file': file};

  static TestQueueFlake fromJson(Map<String, dynamic> json) => TestQueueFlake(
    lane: json['lane']?.toString() ?? '',
    file: json['file']?.toString() ?? '',
  );
}

