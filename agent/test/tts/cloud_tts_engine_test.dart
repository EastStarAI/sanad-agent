/// Task 1374: the cloud read-aloud engine behind a small binding: the Gemini
/// SSE fixture, one raw PCM fixture binding (test only), unchanged PCM across
/// chunk borders, the key out of every log/URL/error, redirect refusal, cancel,
/// 429, missing key, and success only with sound plus the provider's end.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:sanad_agent/infrastructure/stt/cloud_provider_directory.dart';
import 'package:sanad_agent/infrastructure/tts/cloud_tts_bindings.dart';
import 'package:sanad_agent/infrastructure/tts/cloud_tts_engine.dart';
import 'package:sanad_agent/infrastructure/tts/tts_engine.dart';
import 'package:sanad_agent/interfaces/runtime/read_aloud_session_owner.dart';
import 'package:test/test.dart';

const _key = 'gemini-test-key-never-logged';

class _Directory implements CloudProviderDirectory {
  _Directory({this.key = _key, this.templateId = 'gemini'});

  final String? key;
  final String templateId;

  @override
  CloudProviderRecord? find(String providerId) => providerId == 'conn-1'
      ? CloudProviderRecord(
          id: providerId,
          templateId: templateId,
          displayName: 'Voice',
        )
      : null;

  @override
  String? apiKey(String providerId) => providerId == 'conn-1' ? key : null;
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

/// A second binding with its own origin, path, query, Bearer header and raw
/// binary answer: it exists only in this test to prove the seam.
class _RawPcmBinding implements CloudTtsBinding {
  const _RawPcmBinding();

  @override
  String get templateId => 'raw-pcm-fixture';

  @override
  String get origin => 'https://raw.example.test';

  @override
  int get maxCharacters => 2000;

  @override
  String get defaultModel => 'raw-model';

  @override
  String get defaultVoice => 'raw-voice';

  @override
  List<CloudTtsModel> get models => const [
    (id: 'raw-model', name: 'Raw PCM Fixture'),
  ];

  List<CloudTtsVoice> get _staticVoices => const [
    (id: 'raw-voice', name: 'Raw Voice', languages: ['ar-EG'], gender: null),
  ];

  @override
  Future<List<CloudTtsVoice>> voices({
    String? apiKey,
    String? providerId,
    String? model,
    CloudTtsGet? get,
    DateTime Function()? now,
  }) async => _staticVoices;

  @override
  bool get listsAccountVoices => false;

  @override
  bool get requiresCompleteHttpFrame => false;

  @override
  bool acceptsLanguage({required String voice, required String text}) => true;

  @override
  CloudTtsGetSpec keyCheckRequest({required String apiKey}) => CloudTtsGetSpec(
    path: '/key',
    headers: {'authorization': 'Bearer $apiKey'},
  );

  @override
  bool offers({required String model, String? voice}) =>
      model == 'raw-model' && (voice == null || voice == 'raw-voice');

  @override
  CloudTtsRequestSpec request({
    required String apiKey,
    required String model,
    required String voice,
    required String text,
  }) => CloudTtsRequestSpec(
    path: '/tts',
    query: const {'format': 'pcm', 'rate': '24000'},
    headers: {
      'authorization': 'Bearer $apiKey',
      'content-type': 'application/json',
    },
    body: {'model': model, 'voice': voice, 'text': text},
  );

  @override
  CloudTtsDecoder decoder() => const _RawPcmDecoder();
}

class _RawPcmDecoder implements CloudTtsDecoder {
  const _RawPcmDecoder();

  @override
  List<Uint8List> add(List<int> bytes) =>
      bytes.isEmpty ? const [] : [Uint8List.fromList(bytes)];

  @override
  void close() {}
}

List<int> _fixture() =>
    File('test/tts/fixtures/gemini_sse_stream.txt').readAsBytesSync();

List<int> _sse(Map<String, dynamic> event) =>
    utf8.encode('data: ${jsonEncode(event)}\n\n');

Map<String, dynamic> _audioDelta(String data, {String mime = 'audio/l16'}) => {
  'event_type': 'step.delta',
  'delta': {'type': 'audio', 'mime_type': mime, 'data': data},
};

const Map<String, dynamic> _completed = {
  'event_type': 'interaction.completed',
  'interaction': {'id': 'int_1', 'status': 'completed'},
};

void main() {
  late List<({Object client, String event, Map<String, dynamic> payload})> sent;

  setUp(() => sent = []);

  void speak(ReadAloudSessionOwner owner, String requestId) => owner.speak(
    client: 'a',
    requestId: requestId,
    text: 'sentence',
    voice: TtsVoice.female,
    emit: (event, payload) async =>
        sent.add((client: 'a', event: event, payload: payload)),
  );

  Future<void> settle() async {
    for (var turn = 0; turn < 8; turn++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  List<String> log() => [
    for (final entry in sent)
      '${entry.event.split('.').last} '
          '${entry.payload['seq'] ?? entry.payload['cancelled'] ?? entry.payload['code']}',
  ];

  List<int> soundOf() => [
    for (final entry in sent)
      if (entry.payload['pcm'] case final String encoded)
        ...base64Decode(encoded),
  ];

  CloudTtsEngine engineFor(
    CloudTtsBinding binding,
    _FakeTransport transport, {
    _Directory? directory,
    int? maxAnswerBytes,
    Duration? answerDeadline,
  }) => CloudTtsEngine(
    binding: binding,
    providers: directory ?? _Directory(),
    providerId: 'conn-1',
    transport: transport,
    maxAnswerBytes: maxAnswerBytes ?? kMaxCloudTtsAnswerBytes,
    answerDeadline: answerDeadline ?? kCloudTtsAnswerDeadline,
  );

  test('the Gemini binding offers its models and voices', () async {
    final binding = boundCloudTtsBinding(kGeminiTemplateId)!;
    expect(binding.models.map((model) => model.id), [
      kGeminiFlashLiteTtsModel,
      kGeminiFlashTtsModel,
    ]);
    expect(binding.defaultModel, kGeminiFlashLiteTtsModel);
    final voices = await binding.voices();
    expect(voices, hasLength(30));
    expect(voices.first.languages, contains('ar-EG'));
    expect(voices.singleWhere((voice) => voice.id == 'Kore').gender, 'female');
    expect(binding.offers(model: kGeminiFlashTtsModel, voice: 'Puck'), isTrue);
    expect(
      binding.offers(model: kGeminiFlashTtsModel, voice: 'Nobody'),
      isFalse,
    );
    expect(boundCloudTtsBinding('groq'), isNotNull);
    expect(boundCloudTtsBinding('deepgram'), isNotNull);
    expect(boundCloudTtsBinding(kElevenLabsTemplateId), kElevenLabsTts);
    expect(boundCloudTtsBinding(kCartesiaTemplateId), kCartesiaTts);
  });

  test(
    'the Gemini SSE fixture reaches the owner as its PCM, across chunks',
    () async {
      final transport = _FakeTransport();
      final engine = engineFor(kGeminiTts, transport);
      final owner = ReadAloudSessionOwner(engine: () => engine);

      speak(owner, 'one');
      await settle();
      final call = transport.calls.single;
      expect(
        call.uri.toString(),
        'https://generativelanguage.googleapis.com/v1beta/interactions',
      );
      expect(call.headers[kGeminiTtsApiKeyHeader], _key);
      expect(call.headers['content-type'], 'application/json');
      final body = jsonDecode(utf8.decode(call.body)) as Map<String, dynamic>;
      expect(body['model'], kGeminiFlashLiteTtsModel);
      expect(body['stream'], isTrue);
      expect((body['generation_config'] as Map)['speech_config'], [
        {'voice': kGeminiDefaultVoice},
      ]);

      // Five-byte chunks cut the fixture's UTF-8 and SSE lines everywhere.
      final bytes = _fixture();
      final stream = transport.streams.single;
      for (var start = 0; start < bytes.length; start += 5) {
        stream.controller.add(
          bytes.sublist(start, (start + 5).clamp(0, bytes.length)),
        );
      }
      await stream.controller.close();
      await settle();

      expect(log(), ['audio 0', 'done false']);
      expect(soundOf(), [1, 2, 3, 4, 5, 6]);
    },
  );

  test(
    'a raw PCM fixture binding reaches the engine through the same seam',
    () async {
      const binding = _RawPcmBinding();
      final transport = _FakeTransport();
      final engine = engineFor(
        binding,
        transport,
        directory: _Directory(templateId: 'raw-pcm-fixture'),
      );
      final owner = ReadAloudSessionOwner(engine: () => engine);
      final pcm = List<int>.generate(
        kReadAloudMaxPcmBytes + 12000,
        (i) => i % 251,
      );

      speak(owner, 'one');
      await settle();
      final call = transport.calls.single;
      expect(
        call.uri.toString(),
        'https://raw.example.test/tts?format=pcm&rate=24000',
      );
      expect(call.headers['authorization'], 'Bearer $_key');
      expect(jsonDecode(utf8.decode(call.body)), {
        'model': 'raw-model',
        'voice': 'raw-voice',
        'text': 'sentence',
      });
      final stream = transport.streams.single;
      stream.controller.add(pcm.sublist(0, 4001));
      await settle();
      expect(soundOf(), pcm.sublist(0, 4000));
      for (var start = 4001; start < pcm.length; start += 4001) {
        stream.controller.add(
          pcm.sublist(start, (start + 4001).clamp(0, pcm.length)),
        );
      }
      await stream.controller.close();
      await settle();

      expect(log().last, 'done false');
      expect(soundOf(), pcm);
    },
  );

  test(
    'success needs sound and the provider end; otherwise failed, one POST',
    () async {
      final cases = <String, List<List<int>>>{
        'empty answer': const [],
        'metadata only': [
          _sse(const {
            'event_type': 'step.delta',
            'delta': {'type': 'text', 'text': 'metadata'},
          }),
          _sse(_completed),
        ],
        'cut stream after sound': [_sse(_audioDelta('AQI='))],
        for (final suffix in ['', '\n', '\n \n'])
          'cut completion frame with suffix ${jsonEncode(suffix)}': [
            _sse(_audioDelta('AQI=')),
            utf8.encode('data: ${jsonEncode(_completed)}$suffix'),
          ],
        'completion without a completed status': [
          _sse(_audioDelta('AQI=')),
          _sse(const {'event_type': 'interaction.completed'}),
        ],
        'unlabelled audio': [
          _sse(const {
            'event_type': 'step.delta',
            'delta': {'type': 'audio', 'data': 'AQI='},
          }),
          _sse(_completed),
        ],
        'wav bytes': [
          _sse(_audioDelta(base64Encode([82, 73, 70, 70]), mime: 'audio/wav')),
          _sse(_completed),
        ],
        'incomplete interaction': [
          _sse(_audioDelta(base64Encode([1, 2]))),
          _sse(const {
            'event_type': 'interaction.completed',
            'interaction': {'id': 'int_1', 'status': 'incomplete'},
          }),
        ],
      };
      for (final entry in cases.entries) {
        sent.clear();
        final transport = _FakeTransport();
        final engine = engineFor(kGeminiTts, transport);
        final owner = ReadAloudSessionOwner(engine: () => engine);
        speak(owner, 'one');
        await settle();
        for (final chunk in entry.value) {
          transport.streams.single.controller.add(chunk);
        }
        await transport.streams.single.controller.close();
        await settle();
        expect(transport.calls, hasLength(1), reason: entry.key);
        expect(log(), isNot(contains('done false')), reason: entry.key);
        expect(log().last, 'error failed', reason: entry.key);
      }
    },
  );

  test('the key is never in a log, URL, body or error', () async {
    final previousLevel = Logger.root.level;
    Logger.root.level = Level.ALL;
    final records = <LogRecord>[];
    final logs = Logger.root.onRecord.listen(records.add);
    addTearDown(() async {
      Logger.root.level = previousLevel;
      await logs.cancel();
    });
    final transport = _FakeTransport();
    final engine = CloudTtsEngine(
      binding: kGeminiTts,
      providers: _Directory(),
      providerId: 'conn-1',
      model: kGeminiFlashTtsModel,
      voice: 'Puck',
      transport: transport,
    );
    final owner = ReadAloudSessionOwner(engine: () => engine);

    speak(owner, 'one');
    await settle();
    final call = transport.calls.single;
    expect(call.uri.toString(), isNot(contains(_key)));
    expect(utf8.decode(call.body), isNot(contains(_key)));
    final body = jsonDecode(utf8.decode(call.body)) as Map<String, dynamic>;
    expect(body['model'], kGeminiFlashTtsModel);
    expect((body['generation_config'] as Map)['speech_config'], [
      {'voice': 'Puck'},
    ]);
    transport.streams.single.controller.addError(
      const TtsException('limit', 'voice limit reached'),
    );
    await settle();
    expect(call.headers.values, contains(_key));
    expect(log(), ['error limit']);
    expect(
      records.map((record) => record.message).join('\n'),
      isNot(contains(_key)),
    );
  });

  test('a redirect is refused and a 429 is limit at the transport', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final hits = <String>[];
    var status = HttpStatus.seeOther;
    server.listen((incoming) async {
      hits.add(incoming.uri.path);
      incoming.response
        ..statusCode = status
        ..headers.set(HttpHeaders.locationHeader, '/elsewhere')
        ..write('{"error":{"code":"moved"}}');
      await incoming.response.close();
    });
    Future<TtsException> run() async {
      final stream = HttpCloudTtsTransport().open(
        CloudTtsCall(
          uri: Uri.parse('http://${server.address.address}:${server.port}/tts'),
          headers: const {kGeminiTtsApiKeyHeader: _key},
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

    expect((await run()).code, 'failed');
    expect(hits, ['/tts'], reason: 'the 303 is never followed');
    status = HttpStatus.tooManyRequests;
    expect((await run()).code, 'limit');
  });

  test(
    'a model_terms_required refusal is terms_required with safe diagnostics',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var status = 400;
      var body =
          '{"error":{"code":"model_terms_required",'
          '"message":"accept at https://example.test/x sentence"}}';
      server.listen((incoming) async {
        incoming.response
          ..statusCode = status
          ..write(body);
        await incoming.response.close();
      });
      Future<TtsException> run() async {
        final stream = HttpCloudTtsTransport().open(
          CloudTtsCall(
            uri: Uri.parse(
              'http://${server.address.address}:${server.port}/tts',
            ),
            headers: const {kGeminiTtsApiKeyHeader: _key},
            body: utf8.encode('{}'),
            providerTemplate: 'groq',
          ),
        );
        try {
          await stream.bytes.drain<void>();
        } on TtsException catch (error) {
          return error;
        }
        throw StateError('expected a failure');
      }

      final terms = await run();
      expect(terms.code, 'terms_required');
      expect(terms.providerTemplate, 'groq');
      expect(terms.httpStatus, 400);
      expect(terms.providerCode, 'model_terms_required');
      expect(terms.message, isNot(contains('example.test')));
      expect(terms.message, isNot(contains(_key)));

      body = '{"error":{"code":"model_terms_required_x","message":"no"}}';
      expect((await run()).code, 'failed');

      body = '{"error":{"code":"Bad Code https://example.test","message":""}}';
      status = 500;
      final other = await run();
      expect(other.code, 'failed');
      expect(other.providerCode, isNull);

      body = '{}';
      status = HttpStatus.tooManyRequests;
      expect((await run()).code, 'limit');
    },
  );

  test(
    'cancel aborts, drops late bytes and closes the output stream',
    () async {
      final transport = _FakeTransport();
      final engine = engineFor(kGeminiTts, transport);
      final received = <int>[];
      final done = Completer<void>();
      engine
          .speak('sentence', id: 'one')
          .listen(received.addAll, onDone: done.complete);
      final stream = transport.streams.single;
      stream.controller.add(_sse(_audioDelta('AQI=')));
      await settle();
      expect(received, [1, 2]);

      await engine.cancel('one');
      expect(stream.aborted, isTrue);
      stream.controller.add(_sse(_audioDelta('AwQ=')));
      await done.future.timeout(const Duration(seconds: 2));
      await stream.controller.close();
      expect(received, [1, 2]);
      expect(transport.calls, hasLength(1));
    },
  );

  test('answer cap and deadline fail without a second POST', () async {
    final capped = _FakeTransport();
    speak(
      ReadAloudSessionOwner(
        engine: () => engineFor(
          const _RawPcmBinding(),
          capped,
          directory: _Directory(templateId: 'raw-pcm-fixture'),
          maxAnswerBytes: 100,
        ),
      ),
      'one',
    );
    await settle();
    capped.streams.single.controller.add(List<int>.filled(101, 1));
    await settle();
    expect(log(), ['error failed']);
    expect(capped.calls, hasLength(1));

    sent.clear();
    final slow = _FakeTransport();
    final engine = engineFor(
      kGeminiTts,
      slow,
      answerDeadline: const Duration(milliseconds: 40),
    );
    speak(ReadAloudSessionOwner(engine: () => engine), 'two');
    await Future<void>.delayed(const Duration(milliseconds: 120));
    await settle();
    expect(log(), ['error failed']);
    expect(slow.streams.single.aborted, isTrue);
    expect(slow.calls, hasLength(1));
  });

  test('a missing key sends nothing', () async {
    final transport = _FakeTransport();
    final engine = engineFor(
      kGeminiTts,
      transport,
      directory: _Directory(key: null),
    );
    speak(ReadAloudSessionOwner(engine: () => engine), 'one');
    await settle();
    expect(log(), ['error missing_key']);
    expect(transport.calls, isEmpty);
  });
}
