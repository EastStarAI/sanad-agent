/// The batch transcription wire common to cloud batch sources: one multipart
/// request per closed segment, one response, and the WAV container a PCM16
/// segment is wrapped in.
///
/// The transport is an interface so tests drive a fake and no real network or
/// key is ever used; the HTTP implementation speaks the pinned OpenAI-compatible
/// multipart wire (`POST <base>/audio/transcriptions`).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'dictation_cloud.dart';

/// Largest provider answer the transport accepts, for any status code. A
/// transcription answer is one JSON object whose `text` is a transcript of one
/// bounded audio segment; a larger body is refused instead of accumulated.
const int kMaxCloudBatchResponseBytes = 1024 * 1024;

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

/// Thrown when an upload was aborted by the user (cancel during an upload):
/// the request is closed at once and no answer ever arrives.
class CloudBatchAborted implements Exception {
  const CloudBatchAborted();

  @override
  String toString() => 'CloudBatchAborted';
}

/// One batch upload in flight. [abort] stops it at once.
abstract class CloudBatchUpload {
  /// The answer, or an error when the upload fails or is aborted.
  Future<CloudBatchResponse> get response;

  /// Closes the request at once so no answer arrives and nothing more is
  /// uploaded; [response] fails with [CloudBatchAborted].
  void abort();
}

/// Sends one batch transcription request. Faked in tests.
abstract class CloudBatchTransport {
  /// Starts one request. The caller owns the upload and aborts it on cancel.
  CloudBatchUpload send(CloudBatchRequest request);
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

/// The one redirect rule shared by every cloud wire that carries a credential:
/// the key travels only to the fixed address, so a redirect answer (3xx) is
/// returned as it is and never followed.
void denyCloudRedirects(HttpClientRequest request) {
  request.followRedirects = false;
  request.maxRedirects = 0;
}

/// Production transport over [HttpClient]. The credential lives only in the
/// request header and never reaches a log.
class HttpCloudBatchTransport implements CloudBatchTransport {
  HttpCloudBatchTransport({HttpClient Function()? clientFactory})
    : _clientFactory = clientFactory ?? HttpClient.new;

  final HttpClient Function() _clientFactory;

  @override
  CloudBatchUpload send(CloudBatchRequest request) =>
      _HttpBatchUpload(request, _clientFactory());
}

/// One HTTP batch upload. [abort] closes the underlying client with force, so
/// an in-flight request is dropped without waiting for the provider's answer.
class _HttpBatchUpload implements CloudBatchUpload {
  _HttpBatchUpload(this._request, this._client) {
    unawaited(_run());
  }

  final CloudBatchRequest _request;
  final HttpClient _client;
  final Completer<CloudBatchResponse> _done = Completer<CloudBatchResponse>();
  bool _aborted = false;

  @override
  Future<CloudBatchResponse> get response => _done.future;

  @override
  void abort() {
    if (_aborted) return;
    _aborted = true;
    _client.close(force: true);
    if (!_done.isCompleted) _done.completeError(const CloudBatchAborted());
  }

  Future<void> _run() async {
    try {
      final boundary =
          '----sanad-dictation-${DateTime.now().microsecondsSinceEpoch}';
      final body = batchMultipartBody(
        boundary: boundary,
        fields: _request.fields,
        filename: _request.filename,
        contentType: _request.contentType,
        bytes: _request.bytes,
      );
      final httpRequest = await _client.postUrl(_request.uri);
      if (_aborted) return;
      denyCloudRedirects(httpRequest);
      httpRequest.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${_request.apiKey}',
      );
      httpRequest.headers.contentType = ContentType(
        'multipart',
        'form-data',
        parameters: {'boundary': boundary},
      );
      httpRequest.contentLength = body.length;
      httpRequest.add(body);
      final response = await httpRequest.close();
      final text = await _readBounded(response);
      if (!_done.isCompleted) {
        _done.complete(
          CloudBatchResponse(statusCode: response.statusCode, body: text),
        );
      }
    } on Object catch (error, stack) {
      if (!_done.isCompleted) _done.completeError(error, stack);
    } finally {
      _client.close(force: true);
    }
  }

  /// Reads the whole answer only while it stays inside
  /// [kMaxCloudBatchResponseBytes]; a larger answer (any status code) fails the
  /// upload with a typed cause and the connection is dropped.
  Future<String> _readBounded(HttpClientResponse response) async {
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response) {
      if (bytes.length + chunk.length > kMaxCloudBatchResponseBytes) {
        throw CloudDictationFailure.responseTooLarge();
      }
      bytes.add(chunk);
    }
    return utf8.decode(bytes.takeBytes(), allowMalformed: true);
  }
}
