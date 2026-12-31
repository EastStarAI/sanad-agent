import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:socket_io_client/socket_io_client.dart' as socket_io;

import 'package:sanad_client/features/auth/domain/client_instance_identity.dart';
import 'package:sanad_client/infrastructure/local_gateway/local_gateway_credential_provider.dart';
import 'package:sanad_client/infrastructure/local_gateway/local_gateway_uri_policy.dart';
import 'package:sanad_client/utils/app_platform.dart';

enum SocketLifecycleState {
  disconnected,
  connecting,
  authenticating,
  ready,
  authFailed,
  error,
}

enum SocketTransportMode { cloudSocketIo, localWebSocket }

typedef CloudSocketFactory =
    socket_io.Socket Function(
      String url,
      Map<String, dynamic> options,
    );

typedef RelayEventHandler = void Function(String event, dynamic data);
typedef CloudEventHandler = void Function(String event, dynamic data);
typedef LocalMessageHandler = void Function(Map<String, dynamic> payload);

/// Owns connection lifecycle, transport mode selection (cloud socket vs local
/// WebSocket), access token management, reconnect/backoff, and debug hooks.
class SocketConnectionController {
  static final _logger = Logger('SanadSocket');

  socket_io.Socket? _socket;
  WebSocket? _localSocket;
  final String _url;
  final String _hardwareId;
  final String? _clientInstanceId;
  final ClientDisplayMetadata? _clientMetadata;
  String? _authToken;
  final SocketTransportMode _transportMode;
  final LocalGatewayCredentialProvider? _localCredentialProvider;
  final bool _localTransportEnabled;
  final Duration Function(int attempt) _localReconnectDelay;
  final CloudSocketFactory _cloudSocketFactory;

  /// This device's notification choices, read at registration time.
  ///
  /// It travels inside the Client's own authenticated registration envelope, so
  /// the Agent learns the preference of the device it is talking to and the relay
  /// only forwards an opaque field it never reads. Nothing here is account-scoped
  /// and nothing is written by another device.
  final Map<String, dynamic>? Function()? _notificationDeclaration;
  final String? Function()? _notificationLocale;
  final bool Function()? _notificationCapable;

  Timer? _reconnectTimer;
  int _reconnectAttempts = 0;
  bool _explicitDisconnect = false;

  final _authSuccessController = StreamController<Map<String, dynamic>>.broadcast();
  final _authFailureController = StreamController<Map<String, dynamic>>.broadcast();
  final _connectionStatusController = StreamController<bool>.broadcast();
  final _lifecycleStateController = StreamController<SocketLifecycleState>.broadcast();

  bool _isSocketConnected = false;
  SocketLifecycleState _lifecycleState = SocketLifecycleState.disconnected;
  bool _isDisposed = false;
  Future<void>? _connectFuture;
  Completer<void>? _readyCompleter;

  /// Monotonic revision of the access credential. A handshake built from an
  /// older revision can never become the authoritative connection: its
  /// rejection is reported as `stale` instead of being mistaken for a session
  /// revocation, and the next connection attempt replaces it.
  int _accessTokenRevision = 0;
  int _attemptRevision = -1;
  int? _connectedRevision;

  /// One INFO line per streamed kind and model step, keyed by
  /// `(kind, session_id, model_step_id ?? run_id)`.
  final Set<(String, String, String)> _loggedStreamSteps = <(String, String, String)>{};
  bool _dictationEventLogged = false;
  String? _lastOutgoingEventName;

  RelayEventHandler? onRelayEvent;
  CloudEventHandler? onCloudEvent;
  LocalMessageHandler? onLocalMessage;

  SocketConnectionController({
    required String url,
    required String hardwareId,
    String? clientInstanceId,
    ClientDisplayMetadata? clientMetadata,
    String? startToken,
    SocketTransportMode transportMode = SocketTransportMode.cloudSocketIo,
    LocalGatewayCredentialProvider? localCredentialProvider,
    bool localTransportEnabled = true,
    Duration Function(int attempt)? localReconnectDelay,
    CloudSocketFactory cloudSocketFactory = socket_io.io,
    Map<String, dynamic>? Function()? notificationDeclaration,
    String? Function()? notificationLocale,
    bool Function()? notificationCapable,
    this.onRelayEvent,
    this.onCloudEvent,
    this.onLocalMessage,
  }) : _url = url,
       _hardwareId = hardwareId,
       _clientInstanceId = clientInstanceId,
       _clientMetadata = clientMetadata,
       _authToken = startToken,
       _notificationDeclaration = notificationDeclaration,
       _notificationLocale = notificationLocale,
       _notificationCapable = notificationCapable,
       _transportMode = transportMode,
       _localCredentialProvider =
           localCredentialProvider ??
           (transportMode == SocketTransportMode.localWebSocket ? const LocalGatewayCredentialProvider() : null),
       _localTransportEnabled = localTransportEnabled,
       _localReconnectDelay = localReconnectDelay ?? _defaultLocalReconnectDelay,
       _cloudSocketFactory = cloudSocketFactory;

  factory SocketConnectionController.local({
    required String url,
    required String hardwareId,
    String? clientInstanceId,
    ClientDisplayMetadata? clientMetadata,
    LocalGatewayCredentialProvider credentialProvider = const LocalGatewayCredentialProvider(),
    bool enabled = true,
    Duration Function(int attempt)? reconnectDelay,
    Map<String, dynamic>? Function()? notificationDeclaration,
    String? Function()? notificationLocale,
    bool Function()? notificationCapable,
    RelayEventHandler? onRelayEvent,
    CloudEventHandler? onCloudEvent,
    LocalMessageHandler? onLocalMessage,
  }) {
    return SocketConnectionController(
      url: url,
      hardwareId: hardwareId,
      clientInstanceId: clientInstanceId,
      clientMetadata: clientMetadata,
      transportMode: SocketTransportMode.localWebSocket,
      localCredentialProvider: credentialProvider,
      localTransportEnabled: enabled,
      localReconnectDelay: reconnectDelay,
      notificationDeclaration: notificationDeclaration,
      notificationLocale: notificationLocale,
      notificationCapable: notificationCapable,
      onRelayEvent: onRelayEvent,
      onCloudEvent: onCloudEvent,
      onLocalMessage: onLocalMessage,
    );
  }

  static Duration _defaultLocalReconnectDelay(int attempt) {
    return Duration(seconds: (attempt * 2).clamp(2, 10));
  }

  socket_io.Socket? get socket => _socket;
  WebSocket? get localSocket => _localSocket;

  String get url => _url;
  String get hardwareId => _hardwareId;
  String? get clientInstanceId => _clientInstanceId;
  ClientDisplayMetadata? get clientMetadata => _clientMetadata;
  String? get authToken => _authToken;
  SocketTransportMode get transportMode => _transportMode;
  bool get isLocalTransport => _transportMode == SocketTransportMode.localWebSocket;
  bool get localTransportEnabled => _localTransportEnabled;
  Duration Function(int attempt) get localReconnectDelay => _localReconnectDelay;
  int get reconnectAttempts => _reconnectAttempts;
  Timer? get reconnectTimer => _reconnectTimer;
  bool get explicitDisconnect => _explicitDisconnect;
  bool get isDisposed => _isDisposed;

  bool get isConnected => isReady;
  bool get isSocketConnected => _isSocketConnected;
  bool get isReady => _lifecycleState == SocketLifecycleState.ready;
  SocketLifecycleState get lifecycleState => _lifecycleState;

  Stream<Map<String, dynamic>> get onAuthSuccess => _authSuccessController.stream;
  Stream<Map<String, dynamic>> get onAuthFailure => _authFailureController.stream;
  Stream<bool> get connectionStatusStream => _connectionStatusController.stream;
  Stream<SocketLifecycleState> get lifecycleStateStream => _lifecycleStateController.stream;

  void setAccessToken(String? token) {
    if (isLocalTransport) {
      return;
    }

    if (_authToken == token) return;

    _authToken = token;
    _accessTokenRevision += 1;
    if (token == null && _socket != null) {
      disconnect();
    }
  }

  /// Revision of the credential the current (or last) attempt was built from.
  int get accessTokenRevision => _accessTokenRevision;

  /// Connects once, and never lets a handshake built from a superseded
  /// credential stand in for the current one.
  ///
  /// A live connection with the current credential is reused. An attempt that
  /// is still authenticating is reused only while it was built from the same
  /// credential; otherwise it is awaited (so its caller is never stranded on a
  /// socket this method tears down) and replaced by an attempt that carries the
  /// current credential.
  Future<void> connect() async {
    _explicitDisconnect = false;

    for (var attempt = 0; attempt < 2; attempt += 1) {
      if (isReady && _connectedRevision == _accessTokenRevision) return;

      final inFlight = _connectFuture;
      if (inFlight != null && _attemptRevision == _accessTokenRevision) {
        _logger.info(
          '[${hashCode}]: ⏳ Connection already in progress, waiting...',
        );
        return inFlight;
      }
      if (inFlight != null) {
        // This caller joined a handshake built from a credential that has since
        // been replaced. Wait for its owner to release it, then own the
        // replacement instead of connecting a second time in parallel.
        _logger.info(
          '[${hashCode}]: ♻️ Replacing a handshake built from a superseded access token',
        );
        try {
          await inFlight;
        } catch (_) {
          // Its outcome belongs to the credential that was replaced.
        }
        continue;
      }

      final revision = _accessTokenRevision;
      final operation = _connectInternal(revision);
      _connectFuture = operation;
      _attemptRevision = revision;
      try {
        await operation;
      } finally {
        if (identical(_connectFuture, operation)) {
          _connectFuture = null;
        }
      }
      // This caller owns exactly one attempt. If the credential changed while
      // it ran, the caller that made the change owns the replacement.
      return;
    }
  }

  Future<void> _connectInternal(int revision) async {
    _loggedStreamSteps.clear();
    _dictationEventLogged = false;
    _lastOutgoingEventName = null;
    if (!isLocalTransport && _authToken == null) {
      _logger.warning('[${hashCode}]: ⚠️ No auth token provided. Waiting...');
      _setLifecycleState(SocketLifecycleState.disconnected);
      return;
    }
    if (isLocalTransport && !_localTransportEnabled) {
      _setLifecycleState(SocketLifecycleState.disconnected);
      return;
    }

    _readyCompleter = Completer<void>();
    _setLifecycleState(SocketLifecycleState.connecting);

    if (isLocalTransport) {
      await _connectLocalWebSocket();
    } else {
      await _connectCloudSocketIo(revision);
    }

    try {
      await _readyCompleter!.future.timeout(const Duration(seconds: 10));
    } catch (_) {
      // A failed handshake that was already superseded by a newer credential is
      // not a connection failure: the caller's next iteration replaces it.
      if (revision != _accessTokenRevision) {
        _logger.info(
          '[${hashCode}]: Superseded handshake ended without becoming the connection',
        );
        return;
      }
      _logger.severe('[${hashCode}]: Connection timeout or error');
      if (_lifecycleState != SocketLifecycleState.ready) {
        _setLifecycleState(SocketLifecycleState.error);
      }
      rethrow;
    } finally {
      _readyCompleter = null;
    }
  }

  Future<void> _connectCloudSocketIo(int revision) async {
    final attemptToken = _authToken;
    if (_socket != null) {
      _logger.info('[${hashCode}]: 🧹 Disposing stale socket before reconnect id=${_socket!.id}');
      _socket!.disconnect();
      _socket!.dispose();
      _socket = null;
    }

    _logger.info('[${hashCode}]: Connecting to cloud gateway');
    _socket = _cloudSocketFactory(
      _url,
      socket_io.OptionBuilder().setTransports(['websocket']).enableForceNew().disableAutoConnect().setExtraHeaders({
        'Authorization': 'Bearer $attemptToken',
      }).build(),
    );

    _socket!.onAny((event, data) {
      if (_isDisposed) return;
      // device_event is logged by its handler only after cross-transport
      // deduplication accepts it.
      if (event == 'device_event' ||
          event.startsWith('attachment_upload_') ||
          event.startsWith('conversation_media_')) {
        return;
      }
      _logIncomingSocketEvent(event, data);
    });

    void relayAttachmentEvent(String event, dynamic data) {
      if (!_isDisposed) {
        onRelayEvent?.call(event, data);
      }
    }

    _socket!.on(
      'attachment_upload_ack',
      (data) => relayAttachmentEvent('attachment_upload_ack', data),
    );
    _socket!.on(
      'attachment_upload_error',
      (data) => relayAttachmentEvent('attachment_upload_error', data),
    );
    for (final event in const [
      'conversation_media_start',
      'conversation_media_chunk',
      'conversation_media_complete',
      'conversation_media_error',
    ]) {
      _socket!.on(event, (data) => relayAttachmentEvent(event, data));
    }

    _socket!.onConnect((_) {
      _logger.info('[${hashCode}]: Connected id=${_socket?.id}');
      _setSocketConnected(true);
      _setLifecycleState(SocketLifecycleState.authenticating);

      final authData = _cloudAuthData(attemptToken);
      _logOutgoingSocketEvent('app_authenticate', authData);
      _socket?.emit('app_authenticate', authData);
    });

    _socket!.onDisconnect((dynamic reason) {
      _logger.info('[${hashCode}]: Disconnected id=${_socket?.id} reason=$reason');
      _setSocketConnected(false);
      if (_lifecycleState != SocketLifecycleState.authFailed && _lifecycleState != SocketLifecycleState.error) {
        _setLifecycleState(SocketLifecycleState.disconnected);
      }
    });

    _socket!.on('auth_success', (data) {
      final payload = data is Map<String, dynamic> ? data : <String, dynamic>{};
      _logger.info('[${hashCode}]: auth_success id=${_socket?.id}');
      if (revision != _accessTokenRevision) {
        // A newer credential already owns the connection lifecycle. Release the
        // awaiter without publishing this handshake as the live session.
        _completeReadyError(StateError('Superseded handshake'));
        return;
      }
      _connectedRevision = revision;
      _authSuccessController.add(payload);
      _setLifecycleState(SocketLifecycleState.ready);
      _completeReady();
    });

    _socket!.on('auth_error', (data) {
      final payload = data is Map<String, dynamic> ? data : <String, dynamic>{};
      if (revision != _accessTokenRevision) {
        // The credential this handshake carried has already been replaced. This
        // says nothing about the session, so it is reported as stale and never
        // as an authentication failure that could end the session.
        _logger.info(
          '[${hashCode}]: Ignoring a rejection from a superseded handshake',
        );
        _authFailureController.add({...payload, 'stale': true});
        _completeReadyError(
          StateError(
            payload['message']?.toString() ?? 'Socket authentication failed',
          ),
        );
        return;
      }
      _authFailureController.add(payload);
      _setLifecycleState(SocketLifecycleState.authFailed);
      _completeReadyError(
        StateError(
          payload['message']?.toString() ?? 'Socket authentication failed',
        ),
      );
    });

    _socket!.on('auth_revoked', _handleAuthRevoked);

    for (final event in const [
      'account_lifecycle_response',
      'account_lifecycle_revoke_result',
      'account_lifecycle_delete_result',
      'account_lifecycle_changed',
      'capabilities',
      'device_event',
      'voice_audio_chunk_relay',
      // Hosted dictation relay envelopes. Registered here or they never reach
      // the transport: this list is the cloud inbound contract.
      'dictation_event',
      'dictation_route_ack',
      'dictation_route_error',
      'voice_relay_error',
      'command_result',
      'execute_tool',
    ]) {
      _socket!.on(event, (data) {
        if (!_isDisposed) {
          onCloudEvent?.call(event, data);
        }
      });
    }

    _socket!.on('error', (data) {
      _setLifecycleState(SocketLifecycleState.error);
      _completeReadyError(StateError(data?.toString() ?? 'Socket error'));
    });

    _socket!.connect();
  }

  void _sendLocalHello() {
    if (_localSocket == null) return;
    final envelope = localHelloEnvelope();
    if (envelope == null) return;
    _localSocket!.add(jsonEncode(envelope));
  }

  Map<String, dynamic> _cloudAuthData(String? token) {
    final locale = _notificationLocale?.call();
    final canNotify = _notificationCapable?.call();
    return {
      'token': token,
      'hardware_id': _hardwareId,
      'platform': AppPlatform.name,
      if (_clientInstanceId != null) 'client_instance_id': _clientInstanceId,
      if (_clientMetadata != null) 'metadata': _clientMetadata.toJson(),
      if (locale != null && locale.isNotEmpty) 'locale': locale,
      if (canNotify != null) 'notification_capable': canNotify,
      // The same display declaration the local registration carries. Fields
      // here are ignored until the hosted service relays the client identity
      // (174e); the relay never reads a notification choice.
      if (_notificationDeclaration?.call() case final declaration?) 'notifications': declaration,
      if (_clientInstanceId != null)
        'capabilities': const [
          'account_sessions_v1',
          'delivery_presence_v1',
          'notification_policy_v1',
        ],
    };
  }

  /// The authenticated registration envelope this Client sends to a local Agent.
  ///
  /// Exposed so the notification declaration can be proven without a socket: it
  /// is the same envelope that carries identity, display metadata, and locale, and
  /// the Agent registers the notification choices from it exactly once per
  /// connection.
  Map<String, dynamic>? localHelloEnvelope() {
    final instanceId = _clientInstanceId;
    if (instanceId == null) return null;
    final locale = _notificationLocale?.call();
    final canNotify = _notificationCapable?.call();
    final declaration = _notificationDeclaration?.call();
    return <String, dynamic>{
      'type': 'client.hello',
      'protocol': 'sanad.identity_presence',
      'version': 1,
      'client_instance_id': instanceId,
      if (_clientMetadata != null) 'metadata': _clientMetadata.toJson(),
      if (locale != null && locale.isNotEmpty) 'locale': locale,
      if (canNotify != null) 'notification_capable': canNotify,
      if (declaration != null) 'notifications': declaration,
      'capabilities': const [
        'account_sessions_v1',
        'delivery_presence_v1',
        'notification_policy_v1',
      ],
    };
  }

  /// Re-declares this device's display facts and notification choices to the
  /// locally attached Agent by re-sending `client.hello` on the open socket.
  ///
  /// Never re-emits `app_authenticate` on a live cloud socket: the hosted
  /// service treats every `app_authenticate` as a fresh registration (its
  /// per-socket rate limit can reject it and disconnect), and the Client's
  /// `_cloudAuthData` carries no `device_interests`, so re-authenticating wipes
  /// the interest set the hosted connection already holds. Cloud declaration
  /// updates wait for the hosted relay (174e).
  void publishNotificationPreferences() {
    if (_localSocket != null) {
      _sendLocalHello();
    }
  }

  Future<void> _connectLocalWebSocket() async {
    if (_localSocket != null) {
      await _localSocket!.close();
      _localSocket = null;
    }

    final wsUri = LocalGatewayUriPolicy.requireWebSocket(
      _toLocalWebSocketUri(_url),
    );
    _logger.info('[${hashCode}]: Connecting to local Agent');
    try {
      final headers = await _localCredentialProvider!.headers();
      _localSocket = await WebSocket.connect(
        wsUri.toString(),
        headers: headers,
      );
      _setSocketConnected(true);
      _sendLocalHello();

      _localSocket!.listen(
        _handleLocalMessage,
        onDone: () {
          _logger.info('[${hashCode}]: Local socket disconnected');
          _setSocketConnected(false);
          if (_lifecycleState != SocketLifecycleState.error) {
            _setLifecycleState(SocketLifecycleState.disconnected);
          }
          _handleLocalReconnect();
        },
        onError: (Object error) {
          _logger.severe('[${hashCode}]: Local socket error');
          _setSocketConnected(false);
          _setLifecycleState(SocketLifecycleState.error);
          _completeReadyError(StateError(error.toString()));
          _handleLocalReconnect();
        },
        cancelOnError: true,
      );
    } catch (_) {
      _logger.severe(
        '[${hashCode}]: Local socket connection failed to establish',
      );
      _setSocketConnected(false);
      _setLifecycleState(SocketLifecycleState.error);
      _handleLocalReconnect();
      rethrow;
    }
  }

  Uri _toLocalWebSocketUri(String rawUrl) {
    final base = Uri.parse(rawUrl);
    final scheme = base.scheme == 'https' ? 'wss' : 'ws';
    final path = base.path.isEmpty || base.path == '/' ? '/ws' : base.path;
    return base.replace(scheme: scheme, path: path);
  }

  void _handleLocalMessage(dynamic data) {
    if (_isDisposed) return;

    final payload = _asMap(_decodeMessage(data));
    if (payload == null) {
      return;
    }

    final type = payload['type'] as String?;
    if (type != 'device_event') {
      _logIncomingSocketEvent(type ?? 'local_message', payload);
    }

    switch (type) {
      case 'register_success':
        _connectedRevision = _accessTokenRevision;
        _authSuccessController.add(payload);
        _setLifecycleState(SocketLifecycleState.ready);
        _completeReady();
        _reconnectAttempts = 0;
        _reconnectTimer?.cancel();
        _reconnectTimer = null;
        return;
      case 'error':
        _setLifecycleState(SocketLifecycleState.error);
        _completeReadyError(
          StateError(payload['message']?.toString() ?? 'Local socket error'),
        );
        return;
      default:
        onLocalMessage?.call(payload);
    }
  }

  dynamic _decodeMessage(dynamic data) {
    if (data is String) {
      try {
        return jsonDecode(data);
      } catch (_) {
        return null;
      }
    }
    if (data is List<int>) {
      return _decodeMessage(utf8.decode(data));
    }
    return data;
  }

  Map<String, dynamic>? _asMap(dynamic data) {
    if (data is Map<String, dynamic>) {
      return data;
    }
    if (data is Map) {
      return Map<String, dynamic>.from(data);
    }
    return null;
  }

  /// Returns true when the live connection was reused without a new handshake.
  Future<bool> reconnect() async {
    if (_isDisposed) return false;
    // A resume-driven reconnect can race the post-authentication connect. Tearing
    // down a connection that is still being established leaves the first caller
    // waiting for a socket that no longer exists (a 10s timeout on the device),
    // so `connect()` awaits that attempt instead. A live connection is reused
    // only while it was authenticated with the current credential.
    if (isReady) {
      if (_connectedRevision == _accessTokenRevision) {
        _logger.info('[${hashCode}]: reconnect skipped: connection is current');
        return true;
      }
      disconnect();
    }
    await connect();
    return false;
  }

  void disconnect() {
    _logger.info('[${hashCode}]: disconnect called id=${_socket?.id}');
    _explicitDisconnect = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _reconnectAttempts = 0;

    _socket?.disconnect();
    _socket?.dispose();
    unawaited(_localSocket?.close());
    _localSocket = null;
    _socket = null;
    _connectedRevision = null;
    _setSocketConnected(false);
    _setLifecycleState(SocketLifecycleState.disconnected);
  }

  void dispose() {
    _isDisposed = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _socket?.dispose();
    unawaited(_localSocket?.close());
    unawaited(_connectionStatusController.close());
    unawaited(_lifecycleStateController.close());
    unawaited(_authSuccessController.close());
    unawaited(_authFailureController.close());
  }

  void _setSocketConnected(bool value) {
    _isSocketConnected = value;
    if (!_isDisposed && !_connectionStatusController.isClosed) {
      _connectionStatusController.add(isConnected);
    }
  }

  void _setLifecycleState(SocketLifecycleState value) {
    _lifecycleState = value;
    if (!_isDisposed && !_lifecycleStateController.isClosed) {
      _lifecycleStateController.add(value);
    }
    if (!_isDisposed && !_connectionStatusController.isClosed) {
      _connectionStatusController.add(isConnected);
    }
  }

  void _completeReady() {
    final completer = _readyCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  void _completeReadyError(Object error) {
    final completer = _readyCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.completeError(error);
    }
  }

  void _handleLocalReconnect() {
    if (_isDisposed || _explicitDisconnect || !isLocalTransport) {
      return;
    }

    if (_reconnectTimer?.isActive ?? false) {
      return;
    }

    _reconnectAttempts++;
    final delay = _localReconnectDelay(_reconnectAttempts);
    _logger.info(
      '[${hashCode}]: Scheduling local WebSocket reconnect attempt #$_reconnectAttempts in ${delay.inMilliseconds}ms...',
    );

    _reconnectTimer = Timer(delay, () async {
      if (_isDisposed || _explicitDisconnect) return;
      _logger.info(
        '[${hashCode}]: Executing local WebSocket reconnect attempt #$_reconnectAttempts',
      );
      try {
        await connect();
      } catch (_) {
        _logger.severe(
          '[${hashCode}]: Reconnect attempt #$_reconnectAttempts failed',
        );
      }
    });
  }

  void debugSetSocketConnected(bool value) {
    _setSocketConnected(value);
  }

  void debugSetLifecycleState(SocketLifecycleState value) {
    _setLifecycleState(value);
  }

  void _handleAuthRevoked(dynamic data) {
    final payload = data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
    _authFailureController.add({...payload, 'terminal': true});
    _setLifecycleState(SocketLifecycleState.authFailed);
  }

  void debugEmitAuthFailure(Map<String, dynamic> payload) {
    _authFailureController.add(payload);
    _setLifecycleState(SocketLifecycleState.authFailed);
  }

  void debugHandleAuthRevoked(dynamic payload) {
    _handleAuthRevoked(payload);
  }

  void debugLogIncomingSocketEvent(String event, dynamic data) {
    _logIncomingSocketEvent(event, data);
  }

  String debugFormatData(dynamic data, {int maxLength = 500}) {
    return _formatDebugData(data, maxLength: maxLength);
  }

  void logIncomingSocketEvent(String event, dynamic data) {
    _logIncomingSocketEvent(event, data);
  }

  void logOutgoingSocketEvent(String event, dynamic data) {
    _logOutgoingSocketEvent(event, data);
  }

  void debugLogOutgoingSocketEvent(String event, dynamic data) {
    _logOutgoingSocketEvent(event, data);
  }

  /// Streamed reasoning surfaces whose payload is delta text.
  ///
  /// They arrive hundreds of times per second, so each kind logs once per
  /// model step instead of once per delta. Interleaved tool events and other
  /// sessions never reset the budget; only a new model step or reconnect does.
  static const Set<String> _streamedEventNames = {
    'thought_stream',
    'reasoning_stream',
  };

  /// A dictation install is progress; logging every frame produced 150-250
  /// INFO lines/s during a model download. It logs once per run, and any
  /// non-stream event ends that run. Read-aloud audio follows the same rule, so
  /// one spoken sentence logs one line.
  static const Set<String> _rateLimitedEventNames = {'dictation_event', 'read_aloud.audio'};

  /// Upper bound for remembered stream steps so a long-lived Client does not
  /// grow this set without limit.
  static const int _maxLoggedStreamSteps = 256;

  /// Outgoing events that repeat for the whole length of one action.
  ///
  /// `dictation_audio` is one frame per ~100 ms of speech (49 lines for a 4.9 s
  /// utterance), which is the same defect as a per-chunk progress event: it
  /// buries every other line. The first frame of a run logs, the rest do not.
  static const Set<String> _rateLimitedOutgoingEventNames = {'dictation_audio'};

  void _logIncomingSocketEvent(String event, dynamic data) {
    if (!kDebugMode) return;

    try {
      String logMessage = '⬇️ event "\x1B[35m$event\x1B[0m"';
      String currentEventName = event;

      if (event == 'device_event' && data is Map<String, dynamic>) {
        final eventName = data['event'] ?? 'unknown';
        logMessage = '⬇️ [event \x1B[35m$eventName\x1B[0m] >';
        currentEventName = eventName.toString();
      }

      if (_streamedEventNames.contains(currentEventName)) {
        if (!_shouldLogStreamStep(currentEventName, data)) return;
      } else if (_rateLimitedEventNames.contains(currentEventName)) {
        if (_dictationEventLogged) return;
        _dictationEventLogged = true;
      } else {
        // A non-stream event ends a dictation run, so the next install logs
        // once again. It does not reset model-step stream budgets.
        _dictationEventLogged = false;
      }

      final debugData = _formatDebugData(_boundedSocketLogData(event, data));
      _logger.info('$logMessage: $debugData');
    } catch (_) {
      _logger.severe('Logging error for incoming event');
    }
  }

  void _logOutgoingSocketEvent(String event, dynamic data) {
    if (!kDebugMode) return;

    try {
      String logMessage = '⬆️ event "\x1B[32m$event\x1B[0m"';
      String currentEventName = event;

      if (event == 'device_command' && data is Map<String, dynamic>) {
        final command = data['command'] ?? 'unknown';
        logMessage = '⬆️ [command \x1B[32m$command\x1B[0m] >';
        currentEventName = command.toString();
      }

      if (_rateLimitedOutgoingEventNames.contains(currentEventName)) {
        if (_lastOutgoingEventName == currentEventName) return;
      }
      _lastOutgoingEventName = currentEventName;

      final debugData = _formatDebugData(_boundedSocketLogData(event, data));
      _logger.info('$logMessage: $debugData');
    } catch (_) {
      _logger.severe('Logging error for outgoing event');
    }
  }

  bool _shouldLogStreamStep(String eventName, dynamic data) {
    final key = _streamLogKey(eventName, data);
    if (!_loggedStreamSteps.add(key)) return false;
    if (_loggedStreamSteps.length > _maxLoggedStreamSteps) {
      _loggedStreamSteps.remove(_loggedStreamSteps.first);
    }
    return true;
  }

  (String, String, String) _streamLogKey(String eventName, dynamic data) {
    final envelope = data is Map ? data : const <String, dynamic>{};
    final nested = envelope['payload'];
    final payload = nested is Map ? nested : const <String, dynamic>{};
    String field(String key) {
      final value = payload[key] ?? envelope[key];
      return value is String ? value : '';
    }

    final modelStepId = field('model_step_id');
    final step = modelStepId.isNotEmpty ? modelStepId : field('run_id');
    return (eventName, field('session_id'), step);
  }

  Map<String, dynamic> _boundedSocketLogData(String event, dynamic data) {
    final payload = data is Map ? data : const <String, dynamic>{};
    if ({
      'get_account_lifecycle',
      'account_lifecycle_response',
      'account_lifecycle_changed',
      'revoke_account_principal',
      'account_lifecycle_revoke_result',
      'delete_account',
      'account_lifecycle_delete_result',
    }.contains(event)) {
      return {
        if (payload['version'] is num) 'version': payload['version'],
      };
    }
    // A typed error code is a short identifier, never content; log it so a
    // rejected command is diagnosable.
    final nested = payload['payload'];
    final code = payload['code'] ?? (nested is Map ? nested['code'] : null);
    return {
      'field_count': payload.length,
      if (code is String && RegExp(r'^[a-z0-9_]{1,64}$').hasMatch(code)) 'code': code,
    };
  }

  String _formatDebugData(dynamic data, {int maxLength = 500}) {
    if (!kDebugMode) return '';

    try {
      String debugData;
      try {
        debugData = jsonEncode(_redactSensitiveLogData(data));
      } catch (_) {
        debugData = '[unserializable payload]';
      }

      if (debugData.length > maxLength) {
        return '${debugData.substring(0, maxLength)}...';
      }
      return debugData;
    } catch (e) {
      return 'Format error: $e';
    }
  }

  dynamic _redactSensitiveLogData(dynamic data) {
    if (data is Map) {
      return <String, dynamic>{
        for (final entry in data.entries)
          entry.key.toString(): _isSensitiveLogKey(entry.key) ? '[REDACTED]' : _redactSensitiveLogData(entry.value),
      };
    }

    if (data is Iterable) {
      return data.map(_redactSensitiveLogData).toList(growable: false);
    }

    return data;
  }

  bool _isSensitiveLogKey(Object? key) {
    final normalized = key
        .toString()
        .trim()
        .replaceAllMapped(
          RegExp(r'([a-z0-9])([A-Z])'),
          (match) => '${match[1]}_${match[2]}',
        )
        .toLowerCase()
        .replaceAll('-', '_');
    return normalized == 'token' ||
        normalized == 'authorization' ||
        normalized == 'cookie' ||
        normalized == 'set_cookie' ||
        normalized == 'password' ||
        normalized == 'credential' ||
        normalized == 'credentials' ||
        normalized == 'secret' ||
        normalized == 'secrets' ||
        normalized == 'api_key' ||
        normalized == 'client_instance_id' ||
        normalized == 'event_id' ||
        normalized == 'email' ||
        normalized == 'hostname' ||
        normalized == 'content' ||
        normalized == 'payload' ||
        normalized == 'origin_client' ||
        normalized == 'local_presence_assertion' ||
        normalized == 'presence_assertion' ||
        normalized.endsWith('_token') ||
        normalized.endsWith('_secret') ||
        normalized.endsWith('_password') ||
        normalized.endsWith('_api_key') ||
        normalized.endsWith('_proof') ||
        normalized.endsWith('_thumbprint');
  }
}
