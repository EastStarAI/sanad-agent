/// Task 1398: one press is at most one paid request. A stop before the
/// provider starts, after the first sound, or during the save keeps nothing;
/// a complete sample is kept once and the second hearing makes no request.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:sanad_agent/infrastructure/tts/read_aloud_sample_cache.dart';
import 'package:sanad_agent/infrastructure/tts/tts_engine.dart';
import 'package:sanad_agent/interfaces/runtime/read_aloud_session_owner.dart';
import 'package:test/test.dart';

import 'support/fake_tts_engine.dart';

void main() {
  late Directory home;
  late ReadAloudSampleCache cache;
  late FakeTtsEngine inner;

  const key = 'k1';

  setUp(() {
    home = Directory.systemTemp.createTempSync('read_aloud_sample_');
    cache = ReadAloudSampleCache(sanadHome: home.path);
    inner = FakeTtsEngine();
  });

  tearDown(() => home.deleteSync(recursive: true));

  CachedReadAloudSampleEngine wrapper(FakeTtsEngine engine) =>
      CachedReadAloudSampleEngine(inner: engine, cache: cache, key: key);

  /// Lets stream events and file work run.
  Future<void> settle() async {
    for (var turn = 0; turn < 10; turn++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  /// Waits until [test] holds: the state it needs, never a counted sleep.
  Future<void> waited(bool Function() test) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (!test()) {
      if (DateTime.now().isAfter(deadline)) fail('condition never held');
      await Future<void>.delayed(Duration.zero);
    }
  }

  Future<FakeUtterance> waitedSpoken(FakeTtsEngine engine) async {
    await waited(() => engine.spoken.isNotEmpty);
    return engine.spoken.single;
  }

  List<FileSystemEntity> keptFiles() {
    final folder = Directory(cache.root);
    return folder.existsSync() ? folder.listSync() : const [];
  }

  /// Speaks through [engine], feeds [bytes] once it starts, ends cleanly.
  Future<List<Uint8List>> completeSample(
    CachedReadAloudSampleEngine engine,
    FakeTtsEngine fake, {
    List<int> bytes = const [1, 2, 3, 4],
    String id = 'u1',
  }) async {
    final heard = engine.speak('sentence', id: id).toList();
    (await waitedSpoken(fake)).sound.add(Uint8List.fromList(bytes));
    await settle();
    await fake.spoken.single.sound.close();
    return heard;
  }

  test('a stop before the provider starts makes no request', () async {
    final engine = wrapper(inner);
    final heard = engine.speak('sentence', id: 'u1').toList();
    // The stop lands while the disk lookup is still pending.
    await engine.cancel('u1');
    expect(await heard, isEmpty);
    expect(inner.spoken, isEmpty);
  });

  test('a stop after the first sound keeps nothing', () async {
    final engine = wrapper(inner);
    final heard = engine.speak('sentence', id: 'u1').toList();
    final utterance = await waitedSpoken(inner);
    utterance.sound.add(Uint8List.fromList([1, 2]));
    await settle();
    await engine.cancel('u1');
    await utterance.sound.close();
    await heard;
    expect(inner.cancelled, contains('u1'));
    expect(await cache.read(key), isNull);
    expect(keptFiles(), isEmpty);
  });

  test(
    'a cancel during the save keeps nothing and leaves no staging',
    () async {
      final staged = File('${cache.pathFor(key)}.tmp.$pid');
      var stopped = false;
      await cache.write(
        key,
        Uint8List.fromList([1, 2]),
        isCancelled: () => stopped = staged.existsSync(),
      );
      expect(stopped, isTrue, reason: 'the stop sees the staged write');
      expect(await cache.read(key), isNull);
      expect(keptFiles(), isEmpty);
    },
  );

  test('a cut answer is not kept', () async {
    final heard = wrapper(inner).speak('sentence', id: 'u1').toList();
    final utterance = await waitedSpoken(inner);
    utterance.sound.add(Uint8List.fromList([1, 2]));
    utterance.sound.addError(const TtsException('failed', 'cut'));
    await expectLater(heard, throwsA(isA<TtsException>()));
    expect(await cache.read(key), isNull);
    expect(keptFiles(), isEmpty);
  });

  test('a complete sample is kept and heard again without a request', () async {
    final first = await completeSample(wrapper(inner), inner);
    expect(first.expand((chunk) => chunk), [1, 2, 3, 4]);
    expect(await cache.read(key), [1, 2, 3, 4]);

    final again = FakeTtsEngine();
    final heard = await wrapper(again).speak('sentence', id: 'u2').toList();
    expect(heard.expand((chunk) => chunk), [1, 2, 3, 4]);
    expect(again.spoken, isEmpty, reason: 'the second hearing is free');
  });

  test('two presses at once cost one request and both are answered', () async {
    final owner = ReadAloudSessionOwner(engine: () => inner);
    final sent = <String>[];
    void press(String requestId) => owner.speak(
      client: 'a',
      requestId: requestId,
      text: 'sentence',
      voice: TtsVoice.male,
      sample: true,
      prepare: (_) => wrapper(inner),
      emit: (event, payload) async => sent.add(
        '$requestId ${event.split('.').last} ${payload['cancelled']}',
      ),
    );
    press('one');
    press('two');
    final utterance = await waitedSpoken(inner);
    utterance.sound.add(Uint8List.fromList([1, 2]));
    await utterance.sound.close();
    await waited(() => sent.length >= 4);

    expect(inner.spoken, hasLength(1));
    expect(sent, containsAll(['one done false', 'two done false']));
    expect(await cache.read(key), [1, 2]);
  });

  test('odd bytes are not a complete sample', () async {
    await cache.write(key, Uint8List.fromList([1, 2, 3]));
    expect(await cache.read(key), isNull);
  });

  test('names that differ only in punctuation never collide', () async {
    final one = ReadAloudSampleCache.keyFor(
      templateId: 'a/b',
      model: 'm',
      voiceId: 'v',
      language: 'ar',
    );
    final two = ReadAloudSampleCache.keyFor(
      templateId: 'a_b',
      model: 'm',
      voiceId: 'v',
      language: 'ar',
    );
    expect(cache.pathFor(one), isNot(cache.pathFor(two)));
    await cache.write(one, Uint8List.fromList([1, 2]));
    await cache.write(two, Uint8List.fromList([3, 4]));
    expect(await cache.read(one), [1, 2]);
    expect(await cache.read(two), [3, 4]);
  });

  test('the first cache hit after restart cleans abandoned staging', () async {
    await cache.write(key, Uint8List.fromList([1, 2]));
    final abandoned = File('${cache.pathFor(key)}.tmp.123');
    final unrelated = File('${cache.root}/notes.tmp.123');
    await abandoned.writeAsBytes([3, 4]);
    await unrelated.writeAsBytes([5, 6]);
    final reopened = ReadAloudSampleCache(sanadHome: cache.sanadHome);

    expect(await reopened.read(key), [1, 2]);
    expect(await abandoned.exists(), isFalse);
    expect(await unrelated.exists(), isTrue);
  });

  test('delimiters in tuple fields cannot alias a sample key', () {
    String keyFor(String model, String voice) => ReadAloudSampleCache.keyFor(
      templateId: 'template',
      model: model,
      voiceId: voice,
      language: 'en',
    );
    expect(
      cache.pathFor(keyFor('m|one', 'v')),
      isNot(cache.pathFor(keyFor('m', 'one|v'))),
    );
  });

  test('the oldest sample goes first when the folder is full', () async {
    final megabyte = Uint8List(1024 * 1024);
    for (var i = 0; i < 3; i++) {
      await cache.write('k$i', megabyte);
      await File(
        cache.pathFor('k$i'),
      ).setLastModified(DateTime.utc(2027, 1, i + 1));
    }
    expect(await cache.read('k0'), isNull, reason: 'the oldest is removed');
    expect(await cache.read('k2'), isNotNull);
  });
}
