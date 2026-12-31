import 'dart:async';
import 'dart:typed_data';

import 'package:sanad_agent/infrastructure/stt/dictation_session.dart';
import 'package:sanad_agent/infrastructure/stt/stt_engine.dart';
import 'package:sanad_agent/infrastructure/stt/stt_model_store.dart';
import 'package:sanad_agent/infrastructure/stt/stt_types.dart';

/// In-process [DictationChannel] used by the dictation channel tests.
class FakeDictationChannel implements DictationChannel {
  final _audio = StreamController<Uint8List>.broadcast();
  final _commands = StreamController<DictationMessage>.broadcast();
  final sent = <(String, Map<String, dynamic>)>[];
  bool closed = false;
  int dropped = 0;

  @override
  Stream<Uint8List> get audio => _audio.stream;

  @override
  Stream<DictationMessage> get commands => _commands.stream;

  @override
  int get droppedFrames => dropped;

  @override
  int get lostChunks => 0;

  @override
  void send(String event, [Map<String, dynamic> payload = const {}]) {
    sent.add((event, payload));
  }

  @override
  Future<void> close() async {
    closed = true;
    if (!_audio.isClosed) await _audio.close();
    if (!_commands.isClosed) await _commands.close();
  }

  void addAudio(List<int> bytes) {
    if (_audio.isClosed) return;
    _audio.add(Uint8List.fromList(bytes));
  }

  /// True once the service attached its command listener.
  bool get hasListener => _commands.hasListener;

  void sendCommand(
    DictationCommand command, {
    String? modelId,
    Map<String, dynamic> payload = const {},
  }) {
    if (_commands.isClosed) return;
    _commands.add(
      DictationMessage(command, {'model_id': ?modelId, ...payload}),
    );
  }

  List<Map<String, dynamic>> eventsOf(String name) => [
    for (final entry in sent)
      if (entry.$1 == name) entry.$2,
  ];

  bool get hasEvent => sent.any((entry) => entry.$1 == 'dictation_error');

  /// Waits until [name] was emitted, or fails the test on timeout.
  Future<Map<String, dynamic>> awaitEvent(
    String name, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final events = eventsOf(name);
      if (events.isNotEmpty) return events.last;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    throw StateError('no "$name" event within $timeout; sent=$sent');
  }
}

/// [SttEngine] double that records what the session did to it.
class FakeSttEngine implements SttEngine {
  FakeSttEngine({this.readyEvent, this.startFailure, this.maxQueuedChunks});

  /// Optional engine queue cap so a test can exercise the 200-chunk drop.
  final int? maxQueuedChunks;

  final _events = StreamController<SttEvent>.broadcast();
  final audioLengths = <int>[];
  final audioChunks = <Uint8List>[];
  int droppedChunks = 0;
  int _queuedChunks = 0;
  bool _busy = false;
  bool finishCalled = false;
  bool cancelCalled = false;
  bool resetCalled = false;
  bool disposed = false;
  bool disposedAfterSessionEnd = false;
  bool started = false;
  bool invalidated = false;
  int finishCalls = 0;
  int cancelCalls = 0;
  int disposeCalls = 0;
  final List<String> callOrder = <String>[];

  /// Held by a test to delay `start()` past a channel close.
  Completer<void>? startGate;

  /// Held by a test to keep a drain in flight while it observes the lease.
  Completer<void>? finishGate;

  /// Thrown by [start] instead of loading, so a failed engine load can be
  /// proven to be a typed status rather than a daemon crash.
  final SttException? startFailure;

  SttReadyEvent? readyEvent;

  @override
  bool get warmReusable => !invalidated;

  @override
  void invalidateWarmReuse() => invalidated = true;

  @override
  SttReadyEvent? get ready => readyEvent;

  @override
  Stream<SttEvent> get events => _events.stream;

  @override
  Future<void> start(
    SttModelFiles files, {
    required String modelId,
    int threads = 2,
    bool useGpu = true,
    String? sherpaNativeDir,
  }) async {
    started = true;
    final gate = startGate;
    if (gate != null) await gate.future;
    final failure = startFailure;
    if (failure != null) throw failure;
  }

  @override
  void acceptAudio(Uint8List pcm16) {
    final cap = maxQueuedChunks;
    if (cap != null) {
      if (_busy) {
        if (_queuedChunks >= cap) {
          droppedChunks++;
          return;
        }
        _queuedChunks++;
      } else {
        _busy = true;
      }
    }
    audioLengths.add(pcm16.length);
    audioChunks.add(Uint8List.fromList(pcm16));
    callOrder.add('audio:${pcm16.length}');
  }

  @override
  Future<void> finish() async {
    finishCalled = true;
    finishCalls++;
    callOrder.add('finish');
    final gate = finishGate;
    if (gate != null) await gate.future;
    emit(SttDoneEvent(droppedChunks: droppedChunks));
  }

  @override
  Future<void> cancel() async {
    cancelCalled = true;
    cancelCalls++;
    callOrder.add('cancel');
  }

  @override
  Future<void> reset() async {
    resetCalled = true;
    callOrder.add('reset');
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    disposeCalls++;
    if (!_events.isClosed) await _events.close();
  }

  void emit(SttEvent event) {
    if (!_events.isClosed) _events.add(event);
  }
}
