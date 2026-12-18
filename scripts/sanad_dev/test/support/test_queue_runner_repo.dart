import 'dart:io';

import 'package:path/path.dart' as p;

Future<ProcessResult> queueTestGit(String cwd, List<String> args) =>
    Process.run('git', ['-C', cwd, ...args]);

Future<String> queueTestGitOut(String cwd, List<String> args) async {
  final result = await queueTestGit(cwd, args);
  if (result.exitCode != 0) {
    throw StateError('git ${args.join(' ')} failed: ${result.stderr}');
  }
  return result.stdout.toString().trim();
}

Future<Directory> createTestQueueRepo({
  String laneInputs = 'glob docs *.txt\n',
  bool includeLaneInputs = true,
}) async {
  final repo = await Directory.systemTemp.createTemp('sanad-queue-runner-');
  await queueTestGit(repo.path, ['init']);
  await queueTestGit(repo.path, ['config', 'user.name', 'Test']);
  await queueTestGit(repo.path, ['config', 'user.email', 'test@example.com']);
  await queueTestGit(repo.path, ['config', 'commit.gpgsign', 'false']);
  await Directory('${repo.path}/scripts/ci').create(recursive: true);
  if (includeLaneInputs) {
    await File(
      '${repo.path}/scripts/ci/lane_inputs.txt',
    ).writeAsString(laneInputs);
  }
  await File('${repo.path}/shared.txt').writeAsString('base\n');
  await queueTestGit(repo.path, ['add', '.']);
  await queueTestGit(repo.path, ['commit', '-m', 'base']);
  await queueTestGit(repo.path, ['branch', '-M', 'main']);
  return repo;
}

Future<String> commitTestQueueChange(
  Directory repo,
  String path,
  String content,
  String message,
) async {
  final file = File(p.join(repo.path, path));
  await file.parent.create(recursive: true);
  await file.writeAsString(content);
  await queueTestGit(repo.path, ['add', '.']);
  await queueTestGit(repo.path, ['commit', '-m', message]);
  return queueTestGitOut(repo.path, ['rev-parse', 'HEAD']);
}

Future<String> mainIntegrationSha(Directory repo) =>
    queueTestGitOut(repo.path, ['rev-parse', 'refs/heads/main']);

/// Leaves `main` unchecked-out so the queue ref update does not fast-forward
/// the primary worktree during unrelated tests.
Future<void> detachTestQueueIntegration(Directory repo) async {
  final result = await queueTestGit(repo.path, [
    'checkout',
    '--detach',
    'main',
  ]);
  if (result.exitCode != 0) {
    throw StateError('git checkout --detach failed: ${result.stderr}');
  }
}
