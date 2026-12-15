import 'dart:async';

/// One managed tool call's active-execution budget.
///
/// The stopwatch only advances while no elicitation presenter is pending, so
/// the timeout bounds network and server work without counting the human's
/// answer window.
class PausableTimeout {
  PausableTimeout(this.duration);

  final Duration duration;
  final Stopwatch _active = Stopwatch();
  Timer? _timer;
  Completer<dynamic>? _pendingResult;
  int _pauseDepth = 0;
  bool _completed = false;

  Future<T> run<T>(Future<T> future) {
    final result = Completer<T>();
    _pendingResult = result;
    _active.start();
    _schedule();
    future.then(
      (value) {
        _finish();
        if (!result.isCompleted) result.complete(value);
      },
      onError: (Object error, StackTrace stackTrace) {
        _finish();
        if (!result.isCompleted) result.completeError(error, stackTrace);
      },
    );
    return result.future;
  }

  void pause() {
    if (_completed) return;
    _pauseDepth++;
    if (_pauseDepth == 1) {
      _timer?.cancel();
      _timer = null;
      _active.stop();
    }
  }

  void resume() {
    if (_completed || _pauseDepth == 0) return;
    _pauseDepth--;
    if (_pauseDepth == 0) {
      _active.start();
      _schedule();
    }
  }

  void _schedule() {
    if (_completed || _pauseDepth > 0) return;
    final remaining = duration - _active.elapsed;
    if (remaining <= Duration.zero) {
      _expire();
      return;
    }
    _timer?.cancel();
    _timer = Timer(remaining, _expire);
  }

  void _expire() {
    if (_completed || _pauseDepth > 0) return;
    _completed = true;
    _active.stop();
    _timer?.cancel();
    _timer = null;
    final pending = _pendingResult;
    if (pending != null && !pending.isCompleted) {
      pending.completeError(
        TimeoutException(
          'MCP tool call exceeded ${duration.inMilliseconds} ms without an elicitation wait.',
          duration,
        ),
        StackTrace.current,
      );
    }
  }

  void _finish() {
    if (_completed) return;
    _completed = true;
    _timer?.cancel();
    _timer = null;
    _active.stop();
  }
}
