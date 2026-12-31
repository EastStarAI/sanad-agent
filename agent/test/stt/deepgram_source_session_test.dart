import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:sanad_agent/infrastructure/stt/cloud_provider_directory.dart';
import 'package:sanad_agent/infrastructure/stt/cloud_transcription_bindings.dart';
import 'package:sanad_agent/infrastructure/stt/deepgram_stt_engine.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_cloud.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_service.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_session.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_source.dart';
import 'package:test/test.dart';

import 'support/fake_dictation_channel.dart';

Future<void> _until(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
  String reason = 'condition',
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('timed out waiting for $reason');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

class _Directory implements CloudProviderDirectory {
  _Directory({this.keys = const {'d1': 'fixtureword'}});

  final records = <String, CloudProviderRecord>{
    'd1': const CloudProviderRecord(
      id: 'd1',
      templateId: kDeepgramTemplateId,
      displayName: 'Deepgram personal',
    ),
  };
  final Map<String, String?> keys;

  @override
  CloudProviderRecord? find(String providerId) => records[providerId];

  @override
  String? apiKey(String providerId) => keys[providerId];
}

/// A loopback Deepgram-shaped peer: records the upgrade request and every
/// frame, and answers results the test sends through [peer].
class _Server {
  HttpServer? _server;
  int accepts = 0;
  Uri? requestUri;
  String? authorization;
  final frames = <dynamic>[];
  WebSocket? peer;
  final disconnected = Completer<void>();
  final requestSeen = Completer<void>();
  final closeStreamSeen = Completer<void>();

  bool refuse = false;

  int get port => _server!.port;

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen((request) async {
      accepts++;
      requestUri = request.requestedUri;
      authorization = request.headers.value('authorization');
      if (!requestSeen.isCompleted) requestSeen.complete();
      if (refuse) {
        request.response.statusCode = 401;
        await request.response.close();
        return;
      }
      final socket = await WebSocketTransformer.upgrade(request);
      peer = socket;
      socket.listen(
        (frame) {
          frames.add(frame);
          if (frame is String &&
              !closeStreamSeen.isCompleted &&
              jsonDecode(frame)['type'] == 'CloseStream') {
            closeStreamSeen.complete();
          }
        },
        onDone: () {
          if (!disconnected.isCompleted) disconnected.complete();
        },
      );
    });
  }

  Future<void> stop() async {
    await peer?.close();
    await _server?.close(force: true);
  }

  void result(String text, bool isFinal) {
    peer!.add(
      jsonEncode({
        'type': 'Results',
        'duration': 0.25,
        'is_final': isFinal,
        'channel': {
          'alternatives': [
            {'transcript': text},
          ],
        },
      }),
    );
  }

  Future<void> finishOk() async {
    peer!.add('{"type":"Metadata"}');
    await peer!.close(1000);
  }
}

void main() {
  late Directory home;
  late _Directory directory;
  late _Server server;
  late FakeSttEngine local;

  setUp(() async {
    home = Directory.systemTemp.createTempSync('dictation-deepgram-');
    directory = _Directory();
    local = FakeSttEngine();
    server = _Server();
  });

  tearDown(() async {
    await server.stop();
    if (home.existsSync()) home.deleteSync(recursive: true);
  });

  DictationService service() => DictationService(
    sanadHome: home.path,
    platformSupported: true,
    whisperRuntimeAvailable: () => true,
    engineFor: (_) => local,
    cloudProviders: directory,
    deepgramConnect: (uri, headers, client) => DeepgramSttEngine.openSocket(
      uri.replace(scheme: 'ws', host: '127.0.0.1', port: server.port),
      headers,
      client,
    ),
  );

  Future<DictationService> chosen(FakeDictationChannel channel) async {
    final dictation = service();
    await dictation.selectCloudTranscriptionSource(
      providerId: 'd1',
      mode: CloudDictationMode.streaming,
      language: 'ar-EG',
    );
    return dictation;
  }

  void press(FakeDictationChannel channel) {
    channel.sendCommand(
      DictationCommand.start,
      payload: const {'source': 'cloud', 'provider_id': 'd1'},
    );
  }

  test('the deepgram binding is streaming nova-3 with no batch fields', () {
    final binding = boundCloudTranscriptionFor(
      templateId: kDeepgramTemplateId,
      mode: CloudDictationMode.streaming,
    );
    expect(binding, isNotNull);
    expect(binding!.templateId, 'deepgram');
    expect(binding.mode, CloudDictationMode.streaming);
    expect(binding.model, 'nova-3');
    expect(binding.baseUrl, isNull, reason: 'no batch base URL is invented');
    expect(
      binding.maxSegmentBytes,
      isNull,
      reason: 'no batch segment cap is invented',
    );
    expect(
      boundCloudTranscriptionFor(
        templateId: kDeepgramTemplateId,
        mode: CloudDictationMode.batch,
      ),
      isNull,
    );
    expect(
      cloudModelId(
        const CloudTranscriptionSource(
          providerId: 'd1',
          templateId: kDeepgramTemplateId,
          providerName: 'Deepgram personal',
          mode: CloudDictationMode.streaming,
          language: 'ar-EG',
        ),
      ),
      'cloud:deepgram:nova-3',
    );
  });

  test('selectTranscriptionSource stores a deepgram streaming choice with '
      'its language', () async {
    final dictation = service();
    final channel = FakeDictationChannel();
    final run = dictation.handleChannel(channel);
    await channel.awaitEvent('stt_status');
    channel.sendCommand(
      DictationCommand.selectTranscriptionSource,
      payload: const {
        'source': 'cloud',
        'provider_id': 'd1',
        'mode': 'streaming',
        'language': 'ar-EG',
      },
    );
    await _until(
      () =>
          channel.eventsOf('stt_status').isNotEmpty &&
          (channel.eventsOf('stt_status').last['source']
                  as Map<String, dynamic>)['mode'] ==
              'streaming',
      reason: 'streaming source broadcast',
    );
    expect(channel.eventsOf('stt_status').last['source'], {
      'source': 'cloud',
      'provider_id': 'd1',
      'provider_name': 'Deepgram personal',
      'place': 'cloud',
      'mode': 'streaming',
      'language': 'ar-EG',
    });
    final choice = DictationSourceStore(
      sanadHome: home.path,
    ).readState().choice;
    expect(choice?.providerId, 'd1');
    expect(choice?.mode, CloudDictationMode.streaming);
    expect(choice?.language, 'ar-EG');
    await channel.close();
    await run;
  });

  test(
    'a press streams partials and finals on the transcript events, '
    'connects only on the press, and leaves no socket or warm engine',
    () async {
      await server.start();
      final channel = FakeDictationChannel();
      final dictation = await chosen(channel);
      final run = dictation.handleChannel(channel);
      await channel.awaitEvent('stt_status');
      expect(server.accepts, 0, reason: 'no connection before the press');

      press(channel);
      final ready = await channel.awaitEvent('dictation_ready');
      expect(ready['model_id'], 'cloud:deepgram:nova-3');
      await _until(() => server.peer != null, reason: 'peer socket');
      expect(server.accepts, 1);
      expect(server.authorization, 'Token fixtureword');
      expect(server.requestUri!.queryParameters['language'], 'ar-EG');
      expect(server.requestUri!.queryParameters['model'], 'nova-3');
      expect(server.requestUri!.queryParameters['interim_results'], 'true');

      channel.addAudio(const [1, 2, 3]);
      await _until(() => server.frames.isNotEmpty, reason: 'first frame');
      expect(server.frames.first, Uint8List.fromList([1, 2, 3]));

      server.result('abc', false);
      final partial = await channel.awaitEvent('dictation_partial');
      expect(partial['seq'], 0);
      expect(partial['text'], 'abc');

      server.result('abc', true);
      server.result('de', false);
      server.result('de.', true);
      await _until(
        () => channel.eventsOf('dictation_final').length == 2,
        reason: 'two finals',
      );
      expect(
        channel
            .eventsOf('dictation_final')
            .map((e) => (e['seq'], e['text']))
            .toList(),
        [(0, 'abc'), (1, 'de.')],
      );
      expect(channel.eventsOf('dictation_final').first['audio_ms'], 250);

      channel.sendCommand(DictationCommand.stop);
      await server.closeStreamSeen.future;
      await server.finishOk();
      final done = await channel.awaitEvent('dictation_done');
      expect(done['segments'], 2);
      await run;

      await server.disconnected.future.timeout(const Duration(seconds: 5));
      expect(dictation.isBusy, isFalse, reason: 'the lease came back');
      expect(
        dictation.hasWarmEngine,
        isFalse,
        reason: 'deepgram is never in the warm pool',
      );
      expect(local.started, isFalse, reason: 'no local model load');
    },
  );

  test(
    'a refused key shows auth_refused, keeps the choice, and sends nowhere else',
    () async {
      server.refuse = true;
      await server.start();
      final channel = FakeDictationChannel();
      final dictation = await chosen(channel);
      final run = dictation.handleChannel(channel);
      press(channel);
      final error = await channel.awaitEvent('dictation_error');
      await run;

      expect(error['code'], 'auth_refused');
      expect(server.accepts, 1, reason: 'one attempt, no retry');
      expect(local.started, isFalse);
      expect(dictation.isBusy, isFalse);
      expect(
        DictationSourceStore(
          sanadHome: home.path,
        ).readState().choice?.providerId,
        'd1',
        reason: 'a failure never rewrites the chosen source',
      );
    },
  );

  test('no network shows offline and keeps the choice', () async {
    // An owned ephemeral listener that drops every handshake: the port is
    // never released for another process to claim mid-test.
    final dropper = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => dropper.close());
    final dropSub = dropper.listen((socket) => socket.destroy());
    addTearDown(dropSub.cancel);
    final dictation = DictationService(
      sanadHome: home.path,
      platformSupported: true,
      whisperRuntimeAvailable: () => true,
      engineFor: (_) => local,
      cloudProviders: directory,
      deepgramConnect: (uri, headers, client) => DeepgramSttEngine.openSocket(
        uri.replace(scheme: 'ws', host: '127.0.0.1', port: dropper.port),
        headers,
        client,
      ),
    );
    await dictation.selectCloudTranscriptionSource(
      providerId: 'd1',
      mode: CloudDictationMode.streaming,
      language: 'en',
    );
    final channel = FakeDictationChannel();
    final run = dictation.handleChannel(channel);
    press(channel);
    final error = await channel.awaitEvent('dictation_error');
    await run;

    expect(error['code'], 'offline');
    expect(local.started, isFalse);
    expect(dictation.isBusy, isFalse);
    expect(dictation.transcriptionSourceChoice?.providerId, 'd1');
    expect(dictation.transcriptionSourceChoice?.language, 'en');
  });

  test('a missing key shows missing_key and opens no connection', () async {
    directory = _Directory(keys: const {});
    await server.start();
    final channel = FakeDictationChannel();
    final dictation = await chosen(channel);
    final run = dictation.handleChannel(channel);
    press(channel);
    await channel.awaitEvent('dictation_ready');
    channel.addAudio(const [1, 2]);
    channel.sendCommand(DictationCommand.stop);
    final error = await channel.awaitEvent('dictation_error');
    await run;

    expect(error['code'], 'missing_key');
    expect(server.accepts, 0);
    expect(local.started, isFalse);
  });

  test(
    'cut mid-stream keeps earlier finals, ends clean, releases the lease',
    () async {
      await server.start();
      final channel = FakeDictationChannel();
      final dictation = await chosen(channel);
      final run = dictation.handleChannel(channel);
      press(channel);
      await channel.awaitEvent('dictation_ready');
      await _until(() => server.peer != null, reason: 'peer socket');
      channel.addAudio(const [9, 9]);
      server.result('kept', true);
      await channel.awaitEvent('dictation_final');
      await server.peer!.close(1011, 'gone');
      final error = await channel.awaitEvent('dictation_error');
      await run;

      expect(error['code'], 'stream_closed');
      expect(
        channel.eventsOf('dictation_final').single['text'],
        'kept',
        reason: 'text already final stays with the user',
      );
      expect(error.toString(), isNot(contains('gone')));
      expect(dictation.isBusy, isFalse);
      expect(dictation.hasWarmEngine, isFalse);
      expect(dictation.transcriptionSourceChoice?.providerId, 'd1');
      expect(local.started, isFalse);
    },
  );

  test('cancel while the connection is still opening aborts it at once, '
      'frees the lease, and the next press works', () async {
    await server.start();
    // A raw peer that reads the upgrade request and never answers: the
    // connect deadline (10 s) cannot be what ends this take.
    final raw = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => raw.close());
    final sawRequest = Completer<void>();
    final peerEof = Completer<void>();
    final rawSub = raw.listen((socket) {
      socket.listen(
        (_) {
          if (!sawRequest.isCompleted) sawRequest.complete();
        },
        onDone: () {
          if (!peerEof.isCompleted) peerEof.complete();
        },
        onError: (_) {
          if (!peerEof.isCompleted) peerEof.complete();
        },
      );
    });
    addTearDown(rawSub.cancel);
    var connects = 0;
    final dictation = DictationService(
      sanadHome: home.path,
      platformSupported: true,
      whisperRuntimeAvailable: () => true,
      engineFor: (_) => local,
      cloudProviders: directory,
      deepgramConnect: (uri, headers, client) {
        connects++;
        return DeepgramSttEngine.openSocket(
          uri.replace(
            scheme: 'ws',
            host: '127.0.0.1',
            port: connects == 1 ? raw.port : server.port,
          ),
          headers,
          client,
        );
      },
    );
    await dictation.selectCloudTranscriptionSource(
      providerId: 'd1',
      mode: CloudDictationMode.streaming,
      language: 'ar-EG',
    );
    final channel = FakeDictationChannel();
    final run = dictation.handleChannel(channel);
    press(channel);
    await sawRequest.future;
    channel.sendCommand(DictationCommand.cancel);
    // Well under the 10 s connect deadline: only an abort ends it here.
    await run.timeout(const Duration(seconds: 5));
    await peerEof.future.timeout(const Duration(seconds: 5));
    await pumpEventQueue();
    expect(
      channel.eventsOf('dictation_error'),
      isEmpty,
      reason: 'no late error for the abandoned take',
    );
    expect(channel.eventsOf('dictation_ready'), isEmpty);
    expect(channel.eventsOf('dictation_done'), isEmpty);
    expect(server.frames, isEmpty, reason: 'no audio ever sent');
    expect(dictation.isBusy, isFalse, reason: 'the lease came back');
    expect(local.started, isFalse);

    final second = FakeDictationChannel();
    final secondRun = dictation.handleChannel(second);
    press(second);
    await second.awaitEvent('dictation_ready');
    second.sendCommand(DictationCommand.cancel);
    await secondRun;
    expect(dictation.isBusy, isFalse);
  });

  test(
    'a deepgram take that gets no first frame shows first_audio_timeout',
    () async {
      await server.start();
      final dictation = DictationService(
        sanadHome: home.path,
        platformSupported: true,
        whisperRuntimeAvailable: () => true,
        engineFor: (_) => local,
        cloudProviders: directory,
        firstAudioTimeout: const Duration(milliseconds: 120),
        deepgramConnect: (uri, headers, client) => DeepgramSttEngine.openSocket(
          uri.replace(scheme: 'ws', host: '127.0.0.1', port: server.port),
          headers,
          client,
        ),
      );
      await dictation.selectCloudTranscriptionSource(
        providerId: 'd1',
        mode: CloudDictationMode.streaming,
        language: 'ar-EG',
      );
      final channel = FakeDictationChannel();
      final run = dictation.handleChannel(channel);
      press(channel);
      await channel.awaitEvent('dictation_ready');
      // The capture producer vanishes after the press: zero frames ever.
      final error = await channel.awaitEvent('dictation_error');
      await run;

      expect(error['code'], 'first_audio_timeout');
      await server.disconnected.future.timeout(const Duration(seconds: 5));
      expect(dictation.isBusy, isFalse);
      expect(dictation.hasWarmEngine, isFalse);
      expect(dictation.transcriptionSourceChoice?.providerId, 'd1');
      expect(local.started, isFalse);
    },
  );

  test('a source switch mid-take does not move the running take', () async {
    await server.start();
    final channel = FakeDictationChannel();
    final dictation = await chosen(channel);
    final run = dictation.handleChannel(channel);
    press(channel);
    await channel.awaitEvent('dictation_ready');
    await _until(() => server.peer != null, reason: 'peer socket');
    channel.addAudio(const [1]);
    await _until(() => server.frames.isNotEmpty, reason: 'first frame');

    await dictation.selectInternalTranscriptionSource();
    expect(dictation.transcriptionSourceState.isInternal, isTrue);

    channel.addAudio(const [2]);
    await _until(
      () => server.frames.whereType<Uint8List>().length >= 2,
      reason: 'audio after the switch still on the deepgram socket',
    );
    server.result('still here', true);
    final finalEvent = await channel.awaitEvent('dictation_final');
    expect(finalEvent['text'], 'still here');
    channel.sendCommand(DictationCommand.stop);
    await server.closeStreamSeen.future;
    await server.finishOk();
    await channel.awaitEvent('dictation_done');
    await run;
    expect(dictation.isBusy, isFalse);
  });
}
