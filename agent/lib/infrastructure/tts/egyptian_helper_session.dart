/// One child process of the Egyptian voice helper, from spawn to reap.
///
/// Owns stdout decoding, the `ready` handshake and a single stop path: a
/// protocol violation, an unexpected exit, a closed stdout, a ready timeout
/// and an explicit stop all go through [EgyptianHelperSession.stop], which
/// reports the failure once, ends the child, and waits until it is reaped.
/// The caller decides when to stop and what each frame means.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'egyptian_tts_protocol.dart';
import 'tts_engine.dart';

class EgyptianHelperSession {
  EgyptianHelperSession._(this._process);

  final Process _process;
  final TtsLineBuffer _lines = TtsLineBuffer();
  final Completer<void> _ready = Completer<void>();
  StreamSubscription<List<int>>? _stdoutSub;
  Timer? _readyTimer;
  Future<void>? _teardown;
  Duration _shutdownTimeout = const Duration(seconds: 3);
  bool readyComplete = false;
  TtsException? failure;

  /// Delivers every frame after `ready` to the worker.
  late void Function(EgyptianHelperSession session, TtsFrame frame) onFrame;

  /// Called once when the session stops, before the child is ended, so the
  /// owner can fail its requests at once.
  late void Function(EgyptianHelperSession session, TtsException reason) onEnd;

  /// Called once after the child was reaped and the pipes are closed.
  late void Function(EgyptianHelperSession session) onClosed;

  bool get stopping => _teardown != null;

  /// Deduplicated teardown future once stopping; null while alive.
  Future<void>? get stopped => _teardown;

  Future<void> get ready => _ready.future;

  bool get alive => !stopping;

  /// Spawns the helper and arms its ready timer. The child is owned at once,
  /// so the worker can stop it while the handshake is still pending.
  static Future<EgyptianHelperSession> spawn({
    required String executable,
    required String workingDirectory,
    required Map<String, String> environment,
    required Duration readyTimeout,
    required Duration shutdownTimeout,
    required void Function(EgyptianHelperSession session, TtsFrame frame)
    onFrame,
    required void Function(EgyptianHelperSession session, TtsException reason)
    onEnd,
    required void Function(EgyptianHelperSession session) onClosed,
  }) async {
    final Process process;
    try {
      process = await Process.start(
        executable,
        const <String>[],
        workingDirectory: workingDirectory,
        environment: environment,
        includeParentEnvironment: false,
      );
    } on ProcessException {
      throw const TtsException(
        'helper_failed',
        'the Egyptian voice helper could not start',
      );
    }
    final session = EgyptianHelperSession._(process)
      .._shutdownTimeout = shutdownTimeout
      ..onFrame = onFrame
      ..onEnd = onEnd
      ..onClosed = onClosed;
    session._listen(readyTimeout);
    return session;
  }

  /// Waits for the ready frame; throws the typed failure (spawn failure, an
  /// exit before ready, a protocol violation, a stop by the owner, or a ready
  /// timeout). The child is already stopped when it throws.
  Future<void> waitReady() async {
    try {
      await _ready.future;
    } on TtsException {
      final stopped = _teardown;
      if (stopped != null) await stopped;
      rethrow;
    }
    final stopped = _teardown;
    if (stopped != null) {
      await stopped;
      throw failure ??
          const TtsException(
            'helper_crashed',
            'the Egyptian voice helper stopped unexpectedly',
          );
    }
  }

  void _listen(Duration readyTimeout) {
    _stdoutSub = _process.stdout.listen(
      _onStdout,
      onError: (Object _) {},
      onDone: () => _fail(
        const TtsException(
          'helper_crashed',
          'the Egyptian voice helper stopped unexpectedly',
        ),
      ),
    );
    unawaited(
      _process.stderr.drain<void>().then<void>((_) {}, onError: (Object _) {}),
    );
    unawaited(_process.stdin.done.then<void>((_) {}, onError: (Object _) {}));
    // Read through stdout EOF so buffered terminal frames win over exitCode.
    _readyTimer = Timer(readyTimeout, () {
      if (_ready.isCompleted) return;
      _fail(
        const TtsException(
          'ready_timeout',
          'the Egyptian voice helper did not answer ready',
        ),
      );
    });
  }

  void _onStdout(List<int> chunk) {
    if (stopping) return;
    try {
      for (final line in _lines.feed(chunk)) {
        final frame = decodeTtsFrame(line);
        if (frame == null) continue;
        if (frame is TtsReadyFrame) {
          if (_ready.isCompleted) continue;
          readyComplete = true;
          _readyTimer?.cancel();
          _readyTimer = null;
          _ready.complete();
          continue;
        }
        if (!readyComplete) {
          if (frame case TtsErrorFrame(id: null, :final code, :final message)) {
            _fail(TtsException(code, message));
            return;
          }
          throw const TtsProtocolException(
            'a frame arrived before the ready frame',
          );
        }
        onFrame(this, frame);
        if (stopping) return;
      }
    } on TtsProtocolException catch (error) {
      _fail(TtsException('protocol_error', error.message));
    }
  }

  void _fail(TtsException reason) {
    if (stopping) return;
    unawaited(stop(quit: false, reason: reason));
  }

  /// The single teardown path: reports [reason] once, ends the child (asking
  /// it to quit when [quit]), waits for exit, kills on timeout, closes the
  /// pipes, and clears the owner's reference. Duplicate calls share one
  /// future.
  Future<void> stop({required bool quit, required TtsException reason}) {
    return _teardown ??= _run(quit: quit, reason: reason);
  }

  Future<void> _run({required bool quit, required TtsException reason}) async {
    failure = reason;
    _readyTimer?.cancel();
    _readyTimer = null;
    if (!_ready.isCompleted) _ready.completeError(reason);
    onEnd(this, reason);
    if (quit) write(<String, Object?>{'cmd': 'quit'});
    try {
      await _process.exitCode.timeout(_shutdownTimeout);
    } on TimeoutException {
      _process.kill(ProcessSignal.sigkill);
      try {
        await _process.exitCode.timeout(_shutdownTimeout);
      } on TimeoutException {
        // Unkillable: stop waiting; the OS reaps it when it can.
      }
    } on Object {
      // The process already exited.
    }
    final stdoutSub = _stdoutSub;
    _stdoutSub = null;
    await stdoutSub?.cancel();
    _lines.clear();
    try {
      await _process.stdin.close();
    } on Object {
      // The pipe is already gone.
    }
    onClosed(this);
  }

  /// Writes one command line; a closed pipe is reported by the exit handler.
  void write(Map<String, Object?> message) {
    try {
      // The pipe drains writes in order; flush would lock the sink.
      _process.stdin.writeln(jsonEncode(message));
    } on Object {
      // Reported by the exit handler.
    }
  }
}
