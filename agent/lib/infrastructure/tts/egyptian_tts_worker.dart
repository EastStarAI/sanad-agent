/// Egyptian read-aloud worker: one owner for requests and the helper process.
///
/// States: `stopped`, `starting`, `ready`, `stopping`. Every request waits on
/// the shared ready future; a request cancelled before it was sent is dropped
/// locally. One teardown path serves `close`, idle stop, failed start and a
/// crash. The helper (`<helperDir>/eghelper`) speaks the line-delimited JSON
/// protocol decoded in `egyptian_tts_protocol.dart` and owned end-to-end by
/// `egyptian_helper_session.dart`; its frames and limits are documented in
/// `docs/technical/read_aloud.md`. It receives a minimal environment with no
/// Agent secrets, writes nothing and opens no network.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

import 'egyptian_helper_session.dart';
import 'egyptian_tts_protocol.dart';
import 'tts_egyptian_config.dart';
import 'tts_engine.dart';

/// Lifecycle state of the helper process owned by [EgyptianTtsWorker].
enum TtsWorkerState { stopped, starting, ready, stopping }

/// The environment the helper receives: nothing inherited from the Agent.
Map<String, String> egyptianHelperEnvironment() {
  if (Platform.isWindows) {
    final systemRoot = Platform.environment['SYSTEMROOT'] ?? r'C:\Windows';
    return <String, String>{
      'SYSTEMROOT': systemRoot,
      'PATH': '$systemRoot\\System32',
    };
  }
  return const <String, String>{'PATH': '/usr/bin:/bin', 'LANG': 'en_US.UTF-8'};
}

class _Request {
  _Request(this.id, this.controller);

  final String id;
  final StreamController<Uint8List> controller;
  EgyptianHelperSession? session;
  bool sent = false;
  bool closed = false;
}

class EgyptianTtsWorker implements TtsEngine {
  EgyptianTtsWorker({required TtsEgyptianConfig config, Logger? logger})
    : _config = config,
      _logger = logger ?? Logger('TtsEgyptianWorker') {
    _started.add(this);
  }

  final TtsEgyptianConfig _config;
  final Logger _logger;

  static final Set<EgyptianTtsWorker> _started = <EgyptianTtsWorker>{};

  static const List<TtsVoice> _voices = <TtsVoice>[
    TtsVoice.male,
    TtsVoice.female,
  ];

  /// Closes only workers that were actually built: it never constructs one,
  /// never reads configuration, never throws, and each close is bounded by
  /// [egyptianTtsExitCloseTimeout]. Used by the daemon's exit path.
  static Future<void> closeStarted() async {
    for (final worker in _started.toList()) {
      try {
        await worker.close().timeout(egyptianTtsExitCloseTimeout);
      } on Object {
        // Best effort at exit; closing the helper's stdin ends it anyway.
      }
    }
  }

  EgyptianHelperSession? _session;
  Future<EgyptianHelperSession>? _starting;
  final Map<String, _Request> _requests = <String, _Request>{};
  final Set<String> _cancelling = <String>{};
  Timer? _idleTimer;
  Timer? _progressTimer;
  Future<void>? _closing;
  Future<void>? _quiescing;
  bool _closed = false;
  int _crashesWithoutSuccess = 0;
  TtsException? _fatal;

  @override
  List<TtsVoice> get voices => _voices;

  /// Current lifecycle state of the owned process.
  TtsWorkerState get state {
    final session = _session;
    if (session == null) {
      return _starting == null
          ? TtsWorkerState.stopped
          : TtsWorkerState.starting;
    }
    if (session.stopping) return TtsWorkerState.stopping;
    return session.readyComplete
        ? TtsWorkerState.ready
        : TtsWorkerState.starting;
  }

  /// True when the configured helper folder holds the executable.
  ///
  /// A missing folder is this clear state, never an exception.
  bool get isInstalled {
    final dir = _helperDir;
    return dir != null && File(p.join(dir, _executableName)).existsSync();
  }

  String get _executableName =>
      Platform.isWindows ? 'eghelper.exe' : 'eghelper';

  String? get _helperDir {
    final dir = _config.helperDir?.trim();
    return (dir == null || dir.isEmpty) ? null : dir;
  }

  @override
  Stream<Uint8List> speak(
    String text, {
    required String id,
    TtsVoice voice = TtsVoice.male,
    double speed = 1.0,
  }) {
    final controller = StreamController<Uint8List>();
    final request = _Request(id, controller);
    if (_closed) {
      _finishRequest(
        request,
        error: const TtsException('closed', 'the engine was closed'),
      );
      return controller.stream;
    }
    if (_requests.containsKey(id)) {
      _finishRequest(
        request,
        error: const TtsException(
          'bad_request',
          'an utterance with this id is active',
        ),
      );
      return controller.stream;
    }
    _requests[id] = request;
    controller.onCancel = () => _cancelRequest(request);
    _disarmIdle();
    unawaited(_dispatch(request, text, voice, speed));
    return controller.stream;
  }

  @override
  Future<void> cancel(String id) async {
    final request = _requests[id];
    if (request == null) return;
    _cancelRequest(request);
  }

  @override
  Future<void> close() => _closing ??= _close();

  /// Stops the running helper process and fails its in-flight requests without
  /// closing this worker: the next `speak` starts a fresh helper from the same
  /// folder. A package replace or delete quiesces the helper this way.
  Future<void> stopHelper() => _quiescing ??= _stopHelper();

  Future<void> _stopHelper() async {
    _disarmIdle();
    _clearProgress();
    const stopped = TtsException(
      'stopped',
      'the Egyptian voice helper was stopped',
    );
    try {
      final session = _session;
      if (session != null) await session.stop(quit: true, reason: stopped);
      final starting = _starting;
      if (starting != null) {
        try {
          final launched = await starting;
          if (launched.alive) await launched.stop(quit: true, reason: stopped);
        } on Object {
          // A start that failed already reported its own typed state.
        }
      }
      for (final request in _requests.values.toList()) {
        _finishRequest(request, error: stopped);
      }
    } finally {
      _quiescing = null;
    }
  }


  Future<void> _close() async {
    _closed = true;
    _started.remove(this);
    _disarmIdle();
    _clearProgress();
    const closed = TtsException('closed', 'the engine was closed');
    final session = _session;
    if (session != null) {
      await session.stop(quit: true, reason: closed);
    }
    final starting = _starting;
    if (starting != null) {
      try {
        final launched = await starting;
        if (launched.alive) {
          await launched.stop(quit: true, reason: closed);
        }
      } on Object {
        // A start that failed already reported its own typed state.
      }
    }
    for (final request in _requests.values.toList()) {
      _finishRequest(request, error: closed);
    }
  }

  Future<void> _dispatch(
    _Request request,
    String text,
    TtsVoice voice,
    double speed,
  ) async {
    try {
      final session = await _ensureSession();
      if (request.closed) return; // cancelled before sending: dropped locally
      if (!identical(_requests[request.id], request)) return;
      request
        ..session = session
        ..sent = true;
      _disarmIdle();
      session.write(<String, Object?>{
        'cmd': 'speak',
        'id': request.id,
        'text': text,
        'voice': voice.id,
        'speed': speed,
      });
      _touchProgress();
    } on TtsException catch (error) {
      _finishRequest(request, error: error);
      _armIdle();
    }
  }

  Future<EgyptianHelperSession> _ensureSession() async {
    while (true) {
      if (_closed) {
        throw const TtsException('closed', 'the engine was closed');
      }
      final fatal = _fatal;
      if (fatal != null) throw fatal;
      final session = _session;
      if (session != null) {
        final stopped = session.stopped;
        if (stopped != null) {
          await stopped;
          continue;
        }
        if (session.readyComplete) return session;
      }
      final starting = _starting;
      if (starting != null) {
        await starting;
        continue;
      }
      if (!isInstalled) {
        throw const TtsException(
          'not_installed',
          'the Egyptian voice helper is not installed',
        );
      }
      final future = _launch();
      _starting = future;
      try {
        await future;
      } finally {
        if (identical(_starting, future)) _starting = null;
      }
    }
  }

  Future<EgyptianHelperSession> _launch() async {
    final dir = _helperDir;
    if (dir == null) {
      throw const TtsException(
        'not_installed',
        'the Egyptian voice helper is not installed',
      );
    }
    final session = await EgyptianHelperSession.spawn(
      executable: p.join(dir, _executableName),
      workingDirectory: dir,
      environment: egyptianHelperEnvironment(),
      readyTimeout: _config.readyTimeout,
      shutdownTimeout: _config.shutdownTimeout,
      onFrame: _onFrame,
      onEnd: _onSessionEnded,
      onClosed: _onSessionClosed,
    );
    _session = session;
    const closed = TtsException('closed', 'the engine was closed');
    if (_closed) {
      await session.stop(quit: true, reason: closed);
      throw closed;
    }
    await session.waitReady();
    return session;
  }

  /// Stops the helper of every started worker whose folder is inside [folder],
  /// leaving each worker usable: the next sentence starts the helper again.
  ///
  /// A helper started from another (typed) folder is not touched. Each stop
  /// awaits the process exit, bounded by the session shutdown timeout.
  static Future<void> stopHelpersUnder(String folder) async {
    final root = p.normalize(p.absolute(folder));
    for (final worker in _started.toList()) {
      final dir = worker._helperDir;
      if (dir == null) continue;
      final path = p.normalize(p.absolute(dir));
      if (path != root && !p.isWithin(root, path)) continue;
      try {
        await worker.stopHelper();
      } on Object {
        // Best effort: the caller reports its own outcome.
      }
    }
  }

  void _onFrame(EgyptianHelperSession session, TtsFrame frame) {
    _touchProgress();
    switch (frame) {
      case TtsReadyFrame():
        break; // The session already completed the handshake.
      case TtsSoundFrame(:final id, :final bytes):
        if (_cancelling.contains(id)) return;
        final request = _requests[id];
        if (request == null ||
            request.closed ||
            !request.sent ||
            !identical(request.session, session)) {
          return;
        }
        request.controller.add(bytes);
      case TtsDoneFrame(:final id):
        if (_cancelling.remove(id)) return; // settled locally on cancel
        final request = _requests[id];
        if (request == null || !identical(request.session, session)) return;
        _crashesWithoutSuccess = 0;
        _fatal = null;
        _finishRequest(request);
        _armIdle();
      case TtsCancelledFrame():
        break; // The request already finished locally on cancel.
      case TtsErrorFrame(:final id, :final code, :final message):
        final error = TtsException(code, message);
        if (id == null) {
          if (session.alive) {
            unawaited(session.stop(quit: false, reason: error));
          }
          return;
        }
        if (_cancelling.remove(id)) return;
        final request = _requests[id];
        if (request == null || !identical(request.session, session)) return;
        _finishRequest(request, error: error);
        _armIdle();
    }
  }

  void _onSessionEnded(EgyptianHelperSession session, TtsException reason) {
    _clearProgress();
    _cancelling.clear();
    for (final request in _requests.values.toList()) {
      if (identical(request.session, session)) {
        _finishRequest(request, error: reason);
      }
    }
    if (reason.code != 'helper_crashed') return;
    _crashesWithoutSuccess++;
    if (_crashesWithoutSuccess > 1) {
      _fatal = const TtsException(
        'helper_crashed',
        'the Egyptian voice helper crashed again',
      );
    }
    _logger.warning('Egyptian voice helper exited unexpectedly');
  }

  void _onSessionClosed(EgyptianHelperSession session) {
    if (identical(_session, session)) _session = null;
  }

  // ── requests, progress and idle ──────────────────────────────────────────
  void _cancelRequest(_Request request) {
    if (request.closed) return;
    request.closed = true;
    if (identical(_requests[request.id], request)) {
      _requests.remove(request.id);
    }
    final session = request.session;
    if (request.sent && session != null && session.alive) {
      _cancelling.add(request.id);
      session.write(<String, Object?>{'cmd': 'cancel', 'id': request.id});
    }
    if (!request.controller.isClosed) {
      unawaited(request.controller.close());
    }
    _clearProgressIfIdle();
    _armIdle();
  }

  void _finishRequest(_Request request, {TtsException? error}) {
    if (request.closed) return;
    request.closed = true;
    if (identical(_requests[request.id], request)) {
      _requests.remove(request.id);
    }
    if (!request.controller.isClosed) {
      if (error != null) request.controller.addError(error);
      unawaited(request.controller.close());
    }
    _clearProgressIfIdle();
  }

  void _touchProgress() {
    if (_closed || !_requests.values.any((request) => request.sent)) return;
    _progressTimer?.cancel();
    _progressTimer = Timer(_config.progressTimeout, () {
      _progressTimer = null;
      final session = _session;
      if (session == null || !session.alive) return;
      unawaited(
        session.stop(
          quit: false,
          reason: const TtsException(
            'helper_stalled',
            'the Egyptian voice helper stopped making progress',
          ),
        ),
      );
    });
  }

  void _clearProgress() {
    _progressTimer?.cancel();
    _progressTimer = null;
  }

  void _clearProgressIfIdle() {
    if (_requests.values.any((request) => request.sent)) return;
    _clearProgress();
  }

  void _disarmIdle() {
    _idleTimer?.cancel();
    _idleTimer = null;
  }

  void _armIdle() {
    _disarmIdle();
    final session = _session;
    if (_closed || session == null || _requests.isNotEmpty) return;
    _idleTimer = Timer(_config.idleTimeout, () {
      _idleTimer = null;
      final current = _session;
      if (current == null ||
          _requests.isNotEmpty ||
          !current.alive ||
          !current.readyComplete) {
        return;
      }
      unawaited(
        current.stop(
          quit: true,
          reason: const TtsException('closed', 'the engine was closed'),
        ),
      );
    });
  }
}
