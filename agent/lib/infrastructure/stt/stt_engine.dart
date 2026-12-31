/// Dictation engine: the daemon-facing handle for one recognition session.
///
/// The engine never touches native handles itself. It owns a worker isolate
/// (see `package:sanad_stt_sherpa`), forwards audio with bounded backpressure, and
/// republishes the worker's messages as [SttEvent]s.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:sanad_stt_sherpa/sanad_stt_sherpa.dart';

import 'stt_model_store.dart';
import 'stt_types.dart';
import 'whispercpp_isolate.dart';

abstract class SttEngine {
  /// Typed events for this session. Completes when the worker closes.
  Stream<SttEvent> get events;

  /// The readiness the worker already reported, if it has one.
  ///
  /// The engine loads the recognizer before a session subscribes to [events],
  /// so the ready event must be replayable or the client would wait forever.
  SttReadyEvent? get ready;

  /// Whether this engine may be parked warm for the next session.
  ///
  /// Defaults to true so a new recognizer implementation (for example a
  /// hosted/cloud adapter) is reusable until it proves otherwise. An engine
  /// sets it false — directly, or through [invalidateWarmReuse] — once its
  /// last finish failed or its state can no longer be trusted warm.
  bool get warmReusable => _invalidated[this] != true;

  static final _invalidated = Expando<bool>();

  /// Marks this engine ineligible for warm reuse after the current session.
  ///
  /// The session calls this when a finish fails or has not settled by the
  /// time an interruption lands, so reuse never depends on the concrete
  /// engine type.
  void invalidateWarmReuse() => _invalidated[this] = true;

  /// Spawns the worker and loads the recognizer.
  ///
  /// [sherpaNativeDir] is the directory the packaged sherpa libraries live in,
  /// or null when the worker must resolve the library itself (a source run).
  /// The whisper.cpp engine ignores it.
  Future<void> start(
    SttModelFiles files, {
    required String modelId,
    int threads = 2,
    bool useGpu = true,
    String? sherpaNativeDir,
  });

  /// Queues 16 kHz mono PCM16 little-endian audio.
  void acceptAudio(Uint8List pcm16);

  /// Flushes the tail segment and completes the session.
  ///
  /// Implementations should bound this wait themselves; the session treats a
  /// finish that has not settled by an interruption as not reusable.
  Future<void> finish();

  /// Prepares a finished engine for a new session without reloading the model.
  ///
  /// Only meaningful when the engine was kept warm between sessions; a fresh
  /// engine is already in this state.
  Future<void> reset();

  /// Drops pending audio and any in-flight decode result.
  ///
  /// This need not settle a pending [finish]: the session owns interruption
  /// and never waits for `finish` after a cancel.
  Future<void> cancel();

  Future<void> dispose();
}

class SherpaSttEngine implements SttEngine {
  /// Bound on waiting for admitted audio to drain and for the worker's final
  /// result. A batch model decodes the whole utterance here, which is many
  /// times real time on long recordings, so the wait is generous rather than a
  /// timeout in disguise: closing early would throw the transcript away.
  static const Duration defaultFinishTimeout = Duration(seconds: 300);

  static const SttException _finishTimeoutError = SttException(
    'finish_timeout',
    'the dictation worker did not finish within the finish timeout',
  );

  SherpaSttEngine({
    this.maxQueuedChunks = 200,
    this.entryPoint = sherpaWorkerEntry,
    this.finishTimeout = defaultFinishTimeout,
  });

  /// The isolate body: `sherpaWorkerEntry` for sherpa, `whisperCppWorkerEntry` for
  /// the whisper.cpp engine. Everything above this line is engine-agnostic.
  final void Function(SendPort) entryPoint;

  /// Maximum wait for `finish`, covering both queued audio draining and the
  /// worker's own decode. Overridable so the drain bound is testable without a
  /// five-minute wait.
  final Duration finishTimeout;

  /// High-water mark of queued audio chunks (~100 ms each, so 20 s). Audio
  /// beyond it is dropped and counted instead of growing without bound. The
  /// worst-case Egyptian segment (10 s, RTF 0.53) needs ~5.3 s of buffer.
  final int maxQueuedChunks;

  final StreamController<SttEvent> _events =
      StreamController<SttEvent>.broadcast();
  final Queue<Uint8List> _queue = ListQueue<Uint8List>();

  /// Daemon-side logger for worker metadata lines (gate measurements, typed
  /// codes). Never audio or transcript text.
  final Logger _logger = Logger('SttEngine');

  SendPort? _inbox;
  ReceivePort? _outbox;
  Completer<void>? _ready;
  bool _busy = false;
  bool _closed = false;

  /// The present take number. Every command carries it and every worker
  /// answer copies it back; answers for any other take are ignored whole.
  /// Cancel and reset start a new take, so no stale idle can release a frame
  /// or lift suppression for the wrong take.
  int _take = 0;

  /// Take of the latest init/cancel/reset still awaiting its answer. An error
  /// answering that control retires the engine instead of leaving a mute
  /// warm worker behind.
  int? _pendingControlTake;

  ReceivePort? _controlPort;
  int _droppedChunks = 0;
  Completer<void>? _finished;
  bool _finishRequested = false;

  /// True while a `finish` command has been posted to the worker and its
  /// `done` has not come back: the worker may be inside a long native decode
  /// that cannot process a following cancel until it returns.
  bool _finishPosted = false;

  bool _warmReusable = true;

  /// False once a finish ended by error, crash or timeout, once a cancel
  /// landed behind a posted finish decode, once a cancel/reset itself
  /// errored, or once disposed: the next take must build a fresh engine
  /// instead of reusing this worker.
  @override
  bool get warmReusable => _warmReusable;

  @override
  void invalidateWarmReuse() => _warmReusable = false;

  /// Completes when the worker reports it freed its native handles.
  ///
  /// Killing the isolate first skipped the worker's `free()` calls, so every
  /// session leaked its model: measured 661 → 1045 → 1332 MB across three
  /// consecutive multilingual sessions, roughly one model per session.
  final Completer<void> _workerClosed = Completer<void>();
  int _threads = 0;

  /// `malloc_zone_pressure_relief(NULL, 0)`.
  ///
  /// Freeing a 300 MB model marks its malloc regions empty, but the allocator
  /// keeps them resident: measured 669 MB → 1.2 GB over six consecutive
  /// sessions even after the worker freed everything. Asking the system to
  /// relieve the pressure hands those pages back instead of letting them
  /// accumulate for the lifetime of the daemon.
  static final int Function(Pointer<Void>, int) _pressureRelief = () {
    try {
      return DynamicLibrary.process().lookupFunction<
        IntPtr Function(Pointer<Void>, IntPtr),
        int Function(Pointer<Void>, int)
      >('malloc_zone_pressure_relief');
    } on Object {
      return (_, _) => 0;
    }
  }();

  static void _releaseFreedPages() {
    try {
      _pressureRelief(nullptr, 0);
    } on Object {
      // Not fatal: the pages are free, the process just keeps them longer.
    }
  }

  @override
  Stream<SttEvent> get events => _events.stream;

  SttReadyEvent? _readyEvent;

  @override
  SttReadyEvent? get ready => _readyEvent;

  @override
  Future<void> start(
    SttModelFiles files, {
    required String modelId,
    int threads = 2,
    bool useGpu = true,
    String? sherpaNativeDir,
  }) async {
    final outbox = ReceivePort();
    _outbox = outbox;
    _ready = Completer<void>();
    final portCompleter = Completer<SendPort>();

    outbox.listen((message) {
      if (message is! Map) return;
      final evt = message['evt'];
      final take = message['take'] as int?;
      // Every command answer is tagged with its take; an answer for any
      // other take is ignored whole, idle included. The handshake and log
      // lines carry no take.
      if (evt != 'port' && evt != 'log' && take != _take) {
        return;
      }
      switch (evt) {
        case 'port':
          final port = message['port'] as SendPort;
          if (!portCompleter.isCompleted) portCompleter.complete(port);
        case 'ready':
          final ready = SttReadyEvent(
            loadMs: message['loadMs'] as int? ?? 0,
            modelId: message['modelId'] as String? ?? modelId,
          );
          _readyEvent = ready;
          _emit(ready);
          if (!(_ready?.isCompleted ?? true)) _ready?.complete();
        case 'partial':
          if (_closed) return;
          _emit(
            SttPartialEvent(
              seq: message['seq'] as int? ?? 0,
              text: (message['text'] as String? ?? '').trim(),
            ),
          );
        case 'final':
          if (_closed) return;
          _emit(
            SttFinalEvent(
              seq: message['seq'] as int? ?? 0,
              text: (message['text'] as String? ?? '').trim(),
              audioMs: message['audioMs'] as int? ?? 0,
              decodeMs: message['decodeMs'] as int? ?? 0,
            ),
          );
        case 'idle':
          if (take == _pendingControlTake) {
            _pendingControlTake = null;
            // FIFO puts this control ack before any same-take audio ack.
            return;
          }
          _busy = false;
          if (_closed) return;
          if (_queue.isNotEmpty) {
            _flushQueue();
          } else if (_finishRequested) {
            _finishRequested = false;
            _sendFinish();
          }
        case 'done':
          if (_closed) {
            _completeFinish();
            return;
          }
          _emit(SttDoneEvent(droppedChunks: _droppedChunks));
          _completeFinish();
        case 'error':
          final error = SttException(
            message['code'] as String? ?? 'engine_error',
            message['message'] as String? ?? 'unknown dictation error',
          );
          if (take != null && take == _pendingControlTake) {
            // The cancel/reset itself failed (for example recreating a
            // streaming take threw): retire instead of parking a worker
            // that can no longer acknowledge controls.
            _warmReusable = false;
            _pendingControlTake = null;
          }
          _emit(SttErrorEvent(error));
          if (!(_ready?.isCompleted ?? true)) {
            _ready?.completeError(error);
          }
          // A failed audio command reports error instead of idle.
          _busy = false;
          if (_finished?.isCompleted ?? true) _flushQueue();
          _failFinish(error);
        case 'closed':
          _warmReusable = false;
          _finishPosted = false;
          if (!_workerClosed.isCompleted) _workerClosed.complete();
          _failFinish(
            const SttException('worker_exited', 'the dictation worker exited'),
          );
          _closeEvents();
        case 'log':
          // The worker forwards its metadata lines here so the daemon's own
          // logger owns them: a worker isolate has no shared log listener.
          final line = message['message'] as String?;
          if (line != null && line.isNotEmpty) _logger.info(line);
      }
    });

    final controlPort = ReceivePort();
    _controlPort = controlPort;
    controlPort.listen((message) {
      final error = message is List
          ? SttException('worker_crashed', '${message.first}')
          : const SttException('worker_exited', 'the dictation worker exited');
      _emit(SttErrorEvent(error));
      _warmReusable = false;
      _finishPosted = false;
      if (!_workerClosed.isCompleted) _workerClosed.complete();
      _failFinish(error);
      _closeEvents();
    });

    await Isolate.spawn(
      entryPoint,
      outbox.sendPort,
      debugName: 'sanad-stt-worker',
      onExit: controlPort.sendPort,
      onError: controlPort.sendPort,
    );

    _threads = threads;
    _inbox = await portCompleter.future;
    _pendingControlTake = _take;
    _inbox!.send({
      'cmd': 'init',
      'take': _take,
      'modelId': modelId,
      'mode': files.mode.name,
      'joiner': files.joiner,
      'encoder': files.encoder,
      'decoder': files.decoder,
      'tokens': files.tokens,
      'vad': files.vad,
      'model': files.model,
      'language': files.language,
      'threads': threads,
      'streamingModelType': files.streamingModelType,
      'useGpu': useGpu,
      'sherpaNativeDir': sherpaNativeDir,
    });
    await _ready!.future.timeout(
      const Duration(seconds: 60),
      onTimeout: () => throw const SttException(
        'load_timeout',
        'the recognizer did not load within 60s',
      ),
    );
  }

  @override
  void acceptAudio(Uint8List pcm16) {
    if (_closed || _inbox == null) return;
    if (_busy || _queue.isNotEmpty) {
      if (_queue.length >= maxQueuedChunks) {
        _droppedChunks++;
        return;
      }
      _queue.add(pcm16);
      return;
    }
    _busy = true;
    _inbox!.send({'cmd': 'audio', 'take': _take, 'pcm': pcm16});
  }

  void _flushQueue() {
    if (_closed || _inbox == null) return;
    if (_queue.isEmpty) return;
    _busy = true;
    _inbox!.send({'cmd': 'audio', 'take': _take, 'pcm': _queue.removeFirst()});
  }

  void _sendFinish() {
    if (_closed || _inbox == null) return;
    _finishRequested = false;
    _finishPosted = true;
    _inbox!.send({'cmd': 'finish', 'take': _take, 'threads': _threads});
  }

  void _completeFinish() {
    _finishRequested = false;
    _finishPosted = false;
    final finished = _finished;
    if (finished != null && !finished.isCompleted) finished.complete();
  }

  void _failFinish(SttException error) {
    _finishRequested = false;
    _finishPosted = false;
    final finished = _finished;
    if (finished != null && !finished.isCompleted) {
      // A finish that ended by failure retires the worker; an audio error
      // with no finish pending keeps the FIFO usable for a later stop.
      _warmReusable = false;
      finished.completeError(error);
    }
  }

  /// Flushes the tail of the audio and resolves once the worker reports that
  /// draining finished, so the caller can wait for the last segment before
  /// tearing the worker down.
  ///
  /// When a frame is still queued behind a busy worker, the finish command is
  /// held until every admitted frame has crossed the protocol and the worker is
  /// idle again; posting it earlier lets the worker decode a prefix and leaves
  /// the queued tail after `done`. The whole wait is bounded by [finishTimeout]
  /// and ends on worker error, cancellation, reset, or dispose. A timeout is a
  /// failed finish: it throws `finish_timeout`, publishes the same typed
  /// error, and retires the engine (`warmReusable` false).
  @override
  Future<void> finish() async {
    if (_closed || _inbox == null) return;
    final pending = _finished;
    if (pending != null && !pending.isCompleted) {
      try {
        await pending.future.timeout(finishTimeout);
      } on TimeoutException {
        _retireAfterFinishTimeout();
        throw _finishTimeoutError;
      }
      return;
    }
    final finished = Completer<void>();
    _finished = finished;
    if (_busy || _queue.isNotEmpty) {
      _finishRequested = true;
    } else {
      _sendFinish();
    }
    try {
      await finished.future.timeout(finishTimeout);
    } on TimeoutException {
      _retireAfterFinishTimeout();
      _emit(const SttErrorEvent(_finishTimeoutError));
      if (!finished.isCompleted) finished.completeError(_finishTimeoutError);
      throw _finishTimeoutError;
    }
  }

  /// A timed-out finish retires the worker: it may still be decoding, or
  /// wedged without ever acking, and neither state is safe to park warm.
  void _retireAfterFinishTimeout() {
    _finishRequested = false;
    _finishPosted = false;
    _warmReusable = false;
  }

  @override
  Future<void> reset() async {
    if (_closed) return;
    // A new take at once: busy, the queue and any finish wait clear now.
    // Commands stay FIFO, so the worker processes reset after the old
    // take's commands and answers for the old take are ignored by tag.
    _take++;
    _pendingControlTake = _take;
    _completeFinish();
    _queue.clear();
    _finishRequested = false;
    _finished = null;
    _busy = false;
    _inbox?.send({'cmd': 'reset', 'take': _take});
  }

  @override
  Future<void> cancel() async {
    if (_finishPosted) {
      // The cancel is queued behind a decode the worker cannot abandon
      // mid-call; when it returns, its late final/done are ignored by take,
      // but this worker is not a safe warm reuse — retire it.
      _warmReusable = false;
    }
    _take++;
    _pendingControlTake = _take;
    _busy = false;
    _queue.clear();
    _finishRequested = false;
    _completeFinish();
    _inbox?.send({'cmd': 'cancel', 'take': _take});
  }

  @override
  Future<void> dispose() async {
    if (_closed) return;
    _closed = true;
    _warmReusable = false;
    _finishPosted = false;
    _queue.clear();
    _finishRequested = false;
    _failFinish(
      const SttException('worker_exited', 'the dictation worker exited'),
    );
    final inbox = _inbox;
    inbox?.send({'cmd': 'dispose', 'take': _take});
    // Wait for the worker's own `closed`, which it sends only after freeing
    // its native handles. Never kill while that memory may still live: a
    // killed isolate never runs its `free()` calls, and the kill cannot
    // interrupt a synchronous native decode anyway. The cap is the finish
    // timeout; past it the wait gives up (the caller detaches this dispose
    // from the lease) and the ports close, but the isolate is not killed.
    try {
      await _workerClosed.future.timeout(finishTimeout);
    } on Object {
      // Cap reached or worker already gone: stop waiting, below.
    }
    _inbox = null;
    _outbox?.close();
    _outbox = null;
    _controlPort?.close();
    _controlPort = null;
    await _closeEvents();
    _releaseFreedPages();
  }

  void _emit(SttEvent event) {
    if (!_events.isClosed) _events.add(event);
  }

  Future<void> _closeEvents() async {
    if (!_events.isClosed) await _events.close();
  }
}

/// whisper.cpp engine: one ggml file, mmap'd by the C shim, decoded in a worker
/// isolate. Same event vocabulary as the sherpa engine.
class WhisperCppSttEngine extends SherpaSttEngine {
  WhisperCppSttEngine() : super(entryPoint: whisperCppWorkerEntry);
}
