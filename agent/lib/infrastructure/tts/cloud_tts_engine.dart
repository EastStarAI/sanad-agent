/// The cloud read-aloud engine behind `tts_engine.dart`: ordered POSTs on
/// the binding's pinned origin, decoded by the binding into 24 kHz mono
/// 16-bit little-endian PCM.
///
/// The engine is the single owner of POST, cancel, redirect, answer size and
/// answer time limits. The key is read from the provider runtime at speak
/// time and travels only in the request headers, never in a URL, log or
/// error. An answer succeeds only with valid sound and the provider's own
/// end; a failure prevents any further POST for the sentence. Cancel closes the
/// request and the output stream at once, and late sound is dropped.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../stt/cloud_batch_transport.dart' show denyCloudRedirects;
import '../stt/cloud_provider_directory.dart';
import 'cloud_tts_bindings.dart';
import 'tts_engine.dart';

/// Largest answer one sentence may receive, across all chunks.
const int kMaxCloudTtsAnswerBytes = 8 * 1024 * 1024;

/// Longest one sentence may take from POST to the provider's own end.
const Duration kCloudTtsAnswerDeadline = Duration(seconds: 60);

/// A provider error code safe to carry into one log line.
final RegExp _safeProviderCode = RegExp(r'^[a-z0-9_]{1,64}$');

/// The `error.code` of a refusal body, or null when the body carries none:
/// only the code is read, never the provider's message.
String? _providerErrorCode(String body) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is Map) {
      final error = decoded['error'];
      if (error is Map && error['code'] is String) {
        return error['code'] as String;
      }
    }
  } on Object {
    // A non-JSON refusal body maps by status alone.
  }
  return null;
}

/// Bounds of reading a failed status body.
const Duration kCloudTtsErrorReadDeadline = Duration(seconds: 10);
const int kMaxCloudTtsErrorBytes = 64 * 1024;

/// One POST: the resolved URI, every header and the JSON body bytes.
class CloudTtsCall {
  const CloudTtsCall({
    required this.uri,
    required this.headers,
    required this.body,
    this.requiresCompleteHttpFrame = false,
    this.requiredContentType,
    this.providerTemplate,
  });

  final Uri uri;
  final Map<String, String> headers;
  final List<int> body;

  /// The provider template of the binding that built this call, carried
  /// only so a refusal can be logged with it; never sent anywhere.
  final String? providerTemplate;

  /// Raw answers need a complete HTTP frame (Content-Length reached or the
  /// chunked encoding ended); a close-delimited end is ambiguous.
  final bool requiresCompleteHttpFrame;

  /// The documented media type of a successful answer; when set, an answer of
  /// any other type fails before a byte is emitted and never reports done.
  final String? requiredContentType;
}

/// One open answer: raw response bytes in arrival order and abort.
abstract class CloudTtsStream {
  Stream<List<int>> get bytes;

  /// Closes the request at once; no later byte is delivered.
  void abort();
}

/// Opens one answer. Faked in tests.
abstract class CloudTtsTransport {
  CloudTtsStream open(CloudTtsCall call);
}

/// An engine that cannot speak at all right now: every sentence fails with
/// one stable code and nothing is sent anywhere.
class UnavailableTtsEngine implements TtsEngine {
  const UnavailableTtsEngine(this.code);

  final String code;

  @override
  List<TtsVoice> get voices => TtsVoice.values;

  @override
  Stream<Uint8List> speak(
    String text, {
    required String id,
    TtsVoice voice = TtsVoice.male,
    double speed = 1.0,
  }) => Stream<Uint8List>.error(TtsException(code, 'voice unavailable'));

  @override
  Future<void> cancel(String id) async {}

  @override
  Future<void> close() async {}
}

class CloudTtsEngine implements TtsEngine {
  CloudTtsEngine({
    required this.binding,
    required CloudProviderDirectory providers,
    required this.providerId,
    String? model,
    String? voice,
    CloudTtsTransport? transport,
    this.voiceListGet,
    this.now,
    this.maxAnswerBytes = kMaxCloudTtsAnswerBytes,
    this.answerDeadline = kCloudTtsAnswerDeadline,
  }) : model = model ?? binding.defaultModel,
       voiceId = voice ?? binding.defaultVoice,
       _providers = providers,
       _transport = transport ?? HttpCloudTtsTransport();

  final CloudTtsBinding binding;

  /// Stored provider connection that owns the credential.
  final String providerId;

  /// Model of the chosen voice: the stored choice's, or the binding default.
  final String model;

  /// Voice id of the chosen voice: the stored choice's, or the binding default.
  final String voiceId;

  /// Test seam for the one account-voice list GET; null uses the production
  /// transport. The key never leaves a header.
  final CloudTtsGet? voiceListGet;

  /// Test seam for the short account-voice cache clock.
  final DateTime Function()? now;

  /// Largest answer accepted; beyond it the sentence fails, never retried.
  final int maxAnswerBytes;

  /// Longest one sentence may take from POST to the provider's own end.
  final Duration answerDeadline;

  final CloudProviderDirectory _providers;
  final CloudTtsTransport _transport;
  final Map<String, _ActiveTts> _active = <String, _ActiveTts>{};
  final Set<String> _starting = <String>{};
  final Set<String> _cancelledStarting = <String>{};

  /// The wire voices the read-aloud owner can ask for; the chosen cloud voice
  /// ([voiceId]) is what speaks.
  @override
  List<TtsVoice> get voices => TtsVoice.values;

  @override
  Stream<Uint8List> speak(
    String text, {
    required String id,
    TtsVoice voice = TtsVoice.male,
    double speed = 1.0,
  }) {
    late final StreamController<Uint8List> controller;
    controller = StreamController<Uint8List>(onCancel: () => _cancel(id));
    _starting.add(id);
    unawaited(_start(id, text, controller));
    return controller.stream;
  }

  Future<void> _start(
    String id,
    String text,
    StreamController<Uint8List> controller,
  ) async {
    void failNow(TtsException error) {
      if (controller.isClosed) return;
      controller.addError(error);
      unawaited(controller.close());
    }

    void closeSilently() {
      if (!controller.isClosed) unawaited(controller.close());
    }

    bool aborted() => controller.isClosed || _cancelledStarting.contains(id);

    final Iterator<CloudTtsCall> calls;
    try {
      final parts = cloudTtsRequestParts(binding, text);
      final provider = _providers.find(providerId);
      final key = _providers.apiKey(providerId);
      if (provider == null ||
          provider.templateId != binding.templateId ||
          key == null) {
        throw const TtsException('missing_key', 'The voice needs a stored key');
      }
      // The binding validates the voice id and builds the headers before any
      // provider request, so a malformed id sends nothing at all.
      calls = parts
          .map((part) {
            final spec = binding.request(
              apiKey: key,
              model: model,
              voice: voiceId,
              text: part,
            );
            return CloudTtsCall(
              uri: pinnedCloudTtsUri(binding.origin, spec.path, spec.query),
              headers: spec.headers,
              body: utf8.encode(jsonEncode(spec.body)),
              requiresCompleteHttpFrame: binding.requiresCompleteHttpFrame,
              requiredContentType: spec.answerContentType,
              providerTemplate: binding.templateId,
            );
          })
          .toList()
          .iterator;
      if (aborted()) {
        closeSilently();
        return;
      }
      // The binding knows the language of its voices; a text it cannot read
      // is refused before any request is sent or any credit is spent.
      if (!binding.acceptsLanguage(voice: voiceId, text: text)) {
        throw const TtsException(
          'unsupported_language',
          'voice cannot read this language',
        );
      }
      // A voice list kept on the provider account or in a public list is one
      // bounded cached GET, asked only here (a sentence must prove its model
      // and voice) or by the list command; a model or voice it does not list
      // is refused before the paid POST.
      if (binding.listsAccountVoices) {
        final voices = await binding.voices(
          apiKey: key,
          providerId: providerId,
          model: model,
          get: voiceListGet,
          now: now,
        );
        if (aborted()) {
          closeSilently();
          return;
        }
        if (!voices.any((offered) => offered.id == voiceId)) {
          throw const TtsException(
            'failed',
            'voice is not offered by this provider',
          );
        }
      }
    } on TtsException catch (error) {
      failNow(error);
      return;
    } on Object {
      failNow(const TtsException('failed', 'voice request failed'));
      return;
    } finally {
      _starting.remove(id);
      _cancelledStarting.remove(id);
    }

    final active = _ActiveTts(controller);
    _active[id] = active;
    var answerBytes = 0;

    void stopActive(TtsException error) {
      if (identical(_active[id], active)) _active.remove(id);
      active.stop(error: error);
    }

    void listenNext() {
      if (active.stopped) return;
      if (!calls.moveNext()) {
        if (identical(_active[id], active)) _active.remove(id);
        active.finish();
        return;
      }
      final CloudTtsStream stream;
      final CloudTtsDecoder decoder;
      try {
        decoder = binding.decoder();
        stream = _transport.open(calls.current);
        active.stream = stream;
      } on Object {
        stopActive(const TtsException('failed', 'voice request failed'));
        return;
      }
      var soundBytes = 0;
      active.subscription = stream.bytes.listen(
        (chunk) {
          if (active.stopped) return;
          answerBytes += chunk.length;
          if (answerBytes > maxAnswerBytes) {
            stopActive(const TtsException('failed', 'voice answer too large'));
            return;
          }
          final List<Uint8List> pieces;
          try {
            pieces = decoder.add(chunk);
          } on TtsException catch (error) {
            stopActive(error);
            return;
          } on Object {
            stopActive(const TtsException('failed', 'unreadable voice answer'));
            return;
          }
          for (final pcm in pieces) {
            if (active.stopped || pcm.isEmpty) continue;
            soundBytes += pcm.length;
            controller.add(pcm);
          }
        },
        onError: (Object error) {
          stopActive(
            error is TtsException
                ? error
                : const TtsException('failed', 'voice answer failed'),
          );
        },
        onDone: () {
          if (active.stopped) return;
          try {
            decoder.close();
          } on TtsException catch (error) {
            stopActive(error);
            return;
          }
          if (soundBytes == 0 || soundBytes.isOdd) {
            stopActive(
              const TtsException(
                'failed',
                'voice answer has no complete sound',
              ),
            );
            return;
          }
          listenNext();
        },
        cancelOnError: true,
      );
    }

    active.deadline = Timer(
      answerDeadline,
      () => stopActive(const TtsException('failed', 'voice answer timed out')),
    );
    listenNext();
  }

  void _cancel(String id) {
    final active = _active.remove(id);
    if (active != null) {
      active.stop();
      return;
    }
    if (_starting.contains(id)) _cancelledStarting.add(id);
  }

  @override
  Future<void> cancel(String id) async => _cancel(id);

  @override
  Future<void> close() async {
    for (final active in _active.values.toList()) {
      active.stop();
    }
    _active.clear();
  }
}

class _ActiveTts {
  _ActiveTts(this.controller);

  CloudTtsStream? stream;
  final StreamController<Uint8List> controller;
  StreamSubscription<List<int>>? subscription;
  Timer? deadline;
  bool stopped = false;

  /// Ends the request now: no later byte reaches the caller and the output
  /// stream is closed (with [error] when the request failed).
  void stop({TtsException? error}) {
    if (stopped) return;
    stopped = true;
    deadline?.cancel();
    deadline = null;
    unawaited(subscription?.cancel());
    stream?.abort();
    if (controller.isClosed) return;
    if (error != null) controller.addError(error);
    unawaited(controller.close());
  }

  /// The answer completed with sound: close the output stream.
  void finish() {
    if (stopped) return;
    stopped = true;
    deadline?.cancel();
    deadline = null;
    if (!controller.isClosed) unawaited(controller.close());
  }
}

/// Production transport over [HttpClient]: one POST, the key only in a header,
/// redirects refused, and the response body as raw bytes.
class HttpCloudTtsTransport implements CloudTtsTransport {
  HttpCloudTtsTransport({HttpClient Function()? clientFactory})
    : _clientFactory = clientFactory ?? HttpClient.new;

  final HttpClient Function() _clientFactory;

  @override
  CloudTtsStream open(CloudTtsCall call) =>
      _HttpCloudTtsStream(call, _clientFactory());
}

class _HttpCloudTtsStream implements CloudTtsStream {
  _HttpCloudTtsStream(this._call, this._client) {
    unawaited(_run());
  }

  final CloudTtsCall _call;
  final HttpClient _client;
  final StreamController<List<int>> _bytes = StreamController<List<int>>();
  bool _aborted = false;

  @override
  Stream<List<int>> get bytes => _bytes.stream;

  @override
  void abort() {
    if (_aborted) return;
    _aborted = true;
    _client.close(force: true);
    if (!_bytes.isClosed) unawaited(_bytes.close());
  }

  Future<void> _run() async {
    try {
      final request = await _client.postUrl(_call.uri);
      if (_aborted) return;
      denyCloudRedirects(request);
      _call.headers.forEach(request.headers.set);
      request.add(_call.body);
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        final body = await _errorBody(response);
        if (!_aborted && !_bytes.isClosed) {
          _bytes.addError(_statusError(response.statusCode, body));
        }
        return;
      }
      if (_call.requiredContentType != null &&
          response.headers.contentType?.mimeType.toLowerCase() !=
              _call.requiredContentType) {
        throw TtsException(
          'failed',
          'voice answer is not ${_call.requiredContentType}',
        );
      }
      if (_call.requiresCompleteHttpFrame &&
          response.contentLength < 0 &&
          !response.headers.chunkedTransferEncoding) {
        throw const TtsException('failed', 'voice answer has an unclear end');
      }
      // HttpClient validates wire framing before decompressing the body.
      await for (final chunk in response) {
        if (_aborted || _bytes.isClosed) return;
        _bytes.add(chunk);
      }
    } on Object catch (error) {
      if (!_aborted && !_bytes.isClosed) {
        _bytes.addError(
          error is TtsException
              ? error
              : const TtsException('failed', 'voice request failed'),
        );
      }
    } finally {
      _client.close(force: true);
      if (!_bytes.isClosed) await _bytes.close();
    }
  }

  /// Reads a failed status body inside the error cap and deadline; a body
  /// past either is cut, never retried.
  Future<String> _errorBody(HttpClientResponse response) async {
    final bytes = BytesBuilder(copy: false);
    try {
      await for (final chunk in response.timeout(kCloudTtsErrorReadDeadline)) {
        if (bytes.length + chunk.length > kMaxCloudTtsErrorBytes) break;
        bytes.add(chunk);
      }
    } on Object {
      // A cut error body still maps by status alone.
    }
    return utf8.decode(bytes.takeBytes(), allowMalformed: true);
  }

  /// Maps a failed status without echoing the provider body or the key.
  TtsException _statusError(int status, String body) {
    final rawCode = _providerErrorCode(body);
    final safeCode = rawCode != null && _safeProviderCode.hasMatch(rawCode)
        ? rawCode
        : null;
    TtsException refusal(String code, String message) => TtsException(
      code,
      message,
      providerTemplate: _call.providerTemplate,
      httpStatus: status,
      providerCode: safeCode,
    );
    if (rawCode == 'model_terms_required') {
      return refusal('terms_required', 'voice terms required');
    }
    if (status == 429 ||
        (status == 403 && body.toLowerCase().contains('quota'))) {
      return refusal('limit', 'voice limit reached');
    }
    return refusal('failed', 'voice request failed (HTTP $status)');
  }
}
