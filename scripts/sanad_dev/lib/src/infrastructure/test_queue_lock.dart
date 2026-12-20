import 'dart:async';
import 'dart:io';

/// An OS-backed exclusive advisory lock on [lockFile].
///
/// Ownership belongs to the open file description held by this process and is
/// released automatically when the process exits or is killed. Replacement is
/// atomic: there is no compare-then-unlink stale reclaim window.
class TestQueueOsLock {
  TestQueueOsLock._(this._handle, this.lockFile);

  final RandomAccessFile _handle;
  final File lockFile;
  bool _released = false;

  /// Acquires the lock without waiting, or returns null when it is held.
  static Future<TestQueueOsLock?> tryAcquire(File lockFile) async {
    await lockFile.parent.create(recursive: true);
    final handle = await lockFile.open(mode: FileMode.append);
    try {
      await handle.lock(FileLock.exclusive);
      return TestQueueOsLock._(handle, lockFile);
    } on FileSystemException {
      await handle.close();
      return null;
    }
  }

  /// Waits until the lock is acquired or [timeout] expires.
  ///
  /// The lock file stays open for the whole wait, so a blocked caller is
  /// observable through the OS open-file table without extra instrumentation.
  static Future<TestQueueOsLock> acquire(
    File lockFile, {
    Duration poll = const Duration(milliseconds: 50),
    Duration? timeout,
  }) async {
    await lockFile.parent.create(recursive: true);
    final handle = await lockFile.open(mode: FileMode.append);
    final deadline = timeout == null ? null : DateTime.now().add(timeout);
    while (true) {
      try {
        await handle.lock(FileLock.exclusive);
        return TestQueueOsLock._(handle, lockFile);
      } on FileSystemException {
        if (deadline != null && !DateTime.now().isBefore(deadline)) {
          await handle.close();
          throw TimeoutException('Timed out waiting for ${lockFile.path}.');
        }
        await Future<void>.delayed(poll);
      }
    }
  }

  Future<void> release() async {
    if (_released) return;
    _released = true;
    try {
      await _handle.unlock();
    } on FileSystemException {
      // Closing the handle releases the lock even if unlock fails.
    }
    await _handle.close();
  }
}

/// True when another process currently holds the OS lock on [lockFile].
Future<bool> isTestQueueOsLockHeld(File lockFile) async {
  final lock = await TestQueueOsLock.tryAcquire(lockFile);
  if (lock == null) return true;
  await lock.release();
  return false;
}
