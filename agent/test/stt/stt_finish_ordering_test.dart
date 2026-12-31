import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:sanad_agent/infrastructure/stt/stt_engine.dart';
import 'package:sanad_agent/infrastructure/stt/stt_model_store.dart';
import 'package:sanad_agent/infrastructure/stt/stt_types.dart';
import 'package:sanad_stt_sherpa/sanad_stt_sherpa.dart'
    show BatchVad, resetBatchVad;
import 'package:test/test.dart';

/// Real engine protocol worker that stays busy long enough for queued audio to
/// accumulate before it acknowledges the first frame.
void _protocolWorker(SendPort out) {
  _protocolWorkerLoop(out);
}

Future<void> _protocolWorkerLoop(SendPort out) async {
  final inbox = ReceivePort();
  var take = 0;
  void send(Map<String, Object?> message) {
    message['take'] = take;
    out.send(message);
  }

  send({'evt': 'port', 'port': inbox.sendPort});
  final received = <int>[];
  var scenario = 'normal';
  var audioCount = 0;
  var sawCancel = false;

  Future<void> handle(Map<dynamic, dynamic> message) async {
    take = message['take'] as int? ?? take;
    switch (message['cmd']) {
      case 'init':
        scenario = message['joiner'] as String? ?? 'normal';
        send({
          'evt': 'ready',
          'modelId': message['modelId'] as String? ?? 'fake',
          'loadMs': 1,
        });
        send({'evt': 'idle'});
      case 'audio':
        final pcm = message['pcm'] as Uint8List;
        if (scenario == 'never_idle') {
          // The worker is alive but never acknowledges audio.
          return;
        }
        if (scenario == 'error_while_busy' && pcm[0] == 1) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          send({
            'evt': 'error',
            'code': 'decode_failed',
            'message': 'fake worker error',
          });
          return;
        }
        if (audioCount == 0) {
          // Hold the first frame so the engine queues the rest while busy.
          await Future<void>.delayed(const Duration(milliseconds: 60));
        } else {
          await Future<void>.delayed(const Duration(milliseconds: 2));
        }
        audioCount++;
        received.add(pcm.isEmpty ? 0 : pcm[0]);
        if (scenario == 'trace') {
          // Streaming-style text precedes the frame's idle, like the real
          // Sherpa worker publishes partials per frame.
          send({
            'evt': 'partial',
            'seq': 0,
            'text': '${pcm.isEmpty ? 0 : pcm[0]}',
          });
        }
        send({'evt': 'idle'});
      case 'finish':
        if (scenario == 'crash_on_finish') {
          // The worker dies mid-decode: no final, no done, no idle.
          Isolate.exit();
        }
        if (scenario == 'slow_finish') {
          // A long native decode: the cancel posted behind it cannot be
          // processed until this handler returns.
          await Future<void>.delayed(const Duration(milliseconds: 300));
        }
        if (scenario == 'cancel_before_finish' && !sawCancel) {
          // A finish posted while the take was still busy is the defect.
          send({
            'evt': 'error',
            'code': 'finish_before_cancel',
            'message': 'finish arrived before cancel',
          });
          return;
        }
        send({
          'evt': 'final',
          'seq': 1,
          'text': received.join(','),
          'audioMs': received.length * 100,
          'decodeMs': 1,
        });
        send({'evt': 'done'});
      case 'cancel':
        sawCancel = true;
        received.clear();
        send({'evt': 'idle'});
      case 'reset':
        received.clear();
        send({'evt': 'idle'});
        // Test-only marker delivered after the actual reset ack.
        if (scenario == 'reset_slot') send({'evt': 'ready'});
      case 'dispose':
        send({'evt': 'closed'});
        inbox.close();
    }
  }

  await for (final raw in inbox) {
    if (raw is Map) await handle(raw);
  }
}

/// Fake batch VAD holding one unfinished phrase in its detector.
class _FakeVad implements BatchVad {
  final openSegment = <double>[0.1, 0.2, 0.3];
  bool resetCalled = false;

  @override
  void resetVad() {
    resetCalled = true;
    openSegment.clear();
  }
}

Uint8List _frame(int id) {
  // 3200 bytes is 100 ms of 16 kHz mono PCM16LE; the first byte is the marker.
  final pcm = Uint8List(3200);
  pcm[0] = id;
  return pcm;
}

void main() {
  Future<SherpaSttEngine> startEngine({
    String scenario = 'normal',
    SttModelMode mode = SttModelMode.batchVad,
    int maxQueuedChunks = 200,
    Duration finishTimeout = const Duration(seconds: 1),
  }) async {
    final engine = SherpaSttEngine(
      entryPoint: _protocolWorker,
      maxQueuedChunks: maxQueuedChunks,
      finishTimeout: finishTimeout,
    );
    addTearDown(engine.dispose);
    await engine.start(
      SttModelFiles(
        modelId: 'fake-protocol',
        encoder: '',
        decoder: '',
        tokens: '',
        vad: '',
        language: 'en',
        joiner: scenario,
        mode: mode,
      ),
      modelId: 'fake-protocol',
    );
    return engine;
  }

  test('finish with an empty queue and idle worker posts at once', () async {
    final engine = await startEngine();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final done = engine.events
        .firstWhere((event) => event is SttDoneEvent)
        .timeout(const Duration(seconds: 2));
    final watch = Stopwatch()..start();
    await engine.finish();
    watch.stop();
    await done;
    expect(watch.elapsed, lessThan(const Duration(milliseconds: 300)));
  });

  for (final mode in SttModelMode.values) {
    test(
      'a busy ${mode.name} worker receives the last queued frame before an immediate stop',
      () async {
        final engine = await startEngine(mode: mode);
        final finalEvent = engine.events
            .firstWhere((event) => event is SttFinalEvent)
            .timeout(const Duration(seconds: 2));
        final done = engine.events
            .firstWhere((event) => event is SttDoneEvent)
            .timeout(const Duration(seconds: 2));
        for (var id = 1; id <= 12; id++) {
          engine.acceptAudio(_frame(id));
        }
        await engine.finish();
        final finalText = (await finalEvent as SttFinalEvent).text;
        await done;
        expect(finalText, '1,2,3,4,5,6,7,8,9,10,11,12');
      },
    );
  }

  test('queue overflow keeps admitted frames in order then reports lost chunks',
      () async {
    final engine = await startEngine(maxQueuedChunks: 3);
    final finalEvent = engine.events
        .firstWhere((event) => event is SttFinalEvent)
        .timeout(const Duration(seconds: 2));
    final done = engine.events
        .firstWhere((event) => event is SttDoneEvent)
        .timeout(const Duration(seconds: 2));
    for (var id = 1; id <= 5; id++) {
      engine.acceptAudio(_frame(id));
    }
    await engine.finish();
    expect((await finalEvent as SttFinalEvent).text, '1,2,3,4');
    expect((await done as SttDoneEvent).droppedChunks, 1);
  });

  test('cancel while finish waits posts no finish, keeps no text and cleans next take',
      () async {
    final engine = await startEngine(scenario: 'cancel_before_finish');
    final events = <SttEvent>[];
    final sub = engine.events.listen(events.add);
    addTearDown(sub.cancel);
    engine.acceptAudio(_frame(1));
    engine.acceptAudio(_frame(2));
    final firstFinish = engine.finish();
    await Future<void>.delayed(const Duration(milliseconds: 15));
    await engine.cancel();
    await firstFinish;
    await engine.reset();

    final finalEvent = engine.events
        .firstWhere((event) => event is SttFinalEvent)
        .timeout(const Duration(seconds: 2));
    final done = engine.events
        .firstWhere((event) => event is SttDoneEvent)
        .timeout(const Duration(seconds: 2));
    engine.acceptAudio(_frame(9));
    await engine.finish();
    expect((await finalEvent as SttFinalEvent).text, '9');
    await done;
    expect(events.whereType<SttErrorEvent>(), isEmpty);
    expect(
      events.whereType<SttFinalEvent>().map((event) => event.text),
      ['9'],
    );
  });

  test('worker error while finish waits ends the wait with that error', () async {
    final engine = await startEngine(scenario: 'error_while_busy');
    final errorEvent = engine.events
        .firstWhere((event) => event is SttErrorEvent)
        .timeout(const Duration(seconds: 2));
    engine.acceptAudio(_frame(1));
    final finish = engine.finish();
    await expectLater(
      finish,
      throwsA(
        isA<SttException>().having((error) => error.code, 'code', 'decode_failed'),
      ),
    );
    final event = await errorEvent as SttErrorEvent;
    expect(event.error.message, 'fake worker error');
    // A finish that ended by error must never be parked warm for reuse.
    expect(engine.warmReusable, isFalse);
  });

  test('a stop after an audio error drains the remaining frames in order', () async {
    final engine = await startEngine(scenario: 'error_while_busy');
    final error = engine.events.firstWhere((event) => event is SttErrorEvent);
    engine.acceptAudio(_frame(1));
    engine.acceptAudio(_frame(2));
    await error.timeout(const Duration(seconds: 2));

    final finals = <SttFinalEvent>[];
    final sub = engine.events.listen((event) {
      if (event is SttFinalEvent) finals.add(event);
    });
    addTearDown(sub.cancel);
    engine.acceptAudio(_frame(3));
    await engine.finish();
    expect(finals.map((event) => event.text), ['2,3']);
  });

  test('dispose while finish waits ends the wait with an error and does not hang',
      () async {
    final engine = await startEngine();
    engine.acceptAudio(_frame(1));
    final finish = expectLater(
      engine.finish(),
      throwsA(
        isA<SttException>().having(
          (error) => error.code,
          'code',
          'worker_exited',
        ),
      ),
    );
    await engine.dispose();
    await finish;
  });

  test('a worker that never becomes idle bounds finish by the named duration',
      () async {
    expect(SherpaSttEngine.defaultFinishTimeout, const Duration(seconds: 300));
    final engine = await startEngine(
      scenario: 'never_idle',
      finishTimeout: const Duration(milliseconds: 250),
    );
    final events = <SttEvent>[];
    final sub = engine.events.listen(events.add);
    addTearDown(sub.cancel);
    engine.acceptAudio(_frame(1));
    engine.acceptAudio(_frame(2));
    final watch = Stopwatch()..start();
    // A timeout is a failed finish, not a silent success: it surfaces the
    // typed code and retires the engine instead of parking it warm.
    await expectLater(
      engine.finish(),
      throwsA(
        isA<SttException>().having(
          (error) => error.code,
          'code',
          'finish_timeout',
        ),
      ),
    );
    watch.stop();
    await Future<void>.delayed(Duration.zero);
    expect(watch.elapsed, greaterThanOrEqualTo(const Duration(milliseconds: 150)));
    expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
    expect(events.whereType<SttDoneEvent>(), isEmpty);
    expect(events.whereType<SttFinalEvent>(), isEmpty);
    expect(
      events.whereType<SttErrorEvent>().single.error.code,
      'finish_timeout',
    );
    expect(engine.warmReusable, isFalse);
  });

  test(
      'cancel during a posted long finish retires the engine and suppresses its late text',
      () async {
    final engine = await startEngine(
      scenario: 'slow_finish',
      finishTimeout: const Duration(seconds: 5),
    );
    final events = <SttEvent>[];
    final sub = engine.events.listen(events.add);
    addTearDown(sub.cancel);
    engine.acceptAudio(_frame(1));
    // Let the frame ack idle so finish posts to the worker at once.
    await Future<void>.delayed(const Duration(milliseconds: 120));
    final finish = engine.finish();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await engine.cancel();
    // The cancel settles the wait at once; it does not wait out the decode.
    await finish.timeout(const Duration(seconds: 1));
    expect(engine.warmReusable, isFalse);
    // The worker's late final/done arrive after the decode returns; the
    // cancelled engine must never publish them to a following take.
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(events.whereType<SttFinalEvent>(), isEmpty);
    expect(events.whereType<SttDoneEvent>(), isEmpty);
  });

  test('a healthy cancel before any finish keeps the engine warm-reusable',
      () async {
    final engine = await startEngine();
    engine.acceptAudio(_frame(1));
    await Future<void>.delayed(const Duration(milliseconds: 120));
    await engine.cancel();
    expect(engine.warmReusable, isTrue);
  });

  test('a worker crash during finish ends the wait and retires the engine',
      () async {
    final engine = await startEngine(scenario: 'crash_on_finish');
    engine.acceptAudio(_frame(1));
    await Future<void>.delayed(const Duration(milliseconds: 120));
    await expectLater(
      engine.finish(),
      throwsA(isA<SttException>()),
    );
    expect(engine.warmReusable, isFalse);
  });

  test(
      'trace audio(A0) cancel reset B1 B2 keeps only the new take answers',
      () async {
    final engine = await startEngine(scenario: 'trace');
    final events = <SttEvent>[];
    final sub = engine.events.listen(events.add);
    addTearDown(sub.cancel);

    engine.acceptAudio(_frame(1));
    engine.acceptAudio(_frame(2));
    final firstFinish = engine.finish();
    await Future<void>.delayed(const Duration(milliseconds: 15));
    await engine.cancel();
    await firstFinish;
    await engine.reset();

    engine.acceptAudio(_frame(3));
    engine.acceptAudio(_frame(4));
    await engine.finish().timeout(const Duration(seconds: 2));
    await Future<void>.delayed(const Duration(milliseconds: 50));

    // The worker answered in FIFO order: partial/idle for A0, idle for
    // cancel, idle for reset, then B's frames. Only B's answers carry the
    // present take; the old idle must not release B2 early.
    expect(
      events.whereType<SttPartialEvent>().map((event) => event.text),
      ['3', '4'],
    );
    expect(
      events.whereType<SttFinalEvent>().map((event) => event.text),
      ['3,4'],
    );
    expect(events.whereType<SttErrorEvent>(), isEmpty);
  });

  test(
    'reset idle does not grant a second audio slot before first audio idle',
    () async {
      final engine = await startEngine(
        scenario: 'reset_slot',
        maxQueuedChunks: 1,
      );
      final events = <SttEvent>[];
      final sub = engine.events.listen(events.add);
      addTearDown(sub.cancel);
      final resetArrived = engine.events.firstWhere(
        (event) => event is SttReadyEvent,
      );
      await engine.reset();
      engine.acceptAudio(_frame(1));
      engine.acceptAudio(_frame(2));
      await resetArrived.timeout(const Duration(seconds: 1));
      engine.acceptAudio(_frame(3));
      await engine.finish();

      expect(events.whereType<SttFinalEvent>().single.text, '1,2');
      expect(events.whereType<SttDoneEvent>().single.droppedChunks, 1);
    },
  );

  test('cancel B with frames open then take C publishes no word of B',
      () async {
    final engine = await startEngine(scenario: 'trace');
    final events = <SttEvent>[];
    final sub = engine.events.listen(events.add);
    addTearDown(sub.cancel);

    engine.acceptAudio(_frame(1));
    await Future<void>.delayed(const Duration(milliseconds: 15));
    await engine.cancel();
    await engine.reset();
    // B: frame 3 is posted, frame 4 queued engine-side, both still open
    // when B is cancelled.
    engine.acceptAudio(_frame(3));
    engine.acceptAudio(_frame(4));
    await engine.cancel();
    await engine.reset();

    engine.acceptAudio(_frame(9));
    await engine.finish().timeout(const Duration(seconds: 2));
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(
      events.whereType<SttPartialEvent>().map((event) => event.text),
      ['9'],
    );
    expect(
      events.whereType<SttFinalEvent>().map((event) => event.text),
      ['9'],
    );
    expect(events.whereType<SttErrorEvent>(), isEmpty);
  });

  test('batch VAD open segment is discarded at the take boundary', () async {
    final vad = _FakeVad();
    // An unfinished phrase is still inside the detector.
    expect(vad.openSegment, isNotEmpty);

    resetBatchVad(vad);

    expect(vad.resetCalled, isTrue);
    expect(vad.openSegment, isEmpty);
    resetBatchVad(null);
  });

  test('a second take right after gets none of the first take audio', () async {
    final engine = await startEngine();
    final firstFinal = engine.events
        .firstWhere((event) => event is SttFinalEvent)
        .timeout(const Duration(seconds: 2));
    final firstDone = engine.events
        .firstWhere((event) => event is SttDoneEvent)
        .timeout(const Duration(seconds: 2));
    engine.acceptAudio(_frame(1));
    engine.acceptAudio(_frame(2));
    await engine.finish();
    expect((await firstFinal as SttFinalEvent).text, '1,2');
    await firstDone;

    await engine.reset();
    final secondFinal = engine.events
        .firstWhere((event) => event is SttFinalEvent)
        .timeout(const Duration(seconds: 2));
    final secondDone = engine.events
        .firstWhere((event) => event is SttDoneEvent)
        .timeout(const Duration(seconds: 2));
    engine.acceptAudio(_frame(9));
    await engine.finish();
    expect((await secondFinal as SttFinalEvent).text, '9');
    await secondDone;
  });
}
