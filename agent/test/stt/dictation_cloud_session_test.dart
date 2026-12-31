import 'dart:async';
import 'dart:io';

import 'package:sanad_agent/infrastructure/stt/cloud_batch_transport.dart';
import 'package:sanad_agent/infrastructure/stt/cloud_provider_directory.dart';
import 'package:sanad_agent/infrastructure/stt/cloud_transcription_bindings.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_cloud.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_service.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_session.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_source.dart';
import 'package:test/test.dart';

import 'support/fake_dictation_channel.dart';

Future<void> until(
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
  _Directory({this.keys = const {}});

  final records = <String, CloudProviderRecord>{
    'g1': const CloudProviderRecord(
      id: 'g1',
      templateId: kGroqTemplateId,
      displayName: 'Groq personal',
    ),
  };
  final Map<String, String?> keys;

  @override
  CloudProviderRecord? find(String providerId) => records[providerId];

  @override
  String? apiKey(String providerId) => keys[providerId];
}

class _Upload implements CloudBatchUpload {
  _Upload(this._response);

  final Future<CloudBatchResponse> _response;
  bool aborted = false;

  @override
  Future<CloudBatchResponse> get response => _response;

  @override
  void abort() => aborted = true;
}

class _Transport implements CloudBatchTransport {
  _Transport(this.handler);

  final Future<CloudBatchResponse> Function(CloudBatchRequest request) handler;
  final requests = <CloudBatchRequest>[];
  final uploads = <_Upload>[];

  @override
  CloudBatchUpload send(CloudBatchRequest request) {
    requests.add(request);
    final upload = _Upload(handler(request));
    uploads.add(upload);
    return upload;
  }
}

void main() {
  late Directory home;
  late _Directory directory;

  setUp(() {
    home = Directory.systemTemp.createTempSync('dictation-cloud-session-');
    final modelDir = Directory('${home.path}/manual-model')..createSync();
    File('${modelDir.path}/ggml-tiny.bin').writeAsBytesSync(const [1, 2, 3]);
    File('${home.path}/config.yaml').writeAsStringSync('''
stt:
  model_path: ${modelDir.path}
  model_idle_minutes: 0
''');
    directory = _Directory(keys: const {'g1': 'gsk_test_key'});
  });

  tearDown(() {
    if (home.existsSync()) home.deleteSync(recursive: true);
  });

  void addAudio(FakeDictationChannel channel) {
    channel.addAudio(List<int>.filled(640, 7));
  }

  group('a Home that never chose a source', () {
    test('uses the internal model and sends no request', () async {
      final local = FakeSttEngine();
      final transport = _Transport(
        (_) async => const CloudBatchResponse(statusCode: 200, body: '{}'),
      );
      final service = DictationService(
        sanadHome: home.path,
        platformSupported: true,
        engineFor: (_) => local,
        whisperRuntimeAvailable: () => true,
        cloudProviders: directory,
        cloudTransport: () => transport,
      );
      final channel = FakeDictationChannel();
      final run = service.handleChannel(channel);
      channel.sendCommand(DictationCommand.start);
      await until(() => local.started, reason: 'local engine load');
      await channel.awaitEvent('stt_status');
      addAudio(channel);
      channel.sendCommand(DictationCommand.stop);
      await channel.awaitEvent('dictation_done');
      await run;

      expect(local.audioLengths, isNotEmpty);
      expect(transport.requests, isEmpty);
      expect(
        (channel.eventsOf('stt_status').first['source'] as Map)['source'],
        'internal',
      );
    });
  });

  group('a chosen Groq source', () {
    DictationService cloudService({
      required _Transport transport,
      required FakeSttEngine local,
    }) => DictationService(
      sanadHome: home.path,
      platformSupported: true,
      engineFor: (_) => local,
      whisperRuntimeAvailable: () => true,
      cloudProviders: directory,
      cloudTransport: () => transport,
    );

    Future<DictationService> chosenGroqOnly(
      _Transport transport,
      FakeSttEngine local,
    ) async {
      final service = cloudService(transport: transport, local: local);
      await service.selectCloudTranscriptionSource(providerId: 'g1');
      return service;
    }

    test(
      'shows provider and place before the press, sends on stop, loads no local model',
      () async {
        final local = FakeSttEngine();
        final transport = _Transport(
          (_) async => const CloudBatchResponse(
            statusCode: 200,
            body: '{"text":"hello"}',
          ),
        );
        final service = await chosenGroqOnly(transport, local);
        final channel = FakeDictationChannel();
        final run = service.handleChannel(channel);

        final status = await channel.awaitEvent('stt_status');
        expect(status['source'], {
          'source': 'cloud',
          'provider_id': 'g1',
          'provider_name': 'Groq personal',
          'place': 'cloud',
          'mode': 'batch',
          'language': 'ar',
        });

        channel.sendCommand(DictationCommand.start);
        final ready = await channel.awaitEvent('dictation_ready');
        expect(
          ready['model_id'],
          cloudModelId(_source(), binding: kGroqBatchTranscription),
        );
        expect(transport.requests, isEmpty, reason: 'nothing before the press');

        addAudio(channel);
        await pumpEventQueue();
        expect(transport.requests, isEmpty, reason: 'no audio before stop');

        channel.sendCommand(DictationCommand.stop);
        final finalEvent = await channel.awaitEvent('dictation_final');
        expect(finalEvent['text'], 'hello');
        await channel.awaitEvent('dictation_done');
        await run;

        expect(transport.requests, hasLength(1));
        expect(
          transport.requests.single.fields['model'],
          'whisper-large-v3-turbo',
        );
        expect(local.started, isFalse, reason: 'no local model load');
        expect(service.isBusy, isFalse);
      },
    );

    test(
      'a refused key shows its cause, keeps the source, never falls back',
      () async {
        final local = FakeSttEngine();
        final transport = _Transport(
          (_) async => const CloudBatchResponse(
            statusCode: 401,
            body: '{"error":"bad"}',
          ),
        );
        final service = await chosenGroqOnly(transport, local);
        final channel = FakeDictationChannel();
        final run = service.handleChannel(channel);
        channel.sendCommand(DictationCommand.start);
        await channel.awaitEvent('dictation_ready');
        addAudio(channel);
        channel.sendCommand(DictationCommand.stop);
        final error = await channel.awaitEvent('dictation_error');
        await run;

        expect(error['code'], 'auth_refused');
        expect(error['message'], 'the provider refused the API key');
        expect(local.started, isFalse);
        expect(transport.requests, hasLength(1));
        expect(
          DictationSourceStore(sanadHome: home.path).read()?.providerId,
          'g1',
          reason: 'a failure never rewrites the chosen source',
        );
        expect(service.transcriptionSourceChoice?.providerId, 'g1');
      },
    );

    test(
      'cancel during an upload ends the take at once, aborts the request, and its late text never enters the next take',
      () async {
        final local = FakeSttEngine();
        final firstGate = Completer<CloudBatchResponse>();
        var served = 0;
        final transport = _Transport((_) {
          served++;
          if (served == 1) return firstGate.future;
          return Future.value(
            const CloudBatchResponse(statusCode: 200, body: '{"text":"fresh"}'),
          );
        });
        final service = await chosenGroqOnly(transport, local);

        final first = FakeDictationChannel();
        final firstRun = service.handleChannel(first);
        first.sendCommand(DictationCommand.start);
        await first.awaitEvent('dictation_ready');
        addAudio(first);
        first.sendCommand(DictationCommand.stop);
        await until(
          () => transport.uploads.isNotEmpty,
          reason: 'upload posted',
        );
        final upload = transport.uploads.single;

        first.sendCommand(DictationCommand.cancel);
        await firstRun.timeout(const Duration(seconds: 2));
        expect(upload.aborted, isTrue);
        expect(first.eventsOf('dictation_final'), isEmpty);
        expect(first.eventsOf('dictation_done'), isEmpty);
        expect(service.isBusy, isFalse);

        // The abandoned upload's answer arrives late, then the next take runs.
        firstGate.complete(
          const CloudBatchResponse(
            statusCode: 200,
            body: '{"text":"stale take"}',
          ),
        );
        await pumpEventQueue();

        final second = FakeDictationChannel();
        final secondRun = service.handleChannel(second);
        second.sendCommand(DictationCommand.start);
        await second.awaitEvent('dictation_ready');
        addAudio(second);
        second.sendCommand(DictationCommand.stop);
        final finalEvent = await second.awaitEvent('dictation_final');
        await second.awaitEvent('dictation_done');
        await secondRun;

        expect(finalEvent['text'], 'fresh');
        expect(finalEvent['seq'], 1);
        expect(second.eventsOf('dictation_final'), hasLength(1));
        expect(local.started, isFalse);
      },
    );

    test('a missing key shows missing_key and sends nothing', () async {
      directory = _Directory(keys: const {});
      final local = FakeSttEngine();
      final transport = _Transport(
        (_) async =>
            const CloudBatchResponse(statusCode: 200, body: '{"text":"hello"}'),
      );
      final service = await chosenGroqOnly(transport, local);
      final channel = FakeDictationChannel();
      final run = service.handleChannel(channel);
      channel.sendCommand(DictationCommand.start);
      await channel.awaitEvent('dictation_ready');
      addAudio(channel);
      channel.sendCommand(DictationCommand.stop);
      final error = await channel.awaitEvent('dictation_error');
      await run;

      expect(error['code'], 'missing_key');
      expect(transport.requests, isEmpty);
      expect(local.started, isFalse);
    });

    test(
      'a vanished connection shows its cause and never uses the internal model',
      () async {
        final local = FakeSttEngine();
        final transport = _Transport(
          (_) async => const CloudBatchResponse(
            statusCode: 200,
            body: '{"text":"hello"}',
          ),
        );
        await DictationSourceStore(sanadHome: home.path).write(
          const DictationSourceChoice(
            providerId: 'gone',
            mode: CloudDictationMode.batch,
            language: 'ar',
          ),
        );
        final service = cloudService(transport: transport, local: local);
        final channel = FakeDictationChannel();
        final run = service.handleChannel(channel);
        channel.sendCommand(DictationCommand.start);
        await channel.awaitEvent('dictation_ready');
        addAudio(channel);
        channel.sendCommand(DictationCommand.stop);
        final error = await channel.awaitEvent('dictation_error');
        await run;

        expect(error['code'], 'source_not_found');
        expect(local.started, isFalse);
        expect(transport.requests, isEmpty);
        expect(
          DictationSourceStore(sanadHome: home.path).read()?.providerId,
          'gone',
        );
      },
    );
  });
}

CloudTranscriptionSource _source() => const CloudTranscriptionSource(
  providerId: 'g1',
  templateId: kGroqTemplateId,
  providerName: 'Groq personal',
  mode: CloudDictationMode.batch,
  language: 'ar',
);
