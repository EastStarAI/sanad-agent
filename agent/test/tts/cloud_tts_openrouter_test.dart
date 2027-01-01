/// Task 1393 (card 855): the OpenRouter read-aloud binding. One POST to the
/// fixed `/api/v1/audio/speech` with the key only in the Authorization header,
/// raw 24 kHz mono 16-bit PCM only (models that cannot give it are hidden),
/// models from OpenRouter's own public keyless speech models list with a small
/// cap, voices per model from that list, an unknown voice or unlisted model
/// refused before the paid POST, a cut answer, and 401/402/429. Fixtures and a
/// loopback server only: no live and no paid request.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:sanad_agent/infrastructure/stt/cloud_provider_directory.dart';
import 'package:sanad_agent/infrastructure/tts/cloud_tts_bindings.dart';
import 'package:sanad_agent/infrastructure/tts/cloud_tts_engine.dart';
import 'package:sanad_agent/infrastructure/tts/tts_engine.dart';
import 'package:test/test.dart';

const _key = 'voice-openrouter-test-key-never-logged';
const _defaultModel = 'google/gemini-3.8-flash-lite-tts';

class _VoiceDirectory implements CloudProviderDirectory {
  _VoiceDirectory({required this.providerId, required this.templateId});

  final String providerId;
  final String templateId;

  @override
  CloudProviderRecord? find(String providerId) => providerId == this.providerId
      ? CloudProviderRecord(
          id: providerId,
          templateId: templateId,
          displayName: templateId,
        )
      : null;

  @override
  String? apiKey(String providerId) =>
      providerId == this.providerId ? _key : null;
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

Map<String, dynamic> _fixture(String name) =>
    jsonDecode(File('test/tts/fixtures/$name').readAsStringSync())
        as Map<String, dynamic>;

List<int> _utf8Json(Object value) => utf8.encode(jsonEncode(value));

/// One speech model entry of OpenRouter's public list shape.
Map<String, dynamic> _speechModel({
  required String id,
  String? name,
  required List<String> formats,
  List<String>? voices,
  String voiceType = 'enum',
}) => {
  'id': id,
  'name': name ?? id,
  'output_modalities': [
    {
      'type': 'speech',
      'supported_parameters': {
        'voice': voiceType == 'enum'
            ? {'type': 'enum', 'values': voices ?? const ['Kore']}
            : const {'type': 'unknown'},
        'response_format': {'type': 'enum', 'values': formats},
        'stream_format': {
          'type': 'enum',
          'values': const ['audio'],
        },
      },
    },
  ],
};

CloudTtsEngine _engine({
  required String model,
  required String voice,
  required _FakeTransport transport,
  required CloudTtsGet listGet,
}) => CloudTtsEngine(
  binding: kOpenRouterTts,
  providers: _VoiceDirectory(providerId: 'or-speak-1', templateId: 'openrouter'),
  providerId: 'or-speak-1',
  model: model,
  voice: voice,
  transport: transport,
  voiceListGet: listGet,
  now: _nextNow,
);

/// The binding is one process-wide object and its public list cache is shared,
/// so every test reads the catalog on its own day: an entry of a previous test
/// is expired and evicted instead of answering for it.
var _clockSeed = 0;
DateTime _nextNow() =>
    DateTime.utc(2027, 1, 1).add(Duration(days: _clockSeed++));

Future<CloudTtsGetAnswer> _fixtureList() async =>
    CloudTtsGetAnswer(200, _utf8Json(_fixture('openrouter_speech_models.json')));

void main() {
  group('OpenRouter binding', () {
    test('asks the one fixed address with the Bearer key and raw pcm', () {
      final binding = kOpenRouterTts;
      expect(binding.templateId, kOpenRouterTemplateId);
      expect(binding.origin, 'https://openrouter.ai');
      expect(binding.maxCharacters, 2000);
      expect(binding.defaultModel, _defaultModel);
      expect(binding.defaultVoice, 'Kore');
      expect(binding.requiresCompleteHttpFrame, isTrue);
      expect(binding.listsAccountVoices, isTrue);
      expect(boundCloudTtsBinding('openrouter'), same(binding));
      expect(kBoundCloudTts, contains(binding));
      expect(binding.models.map((model) => model.id), [
        'google/gemini-3.8-flash-lite-tts',
        'google/gemini-3.8-flash-tts',
        'google/gemini-2.5-flash-tts',
        'google/gemini-2.5-pro-tts',
        'google/gemini-3.1-flash-tts-preview',
        'microsoft/mai-voice-2.1',
        'microsoft/mai-voice-2.1-flash',
      ]);

      final spec = binding.request(
        apiKey: _key,
        model: _defaultModel,
        voice: 'Kore',
        text: 'sentence',
      );
      expect(spec.path, '/api/v1/audio/speech');
      expect(spec.query, isEmpty);
      expect(spec.headers, {
        'content-type': 'application/json',
        'authorization': 'Bearer $_key',
      });
      expect(spec.body, {
        'model': _defaultModel,
        'input': 'sentence',
        'voice': 'Kore',
        'response_format': 'pcm',
        'stream_format': 'audio',
        'output_delivery': 'stream',
      });
      expect(jsonEncode(spec.body), isNot(contains(_key)));
    });

    test('refuses a model or voice outside the page-stated shapes', () {
      final binding = kOpenRouterTts;
      for (final bad in [
        '',
        'openai/gpt-4o-mini-tts',
        'google/gemini-3.8-flash',
        'heygen/heygen-voice-1',
        'elevenlabs/eleven-v3',
        'google/gemini-3.8-flash-lite-tts/../x',
        'google/gemini-3.8-flash-lite-tts?x=1',
        'google/${'g' * 200}-tts',
      ]) {
        expect(
          () => binding.request(
            apiKey: _key,
            model: bad,
            voice: 'Kore',
            text: 'sentence',
          ),
          throwsA(
            isA<TtsException>().having((error) => error.code, 'code', 'failed'),
          ),
          reason: bad,
        );
        expect(
          binding.offers(model: bad, voice: 'Kore'),
          isFalse,
          reason: bad,
        );
      }
      for (final bad in ['', 'a b', 'a/b', 'a?b=1', 'a#b', 'x' * 65]) {
        expect(
          () => binding.request(
            apiKey: _key,
            model: _defaultModel,
            voice: bad,
            text: 'sentence',
          ),
          throwsA(
            isA<TtsException>().having((error) => error.code, 'code', 'failed'),
          ),
          reason: bad,
        );
      }
      expect(binding.offers(model: _defaultModel, voice: 'Kore'), isTrue);
      expect(
        binding.offers(
          model: 'microsoft/mai-voice-2.1',
          voice: 'en-US-Harper:MAI-Voice-2.1',
        ),
        isTrue,
        reason: 'the page-stated Azure voice id shape carries : and .',
      );
    });

    test('the key check is the documented GET /api/v1/key', () {
      final spec = kOpenRouterTts.keyCheckRequest(apiKey: _key);
      expect(spec.path, '/api/v1/key');
      expect(spec.query, isEmpty);
      expect(spec.headers, {'authorization': 'Bearer $_key'});
    });
  });

  group('public speech models list', () {
    test('is asked once, keylessly, and hides models without 24 kHz pcm',
        () async {
      final calls = <({Uri uri, Map<String, String> headers})>[];
      Future<CloudTtsGetAnswer> get(
        Uri uri,
        Map<String, String> headers,
      ) async {
        calls.add((uri: uri, headers: headers));
        return CloudTtsGetAnswer(
          200,
          _utf8Json(_fixture('openrouter_speech_models.json')),
        );
      }

      final now = _nextNow();
      final models = await kOpenRouterTts.listedModels(
        get: get,
        now: () => now,
      );

      expect(calls, hasLength(1));
      expect(
        calls.single.uri.toString(),
        'https://openrouter.ai/api/v1/audio/speech/models',
      );
      expect(calls.single.headers, isEmpty, reason: 'the list is public');
      expect(calls.single.uri.toString(), isNot(contains(_key)));
      expect(models.map((model) => model.id), [
        'google/gemini-2.5-flash-tts',
        'microsoft/mai-voice-2.1',
        'google/gemini-3.8-flash-lite-tts',
        'google/gemini-3.8-flash-tts',
      ]);
      expect(
        models.firstWhere((m) => m.id == _defaultModel).name,
        'Google: Gemini 3.8 Flash Lite TTS',
      );

      await kOpenRouterTts.listedModels(
        get: get,
        now: () => now.add(const Duration(minutes: 1)),
      );
      expect(calls, hasLength(1), reason: 'inside the short cache window');
      await kOpenRouterTts.listedModels(
        get: get,
        now: () => now.add(kCloudTtsVoiceCacheTtl + const Duration(seconds: 1)),
      );
      expect(calls, hasLength(2));
    });

    test('a page-stated model whose entry has no pcm is hidden', () async {
      final models = await kOpenRouterTts.listedModels(
        get: (uri, headers) async => CloudTtsGetAnswer(
          200,
          _utf8Json({
            'data': [
              _speechModel(
                id: 'google/gemini-3.8-flash-tts',
                formats: const ['wav'],
                voices: const ['Kore'],
              ),
              _speechModel(
                id: _defaultModel,
                formats: const ['pcm', 'wav'],
                voices: const ['Kore'],
              ),
              _speechModel(
                id: 'google/gemini-2.5-flash-tts',
                formats: const ['pcm'],
                voiceType: 'unknown',
              ),
              _speechModel(
                id: 'heygen/heygen-voice-1',
                formats: const ['pcm'],
                voices: const ['nadine'],
              ),
            ],
          }),
        ),
        now: _nextNow,
      );
      expect(models.map((model) => model.id), [_defaultModel]);
    });

    test('the offered model list is capped small and keeps list order', () async {
      final models = await kOpenRouterTts.listedModels(
        get: (uri, headers) async => CloudTtsGetAnswer(
          200,
          _utf8Json({
            'data': [
              for (var i = 0; i < 20; i++)
                _speechModel(
                  id: 'google/gemini-9.$i-tts',
                  formats: const ['pcm'],
                  voices: const ['Kore'],
                ),
            ],
          }),
        ),
        now: _nextNow,
      );
      expect(models, hasLength(kOpenRouterTtsModelCap));
      expect(models.first.id, 'google/gemini-9.0-tts');
      expect(models.last.id, 'google/gemini-9.${kOpenRouterTtsModelCap - 1}-tts');
      expect(kOpenRouterTtsModelCap, lessThanOrEqualTo(10));
    });

    test('list failures name limit or status and never the key', () async {
      Future<CloudTtsGetAnswer> status(int code) async =>
          CloudTtsGetAnswer(code, utf8.encode('{"error":"$_key"}'));

      await expectLater(
        kOpenRouterTts.listedModels(
          get: (uri, headers) => status(429),
          now: _nextNow,
        ),
        throwsA(
          isA<TtsException>()
              .having((error) => error.code, 'code', 'limit')
              .having(
                (error) => error.message,
                'message',
                isNot(contains(_key)),
              ),
        ),
      );
      await expectLater(
        kOpenRouterTts.listedModels(
          get: (uri, headers) => status(503),
          now: _nextNow,
        ),
        throwsA(
          isA<TtsException>()
              .having((error) => error.code, 'code', 'failed')
              .having((error) => error.message, 'message', contains('HTTP 503'))
              .having(
                (error) => error.message,
                'message',
                isNot(contains(_key)),
              ),
        ),
      );
    });
  });

  group('voices per model', () {
    test('come from the model entry, Egyptian and Arabic locales first',
        () async {
      final calls = <({Uri uri, Map<String, String> headers})>[];
      Future<CloudTtsGetAnswer> get(
        Uri uri,
        Map<String, String> headers,
      ) async {
        calls.add((uri: uri, headers: headers));
        return CloudTtsGetAnswer(
          200,
          _utf8Json({
            'data': [
              _speechModel(
                id: 'microsoft/mai-voice-2.1',
                formats: const ['pcm'],
                voices: const [
                  'en-US-Harper:MAI-Voice-2.1',
                  'ar-SA-Layla:MAI-Voice-2.1',
                  'ar-EG-Salma:MAI-Voice-2.1',
                ],
              ),
            ],
          }),
        );
      }

      final voices = await kOpenRouterTts.voices(
        model: 'microsoft/mai-voice-2.1',
        get: get,
        now: _nextNow,
      );

      expect(calls, hasLength(1));
      expect(calls.single.headers, isEmpty);
      expect(voices.map((voice) => voice.id), [
        'ar-EG-Salma:MAI-Voice-2.1',
        'ar-SA-Layla:MAI-Voice-2.1',
        'en-US-Harper:MAI-Voice-2.1',
      ]);
      final egyptian = voices.first;
      expect(egyptian.name, 'ar-EG-Salma:MAI-Voice-2.1');
      expect(egyptian.languages, containsAll(['ar-EG', 'ar']));
      expect(egyptian.gender, isNull, reason: 'the list states no gender');
    });

    test('a model the list does not offer has no voices', () async {
      await expectLater(
        kOpenRouterTts.voices(
          model: 'heygen/heygen-voice-1',
          get: (uri, headers) async => CloudTtsGetAnswer(
            200,
            _utf8Json(_fixture('openrouter_speech_models.json')),
          ),
          now: _nextNow,
        ),
        throwsA(
          isA<TtsException>().having((error) => error.code, 'code', 'failed'),
        ),
      );
    });
  });

  group('engine with the OpenRouter binding', () {
    test('posts pcm to the fixed address and passes sound to the owner',
        () async {
      final transport = _FakeTransport();
      var listCalls = 0;
      final engine = _engine(
        model: _defaultModel,
        voice: 'Kore',
        transport: transport,
        listGet: (uri, headers) async {
          listCalls++;
          return _fixtureList();
        },
      );
      final received = <int>[];
      final done = Completer<void>();
      engine
          .speak('sentence', id: 'one')
          .listen(received.addAll, onDone: done.complete);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(listCalls, 1);
      final call = transport.calls.single;
      expect(
        call.uri.toString(),
        'https://openrouter.ai/api/v1/audio/speech',
      );
      expect(call.uri.toString(), isNot(contains(_key)));
      expect(call.headers['authorization'], 'Bearer $_key');
      expect(call.headers['content-type'], 'application/json');
      expect(call.requiresCompleteHttpFrame, isTrue);
      expect(jsonDecode(utf8.decode(call.body)), {
        'model': _defaultModel,
        'input': 'sentence',
        'voice': 'Kore',
        'response_format': 'pcm',
        'stream_format': 'audio',
        'output_delivery': 'stream',
      });
      expect(utf8.decode(call.body), isNot(contains(_key)));

      transport.streams.single.controller.add([1, 2, 3, 4]);
      transport.streams.single.controller.add([5, 6]);
      await transport.streams.single.controller.close();
      await done.future.timeout(const Duration(seconds: 2));
      expect(received, [1, 2, 3, 4, 5, 6]);
      expect(transport.calls, hasLength(1));
    });

    test('an unknown voice of an offered model is refused before the POST',
        () async {
      final transport = _FakeTransport();
      final engine = _engine(
        model: _defaultModel,
        voice: 'NotAVoice',
        transport: transport,
        listGet: (uri, headers) async => _fixtureList(),
      );
      await expectLater(
        engine.speak('sentence', id: 'one').drain<void>(),
        throwsA(
          isA<TtsException>()
              .having((error) => error.code, 'code', 'failed')
              .having(
                (error) => error.message,
                'message',
                isNot(contains(_key)),
              ),
        ),
      );
      expect(transport.calls, isEmpty);
    });

    test('a model the list does not offer is refused before the POST',
        () async {
      final transport = _FakeTransport();
      final engine = _engine(
        model: 'google/gemini-9-tts',
        voice: 'Kore',
        transport: transport,
        listGet: (uri, headers) async => _fixtureList(),
      );
      await expectLater(
        engine.speak('sentence', id: 'one').drain<void>(),
        throwsA(
          isA<TtsException>().having((error) => error.code, 'code', 'failed'),
        ),
      );
      expect(transport.calls, isEmpty);
    });

    test('the key travels only in the pinned header of one request', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final seen = <({String target, String? authorization})>[];
      server.listen((incoming) async {
        seen.add((
          target: incoming.uri.toString(),
          authorization: incoming.headers.value('authorization'),
        ));
        incoming.response
          ..statusCode = HttpStatus.ok
          ..contentLength = 4
          ..add([1, 2, 3, 4]);
        await incoming.response.close();
      });

      final engine = CloudTtsEngine(
        binding: kOpenRouterTts,
        providers: _VoiceDirectory(
          providerId: 'or-head-1',
          templateId: 'openrouter',
        ),
        providerId: 'or-head-1',
        model: _defaultModel,
        voice: 'Kore',
        transport: _PortRewritingTransport(server.port),
        voiceListGet: (uri, headers) async => _fixtureList(),
        now: _nextNow,
      );
      final received = <int>[];
      await engine.speak('sentence', id: 'one').forEach(received.addAll);

      expect(received, [1, 2, 3, 4]);
      expect(seen, hasLength(1));
      expect(seen.single.target, '/api/v1/audio/speech');
      expect(seen.single.target, isNot(contains(_key)));
      expect(seen.single.authorization, 'Bearer $_key');
    });

    test('a cut answer fails and is never posted twice', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close());
      final sockets = <Socket>[];
      var requests = 0;
      server.listen((socket) {
        sockets.add(socket);
        var sent = false;
        final buffer = <int>[];
        socket.listen(
          (data) {
            if (sent) return;
            buffer.addAll(data);
            final text = latin1.decode(buffer);
            if (!text.contains('\r\n\r\n')) return;
            sent = true;
            requests++;
            unawaited(() async {
              try {
                socket.add(
                  utf8.encode(
                    'HTTP/1.1 200 OK\r\nContent-Length: 8\r\nConnection: close\r\n\r\n',
                  ) +
                      [1, 2, 3, 4],
                );
                await socket.flush();
                await socket.close();
              } catch (_) {}
            }());
          },
          onError: (_) {},
          onDone: () {},
        );
      });

      final engine = CloudTtsEngine(
        binding: kOpenRouterTts,
        providers: _VoiceDirectory(
          providerId: 'or-cut-1',
          templateId: 'openrouter',
        ),
        providerId: 'or-cut-1',
        model: _defaultModel,
        voice: 'Kore',
        transport: _PortRewritingTransport(server.port),
        voiceListGet: (uri, headers) async => _fixtureList(),
        now: _nextNow,
      );
      await expectLater(
        engine.speak('sentence', id: 'one').drain<void>(),
        throwsA(
          isA<TtsException>()
              .having((error) => error.code, 'code', 'failed')
              .having(
                (error) => error.message,
                'message',
                isNot(contains(_key)),
              ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      for (final socket in sockets) {
        socket.destroy();
      }
      expect(requests, 1);
    });

    test('HTTP 401 and 402 fail, HTTP 429 is limit, none echoing the key',
        () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var status = HttpStatus.unauthorized;
      server.listen((incoming) async {
        incoming.response
          ..statusCode = status
          ..write('{"error":"$_key"}');
        await incoming.response.close();
      });

      Future<TtsException> run(String providerId) async {
        final engine = CloudTtsEngine(
          binding: kOpenRouterTts,
          providers: _VoiceDirectory(
            providerId: providerId,
            templateId: 'openrouter',
          ),
          providerId: providerId,
          model: _defaultModel,
          voice: 'Kore',
          transport: _PortRewritingTransport(server.port),
          voiceListGet: (uri, headers) async => _fixtureList(),
          now: () => DateTime.utc(2027, 1, 1, 12),
        );
        try {
          await engine.speak('sentence', id: 'one').drain<void>();
        } on TtsException catch (error) {
          return error;
        }
        throw StateError('expected a failure');
      }

      final unauthorized = await run('or-401-1');
      expect(unauthorized.code, 'failed');
      expect(unauthorized.message, contains('HTTP 401'));
      expect(unauthorized.message, isNot(contains(_key)));

      status = HttpStatus.paymentRequired;
      final noCredits = await run('or-402-1');
      expect(noCredits.code, 'failed');
      expect(noCredits.message, contains('HTTP 402'));
      expect(noCredits.message, isNot(contains(_key)));

      status = HttpStatus.tooManyRequests;
      final limited = await run('or-429-1');
      expect(limited.code, 'limit');
      expect(limited.message, isNot(contains(_key)));
    });
  });
}

/// The shared transport, with only the loopback port swapped in so the one
/// fixed path and the production framing rules stay under test.
class _PortRewritingTransport implements CloudTtsTransport {
  _PortRewritingTransport(this.port);

  final int port;
  final HttpCloudTtsTransport _inner = HttpCloudTtsTransport();

  @override
  CloudTtsStream open(CloudTtsCall call) => _inner.open(
    CloudTtsCall(
      uri: Uri.parse('http://127.0.0.1:$port${call.uri.path}'),
      headers: call.headers,
      body: call.body,
      requiresCompleteHttpFrame: call.requiresCompleteHttpFrame,
    ),
  );
}
