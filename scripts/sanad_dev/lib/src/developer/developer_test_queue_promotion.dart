part of '../../sanad_dev_cli.dart';

const _testQueueReferenceTransactionHook = '''
#!/bin/sh
state="\$1"
input="\$(cat)"
if [ -n "\$GUARD_ORIGINAL_HOOK" ] && [ -x "\$GUARD_ORIGINAL_HOOK" ]; then
  printf '%s' "\$input" | "\$GUARD_ORIGINAL_HOOK" "\$state" || exit \$?
fi
if [ "\$state" != "preparing" ]; then
  exit 0
fi
branch="\$(git symbolic-ref -q HEAD || true)"
target_branch="refs/heads/\$GUARD_TARGET"
if [ "\$branch" != "\$target_branch" ]; then
  exit 1
fi
relevant=0
while IFS=' ' read -r old new ref; do
  if [ -z "\$ref" ]; then
    continue
  fi
  case "\$ref" in
    HEAD|"\$target_branch")
      relevant=1
      if [ "\$old" != "\$GUARD_OLD" ] || [ "\$new" != "\$GUARD_NEW" ]; then
        exit 1
      fi
      ;;
    refs/heads/*)
      exit 1
      ;;
  esac
done <<EOF
\$input
EOF
if [ "\$relevant" = "1" ]; then
  git diff-files --quiet || exit 1
  git diff-index --cached --quiet "\$GUARD_NEW" -- || exit 1
else
  current_head="\$(git rev-parse HEAD 2>/dev/null || true)"
  if [ "\$current_head" = "\$GUARD_OLD" ]; then
    current_target="\$(git rev-parse "\$target_branch" 2>/dev/null || true)"
    if [ "\$current_target" != "\$GUARD_OLD" ]; then
      exit 1
    fi
    git diff-files --quiet || exit 1
    git diff-index --cached --quiet HEAD -- || exit 1
  else
    if [ "\$current_head" != "\$GUARD_NEW" ]; then
      exit 1
    fi
  fi
fi
exit 0
''';

class TestQueueTargetAdvance {
  const TestQueueTargetAdvance({
    this.advanced = false,
    this.failureReason,
    this.requeuedId,
  });

  final bool advanced;
  final String? failureReason;
  final int? requeuedId;
}

Future<String?> _testQueueOriginalHookPath(String worktree) async {
  final result = await runTestQueueGit(worktree, [
    'rev-parse',
    '--path-format=absolute',
    '--git-path',
    'hooks',
  ]);
  if (result.exitCode != 0) return null;
  final hooksDirectory = result.stdout.toString().trim();
  if (hooksDirectory.isEmpty) return null;
  final hook = File(p.join(hooksDirectory, 'reference-transaction'));
  if (!await hook.exists()) return null;
  return hook.path;
}

Future<Directory?> _installTestQueuePromotionHook({
  required String worktree,
  required String targetBranch,
  required String oldSha,
  required String newSha,
  required String? originalHook,
}) async {
  final directory = await Directory.systemTemp.createTemp(
    'sanad-queue-hook-',
  );
  final hook = File(p.join(directory.path, 'reference-transaction'));
  await hook.writeAsString(_testQueueReferenceTransactionHook);
  final chmod = await Process.run('chmod', ['+x', hook.path]);
  if (chmod.exitCode != 0) {
    await directory.delete(recursive: true);
    return null;
  }
  return directory;
}

Future<void> _rollbackTestQueueTargetCheckout({
  required String worktree,
  required String targetBranch,
  required String oldSha,
  required String candidateSha,
}) async {
  final head = await runTestQueueGit(worktree, ['rev-parse', 'HEAD']);
  if (head.exitCode != 0 || head.stdout.toString().trim() != oldSha) return;
  final target = await runTestQueueGit(worktree, [
    'rev-parse',
    'refs/heads/$targetBranch',
  ]);
  if (target.exitCode != 0 || target.stdout.toString().trim() != oldSha) {
    return;
  }
  final cached = await runTestQueueGit(worktree, [
    'diff-index',
    '--cached',
    '--quiet',
    candidateSha,
    '--',
  ]);
  if (cached.exitCode != 0) return;
  await runTestQueueGit(worktree, ['reset', '--merge', oldSha]);
}

Future<bool> _promoteCheckedOutTarget({
  required String worktree,
  required String targetBranch,
  required String oldSha,
  required String candidateSha,
  required void Function(String message) log,
}) async {
  final originalHook = await _testQueueOriginalHookPath(worktree);
  final hooks = await _installTestQueuePromotionHook(
    worktree: worktree,
    targetBranch: targetBranch,
    oldSha: oldSha,
    newSha: candidateSha,
    originalHook: originalHook,
  );
  if (hooks == null) {
    log('Could not stage the guarded promotion hook.');
    return false;
  }
  try {
    final environment = <String, String>{
      ...Platform.environment,
      'GUARD_TARGET': targetBranch,
      'GUARD_OLD': oldSha,
      'GUARD_NEW': candidateSha,
      'GUARD_ORIGINAL_HOOK': originalHook ?? '',
    };
    final merged = await Process.run(
      'git',
      [
        '-C',
        worktree,
        '-c',
        'core.hooksPath=${hooks.path}',
        'merge',
        '--ff-only',
        '--no-overwrite-ignore',
        candidateSha,
      ],
      environment: environment,
    );
    if (merged.exitCode == 0) return true;
    final output = '${merged.stdout}${merged.stderr}'.trim();
    if (output.isNotEmpty) log(output);
    log(
      'Guarded promotion of $worktree failed (exit ${merged.exitCode}); '
      'target branch is unchanged.',
    );
    await _rollbackTestQueueTargetCheckout(
      worktree: worktree,
      targetBranch: targetBranch,
      oldSha: oldSha,
      candidateSha: candidateSha,
    );
    return false;
  } on ProcessException catch (error) {
    log('Could not run git for guarded promotion: ${error.message}');
    return false;
  } finally {
    try {
      await hooks.delete(recursive: true);
    } on FileSystemException {
      // Hook staging cleanup is best-effort; it lives under system temp.
    }
  }
}

/// Advances the job's target branch, using one guarded checked-out promotion
/// when the target is checked out, or a compare-and-swap ref update otherwise.
///
/// A checked-out target must still be the job's target branch at its original
/// path, clean through the mutation, and exactly at [baseSha] moving to
/// [candidateSha]. Checkout promotion failure never falls through to a
/// ref-only advance.
Future<TestQueueTargetAdvance> advanceTestQueueTarget({
  required TestQueueContext context,
  required TestQueueJob job,
  required List<String> initialCheckouts,
  required String baseSha,
  required String candidateSha,
  required DateTime Function() clock,
  required void Function(String message) log,
}) async {
  final targetRef = 'refs/heads/${job.targetBranch}';
  final currentCheckouts = await testQueueTargetCheckoutPaths(
    context,
    job.targetBranch,
  );
  final currentNormalized = currentCheckouts.map(p.normalize).toSet();
  if (initialCheckouts.isNotEmpty &&
      (currentCheckouts.length != initialCheckouts.length ||
          !initialCheckouts
              .map(p.normalize)
              .every(currentNormalized.contains))) {
    log(
      'Refusing advance: target ${job.targetBranch} checkout changed since '
      'job start.',
    );
    return const TestQueueTargetAdvance(failureReason: 'update-error');
  }
  if (currentCheckouts.length > 1) {
    log(
      'Refusing advance: target ${job.targetBranch} is checked out in multiple '
      'worktrees.',
    );
    return const TestQueueTargetAdvance(failureReason: 'update-error');
  }
  final dirtyCheckouts = await testQueueDirtyTargetCheckoutPaths(
    currentCheckouts,
  );
  if (dirtyCheckouts.isNotEmpty) {
    final reason = testQueueTargetDirtyFailure(dirtyCheckouts);
    log('Refusing advance: $reason');
    return TestQueueTargetAdvance(failureReason: reason);
  }
  if (!await _cleanupTestQueueCandidate(context)) {
    log('Candidate worktree cleanup failed before promotion.');
    return const TestQueueTargetAdvance(failureReason: 'cleanup-failed');
  }
  if (currentCheckouts.isEmpty) {
    final advance = await runTestQueueGit(context.primaryRoot, [
      'update-ref',
      targetRef,
      candidateSha,
      baseSha,
    ]);
    if (advance.exitCode == 0) {
      log('Advanced ${job.targetBranch} to $candidateSha.');
      return const TestQueueTargetAdvance(advanced: true);
    }
    final currentResult = await runTestQueueGit(context.primaryRoot, [
      'rev-parse',
      '--verify',
      '--quiet',
      targetRef,
    ]);
    final current = currentResult.exitCode == 0
        ? currentResult.stdout.toString().trim()
        : null;
    if (current == candidateSha) {
      log('${job.targetBranch} already points at $candidateSha.');
      return const TestQueueTargetAdvance(advanced: true);
    }
    if (current != null && current != baseSha) {
      log('${job.targetBranch} moved before advance; re-queueing ${job.branch}.');
      final requeued = await enqueueTestQueueJob(
        context,
        branch: job.branch,
        requestedLanes: job.requestedLanes,
        targetBranch: job.targetBranch,
        noAdvance: job.noAdvance,
        now: clock,
      );
      job.requeuedId = requeued.id;
      return TestQueueTargetAdvance(requeuedId: requeued.id);
    }
    log('Could not update ${job.targetBranch}: ${advance.stderr}');
    return const TestQueueTargetAdvance(failureReason: 'update-error');
  }
  final worktree = p.normalize(currentCheckouts.single);
  job.targetFastForwardWorktree = worktree;
  final promoted = await _promoteCheckedOutTarget(
    worktree: worktree,
    targetBranch: job.targetBranch,
    oldSha: baseSha,
    candidateSha: candidateSha,
    log: log,
  );
  if (!promoted) {
    job.targetFastForwarded = false;
    return const TestQueueTargetAdvance(failureReason: 'update-error');
  }
  final head = await runTestQueueGit(worktree, ['rev-parse', 'HEAD']);
  final target = await runTestQueueGit(context.primaryRoot, [
    'rev-parse',
    '--verify',
    '--quiet',
    targetRef,
  ]);
  if (head.exitCode != 0 ||
      head.stdout.toString().trim() != candidateSha ||
      target.exitCode != 0 ||
      target.stdout.toString().trim() != candidateSha) {
    log('Guarded promotion did not leave the target at $candidateSha.');
    return const TestQueueTargetAdvance(failureReason: 'update-error');
  }
  job.targetFastForwarded = true;
  log('Fast-forwarded checked-out target worktree $worktree to $candidateSha.');
  log('Advanced ${job.targetBranch} to $candidateSha.');
  return const TestQueueTargetAdvance(advanced: true);
}
