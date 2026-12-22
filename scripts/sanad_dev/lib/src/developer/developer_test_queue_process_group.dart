part of '../../sanad_dev_cli.dart';

typedef _TestQueueNoArgNative = Int32 Function();

/// Makes the invoking POSIX worker process a process-group leader.
///
/// Every suite command inherits that group, so killing the recorded group
/// reaches the worker's whole process tree. If the process is already its own
/// group leader, no new session is created.
int testQueueBecomeProcessGroupLeader({
  required int processId,
  required int Function() getProcessGroup,
  required int Function() createSession,
}) {
  final current = getProcessGroup();
  if (current == processId) return current;
  final created = createSession();
  final after = getProcessGroup();
  if (created == -1 || after != processId) {
    throw const TestQueueException(
      'Could not make the test-queue worker a process-group leader.',
    );
  }
  return after;
}

/// The invoking process's own process-group id.
int currentProcessGroupId() {
  ensureTestQueuePosixPlatform();
  final libc = DynamicLibrary.process();
  final getpgrp = libc.lookupFunction<_TestQueueNoArgNative, int Function()>(
    'getpgrp',
  );
  return getpgrp();
}

int ensureTestQueueProcessGroupLeader() {
  ensureTestQueuePosixPlatform();
  final libc = DynamicLibrary.process();
  final getpgrp = libc.lookupFunction<_TestQueueNoArgNative, int Function()>(
    'getpgrp',
  );
  final setsid = libc.lookupFunction<_TestQueueNoArgNative, int Function()>(
    'setsid',
  );
  return testQueueBecomeProcessGroupLeader(
    processId: pid,
    getProcessGroup: getpgrp,
    createSession: setsid,
  );
}
