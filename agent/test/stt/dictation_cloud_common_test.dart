import 'dart:async';
import 'dart:typed_data';

import 'package:sanad_agent/infrastructure/stt/dictation_cloud.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_pcm_segment.dart';
import 'package:sanad_agent/infrastructure/stt/stt_model_store.dart';
import 'package:sanad_agent/infrastructure/stt/stt_types.dart';
import 'package:test/test.dart';

/// Minimal wire a cloud recognizer sits on: it proves the shared lifecycle
/// (ready replay, drain, cancel, failure) without any network.
class _FakeCloudEngine extends CloudTranscriptionEngine {
  _FakeCloudEngine({super.modelId = 'cloud:fake:model', super.language = 'ar'});

  final received = <int>[];
  final closed = <int>[];
  final eventsSeen = <SttEvent>[];
  SttException? failureOnDrain;
  Completer<void>? drainGate;
  bool opened = false;

  @override
  Future<void> open() async {
    opened = true;
  }

  @override
  void onAudio(Uint8List pcm16) {
    received.add(pcm16.length);
  }

  @override
  Future<void> drain() async {
    closed.add(1);
    final gate = drainGate;
    if (gate != null) await gate.future;
    final failure = failureOnDrain;
    if (failure != null) throw failure;
    emitFinal(text: ' hello ', audioMs: 640, decodeMs: 12);
  }
}

void main() {
  group('whole-take segmenter', () {
    test('one open take closes as one segment at finish', () {
      final segmenter = WholeTakeSegmenter(maxSegmentBytes: 32000);
      expect(
        segmenter.accept(Uint8List.fromList(List.filled(160, 1))),
        isEmpty,
      );
      expect(
        segmenter.accept(Uint8List.fromList(List.filled(160, 2))),
        isEmpty,
      );
      final segments = segmenter.finish();
      expect(segments, hasLength(1));
      expect(segments.single.bytes, 320);
      expect(segments.single.audioMs, 10);
      expect(segmenter.finish(), isEmpty);
    });

    test('a take over the limit is cut only at the limit', () {
      final segmenter = WholeTakeSegmenter(maxSegmentBytes: 320);
      segmenter.accept(Uint8List.fromList(List.filled(700, 7)));
      final segments = segmenter.finish();
      expect(segments.map((s) => s.bytes).toList(), [320, 320, 60]);
    });

    test('an empty take closes nothing', () {
      expect(WholeTakeSegmenter(maxSegmentBytes: 320).finish(), isEmpty);
    });
  });

  group('cloud engine common lifecycle', () {
    test('start publishes a replayable ready and sends nothing', () async {
      final engine = _FakeCloudEngine();
      await engine.start(_files(), modelId: engine.modelId);
      expect(engine.opened, isTrue);
      expect(engine.ready?.modelId, 'cloud:fake:model');
      expect(engine.ready?.loadMs, 0);
      expect(engine.closed, isEmpty);
      expect(engine.received, isEmpty);
    });

    test('finish drains once, emits finals then done', () async {
      final engine = _FakeCloudEngine();
      final events = <SttEvent>[];
      engine.events.listen(events.add);
      await engine.start(_files(), modelId: engine.modelId);
      engine.acceptAudio(Uint8List(32));
      await engine.finish();
      await pumpEventQueue();
      expect(engine.received, [32]);
      expect(engine.closed, hasLength(1));
      expect(events.whereType<SttFinalEvent>().single.text, 'hello');
      expect(events.whereType<SttFinalEvent>().single.seq, 1);
      expect(events.whereType<SttDoneEvent>(), hasLength(1));
    });

    test('a typed failure is published and stops the take', () async {
      final engine = _FakeCloudEngine()
        ..failureOnDrain = CloudDictationFailure.authRefused();
      final events = <SttEvent>[];
      engine.events.listen(events.add);
      await engine.start(_files(), modelId: engine.modelId);
      engine.acceptAudio(Uint8List(32));
      await engine.finish();
      engine.acceptAudio(Uint8List(32));
      await pumpEventQueue();
      expect(events.whereType<SttFinalEvent>(), isEmpty);
      expect(events.whereType<SttDoneEvent>(), isEmpty);
      final failure = events.whereType<SttErrorEvent>().single;
      expect(failure.error.code, 'auth_refused');
      expect(
        failure.terminal,
        isTrue,
        reason: 'a cloud error that ends the take is terminal',
      );
      expect(engine.received, [32]);
    });

    test('cancel drops the take and publishes nothing', () async {
      final engine = _FakeCloudEngine()..drainGate = Completer<void>();
      final events = <SttEvent>[];
      engine.events.listen(events.add);
      await engine.start(_files(), modelId: engine.modelId);
      final finishing = engine.finish();
      await pumpEventQueue();
      await engine.cancel();
      await finishing;
      engine.drainGate!.complete();
      await pumpEventQueue();
      expect(events.whereType<SttFinalEvent>(), isEmpty);
      expect(events.whereType<SttDoneEvent>(), isEmpty);
      await engine.dispose();
      expect(engine.events, emitsDone);
    });
  });
}

SttModelFiles _files() =>
    cloudModelFiles(modelId: 'cloud:fake:model', language: 'ar');
