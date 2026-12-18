import 'dart:io';

import 'package:sanad_dev/sanad_dev_cli.dart';

Future<void> main(List<String> args) async {
  final mode = args[0];
  final repo = args[1];
  final startAtMs = int.parse(args[2]);
  final wait = startAtMs - DateTime.now().millisecondsSinceEpoch;
  if (wait > 0) await Future<void>.delayed(Duration(milliseconds: wait));
  final context = await resolveTestQueueContext(callerDirectory: repo);
  if (mode == 'retire') {
    final retired = await retireTestQueueWorkerIfEmpty(
      context,
      processId: 555,
    );
    print(retired ? 'retired' : 'kept');
  } else if (mode == 'enqueue') {
    final marker = args[3];
    final job = await enqueueTestQueueJob(
      context,
      branch: 'race',
      requestedLanes: const ['docs'],
      isAlive: (pid) async => pid == 555,
      startWorker: true,
      startChild: ({
        required String executable,
        required List<String> arguments,
        required String workingDirectory,
        required String callerDirectory,
      }) async {
        await File(marker).writeAsString('started\n');
        return 777;
      },
    );
    print('enqueued ${job.id}');
  }
}
