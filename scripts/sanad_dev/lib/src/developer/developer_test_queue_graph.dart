part of '../../sanad_dev_cli.dart';

/// Graphify release the queue accepts; T19 pins the same exact line.
const testQueueGraphifyVersionLine = 'graphify 0.9.131';

/// Upper bound for one queue graph rebuild; a timeout is a warning only.
const testQueueGraphRebuildTimeout = Duration(minutes: 5);

/// Serializes graph rebuilds across queue workers and worktrees.
const testQueueGraphRebuildLockName = 'graph-rebuild.lock';

/// Rebuilds the code graph of an advanced integration-branch checkout.
///
/// Injected in tests; the default is [rebuildTestQueueGraph]. A rebuild never
/// changes the job verdict.
typedef TestQueueGraphRebuilder =
    Future<void> Function({
      required TestQueueContext context,
      required TestQueueJob job,
      required String targetWorktree,
      required String targetSha,
      required void Function(String message) log,
    });

/// Reads `built_at_commit` from the tail of [graphPath] without parsing the
/// whole graph; null when the file or the field is missing.
Future<String?> readGraphBuiltAtCommit(String graphPath) async {
  final file = File(graphPath);
  if (!await file.exists()) return null;
  const window = 64 * 1024;
  final length = await file.length();
  if (length == 0) return null;
  final start = length > window ? length - window : 0;
  final handle = await file.open();
  try {
    await handle.setPosition(start);
    final bytes = await handle.read(length - start);
    final text = utf8.decode(bytes, allowMalformed: true);
    String? stamp;
    for (final match in RegExp(
      r'"built_at_commit"\s*:\s*"([^"]*)"',
    ).allMatches(text)) {
      stamp = match.group(1);
    }
    return stamp;
  } finally {
    await handle.close();
  }
}

/// T19's shared tools root for the pinned Graphify install.
///
/// Resolves `<sanad root>` through the same shell resolver every worktree
/// uses, so the queue never defines a second tools location.
Future<String?> resolveTestQueueGraphifyToolsRoot(String primaryRoot) async {
  final resolver = File(
    p.join(
      primaryRoot,
      '.agents',
      'skills',
      'sanad-reference-grounding',
      'scripts',
      'resolve_sanad_root.sh',
    ),
  );
  if (!await resolver.exists()) return null;
  final result = await Process.run('bash', [
    resolver.path,
  ], workingDirectory: primaryRoot);
  if (result.exitCode != 0) return null;
  final root = result.stdout.toString().trim();
  if (root.isEmpty) return null;
  return p.join(root, 'refrence_projects', '.tools');
}

/// The pinned executable only after its own `--version` prints the exact line.
Future<String?> resolveTestQueueGraphifyBinary(String toolsRoot) async {
  final binary = p.join(toolsRoot, 'graphify-venv', 'bin', 'graphify');
  if (!await File(binary).exists()) return null;
  final result = await Process.run(binary, ['--version']);
  if (result.exitCode != 0) return null;
  if (result.stdout.toString().trim() != testQueueGraphifyVersionLine) {
    return null;
  }
  return binary;
}

class _BoundedGraphifyRun {
  const _BoundedGraphifyRun({
    required this.exitCode,
    required this.timedOut,
    required this.output,
  });

  final int exitCode;
  final bool timedOut;
  final String output;
}

/// Keeps only the last [limit] characters of streamed output.
class _TailText {
  _TailText(this.limit);

  final int limit;
  final StringBuffer _buffer = StringBuffer();

  void add(String chunk) {
    _buffer.write(chunk);
    final text = _buffer.toString();
    if (text.length <= limit) return;
    _buffer
      ..clear()
      ..write(text.substring(text.length - limit));
  }

  @override
  String toString() => _buffer.toString();
}

/// Runs the pinned command with T19's code-only environment under a hard
/// timeout that kills the child process group leader.
Future<_BoundedGraphifyRun> _runBoundedGraphify({
  required String executable,
  required List<String> arguments,
  required String workingDirectory,
  required Duration timeout,
}) async {
  final environment = <String, String>{
    ...Platform.environment,
    'GRAPHIFY_NO_BACKUP': '1',
    'GRAPHIFY_NO_AUTO_REFRESH': '1',
  }..remove('GRAPHIFY_OUT');
  final Process process;
  try {
    process = await Process.start(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      environment: environment,
      includeParentEnvironment: false,
    );
  } on ProcessException catch (error) {
    return _BoundedGraphifyRun(
      exitCode: -1,
      timedOut: false,
      output: error.message,
    );
  }
  final output = _TailText(4000);
  final outSub = process.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .listen(output.add);
  final errSub = process.stderr
      .transform(const Utf8Decoder(allowMalformed: true))
      .listen(output.add);
  var timedOut = false;
  final exitCode = await process.exitCode.timeout(
    timeout,
    onTimeout: () {
      timedOut = true;
      process.kill(ProcessSignal.sigkill);
      return process.exitCode;
    },
  );
  await outSub.cancel();
  await errSub.cancel();
  return _BoundedGraphifyRun(
    exitCode: exitCode,
    timedOut: timedOut,
    output: output.toString().trim(),
  );
}

/// True when the graph artifacts are real entries inside [worktree].
///
/// T19 fails closed on symlinked or redirected graph artifacts; the queue
/// checks the owning directory and its two top-level metadata files.
Future<bool> testQueueGraphArtifactsAreSafe(String worktree) async {
  final root = await Directory(worktree).resolveSymbolicLinks();
  final graphDir = p.join(worktree, 'graphify-out');
  if (await FileSystemEntity.isLink(graphDir)) return false;
  for (final name in ['graph.json', 'manifest.json']) {
    final path = p.join(graphDir, name);
    if (await FileSystemEntity.isLink(path)) return false;
    if (!await File(path).exists()) continue;
    final resolved = await File(path).resolveSymbolicLinks();
    if (!p.isWithin(root, resolved)) return false;
  }
  return true;
}

/// The checkout whose graph belongs to [job]'s advanced target head.
Future<String?> testQueueGraphTargetWorktree(
  TestQueueContext context,
  TestQueueJob job,
) async {
  final recorded = job.targetFastForwardWorktree;
  if (recorded != null && recorded.isNotEmpty) return p.normalize(recorded);
  final checkouts = await testQueueTargetCheckoutPaths(
    context,
    job.targetBranch,
  );
  if (checkouts.length == 1) return p.normalize(checkouts.single);
  return null;
}

/// Refreshes the code graph of [targetWorktree] at [targetSha], best-effort.
///
/// Every skip or failure is one warning line in the job log; nothing here
/// throws to the landing path. The graph stays code-only: an existing graph is
/// updated incrementally and a missing one gets T19's code-only bootstrap.
Future<void> rebuildTestQueueGraph({
  required TestQueueContext context,
  required TestQueueJob job,
  required String targetWorktree,
  required String targetSha,
  required void Function(String message) log,
  Duration timeout = testQueueGraphRebuildTimeout,
  Future<String?> Function(String primaryRoot)? toolsRootResolver,
  Future<TestQueueOsLock?> Function(File lockFile)? acquireLock,
}) async {
  final worktree = p.normalize(targetWorktree);
  final graphPath = p.join(worktree, 'graphify-out', 'graph.json');
  if (!await testQueueGraphArtifactsAreSafe(worktree)) {
    log(
      'Graph rebuild skipped: graphify-out in ${context.shortPath(worktree)} '
      'is symlinked or resolves outside the checkout.',
    );
    return;
  }
  final existingStamp = await readGraphBuiltAtCommit(graphPath);
  if (existingStamp == targetSha) {
    log('Code graph already current at $targetSha; nothing to rebuild.');
    return;
  }
  final lock = await (acquireLock ?? TestQueueOsLock.tryAcquire)(
    File(p.join(context.stateDir, testQueueGraphRebuildLockName)),
  );
  if (lock == null) {
    log('Graph rebuild skipped: another rebuild holds the queue graph lock.');
    return;
  }
  try {
    final toolsRoot =
        await (toolsRootResolver ?? resolveTestQueueGraphifyToolsRoot)(
          context.primaryRoot,
        );
    if (toolsRoot == null) {
      log(
        'Graph rebuild skipped: could not resolve the shared Sanad tools root.',
      );
      return;
    }
    final binary = await resolveTestQueueGraphifyBinary(toolsRoot);
    if (binary == null) {
      log(
        'Graph rebuild skipped: pinned $testQueueGraphifyVersionLine is not '
        'installed at $toolsRoot; see the graphify wrapper install recipe.',
      );
      return;
    }
    final hasGraph = await File(graphPath).exists();
    final arguments = hasGraph
        ? const ['update', '.']
        : const ['extract', '.', '--code-only'];
    log(
      'Rebuilding code graph (${hasGraph ? 'incremental update' : 'code-only '
                'bootstrap'}) for $targetSha in ${context.shortPath(worktree)}...',
    );
    final run = await _runBoundedGraphify(
      executable: binary,
      arguments: arguments,
      workingDirectory: worktree,
      timeout: timeout,
    );
    if (run.timedOut) {
      log(
        'Graph rebuild warning: timed out after ${timeout.inSeconds}s; the '
        'landing is unaffected.',
      );
      return;
    }
    if (run.exitCode != 0) {
      final detail = run.output.isEmpty ? '' : ' ${run.output}';
      log(
        'Graph rebuild warning: graphify exited ${run.exitCode}; the landing '
        'is unaffected.$detail',
      );
      return;
    }
    final stamp = await readGraphBuiltAtCommit(graphPath);
    if (stamp == targetSha) {
      log('Code graph rebuilt at $targetSha.');
    } else {
      log(
        'Graph rebuild warning: updated graph is stamped '
        '${stamp ?? '(missing)'} instead of $targetSha; treat it as stale.',
      );
    }
  } on Object catch (error) {
    log('Graph rebuild warning: $error');
  } finally {
    await lock.release();
  }
}

/// Post-advance hook: resolves the advanced checkout and rebuilds its graph.
///
/// Never throws: a rebuild problem is one warning line in the job log and the
/// green landing keeps its verdict.
Future<void> rebuildTestQueueGraphAfterAdvance({
  required TestQueueContext context,
  required TestQueueJob job,
  required void Function(String message) log,
  TestQueueGraphRebuilder? rebuilder,
}) async {
  try {
    final worktree = await testQueueGraphTargetWorktree(context, job);
    if (worktree == null) {
      log(
        'Graph rebuild skipped: no checked-out worktree holds '
        '${job.targetBranch}.',
      );
      return;
    }
    final sha = job.candidate;
    if (sha == null || sha.isEmpty) {
      log('Graph rebuild skipped: the landed commit is unknown.');
      return;
    }
    await (rebuilder ?? rebuildTestQueueGraph)(
      context: context,
      job: job,
      targetWorktree: worktree,
      targetSha: sha,
      log: log,
    );
  } on Object catch (error) {
    log('Graph rebuild warning: $error');
  }
}
