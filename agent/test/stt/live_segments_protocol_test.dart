import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:sanad_agent/infrastructure/stt/stt_engine.dart';
import 'package:sanad_agent/infrastructure/stt/stt_model_store.dart';
import 'package:sanad_agent/infrastructure/stt/stt_types.dart';
import 'package:test/test.dart';

/// Worker that emits a live segment final while more audio is still arriving,
/// then holds that decode for a moment exactly as a 24 s group decode does.
void _liveWorker(SendPort out) {
  _liveWorkerLoop(out);
}

Future<void> _liveWorkerLoop(SendPort out) async {
  final inbox = ReceivePort();
  out.send({'evt': 'port', 'port': inbox.sendPort});
  var take = 0;
  var takeCount = 0;
  var seq = 0;

  void send(Map<String, Object?> message) {
    message['take'] = take;
    out.send(message);
  }

  await for (final raw in inbox) {
    if (raw is! Map) continue;
    take = raw['take'] as int? ?? take;
    switch (raw['cmd']) {
      case 'init':
        send({
          'evt': 'ready',
          'modelId': raw['modelId'] as String? ?? 'fake',
          'loadMs': 1,
        });
        send({'evt': 'idle'});
      case 'audio':
        takeCount++;
        if (takeCount == 5) {
          // Simulates decoding a closed group while later audio waits.
          send({'evt': 'log', 'message': 'live decode started'});
          await Future<void>.delayed(const Duration(milliseconds: 100));
          send({
            'evt': 'final',
            'seq': seq++,
            'text': 'first',
            'audioMs': 24000,
            'decodeMs': 100,
          });
        } else {
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
        send({'evt': 'idle'});
      case 'finish':
        send({
          'evt': 'final',
          'seq': seq++,
          'text': 'rest:$takeCount',
          'audioMs': takeCount * 100,
          'decodeMs': 1,
        });
        send({'evt': 'done'});
        send({'evt': 'idle'});
      case 'cancel':
        takeCount = 0;
        send({'evt': 'idle'});
      case 'reset':
        takeCount = 0;
        send({'evt': 'idle'});
      case 'dispose':
        send({'evt': 'closed'});
        inbox.close();
    }
  }
}

Uint8List _frame(int id) {
  final pcm = Uint8List(3200);
  pcm[0] = id & 0xFF;
  return pcm;
}

void main() {
  test('a live final arrives while audio keeps coming and every frame still lands', () async {
    final engine = SherpaSttEngine(entryPoint: _liveWorker);
    addTearDown(engine.dispose);
    await engine.start(
      const SttModelFiles(
        modelId: 'fake-live',
        encoder: '',
        decoder: '',
        tokens: '',
        vad: '',
        language: 'ar',
      ),
      modelId: 'fake-live',
    );
    expect(engine.maxQueuedChunks, 200);

    final events = <SttEvent>[];
    final liveFinal = Completer<SttFinalEvent>();
    final done = Completer<SttDoneEvent>();
    final sub = engine.events.listen((event) {
      events.add(event);
      if (event is SttFinalEvent && !liveFinal.isCompleted) {
        liveFinal.complete(event);
      }
      if (event is SttDoneEvent && !done.isCompleted) done.complete(event);
    });
    addTearDown(sub.cancel);

    for (var id = 1; id <= 40; id++) {
      engine.acceptAudio(_frame(id));
    }
    // The live final must arrive before Stop is even posted.
    final first = await liveFinal.future.timeout(const Duration(seconds: 2));
    expect(first.seq, 0);
    expect(first.text, 'first');
    expect(done.isCompleted, isFalse);

    await engine.finish();
    final finished = await done.future.timeout(const Duration(seconds: 2));
    expect(finished.droppedChunks, 0);

    final finals = events.whereType<SttFinalEvent>().toList();
    expect(finals.map((event) => event.seq), [0, 1]);
    expect(finals.map((event) => event.text), ['first', 'rest:40']);
    expect(
      events.whereType<SttErrorEvent>(),
      isEmpty,
      reason: 'live segments never turn into a session failure',
    );
  });

  test('finish is posted only after every queued frame crossed the worker', () async {
    final engine = SherpaSttEngine(entryPoint: _liveWorker);
    addTearDown(engine.dispose);
    await engine.start(
      const SttModelFiles(
        modelId: 'fake-live-stop',
        encoder: '',
        decoder: '',
        tokens: '',
        vad: '',
        language: 'ar',
      ),
      modelId: 'fake-live-stop',
    );

    final done = engine.events
        .firstWhere((event) => event is SttDoneEvent)
        .timeout(const Duration(seconds: 2));
    for (var id = 1; id <= 12; id++) {
      engine.acceptAudio(_frame(id));
    }
    await engine.finish();
    await done;
    final finals = <SttFinalEvent>[];
    // Re-run a second take to observe the full delivered count.
    await engine.reset();
    final done2 = engine.events
        .firstWhere((event) => event is SttDoneEvent)
        .timeout(const Duration(seconds: 2));
    final sub = engine.events.listen((event) {
      if (event is SttFinalEvent) finals.add(event);
    });
    addTearDown(sub.cancel);
    for (var id = 1; id <= 7; id++) {
      engine.acceptAudio(_frame(id));
    }
    await engine.finish();
    await done2;
    expect(finals.last.text, endsWith('7'));
  });

  test('cancel while a live segment decodes ignores its late final', () async {
    final engine = SherpaSttEngine(entryPoint: _liveWorker);
    addTearDown(engine.dispose);
    await engine.start(
      const SttModelFiles(
        modelId: 'fake-live-cancel',
        encoder: '',
        decoder: '',
        tokens: '',
        vad: '',
        language: 'ar',
      ),
      modelId: 'fake-live-cancel',
    );
    final events = <SttEvent>[];
    final sub = engine.events.listen(events.add);
    addTearDown(sub.cancel);
    final decodeStarted = Completer<void>();
    Logger.root.level = Level.ALL;
    final logSub = Logger.root.onRecord.listen((record) {
      if (record.loggerName == 'SttEngine' &&
          record.message == 'live decode started' &&
          !decodeStarted.isCompleted) {
        decodeStarted.complete();
      }
    });
    addTearDown(logSub.cancel);

    // The fifth frame starts the held live decode (100 ms).
    for (var id = 1; id <= 5; id++) {
      engine.acceptAudio(_frame(id));
    }
    await decodeStarted.future.timeout(const Duration(seconds: 2));
    await engine.cancel();
    // Its late final arrives for the abandoned take and must be ignored.
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(events.whereType<SttFinalEvent>(), isEmpty);

    final done = engine.events
        .firstWhere((event) => event is SttDoneEvent)
        .timeout(const Duration(seconds: 2));
    engine.acceptAudio(_frame(9));
    await engine.finish();
    await done;
    expect(
      events.whereType<SttFinalEvent>().map((event) => event.text),
      ['rest:1'],
    );
    expect(events.whereType<SttErrorEvent>(), isEmpty);
  });

  test('stop delivers every live segment in order', () async {
    final engine = SherpaSttEngine(entryPoint: _liveWorker);
    addTearDown(engine.dispose);
    await engine.start(
      const SttModelFiles(
        modelId: 'fake-live-order',
        encoder: '',
        decoder: '',
        tokens: '',
        vad: '',
        language: 'ar',
      ),
      modelId: 'fake-live-order',
    );
    final events = <SttEvent>[];
    final sub = engine.events.listen(events.add);
    addTearDown(sub.cancel);
    final done = engine.events
        .firstWhere((event) => event is SttDoneEvent)
        .timeout(const Duration(seconds: 2));
    for (var id = 1; id <= 8; id++) {
      engine.acceptAudio(_frame(id));
    }
    await engine.finish();
    await done;
    final finals = events.whereType<SttFinalEvent>().toList();
    expect(finals.map((event) => event.seq), [0, 1]);
    expect(finals.map((event) => event.text), ['first', 'rest:8']);
    expect(events.whereType<SttErrorEvent>(), isEmpty);
  });
}
