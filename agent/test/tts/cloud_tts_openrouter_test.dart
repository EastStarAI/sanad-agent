/// Task 1393 (card 855): the OpenRouter read-aloud binding. One fixed table of
/// seven models and their voices, one POST to the fixed
/// `/api/v1/audio/speech` with the key only in the Authorization header, raw
/// 24 kHz mono 16-bit PCM only, a model or voice outside the table refused
/// before any request, an answer whose media type is not `audio/pcm`, a cut
/// answer, and 401/402/429. Loopback and offline only: no live and no paid
/// request.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:sanad_agent/infrastructure/stt/cloud_provider_directory.dart';
import 'package:sanad_agent/infrastructure/tts/cloud_tts_bindings.dart';
import 'package:sanad_agent/infrastructure/tts/cloud_tts_engine.dart';
import 'package:sanad_agent/infrastructure/tts/tts_engine.dart';
import 'package:sanad_agent/interfaces/runtime/read_aloud_session_owner.dart';
import 'package:test/test.dart';

const _key = 'voice-openrouter-test-key-never-logged';
const _defaultModel = 'google/gemini-3.8-flash-lite-tts';
const _maiModel = 'microsoft/mai-voice-2.1';
const _maiVoice = 'en-US-Harper:MAI-Voice-2.1';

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

CloudTtsEngine _engine({
  required String providerId,
  required String model,
  required String voice,
  required CloudTtsTransport transport,
}) => CloudTtsEngine(
  binding: kOpenRouterTts,
  providers: _VoiceDirectory(providerId: providerId, templateId: 'openrouter'),
  providerId: providerId,
  model: model,
  voice: voice,
  transport: transport,
);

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
      expect(binding.listsAccountVoices, isFalse);
      expect(boundCloudTtsBinding('openrouter'), same(binding));
      expect(kBoundCloudTts, contains(binding));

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
      expect(spec.answerContentType, 'audio/pcm');
      expect(jsonEncode(spec.body), isNot(contains(_key)));
    });

    test(
      'the fixed table names seven models, their voices and the date read',
      () {
        final binding = kOpenRouterTts;
        expect(kOpenRouterSpeechTableReadOn, '2027-01-01');
        expect(binding.models.map((model) => model.id), [
          'google/gemini-2.5-pro-tts',
          'google/gemini-2.5-flash-tts',
          'microsoft/mai-voice-2.1-flash',
          _maiModel,
          _defaultModel,
          'google/gemini-3.8-flash-tts',
          'google/gemini-3.1-flash-tts-preview',
        ]);
        for (final model in binding.models) {
          expect(
            binding.offers(model: model.id, voice: null),
            isTrue,
            reason: model.id,
          );
        }
        expect(binding.offers(model: _defaultModel, voice: 'Kore'), isTrue);
        expect(binding.offers(model: _maiModel, voice: _maiVoice), isTrue);
        expect(
          binding.offers(model: _defaultModel, voice: _maiVoice),
          isFalse,
          reason: 'a voice belongs to the model that names it',
        );
      },
    );

    test('refuses a model or voice outside the table', () async {
      final binding = kOpenRouterTts;
      for (final bad in [
        '',
        'openai/gpt-4o-mini-tts',
        'google/gemini-9.9-tts',
        'google/gemini-3.8-flash',
        'heygen/heygen-voice-1',
        'elevenlabs/eleven-v3',
        'microsoft/mai-voice-2',
        'google/gemini-3.8-flash-lite-tts/../x',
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
        await expectLater(
          binding.voices(model: bad),
          throwsA(
            isA<TtsException>().having((error) => error.code, 'code', 'failed'),
          ),
          reason: bad,
        );
      }
      for (final bad in ['', 'a b', 'Kore/path', 'a?b=1', 'x' * 65]) {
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
    });

    test(
      'voices are the table voices, language only where the page states it',
      () async {
        final binding = kOpenRouterTts;
        final gemini38 = await binding.voices(model: _defaultModel);
        expect(gemini38, hasLength(30));
        expect(gemini38.first.id, 'Zephyr');
        expect(gemini38.firstWhere((voice) => voice.id == 'Kore').languages, [
          'ar-EG',
          'ar',
          'en',
        ]);
        expect(
          gemini38.singleWhere((voice) => voice.id == 'Kore').gender,
          'female',
        );

        final gemini25 = await binding.voices(
          model: 'google/gemini-2.5-flash-tts',
        );
        expect(gemini25, hasLength(30));
        expect(gemini25.first.languages, isEmpty);
        expect(
          gemini25.singleWhere((voice) => voice.id == 'Puck').gender,
          'male',
        );

        final mai = await binding.voices(model: _maiModel);
        expect(mai, hasLength(97));
        expect(mai.every((voice) => voice.gender == null), isTrue);
        final us = mai.firstWhere((voice) => voice.id == _maiVoice);
        expect(us.languages, containsAll(['en-US', 'en']));
        expect(
          mai.any((voice) => voice.languages.contains('ar-EG')),
          isFalse,
          reason: 'no Arabic or Egyptian locale is advertised for MAI-Voice',
        );
      },
    );

    test('the key check is the documented GET /api/v1/key', () {
      final spec = kOpenRouterTts.keyCheckRequest(apiKey: _key);
      expect(spec.path, '/api/v1/key');
      expect(spec.query, isEmpty);
      expect(spec.headers, {'authorization': 'Bearer $_key'});
    });
  });

  group('engine with the OpenRouter binding', () {
    test(
      'posts pcm for each sentence and passes the sound to the owner',
      () async {
        final transport = _FakeTransport();
        final engine = _engine(
          providerId: 'or-speak-1',
          model: _defaultModel,
          voice: 'Kore',
          transport: transport,
        );
        final received = <List<int>>[];
        final sentences = ['first sentence', 'second sentence'];
        for (var i = 0; i < sentences.length; i++) {
          final bytes = <int>[];
          final done = Completer<void>();
          engine
              .speak(sentences[i], id: 'sentence-$i')
              .listen(bytes.addAll, onDone: done.complete);
          await Future<void>.delayed(Duration.zero);
          await Future<void>.delayed(Duration.zero);
          final stream = transport.streams[i];
          stream.controller.add([i + 1, 0, i + 3, 0]);
          await stream.controller.close();
          await done.future.timeout(const Duration(seconds: 2));
          received.add(bytes);
        }

        expect(transport.calls, hasLength(2));
        for (var i = 0; i < sentences.length; i++) {
          final call = transport.calls[i];
          expect(
            call.uri.toString(),
            'https://openrouter.ai/api/v1/audio/speech',
          );
          expect(call.headers['authorization'], 'Bearer $_key');
          expect(call.requiresCompleteHttpFrame, isTrue);
          expect(call.requiredContentType, 'audio/pcm');
          expect(jsonDecode(utf8.decode(call.body)), {
            'model': _defaultModel,
            'input': sentences[i],
            'voice': 'Kore',
            'response_format': 'pcm',
            'stream_format': 'audio',
            'output_delivery': 'stream',
          });
        }
        expect(received, [
          [1, 0, 3, 0],
          [2, 0, 4, 0],
        ]);
      },
    );

    test(
      'a model or voice outside the table is refused before any request',
      () async {
        for (final entry in <({String model, String voice})>[
          (model: _defaultModel, voice: 'NotAVoice'),
          (model: _defaultModel, voice: _maiVoice),
          (model: 'google/gemini-9.9-tts', voice: 'Kore'),
          (model: 'heygen/heygen-voice-1', voice: 'nadine'),
        ]) {
          final transport = _FakeTransport();
          final engine = _engine(
            providerId: 'or-refuse-1',
            model: entry.model,
            voice: entry.voice,
            transport: transport,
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
            reason: '${entry.model} / ${entry.voice}',
          );
          expect(transport.calls, isEmpty, reason: entry.model);
        }
      },
    );

    test(
      'one real request carries the key only in the pinned header',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final seen = <({String target, String? authorization, Object? body})>[];
        server.listen((incoming) async {
          seen.add((
            target: incoming.uri.toString(),
            authorization: incoming.headers.value('authorization'),
            body: await utf8.decoder.bind(incoming).join(),
          ));
          incoming.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType('audio', 'pcm')
            ..contentLength = 4
            ..add([1, 2, 3, 4]);
          await incoming.response.close();
        });

        final engine = _engine(
          providerId: 'or-head-1',
          model: _defaultModel,
          voice: 'Kore',
          transport: _PortRewritingTransport(server.port),
        );
        final received = <int>[];
        await engine.speak('sentence', id: 'one').forEach(received.addAll);

        expect(received, [1, 2, 3, 4]);
        expect(seen, hasLength(1));
        expect(seen.single.target, '/api/v1/audio/speech');
        expect(seen.single.authorization, 'Bearer $_key');
        expect(seen.single.body, isNot(contains(_key)));
        final body = jsonDecode(seen.single.body! as String) as Map;
        expect(body['voice'], 'Kore');
      },
    );

    test(
      'a complete 200 that is not audio/pcm gives no sound and no done',
      () async {
        for (final type in <String>[
          'application/json',
          'audio/mpeg',
          'text/event-stream',
        ]) {
          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          addTearDown(() => server.close(force: true));
          server.listen((incoming) async {
            await incoming.drain<void>();
            final body = utf8.encode('{"audio":"not pcm"}');
            incoming.response
              ..statusCode = HttpStatus.ok
              ..headers.set('content-type', type)
              ..contentLength = body.length
              ..add(body);
            await incoming.response.close();
          });

          final engine = _engine(
            providerId: 'or-type-1',
            model: _defaultModel,
            voice: 'Kore',
            transport: _PortRewritingTransport(server.port),
          );
          final owner = ReadAloudSessionOwner(engine: () => engine);
          final sent = <({String event, Map<String, dynamic> payload})>[];
          owner.speak(
            client: 'a',
            requestId: 'one',
            text: 'sentence',
            voice: TtsVoice.female,
            emit: (event, payload) async =>
                sent.add((event: event, payload: payload)),
          );
          for (var i = 0; i < 100 && sent.isEmpty; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }

          expect(
            sent.where((event) => event.event.endsWith('.audio')),
            isEmpty,
            reason: type,
          );
          expect(
            sent.where((event) => event.event.endsWith('.done')),
            isEmpty,
            reason: type,
          );
          expect(sent, hasLength(1), reason: type);
          expect(sent.single.event, endsWith('.error'), reason: type);
          expect(sent.single.payload['code'], 'failed', reason: type);
          expect(
            sent.single.payload.toString(),
            isNot(contains(_key)),
            reason: type,
          );
        }
      },
    );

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
                        'HTTP/1.1 200 OK\r\nContent-Type: audio/pcm\r\n'
                        'Content-Length: 8\r\nConnection: close\r\n\r\n',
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

      final engine = _engine(
        providerId: 'or-cut-1',
        model: _defaultModel,
        voice: 'Kore',
        transport: _PortRewritingTransport(server.port),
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

    test(
      'HTTP 401 and 402 fail, HTTP 429 is limit, none echoing the key',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        var status = HttpStatus.unauthorized;
        server.listen((incoming) async {
          await incoming.drain<void>();
          incoming.response
            ..statusCode = status
            ..write('{"error":"$_key"}');
          await incoming.response.close();
        });

        Future<TtsException> run(String providerId) async {
          final engine = _engine(
            providerId: providerId,
            model: _defaultModel,
            voice: 'Kore',
            transport: _PortRewritingTransport(server.port),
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
      },
    );
  });
}

/// The shared transport, with only the loopback port swapped in so the one
/// fixed path and the production framing and media-type rules stay under test.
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
      requiredContentType: call.requiredContentType,
    ),
  );
}
