part of '../../sanad_dev_cli.dart';

/// Dispatches the local test-queue commands before Home inference.
Future<bool> dispatchSanadDevTestQueueCommand(
  SanadDevCliInvocation parsed,
  List<String> args,
) async {
  if (parsed.command != 'test-queue') return false;
  await handleSanadDevTestQueueCommand(
    args.length > 1 ? args.sublist(1) : const [],
  );
  return true;
}

class TestQueueCliArguments {
  const TestQueueCliArguments({
    this.branch,
    this.lanes,
    this.json = false,
    this.brief = false,
    this.id,
    this.backupRemote,
    this.help = false,
  });

  final String? branch;
  final String? lanes;
  final bool json;
  final bool brief;
  final int? id;
  final String? backupRemote;
  final bool help;
}

TestQueueCliArguments parseTestQueueCliArguments(
  String subcommand,
  List<String> args,
) {
  String? branch;
  String? lanes;
  String? backupRemote;
  var json = false;
  var brief = false;
  int? id;
  var help = false;
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == '-h' || arg == '--help') {
      help = true;
    } else if (arg == '--json') {
      json = true;
    } else if (arg == '--brief') {
      brief = true;
    } else if (arg == '--branch' && i + 1 < args.length) {
      branch = args[++i];
    } else if (arg.startsWith('--branch=')) {
      branch = arg.substring('--branch='.length);
    } else if (arg == '--lanes' && i + 1 < args.length) {
      lanes = args[++i];
    } else if (arg.startsWith('--lanes=')) {
      lanes = arg.substring('--lanes='.length);
    } else if (arg == '--backup-remote' && i + 1 < args.length) {
      backupRemote = args[++i];
    } else if (arg.startsWith('--backup-remote=')) {
      backupRemote = arg.substring('--backup-remote='.length);
    } else if (arg.startsWith('-')) {
      throw TestQueueException('Unknown option: $arg', exitStatus: 64);
    } else if (subcommand == 'log' && id == null) {
      id = int.tryParse(arg);
      if (id == null) {
        throw const TestQueueException(
          'log requires a numeric job id.',
          exitStatus: 64,
        );
      }
    } else {
      throw TestQueueException('Unexpected argument: $arg', exitStatus: 64);
    }
  }
  return TestQueueCliArguments(
    branch: branch,
    lanes: lanes,
    json: json,
    brief: brief,
    id: id,
    backupRemote: backupRemote,
    help: help,
  );
}

Future<void> handleSanadDevTestQueueCommand(List<String> args) async {
  if (args.isEmpty) {
    stderr.write(printTestQueueUsage());
    exitCode = 64;
    return;
  }
  final subcommand = args.first.toLowerCase();
  if (subcommand == '-h' || subcommand == '--help') {
    stdout.write(printTestQueueUsage());
    return;
  }
  if (!const ['enqueue', 'status', 'run', 'log'].contains(subcommand)) {
    stderr.writeln('Unknown test-queue command: $subcommand');
    stderr.write(printTestQueueUsage());
    exitCode = 64;
    return;
  }
  try {
    final parsed = parseTestQueueCliArguments(subcommand, args.sublist(1));
    if (parsed.help) {
      stdout.write(printTestQueueUsage());
      return;
    }
    ensureTestQueuePosixPlatform();
    final context = await resolveTestQueueContext(
      callerDirectory: _callerDirectory,
    );
    switch (subcommand) {
      case 'enqueue':
        await _handleTestQueueEnqueue(context, parsed);
      case 'status':
        await _handleTestQueueStatus(context, parsed);
      case 'run':
        await _handleTestQueueRun(context, parsed);
      case 'log':
        await _handleTestQueueLog(context, parsed);
    }
  } on TestQueueException catch (error) {
    stderr.writeln(error.message);
    exitCode = error.exitStatus;
  }
}

Future<void> _handleTestQueueEnqueue(
  TestQueueContext context,
  TestQueueCliArguments parsed,
) async {
  final branch = parsed.branch?.trim();
  if (branch == null || branch.isEmpty) {
    throw const TestQueueException(
      'enqueue requires --branch <ref>.',
      exitStatus: 64,
    );
  }
  final requestedLanes = parseTestQueueRequestedLanes(parsed.lanes);
  final resolved = await resolveTestQueueRef(context, '$branch^{commit}');
  if (resolved == null) {
    throw TestQueueException(
      'Branch "$branch" could not be resolved.',
      exitStatus: 64,
    );
  }
  if (parsed.backupRemote != null) {
    await setTestQueueBackupRemote(context, parsed.backupRemote!);
  }
  final job = await enqueueTestQueueJob(
    context,
    branch: branch,
    requestedLanes: requestedLanes,
    startWorker: true,
  );
  final logPath = context.shortPath(context.logPathFor(job.id));
  print(
    'queued ${job.id} ${job.branch} '
    'lanes=${job.lanes.isNotEmpty ? job.lanes.join(',') : job.requestedLanesText} '
    'log=$logPath',
  );
}

Future<void> _handleTestQueueStatus(
  TestQueueContext context,
  TestQueueCliArguments parsed,
) async {
  if (parsed.brief) {
    print(formatTestQueueBriefLine(await readTestQueueJobs(context)));
    return;
  }
  if (parsed.json) {
    print(await testQueueStatusJson(context));
    return;
  }
  final jobs = await readTestQueueJobs(context);
  if (jobs.isEmpty) {
    print('test-queue is empty.');
    return;
  }
  for (final job in jobs) {
    print(
      formatTestQueueResultLine(
        job,
        logPath: context.shortPath(context.logPathFor(job.id)),
      ),
    );
  }
}

Future<void> _handleTestQueueRun(
  TestQueueContext context,
  TestQueueCliArguments parsed,
) async {
  if (parsed.backupRemote != null) {
    await setTestQueueBackupRemote(context, parsed.backupRemote!);
  }
  final status = await runTestQueueWorker(
    context,
    laneExecutor: executeTestQueueLanes,
    log: print,
    logError: stderr.writeln,
  );
  if (status != 0) exitCode = status;
}

Future<void> _handleTestQueueLog(
  TestQueueContext context,
  TestQueueCliArguments parsed,
) async {
  final jobId = parsed.id;
  if (jobId == null) {
    throw const TestQueueException(
      'log requires a numeric job id.',
      exitStatus: 64,
    );
  }
  final file = File(context.logPathFor(jobId));
  if (!await file.exists()) {
    throw TestQueueException('No log found for job $jobId.', exitStatus: 1);
  }
  stdout.write(await file.readAsString());
}

String printTestQueueUsage() => '''
Usage: sanad-dev test-queue <command> [options]

Commands:
  enqueue --branch <ref> [--lanes auto|<lane,...>]
          [--backup-remote <name>]                  Queue a branch for full-suite testing.
  status [--brief|--json]                           Show queued and completed jobs.
  run [--backup-remote <name>]                      Drain the FIFO queue (worker).
  log <id>                                          Print a job log.

POSIX-only (macOS/Linux). Lanes: ${testQueueLaneOrder.join(', ')}
State lives under <git-common-dir>/sanad-test-queue/.
''';
