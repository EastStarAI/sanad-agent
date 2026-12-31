/// Groq batch transcription (746h): one multipart request per closed PCM
/// segment on the OpenAI-compatible `/v1/audio/transcriptions` wire.
///
/// The recognizer never falls back: a refused key, limit, timeout or offline
/// answer is published once as its typed cause, and no later segment is sent.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'cloud_batch_transport.dart';
import 'cloud_provider_directory.dart';
import 'cloud_transcription_bindings.dart';
import 'dictation_cloud.dart';
import 'dictation_pcm_segment.dart';

/// The ISO-639-1 language code Groq expects for an explicit language
/// (`ar-EG` is sent as `ar`; the endpoint accepts primary tags only).
String groqLanguageCode(String language) {
  final primary = language.trim().split(RegExp(r'[-_]')).first.toLowerCase();
  return primary.isEmpty ? 'ar' : primary;
}

/// The transcript text of a `response_format: json` answer, or null when the
/// body is not the promised shape.
String? parseGroqTranscript(String body) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is! Map) return null;
    final text = decoded['text'];
    return text is String ? text : null;
  } on FormatException {
    return null;
  }
}

/// Multipart batch recognizer for one Groq provider connection.
class GroqBatchRecognizer extends CloudTranscriptionEngine {
  GroqBatchRecognizer({
    required CloudTranscriptionSource source,
    required CloudProviderDirectory directory,
    required CloudBatchTransport transport,
    CloudTranscriptionBinding binding = kGroqBatchTranscription,
    DictationSegmenter? segmenter,
    Duration requestTimeout = const Duration(seconds: 45),
  }) : _source = source,
       _directory = directory,
       _transport = transport,
       _binding = binding,
       _requestTimeout = requestTimeout,
       _segmenter =
           segmenter ??
           // Only the Groq batch binding reaches this recognizer, and it
           // always declares its segment cap.
           WholeTakeSegmenter(maxSegmentBytes: binding.maxSegmentBytes!),
       super(modelId: cloudModelId(source), language: source.language);

  final CloudTranscriptionSource _source;
  final CloudProviderDirectory _directory;
  final CloudBatchTransport _transport;
  final CloudTranscriptionBinding _binding;
  final Duration _requestTimeout;
  final DictationSegmenter _segmenter;

  /// One request at a time, in segment order.
  Future<void> _chain = Future<void>.value();
  int _requests = 0;
  int _audioBytes = 0;

  /// The upload in flight, if any; cancel aborts it at once.
  CloudBatchUpload? _upload;

  @override
  void onAudio(Uint8List pcm16) {
    _audioBytes += pcm16.length;
    for (final segment in _segmenter.accept(pcm16)) {
      _enqueue(segment);
    }
  }

  @override
  Future<void> drain() async {
    for (final segment in _segmenter.finish()) {
      _enqueue(segment);
    }
    await _chain;
    if (!failed && !cancelled && _requests > 0) {
      logCounts('cloud take: requests=$_requests audio_bytes=$_audioBytes');
    }
  }

  void _enqueue(ClosedPcmSegment segment) {
    _chain = _chain.then((_) => _send(segment));
  }

  @override
  void onReset() {
    _segmenter.reset();
    _chain = Future<void>.value();
    _requests = 0;
    _audioBytes = 0;
  }

  @override
  void onCancel() {
    _segmenter.reset();
    final upload = _upload;
    _upload = null;
    upload?.abort();
  }

  Future<void> _send(ClosedPcmSegment segment) async {
    if (failed || cancelled) return;
    if (segment.pcm16.isEmpty) return;
    if (segment.bytes > _binding.maxSegmentBytes!) {
      fail(CloudDictationFailure.audioTooLarge());
      return;
    }
    final apiKey = _directory.apiKey(_source.providerId);
    if (apiKey == null) {
      fail(CloudDictationFailure.missingKey());
      return;
    }
    if (_directory.find(_source.providerId) == null) {
      fail(CloudDictationFailure.sourceNotFound());
      return;
    }
    final wav = wavBytesFromPcm16(segment.pcm16);
    final request = CloudBatchRequest(
      uri: Uri.parse('${_binding.baseUrl!}/audio/transcriptions'),
      apiKey: apiKey,
      fields: {
        'model': _binding.model,
        'language': groqLanguageCode(_source.language),
        'response_format': 'json',
      },
      filename: 'segment.wav',
      contentType: 'audio/wav',
      bytes: wav,
    );
    _requests++;
    final clock = Stopwatch()..start();
    final take = this.take;
    final upload = _transport.send(request);
    _upload = upload;
    final CloudBatchResponse response;
    try {
      response = await upload.response.timeout(_requestTimeout);
    } on Object catch (error) {
      if (identical(_upload, upload)) _upload = null;
      // A cancel aborted this upload: nothing more is sent or emitted, and a
      // late answer can never reach the next take.
      if (cancelled || take != this.take || error is CloudBatchAborted) return;
      upload.abort();
      fail(CloudDictationFailure.fromTransportError(error));
      return;
    }
    if (identical(_upload, upload)) _upload = null;
    clock.stop();
    if (cancelled || take != this.take) return;
    logCounts('cloud segment: bytes=${wav.length} audio_ms=${segment.audioMs}');
    if (response.statusCode != 200) {
      fail(CloudDictationFailure.fromHttpStatus(response.statusCode));
      return;
    }
    final text = parseGroqTranscript(response.body);
    if (text == null) {
      fail(CloudDictationFailure.unreadableResponse());
      return;
    }
    logCounts(
      'cloud transcript: chars=${text.length} ms=${clock.elapsedMilliseconds}',
    );
    emitFinal(
      text: text,
      audioMs: segment.audioMs,
      decodeMs: clock.elapsedMilliseconds,
    );
  }
}
