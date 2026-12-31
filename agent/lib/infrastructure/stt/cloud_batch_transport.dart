/// The batch transcription wire common to cloud batch sources: one multipart
/// request per closed segment, one response, and the WAV container a PCM16
/// segment is wrapped in.
///
/// The transport is an interface so tests drive a fake and no real network or
/// key is ever used; the HTTP implementation speaks the pinned OpenAI-compatible
/// multipart wire (`POST <base>/audio/transcriptions`).
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// One multipart batch transcription request.
class CloudBatchRequest {
  const CloudBatchRequest({
    required this.uri,
    required this.apiKey,
    required this.fields,
    required this.filename,
    required this.contentType,
    required this.bytes,
  });

  /// Full endpoint URI.
  final Uri uri;

  /// Credential sent as `Authorization: Bearer <apiKey>`.
  final String apiKey;

  /// Plain multipart form fields (`model`, `language`, `response_format`).
  final Map<String, String> fields;

  /// File part name.
  final String filename;

  /// File part content type.
  final String contentType;

  /// File part bytes (the WAV container of one closed PCM segment).
  final Uint8List bytes;
}

/// Status and body of one batch transcription answer.
class CloudBatchResponse {
  const CloudBatchResponse({required this.statusCode, required this.body});

  final int statusCode;
  final String body;
}

/// Sends one batch transcription request. Faked in tests.
abstract class CloudBatchTransport {
  Future<CloudBatchResponse> send(CloudBatchRequest request);
}

/// Wraps 16 kHz mono PCM16 little-endian bytes in a RIFF/WAVE container: the
/// accepted file type the pinned evidence names, with no transcode or size
/// change beyond the 44-byte header.
Uint8List wavBytesFromPcm16(Uint8List pcm16, {int sampleRate = 16000}) {
  const channels = 1;
  const bitsPerSample = 16;
  final blockAlign = channels * bitsPerSample ~/ 8;
  final byteRate = sampleRate * blockAlign;
  final dataBytes = pcm16.length;
  final header = ByteData(44);
  header.setUint32(0, 0x46464952, Endian.little); // "RIFF"
  header.setUint32(4, 36 + dataBytes, Endian.little);
  header.setUint32(8, 0x45564157, Endian.little); // "WAVE"
  header.setUint32(12, 0x20746d66, Endian.little); // "fmt "
  header.setUint32(16, 16, Endian.little);
  header.setUint16(20, 1, Endian.little); // PCM
  header.setUint16(22, channels, Endian.little);
  header.setUint32(24, sampleRate, Endian.little);
  header.setUint32(28, byteRate, Endian.little);
  header.setUint16(32, blockAlign, Endian.little);
  header.setUint16(34, bitsPerSample, Endian.little);
  header.setUint32(36, 0x61746164, Endian.little); // "data"
  header.setUint32(40, dataBytes, Endian.little);
  return (BytesBuilder(copy: false)
        ..add(header.buffer.asUint8List())
        ..add(pcm16))
      .takeBytes();
}

/// Serializes one request as a `multipart/form-data` body.
Uint8List batchMultipartBody({
  required String boundary,
  required Map<String, String> fields,
  required String filename,
  required String contentType,
  required Uint8List bytes,
}) {
  final builder = BytesBuilder(copy: false);
  void addText(String text) => builder.add(utf8.encode(text));
  for (final field in fields.entries) {
    addText('--$boundary\r\n');
    addText('Content-Disposition: form-data; name="${field.key}"\r\n\r\n');
    addText('${field.value}\r\n');
  }
  addText('--$boundary\r\n');
  addText(
    'Content-Disposition: form-data; name="file"; filename="$filename"\r\n',
  );
  addText('Content-Type: $contentType\r\n\r\n');
  builder.add(bytes);
  addText('\r\n--$boundary--\r\n');
  return builder.takeBytes();
}

/// Production transport over [HttpClient]. The credential lives only in the
/// request header and never reaches a log.
class HttpCloudBatchTransport implements CloudBatchTransport {
  HttpCloudBatchTransport({HttpClient Function()? clientFactory})
    : _clientFactory = clientFactory ?? HttpClient.new;

  final HttpClient Function() _clientFactory;

  @override
  Future<CloudBatchResponse> send(CloudBatchRequest request) async {
    final client = _clientFactory();
    try {
      final boundary =
          '----sanad-dictation-${DateTime.now().microsecondsSinceEpoch}';
      final body = batchMultipartBody(
        boundary: boundary,
        fields: request.fields,
        filename: request.filename,
        contentType: request.contentType,
        bytes: request.bytes,
      );
      final httpRequest = await client.postUrl(request.uri);
      httpRequest.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${request.apiKey}',
      );
      httpRequest.headers.contentType = ContentType(
        'multipart',
        'form-data',
        parameters: {'boundary': boundary},
      );
      httpRequest.contentLength = body.length;
      httpRequest.add(body);
      final response = await httpRequest.close();
      final text = await utf8.decoder.bind(response).join();
      return CloudBatchResponse(statusCode: response.statusCode, body: text);
    } finally {
      client.close(force: true);
    }
  }
}
