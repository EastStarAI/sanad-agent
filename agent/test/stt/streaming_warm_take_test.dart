import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:sanad_stt_sherpa/sanad_stt_sherpa.dart';
import 'package:test/test.dart';

const _modelId = 'en-streaming-zipformer-kroko-2025-08-06';
const _fixtureRelativePath =
    'client/test/fixtures/dictation/en_streaming_quick_brown_fox.pcm';
const _expectedFullTake = 'The quick brown fox jumps over the lazy dog.';
const _chunkBytes = 3200; // 100 ms of 16 kHz mono PCM16.

void main() {
  test('warm streaming takes keep only their own audio and the final word', () async {
    if (!sherpaEngineAvailable) {
      markTestSkipped('this build links the whisper-only engine stand-in');
      return;
    }
    final modelDir = _installedStreamingModelDirectory();
    if (modelDir == null) {
      markTestSkipped(
        'the kroko streaming model is not installed under Test Home 3',
      );
      return;
    }
    final nativeDir = sherpaNativeSourceDirectory();
    if (nativeDir == null) {
      markTestSkipped('the sherpa native library is not resolvable in this run');
      return;
    }
    final fixture = await _fixtureFile();
    if (!fixture.existsSync()) {
      fail('missing committed dictation fixture: ${fixture.path}');
    }
    final pcm = fixture.readAsBytesSync();

    final worker = await _Worker.start(
      modelDir: modelDir,
      nativeDir: nativeDir,
    );
    addTearDown(worker.dispose);

    // Take 1: a complete take; finish must decode the whole final word.
    await worker.feed(pcm);
    final first = await worker.finish();

    // Take 2: a warm reset before the next take; no previous audio may leak.
    await worker.reset();
    await worker.feed(pcm);
    final second = await worker.finish();

    // Take 3: cut in the middle; its partial take still must not prefix take 4.
    await worker.feed(pcm.sublist(0, pcm.length ~/ 2));
    final cut = await worker.finish();

    // Take 4: cancelled in the middle; it must publish no transcript.
    await worker.feed(pcm.sublist(0, pcm.length ~/ 2));
    final cancelled = await worker.cancel();

    // Take 5: a full take after the reset that follows cancellation.
    await worker.reset();
    await worker.feed(pcm);
    final third = await worker.finish();

    // ignore: avoid_print
    print('full take 1: $first');
    // ignore: avoid_print
    print('full take 2: $second');
    // ignore: avoid_print
    print('cut in middle: $cut');
    // ignore: avoid_print
    print('cancelled finals: $cancelled');
    // ignore: avoid_print
    print('full take 5: $third');

    for (final text in [first, second, third]) {
      expect(text, _expectedFullTake);
    }
    expect(cut, isNotEmpty);
    expect(cut, startsWith('The quick brown fox'));
    expect(cut, isNot(contains('lazy')));
    expect(cut, isNot(contains('dog')));
    expect(cancelled, isEmpty);
  }, timeout: const Timeout(Duration(minutes: 2)));
}

Future<File> _fixtureFile() async {
  final candidates = <String>['../$_fixtureRelativePath'];
  try {
    final uri = await Isolate.resolvePackageUri(
      Uri.parse('package:sanad_stt_sherpa/sanad_stt_sherpa.dart'),
    );
    if (uri != null && uri.scheme == 'file') {
      // The package sits at <repo>/agent/packages/stt_sherpa/lib/.
      final packageFile = File(uri.toFilePath());
      final repoRoot = packageFile.parent.parent.parent.parent.parent;
      candidates.insert(
        0,
        '${repoRoot.path}/$_fixtureRelativePath',
      );
    }
  } on Object {
    // Fall back to the package working directory.
  }
  for (final path in candidates) {
    final file = File(path);
    if (file.existsSync()) return file;
  }
  return File(candidates.first);
}

String? _installedStreamingModelDirectory() {
  final override = Platform.environment['SANAD_STT_STREAMING_MODEL_DIR']?.trim();
  final home = Platform.environment['HOME'];
  final candidates = <String>[
    if (override != null && override.isNotEmpty) override,
    if (home != null && home.isNotEmpty)
      '$home/.sanad-test-3/models/stt/$_modelId',
  ];
  for (final dir in candidates) {
    final complete = ['encoder.onnx', 'decoder.onnx', 'joiner.onnx', 'tokens.txt']
        .every((name) => File('$dir/$name').existsSync());
    if (complete) return dir;
  }
  return null;
}

class _Worker {
  _Worker._(this._inbox, this._isolate, this._outbox, this._events);

  final SendPort _inbox;
  final Isolate _isolate;
  final ReceivePort _outbox;
  final StreamController<Map<String, dynamic>> _events;

  static Future<_Worker> start({
    required String modelDir,
    required String nativeDir,
  }) async {
    final outbox = ReceivePort();
    final events = StreamController<Map<String, dynamic>>.broadcast();
    final portFuture = Completer<SendPort>();
    final locals = <Map<String, dynamic>>[];
    outbox.listen((message) {
      if (message is! Map) return;
      final event = Map<String, dynamic>.from(message);
      if (event['evt'] == 'port') {
        final port = event['port'] as SendPort;
        if (!portFuture.isCompleted) portFuture.complete(port);
        return;
      }
      events.add(event);
    });
    final isolate = await Isolate.spawn(
      sherpaWorkerEntry,
      outbox.sendPort,
      debugName: 'test-streaming-warm-worker',
    );
    final inbox = await portFuture.future.timeout(const Duration(seconds: 30));
    final worker = _Worker._(inbox, isolate, outbox, events);
    // Keep every event for per-take final collection.
    events.stream.listen(locals.add);
    final ready = worker._nextWhere((e) => e['evt'] == 'ready');
    final readyIdle = worker._nextWhere((e) => e['evt'] == 'idle');
    inbox.send({
      'cmd': 'init',
      'modelId': _modelId,
      'mode': 'streaming',
      'encoder': '$modelDir/encoder.onnx',
      'decoder': '$modelDir/decoder.onnx',
      'joiner': '$modelDir/joiner.onnx',
      'tokens': '$modelDir/tokens.txt',
      'vad': '',
      'model': '',
      'language': 'en',
      'threads': 2,
      'streamingModelType': 'zipformer2',
      'sherpaNativeDir': nativeDir,
    });
    await ready.timeout(const Duration(seconds: 60));
    await readyIdle;
    worker._recorded = locals;
    return worker;
  }

  List<Map<String, dynamic>> _recorded = const [];

  Future<Map<String, dynamic>> _nextWhere(
    bool Function(Map<String, dynamic>) test,
  ) => _events.stream.firstWhere(test);

  Future<void> feed(Uint8List pcm) async {
    for (var offset = 0; offset < pcm.length; offset += _chunkBytes) {
      final end = (offset + _chunkBytes < pcm.length)
          ? offset + _chunkBytes
          : pcm.length;
      final idle = _nextWhere((e) => e['evt'] == 'idle');
      _inbox.send({
        'cmd': 'audio',
        'pcm': Uint8List.fromList(pcm.sublist(offset, end)),
      });
      await idle.timeout(const Duration(seconds: 30));
    }
  }

  Future<String> finish() async {
    final start = _recorded.length;
    final done = _nextWhere((e) => e['evt'] == 'done');
    final idle = _nextWhere((e) => e['evt'] == 'idle');
    _inbox.send({'cmd': 'finish'});
    await done.timeout(const Duration(seconds: 60));
    await idle.timeout(const Duration(seconds: 30));
    return _finalsSince(start).join(' ');
  }

  Future<void> reset() async {
    final idle = _nextWhere((e) => e['evt'] == 'idle');
    _inbox.send({'cmd': 'reset'});
    await idle.timeout(const Duration(seconds: 30));
  }

  Future<List<String>> cancel() async {
    final start = _recorded.length;
    final idle = _nextWhere((e) => e['evt'] == 'idle');
    _inbox.send({'cmd': 'cancel'});
    await idle.timeout(const Duration(seconds: 30));
    await Future<void>.delayed(Duration.zero);
    return _finalsSince(start);
  }

  List<String> _finalsSince(int start) => [
    for (final event in _recorded.skip(start))
      if (event['evt'] == 'final') (event['text'] as String? ?? ''),
  ];

  Future<void> dispose() async {
    final closed = _nextWhere((e) => e['evt'] == 'closed');
    _inbox.send({'cmd': 'dispose'});
    await closed.timeout(const Duration(seconds: 10));
    _isolate.kill(priority: Isolate.immediate);
    await _events.close();
    _outbox.close();
  }
}
