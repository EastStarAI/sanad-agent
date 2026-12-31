import 'dart:async';

import 'dictation_audio_capture.dart';

/// Owns the physical recorder shared by every dictation take.
///
/// Opens and stops run one at a time and finish only when the platform
/// recorder really finishes them; a caller timing out never releases this gate.
/// An opening whose take was abandoned is stopped as soon as it completes,
/// before the next present take may open.
class DictationRecorderGate {
  DictationRecorderGate(this._capture);

  final DictationCapture _capture;

  Future<void>? _tail;
  int _owner = 0;
  bool _disposed = false;

  /// Opens the recorder for [take] if [isPresent] still says the take owns the
  /// session when its turn starts and when the platform start resolves.
  ///
  /// [onOpened] runs before the next queued operation, so a stop queued behind
  /// this opening cannot close the stream before its listener exists.
  /// Returns null when an abandoned take never opens; a failed or abandoned
  /// opening leaves the physical recorder stopped before the next operation.
  Future<Stream<List<int>>?> open(
    int take, {
    required bool Function() isPresent,
    required void Function(bool waiting) onPermissionWait,
    void Function(Stream<List<int>> stream)? onOpened,
  }) {
    return _enqueue(() async {
      if (_disposed || !isPresent()) return null;
      // The OS may wait for the user here; that is not a native open stall.
      onPermissionWait(true);
      final allowed = await _capture.hasPermission();
      if (!isPresent()) return null;
      if (!allowed) throw const DictationMicrophoneDenied();
      onPermissionWait(false);
      final Stream<List<int>> stream;
      try {
        stream = await _capture.start();
      } on Object {
        await _stopPhysical();
        rethrow;
      }
      if (_disposed || !isPresent()) {
        await _stopPhysical();
        return null;
      }
      _owner = take;
      onOpened?.call(stream);
      return stream;
    });
  }

  /// Stops the recorder for the current take, waiting for the real stop.
  Future<void> stop() {
    return _enqueue(() async {
      if (_owner == 0) return;
      await _stopPhysical();
      _owner = 0;
    });
  }

  /// Stops the recorder only when [take] still owns it.
  Future<void> abandon(int take) {
    return _enqueue(() async {
      if (_owner != take) return;
      await _stopPhysical();
      if (_owner == take) _owner = 0;
    });
  }

  /// Stops any open recorder and disposes it after every queued operation.
  Future<void> dispose() {
    return _enqueue(() async {
      if (_disposed) return;
      _disposed = true;
      if (_owner != 0) {
        await _stopPhysical();
        _owner = 0;
      }
      try {
        await _capture.dispose();
      } on Object {
        // The recorder may already be gone.
      }
    });
  }

  Future<void> _stopPhysical() async {
    try {
      await _capture.stop();
    } on Object {
      // A recorder that has gone away has nothing left to stop.
    }
  }

  Future<T> _enqueue<T>(Future<T> Function() action) {
    final result = Completer<T>();
    Future<void> run() async {
      try {
        result.complete(await action());
      } on Object catch (error, stackTrace) {
        if (!result.isCompleted) result.completeError(error, stackTrace);
      }
    }

    final previous = _tail;
    final next = previous == null ? run() : previous.then((_) => run());
    _tail = next;
    return result.future;
  }
}
