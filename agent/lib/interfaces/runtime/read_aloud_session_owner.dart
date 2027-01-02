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

/// How many readings of one Client keep their highest accepted number.
const int kReadAloudMaxReadingsPerClient = 4;

/// How long a Client's cancelled request ids stay remembered.
const Duration kReadAloudCancelledTtl = Duration(seconds: 30);

/// Most cancelled request ids remembered for one Client.
const int kReadAloudMaxCancelledRequests = 32;

/// Most Clients whose command numbers are remembered.
const int _kReadAloudMaxOrderedClients = 64;

/// A provider error code safe to carry into one log line.
final RegExp _safeProviderCode = RegExp(r'^[a-z0-9_]{1,64}$');

/// Stable `read_aloud.error` codes.
abstract final class ReadAloudErrorCodes {
  static const String notInstalled = 'not_installed';
  static const String unsupportedLanguage = 'unsupported_language';
  static const String missingKey = 'missing_key';
  static const String limit = 'limit';

  /// The provider refused the voice until its account accepts that model's
  /// terms (`model_terms_required`); accepting them, not retrying, unblocks.
  static const String termsRequired = 'terms_required';
  static const String failed = 'failed';

  /// A sample was asked while a reading of the same Client is still live:
  /// one audible owner at a time, so the sample is refused, never queued
  /// behind the reading's sound.
  static const String readingActive = 'reading_active';
}

/// Sends one event to the Client that asked.
typedef ReadAloudEmit =
    Future<void> Function(String event, Map<String, dynamic> payload);

class _Request {
  _Request(
    this.client,
    this.requestId,
    this.text,
    this.voice,
    this.emit, {
    this.prepare,
    this.sample = false,
    this.sampleKey,
    this.cacheOnly = false,
  });

  final Object client;
  final String requestId;
  final String text;
  final TtsVoice? voice;
  final ReadAloudEmit emit;

  /// Resolves a sample's engine after admission, so preflight is cancellable.
  final FutureOr<TtsEngine> Function(bool cacheOnly)? prepare;
  final bool sample;
  final String? sampleKey;
  final bool cacheOnly;

  final BytesBuilder sound = BytesBuilder(copy: false);
  Timer? flush;
  int seq = 0;

  /// Completes at the single end; true when the engine must still be stopped.
  final Completer<bool> ended = Completer<bool>();
}

/// The command numbers of one Client: the highest accepted number of its last
/// readings, and a short memory of the requests it cancelled.
class _ClientOrder {
  _ClientOrder(this._now);

  final DateTime Function() _now;

  /// Highest accepted number per reading; the oldest reading is evicted first.
  final Map<String, int> _highest = <String, int>{};
  final Map<String, DateTime> _cancelled = <String, DateTime>{};

  bool isCancelled(String requestId) {
    _prune();
    return _cancelled.containsKey(requestId);
  }

  /// A number not newer than the reading's highest accepted one is stale.
  bool isStale(String readingId, int seq) {
    final highest = _highest[readingId];
    return highest != null && seq <= highest;
  }

  void acceptReading(String readingId, int seq) {
    _highest.remove(readingId);
    _highest[readingId] = seq;
    while (_highest.length > kReadAloudMaxReadingsPerClient) {
      _highest.remove(_highest.keys.first);
    }
  }

  /// False when the cancel itself is stale; a stale cancel changes nothing.
  bool acceptCancel(String readingId, int seq) {
    if (isStale(readingId, seq)) return false;
    acceptReading(readingId, seq);
    return true;
  }

  void rememberCancelled(String requestId) {
    _prune();
    _cancelled.remove(requestId);
    _cancelled[requestId] = _now().add(kReadAloudCancelledTtl);
    while (_cancelled.length > kReadAloudMaxCancelledRequests) {
      _cancelled.remove(_cancelled.keys.first);
    }
  }

  void _prune() {
    final now = _now();
    _cancelled.removeWhere((_, expires) => !expires.isAfter(now));
  }
}

class ReadAloudSessionOwner {
  /// [engine] is resolved for each sentence, so nothing is built or started
  /// before the first request.
  ReadAloudSessionOwner({
    required TtsEngine Function() engine,
    DateTime Function()? now,
  }) : _engine = engine,
       _now = now ?? DateTime.now;

  final TtsEngine Function() _engine;
  final DateTime Function() _now;
  final _logger = Logger('ReadAloudSessionOwner');

  /// Waiting requests of all Clients; the first one is speaking.
  static const _maxRequests = 16;
  static const _maxRequestsPerClient = 4;
  final List<_Request> _queue = <_Request>[];
  final Map<Object, _ClientOrder> _orders = <Object, _ClientOrder>{};
  bool _running = false;
  int _utterances = 0;

  /// Queues one sentence. A repeated id of a live request is ignored, because
  /// that request already owns its one end. With a reading id and a number, a
  /// stale or cancelled command never starts.
  void speak({
    required Object client,
    required String requestId,
    String? readingId,
    int? seq,
    required String text,
    required TtsVoice? voice,
    required ReadAloudEmit emit,
    FutureOr<TtsEngine> Function(bool cacheOnly)? prepare,
    bool sample = false,
    String? sampleKey,
  }) {
    if (_live(client, requestId) != null) return;
    final ordered = _ordered(readingId, seq);
    if (ordered) {
      final order = _orderFor(client);
      if (order.isCancelled(requestId) || order.isStale(readingId!, seq!)) {
        _reply(emit, requestId, CanonicalEventTypes.readAloudDone, {
          'cancelled': true,
        });
        return;
      }
      order.acceptReading(readingId, seq);
    }
    final request = _Request(
      client,
      requestId,
      text,
      voice,
      emit,
      prepare: prepare,
      sample: sample,
      sampleKey: sampleKey,
      cacheOnly:
          sampleKey != null &&
          _queue.any(
            (pending) =>
                pending.sampleKey == sampleKey && !pending.ended.isCompleted,
          ),
    );
    if (sample &&
        _queue.any(
          (pending) =>
              !pending.sample &&
              !pending.ended.isCompleted &&
              pending.client == client,
        )) {
      _fail(request, ReadAloudErrorCodes.readingActive);
      return;
    }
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

  /// Ends one request of [client]; an unknown or finished id is a no-op. With
  /// a reading id and a number, a stale cancel changes nothing and a cancel of
  /// an unknown request is remembered so a late speak never starts.
  void cancel({
    required Object client,
    required String requestId,
    String? readingId,
    int? seq,
  }) {
    if (_ordered(readingId, seq)) {
      final order = _orderFor(client);
      if (!order.acceptCancel(readingId!, seq!)) return;
      final request = _live(client, requestId);
      if (request != null) {
        _cancel(request, answer: true);
      } else {
        order.rememberCancelled(requestId);
      }
      return;
    }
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
    _orders.removeWhere((client, _) => test(client));
  }

  bool _ordered(String? readingId, int? seq) =>
      readingId != null && readingId.isNotEmpty && seq != null;

  _ClientOrder _orderFor(Object client) {
    final existing = _orders.remove(client);
    if (existing != null) return _orders[client] = existing;
    final order = _ClientOrder(_now);
    _orders[client] = order;
    while (_orders.length > _kReadAloudMaxOrderedClients) {
      _orders.remove(_orders.keys.first);
    }
    return order;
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
      final prepared = request.prepare?.call(request.cacheOnly) ?? _engine();
      final engine = prepared is Future<TtsEngine>
          ? await Future.any<TtsEngine?>([
              prepared,
              request.ended.future.then((_) => null),
            ])
          : prepared;
      if (engine == null || request.ended.isCompleted) return;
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
      'terms_required' => ReadAloudErrorCodes.termsRequired,
      'provider_not_found' ||
      'unsupported_provider' ||
      'sign_in_invalid' ||
      'unknown_model' ||
      'unknown_voice' ||
      'provider_changed' ||
      'sample_not_cached' when request.sample => engineCode!,
      _ => ReadAloudErrorCodes.failed,
    };
    if (!request.ended.isCompleted) {
      // A provider refusal carries its safe cause (template, status, and a
      // provider code matching ^[a-z0-9_]{1,64}$): one warning with that
      // cause replaces the generic line, never in addition to it. The
      // helper supplies both its raw code and message; neither is log data.
      final refusal = error is TtsException && error.httpStatus != null
          ? error
          : null;
      if (refusal != null) {
        final providerCode = refusal.providerCode;
        final safeCode =
            providerCode != null && _safeProviderCode.hasMatch(providerCode)
            ? providerCode
            : null;
        _logger.warning(
          'Read aloud refused by provider '
          '(provider: ${refusal.providerTemplate ?? 'unknown'}, '
          'status: ${refusal.httpStatus}'
          '${safeCode == null ? '' : ', code: $safeCode'})',
        );
      } else if (code == ReadAloudErrorCodes.failed) {
        _logger.warning('Read aloud failed');
      }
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
    _reply(request.emit, request.requestId, event, fields);
  }

  void _reply(
    ReadAloudEmit emit,
    String requestId,
    String event,
    Map<String, dynamic> fields,
  ) {
    unawaited(
      Future<void>.sync(
        () => emit(event, {'request_id': requestId, ...fields}),
      ).catchError((Object error) {
        _logger.warning('Read aloud event not sent: ${error.runtimeType}');
      }),
    );
  }
}
