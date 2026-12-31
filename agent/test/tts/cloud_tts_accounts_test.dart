/// Task 1383: ElevenLabs and Cartesia read-aloud bindings, the account voice
/// list (one bounded cached GET, ordered Arabic first, Egyptian before other
/// Arabic), refused unlisted voices before a paid request, raw PCM bodies,
/// bad voice ids, cut bodies, 401, 429, and a key that stays out of every log,
/// URL and error. Fixtures only: no live or paid request.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:sanad_agent/infrastructure/stt/cloud_provider_directory.dart';
import 'package:sanad_agent/infrastructure/tts/cloud_tts_bindings.dart';
import 'package:sanad_agent/infrastructure/tts/cloud_tts_engine.dart';
import 'package:sanad_agent/infrastructure/tts/tts_engine.dart';
import 'package:sanad_agent/interfaces/runtime/read_aloud_session_owner.dart';
import 'package:test/test.dart';

const _key = 'voice-account-test-key-never-logged';

class _VoiceDirectory implements CloudProviderDirectory {
  _VoiceDirectory({required this.providerId, required this.templateId});

  final String providerId;
  final String templateId;
  static const String key = _key;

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
      providerId == this.providerId ? key : null;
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

Future<({List<int> bytes, Object? error, int connections, int requests})>
_runRaw(HttpResponseFixture fixture) async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  var connections = 0;
  var requests = 0;
  final sockets = <Socket>[];
  server.listen((socket) {
    connections++;
    sockets.add(socket);
    var sent = false;
    final buffer = <int>[];
    socket.listen(
      (data) {
        if (sent) return;
        buffer.addAll(data);
        final text = latin1.decode(buffer);
        final headerEnd = text.indexOf('\r\n\r\n');
        if (headerEnd < 0) return;
        final match = RegExp(
          r'content-length:\s*(\d+)',
          caseSensitive: false,
        ).firstMatch(text.substring(0, headerEnd));
        final bodyLength = match == null ? 0 : int.parse(match.group(1)!);
        if (buffer.length < headerEnd + 4 + bodyLength) return;
        sent = true;
        requests++;
        unawaited(() async {
          try {
            socket.add(fixture.bytes);
            await socket.flush();
            await socket.close();
          } catch (_) {}
        }());
      },
      onError: (_) {},
      onDone: () {},
    );
  });
  final stream = HttpCloudTtsTransport().open(
    CloudTtsCall(
      uri: Uri.parse('http://127.0.0.1:${server.port}/tts'),
      headers: const {'x-test': '1'},
      body: utf8.encode('{}'),
      requiresCompleteHttpFrame: true,
    ),
  );
  final bytes = <int>[];
  Object? error;
  try {
    await for (final chunk in stream.bytes) {
      bytes.addAll(chunk);
    }
  } catch (caught) {
    error = caught;
  }
  await Future<void>.delayed(const Duration(milliseconds: 20));
  for (final socket in sockets) {
    socket.destroy();
  }
  await server.close();
  return (
    bytes: bytes,
    error: error,
    connections: connections,
    requests: requests,
  );
}

typedef HttpResponseFixture = ({List<int> bytes});

void main() {
  group('ElevenLabs binding', () {
    test('asks the documented path, header, format and body', () {
      final binding = kElevenLabsTts;
      expect(binding.templateId, kElevenLabsTemplateId);
      expect(binding.origin, 'https://api.elevenlabs.io');
      expect(binding.models.map((model) => model.id), [
        'eleven_v4',
        'eleven_v4_turbo',
        'eleven_v3',
        'eleven_multilingual_v2',
        'eleven_flash_v2_5',
      ]);
      expect(binding.defaultModel, 'eleven_v4');
      expect(binding.maxCharacters, 2000);

      final spec = binding.request(
        apiKey: _key,
        model: 'eleven_v4',
        voice: 'voice-ar-eg',
        text: 'sentence',
      );
      expect(spec.path, '/v1/text-to-speech/voice-ar-eg');
      expect(spec.query, {'output_format': 'pcm_24000'});
      expect(spec.headers, {
        'content-type': 'application/json',
        'xi-api-key': _key,
      });
      expect(spec.body, {'text': 'sentence', 'model_id': 'eleven_v4'});
      expect(spec.query.values.join(), isNot(contains(_key)));
    });

    test('refuses a voice id that is not one strict path segment', () {
      final binding = kElevenLabsTts;
      for (final bad in [
        '',
        '../user',
        'a/b',
        'a?b=1',
        'a#b',
        'a b',
        'a.b',
        'a%2Fb',
        'x' * 65,
      ]) {
        expect(
          () => binding.request(
            apiKey: _key,
            model: 'eleven_v4',
            voice: bad,
            text: 'sentence',
          ),
          throwsA(
            isA<TtsException>().having((error) => error.code, 'code', 'failed'),
          ),
          reason: bad,
        );
      }
      expect(
        binding.request(
          apiKey: _key,
          model: 'eleven_v4',
          voice: 'A_b-123',
          text: 'sentence',
        ).path,
        '/v1/text-to-speech/A_b-123',
      );
      expect(
        binding.offers(model: 'eleven_v4', voice: 'a/b'),
        isFalse,
        reason: 'a malformed id is never offered',
      );
      expect(binding.offers(model: 'eleven_v4', voice: 'A_b-123'), isTrue);
      expect(binding.offers(model: 'no-model', voice: 'A_b-123'), isFalse);
    });

    test('the key check is the one-voice list GET, not user info', () {
      final spec = kElevenLabsTts.keyCheckRequest(apiKey: _key);
      expect(spec.path, '/v2/voices');
      expect(spec.query, {'page_size': '1'});
      expect(spec.headers, {'xi-api-key': _key});
      expect(kElevenLabsTts.requiresCompleteHttpFrame, isTrue);
      expect(kCartesiaTts.requiresCompleteHttpFrame, isTrue);
      expect(kGeminiTts.requiresCompleteHttpFrame, isFalse);
    });
  });

  group('Cartesia binding', () {
    test('asks the documented headers, raw 24 kHz format and body', () {
      final binding = kCartesiaTts;
      expect(binding.templateId, kCartesiaTemplateId);
      expect(binding.origin, 'https://api.cartesia.ai');
      expect(binding.models.map((model) => model.id), [
        'sonic-3.6',
        'sonic-3.5',
        'sonic-3',
        'sonic-latest',
      ]);
      expect(binding.defaultModel, 'sonic-3.6');
      expect(binding.maxCharacters, 2000);

      final spec = binding.request(
        apiKey: _key,
        model: 'sonic-3.6',
        voice: '9cbad5f7-fbf6-4416-a22f-1ecc75ad40a2',
        text: 'sentence',
      );
      expect(spec.path, '/tts/bytes');
      expect(spec.query, isEmpty);
      expect(spec.headers, {
        'content-type': 'application/json',
        'X-API-Key': _key,
        'Cartesia-Version': '2026-08-14',
      });
      expect(spec.body, {
        'model_id': 'sonic-3.6',
        'transcript': 'sentence',
        'voice': {'id': '9cbad5f7-fbf6-4416-a22f-1ecc75ad40a2'},
        'output_format': {
          'container': 'raw',
          'encoding': 'pcm_s16le',
          'sample_rate': 24000,
        },
      });
      expect(jsonEncode(spec.body), isNot(contains(_key)));
    });

    test('refuses an empty or malformed voice id', () {
      final binding = kCartesiaTts;
      for (final bad in ['', 'a b', 'a/b', 'a?b', 'x' * 65]) {
        expect(
          () => binding.request(
            apiKey: _key,
            model: 'sonic-3.6',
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
  });

  group('account voices', () {
    test('ElevenLabs lists once with the documented GET, Arabic first', () async {
      final calls = <({Uri uri, Map<String, String> headers})>[];
      Future<CloudTtsGetAnswer> get(
        Uri uri,
        Map<String, String> headers,
      ) async {
        calls.add((uri: uri, headers: headers));
        return CloudTtsGetAnswer(
          200,
          _utf8Json(_fixture('elevenlabs_voices.json')),
        );
      }

      final now = DateTime.utc(2027, 1, 1, 12);
      final voices = await kElevenLabsTts.voices(
        apiKey: _key,
        providerId: 'el-list-1',
        get: get,
        now: () => now,
      );

      expect(calls, hasLength(1));
      expect(calls.single.uri.toString(), 'https://api.elevenlabs.io/v2/voices?page_size=100');
      expect(calls.single.uri.toString(), isNot(contains(_key)));
      expect(calls.single.headers, {'xi-api-key': _key});
      expect(voices.map((voice) => voice.id), [
        'voice-ar-eg',
        'voice-ar-eg-2',
        'voice-ar-gulf',
        'voice-en',
        'voice-en-2',
      ]);
      final egyptian = voices.firstWhere((voice) => voice.id == 'voice-ar-eg');
      expect(egyptian.name, 'Nour');
      expect(egyptian.languages, containsAll(['ar', 'Egyptian']));
      expect(egyptian.gender, 'female');

      // A second ask inside the short window makes no request.
      await kElevenLabsTts.voices(
        apiKey: _key,
        providerId: 'el-list-1',
        get: get,
        now: () => now.add(const Duration(minutes: 1)),
      );
      expect(calls, hasLength(1));

      // After the window it asks once again.
      await kElevenLabsTts.voices(
        apiKey: _key,
        providerId: 'el-list-1',
        get: get,
        now: () => now.add(kCloudTtsVoiceCacheTtl + const Duration(seconds: 1)),
      );
      expect(calls, hasLength(2));
    });

    test('Cartesia lists once with the documented GET, Arabic first', () async {
      final calls = <({Uri uri, Map<String, String> headers})>[];
      Future<CloudTtsGetAnswer> get(
        Uri uri,
        Map<String, String> headers,
      ) async {
        calls.add((uri: uri, headers: headers));
        return CloudTtsGetAnswer(
          200,
          _utf8Json(_fixture('cartesia_voices.json')),
        );
      }

      final voices = await kCartesiaTts.voices(
        apiKey: _key,
        providerId: 'ca-list-1',
        get: get,
        now: () => DateTime.utc(2027, 1, 1, 12),
      );

      expect(calls, hasLength(1));
      expect(calls.single.uri.toString(), 'https://api.cartesia.ai/voices?limit=100');
      expect(calls.single.uri.toString(), isNot(contains(_key)));
      expect(calls.single.headers, {
        'X-API-Key': _key,
        'Cartesia-Version': '2026-08-14',
      });
      expect(voices.map((voice) => voice.id), [
        'v-ar-eg',
        'v-ar-msa',
        'v-ar-kh',
        'v-en',
      ]);
      final egyptian = voices.firstWhere((voice) => voice.id == 'v-ar-eg');
      expect(egyptian.name, 'Salma');
      expect(egyptian.languages, containsAll(['ar', 'egyptian-arabic', 'ar-EG']));
      expect(egyptian.gender, 'feminine');
    });

    test('both cap the returned list and keep the order', () async {
      for (final entry in <String, CloudTtsBinding>{
        'elevenlabs': kElevenLabsTts,
        'cartesia': kCartesiaTts,
      }.entries) {
        final voices = <Map<String, dynamic>>[
          for (var i = 0; i < 120; i++)
            if (entry.key == 'elevenlabs')
              {
                'voice_id': 'v-$i',
                'name': 'Voice $i',
                'labels': {'language': 'en', 'gender': 'female'},
              }
            else
              {
                'id': 'v-$i',
                'name': 'Voice $i',
                'language': 'en',
                'gender': 'feminine',
                'accents': const [],
              },
          if (entry.key == 'elevenlabs')
            {
              'voice_id': 'v-eg',
              'name': 'Egyptian',
              'labels': {'language': 'ar', 'accent': 'Egyptian'},
            }
          else
            {
              'id': 'v-eg',
              'name': 'Egyptian',
              'language': 'ar',
              'gender': 'feminine',
              'accents': [
                {
                  'accent': 'egyptian-arabic',
                  'locale': 'ar-EG',
                  'is_native': true,
                },
              ],
            },
        ];
        final body = entry.key == 'elevenlabs'
            ? {'voices': voices}
            : {'data': voices};
        var calls = 0;
        final listed = await entry.value.voices(
          apiKey: _key,
          providerId: '${entry.key}-cap-1',
          get: (uri, headers) async {
            calls++;
            return CloudTtsGetAnswer(200, _utf8Json(body));
          },
          now: () => DateTime.utc(2027, 1, 1, 12),
        );
        expect(calls, 1, reason: entry.key);
        expect(listed, hasLength(kCloudTtsVoiceListCap), reason: entry.key);
        expect(listed.first.id, 'v-eg', reason: entry.key);
        expect(listed[1].id, 'v-0', reason: entry.key);
      }
    });

    test('list failures name limit or status and never the key', () async {
      Future<CloudTtsGetAnswer> status(int code) async =>
          CloudTtsGetAnswer(code, utf8.encode('{"error":"$_key"}'));

      await expectLater(
        kElevenLabsTts.voices(
          apiKey: _key,
          providerId: 'el-429',
          get: (uri, headers) => status(429),
          now: () => DateTime.utc(2027, 1, 1, 12),
        ),
        throwsA(
          isA<TtsException>()
              .having((error) => error.code, 'code', 'limit')
              .having((error) => error.message, 'message', isNot(contains(_key))),
        ),
      );
      await expectLater(
        kCartesiaTts.voices(
          apiKey: _key,
          providerId: 'ca-401',
          get: (uri, headers) => status(401),
          now: () => DateTime.utc(2027, 1, 1, 12),
        ),
        throwsA(
          isA<TtsException>()
              .having((error) => error.code, 'code', 'failed')
              .having(
                (error) => error.message,
                'message',
                contains('HTTP 401'),
              )
              .having((error) => error.message, 'message', isNot(contains(_key))),
        ),
      );
    });

    test('overlapping misses for one connection and key share one GET', () async {
      const providerId = 'el-overlap-1390';
      final now = DateTime.utc(2027, 1, 1, 12);
      var calls = 0;
      final gate = Completer<CloudTtsGetAnswer>();
      Future<CloudTtsGetAnswer> get(Uri uri, Map<String, String> headers) {
        calls++;
        return gate.future;
      }

      final first = kElevenLabsTts.voices(
        apiKey: _key,
        providerId: providerId,
        get: get,
        now: () => now,
      );
      final second = kElevenLabsTts.voices(
        apiKey: _key,
        providerId: providerId,
        get: get,
        now: () => now,
      );
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);
      gate.complete(
        CloudTtsGetAnswer(
          200,
          _utf8Json(_fixture('elevenlabs_voices.json')),
        ),
      );
      final both = await Future.wait([first, second]);
      expect(both[0].map((voice) => voice.id), both[1].map((voice) => voice.id));
      expect(calls, 1);

      await kElevenLabsTts.voices(
        apiKey: _key,
        providerId: providerId,
        get: get,
        now: () => now,
      );
      expect(calls, 1);
    });

    test('credentials and connections do not share a list or cache', () async {
      const providerId = 'el-iso-1390';
      const keyA = 'first account';
      const keyB = 'second account';
      final now = DateTime.utc(2027, 1, 1, 12);
      var calls = 0;
      Future<CloudTtsGetAnswer> get(
        Uri uri,
        Map<String, String> headers,
      ) async {
        calls++;
        final key = headers['xi-api-key'];
        final id = key == keyA ? 'voice-a' : 'voice-b';
        return CloudTtsGetAnswer(
          200,
          _utf8Json({
            'voices': [
              {
                'voice_id': id,
                'name': id,
                'labels': const {},
              },
            ],
          }),
        );
      }

      final a = await kElevenLabsTts.voices(
        apiKey: keyA,
        providerId: providerId,
        get: get,
        now: () => now,
      );
      final b = await kElevenLabsTts.voices(
        apiKey: keyB,
        providerId: providerId,
        get: get,
        now: () => now,
      );
      final otherConnection = await kElevenLabsTts.voices(
        apiKey: keyA,
        providerId: '$providerId-other',
        get: get,
        now: () => now,
      );
      final aAgain = await kElevenLabsTts.voices(
        apiKey: keyA,
        providerId: providerId,
        get: get,
        now: () => now,
      );
      expect(calls, 3);
      expect(a.single.id, 'voice-a');
      expect(b.single.id, 'voice-b');
      expect(otherConnection.single.id, 'voice-a');
      expect(aAgain.single.id, 'voice-a');
    });

    test('expired entries leave the cache', () async {
      const firstId = 'el-evict-a-1390';
      const secondId = 'el-evict-b-1390';
      var now = DateTime.utc(2027, 1, 1, 12);
      var calls = 0;
      Future<CloudTtsGetAnswer> get(
        Uri uri,
        Map<String, String> headers,
      ) async {
        calls++;
        return CloudTtsGetAnswer(
          200,
          _utf8Json(_fixture('elevenlabs_voices.json')),
        );
      }

      await kElevenLabsTts.voices(
        apiKey: _key,
        providerId: firstId,
        get: get,
        now: () => now,
      );
      expect(calls, 1);
      now = now.add(kCloudTtsVoiceCacheTtl + const Duration(seconds: 1));
      await kElevenLabsTts.voices(
        apiKey: _key,
        providerId: secondId,
        get: get,
        now: () => now,
      );
      expect(calls, 2);

      // Moving the clock back proves the expired first entry left the map
      // instead of merely being bypassed while still holding its list.
      now = DateTime.utc(2027, 1, 1, 12, 1);
      await kElevenLabsTts.voices(
        apiKey: _key,
        providerId: firstId,
        get: get,
        now: () => now,
      );
      expect(calls, 3);
    });

    test('the list GET has one total deadline and closes the client', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final sockets = <Socket>[];
      var clientClosed = false;
      addTearDown(() async {
        for (final socket in sockets) {
          socket.destroy();
        }
        await server.close();
      });
      server.listen((socket) {
        sockets.add(socket);
        var started = false;
        var stopped = false;
        socket.listen(
          (data) {
            if (started || !latin1.decode(data).contains('\r\n\r\n')) return;
            started = true;
            unawaited(() async {
              try {
                socket.add(
                  utf8.encode(
                    'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n1\r\n{\r\n',
                  ),
                );
                await socket.flush();
                for (var i = 0; i < 60 && !stopped; i++) {
                  await Future<void>.delayed(const Duration(milliseconds: 50));
                  socket.add(utf8.encode('1\r\n \r\n'));
                  await socket.flush();
                }
              } catch (_) {
                stopped = true;
              }
            }());
          },
          onDone: () {
            stopped = true;
            clientClosed = true;
          },
          onError: (_) {
            stopped = true;
            clientClosed = true;
          },
        );
      });

      final watch = Stopwatch()..start();
      await expectLater(
        httpCloudTtsGet(
          Uri.parse('http://127.0.0.1:${server.port}/voices'),
          const {},
          deadline: const Duration(milliseconds: 150),
        ),
        throwsA(
          isA<TtsException>().having((error) => error.code, 'code', 'failed'),
        ),
      );
      watch.stop();
      expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
      for (var i = 0; i < 50 && !clientClosed; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(clientClosed, isTrue);
    });
  });

  group('engine with account bindings', () {
    Future<CloudTtsGetAnswer> voiceList(
      CloudTtsBinding binding, {
      List<String>? overrideIds,
    }) async {
      if (overrideIds != null) {
        return CloudTtsGetAnswer(
          200,
          _utf8Json(
            binding.templateId == kElevenLabsTemplateId
                ? {
                    'voices': [
                      for (final id in overrideIds)
                        {
                          'voice_id': id,
                          'name': id,
                          'labels': const {},
                        },
                    ],
                  }
                : {
                    'data': [
                      for (final id in overrideIds)
                        {'id': id, 'name': id, 'accents': const []},
                    ],
                  },
          ),
        );
      }
      return CloudTtsGetAnswer(
        200,
        _utf8Json(
          _fixture(
            binding.templateId == kElevenLabsTemplateId
                ? 'elevenlabs_voices.json'
                : 'cartesia_voices.json',
          ),
        ),
      );
    }

    test('ElevenLabs raw PCM reaches the owner with the right request', () async {
      final transport = _FakeTransport();
      final directory = _VoiceDirectory(
        providerId: 'el-speak-1',
        templateId: kElevenLabsTemplateId,
      );
      var listCalls = 0;
      final engine = CloudTtsEngine(
        binding: kElevenLabsTts,
        providers: directory,
        providerId: 'el-speak-1',
        model: 'eleven_v4',
        voice: 'voice-ar-eg',
        transport: transport,
        voiceListGet: (uri, headers) async {
          listCalls++;
          return voiceList(kElevenLabsTts);
        },
        now: () => DateTime.utc(2027, 1, 1, 12),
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
        'https://api.elevenlabs.io/v1/text-to-speech/voice-ar-eg?output_format=pcm_24000',
      );
      expect(call.uri.toString(), isNot(contains(_key)));
      expect(call.headers['xi-api-key'], _key);
      expect(call.requiresCompleteHttpFrame, isTrue);
      expect(call.headers['content-type'], 'application/json');
      final body = jsonDecode(utf8.decode(call.body)) as Map<String, dynamic>;
      expect(body, {'text': 'sentence', 'model_id': 'eleven_v4'});
      expect(utf8.decode(call.body), isNot(contains(_key)));

      final stream = transport.streams.single;
      stream.controller.add([1, 2, 3, 4]);
      stream.controller.add([5, 6]);
      await stream.controller.close();
      await done.future.timeout(const Duration(seconds: 2));
      expect(received, [1, 2, 3, 4, 5, 6]);
      expect(transport.calls, hasLength(1));
    });

    test('Cartesia raw PCM reaches the owner with the right request', () async {
      final transport = _FakeTransport();
      const voiceId = 'v-ar-eg';
      final directory = _VoiceDirectory(
        providerId: 'ca-speak-1',
        templateId: kCartesiaTemplateId,
      );
      final engine = CloudTtsEngine(
        binding: kCartesiaTts,
        providers: directory,
        providerId: 'ca-speak-1',
        model: 'sonic-3.6',
        voice: voiceId,
        transport: transport,
        voiceListGet: (uri, headers) async => voiceList(kCartesiaTts),
        now: () => DateTime.utc(2027, 1, 1, 12),
      );
      final received = <int>[];
      final done = Completer<void>();
      engine
          .speak('sentence', id: 'one')
          .listen(received.addAll, onDone: done.complete);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      final call = transport.calls.single;
      expect(call.uri.toString(), 'https://api.cartesia.ai/tts/bytes');
      expect(call.uri.toString(), isNot(contains(_key)));
      expect(call.headers['X-API-Key'], _key);
      expect(call.requiresCompleteHttpFrame, isTrue);
      expect(call.headers['Cartesia-Version'], '2026-08-14');
      final body = jsonDecode(utf8.decode(call.body)) as Map<String, dynamic>;
      expect(body['model_id'], 'sonic-3.6');
      expect(body['transcript'], 'sentence');
      expect(body['voice'], {'id': voiceId});
      expect(body['output_format'], {
        'container': 'raw',
        'encoding': 'pcm_s16le',
        'sample_rate': 24000,
      });
      expect(utf8.decode(call.body), isNot(contains(_key)));

      transport.streams.single.controller.add([7, 8, 9, 10]);
      await transport.streams.single.controller.close();
      await done.future.timeout(const Duration(seconds: 2));
      expect(received, [7, 8, 9, 10]);
    });

    test('a voice not in the account list is refused before a paid POST', () async {
      final transport = _FakeTransport();
      final directory = _VoiceDirectory(
        providerId: 'el-not-listed-1',
        templateId: kElevenLabsTemplateId,
      );
      final engine = CloudTtsEngine(
        binding: kElevenLabsTts,
        providers: directory,
        providerId: 'el-not-listed-1',
        model: 'eleven_v4',
        voice: 'not-listed',
        transport: transport,
        voiceListGet: (uri, headers) async => voiceList(kElevenLabsTts),
        now: () => DateTime.utc(2027, 1, 1, 12),
      );
      await expectLater(
        engine.speak('sentence', id: 'one').drain<void>(),
        throwsA(
          isA<TtsException>().having((error) => error.code, 'code', 'failed'),
        ),
      );
      expect(transport.calls, isEmpty);
    });

    test('a bad voice id is refused before any request at all', () async {
      final transport = _FakeTransport();
      final directory = _VoiceDirectory(
        providerId: 'el-bad-id-1',
        templateId: kElevenLabsTemplateId,
      );
      var listCalls = 0;
      final engine = CloudTtsEngine(
        binding: kElevenLabsTts,
        providers: directory,
        providerId: 'el-bad-id-1',
        model: 'eleven_v4',
        voice: '../user',
        transport: transport,
        voiceListGet: (uri, headers) async {
          listCalls++;
          return voiceList(kElevenLabsTts);
        },
        now: () => DateTime.utc(2027, 1, 1, 12),
      );
      await expectLater(
        engine.speak('sentence', id: 'one').drain<void>(),
        throwsA(
          isA<TtsException>().having((error) => error.code, 'code', 'failed'),
        ),
      );
      expect(listCalls, 0);
      expect(transport.calls, isEmpty);
    });

    test('a cut raw body fails and is never posted twice', () async {
      for (final entry in <String, CloudTtsBinding>{
        'el-cut-1': kElevenLabsTts,
        'ca-cut-1': kCartesiaTts,
      }.entries) {
        final transport = _FakeTransport();
        final directory = _VoiceDirectory(
          providerId: entry.key,
          templateId: entry.value.templateId,
        );
        final voice = entry.value.templateId == kElevenLabsTemplateId
            ? 'voice-ar-eg'
            : 'v-ar-eg';
        final engine = CloudTtsEngine(
          binding: entry.value,
          providers: directory,
          providerId: entry.key,
          model: entry.value.defaultModel,
          voice: voice,
          transport: transport,
          voiceListGet: (uri, headers) async => voiceList(entry.value),
          now: () => DateTime.utc(2027, 1, 1, 12),
        );
        final errors = <Object>[];
        final done = Completer<void>();
        engine.speak('sentence', id: 'one').listen(
          (_) {},
          onError: errors.add,
          onDone: done.complete,
        );
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);
        transport.streams.single.controller.add([1, 2, 3]);
        await transport.streams.single.controller.close();
        await done.future.timeout(const Duration(seconds: 2));
        expect(errors, hasLength(1), reason: entry.key);
        expect(
          (errors.single as TtsException).code,
          'failed',
          reason: entry.key,
        );
        expect(transport.calls, hasLength(1), reason: entry.key);
      }
    });

    test('the key stays out of every log, URL, body and error', () async {
      final previousLevel = Logger.root.level;
      Logger.root.level = Level.ALL;
      final records = <LogRecord>[];
      final logs = Logger.root.onRecord.listen(records.add);
      addTearDown(() async {
        Logger.root.level = previousLevel;
        await logs.cancel();
      });

      final transport = _FakeTransport();
      final directory = _VoiceDirectory(
        providerId: 'ca-key-log-1',
        templateId: kCartesiaTemplateId,
      );
      final engine = CloudTtsEngine(
        binding: kCartesiaTts,
        providers: directory,
        providerId: 'ca-key-log-1',
        model: 'sonic-3.6',
        voice: 'v-ar-eg',
        transport: transport,
        voiceListGet: (uri, headers) async {
          expect(uri.toString(), isNot(contains(_key)));
          expect(headers['X-API-Key'], _key);
          return voiceList(kCartesiaTts);
        },
        now: () => DateTime.utc(2027, 1, 1, 12),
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
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      transport.streams.single.controller.addError(
        const TtsException('limit', 'voice limit reached'),
      );
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(sent.last.event, endsWith('error'));
      expect(sent.last.payload['code'], 'limit');
      expect(
        records.map((record) => record.message).join('\n'),
        isNot(contains(_key)),
      );
      expect(
        transport.calls.single.uri.toString(),
        isNot(contains(_key)),
      );
      expect(
        utf8.decode(transport.calls.single.body),
        isNot(contains(_key)),
      );
    });

    test('raw answers need a complete HTTP frame through loopback', () async {
      final pcm = [1, 2, 3, 4];
      final compressed = gzip.encode(pcm);
      List<int> bytes(String text) => utf8.encode(text);
      final cases = <String, ({List<int> bytes, bool complete})>{
        'complete content-length': (
          bytes:
              bytes(
                'HTTP/1.1 200 OK\r\nContent-Length: 4\r\nConnection: close\r\n\r\n',
              ) +
              pcm,
          complete: true,
        ),
        'complete gzip with compressed content-length': (
          bytes:
              bytes(
                'HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: ${compressed.length}\r\nConnection: close\r\n\r\n',
              ) +
              compressed,
          complete: true,
        ),
        'gzip with complete decoded PCM but short HTTP frame': (
          bytes:
              bytes(
                'HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: ${compressed.length + 2}\r\nConnection: close\r\n\r\n',
              ) +
              compressed,
          complete: false,
        ),
        'content-length cut at an even boundary': (
          bytes:
              bytes(
                'HTTP/1.1 200 OK\r\nContent-Length: 8\r\nConnection: close\r\n\r\n',
              ) +
              pcm,
          complete: false,
        ),
        'complete chunked': (
          bytes:
              bytes(
                'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n4\r\n',
              ) +
              pcm +
              bytes('\r\n0\r\n\r\n'),
          complete: true,
        ),
        'chunked cut at an even boundary': (
          bytes:
              bytes(
                'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n4\r\n',
              ) +
              pcm,
          complete: false,
        ),
        'close-delimited with no length or chunk end': (
          bytes:
              bytes('HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n') + pcm,
          complete: false,
        ),
      };
      for (final entry in cases.entries) {
        final run = await _runRaw((bytes: entry.value.bytes));
        expect(run.connections, 1, reason: entry.key);
        expect(run.requests, 1, reason: entry.key);
        if (entry.value.complete) {
          expect(run.error, isNull, reason: entry.key);
          expect(run.bytes, pcm, reason: entry.key);
        } else {
          expect(run.error, isA<TtsException>(), reason: entry.key);
          expect(
            (run.error as TtsException).code,
            'failed',
            reason: entry.key,
          );
        }
      }
    });

    test('HTTP 401 is failed and HTTP 429 is limit at the transport', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var status = HttpStatus.unauthorized;
      server.listen((incoming) async {
        incoming.response
          ..statusCode = status
          ..write('{"error":"$_key"}');
        await incoming.response.close();
      });

      Future<TtsException> run() async {
        final stream = HttpCloudTtsTransport().open(
          CloudTtsCall(
            uri: Uri.parse('http://${server.address.address}:${server.port}/tts/bytes'),
            headers: const {kCartesiaTtsApiKeyHeader: _key},
            body: utf8.encode('{}'),
          ),
        );
        try {
          await stream.bytes.drain<void>();
        } on TtsException catch (error) {
          return error;
        }
        throw StateError('expected a failure');
      }

      final unauthorized = await run();
      expect(unauthorized.code, 'failed');
      expect(unauthorized.message, contains('HTTP 401'));
      expect(unauthorized.message, isNot(contains(_key)));
      status = HttpStatus.tooManyRequests;
      final limited = await run();
      expect(limited.code, 'limit');
      expect(limited.message, isNot(contains(_key)));
    });
  });
}
