import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'stt_engine.dart';
import 'stt_model_store.dart';
import 'stt_types.dart';

typedef DeepgramConnect =
    Future<WebSocket> Function(Uri, Map<String, String>, HttpClient);

/// One Listen v1 connection per press. Never put this engine in the warm pool.
class DeepgramSttEngine extends SttEngine {
  @override
  bool get warmReusable => false;

  DeepgramSttEngine({
    required String credential,
    required this.model,
    required this.language,
    this.maxDuration = const Duration(minutes: 5),
    this.finishTimeout = const Duration(seconds: 10),
    DeepgramConnect connect = openSocket,
  }) : _credential = credential,
       _connect = connect;

  static const _wsGuid = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';

  /// Opens the WebSocket upgrade without ever following a redirect.
  ///
  /// `WebSocket.connect` follows redirects by default, which would open a
  /// second connection to whatever origin the redirect names. This handshake
  /// uses `followRedirects: false` and refuses
  /// every non-101 answer (including 3xx) as a typed
  /// [WebSocketException] carrying the HTTP status, so a redirect can never
  /// produce a second connection.
  static Future<WebSocket> openSocket(
    Uri uri,
    Map<String, String> headers,
    HttpClient client,
  ) async {
    final httpUri = uri.replace(scheme: uri.scheme == 'wss' ? 'https' : 'http');
    final nonce = base64Encode(
      Uint8List.fromList(
        List<int>.generate(16, (_) => Random.secure().nextInt(256)),
      ),
    );
    final request = await client.openUrl('GET', httpUri);
    request.followRedirects = false;
    headers.forEach((name, value) => request.headers.add(name, value));
    request.headers
      ..set(HttpHeaders.connectionHeader, 'Upgrade')
      ..set(HttpHeaders.upgradeHeader, 'websocket')
      ..set('Sec-WebSocket-Key', nonce)
      ..set('Cache-Control', 'no-cache')
      ..set('Sec-WebSocket-Version', '13');
    final response = await request.close();
    Future<Never> refuse(String message, [int? status]) async {
      try {
        (await response.detachSocket()).destroy();
      } on Object {
        // The peer is already gone.
      }
      throw WebSocketException(message, status);
    }

    final connection = response.headers[HttpHeaders.connectionHeader];
    if (response.statusCode != HttpStatus.switchingProtocols ||
        connection == null ||
        !connection.any((value) => value.toLowerCase() == 'upgrade') ||
        response.headers.value(HttpHeaders.upgradeHeader)?.toLowerCase() !=
            'websocket') {
      await refuse(
        'Connection=${httpUri.origin} was not upgraded to websocket',
        response.statusCode,
      );
    }
    final expected = base64Encode(
      sha1.convert(utf8.encode('$nonce$_wsGuid')).bytes,
    );
    if (response.headers.value('Sec-WebSocket-Accept') != expected) {
      await refuse('Response did not contain a valid Sec-WebSocket-Accept');
    }
    final socket = await response.detachSocket();
    return WebSocket.fromUpgradedSocket(socket, serverSide: false);
  }

  static const _maxBytes = 16000 * 2 * 300;
  final String _credential;
  final String model;
  final String language;
  final Duration maxDuration;
  final Duration finishTimeout;
  final DeepgramConnect _connect;
  final _events = StreamController<SttEvent>();
  final _ended = Completer<void>();
  HttpClient? _client;
  WebSocket? _socket;
  Timer? _keepAlive;
  Timer? _deadline;
  bool _draining = false;
  bool _metadata = false;
  int _bytes = 0;
  int _seq = 0;

  @override
  Stream<SttEvent> get events => _events.stream;
  @override
  SttReadyEvent? ready;

  @override
  Future<void> start(
    SttModelFiles files, {
    required String modelId,
    int threads = 2,
    bool useGpu = true,
    String? sherpaNativeDir,
  }) async {
    if (_client != null || _ended.isCompleted) {
      throw StateError('One engine per press');
    }
    final clock = Stopwatch()..start();
    final uri = Uri(
      scheme: 'wss',
      host: 'api.deepgram.com',
      path: '/v1/listen',
      queryParameters: {
        'model': model,
        'language': language,
        'encoding': 'linear16',
        'sample_rate': '16000',
        'channels': '1',
        'interim_results': 'true',
      },
    );
    final client = _client = HttpClient();
    try {
      final socket = await _connect(uri, {
        'Authorization': 'Token $_credential',
      }, client).timeout(const Duration(seconds: 10));
      if (_ended.isCompleted) {
        await socket.close();
        throw const SttException('cancelled', 'Dictation cancelled');
      }
      _socket = socket;
      socket.listen(
        _receive,
        onDone: () {
          if (_draining &&
              _metadata &&
              (socket.closeCode == 1000 || socket.closeCode == 1005)) {
            _end(const SttDoneEvent(droppedChunks: 0));
          } else {
            _lost();
          }
        },
        onError: (Object _) => _lost(),
      );
      ready = SttReadyEvent(
        loadMs: clock.elapsedMilliseconds,
        modelId: modelId,
      );
      _keepAlive = Timer.periodic(
        const Duration(seconds: 4),
        (_) => socket.add('{"type":"KeepAlive"}'),
      );
      _deadline = Timer(
        maxDuration,
        () => _fail('session_limit', 'Dictation time limit reached'),
      );
    } on Object catch (error) {
      _end();
      if (error is SttException) rethrow;
      if (error is WebSocketException &&
          (error.httpStatusCode == 401 || error.httpStatusCode == 403)) {
        throw const SttException(
          'authentication_failed',
          'Deepgram refused the credential',
        );
      }
      throw const SttException(
        'connection_failed',
        'Could not connect to Deepgram',
      );
    }
  }

  @override
  void acceptAudio(Uint8List pcm16) {
    if (_socket == null || _draining || pcm16.isEmpty) return;
    _bytes += pcm16.length;
    if (_bytes > _maxBytes) {
      _fail('audio_limit', 'Dictation audio limit reached');
      return;
    }
    _socket!.add(pcm16);
  }

  void _receive(dynamic frame) {
    if (_ended.isCompleted) return;
    try {
      final data = jsonDecode(frame as String) as Map<String, dynamic>;
      switch (data['type']) {
        case 'Metadata':
          _metadata = _draining;
        case 'Error':
          _fail('provider_error', 'Deepgram could not transcribe the audio');
        case 'Results':
          final text =
              (data['channel']['alternatives'][0]['transcript'] as String)
                  .trim();
          if (text.isEmpty) return;
          if (data['is_final'] as bool) {
            final ms = ((data['duration'] as num) * 1000).round();
            _events.add(
              SttFinalEvent(seq: _seq++, text: text, audioMs: ms, decodeMs: 0),
            );
          } else {
            _events.add(SttPartialEvent(seq: _seq, text: text));
          }
      }
    } on Object {
      _fail('invalid_response', 'Invalid Deepgram response');
    }
  }

  @override
  Future<void> finish() {
    if (!_draining && _socket != null) {
      _draining = true;
      _keepAlive?.cancel();
      _deadline?.cancel();
      _deadline = Timer(
        finishTimeout,
        () => _fail('finish_timeout', 'Deepgram did not finish in time'),
      );
      _socket!.add('{"type":"CloseStream"}');
    }
    return _ended.future;
  }

  void _lost() => _fail('stream_closed', 'Deepgram disconnected');
  void _fail(String code, String message) =>
      _end(SttErrorEvent(SttException(code, message), terminal: true));

  void _end([SttEvent? terminal]) {
    if (_ended.isCompleted) return;
    _keepAlive?.cancel();
    _deadline?.cancel();
    _client?.close(force: true);
    final socket = _socket;
    _socket = null;
    if (terminal != null) _events.add(terminal);
    // Queue the terminal event before waking finish, even on a socket error.
    unawaited(_events.close());
    _ended.complete(_close(socket));
  }

  Future<void> _close(WebSocket? socket) async {
    try {
      await socket?.close();
    } on Object {
      // Already disconnected.
    }
  }

  @override
  Future<void> cancel() {
    _end();
    return _ended.future;
  }

  @override
  Future<void> dispose() => cancel();
  @override
  Future<void> reset() =>
      throw UnsupportedError('Deepgram sessions cannot be reused');
}
