import 'dart:io';

import 'package:sanad_dev/src/infrastructure/test_queue_lock.dart';

Future<void> main(List<String> args) async {
  final lockPath = args[0];
  final holdMs = int.parse(args[1]);
  final startAtMs = args.length > 2 ? int.parse(args[2]) : 0;
  final wait = startAtMs - DateTime.now().millisecondsSinceEpoch;
  if (wait > 0) await Future<void>.delayed(Duration(milliseconds: wait));
  final lock = await TestQueueOsLock.tryAcquire(File(lockPath));
  if (lock == null) {
    print('busy');
    return;
  }
  print('acquired');
  await stdout.flush();
  await Future<void>.delayed(Duration(milliseconds: holdMs));
  await lock.release();
}
