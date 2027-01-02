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
    String? reading,
    int? seq,
    bool sample = false,
  }) => owner.speak(
    client: client,
    requestId: requestId,
    readingId: reading,
    seq: seq,
    text: text,
    voice: voice,
    sample: sample,
    emit: (event, payload) async =>
        sent.add((client: client, event: event, payload: payload)),
  );

  void cancel(
    String requestId, {
    Object client = 'a',
    String? reading,
    int? seq,
  }) => owner.cancel(
    client: client,
    requestId: requestId,
    readingId: reading,
    seq: seq,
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
    (const TtsException('terms_required', ''), 'terms_required'),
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

  test(
    'a provider refusal logs one warning with its cause and no generic line',
    () async {
      final records = <LogRecord>[];
      final subscription = Logger.root.onRecord.listen(records.add);
      addTearDown(subscription.cancel);
      speak('one', text: 'private sentence');
      engine.spoken.single.sound.addError(
        const TtsException(
          'terms_required',
          'accept at https://example.test/x',
          providerTemplate: 'groq',
          httpStatus: 400,
          providerCode: 'model_terms_required',
        ),
      );
      await settle();

      expect(log(), ['one error terms_required']);
      final warnings = records
          .where((record) => record.level >= Level.WARNING)
          .toList();
      expect(warnings, hasLength(1));
      expect(warnings.single.message, contains('groq'));
      expect(warnings.single.message, contains('400'));
      expect(warnings.single.message, contains('model_terms_required'));
      expect(warnings.single.message, isNot(contains('Read aloud failed')));
      final joined = records.map((record) => record.message).join('\n');
      expect(joined, isNot(contains('private sentence')));
      expect(joined, isNot(contains('example.test')));
    },
  );

  test('an unsafe provider code never enters the log', () async {
    final records = <LogRecord>[];
    final subscription = Logger.root.onRecord.listen(records.add);
    addTearDown(subscription.cancel);
    speak('one');
    engine.spoken.single.sound.addError(
      const TtsException(
        'failed',
        'voice request failed (HTTP 400)',
        providerTemplate: 'groq',
        httpStatus: 400,
        providerCode: 'Bad Code https://example.test/key',
      ),
    );
    await settle();

    expect(log(), ['one error failed']);
    final warnings = records
        .where((record) => record.level >= Level.WARNING)
        .toList();
    expect(warnings, hasLength(1));
    expect(warnings.single.message, contains('groq'));
    expect(warnings.single.message, contains('400'));
    expect(warnings.single.message, isNot(contains('example.test')));
    expect(warnings.single.message, isNot(contains('Bad Code')));
    expect(warnings.single.message, isNot(contains('Read aloud failed')));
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

  group('ordered commands (reading_id and seq)', () {
    test('a cancel before its speak ends it once and nothing sounds', () async {
      cancel('one', reading: 'r', seq: 2);
      speak('one', reading: 'r', seq: 1);
      await settle();

      expect(engine.spoken, isEmpty);
      expect(log(), ['one done true']);
    });

    test(
      'repeated and late numbers never start or cancel the newer request',
      () async {
        speak('one', reading: 'r', seq: 1);
        speak('one', reading: 'r', seq: 1, text: 'redelivered');
        await settle();
        expect(engine.spoken.map((u) => u.text), ['sentence']);
        expect(log(), isEmpty, reason: 'a redelivered live command is ignored');

        speak('two', reading: 'r', seq: 2, text: 'second');
        speak('late', reading: 'r', seq: 1);
        cancel('two', reading: 'r', seq: 1);
        cancel('one', reading: 'r', seq: 1);
        await settle();

        expect(
          engine.cancelled,
          isEmpty,
          reason: 'stale cancels cannot end a newer request',
        );
        expect(log(), ['late done true']);
        expect(engine.spoken.map((u) => u.text), ['sentence']);
        expect(engine.spoken, hasLength(1), reason: 'two waits behind one');

        // The real cancel carries the next number and ends the live request.
        cancel('one', reading: 'r', seq: 3);
        await settle();
        expect(log(), ['late done true', 'one done true']);
        expect(engine.spoken.map((u) => u.text), ['sentence', 'second']);
        await engine.spoken.last.sound.close();
        await settle();
      },
    );

    test('two phones keep their own numbers and cancelled memory', () async {
      speak('one', client: 'a', reading: 'r', seq: 1, text: 'of a');
      cancel('one', client: 'b', reading: 'r', seq: 1);
      speak('one', client: 'b', reading: 'r', seq: 1, text: 'of b');
      speak('two', client: 'b', reading: 'r', seq: 2, text: 'second of b');
      await settle();

      expect(
        sent.where((entry) => entry.client == 'b').map((entry) => entry.event),
        ['read_aloud.done'],
      );
      expect(sent.first.client, 'b');
      expect(engine.spoken.map((u) => u.text), ['of a']);
      expect(engine.cancelled, isEmpty, reason: 'b cannot cancel a');

      await engine.spoken[0].sound.close();
      await settle();
      expect(engine.spoken.map((u) => u.text), ['of a', 'second of b']);
      await engine.spoken[1].sound.close();
    });

    test('an old Client without reading id or number works as today', () async {
      speak('one', reading: 'r', seq: 5);
      speak('two', text: 'no numbers');
      speak('three', reading: 'r', seq: 1);
      await settle();

      expect(log(), ['three done true']);
      expect(engine.spoken.map((u) => u.text), ['sentence']);
      await engine.spoken.single.sound.close();
      await settle();
      expect(engine.spoken.map((u) => u.text), ['sentence', 'no numbers']);
      owner.cancel(client: 'a', requestId: 'unknown');
      expect(log(), [
        'three done true',
        'one done false',
      ], reason: 'an unknown legacy cancel stays silent');
      await engine.spoken.last.sound.close();
    });

    test('the cancelled memory is bounded and short-lived', () async {
      var now = DateTime.utc(2027);
      owner = ReadAloudSessionOwner(engine: () => engine, now: () => now);
      for (var i = 0; i <= kReadAloudMaxCancelledRequests; i++) {
        cancel('request-$i', reading: 'r', seq: i + 1);
      }
      // The oldest cancelled id was forgotten, the newest is remembered.
      speak('request-0', reading: 'other', seq: 1);
      speak(
        'request-$kReadAloudMaxCancelledRequests',
        reading: 'other',
        seq: 2,
      );
      await settle();
      expect(log(), ['request-$kReadAloudMaxCancelledRequests done true']);
      expect(engine.spoken, hasLength(1));
      await engine.spoken.single.sound.close();
      await settle();

      now = now.add(kReadAloudCancelledTtl + const Duration(seconds: 1));
      speak(
        'request-$kReadAloudMaxCancelledRequests',
        reading: 'third',
        seq: 1,
      );
      await settle();
      expect(engine.spoken, hasLength(2), reason: 'the tombstone expired');
      await engine.spoken.last.sound.close();
    });

    test('only the last four readings of a client keep a number', () async {
      for (var i = 0; i < 5; i++) {
        speak('s$i', reading: 'r$i', seq: 2, text: 'sentence $i');
        await settle();
        await engine.spoken.last.sound.close();
        await settle();
      }
      expect(engine.spoken, hasLength(5));
      speak('late-first', reading: 'r0', seq: 1);
      await settle();
      expect(
        engine.spoken,
        hasLength(6),
        reason: 'the first reading was evicted, so its number is forgotten',
      );
      await engine.spoken.last.sound.close();
    });
  });

  group('samples (task 1398)', () {
    test(
      'a sample during the same client reading is refused reading_active',
      () async {
        speak('reading', reading: 'r', seq: 1);
        speak(
          'sample',
          sample: true,
          voice: TtsVoice.male,
          reading: 'r',
          seq: 2,
        );
        await settle();
        expect(log(), ['sample error reading_active']);
        expect(engine.spoken, hasLength(1), reason: 'the reading speaks on');

        // Another client may ask; it waits for its turn in the one queue.
        speak('other', client: 'b', sample: true, reading: 'r', seq: 1);
        await engine.spoken[0].sound.close();
        await settle();
        expect(engine.spoken, hasLength(2));
        await engine.spoken.last.sound.close();
        await settle();
        expect(log(), [
          'sample error reading_active',
          'reading done false',
          'other done false',
        ]);
      },
    );

    test('a sample refused for terms reports terms_required', () async {
      speak('sample', sample: true, voice: TtsVoice.male, reading: 'r', seq: 1);
      await settle();
      engine.spoken.single.sound.addError(
        const TtsException(
          'terms_required',
          '',
          providerTemplate: 'groq',
          httpStatus: 400,
          providerCode: 'model_terms_required',
        ),
      );
      await settle();
      expect(log(), ['sample error terms_required']);
    });

    test('sample commands keep the phone numbers', () async {
      cancel('sample', reading: 'r', seq: 2);
      speak('sample', sample: true, reading: 'r', seq: 1);
      await settle();

      expect(engine.spoken, isEmpty, reason: 'a stopped sample never sounds');
      expect(log(), ['sample done true']);
    });
  });
}
