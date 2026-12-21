import 'dart:io';

import 'package:sanad_dev/sanad_dev_cli.dart';

/// Leaves the workload's process group, starts a surviving child, and exits.
///
/// Group lifecycle tests use it as real escaped work: the survivor is a
/// platform binary that keeps every inherited marker (environment and open
/// descriptors) while no longer being a member of the group that owns the
/// reservation. Its pid is written to the file given as the first argument.
Future<void> main(List<String> args) async {
  ensureTestQueueProcessGroupLeader();
  final survivor = await Process.start('/bin/sleep', ['60']);
  await File(args.first).writeAsString('${survivor.pid}\n', flush: true);
  exit(0);
}
