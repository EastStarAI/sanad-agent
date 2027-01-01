/// Task 1394: the Groq Orpheus and Deepgram Aura read-aloud bindings. Groq's
/// one fixed speech address, key only in the header, the two official models
/// and their fixed voices, the strict 24 kHz mono 16-bit PCM WAV reader (good,
/// foreign, cut), and the 200-character request limit. Deepgram's linear16
/// 24000 no-container speak request, Aura voices whose language stays on each
/// voice (no Arabic), and the `unsupported_language` answer before any paid
/// request. Also 401 and 429, plus the shared complete HTTP frame. Fixtures
/// only: no live or paid request.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:sanad_agent/infrastructure/stt/cloud_provider_directory.dart';
import 'package:sanad_agent/infrastructure/stt/cloud_transcription_bindings.dart'
    show kDeepgramTemplateId, kGroqTemplateId;
import 'package:sanad_agent/infrastructure/tts/cloud_tts_bindings.dart';
import 'package:sanad_agent/infrastructure/tts/cloud_tts_engine.dart';
import 'package:sanad_agent/infrastructure/tts/tts_engine.dart';
import 'package:sanad_agent/interfaces/runtime/read_aloud_session_owner.dart';
import 'package:test/test.dart';

const _key = 'groq-deepgram-test-key-never-logged';

class _Directory implements CloudProviderDirectory {
  _Directory(this.templateId);

  final String templateId;

  @override
  CloudProviderRecord? find(String providerId) => providerId == 'conn-1'
      ? CloudProviderRecord(
          id: providerId,
          templateId: templateId,
          displayName: templateId,
        )
      : null;

  @override
  String? apiKey(String providerId) => providerId == 'conn-1' ? _key : null;
}

class _FakeStream implements CloudTtsStream {
  final StreamController<List<int>> controller = StreamController<List<int>>();
  bool aborted = false;

  @override
  Stream<List<int>> get bytes => controller.stream;

  @override
  void abort() {
    aborted = true;
  }
}

class _FakeTransport implements CloudTtsTransport {
  final List<CloudTtsCall> calls = <CloudTtsCall>[];
  final List<_FakeStream> streams = <_FakeStream>[];

  @override
  CloudTtsStream open(CloudTtsCall call) {
    calls.add(call);
    final stream = _FakeStream();
    streams.add(stream);
    return stream;
  }
}

CloudTtsEngine _engine(
  CloudTtsBinding binding,
  _FakeTransport transport, {
  String? model,
  String? voice,
}) => CloudTtsEngine(
  binding: binding,
  providers: _Directory(binding.templateId),
  providerId: 'conn-1',
  model: model ?? binding.defaultModel,
  voice: voice ?? binding.defaultVoice,
  transport: transport,
);

Future<void> _settle() async {
  for (var turn = 0; turn < 8; turn++) {
    await Future<void>.delayed(Duration.zero);
  }
}

Future<({List<int> bytes, Object? error})> _speak(
  CloudTtsEngine engine,
  _FakeTransport transport,
  List<int> answer, {
  String text = 'Hello',
}) async {
  final bytes = <int>[];
  Object? error;
  final done = Completer<void>();
  engine
      .speak(text, id: 'one')
      .listen(
        bytes.addAll,
        onError: (Object caught) {
          error = caught;
        },
        onDone: () {
          if (!done.isCompleted) done.complete();
        },
        cancelOnError: false,
      );
  await _settle();
  if (transport.streams.isNotEmpty) {
    final stream = transport.streams.single;
    for (var start = 0; start < answer.length; start += 5) {
      stream.controller.add(
        answer.sublist(start, min(start + 5, answer.length)),
      );
    }
    if (!stream.controller.isClosed) await stream.controller.close();
  }
  await done.future.timeout(const Duration(seconds: 2));
  return (bytes: bytes, error: error);
}

List<int> _fixtureWav() =>
    File('test/tts/fixtures/groq_orpheus.wav').readAsBytesSync();

List<int> _le16(int value) => [value & 0xFF, (value >> 8) & 0xFF];
List<int> _le32(int value) => [
  value & 0xFF,
  (value >> 8) & 0xFF,
  (value >> 16) & 0xFF,
  (value >> 24) & 0xFF,
];
List<int> _ascii(String text) => text.codeUnits;

/// One WAV answer whose header fields the negative cases can break.
List<int> _wav({
  int format = 1,
  int channels = 1,
  int sampleRate = 24000,
  int bits = 16,
  List<int> pcm = const [1, 0, 2, 0],
  int? dataSize,
  bool riff = true,
  bool includeFmt = true,
  bool dataFirst = false,
  int unknownChunkBytes = 0,
}) {
  final fmt = <int>[
    ..._ascii('fmt '),
    ..._le32(16),
    ..._le16(format),
    ..._le16(channels),
    ..._le32(sampleRate),
    ..._le32(sampleRate * channels * (bits ~/ 8)),
    ..._le16(channels * (bits ~/ 8)),
    ..._le16(bits),
  ];
  final data = <int>[
    ..._ascii('data'),
    ..._le32(dataSize ?? pcm.length),
    ...pcm,
    if (pcm.length.isOdd) 0,
  ];
  final extra = unknownChunkBytes > 0
      ? <int>[
          ..._ascii('LIST'),
          ..._le32(unknownChunkBytes),
          ...List<int>.filled(unknownChunkBytes, 0),
          if (unknownChunkBytes.isOdd) 0,
        ]
      : <int>[];
  final body = <int>[
    if (dataFirst) ...data,
    if (includeFmt) ...fmt,
    ...extra,
    if (!dataFirst) ...data,
  ];
  return <int>[
    ..._ascii(riff ? 'RIFF' : 'OggS'),
    ..._le32(4 + body.length),
    ..._ascii(riff ? 'WAVE' : 'OOOO'),
    ...body,
  ];
}

Future<({Object? error, List<String> seen, int requests})> _statusAnswer(
  CloudTtsBinding binding,
  int status,
) async {
  final seen = <String>[];
  var requests = 0;
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  unawaited(
    server.forEach((request) async {
      requests++;
      seen.add('${request.method} ${request.uri.path}');
      seen.add(request.headers.value('authorization') ?? '');
      await request.drain<void>();
      request.response.statusCode = status;
      await request.response.close();
    }).catchError((_) {}),
  );
  final spec = binding.request(
    apiKey: _key,
    model: binding.defaultModel,
    voice: binding.defaultVoice,
    text: 'Hello',
  );
  final stream = HttpCloudTtsTransport().open(
    CloudTtsCall(
      uri: Uri.parse('http://127.0.0.1:${server.port}${spec.path}'),
      headers: spec.headers,
      body: utf8.encode(jsonEncode(spec.body)),
      requiresCompleteHttpFrame: binding.requiresCompleteHttpFrame,
    ),
  );
  Object? error;
  try {
    await stream.bytes.drain<void>();
  } on Object catch (caught) {
    error = caught;
  }
  await Future<void>.delayed(const Duration(milliseconds: 20));
  await server.close(force: true);
  return (error: error, seen: seen, requests: requests);
}

void main() {
  group('Groq binding', () {
    test('asks the one fixed speech address with the key only in its header', () {
      final binding = boundCloudTtsBinding(kGroqTemplateId)!;
      expect(binding.templateId, kGroqTemplateId);
      expect(binding.origin, 'https://api.groq.com');
      expect(binding.maxCharacters, 200);
      expect(binding.requiresCompleteHttpFrame, isTrue);
      expect(binding.listsAccountVoices, isFalse);
      expect(binding.models.map((model) => model.id), [
        'canopylabs/orpheus-v1-english',
        'canopylabs/orpheus-arabic-saudi',
      ]);
      expect(binding.defaultModel, 'canopylabs/orpheus-v1-english');
      expect(binding.defaultVoice, 'autumn');

      final spec = binding.request(
        apiKey: _key,
        model: 'canopylabs/orpheus-arabic-saudi',
        voice: 'noura',
        text: 'sentence',
      );
      expect(spec.path, '/openai/v1/audio/speech');
      expect(spec.query, isEmpty);
      expect(spec.headers, {
        'content-type': 'application/json',
        'Authorization': 'Bearer $_key',
      });
      expect(spec.body, {
        'model': 'canopylabs/orpheus-arabic-saudi',
        'input': 'sentence',
        'voice': 'noura',
        'response_format': 'wav',
      });
      expect(spec.query.values.join(), isNot(contains(_key)));
      expect(jsonEncode(spec.body), isNot(contains(_key)));

      final check = binding.keyCheckRequest(apiKey: _key);
      expect(check.path, '/openai/v1/models');
      expect(check.headers, {'Authorization': 'Bearer $_key'});
    });

    test('the official English and Arabic Saudi voices stay on their own models', () async {
      final binding = boundCloudTtsBinding(kGroqTemplateId)!;
      for (final voice in [
        'autumn',
        'diana',
        'hannah',
        'austin',
        'daniel',
        'troy',
      ]) {
        expect(
          binding.offers(
            model: 'canopylabs/orpheus-v1-english',
            voice: voice,
          ),
          isTrue,
          reason: voice,
        );
        expect(
          binding.offers(
            model: 'canopylabs/orpheus-arabic-saudi',
            voice: voice,
          ),
          isFalse,
          reason: voice,
        );
      }
      for (final voice in [
        'abdullah',
        'fahad',
        'sultan',
        'lulwa',
        'noura',
        'aisha',
      ]) {
        expect(
          binding.offers(
            model: 'canopylabs/orpheus-arabic-saudi',
            voice: voice,
          ),
          isTrue,
          reason: voice,
        );
        expect(
          binding.offers(
            model: 'canopylabs/orpheus-v1-english',
            voice: voice,
          ),
          isFalse,
          reason: voice,
        );
      }
      expect(
        binding.offers(
          model: 'canopylabs/orpheus-v1-english',
          voice: 'Nobody',
        ),
        isFalse,
      );
      expect(binding.offers(model: 'other', voice: 'autumn'), isFalse);
      expect(
        () => binding.request(
          apiKey: _key,
          model: 'canopylabs/orpheus-v1-english',
          voice: 'noura',
          text: 'sentence',
        ),
        throwsA(
          isA<TtsException>().having((error) => error.code, 'code', 'failed'),
        ),
      );
      expect(
        () => binding.request(
          apiKey: _key,
          model: 'canopylabs/orpheus-v1-english',
          voice: '../autumn',
          text: 'sentence',
        ),
        throwsA(isA<TtsException>()),
      );

      final voices = await binding.voices();
      expect(voices, hasLength(12));
      expect(
        voices
            .where((voice) => voice.languages.contains('ar-SA'))
            .map((voice) => voice.id),
        ['abdullah', 'fahad', 'sultan', 'lulwa', 'noura', 'aisha'],
      );
      expect(
        voices
            .where((voice) => voice.languages.contains('en'))
            .map((voice) => voice.id),
        ['autumn', 'diana', 'hannah', 'austin', 'daniel', 'troy'],
      );
      expect(
        voices.where((voice) => voice.languages.contains('ar-EG')),
        isEmpty,
      );
      expect(voices.firstWhere((voice) => voice.id == 'autumn').gender, 'female');
      expect(voices.firstWhere((voice) => voice.id == 'abdullah').gender, 'male');
    });

    test('the WAV fixture reaches the owner as its PCM across chunks', () async {
      final binding = boundCloudTtsBinding(kGroqTemplateId)!;
      final wav = _fixtureWav();
      final transport = _FakeTransport();
      final engine = _engine(
        binding,
        transport,
        model: 'canopylabs/orpheus-arabic-saudi',
        voice: 'noura',
      );
      final result = await _speak(engine, transport, wav, text: 'مرحبا');

      expect(result.error, isNull);
      expect(result.bytes, wav.sublist(44));
      final call = transport.calls.single;
      expect(call.uri.toString(), 'https://api.groq.com/openai/v1/audio/speech');
      expect(call.uri.toString(), isNot(contains(_key)));
      expect(call.headers['Authorization'], 'Bearer $_key');
      expect(call.headers['content-type'], 'application/json');
      expect(call.requiresCompleteHttpFrame, isTrue);
      expect(jsonDecode(utf8.decode(call.body)), {
        'model': 'canopylabs/orpheus-arabic-saudi',
        'input': 'مرحبا',
        'voice': 'noura',
        'response_format': 'wav',
      });
      expect(utf8.decode(call.body), isNot(contains(_key)));
    });

    test('an unknown chunk in a good header is skipped and its sound read', () async {
      final binding = boundCloudTtsBinding(kGroqTemplateId)!;
      final pcm = [11, 22, 33, 44, 55, 66];
      final transport = _FakeTransport();
      final engine = _engine(binding, transport);
      final result = await _speak(
        engine,
        transport,
        _wav(pcm: pcm, unknownChunkBytes: 5),
      );

      expect(result.error, isNull);
      expect(result.bytes, pcm);
    });

    test('a foreign WAV header is a clear failure before any sound', () async {
      final binding = boundCloudTtsBinding(kGroqTemplateId)!;
      final cases = <String, ({List<int> bytes, String reason})>{
        'sample rate 44100': (bytes: _wav(sampleRate: 44100), reason: '24000'),
        'two channels': (bytes: _wav(channels: 2), reason: 'mono'),
        '8 bit samples': (bytes: _wav(bits: 8), reason: '16-bit'),
        'float samples': (bytes: _wav(format: 3), reason: 'PCM'),
        'another container': (bytes: _wav(riff: false), reason: 'WAV'),
        'data before fmt': (bytes: _wav(dataFirst: true), reason: 'format'),
        'no fmt chunk': (bytes: _wav(includeFmt: false), reason: 'format'),
        'odd data size': (
          bytes: _wav(dataSize: 3, pcm: [1, 2, 3]),
          reason: 'format',
        ),
      };
      for (final entry in cases.entries) {
        final transport = _FakeTransport();
        final engine = _engine(binding, transport);
        final result = await _speak(engine, transport, entry.value.bytes);

        expect(result.error, isA<TtsException>(), reason: entry.key);
        expect(
          (result.error as TtsException).code,
          'failed',
          reason: entry.key,
        );
        expect(
          result.error.toString(),
          contains(entry.value.reason),
          reason: entry.key,
        );
        expect(result.bytes, isEmpty, reason: entry.key);
        expect(transport.calls, hasLength(1), reason: entry.key);
      }
    });

    test('a cut WAV header or data is a failure', () async {
      final binding = boundCloudTtsBinding(kGroqTemplateId)!;
      final valid = _wav(pcm: [1, 0, 2, 0, 3, 0, 4, 0]);
      final cases = <String, List<int>>{
        'inside RIFF': valid.sublist(0, 8),
        'inside fmt': valid.sublist(0, 20),
        'before data': valid.sublist(0, 40),
        'inside data': valid.sublist(0, valid.length - 4),
        'fmt only, no data': valid.sublist(0, 36),
        'RIFF declares missing bytes': [...valid]
          ..setRange(4, 8, _le32(valid.length)),
        'data shorter than its RIFF ownership': _wav(dataSize: 2),
        'data exceeds its RIFF ownership': _wav(dataSize: 6),
      };
      for (final entry in cases.entries) {
        final transport = _FakeTransport();
        final engine = _engine(binding, transport);
        final result = await _speak(engine, transport, entry.value);

        expect(result.error, isA<TtsException>(), reason: entry.key);
        expect(
          (result.error as TtsException).code,
          'failed',
          reason: entry.key,
        );
        expect(transport.calls, hasLength(1), reason: entry.key);
      }
    });

    for (final outcome in ['complete', 'cut first', 'cut second', 'cancel']) {
      test('a 250-character sentence: $outcome', () async {
        final transport = _FakeTransport();
        final engine = _engine(
          boundCloudTtsBinding(kGroqTemplateId)!,
          transport,
        );
        final first = 'Read this sentence word by word. ' * 6;
        final left = first.trimRight();
        final right = ('Finish the sentence with the rest of the words now.')
            .padRight(250 - first.length, '.');
        final text = '$first$right';
        expect(text.length, 250);
        final sound = <int>[];
        final errors = <Object>[];
        final end = Completer<void>();
        engine
            .speak(text, id: 'long')
            .listen(sound.addAll, onError: errors.add, onDone: end.complete);
        expect(transport.calls, hasLength(1));
        String input(CloudTtsCall call) =>
            (jsonDecode(utf8.decode(call.body)) as Map)['input'] as String;
        for (final call in transport.calls) {
          expect(
            call.uri.toString(),
            'https://api.groq.com/openai/v1/audio/speech',
          );
          expect(call.headers['Authorization'], 'Bearer $_key');
        }
        expect(input(transport.calls.single), left);
        final firstAnswer = _wav(pcm: [1, 0]);
        final stream = transport.streams.single;
        stream.controller.add(
          outcome == 'cut first'
              ? firstAnswer.sublist(0, firstAnswer.length - 1)
              : firstAnswer,
        );
        await _settle();
        expect(transport.calls, hasLength(1));
        expect(end.isCompleted, isFalse);
        if (outcome == 'cancel') await engine.cancel('long');
        await stream.controller.close();
        if (outcome == 'complete' || outcome == 'cut second') {
          expect(transport.calls, hasLength(2));
          expect(end.isCompleted, isFalse);
          expect(input(transport.calls.last), right);
          final secondAnswer = _wav(pcm: [2, 0]);
          final second = transport.streams.last.controller;
          second.add(
            outcome == 'cut second'
                ? secondAnswer.sublist(0, secondAnswer.length - 1)
                : secondAnswer,
          );
          await second.close();
        } else {
          expect(transport.calls, hasLength(1));
          expect(stream.aborted, isTrue);
        }
        await end.future;
        if (outcome.startsWith('cut')) {
          expect(errors.single, isA<TtsException>());
        } else {
          expect(errors, isEmpty);
          expect(sound, outcome == 'complete' ? [1, 0, 2, 0] : [1, 0]);
        }
      });
    }

    test('an unsplittable word over 200 is refused before any request', () async {
      final binding = boundCloudTtsBinding(kGroqTemplateId)!;
      final wav = _fixtureWav();

      final okTransport = _FakeTransport();
      final ok = await _speak(
        _engine(binding, okTransport),
        okTransport,
        wav,
        text: 'a' * 200,
      );
      expect(ok.error, isNull);
      expect(okTransport.calls, hasLength(1));

      for (final length in [201, 250]) {
        final transport = _FakeTransport();
        final result = await _speak(
          _engine(binding, transport),
          transport,
          const [],
          text: 'a' * length,
        );
        expect(result.error, isA<TtsException>(), reason: '$length');
        expect(
          (result.error as TtsException).code,
          'failed',
          reason: '$length',
        );
        expect(result.error.toString(), contains('200'), reason: '$length');
        expect(transport.calls, isEmpty, reason: '$length');
      }
    });
  });

  test('a script the selected voice cannot read spends no request', () async {
    for (final (template, model, voice, text) in [
      (kGroqTemplateId, kGroqEnglishTtsModel, 'autumn', 'مرحبا بكم'),
      (kGroqTemplateId, kGroqArabicSaudiTtsModel, 'noura', 'Good morning'),
      (kDeepgramTemplateId, kDeepgramAura2Model, 'aura-2-thalia-en', 'こんにちは'),
      (
        kDeepgramTemplateId,
        kDeepgramAura2Model,
        'aura-2-thalia-en',
        'Доброе утро',
      ),
    ]) {
      final transport = _FakeTransport();
      final engine = _engine(
        boundCloudTtsBinding(template)!,
        transport,
        model: model,
        voice: voice,
      );
      final result = await _speak(engine, transport, const [], text: text);
      expect(
        result.error,
        isA<TtsException>().having(
          (e) => e.code,
          'code',
          'unsupported_language',
        ),
        reason: '$voice: $text',
      );
      expect(transport.calls, isEmpty);
    }
  });

  group('Deepgram binding', () {
    test('asks linear16 24000 with no container and the key only in the header', () {
      final binding = boundCloudTtsBinding(kDeepgramTemplateId)!;
      expect(binding.templateId, kDeepgramTemplateId);
      expect(binding.origin, 'https://api.deepgram.com');
      expect(binding.maxCharacters, 2000);
      expect(binding.requiresCompleteHttpFrame, isTrue);
      expect(binding.listsAccountVoices, isFalse);
      expect(binding.models.map((model) => model.id), ['aura-2', 'aura-1']);
      expect(binding.defaultModel, 'aura-2');
      expect(binding.defaultVoice, 'aura-2-thalia-en');

      final spec = binding.request(
        apiKey: _key,
        model: 'aura-2',
        voice: 'aura-2-thalia-en',
        text: 'sentence',
      );
      expect(spec.path, '/v1/speak');
      expect(spec.query, {
        'model': 'aura-2-thalia-en',
        'encoding': 'linear16',
        'sample_rate': '24000',
        'container': 'none',
      });
      expect(spec.headers, {
        'content-type': 'application/json',
        'Authorization': 'Token $_key',
      });
      expect(spec.body, {'text': 'sentence'});
      expect(spec.query.values.join(), isNot(contains(_key)));
      expect(jsonEncode(spec.body), isNot(contains(_key)));

      final check = binding.keyCheckRequest(apiKey: _key);
      expect(check.path, '/v1/projects');
      expect(check.headers, {'Authorization': 'Token $_key'});

      expect(
        binding.offers(model: 'aura-2', voice: 'aura-2-thalia-en'),
        isTrue,
      );
      expect(
        binding.offers(model: 'aura-1', voice: 'aura-2-thalia-en'),
        isFalse,
      );
      expect(
        binding.offers(model: 'aura-1', voice: 'aura-asteria-en'),
        isTrue,
      );
      expect(
        binding.offers(model: 'aura-2', voice: 'aura-asteria-en'),
        isFalse,
      );
      expect(
        binding.offers(model: 'aura-2', voice: 'aura-2-missing-en'),
        isFalse,
      );
      expect(
        () => binding.request(
          apiKey: _key,
          model: 'aura-2',
          voice: 'aura-asteria-en',
          text: 'sentence',
        ),
        throwsA(
          isA<TtsException>().having((error) => error.code, 'code', 'failed'),
        ),
      );
    });

    test('Aura voices carry their own language and none is Arabic', () async {
      final binding = boundCloudTtsBinding(kDeepgramTemplateId)!;
      final voices = await binding.voices();
      expect(voices, hasLength(102));
      expect(
        voices.where(
          (voice) => voice.languages.any(
            (language) => language.toLowerCase().startsWith('ar'),
          ),
        ),
        isEmpty,
      );
      final thalia = voices.singleWhere(
        (voice) => voice.id == 'aura-2-thalia-en',
      );
      expect(thalia.gender, 'feminine');
      expect(thalia.languages, containsAll(['en-us', 'en']));
      expect(
        voices.map((voice) => voice.languages.first).toSet(),
        containsAll([
          'en-us',
          'en-gb',
          'en-au',
          'en-ph',
          'en-ie',
          'es-es',
          'es-mx',
          'es-co',
          'es-419',
          'es-ar',
          'de-de',
          'fr-fr',
          'nl-nl',
          'it-it',
          'ja-jp',
        ]),
      );
    });

    test('an English sentence with an Aura voice reaches the provider as raw PCM', () async {
      final binding = boundCloudTtsBinding(kDeepgramTemplateId)!;
      final transport = _FakeTransport();
      final result = await _speak(
        _engine(binding, transport),
        transport,
        const [1, 2, 3, 4],
        text: 'Hello there',
      );

      expect(result.error, isNull);
      expect(result.bytes, [1, 2, 3, 4]);
      final call = transport.calls.single;
      expect(call.uri.origin, 'https://api.deepgram.com');
      expect(call.uri.path, '/v1/speak');
      expect(call.uri.queryParameters, {
        'model': 'aura-2-thalia-en',
        'encoding': 'linear16',
        'sample_rate': '24000',
        'container': 'none',
      });
      expect(call.uri.toString(), isNot(contains(_key)));
      expect(call.headers['Authorization'], 'Token $_key');
      expect(call.headers['content-type'], 'application/json');
      expect(jsonDecode(utf8.decode(call.body)), {'text': 'Hello there'});
      expect(call.requiresCompleteHttpFrame, isTrue);
    });

    test('an Arabic sentence gives unsupported_language before any request', () async {
      final binding = boundCloudTtsBinding(kDeepgramTemplateId)!;
      final transport = _FakeTransport();
      final engine = _engine(binding, transport);
      final sent =
          <({String event, Map<String, dynamic> payload})>[];
      final owner = ReadAloudSessionOwner(engine: () => engine);
      owner.speak(
        client: 'a',
        requestId: 'r-ar',
        text: 'مرحبا بالعالم',
        voice: TtsVoice.female,
        emit: (event, payload) async =>
            sent.add((event: event, payload: payload)),
      );
      await _settle();

      expect(transport.calls, isEmpty);
      expect(sent, hasLength(1));
      expect(sent.single.event, 'read_aloud.error');
      expect(sent.single.payload['code'], 'unsupported_language');

      final directTransport = _FakeTransport();
      final direct = await _speak(
        _engine(binding, directTransport),
        directTransport,
        const [],
        text: 'مرحبا بالعالم',
      );
      expect(direct.error, isA<TtsException>());
      expect((direct.error as TtsException).code, 'unsupported_language');
      expect(directTransport.calls, isEmpty);
    });
  });

  group('HTTP answers', () {
    for (final templateId in [kGroqTemplateId, kDeepgramTemplateId]) {
      for (final status in [401, 429]) {
        test('$templateId HTTP $status is ${status == 429 ? 'limit' : 'failed'}', () async {
          final binding = boundCloudTtsBinding(templateId)!;
          final result = await _statusAnswer(binding, status);

          expect(result.requests, 1);
          expect(
            result.seen,
            contains(
              templateId == kGroqTemplateId
                  ? 'POST /openai/v1/audio/speech'
                  : 'POST /v1/speak',
            ),
          );
          expect(
            result.seen,
            contains(
              templateId == kGroqTemplateId
                  ? 'Bearer $_key'
                  : 'Token $_key',
            ),
          );
          expect(result.error, isA<TtsException>());
          expect(
            (result.error as TtsException).code,
            status == 429 ? 'limit' : 'failed',
          );
          expect(result.error.toString(), isNot(contains(_key)));
        });
      }
    }
  });
}
