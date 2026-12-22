import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';

/// Holds the coordination lock while it takes slot 0, announces that the slot
/// is committed, and keeps holding the lock until the parent writes
/// `release` on stdin. After releasing the coordination lock it keeps the slot
/// for [holdSeconds] so a racing settings request observes the busy state.
Future<void> main(List<String> args) async {
  final root = SharedTestRunnerRoot(args[0]);
  final holdSeconds = int.parse(args[1]);
  await prepareSharedTestRunnerRoot(root);
  final slot = await withSharedTestRunnerCoordinationLock(root, () async {
    final acquired = await tryAcquireSharedTestRunnerSlot(root, 1);
    if (acquired == null) {
      stderr.writeln('slot unavailable');
      exit(2);
    }
    await File(
      p.join(root.directory, 'admission-committed'),
    ).writeAsString('committed\n');
    stdout.writeln('slot-committed');
    await stdout.flush();
    final lines = stdin
        .transform(const SystemEncoding().decoder)
        .transform(const LineSplitter());
    await lines.firstWhere((line) => line.trim() == 'release');
    return acquired;
  });
  stdout.writeln('released-coordination');
  await stdout.flush();
  await Future<void>.delayed(Duration(seconds: holdSeconds));
  await slot.release();
  stdout.writeln(jsonEncode({'released': p.basename(root.directory)}));
  await stdout.flush();
}
