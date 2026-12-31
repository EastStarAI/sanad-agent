/// Task 1374: the cloud read-aloud engine with a fake transport and a fake
/// provider directory: unchanged PCM across chunk borders, the key out of
/// every log/URL/error, redirect refusal, cancel, 429 and missing key.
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

const _key = 'gemini-test-key-never-logged';

class _Directory implements CloudProviderDirectory {
  _Directory({this.key = _key});

  final String? key;
  static const String templateId = 'gemini';

  @override
  CloudProviderRecord? find(String providerId) => providerId == 'conn-1'
      ? CloudProviderRecord(
          id: providerId,
          templateId: templateId,
          displayName: 'Gemini',
        )
      : null;

  @override
  String? apiKey(String providerId) => providerId == 'conn-1' ? key : null;
}

class _FakeStream implements CloudTtsStream {
  final StreamController<String> controller = StreamController<String>();
  bool aborted = false;

  @override
  Stream<String> get events => controller.stream;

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

CloudTtsBinding _bindingAt(String endpoint) => CloudTtsBinding(
  templateId: kGeminiTemplateId,
  endpoint: endpoint,
  apiKeyHeader: kGeminiTts.apiKeyHeader,
  maxCharacters: kGeminiTts.maxCharacters,
  defaultModel: kGeminiTts.defaultModel,
  defaultVoice: kGeminiTts.defaultVoice,
  models: kGeminiTts.models,
  voices: kGeminiTts.voices,
  request: kGeminiTts.request,
  audioOf: kGeminiTts.audioOf,
);

String _audioEvent(List<int> pcm) => jsonEncode({
  'event_type': 'step.delta',
  'delta': {'type': 'audio', 'data': base64Encode(pcm)},
});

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

  List<int> soundOf(List<int> pcm) => [
    for (final entry in sent)
      if (entry.payload['pcm'] case final String encoded)
        ...base64Decode(encoded),
  ];

  test('the binding offers its models and voices with their languages', () {
    final binding = boundCloudTtsBinding(
      templateId: kGeminiTemplateId,
      model: kGeminiFlashTtsModel,
    )!;
    expect(binding.models.map((model) => model.id), [
      kGeminiFlashLiteTtsModel,
      kGeminiFlashTtsModel,
    ]);
    expect(binding.defaultModel, kGeminiFlashLiteTtsModel);
    expect(binding.voices, hasLength(30));
    expect(
      binding.voices.map((voice) => voice.id),
      contains(kGeminiDefaultVoice),
    );
    expect(binding.voices.first.languages, contains('ar-EG'));
    expect(binding.voices.first.gender, isNull);
    expect(binding.maxCharacters, kGeminiTtsMaxCharacters);
    expect(
      boundCloudTtsBinding(templateId: kGeminiTemplateId, model: 'unknown'),
      isNull,
    );
    expect(
      boundCloudTtsBinding(templateId: 'groq', model: kGeminiFlashTtsModel),
      isNull,
    );
  });

  test(
    'PCM reaches the owner unchanged across chunk and event borders',
    () async {
      final transport = _FakeTransport();
      final engine = CloudTtsEngine(
        binding: kGeminiTts,
        providers: _Directory(),
        providerId: 'conn-1',
        transport: transport,
      );
      final owner = ReadAloudSessionOwner(engine: () => engine);
      final pcm = List<int>.generate(
        kReadAloudMaxPcmBytes + 12000,
        (i) => i % 251,
      );

      speak(owner, 'one');
      await settle();
      final call = transport.calls.single;
      expect(call.uri.toString(), kGeminiTtsEndpoint);
      expect(call.headers[kGeminiTtsApiKeyHeader], _key);
      expect(call.headers[HttpHeaders.contentTypeHeader], 'application/json');
      final body = jsonDecode(call.body) as Map<String, dynamic>;
      expect(body['model'], kGeminiFlashLiteTtsModel);
      expect(body['stream'], isTrue);
      expect((body['generation_config'] as Map)['speech_config'], [
        {'voice': kGeminiDefaultVoice},
      ]);
      expect(body['response_format'], {
        'type': 'audio',
        'mime_type': 'audio/l16',
        'sample_rate': kTtsSampleRate,
      });

      // The network pauses after splitting a sample. The first owner flush
      // must play complete samples without losing the first byte of the next.
      final stream = transport.streams.single;
      stream.controller.add(_audioEvent(pcm.sublist(0, 17001)));
      await settle();
      expect(soundOf(pcm), pcm.sublist(0, 17000));
      stream.controller.add(_audioEvent(pcm.sublist(17001)));
      await stream.controller.close();
      await settle();

      expect(log(), ['audio 0', 'audio 1', 'done false']);
      expect(soundOf(pcm), pcm);
    },
  );

  test('a truncated final PCM sample ends in failure', () async {
    final transport = _FakeTransport();
    final engine = CloudTtsEngine(
      binding: kGeminiTts,
      providers: _Directory(),
      providerId: 'conn-1',
      transport: transport,
    );
    speak(ReadAloudSessionOwner(engine: () => engine), 'one');
    final stream = transport.streams.single;
    stream.controller.add(_audioEvent([1, 2, 3]));
    await stream.controller.close();
    await settle();
    expect(log(), ['audio 0', 'error failed']);
    expect(soundOf(const []), [1, 2]);
  });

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
    expect(call.body, isNot(contains(_key)));
    final body = jsonDecode(call.body) as Map<String, dynamic>;
    expect(body['model'], kGeminiFlashTtsModel);
    expect((body['generation_config'] as Map)['speech_config'], [
      {'voice': 'Puck'},
    ]);
    transport.streams.single.controller.addError(
      const TtsException('limit', 'voice limit reached'),
    );
    await settle();
    expect(call.headers.values, contains(_key));
    expect(
      sent.where((entry) => entry.event == 'read_aloud.error').single.payload,
      {'request_id': 'one', 'code': 'limit'},
    );
    expect(
      records.map((record) => record.message).join('\n'),
      isNot(contains(_key)),
    );
  });

  test('a redirect is refused and never followed with the key', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final hits = <String>[];
    server.listen((incoming) async {
      hits.add(incoming.uri.path);
      incoming.response
        ..statusCode = HttpStatus.seeOther
        ..headers.set(HttpHeaders.locationHeader, '/elsewhere')
        ..write('{"error":{"code":"moved"}}');
      await incoming.response.close();
    });
    final binding = _bindingAt(
      'http://${server.address.address}:${server.port}/v1beta/interactions',
    );
    final engine = CloudTtsEngine(
      binding: binding,
      providers: _Directory(),
      providerId: 'conn-1',
    );
    final owner = ReadAloudSessionOwner(engine: () => engine);
    speak(owner, 'one');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await settle();
    expect(hits, ['/v1beta/interactions']);
    expect(
      sent.where((entry) => entry.event == 'read_aloud.error').single.payload,
      {'request_id': 'one', 'code': 'failed'},
    );
  });

  test('cancel aborts the request at once and late sound is dropped', () async {
    final transport = _FakeTransport();
    final engine = CloudTtsEngine(
      binding: kGeminiTts,
      providers: _Directory(),
      providerId: 'conn-1',
      transport: transport,
    );
    final owner = ReadAloudSessionOwner(engine: () => engine);
    speak(owner, 'one');
    await settle();
    final stream = transport.streams.single;
    stream.controller.add(_audioEvent([1, 2, 3, 4]));
    await settle();
    expect(soundOf(const []), [1, 2, 3, 4]);

    owner.cancel(client: 'a', requestId: 'one');
    await settle();
    expect(stream.aborted, isTrue);
    stream.controller.add(_audioEvent([9, 9, 9, 9]));
    await settle();
    expect(log(), ['audio 0', 'done true']);
    expect(soundOf(const []), [1, 2, 3, 4]);
  });

  test('429 becomes limit and a missing key sends nothing', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((incoming) async {
      incoming.response
        ..statusCode = HttpStatus.tooManyRequests
        ..write('{"error":{"code":"resource_exhausted"}}');
      await incoming.response.close();
    });
    final binding = _bindingAt(
      'http://${server.address.address}:${server.port}/v1beta/interactions',
    );
    final limited = CloudTtsEngine(
      binding: binding,
      providers: _Directory(),
      providerId: 'conn-1',
    );
    final owner = ReadAloudSessionOwner(engine: () => limited);
    speak(owner, 'one');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await settle();
    expect(
      sent.where((entry) => entry.event == 'read_aloud.error').single.payload,
      {'request_id': 'one', 'code': 'limit'},
    );

    sent.clear();
    final transport = _FakeTransport();
    final unkeyed = CloudTtsEngine(
      binding: kGeminiTts,
      providers: _Directory(key: null),
      providerId: 'conn-1',
      transport: transport,
    );
    final owner2 = ReadAloudSessionOwner(engine: () => unkeyed);
    speak(owner2, 'two');
    await settle();
    expect(
      sent.where((entry) => entry.event == 'read_aloud.error').single.payload,
      {'request_id': 'two', 'code': 'missing_key'},
    );
    expect(transport.calls, isEmpty);
  });
}
