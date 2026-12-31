/// The cloud read-aloud engine behind `tts_engine.dart`: one streaming
/// request per sentence, driven by a [CloudTtsBinding], emitting 24 kHz mono
/// 16-bit little-endian PCM unchanged.
///
/// The key is read from the provider runtime at request time and sent only in
/// the binding's header; it never enters a URL, a log or an error. Cancel
/// closes the request at once and late sound is dropped.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../stt/cloud_batch_transport.dart' show denyCloudRedirects;
import '../stt/cloud_provider_directory.dart';
import 'cloud_tts_bindings.dart';
import 'tts_engine.dart';

/// One streaming voice request: address, headers (key included) and body.
class CloudTtsCall {
  const CloudTtsCall({
    required this.uri,
    required this.headers,
    required this.body,
  });

  final Uri uri;
  final Map<String, String> headers;
  final String body;
}

/// One open streaming answer.
abstract class CloudTtsStream {
  /// One JSON text per provider event; a failure arrives as an error.
  Stream<String> get events;

  /// Closes the request at once; no later event is delivered.
  void abort();
}

/// Opens one streaming voice request. Faked in tests.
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

  final CloudProviderDirectory _providers;
  final CloudTtsTransport _transport;
  final Map<String, _ActiveTts> _active = <String, _ActiveTts>{};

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
    unawaited(_start(id, text, controller));
    return controller.stream;
  }

  Future<void> _start(
    String id,
    String text,
    StreamController<Uint8List> controller,
  ) async {
    void fail(String code, String message) {
      if (controller.isClosed) return;
      controller.addError(TtsException(code, message));
      unawaited(controller.close());
    }

    if (text.length > binding.maxCharacters) {
      return fail('failed', 'sentence too long for this voice');
    }
    final provider = _providers.find(providerId);
    final key = _providers.apiKey(providerId);
    if (provider == null ||
        provider.templateId != binding.templateId ||
        key == null) {
      return fail('missing_key', 'The voice needs a stored key');
    }
    final CloudTtsStream stream;
    try {
      stream = _transport.open(
        CloudTtsCall(
          uri: Uri.parse(binding.endpoint),
          headers: {
            HttpHeaders.contentTypeHeader: 'application/json',
            binding.apiKeyHeader: key,
          },
          body: jsonEncode(binding.request(model, voiceId, text)),
        ),
      );
    } on Object {
      return fail('failed', 'voice request failed');
    }
    final active = _ActiveTts(stream);
    _active[id] = active;
    active.subscription = stream.events.listen(
      (event) {
        if (active.stopped || controller.isClosed) return;
        try {
          final decoded = jsonDecode(event);
          if (decoded is! Map) return;
          final data = binding.audioOf(Map<String, dynamic>.from(decoded));
          if (data != null) controller.add(base64Decode(data));
        } on Object catch (error) {
          active.stop();
          _active.remove(id);
          fail(
            error is TtsException ? error.code : 'failed',
            'unreadable voice answer',
          );
        }
      },
      onError: (Object error) {
        active.stop();
        _active.remove(id);
        fail(
          error is TtsException ? error.code : 'failed',
          'voice request failed',
        );
      },
      onDone: () {
        if (identical(_active[id], active)) _active.remove(id);
        if (!controller.isClosed) unawaited(controller.close());
      },
      cancelOnError: true,
    );
  }

  void _cancel(String id) {
    _active.remove(id)?.stop();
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
  _ActiveTts(this.stream);

  final CloudTtsStream stream;
  StreamSubscription<String>? subscription;
  bool stopped = false;

  /// Closes the request at once; late sound never reaches the caller.
  void stop() {
    if (stopped) return;
    stopped = true;
    unawaited(subscription?.cancel());
    stream.abort();
  }
}

/// Production transport over [HttpClient]: one POST to the fixed address, the
/// key only in its header, redirects refused, and each SSE `data:` payload
/// delivered as one event string.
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
  final StreamController<String> _events = StreamController<String>();
  bool _aborted = false;

  @override
  Stream<String> get events => _events.stream;

  @override
  void abort() {
    if (_aborted) return;
    _aborted = true;
    _client.close(force: true);
    if (!_events.isClosed) unawaited(_events.close());
  }

  Future<void> _run() async {
    try {
      final request = await _client.postUrl(_call.uri);
      if (_aborted) return;
      denyCloudRedirects(request);
      _call.headers.forEach(request.headers.set);
      request.add(utf8.encode(_call.body));
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        final body = await utf8.decoder.bind(response).join();
        if (!_aborted) {
          _events.addError(_statusError(response.statusCode, body));
        }
        return;
      }
      final data = StringBuffer();
      final lines = response
          .transform(utf8.decoder)
          .transform(const LineSplitter());
      await for (final line in lines) {
        if (_aborted) return;
        if (line.startsWith('data:')) {
          data.write(line.substring(5).trim());
        } else if (line.trim().isEmpty && data.isNotEmpty) {
          _events.add(data.toString());
          data.clear();
        }
      }
      if (data.isNotEmpty && !_aborted) _events.add(data.toString());
    } on Object catch (error) {
      if (!_aborted) {
        _events.addError(
          error is TtsException
              ? error
              : const TtsException('failed', 'voice request failed'),
        );
      }
    } finally {
      _client.close(force: true);
      if (!_events.isClosed) await _events.close();
    }
  }

  /// Maps a failed status without echoing the provider body or the key.
  TtsException _statusError(int status, String body) {
    if (status == 429 ||
        (status == 403 && body.toLowerCase().contains('quota'))) {
      return const TtsException('limit', 'voice limit reached');
    }
    return TtsException('failed', 'voice request failed (HTTP $status)');
  }
}
