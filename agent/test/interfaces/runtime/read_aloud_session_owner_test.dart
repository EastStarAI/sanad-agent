/// Task 1348: request order, sequence, the single end, cancel and error codes
/// of the read-aloud session owner, against a fake engine.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:sanad_agent/infrastructure/tts/tts_engine.dart';
import 'package:sanad_agent/interfaces/runtime/read_aloud_session_owner.dart';
import 'package:test/test.dart';

import '../../tts/support/fake_tts_engine.dart';

void main() {
  late FakeTtsEngine engine;
  late ReadAloudSessionOwner owner;
  late List<({Object client, String event, Map<String, dynamic> payload})> sent;

  setUp(() {
    engine = FakeTtsEngine();
    owner = ReadAloudSessionOwner(engine: () => engine);
    sent = [];
  });

  void speak(
    String requestId, {
    Object client = 'a',
    String text = 'sentence',
    TtsVoice? voice = TtsVoice.female,
  }) => owner.speak(
    client: client,
    requestId: requestId,
    text: text,
    voice: voice,
    emit: (event, payload) async =>
        sent.add((client: client, event: event, payload: payload)),
  );

  /// Lets stream events and the zero-delay sound flush run.
  Future<void> settle() async {
    for (var turn = 0; turn < 5; turn++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  /// `request event detail` for every sent event.
  List<String> log() => [
    for (final entry in sent)
      '${entry.payload['request_id']} ${entry.event.split('.').last} '
          '${entry.payload['seq'] ?? entry.payload['cancelled'] ?? entry.payload['code']}',
  ];

  test(
    'two sentences are answered in order, each with its own sequence and one end',
    () async {
      speak('one', text: 'first', voice: TtsVoice.male);
      speak('two', text: 'second');
      speak('one', text: 'a redelivered command');
      await settle();
      expect(engine.spoken.map((u) => u.text), ['first']);
      expect(engine.spoken.single.voice, TtsVoice.male);

      engine.spoken[0].sound.add(Uint8List.fromList([1, 2]));
      await settle();
      engine.spoken[0].sound.add(Uint8List.fromList([3, 4]));
      await engine.spoken[0].sound.close();
      await settle();
      expect(engine.spoken.map((u) => u.text), ['first', 'second']);
      engine.spoken[1].sound.add(Uint8List.fromList([5, 6]));
      await engine.spoken[1].sound.close();
      await settle();

      expect(log(), [
        'one audio 0',
        'one audio 1',
        'one done false',
        'two audio 0',
        'two done false',
      ]);
      expect(sent.first.payload, {
        'request_id': 'one',
        'seq': 0,
        'sample_rate': 24000,
        'pcm': base64Encode([1, 2]),
      });
      expect(engine.cancelled, isEmpty);
    },
  );

  test(
    'small chunks travel together and a large one is cut at 64 KiB of base64',
    () async {
      final sound = Uint8List.fromList(
        List.generate(kReadAloudMaxPcmBytes + 10, (i) => i % 251),
      );
      speak('one');
      engine.spoken.single.sound
        ..add(Uint8List.sublistView(sound, 0, 4))
        ..add(Uint8List.sublistView(sound, 4));
      await engine.spoken.single.sound.close();
      await settle();

      expect(log(), ['one audio 0', 'one audio 1', 'one done false']);
      final pieces = [
        for (final entry in sent)
          if (entry.payload['pcm'] case final String pcm) pcm,
      ];
      expect(pieces.first.length, 64 * 1024);
      expect(pieces.expand(base64Decode), sound);
    },
  );

  test(
    'a cancel in the middle ends the request once and frees the next one',
    () async {
      speak('one');
      speak('two');
      engine.spoken[0].sound.add(Uint8List(2));
      await settle();
      owner.cancel(client: 'a', requestId: 'one');
      engine.spoken[0].sound.add(Uint8List(2));
      owner.cancel(client: 'a', requestId: 'one');
      await settle();

      expect(log(), ['one audio 0', 'one done true']);
      expect(engine.cancelled, [engine.spoken[0].id]);
      expect(engine.spoken[0].sound.hasListener, isFalse);
      expect(engine.spoken, hasLength(2));
    },
  );

  test('a cancel before the start never reaches the engine', () async {
    speak('one');
    speak('two');
    owner.cancel(client: 'b', requestId: 'two');
    expect(log(), isEmpty, reason: 'another client cannot cancel it');
    owner.cancel(client: 'a', requestId: 'two');
    expect(log(), ['two done true']);

    await engine.spoken[0].sound.close();
    await settle();
    expect(engine.spoken, hasLength(1));
    expect(log(), ['two done true', 'one done false']);
  });

  test(
    'a client that left loses its requests and the other one continues',
    () async {
      speak('one');
      speak('two');
      speak('one', client: 'b', text: 'of b');
      await settle();
      owner.cancelClients((client) => client == 'a', answer: false);
      await settle();
      await engine.spoken.last.sound.close();
      await settle();

      expect(engine.spoken.map((u) => u.text), ['sentence', 'of b']);
      expect(engine.cancelled, [engine.spoken[0].id]);
      expect(sent.map((entry) => entry.client), ['b']);
      expect(log(), ['one done false']);
    },
  );

  for (final (engineError, code) in <(Object, String)>[
    (const TtsException('not_installed', ''), 'not_installed'),
    (const TtsException('nothing_to_pronounce', ''), 'unsupported_language'),
    (const TtsException('unsupported_language', ''), 'unsupported_language'),
    (const TtsException('helper_crashed', ''), 'failed'),
    (StateError('unexpected'), 'failed'),
  ]) {
    test('engine error $engineError is reported as $code', () async {
      speak('one');
      speak('two');
      engine.spoken[0].sound.addError(engineError);
      await settle();

      expect(log(), ['one error $code']);
      expect(engine.spoken, hasLength(2), reason: 'the queue goes on');
    });
  }

  test('helper error strings never enter logs', () async {
    final records = <LogRecord>[];
    final subscription = Logger.root.onRecord.listen(records.add);
    addTearDown(subscription.cancel);
    speak('one', text: 'private sentence');
    engine.spoken.single.sound.addError(
      const TtsException('private sentence', 'private sentence'),
    );
    await settle();

    expect(log(), ['one error failed']);
    expect(
      records.where(
        (record) =>
            '${record.message} ${record.error}'.contains('private sentence'),
      ),
      isEmpty,
    );
  });

  test('an engine that cannot be built fails the request only', () async {
    owner = ReadAloudSessionOwner(engine: () => throw StateError('config'));
    speak('one');
    await settle();
    expect(log(), ['one error failed']);
  });

  test('one client cannot fill the queue or retain cancelled slots', () async {
    speak('active');
    speak('queued-1');
    speak('queued-2');
    speak('queued-3');
    speak('overflow');
    expect(log(), ['overflow error failed']);

    owner.cancel(client: 'a', requestId: 'queued-1');
    speak('other', client: 'b', text: 'from b');
    speak('replacement');
    expect(log(), ['overflow error failed', 'queued-1 done true']);

    for (var i = 0; i < 3; i++) {
      await engine.spoken[i].sound.close();
      await settle();
    }
    expect(engine.spoken[3].text, 'from b');
    await engine.spoken[3].sound.close();
    await settle();
    expect(engine.spoken, hasLength(5));
    await engine.spoken[4].sound.close();
  });

  test(
    'too long, empty or voiceless requests fail without the engine',
    () async {
      speak('long', text: 'x' * (kReadAloudMaxTextLength + 1));
      speak('empty', text: ' ');
      speak('voice', voice: null);
      speak('longest', text: 'x' * kReadAloudMaxTextLength);
      await settle();

      expect(log(), [
        'long error failed',
        'empty error failed',
        'voice error failed',
      ]);
      expect(engine.spoken, hasLength(1));
    },
  );
}
