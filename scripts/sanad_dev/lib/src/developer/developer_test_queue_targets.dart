part of '../../sanad_dev_cli.dart';

/// Parses `git worktree list --porcelain` for worktrees that check out
/// [targetBranch] as a branch.
List<String> parseTestQueueTargetCheckouts(
  String porcelain,
  String targetBranch,
) {
  final paths = <String>[];
  final ref = 'branch refs/heads/${targetBranch.trim()}';
  String? current;
  for (final line in porcelain.split('\n')) {
    if (line.startsWith('worktree ')) {
      current = p.normalize(line.substring('worktree '.length).trim());
    } else if (line.trim() == ref && current != null) {
      paths.add(current);
    }
  }
  return paths;
}

Future<List<String>> testQueueTargetCheckoutPaths(
  TestQueueContext context,
  String targetBranch,
) async {
  final result = await runTestQueueGit(context.workspaceRoot, [
    'worktree',
    'list',
    '--porcelain',
  ]);
  if (result.exitCode != 0) return const [];
  return parseTestQueueTargetCheckouts(
    result.stdout.toString(),
    targetBranch,
  );
}

String testQueueTargetCheckoutWarning(
  List<String> paths,
  String targetBranch,
) {
  final where = paths.join(', ');
  return 'Warning: target branch $targetBranch is checked out in $where; '
      'a clean worktree will be fast-forwarded after advance.';
}

String testQueueTargetDirtyFailure(List<String> paths) =>
    'update-error: target checked out with local changes in ${paths.join(', ')}';

/// Returns the checked-out target worktrees that have tracked changes.
/// Untracked files are allowed; a clean worktree is fast-forwarded after the
/// advance.
Future<List<String>> testQueueDirtyTargetCheckoutPaths(
  List<String> paths,
) async {
  final dirty = <String>[];
  for (final path in paths) {
    final status = await runTestQueueGit(path, [
      'status',
      '--porcelain',
      '--untracked-files=no',
    ]);
    if (status.exitCode != 0 || status.stdout.toString().trim().isNotEmpty) {
      dirty.add(path);
    }
  }
  return dirty;
}

Future<bool> testQueueWorktreeRegistered({
  required TestQueueContext context,
  required String path,
}) async {
  final result = await runTestQueueGit(context.workspaceRoot, [
    'worktree',
    'list',
    '--porcelain',
  ]);
  if (result.exitCode != 0) return false;
  for (final line in result.stdout.toString().split('\n')) {
    if (!line.startsWith('worktree ')) continue;
    final listed = p.normalize(line.substring('worktree '.length).trim());
    if (p.equals(listed, p.normalize(path))) return true;
  }
  return false;
}

Future<void> fastForwardTestQueueTargetWorktrees(
  TestQueueJob job,
  List<String> worktrees,
  String candidateSha,
  void Function(String message) log,
) async {
  if (worktrees.isEmpty) return;
  job.targetFastForwardWorktree = worktrees.first;
  var allFastForwarded = true;
  for (final worktree in worktrees) {
    final merged = await runTestQueueGit(worktree, [
      'merge',
      '--ff-only',
      candidateSha,
    ]);
    if (merged.exitCode == 0) {
      log('Fast-forwarded checked-out target worktree $worktree.');
    } else {
      allFastForwarded = false;
      log(
        'Fast-forward of checked-out target worktree $worktree failed: '
        '${merged.stderr}',
      );
    }
  }
  job.targetFastForwarded = allFastForwarded;
}
