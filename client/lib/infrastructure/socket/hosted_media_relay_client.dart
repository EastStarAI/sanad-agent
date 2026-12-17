import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';

import 'package:sanad_client/infrastructure/socket/hosted_conversation_media.dart';
import 'package:sanad_client/infrastructure/socket/socket_connection_controller.dart';

/// Owns hosted attachment admission and hosted conversation media fetching over
/// the cloud socket relay.
class HostedMediaRelayClient {
  final SocketConnectionController _connection;
  final _attachmentRelayController = StreamController<Map<String, dynamic>>.broadcast();
  bool _isDisposed = false;

  /// Media streams the hosted relay admits for one requester connection and
  /// target device. It refuses the surplus as `rate_limited`, so the Client
  /// queues here instead of asking for more than will be admitted.
  static const int hostedMediaAdmissionLimit = 2;

  /// Deadline of one emitted media route, measured from admission. Time spent
  /// queued for a permit never counts against it.
  static const Duration mediaRouteTimeout = Duration(seconds: 30);

  final int mediaAdmissionLimit;
  final Duration routeTimeout;

  final Queue<_MediaRequest> _queuedMediaRequests = Queue<_MediaRequest>();
  final Set<_MediaRequest> _activeMediaRequests = <_MediaRequest>{};

  /// Bumped whenever the transport drops, so a route opened on an older
  /// connection can never be served by a newer connection's events.
  int _generation = 0;
  StreamSubscription<SocketLifecycleState>? _connectionSubscription;

  HostedMediaRelayClient({
    required SocketConnectionController connection,
    this.mediaAdmissionLimit = hostedMediaAdmissionLimit,
    this.routeTimeout = mediaRouteTimeout,
  }) : _connection = connection {
    // A route only lives on a ready connection. Lifecycle emissions are
    // delivered asynchronously, so a straggling non-ready state from an earlier
    // connection attempt is ignored while the transport is already ready again.
    _connectionSubscription = _connection.lifecycleStateStream.listen((state) {
      if (state != SocketLifecycleState.ready && !_connection.isConnected) {
        _abandonMediaForTransportLoss();
      }
    });
  }

  SocketConnectionController get connection => _connection;

  void handleRelayEvent(String event, dynamic data) {
    if (_isDisposed) return;
    final payload = _asMap(data);
    if (payload != null) {
      _attachmentRelayController.add({...payload, '_event': event});
    }
  }

  Future<List<String>> admitHostedAttachments({
    required String deviceId,
    required String sessionId,
    required String requestId,
    required List<Map<String, dynamic>> attachments,
    void Function(int fileIndex, double progress)? onProgress,
  }) async {
    if (!_connection.isConnected || _connection.isLocalTransport) {
      throw StateError('Hosted attachment relay is unavailable.');
    }
    final decoded = attachments
        .map((attachment) {
          final encoded = attachment['data_base64'];
          if (encoded is! String) {
            throw StateError('Attachment bytes are unavailable.');
          }
          return base64Decode(encoded);
        })
        .toList(growable: false);
    final turnTotalBytes = decoded.fold<int>(
      0,
      (total, bytes) => total + bytes.length,
    );
    if (attachments.isEmpty ||
        attachments.length > 4 ||
        decoded.any((bytes) => bytes.length > 5 * 1024 * 1024) ||
        turnTotalBytes > 20 * 1024 * 1024) {
      throw StateError('Attachment limits exceeded.');
    }
    try {
      final results = await Future.wait([
        for (var fileIndex = 0; fileIndex < attachments.length; fileIndex++)
          _admitHostedAttachment(
            deviceId: deviceId,
            sessionId: sessionId,
            requestId: requestId,
            source: attachments[fileIndex],
            bytes: decoded[fileIndex],
            fileIndex: fileIndex,
            turnFileCount: attachments.length,
            turnTotalBytes: turnTotalBytes,
            onProgress: onProgress,
          ),
      ], eagerError: true);
      return List.unmodifiable(results);
    } on Object {
      for (var fileIndex = 0; fileIndex < attachments.length; fileIndex++) {
        _connection.socket?.emit('attachment_upload_cancel', {
          'version': 'v1',
          'upload_id': '${requestId}_$fileIndex',
        });
      }
      rethrow;
    }
  }

  Future<String> _admitHostedAttachment({
    required String deviceId,
    required String sessionId,
    required String requestId,
    required Map<String, dynamic> source,
    required Uint8List bytes,
    required int fileIndex,
    required int turnFileCount,
    required int turnTotalBytes,
    void Function(int fileIndex, double progress)? onProgress,
  }) async {
    final uploadId = '${requestId}_$fileIndex';
    try {
      final started = _waitForUpload(
        uploadId,
        (event) => event['state'] == 'started',
      );
      final chunkCount = (bytes.length + 256 * 1024 - 1) ~/ (256 * 1024);
      final effectiveChunkCount = chunkCount == 0 ? 1 : chunkCount;
      _connection.socket!.emit('attachment_upload_start', {
        'version': 'v1',
        'upload_id': uploadId,
        'device_id': deviceId,
        'session_id': sessionId,
        'request_id': requestId,
        'name': source['name'],
        // Composer admission has no MIME hint; the Agent inspects magic bytes.
        'mime_type': source['mime_type'] ?? 'application/octet-stream',
        'size_bytes': bytes.length,
        'sha256': sha256.convert(bytes).toString(),
        'chunk_count': effectiveChunkCount,
        'file_index': fileIndex,
        'turn_file_count': turnFileCount,
        'turn_total_bytes': turnTotalBytes,
      });
      await started;
      onProgress?.call(fileIndex, 0);
      if (bytes.isEmpty) {
        await _emitHostedChunk(uploadId, 0, Uint8List(0));
      } else {
        for (var offset = 0, index = 0; offset < bytes.length; offset += 256 * 1024, index++) {
          final end = (offset + 256 * 1024).clamp(0, bytes.length);
          await _emitHostedChunk(
            uploadId,
            index,
            Uint8List.sublistView(bytes, offset, end),
          );
          // Chunk-ack progress stays strictly below 1 until the terminal
          // accepted ack proves admission finished.
          onProgress?.call(fileIndex, (index + 1) / (effectiveChunkCount + 1));
        }
      }
      final terminalResult = _waitForUpload(
        uploadId,
        (event) => event['state'] == 'terminal',
      );
      _connection.socket!.emit('attachment_upload_commit', {
        'version': 'v1',
        'upload_id': uploadId,
      });
      final terminal = await terminalResult;
      final attachmentId = terminal['attachment_id'];
      if (terminal['outcome'] != 'accepted' || attachmentId is! String) {
        throw StateError('Attachment admission failed.');
      }
      onProgress?.call(fileIndex, 1);
      return attachmentId;
    } on Object {
      _connection.socket?.emit('attachment_upload_cancel', {
        'version': 'v1',
        'upload_id': uploadId,
      });
      rethrow;
    }
  }

  Future<void> _emitHostedChunk(
    String uploadId,
    int index,
    Uint8List bytes,
  ) async {
    final acknowledged = _waitForUpload(
      uploadId,
      (event) => event['state'] == 'chunk' && event['index'] == index,
    );
    _connection.socket!.emit('attachment_upload_chunk', {
      'version': 'v1',
      'upload_id': uploadId,
      'index': index,
      'sha256': sha256.convert(bytes).toString(),
      'data': bytes,
    });
    await acknowledged;
  }

  Future<Map<String, dynamic>> _waitForUpload(
    String uploadId,
    bool Function(Map<String, dynamic>) accepted,
  ) async {
    // A terminal rejection may arrive while any phase (start, chunk) is still
    // waiting; it ends the upload at once instead of waiting for the timeout.
    bool rejected(Map<String, dynamic> event) =>
        event['_event'] == 'attachment_upload_error' ||
        (event['state'] == 'terminal' && event['outcome'] != 'accepted');
    final event = await _attachmentRelayController.stream
        .firstWhere(
          (event) => event['upload_id'] == uploadId && (rejected(event) || accepted(event)),
        )
        .timeout(const Duration(seconds: 30));
    if (rejected(event)) {
      throw StateError('Attachment admission failed: ${event['error_code']}');
    }
    return event;
  }

  Future<HostedConversationMedia> fetchHostedConversationMedia({
    required String deviceId,
    required String sessionId,
    required String mediaId,
    required String purpose,
    void Function(void Function())? registerCancel,
  }) {
    if (_isDisposed || _connection.isLocalTransport) {
      return Future<HostedConversationMedia>.error(
        const HostedMediaFailure(HostedMediaFailureKind.unroutable),
      );
    }
    if (!_connection.isConnected) {
      return Future<HostedConversationMedia>.error(
        const HostedMediaFailure(HostedMediaFailureKind.disconnected),
      );
    }
    final request = _MediaRequest(generation: _generation);
    // Registered before admission: a waiter cancelled while queued must never
    // ask the relay for a route it no longer wants.
    registerCancel?.call(() => _cancelMediaRequest(request));
    return _runMediaRequest(
      request,
      deviceId: deviceId,
      sessionId: sessionId,
      mediaId: mediaId,
      purpose: purpose,
    );
  }

  Future<HostedConversationMedia> _runMediaRequest(
    _MediaRequest request, {
    required String deviceId,
    required String sessionId,
    required String mediaId,
    required String purpose,
  }) async {
    var attempt = 0;
    while (true) {
      await _admitMediaRequest(request);
      try {
        return await _runMediaRoute(
          request,
          deviceId: deviceId,
          sessionId: sessionId,
          mediaId: mediaId,
          purpose: purpose,
        );
      } on HostedMediaFailure catch (failure) {
        // One bounded retry, and only for the refusal the relay documents as a
        // transient admission outcome. It re-enters the same FIFO, so the retry
        // competes for a permit instead of amplifying demand.
        if (attempt == 0 &&
            failure.kind == HostedMediaFailureKind.rateLimited &&
            !request.isSettled) {
          attempt = 1;
          continue;
        }
        rethrow;
      }
    }
  }

  Future<void> _admitMediaRequest(_MediaRequest request) {
    final failure = request.failure;
    if (failure != null) return Future<void>.error(failure);
    final admission = Completer<void>();
    request.admission = admission;
    _queuedMediaRequests.add(request);
    _pumpMediaAdmission();
    return admission.future;
  }

  void _pumpMediaAdmission() {
    while (_activeMediaRequests.length < mediaAdmissionLimit &&
        _queuedMediaRequests.isNotEmpty) {
      final next = _queuedMediaRequests.removeFirst();
      final admission = next.admission;
      if (next.isSettled || admission == null || admission.isCompleted) continue;
      _activeMediaRequests.add(next);
      admission.complete();
    }
  }

  void _releaseMediaAdmission(_MediaRequest request) {
    if (!_activeMediaRequests.remove(request)) return;
    _pumpMediaAdmission();
  }

  void _cancelMediaRequest(_MediaRequest request) {
    // One request cancels at most once, whether it is still queued or in flight.
    if (!request.markCancelled()) return;
    _queuedMediaRequests.remove(request);
    final admission = request.admission;
    if (admission != null && !admission.isCompleted) {
      admission.completeError(request.failure!);
    }
    final route = request.route;
    if (route != null && !route.isCompleted) {
      if (request.cancelIsDeliverable) _emitMediaCancel(request.routeId!);
      request.markTerminal();
      route.completeError(request.failure!);
    }
  }

  /// Ends every queued and in-flight route when the transport drops.
  ///
  /// A dropped connection cannot serve a route, so waiting for the deadline
  /// would only delay the same outcome. Nothing is re-emitted here, and no
  /// cancel is sent: the socket that would carry it is gone.
  void _abandonMediaForTransportLoss() {
    if (_isDisposed) {
      return;
    }
    _generation += 1;
    _settleOutstandingMedia(const HostedMediaFailure(HostedMediaFailureKind.disconnected));
  }

  /// Settles every request the owner still holds: a queued waiter stops waiting
  /// and an in-flight route ends, so no caller is left pending after the routes
  /// become unservable.
  void _settleOutstandingMedia(HostedMediaFailure failure) {
    final queued = _queuedMediaRequests.toList(growable: false);
    _queuedMediaRequests.clear();
    for (final request in queued) {
      request.settle(failure);
      final admission = request.admission;
      if (admission != null && !admission.isCompleted) {
        admission.completeError(request.failure!);
      }
    }
    for (final request in _activeMediaRequests.toList(growable: false)) {
      request.settle(failure);
      final route = request.route;
      if (route != null && !route.isCompleted) {
        request.markTerminal();
        route.completeError(request.failure!);
      }
    }
  }

  void _emitMediaCancel(String routeId) {
    // The relay family has no cancel acknowledgement; this envelope only asks
    // the sender to stop, and it is emitted at most once per route.
    _connection.socket?.emit('conversation_media_cancel', {
      'version': 'v1',
      'route_id': routeId,
    });
  }

  void _failMediaRoute(
    _MediaRequest request,
    Object failure, {
    StackTrace? stackTrace,
    required bool cancelRoute,
  }) {
    final route = request.route;
    if (route == null || route.isCompleted) return;
    final routeId = request.routeId;
    if (cancelRoute && routeId != null) _emitMediaCancel(routeId);
    request.markTerminal();
    route.completeError(failure, stackTrace);
  }

  Future<HostedConversationMedia> _runMediaRoute(
    _MediaRequest request, {
    required String deviceId,
    required String sessionId,
    required String mediaId,
    required String purpose,
  }) async {
    Timer? deadline;
    StreamSubscription<Map<String, dynamic>>? subscription;
    try {
      final settled = request.failure;
      if (settled != null) throw settled;
      final socket = _connection.socket;
      if (socket == null || !_connection.isConnected) {
        throw const HostedMediaFailure(HostedMediaFailureKind.disconnected);
      }
      final routeId = const Uuid().v4();
      request.beginRoute(routeId);
      final completer = Completer<HostedConversationMedia>();
      request.route = completer;
      final chunks = <int, Uint8List>{};
      String? mimeType;
      String? fullHash;
      int? sizeBytes;
      int? chunkCount;
      subscription = _attachmentRelayController.stream.listen((event) {
        if (event['route_id'] != routeId || completer.isCompleted) return;
        if (request.generation != _generation) {
          _failMediaRoute(
            request,
            const HostedMediaFailure(HostedMediaFailureKind.disconnected),
            cancelRoute: false,
          );
          return;
        }
        try {
          switch (event['_event']) {
            case 'conversation_media_error':
              // The relay already ended this route, so there is nothing left to
              // cancel; the wire code only names the typed outcome.
              request.markTerminal();
              throw HostedMediaFailure.fromWireCode(event['error_code']?.toString());
            case 'conversation_media_start':
              if (event['session_id'] != sessionId ||
                  event['size_bytes'] is! int ||
                  event['sha256'] is! String ||
                  event['mime_type'] is! String ||
                  event['chunk_count'] is! int) {
                throw const FormatException('Invalid media metadata.');
              }
              sizeBytes = event['size_bytes'] as int;
              fullHash = event['sha256'] as String;
              mimeType = event['mime_type'] as String;
              chunkCount = event['chunk_count'] as int;
              if (sizeBytes! < 0 || sizeBytes! > 5 * 1024 * 1024) {
                throw const FormatException('Invalid media size.');
              }
              break;
            case 'conversation_media_chunk':
              final index = event['index'];
              final data = event['data'];
              if (chunkCount == null || index is! int || index != chunks.length || data is! List<int>) {
                throw const FormatException('Invalid media sequence.');
              }
              final bytes = Uint8List.fromList(data);
              if (sha256.convert(bytes).toString() != event['sha256']) {
                throw const FormatException('Invalid media chunk hash.');
              }
              chunks[index] = bytes;
              break;
            case 'conversation_media_complete':
              if (chunkCount == null || chunks.length != chunkCount) {
                throw const FormatException('Incomplete media payload.');
              }
              final builder = BytesBuilder(copy: false);
              for (var index = 0; index < chunkCount!; index++) {
                builder.add(chunks[index]!);
              }
              final bytes = builder.takeBytes();
              if (bytes.length != sizeBytes || sha256.convert(bytes).toString() != fullHash) {
                throw const FormatException('Invalid media payload.');
              }
              request.markTerminal();
              completer.complete(
                HostedConversationMedia(bytes: bytes, mimeType: mimeType!),
              );
          }
        } on HostedMediaFailure catch (failure) {
          _failMediaRoute(request, failure, cancelRoute: false);
        } on Object catch (error, stackTrace) {
          // An integrity or sequence failure abandons a route the relay still
          // believes is open, so this is where a failing route asks the sender
          // to stop.
          _failMediaRoute(
            request,
            error,
            stackTrace: stackTrace,
            cancelRoute: !request.terminal,
          );
        }
      });
      // The deadline belongs to the admitted route, never to queue time. A
      // deadline is not a refusal, so it is a typed temporary outcome the owner
      // may retry by hand and never an automatic retry.
      deadline = Timer(routeTimeout, () {
        _failMediaRoute(
          request,
          const HostedMediaFailure(HostedMediaFailureKind.deadlineExceeded),
          cancelRoute: !request.terminal,
        );
      });
      request.markEmitted();
      socket.emit('conversation_media_fetch', {
        'version': 'v1',
        'route_id': routeId,
        'device_id': deviceId,
        'session_id': sessionId,
        'request_id': routeId,
        'media_id': mediaId,
        'purpose': purpose,
      });
      return await completer.future;
    } finally {
      deadline?.cancel();
      request.endRoute();
      // Cleanup must never depend on a broadcast subscription's cancel future:
      // it completes only when the controller itself is done, so awaiting it
      // here would hold the permit hostage and stall the next waiter.
      _releaseMediaAdmission(request);
      unawaited(subscription?.cancel());
    }
  }

  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    unawaited(_connectionSubscription?.cancel());
    _connectionSubscription = null;
    // Disposal settles what the owner still holds. It must not depend on the
    // transport-loss helper's liveness guard, or queued and in-flight callers
    // would be left pending forever after the owner is gone.
    _settleOutstandingMedia(
      const HostedMediaFailure(HostedMediaFailureKind.disconnected),
    );
    unawaited(_attachmentRelayController.close());
  }

  static Map<String, dynamic>? _asMap(dynamic data) {
    if (data is Map<String, dynamic>) {
      return data;
    }
    if (data is Map) {
      return Map<String, dynamic>.from(data);
    }
    return null;
  }
}

/// One conversation-media request across its queue wait, its emitted route, and
/// its single bounded retry.
final class _MediaRequest {
  _MediaRequest({required this.generation});

  /// Transport generation this request was created in.
  final int generation;

  /// Completes when a permit is granted, so a queued waiter can be settled
  /// without ever emitting a route.
  Completer<void>? admission;

  /// Completes with the route outcome once a permit is held and the route is
  /// emitted.
  Completer<HostedConversationMedia>? route;

  String? routeId;
  bool emitted = false;
  bool terminal = false;
  HostedMediaFailure? failure;

  bool get isSettled => failure != null;

  /// A cancel envelope is meaningful only while a route this Client emitted is
  /// still open.
  bool get cancelIsDeliverable => emitted && !terminal;

  /// Settles the request as cancelled. Returns `false` when it was already
  /// settled, so one request can never cancel twice.
  bool markCancelled() {
    if (isSettled) return false;
    failure = const HostedMediaFailure(HostedMediaFailureKind.cancelled);
    return true;
  }

  /// Records the first terminal outcome; later ones never overwrite it.
  void settle(HostedMediaFailure value) => failure ??= value;

  void beginRoute(String id) {
    routeId = id;
    emitted = false;
    terminal = false;
  }

  void markEmitted() => emitted = true;

  void markTerminal() => terminal = true;

  void endRoute() {
    admission = null;
    route = null;
    routeId = null;
    emitted = false;
    terminal = false;
  }
}
