part of '../../sanad_dev_cli.dart';

class TestQueueCliArguments {
  const TestQueueCliArguments({
    this.branch,
    this.lanes,
    this.targetBranch,
    this.noAdvance = false,
    this.json = false,
    this.brief = false,
    this.id,
    this.backupRemote,
    this.tmpRoot,
    this.help = false,
  });

  final String? branch;
  final String? lanes;
  final String? targetBranch;
  final bool noAdvance;
  final bool json;
  final bool brief;
  final int? id;
  final String? backupRemote;
  final String? tmpRoot;
  final bool help;
}

TestQueueCliArguments parseTestQueueCliArguments(
  String subcommand,
  List<String> args,
) {
  String? branch;
  String? lanes;
  String? targetBranch;
  var noAdvance = false;
  String? backupRemote;
  String? tmpRoot;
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
    } else if (arg == '--target-branch' && i + 1 < args.length) {
      targetBranch = args[++i];
    } else if (arg.startsWith('--target-branch=')) {
      targetBranch = arg.substring('--target-branch='.length);
    } else if (arg == '--no-advance') {
      noAdvance = true;
    } else if (arg == '--backup-remote' && i + 1 < args.length) {
      backupRemote = args[++i];
    } else if (arg.startsWith('--backup-remote=')) {
      backupRemote = arg.substring('--backup-remote='.length);
    } else if (arg == '--tmp-root' && i + 1 < args.length) {
      tmpRoot = args[++i];
    } else if (arg.startsWith('--tmp-root=')) {
      tmpRoot = arg.substring('--tmp-root='.length);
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
    targetBranch: targetBranch,
    noAdvance: noAdvance,
    json: json,
    brief: brief,
    id: id,
    backupRemote: backupRemote,
    tmpRoot: tmpRoot,
    help: help,
  );
}
