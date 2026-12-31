import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:sanad_agent/infrastructure/stt/cloud_batch_transport.dart';
import 'package:sanad_agent/infrastructure/stt/cloud_provider_directory.dart';
import 'package:sanad_agent/infrastructure/stt/cloud_transcription_bindings.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_cloud.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_pcm_segment.dart';
import 'package:sanad_agent/infrastructure/stt/groq_transcription.dart';
import 'package:sanad_agent/infrastructure/stt/stt_types.dart';
import 'package:test/test.dart';

class _Directory implements CloudProviderDirectory {
  _Directory({this.records = const {}, this.keys = const {}});

  final Map<String, CloudProviderRecord> records;
  final Map<String, String?> keys;

  @override
  CloudProviderRecord? find(String providerId) => records[providerId];

  @override
  String? apiKey(String providerId) => keys[providerId];
}

class _FakeUpload implements CloudBatchUpload {
  _FakeUpload(this._response);

  final Future<CloudBatchResponse> _response;
  bool aborted = false;

  @override
  Future<CloudBatchResponse> get response => _response;

  @override
  void abort() => aborted = true;
}

class _FakeTransport implements CloudBatchTransport {
  _FakeTransport({this.handler});

  final Future<CloudBatchResponse> Function(CloudBatchRequest request)? handler;
  final requests = <CloudBatchRequest>[];
  final uploads = <_FakeUpload>[];

  @override
  CloudBatchUpload send(CloudBatchRequest request) {
    requests.add(request);
    final h = handler;
    final upload = _FakeUpload(
      h != null
          ? h(request)
          : Future.value(
              const CloudBatchResponse(
                statusCode: 200,
                body: '{"text":"hello"}',
              ),
            ),
    );
    uploads.add(upload);
    return upload;
  }
}

/// Closes every chunk it receives as its own segment.
class _ChunkSegmenter implements DictationSegmenter {
  final finished = <ClosedPcmSegment>[];
  var resetCalled = false;

  @override
  List<ClosedPcmSegment> accept(Uint8List pcm16) => [
    ClosedPcmSegment(pcm16: pcm16),
  ];

  @override
  List<ClosedPcmSegment> finish() {
    final out = List<ClosedPcmSegment>.from(finished);
    finished.clear();
    return out;
  }

  @override
  void reset() {
    resetCalled = true;
    finished.clear();
  }
}

CloudTranscriptionSource _source({String language = 'ar'}) =>
    CloudTranscriptionSource(
      providerId: 'g1',
      templateId: kGroqTemplateId,
      providerName: 'Groq personal',
      mode: CloudDictationMode.batch,
      language: language,
    );

_Directory _directory({String? key = 'gsk_test_key'}) => _Directory(
  records: const {
    'g1': CloudProviderRecord(
      id: 'g1',
      templateId: kGroqTemplateId,
      displayName: 'Groq personal',
    ),
  },
  keys: {'g1': key},
);

Future<List<SttEvent>> _run(
  GroqBatchRecognizer engine,
  Future<void> Function() body,
) async {
  final events = <SttEvent>[];
  final sub = engine.events.listen(events.add);
  await engine.start(
    cloudModelFiles(modelId: engine.modelId, language: engine.language),
    modelId: engine.modelId,
  );
  await body();
  await pumpEventQueue();
  await sub.cancel();
  return events;
}

Future<List<String>> _logs(Future<void> Function() body) async {
  final lines = <String>[];
  final sub = Logger.root.onRecord.listen(
    (record) => lines.add('${record.level.name} ${record.message}'),
  );
  try {
    await body();
  } finally {
    await sub.cancel();
  }
  return lines;
}

void main() {
  group('multipart batch wire', () {
    test('pcm16 is wrapped in a RIFF/WAVE header without a size change', () {
      final pcm = Uint8List.fromList(List.filled(64, 1));
      final wav = wavBytesFromPcm16(pcm);
      expect(wav.length, 44 + pcm.length);
      final view = ByteData.sublistView(wav);
      expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
      expect(String.fromCharCodes(wav.sublist(8, 12)), 'WAVE');
      expect(view.getUint32(4, Endian.little), 36 + pcm.length);
      expect(view.getUint16(22, Endian.little), 1, reason: 'mono');
      expect(view.getUint32(24, Endian.little), 16000);
      expect(view.getUint16(34, Endian.little), 16);
      expect(view.getUint32(40, Endian.little), pcm.length);
      expect(wav.sublist(44), pcm);
    });

    test('the body carries the fields and the file part', () {
      final body = batchMultipartBody(
        boundary: 'B',
        fields: const {'model': 'm', 'language': 'ar'},
        filename: 'segment.wav',
        contentType: 'audio/wav',
        bytes: Uint8List.fromList([9, 9]),
      );
      final text = String.fromCharCodes(body);
      expect(
        text,
        contains('Content-Disposition: form-data; name="model"\r\n\r\nm'),
      );
      expect(text, contains('name="language"\r\n\r\nar'));
      expect(
        text,
        contains(
          'Content-Disposition: form-data; name="file"; '
          'filename="segment.wav"\r\nContent-Type: audio/wav',
        ),
      );
      expect(text, endsWith('\r\n--B--\r\n'));
    });
  });

  group('Groq batch recognizer', () {
    test('sends nothing until the take ends, then one request', () async {
      final transport = _FakeTransport();
      final engine = GroqBatchRecognizer(
        source: _source(),
        directory: _directory(),
        transport: transport,
      );
      final events = await _run(engine, () async {
        engine.acceptAudio(Uint8List.fromList(List.filled(320, 3)));
        engine.acceptAudio(Uint8List.fromList(List.filled(320, 3)));
        expect(transport.requests, isEmpty);
        await engine.finish();
      });
      expect(transport.requests, hasLength(1));
      final request = transport.requests.single;
      expect(
        request.uri.toString(),
        'https://api.groq.com/openai/v1/audio/transcriptions',
      );
      expect(request.apiKey, 'gsk_test_key');
      expect(request.fields['model'], 'whisper-large-v3-turbo');
      expect(request.fields['language'], 'ar');
      expect(request.fields['response_format'], 'json');
      expect(request.filename, 'segment.wav');
      expect(request.contentType, 'audio/wav');
      expect(request.bytes.length, 640 + 44);
      final finals = events.whereType<SttFinalEvent>().toList();
      expect(finals, hasLength(1));
      expect(finals.single.text, 'hello');
      expect(finals.single.seq, 1);
      expect(finals.single.audioMs, 20);
      expect(events.whereType<SttDoneEvent>(), hasLength(1));
      expect(events.whereType<SttErrorEvent>(), isEmpty);
    });

    test('one request per closed segment, in order with rising seq', () async {
      var seen = 0;
      final transport = _FakeTransport(
        handler: (request) async => CloudBatchResponse(
          statusCode: 200,
          body: '{"text":"part ${seen++}"}',
        ),
      );
      final segmenter = _ChunkSegmenter();
      final engine = GroqBatchRecognizer(
        source: _source(),
        directory: _directory(),
        transport: transport,
        segmenter: segmenter,
      );
      final events = await _run(engine, () async {
        engine.acceptAudio(Uint8List.fromList(List.filled(64, 1)));
        await pumpEventQueue();
        expect(transport.requests, hasLength(1));
        engine.acceptAudio(Uint8List.fromList(List.filled(64, 2)));
        await pumpEventQueue();
        expect(transport.requests, hasLength(2));
        await engine.finish();
      });
      expect(transport.requests, hasLength(2));
      final finals = events.whereType<SttFinalEvent>().toList();
      expect(finals.map((f) => f.seq).toList(), [1, 2]);
      expect(finals.map((f) => f.text).toList(), ['part 0', 'part 1']);
      expect(events.whereType<SttDoneEvent>(), hasLength(1));
    });

    test(
      'the explicit language is sent as its ISO-639-1 primary tag',
      () async {
        final transport = _FakeTransport();
        final engine = GroqBatchRecognizer(
          source: _source(language: 'ar-EG'),
          directory: _directory(),
          transport: transport,
        );
        await _run(engine, () async {
          engine.acceptAudio(Uint8List.fromList(List.filled(32, 1)));
          await engine.finish();
        });
        expect(transport.requests.single.fields['language'], 'ar');
      },
    );

    test(
      'an over-limit segment is refused with a reason and nothing is sent',
      () async {
        final transport = _FakeTransport();
        const small = CloudTranscriptionBinding(
          templateId: kGroqTemplateId,
          mode: CloudDictationMode.batch,
          baseUrl: 'https://api.groq.com/openai/v1',
          model: 'whisper-large-v3-turbo',
          maxSegmentBytes: 32,
        );
        final engine = GroqBatchRecognizer(
          source: _source(),
          directory: _directory(),
          transport: transport,
          binding: small,
          segmenter: WholeTakeSegmenter(maxSegmentBytes: 1024),
        );
        final events = await _run(engine, () async {
          engine.acceptAudio(Uint8List.fromList(List.filled(640, 1)));
          await engine.finish();
        });
        expect(transport.requests, isEmpty);
        expect(
          events.whereType<SttErrorEvent>().single.error.code,
          'audio_too_large',
        );
        expect(events.whereType<SttFinalEvent>(), isEmpty);
        expect(events.whereType<SttDoneEvent>(), isEmpty);
      },
    );

    test('HTTP refusals map to their typed cause, never a retry', () async {
      const expected = {
        400: 'request_refused',
        401: 'auth_refused',
        403: 'auth_refused',
        413: 'audio_too_large',
        429: 'quota_exceeded',
        500: 'provider_unavailable',
        503: 'provider_unavailable',
      };
      for (final entry in expected.entries) {
        final transport = _FakeTransport(
          handler: (_) async =>
              CloudBatchResponse(statusCode: entry.key, body: 'secret body'),
        );
        final engine = GroqBatchRecognizer(
          source: _source(),
          directory: _directory(),
          transport: transport,
        );
        final events = await _run(engine, () async {
          engine.acceptAudio(Uint8List.fromList(List.filled(32, 1)));
          await engine.finish();
        });
        expect(transport.requests, hasLength(1), reason: '${entry.key}');
        final error = events.whereType<SttErrorEvent>().single.error;
        expect(error.code, entry.value, reason: '${entry.key}');
        expect(error.message, isNot(contains('secret body')));
        expect(events.whereType<SttFinalEvent>(), isEmpty);
        expect(events.whereType<SttDoneEvent>(), isEmpty);
      }
    });

    test('a timeout and an offline failure show their own cause', () async {
      final slow = _FakeTransport(
        handler: (_) => Completer<CloudBatchResponse>().future,
      );
      final timeoutEngine = GroqBatchRecognizer(
        source: _source(),
        directory: _directory(),
        transport: slow,
        requestTimeout: const Duration(milliseconds: 20),
      );
      final timeoutEvents = await _run(timeoutEngine, () async {
        timeoutEngine.acceptAudio(Uint8List.fromList(List.filled(32, 1)));
        await timeoutEngine.finish();
      });
      expect(
        timeoutEvents.whereType<SttErrorEvent>().single.error.code,
        'timeout',
      );

      final offline = _FakeTransport(
        handler: (_) async => throw const SocketException('offline'),
      );
      final offlineEngine = GroqBatchRecognizer(
        source: _source(),
        directory: _directory(),
        transport: offline,
      );
      final offlineEvents = await _run(offlineEngine, () async {
        offlineEngine.acceptAudio(Uint8List.fromList(List.filled(32, 1)));
        await offlineEngine.finish();
      });
      expect(
        offlineEvents.whereType<SttErrorEvent>().single.error.code,
        'offline',
      );
    });

    test('an unreadable answer is its own cause', () async {
      for (final body in ['not json', '{"nope": 1}', '[]']) {
        final transport = _FakeTransport(
          handler: (_) async => CloudBatchResponse(statusCode: 200, body: body),
        );
        final engine = GroqBatchRecognizer(
          source: _source(),
          directory: _directory(),
          transport: transport,
        );
        final events = await _run(engine, () async {
          engine.acceptAudio(Uint8List.fromList(List.filled(32, 1)));
          await engine.finish();
        });
        expect(
          events.whereType<SttErrorEvent>().single.error.code,
          'unreadable_response',
          reason: body,
        );
      }
    });

    test('a missing key or a vanished connection sends nothing', () async {
      final noKey = _FakeTransport();
      final missingKeyEngine = GroqBatchRecognizer(
        source: _source(),
        directory: _directory(key: null),
        transport: noKey,
      );
      final missingKeyEvents = await _run(missingKeyEngine, () async {
        missingKeyEngine.acceptAudio(Uint8List.fromList(List.filled(32, 1)));
        await missingKeyEngine.finish();
      });
      expect(
        missingKeyEvents.whereType<SttErrorEvent>().single.error.code,
        'missing_key',
      );
      expect(noKey.requests, isEmpty);

      final gone = _FakeTransport();
      final goneEngine = GroqBatchRecognizer(
        source: _source(),
        directory: _Directory(keys: const {'g1': 'gsk_test_key'}),
        transport: gone,
      );
      final goneEvents = await _run(goneEngine, () async {
        goneEngine.acceptAudio(Uint8List.fromList(List.filled(32, 1)));
        await goneEngine.finish();
      });
      expect(
        goneEvents.whereType<SttErrorEvent>().single.error.code,
        'source_not_found',
      );
      expect(gone.requests, isEmpty);
    });

    test('one failure stops later segments and never falls back', () async {
      final transport = _FakeTransport(
        handler: (_) async =>
            const CloudBatchResponse(statusCode: 401, body: '{"error":"bad"}'),
      );
      final engine = GroqBatchRecognizer(
        source: _source(),
        directory: _directory(),
        transport: transport,
        segmenter: _ChunkSegmenter(),
      );
      final events = await _run(engine, () async {
        engine.acceptAudio(Uint8List.fromList(List.filled(64, 1)));
        await pumpEventQueue();
        engine.acceptAudio(Uint8List.fromList(List.filled(64, 2)));
        await engine.finish();
      });
      expect(transport.requests, hasLength(1));
      expect(
        events.whereType<SttErrorEvent>().single.error.code,
        'auth_refused',
      );
      expect(events.whereType<SttFinalEvent>(), isEmpty);
    });

    test('cancel drops the open take and sends nothing', () async {
      final transport = _FakeTransport();
      final segmenter = _ChunkSegmenter();
      final engine = GroqBatchRecognizer(
        source: _source(),
        directory: _directory(),
        transport: transport,
        segmenter: segmenter,
      );
      final events = await _run(engine, () async {
        await engine.cancel();
        engine.acceptAudio(Uint8List.fromList(List.filled(64, 1)));
        await engine.finish();
      });
      expect(transport.requests, isEmpty);
      expect(segmenter.resetCalled, isTrue);
      expect(events.whereType<SttFinalEvent>(), isEmpty);
      expect(events.whereType<SttDoneEvent>(), isEmpty);
    });

    test(
      'a cancel during an upload aborts it at once and its late text never lands',
      () async {
        final gate = Completer<CloudBatchResponse>();
        var served = 0;
        final transport = _FakeTransport(
          handler: (_) {
            served++;
            if (served == 1) return gate.future;
            return Future.value(
              const CloudBatchResponse(
                statusCode: 200,
                body: '{"text":"next"}',
              ),
            );
          },
        );
        final engine = GroqBatchRecognizer(
          source: _source(),
          directory: _directory(),
          transport: transport,
          segmenter: _ChunkSegmenter(),
        );
        final events = <SttEvent>[];
        final sub = engine.events.listen(events.add);
        await engine.start(
          cloudModelFiles(modelId: engine.modelId, language: engine.language),
          modelId: engine.modelId,
        );
        engine.acceptAudio(Uint8List.fromList(List.filled(64, 1)));
        await pumpEventQueue();
        expect(transport.uploads, hasLength(1));
        final upload = transport.uploads.single;
        expect(upload.aborted, isFalse);

        // Cancel returns at once and aborts the open upload.
        await engine.cancel().timeout(const Duration(seconds: 1));
        expect(upload.aborted, isTrue);

        // The late answer of the abandoned take arrives while the next take
        // runs: it must emit no text.
        final nextGate = Completer<void>();
        unawaited(() async {
          await nextGate.future;
          gate.complete(
            const CloudBatchResponse(
              statusCode: 200,
              body: '{"text":"stale take"}',
            ),
          );
        }());
        await engine.reset();
        engine.acceptAudio(Uint8List.fromList(List.filled(64, 2)));
        await pumpEventQueue();
        nextGate.complete();
        await engine.finish();
        await pumpEventQueue();
        await sub.cancel();

        expect(transport.requests, hasLength(2));
        final finals = events.whereType<SttFinalEvent>().toList();
        expect(finals.map((f) => f.text).toList(), ['next']);
      },
    );

    test('no audio, transcript text, or key reaches a log', () async {
      const key = 'gsk_SECRETKEY_do_not_log';
      const transcript = 'hidden transcript sentence';
      final pcm = Uint8List.fromList(List.filled(640, 0xAB));
      final transport = _FakeTransport(
        handler: (_) async => const CloudBatchResponse(
          statusCode: 200,
          body: '{"text":"hidden transcript sentence"}',
        ),
      );
      final logs = await _logs(() async {
        final engine = GroqBatchRecognizer(
          source: _source(),
          directory: _directory(key: key),
          transport: transport,
        );
        await engine.start(
          cloudModelFiles(modelId: engine.modelId, language: engine.language),
          modelId: engine.modelId,
        );
        engine.acceptAudio(pcm);
        await engine.finish();
        await engine.dispose();
      });
      final joined = logs.join('\n');
      expect(joined, isNot(contains(key)));
      expect(joined, isNot(contains(transcript)));
      expect(joined, isNot(contains('hidden')));
      expect(joined, contains('requests=1'));
      expect(joined, contains('chars=${transcript.length}'));
    });
  });
}
