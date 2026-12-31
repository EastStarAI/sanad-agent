import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:sanad_agent/infrastructure/stt/cloud_batch_transport.dart';
import 'package:sanad_agent/infrastructure/stt/stt_types.dart';
import 'package:test/test.dart';

void main() {
  late HttpServer server;
  var hits = <String>[];

  setUp(() async {
    hits = <String>[];
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  });

  tearDown(() async {
    await server.close(force: true);
  });

  CloudBatchRequest request() => CloudBatchRequest(
    uri: Uri.parse(
      'http://${server.address.address}:${server.port}/audio/transcriptions',
    ),
    apiKey: 'gsk_test_key',
    fields: const {
      'model': 'whisper-large-v3-turbo',
      'language': 'ar',
      'response_format': 'json',
    },
    filename: 'segment.wav',
    contentType: 'audio/wav',
    bytes: Uint8List.fromList([1, 2, 3]),
  );

  Future<void> serve(Future<void> Function(HttpRequest request) handler) async {
    server.listen((incoming) async {
      hits.add(incoming.uri.path);
      try {
        await handler(incoming);
      } on Object {
        // A client that aborted the connection mid-answer is the point of the
        // oversized-response cases; the server side is not under test.
      }
    });
  }

  test('posts the multipart body and returns the bounded answer', () async {
    String? authorization;
    String? contentType;
    var bodyLength = 0;
    await serve((request) async {
      authorization = request.headers.value(HttpHeaders.authorizationHeader);
      contentType = request.headers.value(HttpHeaders.contentTypeHeader);
      bodyLength = await request.fold<int>(
        0,
        (total, chunk) => total + chunk.length,
      );
      request.response
        ..statusCode = 200
        ..write('{"text":"hello"}');
      await request.response.close();
    });
    final upload = HttpCloudBatchTransport().send(request());
    final response = await upload.response;

    expect(response.statusCode, 200);
    expect(response.body, '{"text":"hello"}');
    expect(authorization, 'Bearer gsk_test_key');
    expect(contentType, startsWith('multipart/form-data; boundary='));
    expect(bodyLength, greaterThan(0));
    expect(hits, ['/audio/transcriptions']);
  });

  test('a redirect is returned as its 3xx answer and never followed', () async {
    await serve((request) async {
      await request.drain<void>();
      if (request.uri.path == '/audio/transcriptions') {
        request.response
          ..statusCode = 302
          ..headers.set(HttpHeaders.locationHeader, '/elsewhere');
        await request.response.close();
        return;
      }
      request.response
        ..statusCode = 200
        ..write('{"text":"leaked"}');
      await request.response.close();
    });
    final upload = HttpCloudBatchTransport().send(request());
    final response = await upload.response;

    expect(response.statusCode, 302);
    expect(hits, ['/audio/transcriptions']);
  });

  test('an oversized 200 answer fails with response_too_large', () async {
    final oversized = Uint8List(kMaxCloudBatchResponseBytes + 1)
      ..fillRange(0, kMaxCloudBatchResponseBytes + 1, 0x61);
    await serve((request) async {
      await request.drain<void>();
      request.response.statusCode = 200;
      request.response.add(oversized);
      await request.response.close();
    });
    final upload = HttpCloudBatchTransport().send(request());

    await expectLater(
      upload.response,
      throwsA(
        isA<SttException>().having((e) => e.code, 'code', 'response_too_large'),
      ),
    );
  });

  test('an oversized non-200 answer fails with response_too_large', () async {
    final oversized = Uint8List(kMaxCloudBatchResponseBytes + 1)
      ..fillRange(0, kMaxCloudBatchResponseBytes + 1, 0x61);
    await serve((request) async {
      await request.drain<void>();
      request.response.statusCode = 500;
      request.response.add(oversized);
      await request.response.close();
    });
    final upload = HttpCloudBatchTransport().send(request());

    await expectLater(
      upload.response,
      throwsA(
        isA<SttException>().having((e) => e.code, 'code', 'response_too_large'),
      ),
    );
  });
}
