@Timeout(Duration(seconds: 30))
library;

import 'dart:async';
import 'dart:math' as math;
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/dictation/domain/dictation_audio_capture.dart';
import 'package:sanad_client/features/dictation/domain/dictation_transport.dart';
import 'package:sanad_client/features/dictation/domain/dictation_transport_resolver.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_state.dart';

class FakeDictationTransport implements DictationTransport {
  final StreamController<Map<String, dynamic>> controller =
      StreamController<Map<String, dynamic>>.broadcast();
  final List<String> commands = <String>[];
  final List<List<int>> audio = <List<int>>[];
  bool closed = false;

  /// Holds close open so a test can prove cleanup never blocks the session.
  Completer<void>? closeGate;

  @override
  Stream<Map<String, dynamic>> get events => controller.stream;

  @override
  bool get isOpen => !closed;

  final List<Map<String, dynamic>> commandPayloads = <Map<String, dynamic>>[];

  @override
  void sendCommand(String event, [Map<String, dynamic> payload = const {}]) {
    commands.add(event);
    commandPayloads.add(Map<String, dynamic>.from(payload));
  }

  Map<String, dynamic> payloadFor(String event) {
    final index = commands.indexOf(event);
    return index < 0 ? const {} : commandPayloads[index];
  }

  @override
  void sendAudio(List<int> pcm16) => audio.add(pcm16);

  @override
  Future<void> close() async {
    closed = true;
    final gate = closeGate;
    if (gate != null) await gate.future;
    if (!controller.isClosed) await controller.close();
  }
}

class FakeResolver implements DictationResolver {
  FakeResolver({this.transport, this.failure, this.gate, this.sequence});

  final FakeDictationTransport? transport;
  final List<DictationTransport>? sequence;
  final Object? failure;

  /// Holds the connection open so a test can capture audio before the transport
  /// exists.
  final Completer<void>? gate;
  int calls = 0;

  @override
  Future<DictationTransport> resolve({
    required DeviceConfig device,
    required String sessionId,
  }) async {
    calls++;
    final error = failure;
    if (error != null) throw error;
    final waiting = gate;
    if (waiting != null) await waiting.future;
    final list = sequence;
    if (list != null) return list[(calls - 1).clamp(0, list.length - 1)];
    return transport!;
  }
}

class _FreshTransportResolver implements DictationResolver {
  final List<FakeDictationTransport> transports = <FakeDictationTransport>[];

  @override
  Future<DictationTransport> resolve({
    required DeviceConfig device,
    required String sessionId,
  }) async {
    final transport = FakeDictationTransport();
    transports.add(transport);
    return transport;
  }
}

class FakeCapture implements DictationCapture {
  StreamController<List<int>> controller =
      StreamController<List<int>>.broadcast();
  bool started = false;
  bool stopped = false;
  bool disposed = false;

  /// The physical recorder state: true only after `start` really resolved and
  /// false only after a real `stop` completed.
  bool recording = false;
  int startCalls = 0;
  int stopCalls = 0;
  Object? startFailure;

  Completer<void>? permissionGate;

  /// Holds native stream initialization open.
  Completer<void>? startGate;

  /// Holds stop open so a test can prove the state never waits on a recorder.
  Completer<void>? stopGate;

  /// Mirrors a recorder whose stop is a no-op before start has resolved.
  bool stopBeforeStartIsNoop = false;

  /// Emits one final chunk while stopping, like a recorder flushing its buffer.
  bool flushOnStop = false;

  /// Keeps the audio stream open across stops so a test can record a second
  /// take on the same cubit with the same capture instance.
  bool keepOpenOnStop = false;

  @override
  Future<bool> hasPermission() async {
    final permission = permissionGate;
    if (permission != null) await permission.future;
    return true;
  }

  @override
  Future<Stream<List<int>>> start() async {
    startCalls++;
    final gate = startGate;
    if (gate != null) await gate.future;
    final failure = startFailure;
    if (failure != null) throw failure;
    // Each recorder stream belongs to one take.
    controller = StreamController<List<int>>.broadcast();
    recording = true;
    started = true;
    stopped = false;
    return controller.stream;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    if (stopBeforeStartIsNoop && !started) return;
    // Platform order: `isRecording` answers before a pending `startStream`,
    // so a stop issued while the recorder is still opening is a real no-op.
    if (!recording) {
      stopped = true;
      return;
    }
    final gate = stopGate;
    if (gate != null) await gate.future;
    final current = controller;
    recording = false;
    stopped = true;
    // Mirrors the recorder: stopping closes the audio stream, which signals that
    // the final frames were delivered.
    if (flushOnStop && !current.isClosed) current.add([9, 9]);
    if (!keepOpenOnStop && !current.isClosed) await current.close();
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    if (!controller.isClosed) await controller.close();
  }
}

void main() {
  final device = DeviceConfig(id: 'dev-1', name: 'Device', isOnline: true);

  late FakeDictationTransport transport;
  late FakeCapture capture;
  late DictationCubit cubit;

  /// The Client's own clock, moved by a test to age the daemon's projection.
  late DateTime now;

  /// Constant PCM16 tone whose RMS is [db] dBFS (relative to full scale).
  List<int> pcmAtDb(double db) {
    final amplitude =
        ((32767 * math.pow(10, db / 20)).round()).clamp(0, 32767);
    return List<int>.generate(
      3200,
      (i) => i.isEven ? amplitude & 0xff : (amplitude >> 8) & 0xff,
    );
  }

  DictationCubit build({
    Object? failure,
    DictationPreviewPolicy policy = DictationPreviewPolicy.live,
    DateTime Function()? clock,
    Completer<void>? gate,
    DictationResolver? resolver,
    Duration preReadyStopTimeout = DictationCubit.preReadyStopTimeout,
    Duration cleanupTimeout = const Duration(seconds: 2),
    Duration drainTimeout = const Duration(milliseconds: 800),
  }) {
    return DictationCubit(
      resolver:
          resolver ?? FakeResolver(transport: transport, failure: failure, gate: gate),
      capture: capture,
      previewPolicy: policy,
      sessionIdFactory: () => 'session-1',
      now: clock ?? () => now,
      preReadyStopTimeout: preReadyStopTimeout,
      cleanupTimeout: cleanupTimeout,
      drainTimeout: drainTimeout,
    );
  }

  /// Lets the cubit's real asynchronous teardown and queued microtasks finish.
  Future<void> pump() async {
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  /// Starts a take and completes the daemon handshake.
  Future<void> begin(FakeDictationTransport transport) async {
    await cubit.start(device);
    transport.controller.add({
      'event': 'dictation_ready',
      'model_id': 'whisper-base-int8',
      'load_ms': 12,
    });
    await pump();
    await pump();
  }

  setUp(() {
    transport = FakeDictationTransport();
    capture = FakeCapture();
    now = DateTime(2026, 11, 9, 12, 30);
  });

  tearDown(() async {
    if (!cubit.isClosed) await cubit.close();
    if (!transport.controller.isClosed) await transport.controller.close();
    if (!capture.controller.isClosed) await capture.controller.close();
  });

  group('dictation cubit', () {
    /// Presses the microphone and completes the daemon handshake.
    Future<void> startSession() async {
      await cubit.start(device);
      transport.controller.add({
        'event': 'dictation_ready',
        'model_id': 'whisper-base-int8',
        'load_ms': 12,
      });
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
    }

    test('starts a session and forwards microphone audio as-is', () async {
      cubit = build();
      await startSession();

      expect(cubit.state.status, DictationStatus.listening);
      expect(transport.commands, contains('start'));

      capture.controller.add([1, 2, 3, 4]);
      await Future<void>.delayed(Duration.zero);
      expect(transport.audio.single, [1, 2, 3, 4]);
    });

    test('capture starts at the press before the recognizer is ready', () async {
      cubit = build();
      await cubit.start(device);

      expect(cubit.state.status, DictationStatus.preparing);
      expect(capture.started, isTrue);
      expect(transport.commands, contains('start'));

      capture.controller.add([1, 2, 3, 4]);
      await pump();
      expect(transport.audio.single, [1, 2, 3, 4]);
    });

    test('audio captured before the transport exists is delivered after start', () async {
      final gate = Completer<void>();
      cubit = build(gate: gate);
      final starting = cubit.start(device);
      await pump();
      expect(capture.started, isTrue);

      capture.controller.add([1, 2, 3, 4]);
      await pump();
      expect(transport.audio, isEmpty);

      gate.complete();
      await starting;
      expect(transport.commands, ['start']);
      expect(transport.audio.single, [1, 2, 3, 4]);
    });

    test('a stop before the recognizer is ready ends capture and waits for ready before stop', () async {
      cubit = build();
      await cubit.start(device);
      capture.controller.add([1, 2, 3, 4]);
      await pump();

      await cubit.stop();
      await pump();
      expect(capture.stopped, isTrue);
      expect(cubit.state.status, DictationStatus.finalizing);
      expect(
        transport.commands,
        ['start'],
        reason: 'older Agents ignore stop before dictation_ready',
      );
      expect(transport.audio.single, [1, 2, 3, 4]);

      transport.controller.add({
        'event': 'dictation_ready',
        'model_id': 'whisper-base-int8',
        'load_ms': 12,
      });
      await pump();
      expect(transport.commands, ['start', 'stop']);
      expect(
        cubit.state.status,
        DictationStatus.finalizing,
        reason: 'a late ready must not reopen capture after stop',
      );

      transport.controller.add({'event': 'dictation_final', 'seq': 0, 'text': 'words'});
      await pump();
      expect(cubit.state.committedText, 'words');
      transport.controller.add({'event': 'dictation_done', 'segments': 1});
      await pump();
      expect(cubit.state.status, DictationStatus.idle);
      expect(transport.commands.where((command) => command == 'stop'), hasLength(1));
    });

    test('a stop latched before the transport exists waits for ready before stop', () async {
      final gate = Completer<void>();
      cubit = build(gate: gate);
      final starting = cubit.start(device);
      await pump();
      expect(capture.started, isTrue);

      capture.controller.add([1, 2, 3, 4]);
      await pump();
      await cubit.stop();
      await pump();
      expect(capture.stopped, isTrue);
      expect(cubit.state.status, DictationStatus.finalizing);
      expect(transport.commands, isEmpty);

      gate.complete();
      await starting;
      expect(transport.commands, ['start']);
      expect(transport.audio.single, [1, 2, 3, 4]);

      transport.controller.add({
        'event': 'dictation_ready',
        'model_id': 'whisper-base-int8',
        'load_ms': 12,
      });
      await pump();
      expect(transport.commands, ['start', 'stop']);

      transport.controller.add({'event': 'dictation_done', 'segments': 1});
      await pump();
      expect(cubit.state.status, DictationStatus.idle);
    });

    test('a stop while capture initialization is pending closes the mic and keeps audio', () async {
      final gate = Completer<void>();
      capture.startGate = gate;
      capture.stopBeforeStartIsNoop = true;
      capture.flushOnStop = true;
      cubit = build();

      final starting = cubit.start(device);
      await pump();
      expect(capture.started, isFalse);

      final stopping = cubit.stop();
      await pump();
      expect(cubit.state.status, DictationStatus.finalizing);
      expect(capture.stopped, isFalse, reason: 'initialization still pending');

      gate.complete();
      await starting;
      await stopping;
      await pump();
      expect(capture.stopped, isTrue, reason: 'mic closed at once on resolve');
      expect(capture.stopCalls, 1);
      expect(transport.commands, ['start']);
      expect(transport.audio.single, [9, 9]);

      transport.controller.add({
        'event': 'dictation_ready',
        'model_id': 'whisper-base-int8',
        'load_ms': 12,
      });
      await pump();
      expect(transport.commands, ['start', 'stop']);

      transport.controller.add({'event': 'dictation_final', 'seq': 0, 'text': 'heard'});
      await pump();
      expect(cubit.state.committedText, 'heard');
      transport.controller.add({'event': 'dictation_done', 'segments': 1});
      await pump();
      expect(cubit.state.status, DictationStatus.idle);
      expect(transport.commands.where((command) => command == 'stop'), hasLength(1));
    });

    test('a stop while capture initialization is pending without audio ends idle', () async {
      final gate = Completer<void>();
      capture.startGate = gate;
      capture.stopBeforeStartIsNoop = true;
      cubit = build();

      final starting = cubit.start(device);
      await pump();
      final stopping = cubit.stop();
      await pump();

      gate.complete();
      await starting;
      await stopping;
      await pump();
      expect(capture.stopped, isTrue);
      expect(cubit.state.status, DictationStatus.idle);
      expect(transport.commands, isEmpty);
      expect(transport.audio, isEmpty);
    });

    test('a failed load ends a latched stop with its cause', () async {
      cubit = build();
      await cubit.start(device);
      capture.controller.add([1, 2, 3, 4]);
      await pump();
      await cubit.stop();
      await pump();
      expect(transport.commands, ['start']);

      transport.controller.add({
        'event': 'dictation_error',
        'code': 'engine_load_failed',
      });
      await pump();
      expect(cubit.state.status, DictationStatus.idle);
      expect(cubit.state.errorCode, 'engine_load_failed');
      expect(capture.stopped, isTrue);
      expect(transport.commands, ['start']);
    });

    test('a stop held before ready times out when ready never comes', () async {
      cubit = build(preReadyStopTimeout: const Duration(milliseconds: 40));
      await cubit.start(device);
      expect(capture.started, isTrue);
      capture.controller.add([1, 2, 3, 4]);
      await pump();

      await cubit.stop();
      await pump();
      expect(cubit.state.status, DictationStatus.finalizing);
      expect(transport.commands, contains('start'));
      expect(transport.commands, isNot(contains('cancel')));

      await Future<void>.delayed(const Duration(milliseconds: 80));
      await pump();

      expect(cubit.state.status, DictationStatus.idle);
      expect(cubit.state.errorCode, 'load_timeout');
      expect(transport.commands, contains('cancel'));
      expect(transport.closed, isTrue);
      expect(capture.stopped, isTrue);
      expect(DictationCubit.preReadyStopTimeout, const Duration(seconds: 75));
    });

    test('ready arriving late but in time ends the pre-ready wait and starts the stop timer', () async {
      cubit = build(preReadyStopTimeout: const Duration(milliseconds: 100));
      await cubit.start(device);
      capture.controller.add([1, 2, 3, 4]);
      await pump();

      await cubit.stop();
      await pump();
      expect(cubit.state.status, DictationStatus.finalizing);

      await Future<void>.delayed(const Duration(milliseconds: 40));
      await pump();
      expect(cubit.state.status, DictationStatus.finalizing);
      expect(cubit.state.errorCode, isNull);

      transport.controller.add({
        'event': 'dictation_ready',
        'model_id': 'whisper-base-int8',
        'load_ms': 12,
      });
      await pump();
      expect(transport.commands, contains('stop'));
      expect(cubit.state.status, DictationStatus.finalizing);

      // The original 100 ms deadline passes; the pre-ready timer must be gone.
      await Future<void>.delayed(const Duration(milliseconds: 90));
      await pump();
      expect(cubit.state.status, DictationStatus.finalizing);
      expect(cubit.state.errorCode, isNull);
    });

    test('a socket drop while a stop waits for ready ends idle and cancels the pre-ready timer', () async {
      cubit = build(preReadyStopTimeout: const Duration(milliseconds: 80));
      await cubit.start(device);
      capture.controller.add([1, 2, 3, 4]);
      await pump();

      await cubit.stop();
      await pump();
      expect(cubit.state.status, DictationStatus.finalizing);

      await Future<void>.delayed(const Duration(milliseconds: 20));
      await transport.controller.close();
      await pump();
      expect(cubit.state.status, DictationStatus.idle);
      expect(cubit.state.errorCode, isNull);
      expect(transport.closed, isTrue);

      await Future<void>.delayed(const Duration(milliseconds: 100));
      await pump();
      expect(cubit.state.status, DictationStatus.idle);
      expect(cubit.state.errorCode, isNull);
    });

    test('cancel while connecting ends capture and never sends start', () async {
      final gate = Completer<void>();
      cubit = build(gate: gate);
      final starting = cubit.start(device);
      await pump();
      expect(capture.started, isTrue);

      await cubit.cancel();
      await pump();
      expect(capture.stopped, isTrue);
      expect(cubit.state.status, DictationStatus.idle);
      expect(transport.commands, isEmpty);

      gate.complete();
      await starting;
      expect(transport.commands, isEmpty);
      expect(transport.audio, isEmpty);
      expect(transport.closed, isTrue);
    });

    test('a transport disconnect while capturing releases the microphone', () async {
      cubit = build();
      await cubit.start(device);
      expect(capture.started, isTrue);

      await transport.controller.close();
      await pump();
      expect(cubit.state.status, DictationStatus.idle);
      expect(capture.stopped, isTrue);
      expect(transport.audio, isEmpty);
    });

    test('overflow of the client capture buffer ends the session with a visible cause', () async {
      final gate = Completer<void>();
      cubit = build(gate: gate);
      final starting = cubit.start(device);
      await pump();
      expect(capture.started, isTrue);

      capture.controller.add(
        List<int>.filled(DictationCubit.pendingAudioMaxBytes + 1, 1),
      );
      await pump();
      expect(cubit.state.status, DictationStatus.idle);
      expect(cubit.state.errorCode, 'audio_overflow');
      expect(capture.stopped, isTrue);

      gate.complete();
      await starting;
      expect(transport.commands, isEmpty);
      expect(transport.audio, isEmpty);
      expect(transport.closed, isTrue);
    });

    test('microphone denial ends cleanly without connecting', () async {
      capture.startFailure = const DictationMicrophoneDenied();
      final resolver = FakeResolver(transport: transport);
      cubit = DictationCubit(
        resolver: resolver,
        capture: capture,
        sessionIdFactory: () => 'session-1',
        now: () => now,
      );
      await cubit.start(device);
      await pump();

      expect(cubit.state.status, DictationStatus.idle);
      expect(cubit.state.errorCode, 'microphone_denied');
      expect(capture.stopped, isTrue);
      expect(resolver.calls, 0);
      expect(transport.commands, isEmpty);
    });

    test('a refusal during the load releases the microphone and names its cause', () async {
      for (final code in const [
        'model_not_installed',
        'dictation_busy',
        'engine_load_failed',
      ]) {
        final localTransport = FakeDictationTransport();
        final localCapture = FakeCapture();
        final localCubit = DictationCubit(
          resolver: FakeResolver(transport: localTransport),
          capture: localCapture,
          sessionIdFactory: () => 'session-1',
          now: () => now,
        );
        await localCubit.start(device);
        expect(localCapture.started, isTrue, reason: code);

        localTransport.controller.add({'event': 'dictation_error', 'code': code});
        await pump();
        expect(localCubit.state.status, DictationStatus.idle, reason: code);
        expect(localCubit.state.errorCode, code, reason: code);
        expect(localCapture.stopped, isTrue, reason: code);
        expect(
          localCubit.state.sessionNeedsFirstUseSheet,
          code == 'model_not_installed',
          reason: code,
        );

        await localCubit.close();
        if (!localTransport.controller.isClosed) {
          await localTransport.controller.close();
        }
        if (!localCapture.controller.isClosed) {
          await localCapture.controller.close();
        }
      }
    });

    test('parses the daemon catalog and selection from stt_status', () async {
      cubit = build();
      await startSession();

      transport.controller.add({
        'event': 'stt_status',
        'supported': true,
        'selected': 'whisper-base-int8',
        'models': [
          {
            'id': 'whisper-base-int8',
            'name': 'Whisper Base Int8',
            'description': {'en': 'Small model for very weak devices.'},
            'size_bytes': 161000000,
            'hosted': true,
            'installed': true,
          },
          {
            'id': 'egy-whisper-turbo-int8',
            'name': 'Egyptian Whisper Turbo Int8',
            'hosted': true,
            'installed': false,
          },
        ],
      });
      await Future<void>.delayed(Duration.zero);

      expect(cubit.state.model.selectedModelId, 'whisper-base-int8');
      expect(cubit.state.model.isReady, isTrue);
      expect(cubit.state.model.models, hasLength(2));
      expect(cubit.state.model.models.last.hosted, isTrue);
    });

    test('carries the decoding mode of each catalog entry', () async {
      cubit = build();
      await startSession();

      transport.controller.add({
        'event': 'stt_status',
        'supported': true,
        'selected': 'whisper-base-int8',
        'models': [
          {
            'id': 'whisper-base-int8',
            'name': 'Whisper Base Int8',
            'streaming': false,
            'installed': true,
          },
          {
            'id': 'stream-en-int8',
            'name': 'Zipformer EN Kroko',
            'streaming': true,
            'installed': false,
          },
        ],
      });
      await Future<void>.delayed(Duration.zero);

      final models = cubit.state.model.models;
      expect(models.first.isStreaming, isFalse);
      expect(models.last.isStreaming, isTrue);
    });

    test('live policy shows partials and appends each final', () async {
      cubit = build();
      await startSession();

      transport.controller.add({'event': 'dictation_partial', 'seq': 1, 'text': 'السلا'});
      await Future<void>.delayed(Duration.zero);
      expect(cubit.state.partialText, 'السلا');

      transport.controller.add({'event': 'dictation_final', 'seq': 1, 'text': 'السلام عليكم'});
      await Future<void>.delayed(Duration.zero);

      expect(cubit.state.committedText, 'السلام عليكم');
      expect(cubit.state.partialText, isEmpty);

      transport.controller.add({'event': 'dictation_final', 'seq': 2, 'text': 'عامل إيه'});
      await Future<void>.delayed(Duration.zero);
      // A streaming model closes one segment per silence; the next final extends
      // the transcript instead of wiping the words already spoken.
      expect(cubit.state.committedText, 'السلام عليكم عامل إيه');
    });

    // The regression: every final was appended, so a segment delivered twice —
    // or a final whose seq the partial already occupied — wrote the same phrase
    // into the composer twice.
    test('a final replaces its own seq instead of appending again', () async {
      cubit = build();
      await startSession();

      transport.controller.add({
        'event': 'dictation_partial',
        'seq': 0,
        'text': 'The lazy dog. the quick brown fox jump',
      });
      await Future<void>.delayed(Duration.zero);
      expect(cubit.state.visibleText, 'The lazy dog. the quick brown fox jump');

      transport.controller.add({
        'event': 'dictation_final',
        'seq': 0,
        'text': 'The lazy dog. the quick brown fox jumps over the lazy dog',
      });
      await Future<void>.delayed(Duration.zero);
      expect(
        cubit.state.committedText,
        'The lazy dog. the quick brown fox jumps over the lazy dog',
      );

      // The same seq again — a retry, a relay replay, a re-drain.
      transport.controller.add({
        'event': 'dictation_final',
        'seq': 0,
        'text': 'The lazy dog. the quick brown fox jumps over the lazy dog',
      });
      await Future<void>.delayed(Duration.zero);
      expect(
        cubit.state.committedText,
        'The lazy dog. the quick brown fox jumps over the lazy dog',
      );
      expect(cubit.state.segments, hasLength(1));
    });

    test('a late partial never rewrites a segment the daemon finalized', () async {
      cubit = build();
      await startSession();

      transport.controller.add({
        'event': 'dictation_final',
        'seq': 0,
        'text': 'Final words.',
      });
      await Future<void>.delayed(Duration.zero);

      transport.controller.add({
        'event': 'dictation_partial',
        'seq': 0,
        'text': 'Final',
      });
      await Future<void>.delayed(Duration.zero);

      expect(cubit.state.visibleText, 'Final words.');
      expect(cubit.state.partialText, isEmpty);
    });

    test('a final without a seq takes the next free slot', () async {
      cubit = build();
      await startSession();

      transport.controller.add({'event': 'dictation_final', 'seq': 0, 'text': 'One.'});
      await Future<void>.delayed(Duration.zero);
      transport.controller.add({'event': 'dictation_final', 'text': 'Two.'});
      await Future<void>.delayed(Duration.zero);

      expect(cubit.state.committedText, 'One. Two.');
      expect(cubit.state.segments, hasLength(2));
    });

    test('on_stop policy buffers partials but still commits finals', () async {
      cubit = build(policy: DictationPreviewPolicy.onStop);
      await startSession();

      transport.controller.add({'event': 'dictation_partial', 'seq': 1, 'text': 'abc'});
      await Future<void>.delayed(Duration.zero);
      expect(cubit.state.partialText, isEmpty);
      expect(cubit.state.visibleText, isEmpty);

      transport.controller.add({'event': 'dictation_final', 'seq': 1, 'text': 'abc def'});
      await Future<void>.delayed(Duration.zero);
      expect(cubit.state.visibleText, 'abc def');
    });

    test('stop drains then closes the session but keeps the text', () async {
      cubit = build();
      await startSession();
      transport.controller.add({'event': 'dictation_final', 'seq': 1, 'text': 'نص'});
      await Future<void>.delayed(Duration.zero);

      await cubit.stop();
      await pump();
      expect(transport.commands, contains('stop'));
      expect(cubit.state.status, DictationStatus.finalizing);

      transport.controller.add({'event': 'dictation_done', 'segments': 1});
      await Future<void>.delayed(Duration.zero);

      expect(cubit.state.status, DictationStatus.idle);
      // The text is session-scoped: it reaches the composer through the widget
      // and must not linger here, otherwise the next session repeats it.
      expect(cubit.state.committedText, isEmpty);
      expect(transport.closed, isTrue);
    });

    test('a missing model ends the session and asks for the sheet', () async {
      cubit = build();
      await startSession();

      transport.controller.add({
        'event': 'dictation_error',
        'code': 'model_not_installed',
        'message': 'install a dictation model first',
      });
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(cubit.state.status, DictationStatus.idle);
      expect(cubit.state.errorCode, 'model_not_installed');
      expect(cubit.state.sessionNeedsFirstUseSheet, isTrue);
      expect(cubit.state.committedText, isEmpty);
    });

    test('an unavailable transport surfaces its reason without text', () async {
      cubit = build(failure: const DictationTransportUnavailable('remote_scope'));
      await startSession();

      expect(cubit.state.status, DictationStatus.idle);
      expect(cubit.state.errorCode, 'remote_scope');
      expect(cubit.state.committedText, isEmpty);
    });

    test('cancel drops everything the session produced', () async {
      cubit = build();
      await startSession();
      transport.controller.add({'event': 'dictation_final', 'seq': 1, 'text': 'نص'});
      await Future<void>.delayed(Duration.zero);

      await cubit.cancel();

      expect(cubit.state.committedText, isEmpty);
      expect(cubit.state.status, DictationStatus.idle);
      expect(transport.commands, contains('cancel'));
    });

    test('a drain with no segment reports no speech', () async {
      cubit = build();
      await startSession();

      await cubit.stop();
      await pump();
      transport.controller.add({'event': 'dictation_done', 'segments': 0});
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(cubit.state.status, DictationStatus.idle);
      expect(cubit.state.errorCode, 'no_speech');
    });

    test('stopAndWait resolves only after the transcript lands', () async {
      cubit = build();
      await startSession();

      var settled = false;
      final waiting = cubit.stopAndWait().then((_) => settled = true);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      // Still decoding: a send at this point would post stale composer text.
      expect(settled, isFalse);

      transport.controller.add({'event': 'dictation_final', 'seq': 1, 'text': 'نص'});
      transport.controller.add({'event': 'dictation_done', 'segments': 1});
      await waiting;

      expect(settled, isTrue);
      expect(cubit.state.status, DictationStatus.idle);
    });

    test('sendWhenSettled waits for the transcript, then reports success', () async {
      cubit = build();
      await startSession();

      final pending = cubit.sendWhenSettled();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      // The button is spinning and must stay unpressable until this clears.
      expect(cubit.state.awaitingSend, isTrue);

      transport.controller.add({'event': 'dictation_final', 'seq': 1, 'text': 'نص'});
      transport.controller.add({'event': 'dictation_done', 'segments': 1});

      expect(await pending, isTrue);
      expect(cubit.state.awaitingSend, isFalse);
      expect(cubit.state.status, DictationStatus.idle);
    });

    test('a session that heard nothing does not become a send', () async {
      cubit = build();
      await startSession();

      final pending = cubit.sendWhenSettled();
      transport.controller.add({'event': 'dictation_done', 'segments': 0});

      expect(await pending, isFalse);
      expect(cubit.state.awaitingSend, isFalse);
    });

    test('a dictation error releases the wait instead of sending', () async {
      cubit = build();
      await startSession();

      final pending = cubit.sendWhenSettled();
      transport.controller.add({
        'event': 'dictation_error',
        'code': 'engine_crashed',
        'message': 'boom',
      });

      expect(await pending, isFalse);
      expect(cubit.state.awaitingSend, isFalse);
    });

    test('cancelling the pending send keeps the session text', () async {
      cubit = build();
      await startSession();

      final pending = cubit.sendWhenSettled();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      cubit.cancelPendingSend();

      expect(await pending, isFalse);
      expect(cubit.state.awaitingSend, isFalse);

      // The session still finishes on its own, so nothing spoken is lost.
      transport.controller.add({'event': 'dictation_final', 'seq': 1, 'text': 'نص'});
      transport.controller.add({'event': 'dictation_done', 'segments': 1});
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(cubit.state.status, DictationStatus.idle);
    });

    test('loudness reaches the meter notifier while audio is captured', () async {
      cubit = build();
      await startSession();

      final levels = <double>[];
      cubit.levelNotifier.addListener(() => levels.add(cubit.levelNotifier.value));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      // Loud input: the meter must move, but never pin at full height.
      capture.controller.add(pcmAtDb(-6));
      await Future<void>.delayed(const Duration(milliseconds: 5));

      expect(levels, isNotEmpty);
      expect(levels.last, greaterThan(0.2));
      expect(levels.last, lessThan(1.0));
    });

    test('a quiet microphone still moves the meter above silence after a dip', () async {
      cubit = build();
      await startSession();

      // Capture is attached asynchronously after the ready handshake.
      await Future<void>.delayed(const Duration(milliseconds: 10));
      // Speech has a syllable dip (pause) before the quiet syllable.
      capture.controller.add(pcmAtDb(-52));
      await Future<void>.delayed(const Duration(milliseconds: 70));
      capture.controller.add(pcmAtDb(-38));
      await Future<void>.delayed(const Duration(milliseconds: 5));

      expect(capture.started, isTrue);
      expect(transport.audio, isNotEmpty);
      expect(cubit.levelNotifier.value, greaterThan(0.2));
      expect(cubit.levelNotifier.value, lessThan(1.0));
    });

    test('the publish throttle resets with a new take', () async {
      final reopenCapture = FakeCapture()..keepOpenOnStop = true;
      final resolver = _FreshTransportResolver();
      final fresh = DictationCubit(
        resolver: resolver,
        capture: reopenCapture,
        sessionIdFactory: () => 'session-1',
        now: () => now,
      );
      cubit = fresh;
      await fresh.start(device);
      resolver.transports.last.controller.add({
        'event': 'dictation_ready',
        'model_id': 'whisper-base-int8',
        'load_ms': 12,
      });
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      reopenCapture.controller.add(pcmAtDb(-6));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(fresh.levelNotifier.value, greaterThan(0.2));

      await fresh.cancel();
      expect(fresh.state.status, DictationStatus.idle);
      expect(fresh.levelNotifier.value, 0);

      // A new take starts immediately (within the old 60 ms window); its first
      // chunk must publish instead of being skipped by the stale throttle.
      await fresh.start(device);
      resolver.transports.last.controller.add({
        'event': 'dictation_ready',
        'model_id': 'whisper-base-int8',
        'load_ms': 12,
      });
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      reopenCapture.controller.add(pcmAtDb(-6));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(fresh.levelNotifier.value, greaterThan(0.2));
    });

    test('the level leaves state equality so repeated loud chunks cannot freeze the meter', () async {
      cubit = build();
      await startSession();
      await Future<void>.delayed(const Duration(milliseconds: 10));

      final states = <DictationState>[];
      final sub = cubit.stream.listen(states.add);
      final pcm = pcmAtDb(-3);
      capture.controller.add(pcm);
      await Future<void>.delayed(const Duration(milliseconds: 70));
      capture.controller.add(pcm);
      await Future<void>.delayed(const Duration(milliseconds: 70));
      await sub.cancel();

      // Loud chunks never emit a state (level is not state), yet the notifier
      // carries the level and stays below full height for phone-level input.
      expect(states, isEmpty);
      expect(cubit.levelNotifier.value, greaterThan(0.5));
      expect(cubit.levelNotifier.value, lessThan(1.0));
    });

    test('a silent room is not amplified by the adaptive range', () async {
      cubit = build();
      await startSession();
      await Future<void>.delayed(const Duration(milliseconds: 10));

      capture.controller.add(pcmAtDb(-55));
      await Future<void>.delayed(const Duration(milliseconds: 5));

      expect(cubit.levelNotifier.value, lessThan(0.15));
    });

    test('a stop flushes the last frames before asking the daemon to decode', () async {
      cubit = build();
      await startSession();
      capture.flushOnStop = true;

      await cubit.stop();
      await pump();

      // The frames the user spoke last must reach the daemon *before* the stop
      // command, otherwise they are decoded as if they were never said.
      expect(transport.audio, contains(equals([9, 9])));
      expect(transport.commands.last, 'stop');
      expect(capture.stopped, isTrue);
    });

    test('the client session cap stops the session and reports the limit', () async {
      cubit = build();
      await startSession();
      transport.controller.add({'event': 'dictation_final', 'seq': 1, 'text': 'نص'});
      await Future<void>.delayed(Duration.zero);

      await cubit.stopForLimit();
      await pump();
      transport.controller.add({'event': 'dictation_done', 'segments': 1});
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(cubit.state.errorCode, 'session_limit');
      expect(cubit.state.committedText, isEmpty);
    });

    test('an install is tracked until the daemon reports the model installed', () async {
      cubit = build();
      await cubit.installModel('whisper-base-int8', device: device);

      expect(transport.commands, contains('install'));
      expect(cubit.state.model.installingModelId, 'whisper-base-int8');
      expect(cubit.state.model.downloadProgress, 0);

      transport.controller.add({
        'event': 'stt_download_progress',
        'model_id': 'whisper-base-int8',
        'received_bytes': 50,
        // The progress event keeps its own `total_bytes`; `size_bytes` is the
        // catalog row's download size.
        'total_bytes': 200,
      });
      await Future<void>.delayed(Duration.zero);
      expect(cubit.state.model.downloadProgress, closeTo(0.25, 0.001));

      transport.controller.add({
        'event': 'stt_status',
        'supported': true,
        'selected': 'whisper-base-int8',
        'models': [
          {
            'id': 'whisper-base-int8',
            'name': 'Whisper Base Int8',
            'hosted': true,
            'installed': true,
          },
        ],
      });
      await Future<void>.delayed(Duration.zero);

      expect(cubit.state.model.installingModelId, isNull);
      expect(cubit.state.model.downloadProgress, isNull);
      expect(cubit.state.model.isReady, isTrue);
    });

    test('a dictation error clears the install state', () async {
      cubit = build();
      await cubit.installModel('whisper-base-int8', device: device);

      transport.controller.add({
        'event': 'dictation_error',
        'code': 'download_failed',
        'message': 'HTTP 500',
      });
      await Future<void>.delayed(Duration.zero);

      expect(cubit.state.model.installingModelId, isNull);
      expect(cubit.state.errorCode, 'download_failed');
    });
  });

  // The daemon owns the selected model. A Client can only render what the daemon
  // last answered, so the projection carries the moment it was read and adopts
  // the model the daemon names when a session actually starts.
  group('daemon model projection', () {
    Future<void> seedStatus({String selected = 'whisper-base-int8'}) async {
      final pending = cubit.refreshStatus(device);
      await Future<void>.delayed(Duration.zero);
      transport.controller.add({
        'event': 'stt_status',
        'supported': true,
        'selected': selected,
        'models': [
          for (final id in const ['whisper-base-int8', 'en-streaming'])
            {'id': id, 'name': id, 'installed': true},
        ],
      });
      await pending;
      await Future<void>.delayed(Duration.zero);
    }

    test('an answer stamps the projection with the Client clock', () async {
      cubit = build();
      await seedStatus();

      expect(cubit.state.model.selectedModelId, 'whisper-base-int8');
      expect(cubit.state.model.fetchedAt, now);
      expect(cubit.modelProjectionIsStale, isFalse);
    });

    test('the projection goes stale after the bound', () async {
      cubit = build();
      await seedStatus();

      now = now.add(DictationCubit.modelProjectionMaxAge);

      // A press has to re-read the daemon rather than start a session on a
      // selection another Client may already have changed.
      expect(cubit.modelProjectionIsStale, isTrue);
    });

    test('a session adopts the model the daemon actually loaded', () async {
      cubit = build();
      await seedStatus(selected: 'whisper-base-int8');
      final answeredAt = now;
      now = now.add(const Duration(seconds: 3));

      await cubit.start(device);
      transport.controller.add({
        'event': 'dictation_ready',
        'model_id': 'en-streaming',
        'load_ms': 12,
      });
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      // Another Client changed the model between the status reply and the
      // press: the daemon's own answer wins, and it re-dates the projection.
      expect(cubit.state.model.selectedModelId, 'en-streaming');
      expect(cubit.state.model.fetchedAt, isNot(answeredAt));
      expect(cubit.state.model.fetchedAt, now);
    });

    test('a ready event without a model keeps the projection it had', () async {
      cubit = build();
      await seedStatus(selected: 'whisper-base-int8');

      await cubit.start(device);
      transport.controller.add({'event': 'dictation_ready', 'load_ms': 12});
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(cubit.state.model.selectedModelId, 'whisper-base-int8');
      expect(cubit.state.model.isReady, isTrue);
    });
  });

  group('exit and stale take isolation', () {
    test('abort keeps text, returns idle at once, and ignores a hung close and late events', () async {
      final closeGate = Completer<void>();
      transport.closeGate = closeGate;
      cubit = build(cleanupTimeout: const Duration(milliseconds: 30));
      await begin(transport);
      transport.controller.add({'event': 'dictation_final', 'seq': 0, 'text': 'kept'});
      await pump();

      final exiting = cubit.abort();
      expect(cubit.state.status, DictationStatus.idle);
      expect(cubit.state.discardText, isFalse);
      expect(cubit.state.committedText, isEmpty);
      expect(cubit.levelNotifier.value, 0);
      expect(cubit.state.awaitingSend, isFalse);
      expect(cubit.state.errorCode, isNull);
      expect(transport.commands, contains('cancel'));

      transport.controller.add({'event': 'dictation_final', 'seq': 1, 'text': 'late'});
      transport.controller.add({'event': 'dictation_done', 'segments': 1});
      await pump();
      expect(cubit.state.status, DictationStatus.idle);
      expect(cubit.state.committedText, isEmpty);
      expect(cubit.state.errorCode, isNull);

      await exiting.timeout(const Duration(milliseconds: 300));
      expect(capture.stopped, isTrue);
      expect(transport.closed, isTrue);
      closeGate.complete();
      await pump();
    });

    test('abort in preparing ignores a late transport and never sends start', () async {
      final gate = Completer<void>();
      cubit = build(gate: gate, cleanupTimeout: const Duration(milliseconds: 30));
      final starting = cubit.start(device);
      await pump();
      expect(cubit.state.status, DictationStatus.preparing);

      final exiting = cubit.abort();
      expect(cubit.state.status, DictationStatus.idle);
      gate.complete();
      await starting;
      await exiting.timeout(const Duration(milliseconds: 300));

      expect(transport.commands, isEmpty);
      expect(transport.closed, isTrue);
      expect(capture.stopped, isTrue);
    });

    test('abort while awaiting send resolves the waiter false and keeps text', () async {
      cubit = build();
      await begin(transport);
      transport.controller.add({'event': 'dictation_final', 'seq': 0, 'text': 'kept'});
      await pump();

      final pending = cubit.sendWhenSettled();
      await pump();
      expect(cubit.state.status, DictationStatus.finalizing);
      expect(cubit.state.awaitingSend, isTrue);

      final exiting = cubit.abort();
      expect(cubit.state.status, DictationStatus.idle);
      expect(cubit.state.awaitingSend, isFalse);
      expect(cubit.state.discardText, isFalse);
      expect(await pending.timeout(const Duration(milliseconds: 300)), isFalse);
      await exiting;
    });

    test('abort in finalizing resolves stopAndWait', () async {
      cubit = build();
      await begin(transport);
      var settled = false;
      final waiting = cubit.stopAndWait().then((_) => settled = true);
      await pump();
      expect(cubit.state.status, DictationStatus.finalizing);

      unawaited(cubit.abort());
      await waiting.timeout(const Duration(milliseconds: 300));
      expect(settled, isTrue);
      expect(cubit.state.status, DictationStatus.idle);
      expect(transport.commands, contains('cancel'));
    });

    test('abort cancels a pending pre-ready stop timer', () async {
      cubit = build(preReadyStopTimeout: const Duration(milliseconds: 30));
      await cubit.start(device);
      await cubit.stop();
      await pump();
      expect(cubit.state.status, DictationStatus.finalizing);

      final exiting = cubit.abort();
      expect(cubit.state.status, DictationStatus.idle);
      await pump();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      await pump();

      expect(cubit.state.status, DictationStatus.idle);
      expect(cubit.state.errorCode, isNull);
      await exiting;
    });

    test('a hung recorder stop never holds the finalizing state', () async {
      final stopGate = Completer<void>();
      capture.stopGate = stopGate;
      cubit = build(
        cleanupTimeout: const Duration(milliseconds: 30),
        drainTimeout: const Duration(milliseconds: 20),
      );
      await begin(transport);

      final stopping = cubit.stop();
      expect(cubit.state.status, DictationStatus.finalizing);
      await stopping;
      await pump();
      expect(transport.commands, isNot(contains('stop')));
      expect(capture.stopped, isFalse);

      stopGate.complete();
      await pump();
      expect(capture.stopped, isTrue);
      expect(transport.commands, contains('stop'));
      expect(cubit.state.status, DictationStatus.finalizing);

      transport.controller.add({'event': 'dictation_done', 'segments': 0});
      await pump();
      expect(cubit.state.status, DictationStatus.idle);
    });

    test('a hung socket close never holds reset idle', () async {
      final closeGate = Completer<void>();
      transport.closeGate = closeGate;
      cubit = build(cleanupTimeout: const Duration(milliseconds: 30));
      await begin(transport);

      transport.controller.add({'event': 'dictation_done', 'segments': 0});
      await pump();
      expect(cubit.state.status, DictationStatus.idle);
      closeGate.complete();
      await pump();
    });

    test('cancel returns idle with a hung recorder stop and socket close', () async {
      final stopGate = Completer<void>();
      final closeGate = Completer<void>();
      capture.stopGate = stopGate;
      transport.closeGate = closeGate;
      cubit = build(cleanupTimeout: const Duration(milliseconds: 30));
      await begin(transport);

      final closing = cubit.cancel();
      expect(cubit.state.status, DictationStatus.idle);
      expect(cubit.state.discardText, isTrue);
      await closing.timeout(const Duration(milliseconds: 400));
      stopGate.complete();
      closeGate.complete();
      await pump();
    });

    test('abort while capture opens then a new press gives the new take the microphone', () async {
      final gate = Completer<void>();
      capture.startGate = gate;
      cubit = build(cleanupTimeout: const Duration(milliseconds: 200));
      final first = cubit.start(device);
      await pump();
      expect(capture.started, isFalse);

      final exiting = cubit.abort();
      expect(cubit.state.status, DictationStatus.idle);
      final second = cubit.start(device);
      await pump();
      expect(cubit.state.status, DictationStatus.preparing);

      gate.complete();
      await first;
      await second.timeout(const Duration(milliseconds: 400));
      await pump();

      expect(transport.commands, ['start']);
      expect(capture.started, isTrue);
      expect(capture.stopCalls, 1, reason: 'the abandoned opening stops before the new take opens');
      transport.controller.add({
        'event': 'dictation_ready',
        'model_id': 'whisper-base-int8',
        'load_ms': 12,
      });
      await pump();
      expect(cubit.state.status, DictationStatus.listening);
      expect(capture.stopped, isFalse);

      capture.controller.add([1, 2, 3, 4]);
      await pump();
      expect(transport.audio.single, [1, 2, 3, 4]);
      await exiting;
    });

    test('a late recorder opening after abort is released and ignored', () async {
      final gate = Completer<void>();
      capture.startGate = gate;
      cubit = build(cleanupTimeout: const Duration(milliseconds: 200));
      final first = cubit.start(device);
      await pump();

      final exiting = cubit.abort();
      expect(cubit.state.status, DictationStatus.idle);
      gate.complete();
      await first;
      await exiting.timeout(const Duration(milliseconds: 400));
      await pump();

      expect(transport.commands, isEmpty);
      expect(capture.startCalls, 1);
      expect(capture.stopped, isTrue);
      expect(cubit.state.status, DictationStatus.idle);
    });
  });

  group('recorder gate and late answers', () {
    void flush(FakeAsync async) {
      for (var i = 0; i < 8; i++) {
        async.flushMicrotasks();
      }
    }

    test('an abandoned native opening that completes after 5 s leaves the recorder stopped', () {
      fakeAsync((async) {
        final permission = Completer<void>();
        capture.startGate = permission;
        cubit = build();
        var startedDone = false;
        unawaited(cubit.start(device).then((_) => startedDone = true));
        flush(async);
        expect(cubit.state.status, DictationStatus.preparing);

        final exiting = cubit.abort();
        expect(cubit.state.status, DictationStatus.idle);
        async.elapse(const Duration(seconds: 5));
        flush(async);
        permission.complete();
        flush(async);

        expect(capture.recording, isFalse);
        expect(capture.stopped, isTrue);
        expect(cubit.state.status, DictationStatus.idle);
        expect(startedDone, isTrue);
        unawaited(exiting);
      });
    });

    test('aborting a pending permission prompt does not open the recorder', () {
      fakeAsync((async) {
        final permission = Completer<void>();
        capture.permissionGate = permission;
        cubit = build();
        unawaited(cubit.start(device));
        flush(async);
        unawaited(cubit.abort());
        expect(cubit.state.status, DictationStatus.idle);
        async.elapse(const Duration(seconds: 5));
        permission.complete();
        flush(async);
        expect(capture.startCalls, 0);
        expect(capture.recording, isFalse);
        expect(transport.commands, isEmpty);
        unawaited(cubit.close());
        flush(async);
      });
    });

    test('the first permission prompt does not count toward the opening limit', () {
      fakeAsync((async) {
        final permission = Completer<void>();
        final opening = Completer<void>();
        capture.permissionGate = permission;
        capture.startGate = opening;
        cubit = build();
        unawaited(cubit.start(device));
        flush(async);

        async.elapse(const Duration(seconds: 5));
        flush(async);
        expect(cubit.state.status, DictationStatus.preparing);
        expect(transport.commands, isEmpty);
        permission.complete();
        flush(async);
        async.elapse(const Duration(seconds: 1));
        opening.complete();
        flush(async);

        expect(transport.commands, ['start']);
        expect(capture.recording, isTrue);
        unawaited(cubit.abort());
        unawaited(cubit.close());
        flush(async);
        expect(capture.recording, isFalse);
      });
    });

    test('an opening past the opening limit ends with microphone_error and never starts', () {
      fakeAsync((async) {
        final gate = Completer<void>();
        capture.startGate = gate;
        cubit = build();
        final statuses = <DictationStatus>[];
        final sub = cubit.stream.listen((state) => statuses.add(state.status));
        var done = false;
        unawaited(cubit.start(device).then((_) => done = true));
        flush(async);
        expect(cubit.state.status, DictationStatus.preparing);

        async.elapse(const Duration(seconds: 3));
        flush(async);

        expect(cubit.state.status, DictationStatus.idle);
        expect(cubit.state.errorCode, 'microphone_error');
        expect(statuses, isNot(contains(DictationStatus.listening)));
        expect(transport.commands, isEmpty);
        expect(done, isTrue);

        gate.complete();
        flush(async);
        expect(capture.recording, isFalse);
        expect(capture.stopped, isTrue);
        unawaited(sub.cancel());
      });
    });

    test('abort while a stop is running waits for the real stop before the next press opens', () async {
      final next = FakeDictationTransport();
      addTearDown(() async {
        if (!next.controller.isClosed) await next.controller.close();
      });
      final stopGate = Completer<void>();
      cubit = build(resolver: FakeResolver(sequence: [transport, next]));
      await begin(transport);
      capture.stopGate = stopGate;

      final stopping = cubit.stop();
      await pump();
      expect(cubit.state.status, DictationStatus.finalizing);
      expect(capture.recording, isTrue);
      final exiting = cubit.abort();
      expect(cubit.state.status, DictationStatus.idle);

      final starting = cubit.start(device);
      await pump();
      expect(cubit.state.status, DictationStatus.preparing);
      expect(capture.startCalls, 1, reason: 'the next open waits for the real stop');
      expect(next.commands, isEmpty);

      stopGate.complete();
      await pump();
      await pump();
      await starting.timeout(const Duration(milliseconds: 400));
      expect(next.commands, ['start']);
      expect(capture.recording, isTrue);
      expect(capture.stopped, isFalse);

      next.controller.add({
        'event': 'dictation_ready',
        'model_id': 'whisper-base-int8',
        'load_ms': 12,
      });
      await pump();
      expect(cubit.state.status, DictationStatus.listening);
      capture.controller.add([5, 6, 7, 8]);
      await pump();
      expect(next.audio.single, [5, 6, 7, 8]);

      await stopping.timeout(const Duration(milliseconds: 400));
      await exiting.timeout(const Duration(milliseconds: 400));
    });

    test('press abort press abort press leaves only the last take recording and receiving audio', () async {
      final gate = Completer<void>();
      capture.startGate = gate;
      cubit = build();
      final first = cubit.start(device);
      await pump();
      expect(cubit.state.status, DictationStatus.preparing);
      expect(capture.startCalls, 1);
      final exiting1 = cubit.abort();
      expect(cubit.state.status, DictationStatus.idle);

      final second = cubit.start(device);
      expect(cubit.state.status, DictationStatus.preparing);
      final exiting2 = cubit.abort();
      expect(cubit.state.status, DictationStatus.idle);

      final third = cubit.start(device);
      await pump();
      expect(cubit.state.status, DictationStatus.preparing);
      expect(capture.startCalls, 1);

      gate.complete();
      await pump();
      await pump();
      await pump();
      await third.timeout(const Duration(milliseconds: 400));

      expect(capture.recording, isTrue);
      expect(capture.startCalls, 2, reason: 'the middle take never opens');
      expect(capture.stopCalls, 1, reason: 'the first abandoned opening stops before the last opens');
      expect(transport.commands, ['start']);
      transport.controller.add({
        'event': 'dictation_ready',
        'model_id': 'whisper-base-int8',
        'load_ms': 12,
      });
      await pump();
      expect(cubit.state.status, DictationStatus.listening);
      capture.controller.add([7, 8, 9, 10]);
      await pump();
      expect(transport.audio.single, [7, 8, 9, 10]);
      await first;
      await second;
      await exiting1.timeout(const Duration(milliseconds: 400));
      await exiting2.timeout(const Duration(milliseconds: 400));
    });

    test('an old final after a new take listens changes neither take', () async {
      final next = FakeDictationTransport();
      addTearDown(() async {
        if (!next.controller.isClosed) await next.controller.close();
      });
      final closeGate = Completer<void>();
      transport.closeGate = closeGate;
      cubit = build(resolver: FakeResolver(sequence: [transport, next]));
      await begin(transport);
      expect(cubit.state.status, DictationStatus.listening);

      final exiting = cubit.abort();
      expect(cubit.state.status, DictationStatus.idle);
      await cubit.start(device);
      next.controller.add({
        'event': 'dictation_ready',
        'model_id': 'whisper-base-int8',
        'load_ms': 12,
      });
      await pump();
      expect(cubit.state.status, DictationStatus.listening);

      transport.controller.add({'event': 'dictation_final', 'seq': 0, 'text': 'old take'});
      transport.controller.add({'event': 'dictation_done', 'segments': 1});
      await pump();
      expect(cubit.state.status, DictationStatus.listening);
      expect(cubit.state.committedText, isEmpty);

      next.controller.add({'event': 'dictation_final', 'seq': 0, 'text': 'new take'});
      await pump();
      expect(cubit.state.committedText, 'new take');
      closeGate.complete();
      await exiting.timeout(const Duration(milliseconds: 400));
    });

    test('a final 10 s after Stop still lands in the text', () {
      fakeAsync((async) {
        cubit = build();
        unawaited(cubit.start(device));
        flush(async);
        transport.controller.add({
          'event': 'dictation_ready',
          'model_id': 'whisper-base-int8',
          'load_ms': 12,
        });
        flush(async);
        expect(cubit.state.status, DictationStatus.listening);

        unawaited(cubit.stop());
        flush(async);
        expect(cubit.state.status, DictationStatus.finalizing);
        expect(transport.commands, contains('stop'));

        async.elapse(const Duration(seconds: 10));
        flush(async);
        expect(cubit.state.status, DictationStatus.finalizing);
        transport.controller.add({'event': 'dictation_final', 'seq': 0, 'text': 'late words'});
        flush(async);
        expect(cubit.state.committedText, 'late words');
        transport.controller.add({'event': 'dictation_done', 'segments': 1});
        flush(async);
        expect(cubit.state.status, DictationStatus.idle);
        expect(cubit.state.errorCode, isNull);
      });
    });

    test('a final 10 s after Send still sends the full text', () {
      fakeAsync((async) {
        cubit = build();
        final seen = <String>[];
        final sub = cubit.stream.listen((state) => seen.add(state.visibleText));
        unawaited(cubit.start(device));
        flush(async);
        transport.controller.add({
          'event': 'dictation_ready',
          'model_id': 'whisper-base-int8',
          'load_ms': 12,
        });
        flush(async);
        expect(cubit.state.status, DictationStatus.listening);

        bool? sent;
        unawaited(cubit.sendWhenSettled().then((value) => sent = value));
        flush(async);
        expect(cubit.state.awaitingSend, isTrue);

        async.elapse(const Duration(seconds: 10));
        flush(async);
        expect(cubit.state.status, DictationStatus.finalizing);
        transport.controller.add({'event': 'dictation_final', 'seq': 0, 'text': 'late full text'});
        transport.controller.add({'event': 'dictation_done', 'segments': 1});
        flush(async);

        expect(sent, isTrue);
        expect(cubit.state.status, DictationStatus.idle);
        expect(cubit.state.awaitingSend, isFalse);
        expect(seen, contains('late full text'));
        unawaited(sub.cancel());
      });
    });
  });

  group('transcription source (card 801)', () {
    Map<String, dynamic> statusWithSource(Map<String, dynamic> source) => {
      'event': 'stt_status',
      'supported': true,
      'ready': true,
      'selected': 'whisper-ar',
      'models': const [],
      'source': source,
    };

    const cloudSource = {
      'source': 'cloud',
      'provider_id': 'groq-1',
      'provider_name': 'Groq',
      'place': 'cloud',
      'mode': 'batch',
      'language': 'ar',
    };

    test('stt_status source is projected onto the model state', () async {
      cubit = build();
      await cubit.refreshStatus(device);
      transport.controller.add(statusWithSource(cloudSource));
      await pump();

      expect(cubit.state.model.source?.source, 'cloud');
      expect(cubit.state.model.source?.providerId, 'groq-1');
      expect(cubit.state.model.source?.providerName, 'Groq');
      expect(cubit.state.model.source?.place, 'cloud');
      expect(cubit.state.model.source?.mode, 'batch');
      expect(cubit.state.model.source?.language, 'ar');
    });

    test('start names the cloud source last seen, with no language', () async {
      cubit = build();
      await cubit.refreshStatus(device);
      transport.controller.add(statusWithSource(cloudSource));
      await pump();
      transport.commands.clear();
      transport.commandPayloads.clear();

      await cubit.start(device);
      expect(transport.payloadFor('start'), {
        'source': 'cloud',
        'provider_id': 'groq-1',
      });
    });

    test('start names an internal source', () async {
      cubit = build();
      await cubit.refreshStatus(device);
      transport.controller.add(statusWithSource(const {
        'source': 'internal',
        'provider_id': null,
        'provider_name': 'Sanad',
        'place': 'inside_sanad',
        'mode': 'batch',
        'language': 'ar',
      }));
      await pump();
      transport.commands.clear();
      transport.commandPayloads.clear();

      await cubit.start(device);
      expect(transport.payloadFor('start'), {'source': 'internal'});
    });

    test('an older Agent status without source: start carries no new field', () async {
      cubit = build();
      await cubit.refreshStatus(device);
      transport.controller.add({
        'event': 'stt_status',
        'supported': true,
        'ready': true,
        'selected': 'whisper-ar',
        'models': const [],
      });
      await pump();
      transport.commands.clear();
      transport.commandPayloads.clear();

      await cubit.start(device);
      expect(transport.payloadFor('start'), isEmpty);
    });

    test('selectTranscriptionSource names the cloud provider and no language', () async {
      cubit = build();
      final selecting = cubit.selectTranscriptionSource(
        device: device,
        providerId: 'groq-1',
      );
      await pump();
      expect(transport.payloadFor('selectTranscriptionSource'), {
        'source': 'cloud',
        'provider_id': 'groq-1',
      });
      transport.controller.add(statusWithSource(cloudSource));
      expect(await selecting, isTrue);
    });

    test('source_changed adopts the new source and never restarts by itself', () async {
      cubit = build();
      await cubit.refreshStatus(device);
      transport.controller.add(statusWithSource(const {
        'source': 'internal',
        'provider_id': null,
        'provider_name': 'Sanad',
        'place': 'inside_sanad',
        'mode': 'batch',
        'language': 'ar',
      }));
      await pump();
      await cubit.start(device);
      final starts = transport.commands.where((c) => c == 'start').length;

      transport.controller.add({
        'event': 'dictation_error',
        'code': 'source_changed',
        'source': cloudSource,
      });
      await pump();

      expect(cubit.state.status, DictationStatus.idle);
      expect(cubit.state.errorCode, 'source_changed');
      expect(cubit.state.model.source?.providerId, 'groq-1');
      expect(
        transport.commands.where((c) => c == 'start').length,
        starts,
        reason: 'the user presses again; the Client never starts by itself',
      );
    });

    test('a status broadcast during start prep cannot change the named source', () async {
      cubit = build();
      await cubit.refreshStatus(device);
      transport.controller.add(statusWithSource(const {
        'source': 'internal',
        'provider_id': null,
        'provider_name': 'Sanad',
        'place': 'inside_sanad',
        'mode': 'batch',
        'language': 'ar',
      }));
      await pump();
      transport.commands.clear();
      transport.commandPayloads.clear();

      capture.startGate = Completer<void>();
      final started = cubit.start(device);
      transport.controller.add(statusWithSource(cloudSource));
      await pump();
      capture.startGate!.complete();
      await started;

      expect(cubit.state.model.source?.providerId, 'groq-1');
      expect(
        transport.payloadFor('start'),
        {'source': 'internal'},
        reason: 'the press names only the source visible when it began',
      );
    });

    test('source_not_found during a take ends it and keeps its reason', () async {
      cubit = build();
      await cubit.refreshStatus(device);
      transport.controller.add(statusWithSource(cloudSource));
      await pump();
      await cubit.start(device);
      transport.controller.add({
        'event': 'dictation_ready',
        'model_id': 'whisper-ar',
        'load_ms': 12,
      });
      await pump();
      expect(cubit.state.isActive, isTrue);

      // The Agent sends the failure and the take's done back to back.
      transport.controller.add({
        'event': 'dictation_error',
        'code': 'source_not_found',
      });
      transport.controller.add({'event': 'dictation_done'});
      await pump();
      await pump();
      expect(cubit.state.status, DictationStatus.idle);
      expect(
        cubit.state.errorCode,
        'source_not_found',
        reason: 'the following done cannot replace the specific reason',
      );
    });
  });
}