/// Egyptian read-aloud worker: starts the GPL helper process on first use,
/// keeps it warm, and stops it after an idle time or with the Agent.
///
/// The helper is a separate program (`<helperDir>/eghelper`) that speaks the
/// line-delimited JSON protocol documented in `docs/technical/read_aloud.md`.
/// It receives a minimal environment with no Agent secrets, writes nothing,
/// and opens no network. A missing helper folder is reported as the typed
/// `not_installed` state instead of throwing.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

import 'tts_egyptian_config.dart';
import 'tts_engine.dart';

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

class _Utterance {
  _Utterance(this.id, this.controller);

  final String id;
  final StreamController<Uint8List> controller;
  bool closed = false;
}

class EgyptianTtsWorker implements TtsEngine {
  EgyptianTtsWorker({required TtsEgyptianConfig config, Logger? logger})
    : _config = config,
      _logger = logger ?? Logger('TtsEgyptianWorker');

  final TtsEgyptianConfig _config;
  final Logger _logger;

  static const List<TtsVoice> _voices = <TtsVoice>[
    TtsVoice.male,
    TtsVoice.female,
  ];

  Process? _process;
  IOSink? _stdin;
  StreamSubscription<String>? _stdoutSub;
  Future<void>? _starting;
  Future<void>? _shutdown;
  Completer<void>? _ready;
  final Map<String, _Utterance> _utterances = <String, _Utterance>{};
  Timer? _idleTimer;
  bool _closed = false;
  bool _stopping = false;
  int _crashesWithoutSuccess = 0;
  TtsException? _fatal;

  @override
  List<TtsVoice> get voices => _voices;

  /// True when the configured helper folder holds the executable.
  ///
  /// A missing folder is this clear state, never an exception.
  bool get isInstalled {
    final dir = _helperDir;
    if (dir == null) return false;
    return File(p.join(dir, _executableName)).existsSync();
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
    final utterance = _Utterance(id, controller);
    if (_closed) {
      _failUtterance(
        utterance,
        const TtsException('closed', 'the engine was closed'),
      );
      return controller.stream;
    }
    if (_utterances.containsKey(id)) {
      _failUtterance(
        utterance,
        const TtsException(
          'bad_request',
          'an utterance with this id is active',
        ),
      );
      return controller.stream;
    }
    _utterances[id] = utterance;
    controller.onCancel = () => _onStreamCancelled(utterance);
    _disarmIdle();
    unawaited(_startUtterance(utterance, text, voice, speed));
    return controller.stream;
  }

  @override
  Future<void> cancel(String id) async {
    final utterance = _utterances[id];
    if (utterance == null) return;
    _disarmIdle();
    _send(<String, Object?>{'cmd': 'cancel', 'id': id});
  }

  @override
  Future<void> close() async {
    if (_closed) {
      await _shutdown;
      return;
    }
    _closed = true;
    _disarmIdle();
    const error = TtsException('closed', 'the engine was closed');
    for (final utterance in _utterances.values.toList()) {
      _failUtterance(utterance, error);
    }
    final starting = _starting;
    if (starting != null) {
      try {
        await starting;
      } on Object {
        // A start that failed already reported its own typed state.
      }
    }
    final process = _process;
    if (process == null) return;
    final future = _shutdownProcess(process, quit: true);
    _shutdown = future;
    try {
      await future;
    } finally {
      if (identical(_shutdown, future)) _shutdown = null;
    }
  }

  Future<void> _startUtterance(
    _Utterance utterance,
    String text,
    TtsVoice voice,
    double speed,
  ) async {
    try {
      await _ensureStarted();
      if (_closed) throw const TtsException('closed', 'the engine was closed');
      if (!identical(_utterances[utterance.id], utterance)) return;
      _disarmIdle();
      _send(<String, Object?>{
        'cmd': 'speak',
        'id': utterance.id,
        'text': text,
        'voice': voice.id,
        'speed': speed,
      });
    } on TtsException catch (error) {
      _failUtterance(utterance, error);
      _armIdle();
    }
  }

  Future<void> _ensureStarted() async {
    if (_closed) throw const TtsException('closed', 'the engine was closed');
    final fatal = _fatal;
    if (fatal != null) throw fatal;
    final stopping = _shutdown;
    if (stopping != null) await stopping;
    if (_process != null) return;
    if (!isInstalled) {
      throw const TtsException(
        'not_installed',
        'the Egyptian voice helper is not installed',
      );
    }
    if (_crashesWithoutSuccess > 1) {
      final error = const TtsException(
        'helper_crashed',
        'the Egyptian voice helper crashed again',
      );
      _fatal = error;
      throw error;
    }
    final starting = _starting;
    if (starting != null) {
      await starting;
      return;
    }
    final future = _launch();
    _starting = future;
    try {
      await future;
    } finally {
      if (identical(_starting, future)) _starting = null;
    }
  }

  Future<void> _launch() async {
    final dir = _helperDir;
    if (dir == null) {
      throw const TtsException(
        'not_installed',
        'the Egyptian voice helper is not installed',
      );
    }
    final Process process;
    try {
      process = await Process.start(
        p.join(dir, _executableName),
        const <String>[],
        workingDirectory: dir,
        environment: egyptianHelperEnvironment(),
        includeParentEnvironment: false,
      );
    } on ProcessException {
      throw const TtsException(
        'helper_failed',
        'the Egyptian voice helper could not start',
      );
    }
    _process = process;
    final ready = Completer<void>();
    _ready = ready;
    _stdoutSub = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          _onLine,
          onError: (Object _) {},
          onDone: () => _onProcessExit(process),
        );
    unawaited(
      process.stderr.drain<void>().then<void>((_) {}, onError: (Object _) {}),
    );
    unawaited(process.stdin.done.then<void>((_) {}, onError: (Object _) {}));
    _stdin = process.stdin;
    unawaited(process.exitCode.then((_) => _onProcessExit(process)));
    try {
      await ready.future.timeout(_config.readyTimeout);
    } on TimeoutException {
      await _shutdownProcess(process, quit: false);
      throw const TtsException(
        'ready_timeout',
        'the Egyptian voice helper did not answer ready',
      );
    } on TtsException {
      await _shutdownProcess(process, quit: false);
      rethrow;
    }
    if (_closed) {
      await _shutdownProcess(process, quit: true);
      throw const TtsException('closed', 'the engine was closed');
    }
    _logger.info('Egyptian voice helper ready');
  }

  void _onLine(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return;
    final Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } on FormatException {
      // Garbage on stdout is ignored: a library warning never breaks a speak.
      return;
    }
    if (decoded is! Map) return;
    final type = decoded['type'];
    switch (type) {
      case 'ready':
        final protocol = decoded['protocol'];
        final sampleRate = decoded['sample_rate'];
        final voices = decoded['voices'];
        final valid =
            protocol == 1 &&
            sampleRate == kTtsSampleRate &&
            voices is Map &&
            voices['male'] == 0 &&
            voices['female'] == 1;
        final ready = _ready;
        if (ready == null || ready.isCompleted) return;
        if (valid) {
          ready.complete();
        } else {
          ready.completeError(
            const TtsException(
              'protocol_error',
              'the Egyptian voice helper announced an unsupported protocol',
            ),
          );
        }
      case 'sound':
        final id = _stringId(decoded['id']);
        final pcm = decoded['pcm'];
        if (id == null || pcm is! String) return;
        final utterance = _utterances[id];
        if (utterance == null || utterance.closed) return;
        try {
          utterance.controller.add(base64Decode(pcm));
        } on FormatException {
          _failUtterance(
            utterance,
            const TtsException('protocol_error', 'a sound line was not base64'),
          );
        }
      case 'done':
        final id = _stringId(decoded['id']);
        final utterance = id == null ? null : _utterances[id];
        if (utterance == null) return;
        _crashesWithoutSuccess = 0;
        _fatal = null;
        _closeUtterance(utterance);
        _armIdle();
      case 'cancelled':
        break;
      case 'error':
        final id = _stringId(decoded['id']);
        final code = decoded['code'] as String? ?? 'helper_failed';
        final message = decoded['message'] as String? ?? code;
        final error = TtsException(code, message);
        if (id == null) {
          final ready = _ready;
          if (ready != null && !ready.isCompleted) {
            ready.completeError(error);
          } else {
            _logger.warning('Egyptian voice helper error: $code');
          }
          return;
        }
        final utterance = _utterances[id];
        if (utterance != null) {
          _failUtterance(utterance, error);
          _armIdle();
        }
      default:
        break;
    }
  }

  String? _stringId(Object? value) {
    if (value is String) return value;
    if (value is int) return value.toString();
    return null;
  }

  void _onProcessExit(Process process) {
    if (!identical(_process, process)) return;
    _process = null;
    _stdin = null;
    final stdoutSub = _stdoutSub;
    _stdoutSub = null;
    unawaited(stdoutSub?.cancel());
    final ready = _ready;
    _ready = null;
    const error = TtsException(
      'helper_crashed',
      'the Egyptian voice helper stopped unexpectedly',
    );
    if (ready != null && !ready.isCompleted) ready.completeError(error);
    if (_stopping) return;
    _crashesWithoutSuccess++;
    if (_crashesWithoutSuccess > 1) {
      _fatal = const TtsException(
        'helper_crashed',
        'the Egyptian voice helper crashed again',
      );
    }
    for (final utterance in _utterances.values.toList()) {
      _failUtterance(utterance, error);
    }
    _logger.warning('Egyptian voice helper exited unexpectedly');
  }

  bool _send(Map<String, Object?> message) {
    final stdin = _stdin;
    if (stdin == null) return false;
    try {
      // The process pipe drains writes in order; flush would lock the sink
      // against other commands until its future completes.
      stdin.writeln(jsonEncode(message));
      return true;
    } on Object {
      return false;
    }
  }

  void _onStreamCancelled(_Utterance utterance) {
    if (utterance.closed) return;
    utterance.closed = true;
    if (identical(_utterances[utterance.id], utterance)) {
      _utterances.remove(utterance.id);
    }
    _send(<String, Object?>{'cmd': 'cancel', 'id': utterance.id});
    _armIdle();
  }

  void _closeUtterance(_Utterance utterance) {
    if (utterance.closed) return;
    utterance.closed = true;
    if (identical(_utterances[utterance.id], utterance)) {
      _utterances.remove(utterance.id);
    }
    if (!utterance.controller.isClosed) {
      unawaited(utterance.controller.close());
    }
  }

  void _failUtterance(_Utterance utterance, TtsException error) {
    if (utterance.closed) return;
    utterance.closed = true;
    if (identical(_utterances[utterance.id], utterance)) {
      _utterances.remove(utterance.id);
    }
    if (!utterance.controller.isClosed) {
      utterance.controller.addError(error);
      unawaited(utterance.controller.close());
    }
  }

  void _disarmIdle() {
    _idleTimer?.cancel();
    _idleTimer = null;
  }

  void _armIdle() {
    _disarmIdle();
    if (_closed || _process == null || _utterances.isNotEmpty) return;
    _idleTimer = Timer(_config.idleTimeout, () {
      _idleTimer = null;
      final process = _process;
      if (process == null || _utterances.isNotEmpty) return;
      final future = _shutdownProcess(process, quit: true);
      _shutdown = future;
      unawaited(
        future.whenComplete(() {
          if (identical(_shutdown, future)) _shutdown = null;
          _logger.info('Egyptian voice helper stopped after idle time');
        }),
      );
    });
  }

  Future<void> _shutdownProcess(Process process, {required bool quit}) async {
    _stopping = true;
    try {
      if (quit) _send(<String, Object?>{'cmd': 'quit'});
      try {
        await process.exitCode.timeout(_config.shutdownTimeout);
      } on TimeoutException {
        process.kill(ProcessSignal.sigkill);
        try {
          await process.exitCode.timeout(_config.shutdownTimeout);
        } on TimeoutException {
          // The process is gone or unkillable; nothing else can be awaited.
        }
      }
    } on Object {
      process.kill(ProcessSignal.sigkill);
    } finally {
      _stopping = false;
    }
  }
}
