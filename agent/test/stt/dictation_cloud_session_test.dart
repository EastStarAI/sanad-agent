import 'dart:async';
import 'dart:io';

import 'package:sanad_agent/infrastructure/stt/cloud_batch_transport.dart';
import 'package:sanad_agent/infrastructure/stt/cloud_provider_directory.dart';
import 'package:sanad_agent/infrastructure/stt/cloud_transcription_bindings.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_cloud.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_service.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_session.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_source.dart';
import 'package:sanad_agent/infrastructure/stt/stt_catalog.dart';
import 'package:sanad_agent/infrastructure/stt/stt_types.dart';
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

class _SwitchAfterSnapshot extends DictationService {
  _SwitchAfterSnapshot({required super.sanadHome, required this.switchSource})
    : super(platformSupported: true, whisperRuntimeAvailable: () => true);

  final void Function() switchSource;

  @override
  ({DictationSourceState state, DictationTarget? target})
  snapshotDictationTarget() {
    final snapshot = super.snapshotDictationTarget();
    switchSource();
    return snapshot;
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

        channel.sendCommand(
          DictationCommand.start,
          payload: const {'source': 'cloud', 'provider_id': 'g1'},
        );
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
        channel.sendCommand(
          DictationCommand.start,
          payload: const {'source': 'cloud', 'provider_id': 'g1'},
        );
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
          DictationSourceStore(
            sanadHome: home.path,
          ).readState().choice?.providerId,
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
        first.sendCommand(
          DictationCommand.start,
          payload: const {'source': 'cloud', 'provider_id': 'g1'},
        );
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
        second.sendCommand(
          DictationCommand.start,
          payload: const {'source': 'cloud', 'provider_id': 'g1'},
        );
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
      channel.sendCommand(
        DictationCommand.start,
        payload: const {'source': 'cloud', 'provider_id': 'g1'},
      );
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
        channel.sendCommand(
          DictationCommand.start,
          payload: const {'source': 'cloud', 'provider_id': 'gone'},
        );
        await channel.awaitEvent('dictation_ready');
        addAudio(channel);
        channel.sendCommand(DictationCommand.stop);
        final error = await channel.awaitEvent('dictation_error');
        await run;

        expect(error['code'], 'source_not_found');
        expect(local.started, isFalse);
        expect(transport.requests, isEmpty);
        expect(
          DictationSourceStore(
            sanadHome: home.path,
          ).readState().choice?.providerId,
          'gone',
        );
      },
    );

    test(
      'selecting a local model switches the source to internal; the next take sends no request',
      () async {
        final local = FakeSttEngine();
        final transport = _Transport(
          (_) async => const CloudBatchResponse(
            statusCode: 200,
            body: '{"text":"hello"}',
          ),
        );
        final service = await chosenGroqOnly(transport, local);
        expect(service.transcriptionSourceChoice?.providerId, 'g1');

        final localId = defaultUsableSttEntry(
          SttEngineAvailability.build(),
        )!.id;
        await service.selectModel(localId);
        expect(service.transcriptionSourceState.isInternal, isTrue);

        final channel = FakeDictationChannel();
        final run = service.handleChannel(channel);
        final status = await channel.awaitEvent('stt_status');
        expect(
          (status['source'] as Map<String, dynamic>)['source'],
          'internal',
        );
        channel.sendCommand(DictationCommand.start);
        await until(() => local.started, reason: 'local engine load');
        addAudio(channel);
        channel.sendCommand(DictationCommand.stop);
        await channel.awaitEvent('dictation_done');
        await run;

        expect(local.started, isTrue);
        expect(local.audioLengths, isNotEmpty);
        expect(transport.requests, isEmpty);
      },
    );

    test(
      'a cloud take that does not name the source it saw is refused and sends nothing',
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
        // No source/provider_id fields: an older or stale Client must never
        // start a cloud take unaware.
        channel.sendCommand(DictationCommand.start);
        final error = await channel.awaitEvent('dictation_error');
        await run;

        expect(error['code'], 'source_changed');
        expect(error['source'], {
          'source': 'cloud',
          'provider_id': 'g1',
          'provider_name': 'Groq personal',
          'place': 'cloud',
          'mode': 'batch',
          'language': 'ar',
        });
        expect(transport.requests, isEmpty, reason: 'no audio sent');
        expect(local.started, isFalse, reason: 'no capture consumed');
        expect(service.isBusy, isFalse);
        expect(service.transcriptionSourceChoice?.providerId, 'g1');
      },
    );

    test(
      'a cloud take naming a different provider is refused with the current source',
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
        channel.sendCommand(
          DictationCommand.start,
          payload: const {'source': 'cloud', 'provider_id': 'other'},
        );
        final error = await channel.awaitEvent('dictation_error');
        await run;

        expect(error['code'], 'source_changed');
        expect((error['source'] as Map<String, dynamic>)['provider_id'], 'g1');
        expect(transport.requests, isEmpty);
        expect(local.started, isFalse);
        expect(service.isBusy, isFalse);
      },
    );

    test(
      'selectTranscriptionSource answers and broadcasts the new source to every attached channel',
      () async {
        final local = FakeSttEngine();
        final transport = _Transport(
          (_) async => const CloudBatchResponse(statusCode: 200, body: '{}'),
        );
        final service = cloudService(transport: transport, local: local);
        final first = FakeDictationChannel();
        final second = FakeDictationChannel();
        final firstRun = service.handleChannel(first);
        final secondRun = service.handleChannel(second);
        await first.awaitEvent('stt_status');
        await second.awaitEvent('stt_status');

        first.sendCommand(
          DictationCommand.selectTranscriptionSource,
          payload: const {'source': 'cloud', 'provider_id': 'g1'},
        );
        await until(
          () =>
              first.eventsOf('stt_status').isNotEmpty &&
              (first.eventsOf('stt_status').last['source']
                      as Map<String, dynamic>)['source'] ==
                  'cloud',
          reason: 'caller answered with the cloud source',
        );
        await until(
          () =>
              (second.eventsOf('stt_status').last['source']
                  as Map<String, dynamic>)['source'] ==
              'cloud',
          reason: 'second attached channel broadcast',
        );
        expect(first.eventsOf('stt_status').last['source'], {
          'source': 'cloud',
          'provider_id': 'g1',
          'provider_name': 'Groq personal',
          'place': 'cloud',
          'mode': 'batch',
          'language': 'ar',
        });
        expect(service.transcriptionSourceChoice?.providerId, 'g1');

        second.sendCommand(
          DictationCommand.selectTranscriptionSource,
          payload: const {'source': 'internal'},
        );
        await until(
          () =>
              (first.eventsOf('stt_status').last['source']
                  as Map<String, dynamic>)['source'] ==
              'internal',
          reason: 'switch-back broadcast',
        );
        expect(service.transcriptionSourceChoice, isNull);

        await first.close();
        await second.close();
        await firstRun;
        await secondRun;
      },
    );

    test(
      'selectTranscriptionSource refuses unknown and unsupported sources with typed errors and broadcasts nothing',
      () async {
        directory.records['c1'] = const CloudProviderRecord(
          id: 'c1',
          templateId: 'custom',
          displayName: 'My endpoint',
        );
        final local = FakeSttEngine();
        final transport = _Transport(
          (_) async => const CloudBatchResponse(statusCode: 200, body: '{}'),
        );
        final service = cloudService(transport: transport, local: local);
        final first = FakeDictationChannel();
        final second = FakeDictationChannel();
        final firstRun = service.handleChannel(first);
        final secondRun = service.handleChannel(second);
        await first.awaitEvent('stt_status');
        await second.awaitEvent('stt_status');
        final secondStatuses = second.eventsOf('stt_status').length;

        first.sendCommand(
          DictationCommand.selectTranscriptionSource,
          payload: const {'source': 'cloud', 'provider_id': 'missing'},
        );
        final unknown = await first.awaitEvent('dictation_error');
        expect(unknown['code'], 'source_not_found');

        first.sendCommand(
          DictationCommand.selectTranscriptionSource,
          payload: const {'source': 'cloud', 'provider_id': 'c1'},
        );
        await until(
          () => first.eventsOf('dictation_error').length == 2,
          reason: 'unsupported source refusal',
        );
        expect(
          first.eventsOf('dictation_error').last['code'],
          'unsupported_source',
        );
        expect(service.transcriptionSourceChoice, isNull);
        expect(
          second.eventsOf('stt_status'),
          hasLength(secondStatuses),
          reason: 'a refused change broadcasts nothing',
        );

        await first.close();
        await second.close();
        await firstRun;
        await secondRun;
      },
    );

    for (final payload in [
      <String, dynamic>{},
      {'source': 'cloud', 'provider_id': 'not-g1'},
    ]) {
      test(
        'a switch after the snapshot cannot hide a mismatch: $payload',
        () async {
          Directory('${home.path}/manual-model').deleteSync(recursive: true);
          final store = DictationSourceStore(sanadHome: home.path);
          await store.write(
            const DictationSourceChoice(
              providerId: 'g1',
              mode: CloudDictationMode.batch,
              language: 'ar',
            ),
          );
          final service = _SwitchAfterSnapshot(
            sanadHome: home.path,
            switchSource: () => File(store.path).deleteSync(),
          );
          final channel = FakeDictationChannel();
          final run = service.handleChannel(channel);
          addTearDown(() async {
            await channel.close();
            await run;
          });
          channel.sendCommand(DictationCommand.start, payload: payload);
          final error = await channel.awaitEvent('dictation_error');
          expect(error['code'], 'source_changed');
          expect((error['source'] as Map)['provider_id'], 'g1');
          expect(service.isBusy, isFalse);
        },
      );
    }

    test('readiness uses the authorised snapshot after a switch', () async {
      Directory('${home.path}/manual-model').deleteSync(recursive: true);
      final store = DictationSourceStore(sanadHome: home.path);
      await store.write(
        const DictationSourceChoice(
          providerId: 'g1',
          mode: CloudDictationMode.batch,
          language: 'ar',
        ),
      );
      final service = _SwitchAfterSnapshot(
        sanadHome: home.path,
        switchSource: () => File(store.path).deleteSync(),
      );
      final channel = FakeDictationChannel();
      final run = service.handleChannel(channel);
      addTearDown(() async {
        await channel.close();
        await run;
      });
      channel.sendCommand(
        DictationCommand.start,
        payload: const {'source': 'cloud', 'provider_id': 'g1'},
      );
      await channel.awaitEvent('dictation_ready');
      expect(store.readState().isInternal, isTrue);
      channel.sendCommand(DictationCommand.cancel);
      await run;
    });

    test(
      'a switch while the authorised internal engine starts does not move the take to the cloud',
      () async {
        final local = FakeSttEngine()..startGate = Completer<void>();
        final transport = _Transport(
          (_) async => const CloudBatchResponse(
            statusCode: 200,
            body: '{"text":"hello"}',
          ),
        );
        final service = cloudService(transport: transport, local: local);
        final channel = FakeDictationChannel();
        final run = service.handleChannel(channel);
        await channel.awaitEvent('stt_status');

        // Unnamed start authorised against the internal snapshot, held
        // inside the local engine load while the source switches to Groq.
        channel.sendCommand(DictationCommand.start);
        await until(() => local.started, reason: 'local engine load');
        await service.selectCloudTranscriptionSource(providerId: 'g1');
        local.startGate!.complete();

        addAudio(channel);
        channel.sendCommand(DictationCommand.stop);
        await channel.awaitEvent('dictation_done');
        await run;

        expect(
          local.audioLengths,
          isNotEmpty,
          reason: 'the authorised local engine took the audio',
        );
        expect(
          transport.requests,
          isEmpty,
          reason: 'the mid-start switch never reroutes the take',
        );
        expect(service.transcriptionSourceChoice?.providerId, 'g1');
      },
    );

    test(
      'a corrupt stored source refuses the start with its error and runs no engine until repaired',
      () async {
        Directory(
          File(dictationSourcePath(home.path)).parent.path,
        ).createSync(recursive: true);
        File(
          dictationSourcePath(home.path),
        ).writeAsStringSync('{"source":"cloud","provider_id":"g');
        final local = FakeSttEngine();
        final transport = _Transport(
          (_) async => const CloudBatchResponse(statusCode: 200, body: '{}'),
        );
        final service = cloudService(transport: transport, local: local);

        final channel = FakeDictationChannel();
        final run = service.handleChannel(channel);
        final status = await channel.awaitEvent('stt_status');
        expect(status['ready'], isFalse);
        expect(status['reason'], 'source_invalid');
        final source = status['source'] as Map<String, dynamic>;
        expect(source['source'], 'invalid');
        expect(
          (source['error'] as Map<String, dynamic>)['code'],
          'source_invalid',
        );

        channel.sendCommand(DictationCommand.start);
        final error = await channel.awaitEvent('dictation_error');
        await run;
        expect(error['reason'], 'source_invalid');
        expect(channel.eventsOf('dictation_ready'), isEmpty);
        expect(local.started, isFalse, reason: 'no local engine load');
        expect(transport.requests, isEmpty, reason: 'no cloud request');
        expect(service.isBusy, isFalse);

        await service.selectCloudTranscriptionSource(providerId: 'g1');
        final repaired = FakeDictationChannel();
        final repairedRun = service.handleChannel(repaired);
        repaired.sendCommand(
          DictationCommand.start,
          payload: const {'source': 'cloud', 'provider_id': 'g1'},
        );
        await repaired.awaitEvent('dictation_ready');
        repaired.sendCommand(DictationCommand.cancel);
        await repairedRun;
        expect(local.started, isFalse);
        expect(transport.requests, isEmpty);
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
