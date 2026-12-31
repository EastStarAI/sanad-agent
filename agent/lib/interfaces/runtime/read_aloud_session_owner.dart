/// Maps the read-aloud requests of every connected Client to the one engine.
///
/// It knows no transport: a request carries the identity of its Client and the
/// function that answers that Client alone. Nothing is stored in a
/// conversation, and no text enters the log.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:sanad_agent/infrastructure/tts/tts_engine.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';

/// Longest text one request may carry, in UTF-16 code units.
const int kReadAloudMaxTextLength = 2000;

/// Most PCM bytes in one `read_aloud.audio` event: base64 makes them exactly
/// 64 KiB, the wire limit of one piece. The number is even, so a piece never
/// cuts a 16-bit sample.
const int kReadAloudMaxPcmBytes = 48 * 1024;

/// Stable `read_aloud.error` codes.
abstract final class ReadAloudErrorCodes {
  static const String notInstalled = 'not_installed';
  static const String unsupportedLanguage = 'unsupported_language';
  static const String missingKey = 'missing_key';
  static const String limit = 'limit';
  static const String failed = 'failed';
}

/// Sends one event to the Client that asked.
typedef ReadAloudEmit =
    Future<void> Function(String event, Map<String, dynamic> payload);

class _Request {
  _Request(this.client, this.requestId, this.text, this.voice, this.emit,
      {this.engine});

  final Object client;
  final String requestId;
  final String text;
  final TtsVoice? voice;
  final ReadAloudEmit emit;

  /// One request's own engine, or null to resolve the stored choice's engine.
  final TtsEngine? engine;

  final BytesBuilder sound = BytesBuilder(copy: false);
  Timer? flush;
  int seq = 0;

  /// Completes at the single end; true when the engine must still be stopped.
  final Completer<bool> ended = Completer<bool>();
}

class ReadAloudSessionOwner {
  /// [engine] is resolved for each sentence, so nothing is built or started
  /// before the first request.
  ReadAloudSessionOwner({required TtsEngine Function() engine})
    : _engine = engine;

  final TtsEngine Function() _engine;
  final _logger = Logger('ReadAloudSessionOwner');

  /// Waiting requests of all Clients; the first one is speaking.
  static const _maxRequests = 16;
  static const _maxRequestsPerClient = 4;
  final List<_Request> _queue = <_Request>[];
  bool _running = false;
  int _utterances = 0;

  /// Queues one sentence. A repeated id of a live request is ignored, because
  /// that request already owns its one end.
  void speak({
    required Object client,
    required String requestId,
    required String text,
    required TtsVoice? voice,
    required ReadAloudEmit emit,
    TtsEngine? engine,
  }) {
    if (_live(client, requestId) != null) return;
    final request = _Request(
      client,
      requestId,
      text,
      voice,
      emit,
      engine: engine,
    );
    if (voice == null ||
        text.length > kReadAloudMaxTextLength ||
        text.trim().isEmpty ||
        _queue.length >= _maxRequests ||
        _queue.where((pending) => pending.client == client).length >=
            _maxRequestsPerClient) {
      _fail(request, ReadAloudErrorCodes.failed);
      return;
    }
    _queue.add(request);
    if (!_running) unawaited(_drain());
  }

  /// Ends one request of [client]; an unknown or finished id is a no-op.
  void cancel({required Object client, required String requestId}) {
    final request = _live(client, requestId);
    if (request != null) _cancel(request, answer: true);
  }

  /// Ends every request of the Clients that match [test]. [answer] is false
  /// when their connection is already gone.
  void cancelClients(
    bool Function(Object client) test, {
    required bool answer,
  }) {
    for (final request in _queue.toList()) {
      if (test(request.client)) _cancel(request, answer: answer);
    }
  }

  _Request? _live(Object client, String requestId) {
    for (final request in _queue) {
      if (!request.ended.isCompleted &&
          request.client == client &&
          request.requestId == requestId) {
        return request;
      }
    }
    return null;
  }

  Future<void> _drain() async {
    _running = true;
    while (_queue.isNotEmpty) {
      final request = _queue.first;
      if (!request.ended.isCompleted) await _run(request);
      _queue.removeAt(0);
    }
    _running = false;
  }

  Future<void> _run(_Request request) async {
    // Request ids belong to the Clients and may repeat between them.
    final id = 'read-aloud-${_utterances++}';
    try {
      final engine = request.engine ?? _engine();
      final sound = engine
          .speak(request.text, id: id, voice: request.voice!)
          .listen(
            (chunk) => _addSound(request, chunk),
            onError: (Object error) => _failWith(request, error),
            onDone: () => _finish(request),
            cancelOnError: true,
          );
      if (await request.ended.future) await engine.cancel(id);
      await sound.cancel();
    } on Object catch (error) {
      _failWith(request, error);
    }
  }

  /// Collects the chunks that arrive together, so a sentence costs a few
  /// events instead of one for every small engine chunk. No sound waits longer
  /// than one event-loop turn.
  void _addSound(_Request request, Uint8List chunk) {
    if (request.ended.isCompleted) return;
    request.sound.add(chunk);
    request.flush ??= Timer(Duration.zero, () => _flush(request));
  }

  void _flush(_Request request) {
    request.flush?.cancel();
    request.flush = null;
    final pcm = request.sound.takeBytes();
    final completeBytes = pcm.length - pcm.length % 2;
    if (pcm.length.isOdd) request.sound.addByte(pcm.last);
    for (var start = 0; start < completeBytes; start += kReadAloudMaxPcmBytes) {
      final end = min(start + kReadAloudMaxPcmBytes, completeBytes);
      _emit(request, CanonicalEventTypes.readAloudAudio, {
        'seq': request.seq++,
        'sample_rate': kTtsSampleRate,
        'pcm': base64Encode(Uint8List.sublistView(pcm, start, end)),
      });
    }
  }

  void _finish(_Request request) {
    if (request.ended.isCompleted) return;
    _flush(request);
    if (request.sound.isNotEmpty) {
      _failWith(request, const TtsException('failed', 'incomplete PCM sample'));
      return;
    }
    _emit(request, CanonicalEventTypes.readAloudDone, {'cancelled': false});
    request.ended.complete(false);
  }

  void _cancel(_Request request, {required bool answer}) {
    if (request.ended.isCompleted) return;
    request.flush?.cancel();
    request.sound.clear();
    if (answer) {
      _emit(request, CanonicalEventTypes.readAloudDone, {'cancelled': true});
    }
    request.ended.complete(true);
    // The drain owns the first entry until engine cleanup completes.
    if (!identical(_queue.first, request)) _queue.remove(request);
  }

  void _failWith(_Request request, Object error) {
    final engineCode = error is TtsException ? error.code : null;
    final code = switch (engineCode) {
      'not_installed' => ReadAloudErrorCodes.notInstalled,
      // The voice found nothing it can read, for example another script.
      'unsupported_language' ||
      'nothing_to_pronounce' => ReadAloudErrorCodes.unsupportedLanguage,
      // A cloud voice whose connection or key is gone, or whose provider
      // reached its limit, never becomes another voice.
      'missing_key' => ReadAloudErrorCodes.missingKey,
      'limit' => ReadAloudErrorCodes.limit,
      _ => ReadAloudErrorCodes.failed,
    };
    // The helper supplies both its raw code and message; neither is log data.
    if (!request.ended.isCompleted && code == ReadAloudErrorCodes.failed) {
      _logger.warning('Read aloud failed');
    }
    _fail(request, code);
  }

  void _fail(_Request request, String code) {
    if (request.ended.isCompleted) return;
    _flush(request);
    request.sound.clear();
    _emit(request, CanonicalEventTypes.readAloudError, {'code': code});
    request.ended.complete(false);
  }

  void _emit(_Request request, String event, Map<String, dynamic> fields) {
    unawaited(
      Future<void>.sync(
        () => request.emit(event, {'request_id': request.requestId, ...fields}),
      ).catchError((Object error) {
        _logger.warning('Read aloud event not sent: ${error.runtimeType}');
      }),
    );
  }
}
