part of '../../sanad_dev_cli.dart';

class _LaneRecorder {
  final List<TestQueueFlake> flakes = [];
  final List<String> failingFiles = [];
  final List<String> unverified = [];
  String? summary;
}

/// Per-lane process, job temp directory, and reporter context.
class _ShardContext {
  _ShardContext({
    required this.context,
    required this.job,
    required this.lane,
    required this.execution,
    required this.tmpRoot,
    required this.log,
    this.shardStartGate,
  });

  final TestQueueContext context;
  final TestQueueJob job;
  final String lane;
  final TestQueueShardExecution execution;
  final String tmpRoot;
  final void Function(String) log;

  /// Awaited before a new shard starts; the focused yield gate supplies it.
  final Future<void> Function()? shardStartGate;
  int _jsonCounter = 0;

  String nextJsonPath() {
    _jsonCounter++;
    return p.join(
      testQueueJobTempDir(tmpRoot, job.id),
      '${job.id}-$lane-${DateTime.now().microsecondsSinceEpoch}-'
      '$_jsonCounter.json',
    );
  }

  Future<int> runProcess({
    required List<String> command,
    required String workingDirectory,
    int nice = 0,
    Map<String, String>? environment,
    void Function(String message)? onOutput,
  }) {
    return runTestQueueJobProcess(
      context: context,
      jobId: job.id,
      tmpRoot: tmpRoot,
      command: command,
      workingDirectory: workingDirectory,
      nice: nice,
      environment: environment,
      onOutput: onOutput,
      log: log,
    );
  }

  Future<TestQueueShardRetryOutcome> runFiles({
    required String label,
    required List<String> files,
    required String workingDirectory,
    required List<String> commandPrefix,
    required int concurrency,
    int nice = 0,
    Map<String, String>? environment,
    String Function(String file)? displayFile,
  }) async {
    await prepareTestQueueJobTempDir(tmpRoot, job.id);
    return runTestQueueShardWithRetry(
      files: files,
      label: label,
      displayFile: displayFile,
      nextJsonPath: nextJsonPath,
      readReport: (jsonPath, planned) => readTestQueueJsonReporterReport(
        jsonPath,
        plannedFiles: planned,
        workingDirectory: workingDirectory,
      ),
      log: log,
      run: (subset, jsonPath) {
        final command = <String>[
          ...commandPrefix,
          ...subset,
          if (concurrency > 0) ...['--concurrency', '$concurrency'],
          '--file-reporter',
          'json:$jsonPath',
        ];
        return runProcess(
          command: command,
          workingDirectory: workingDirectory,
          nice: nice,
          environment: environment,
        );
      },
    );
  }
}
