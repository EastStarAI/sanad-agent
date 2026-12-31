import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:sanad_agent/infrastructure/stt/deepgram_stt_engine.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_service.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_session.dart';
import 'package:sanad_agent/infrastructure/stt/stt_model_store.dart';
import 'package:sanad_agent/infrastructure/stt/stt_types.dart';
import 'package:test/test.dart';

class _Channel extends DictationChannel {
  final frames = StreamController<Uint8List>();
  final controls = StreamController<DictationMessage>();
  final closed = Completer<void>();
  final partial = Completer<void>();
  final events = <Map<String, dynamic>>[];
  @override
  Stream<Uint8List> get audio => frames.stream;
  @override
  Stream<DictationMessage> get commands => controls.stream;
  @override
  void send(String event, [Map<String, dynamic> payload = const {}]) {
    events.add({'event': event, ...payload});
    if (event == 'dictation_partial' && !partial.isCompleted) {
      partial.complete();
    }
  }

  @override
  Future<void> close() async {
    await frames.close();
    await controls.close();
    closed.complete();
  }

  void command(DictationCommand command) =>
      controls.add(DictationMessage(command, {}));
}

void main() {
  late HttpServer server;
  late _Channel channel;
  late Completer<WebSocket> peer;
  late Completer<void> disconnected;
  late List<dynamic> wire;
  late Completer<void> stopping;
  late DictationService service;
  late Object owner;
  var refuse = false;
  setUp(() async {
    final home = await Directory.systemTemp.createTemp('dg-test');
    addTearDown(() => home.delete(recursive: true));
    service = DictationService(sanadHome: home.path);
    owner = Object();
    channel = _Channel();
    peer = Completer();
    disconnected = Completer();
    stopping = Completer();
    wire = [];
    refuse = false;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      expect(request.headers.value('authorization'), 'Token fixture');
      if (refuse) {
        request.response.statusCode = 401;
        await request.response.close();
        return;
      }
      final socket = await WebSocketTransformer.upgrade(request);
      peer.complete(socket);
      socket.listen((frame) {
        wire.add(frame);
        if (frame is String && jsonDecode(frame)['type'] == 'CloseStream') {
          stopping.complete();
        }
      }, onDone: disconnected.complete);
    });
  });
  const short = Duration(milliseconds: 50);
  Future<void> press({
    Duration first = const Duration(seconds: 15),
    Duration limit = const Duration(minutes: 5),
    Duration drain = const Duration(seconds: 10),
  }) async {
    final engine = DeepgramSttEngine(
      credential: 'fixture',
      model: 'nova-3',
      language: 'ar-EG',
      maxDuration: limit,
      finishTimeout: drain,
      connect: (uri, headers, client) {
        expect(
          uri.replace(queryParameters: {}).toString().split('?').first,
          'wss://api.deepgram.com/v1/listen',
        );
        expect(uri.queryParameters, {
          'model': 'nova-3',
          'language': 'ar-EG',
          'channels': '1',
          'sample_rate': '16000',
          'encoding': 'linear16',
          'interim_results': 'true',
        });
        return WebSocket.connect(
          uri
              .replace(
                scheme: 'ws',
                host: server.address.address,
                port: server.port,
              )
              .toString(),
          headers: headers,
          customClient: client,
        );
      },
    );
    expect(peer.isCompleted, isFalse);
    expect(engine.warmReusable, isFalse);
    addTearDown(engine.dispose);
    await engine.start(
      const SttModelFiles(
        modelId: 'cloud',
        encoder: '',
        decoder: '',
        tokens: '',
        vad: '',
        language: '',
      ),
      modelId: 'cloud',
    );
    expect(service.acquireSession(owner), isTrue);
    final session = DictationSession(
      engine: engine,
      transport: channel,
      modelId: 'cloud',
      firstAudioTimeout: first,
      reportFirstAudioTimeout: true,
    );
    await session.start();
    unawaited(channel.closed.future.then((_) => service.releaseSession(owner)));
  }

  Future<void> ended([String? code]) async {
    await channel.closed.future;
    await disconnected.future;
    expect(service.acquireSession(Object()), isTrue);
    if (code != null) expect(channel.events.last['code'], code);
  }

  String result(String text, bool finalResult) => jsonEncode({
    'type': 'Results',
    'duration': 0.25,
    'is_final': finalResult,
    'speech_final': !finalResult,
    'channel': {
      'alternatives': [
        {'transcript': text},
      ],
    },
  });
  test(
    'partial replaces its seq; stop drains last final before done and lease release',
    () async {
      await press();
      final socket = await peer.future;
      channel.frames.add(Uint8List.fromList([1, 2]));
      socket.add(result('a', false));
      await channel.partial.future;
      socket.add(result('ab', false));
      socket.add(result('abc', true));
      socket.add(result('', true));
      channel.command(DictationCommand.stop);
      await stopping.future;
      expect(wire.first, [1, 2]);
      expect(service.acquireSession(Object()), isFalse);
      socket.add(result('tail', true));
      socket.add('{"type":"Metadata"}');
      await socket.close(1000);
      await ended();
      expect(channel.events.map((e) => e['event']), [
        'dictation_ready',
        'dictation_partial',
        'dictation_partial',
        'dictation_final',
        'dictation_final',
        'dictation_done',
      ]);
      expect(
        channel.events
            .where((e) => e.containsKey('seq'))
            .map((e) => (e['seq'], e['text'])),
        [(0, 'a'), (0, 'ab'), (0, 'abc'), (1, 'tail')],
      );
      expect(channel.events[4]['audio_ms'], 250);
      expect(channel.events[4]['decode_ms'], 0);
      expect(channel.events.last['segments'], 2);
    },
  );
  test('cancel never flushes', () async {
    await press();
    channel.command(DictationCommand.cancel);
    await ended();
    expect(wire, isEmpty);
    expect(channel.events, hasLength(1));
  });
  test('first audio timeout is visible', () async {
    await press(first: short);
    await ended('first_audio_timeout');
  });
  test('wall limit needs no further frame', () async {
    await press(limit: short);
    channel.frames.add(Uint8List(2));
    await ended('session_limit');
  });
  test('byte limit rejects overrun before sending', () async {
    await press();
    channel.frames.add(Uint8List(9600002));
    await ended('audio_limit');
    expect(wire, isEmpty);
  });
  test('unexpected close releases without retry', () async {
    await press();
    await (await peer.future).close(1011, 'private');
    await ended('stream_closed');
    expect(channel.events.toString(), isNot(contains('private')));
  });
  test('cancel interrupts a pending stop without a timeout error', () async {
    await press(drain: const Duration(seconds: 1));
    channel.command(DictationCommand.stop);
    await stopping.future;
    channel.command(DictationCommand.cancel);
    await ended();
    expect(channel.events, hasLength(1));
  });
  test('drain timeout releases', () async {
    await press(drain: short);
    channel.command(DictationCommand.stop);
    await ended('finish_timeout');
  });
  test(
    'provider error during Stop closes once without echoing details',
    () async {
      await press();
      channel.command(DictationCommand.stop);
      await stopping.future;
      final socket = await peer.future;
      socket.add('{"type":"Error","description":"fixture"}');
      await ended('provider_error');
      expect(channel.events.map((e) => e['event']), [
        'dictation_ready',
        'dictation_error',
      ]);
      expect(channel.events.toString(), isNot(contains('fixture')));
    },
  );
  test('the upgrade never follows a redirect to a second origin', () async {
    var secondOriginHits = 0;
    final second = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => second.close(force: true));
    final secondSub = second.listen((request) async {
      secondOriginHits++;
      try {
        await WebSocketTransformer.upgrade(request);
      } on Object {
        // The assertion is that this listener is never reached.
      }
    });
    addTearDown(secondSub.cancel);
    final redirector = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => redirector.close(force: true));
    final answered = Completer<void>();
    final redirectSub = redirector.listen((request) async {
      request.response.statusCode = 302;
      request.response.headers.set(
        'Location',
        'http://127.0.0.1:${second.port}/listen',
      );
      await request.response.close();
      if (!answered.isCompleted) answered.complete();
    });
    addTearDown(redirectSub.cancel);

    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    await expectLater(
      DeepgramSttEngine.openSocket(
        Uri.parse('ws://127.0.0.1:${redirector.port}/listen'),
        {'Authorization': 'Token fixtureword'},
        client,
      ),
      throwsA(
        isA<WebSocketException>().having(
          (e) => e.httpStatusCode,
          'httpStatusCode',
          302,
        ),
      ),
    );
    await answered.future;
    await pumpEventQueue();
    expect(
      secondOriginHits,
      0,
      reason: 'a redirect must never open a second connection',
    );
  });
  test('auth refusal is typed', () async {
    refuse = true;
    await expectLater(
      press(),
      throwsA(
        isA<SttException>()
            .having((e) => e.code, 'code', 'authentication_failed')
            .having(
              (e) => e.toString(),
              'error text',
              isNot(contains('fixture')),
            ),
      ),
    );
  });
}
