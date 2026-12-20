import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';

/// Takes slot 0 under the coordination lock, releases that lock, and keeps the
/// slot for [holdSeconds] so a racing settings request observes it held.
Future<void> main(List<String> args) async {
  final root = SharedTestRunnerRoot(args[0]);
  final holdSeconds = int.parse(args[1]);
  await prepareSharedTestRunnerRoot(root);
  final slot = await withSharedTestRunnerCoordinationLock(
    root,
    () => tryAcquireSharedTestRunnerSlot(root, 1),
  );
  if (slot == null) {
    stderr.writeln('slot unavailable');
    exit(2);
  }
  stdout.writeln('slot-held');
  await stdout.flush();
  await Future<void>.delayed(Duration(seconds: holdSeconds));
  await slot.release();
  stdout.writeln('released ${p.basename(root.directory)}');
  await stdout.flush();
}
