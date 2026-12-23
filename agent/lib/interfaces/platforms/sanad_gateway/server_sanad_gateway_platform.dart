import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:sanad_auth_lock/sanad_auth_lock.dart';
import 'package:meta/meta.dart';

import 'package:logging/logging.dart';
import 'package:socket_io_client/socket_io_client.dart' as io;
import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/core/auth/device_authorization_client.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/interfaces/models/delivery/models.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/notifications/notification_payload.dart';
import 'package:sanad_agent/interfaces/platforms/base_platform.dart';

import 'capabilities_loader.dart';
import 'cloud_voice_session_controller.dart';
import 'delivery_presence_controller.dart';
import 'hosted_dictation_relay.dart';
import 'identity_time_calibration.dart';
import 'sanad_protocol_bridge.dart';
import 'protocol/authenticated_command_origin.dart';
import 'protocol/canonical_events.dart';
import 'channels/cloud_session_channel.dart';
import 'sanad_gateway_behavior.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_service.dart';
import 'package:sanad_agent/interfaces/models/device_control.dart';
import 'package:sanad_agent/interfaces/runtime/device_command_admission.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/evolution/attachments/attachment_store.dart';
import 'package:sanad_agent/evolution/session_manager.dart';

import 'hosted_binary_relay.dart';

class ServerSanadGatewayPlatform extends BasePlatform
    with SanadGatewayBehavior {
  static const _remoteWorkspaceManagementCommands = <String>{
    CanonicalEventTypes.listWorkspaces,
    CanonicalEventTypes.createWorkspace,
    CanonicalEventTypes.renameWorkspace,
    CanonicalEventTypes.removeWorkspace,
    CanonicalEventTypes.relocateWorkspace,
    CanonicalEventTypes.browseWorkspaceTree,
    CanonicalEventTypes.readWorkspaceFile,
    CanonicalEventTypes.createFolder,
    CanonicalEventTypes.renameFolder,
    CanonicalEventTypes.deleteFolder,
  };
  static const _remoteMcpReplaceCommands = <String>{
    CanonicalEventTypes.replaceMcpConfig,
  };
  static const _remoteMcpManagementCommands = <String>{
    CanonicalEventTypes.listMcpServers,
    CanonicalEventTypes.saveMcpServer,
    CanonicalEventTypes.deleteMcpServer,
    CanonicalEventTypes.inspectMcpServer,
    CanonicalEventTypes.previewMcpImport,
    CanonicalEventTypes.exportMcpServers,
    CanonicalEventTypes.readAdvancedMcpServer,
    CanonicalEventTypes.previewAdvancedMcpServer,
    CanonicalEventTypes.saveAdvancedMcpServer,
    CanonicalEventTypes.startMcpOAuth,
    CanonicalEventTypes.getMcpOAuthStatus,
    CanonicalEventTypes.cancelMcpOAuth,
    CanonicalEventTypes.completeMcpOAuth,
  };
  static const _remoteMcpManagementDisabledCode =
      'remote_mcp_management_disabled';
  static const _remoteMcpManagementDisabledMessage =
      'Remote MCP management is disabled for security reasons.';
  static const _maxSessionClientTags = 1024;
  static const _registrationLockRetryDelay = Duration(milliseconds: 250);

  final _logger = Logger('ServerSanadGatewayPlatform');
  final io.Socket Function(String uri, dynamic options)? socketFactory;
  final Future<DeviceKeyIdentity> Function() identityLoader;
  final Future<void> Function(Duration) _registrationRetryDelay;
  final http.Client _httpClient;
  final DeliveryPresenceController? deliveryPresence;

  ServerSanadGatewayPlatform({
    this.socketFactory,
    Future<DeviceKeyIdentity> Function()? identityLoader,
    Future<void> Function(Duration)? registrationRetryDelay,
    http.Client? httpClient,
    this.deliveryPresence,
  }) : identityLoader = identityLoader ?? DeviceKeyIdentity.loadOrCreate,
       _registrationRetryDelay = registrationRetryDelay ?? Future<void>.delayed,
       _httpClient = httpClient ?? http.Client();

  @override
  Logger get logger => _logger;

  @override
  SanadProtocolBridge get protocolBridge => _protocolBridge;

  @override
  String get transportName => 'client';

  /// Commands arrive only on the Gateway socket this Agent registered with
  /// its key-bound Device Credential; the Gateway delivers only the owner
  /// account's authenticated clients. User decision 2026-10-21: the cloud
  /// client is as trusted as the local client.
  @override
  CommandAuthority get ingressAuthority => CommandAuthority.owner;
  final _eventController = StreamController<GatewayEvent>.broadcast();
  late final CloudVoiceSessionController _voiceSessions =
      CloudVoiceSessionController(
        logger: _logger,
        emitCommandReply: _emitCommandReply,
        emitDeviceEvent: (envelope) =>
            _emitAgentEvent(envelope, egressClaimed: true),
      );
  final _sessionClientTags = <String, String>{};
  HostedDictationRelay? _hostedDictation;

  io.Socket? _socket;
  String? _registeredDeviceId;
  StreamSubscription<void>? _authChangeSubscription;
  Future<void>? _authSynchronizationFuture;
  bool _authSynchronizationPending = false;
  Future<void>? _registrationFuture;
  bool _registrationPending = false;
  String? _pendingRegistrationChallengeNonce;
  HostedBinaryRelay? _binaryRelay;
  io.Socket? _binaryRelaySocket;

  String? get registeredDeviceId => _registeredDeviceId;

  io.Socket? get socket => _socket;

  bool get isCloudRegistered =>
      (_socket?.connected ?? false) && _registeredDeviceId != null;

  @visibleForTesting
  set socketForTesting(io.Socket? s) => _socket = s;

  @override
  String get platformId => 'sanad_gateway';

  @override
  PlatformDescriptor get descriptor => const PlatformDescriptor.sanadClient(
    transport: PlatformTransport.cloud,
    platformInstanceId: 'sanad-gateway',
  );

  @override
  bool get receivesMirroredResponses => true;

  @override
  bool get shouldReceiveUserEcho => true;

  @override
  Stream<GatewayEvent> get eventStream => _eventController.stream;

  SanadProtocolBridge get _protocolBridge => getIt<SanadProtocolBridge>();

  @override
  Future<void> initialize() async {
    final authManager = getIt<AuthManager>();
    _authChangeSubscription ??= authManager.changes.listen((_) {
      unawaited(_synchronizeAuthentication());
    });
    if (!authManager.canAuthenticateCloudAgent) {
      _logger.info('Cloud Gateway remains offline until Agent authorization.');
      return;
    }

    if (_socket == null) {
      final config = getIt<Config>();
      final gatewayUrl = config.gatewayUrl;

      _logger.info('Connecting to Sanad Gateway...');

      final options = io.OptionBuilder()
          .setTransports(['websocket'])
          .disableAutoConnect()
          .build();
      _socket =
          socketFactory?.call(gatewayUrl, options) ??
          io.io(gatewayUrl, options);
    }

    if (!identical(_binaryRelaySocket, _socket)) {
      if (getIt.isRegistered<AttachmentStore>() &&
          getIt.isRegistered<SessionManager>()) {
        _binaryRelay ??= HostedBinaryRelay(
          store: getIt<AttachmentStore>(),
          historyLoader: getIt<SessionManager>().getMessages,
        );
        _binaryRelay!.bind(_socket!);
        _binaryRelaySocket = _socket;
      }
    }

    _socket!.onConnect((_) async {
      _logger.info('⚡ Connected to Sanad Gateway');
      await _requestRegistration();
    });

    _socket!.on('device_challenge', (data) async {
      final nonce = toMap(data)['nonce']?.toString();
      if (nonce == null || nonce.isEmpty) return;
      await _requestRegistration(challengeNonce: nonce);
    });

    _socket!.onDisconnect((_) {
      _registeredDeviceId = null;
      deliveryPresence?.clearInterest();
      // Every hosted dictation route died with this socket: cancel the session
      // and any control-only operation so no producer outlives its claim.
      unawaited(_dictationRelay.closeAll());
      _logger.info('🔌 Disconnected from Sanad Gateway');
    });

    _socket!.onConnectError(
      (_) => _logger.severe('❌ Sanad Gateway connection error'),
    );
    _socket!.onError((_) => _logger.severe('❌ Sanad Gateway socket error'));

    _socket!.on('register_success', (data) async {
      final envelope = toMap(data);
      final authManager = getIt<AuthManager>();
      if (authManager.hasPendingDevicePairing) {
        await authManager.completeDevicePairing();
      }
      _registeredDeviceId = envelope['device_id']?.toString();
      _logger.info('⚡ Successfully registered with Sanad Gateway');
    });

    _socket!.on('cloud_delivery_interest', (data) {
      final accepted = deliveryPresence?.acceptInterest(toMap(data)) ?? false;
      if (accepted) {
        _socket?.emit('cloud_delivery_interest_ack', {
          'version': deliveryPresenceVersion,
          'revision': toMap(data)['revision'],
        });
      }
    });

    _socket!.on('register_failed', (data) async {
      final envelope = toMap(data);
      final message = envelope['error'] as String? ?? 'Registration failed';
      final code = envelope['code'] as String? ?? '';
      _logger.severe('❌ Cloud registration failed');

      final authManager = getIt<AuthManager>();
      if (authManager.hasPendingDevicePairing) {
        _logger.severe(
          'Device pairing was rejected. Create a new device token and retry.',
        );
        return;
      }

      if (code == 'AUTH_INVALID_TOKEN' ||
          message.toLowerCase().contains('token')) {
        _logger.warning(
          'Agent credential was rejected. Reauthorize or pair this Agent.',
        );
      }
    });

    _socket!.on('execute_tool', (data) {
      final envelope = toMap(data);
      final origin = AuthenticatedCommandOrigin.fromEnvelope(envelope);
      final clientTag = origin.displayTag;
      _logger.info('⬇️ [$clientTag] Received execute_tool');
      logFinePayload('⬇️ [$clientTag] execute_tool payload:', envelope);
      // TODO: Implement tool execution mapping to agent tools
    });

    _socket!.on('execute_command', (data) async {
      final envelope = toMap(data);
      final command = envelope['command'] as String?;
      final payload = toMap(envelope['payload']);
      final sessionId = payload['session_id'] as String? ?? 'default';
      final deviceId =
          (envelope['device_id'] as String?) ??
          (payload['device_id'] as String?) ??
          '';
      final origin = AuthenticatedCommandOrigin.fromEnvelope(envelope);
      final clientTag = origin.displayTag;

      // Dictation is dispatched before the conversation-session fall-through:
      // its identity is a transport session, never a conversation, so it must
      // create no session channel, session identity, or client tag.
      if (command == HostedDictationRelay.commandName) {
        await _dictationRelay.handleCommand(envelope, clientTag: clientTag);
        return;
      }

      _rememberSessionClientTag(sessionId, clientTag);

      if (command == 'authentication_exchange') {
        _logger.warning('Blocking cloud authentication_exchange command.');
        return;
      }

      final originClient = envelope['origin_client'] is Map
          ? Map<String, dynamic>.from(envelope['origin_client'] as Map)
          : null;

      if (_isRemoteWorkspaceManagementCommand(command)) {
        await _dispatchManagedWorkspace(
          command: command!,
          requestId:
              envelope['request_id']?.toString() ??
              payload['request_id']?.toString(),
          sessionId: sessionId,
          deviceId: deviceId,
          payload: payload,
          originClient: originClient,
          clientTag: clientTag,
        );
        return;
      }
      if (_isRemoteMcpReplaceCommand(command)) {
        await _rejectRemoteMcpManagement(
          command: command!,
          requestId:
              envelope['request_id']?.toString() ??
              payload['request_id']?.toString(),
          sessionId: sessionId,
          deviceId: deviceId,
          clientTag: clientTag,
        );
        return;
      }
      if (_isRemoteMcpManagementCommand(command)) {
        await _dispatchManagedMcp(
          command: command!,
          requestId:
              envelope['request_id']?.toString() ??
              payload['request_id']?.toString(),
          sessionId: sessionId,
          deviceId: deviceId,
          payload: payload,
          originClient: originClient,
          clientTag: clientTag,
        );
        return;
      }
      if (DeviceCommandAdmission.isDeviceControlCommand(command)) {
        await _dispatchDeviceControl(
          command: command!,
          requestId:
              envelope['request_id']?.toString() ??
              payload['request_id']?.toString(),
          sessionId: sessionId,
          deviceId: deviceId,
          payload: payload,
          originClient: originClient,
          clientTag: clientTag,
        );
        return;
      }
      if (_isMismatchedCloudDevice(deviceId)) {
        await _rejectWrongDevice(
          requestId:
              envelope['request_id']?.toString() ??
              payload['request_id']?.toString(),
          sessionId: sessionId,
          deviceId: deviceId,
          clientTag: clientTag,
        );
        return;
      }

      if (command == CanonicalEventTypes.deviceCliExecute ||
          command == CanonicalEventTypes.deviceCliCancel) {
        await handleIncomingCommand(
          envelope: envelope,
          runtimeBridge: getIt<PlatformRuntimeBridge>(),
          onResponse: (responseEnvelope) =>
              _emitCommandReply(responseEnvelope, clientTag: clientTag),
        );
        return;
      }

      final bridge = getIt<PlatformRuntimeBridge>();
      bridge.registerSessionClient(
        sessionId,
        CloudSessionChannel(
          onSend: (eventEnvelope) =>
              _emitAgentEvent(eventEnvelope, clientTag: clientTag),
          deviceId: deviceId,
        ),
        deviceId: deviceId,
      );

      if (command == 'start_voice') {
        _logger.info('Starting cloud voice session');
        await _voiceSessions.start(
          sessionId,
          deviceId,
          requestId:
              envelope['request_id']?.toString() ??
              payload['request_id']?.toString() ??
              '',
        );
        return;
      } else if (command == 'stop_voice') {
        _logger.info('Stopping cloud voice session');
        await _voiceSessions.stop(sessionId);
        return;
      }

      final handled = await handleIncomingCommand(
        envelope: envelope,
        runtimeBridge: bridge,
        onResponse: (responseEnvelope) =>
            _emitCommandReply(responseEnvelope, clientTag: clientTag),
      );
      if (handled) {
        return;
      }
      final gatewayEvent = _protocolBridge.translateCommand(
        envelope,
        platformId,
      );
      if (gatewayEvent == null) {
        _logger.warning('Unknown or unhandled cloud command');
        return;
      }
      _eventController.add(gatewayEvent);
    });

    // Hosted dictation relay frames. These are registered once on the shared
    // socket and forwarded to the single live relay; the relay owns no socket
    // listener of its own, so closing a dictation session can never detach
    // another feature's handler.
    _socket!.on('dictation_audio', (data) {
      _dictationRelay.onAudioFrame(toMap(data));
    });
    _socket!.on('dictation_end', (data) {
      _dictationRelay.onOrderedControl(toMap(data));
    });
    _socket!.on('dictation_abort', (data) {
      _dictationRelay.onAbort(toMap(data));
    });

    _socket!.on('protocol_event', (data) async {
      final envelope = toMap(data);
      final event = CanonicalEvent.fromJson(envelope);
      final sessionId =
          event.sessionId ?? envelope['session_id'] as String? ?? 'default';
      final deviceId = envelope['device_id'] as String? ?? '';
      final origin = AuthenticatedCommandOrigin.fromEnvelope(envelope);
      final clientTag = origin.displayTag;
      _rememberSessionClientTag(sessionId, clientTag);

      if (event.type == 'authentication_exchange') {
        _logger.warning('Blocking cloud authentication_exchange event.');
        return;
      }

      final originClient = envelope['origin_client'] is Map
          ? Map<String, dynamic>.from(envelope['origin_client'] as Map)
          : null;

      if (_isRemoteWorkspaceManagementCommand(event.type)) {
        await _dispatchManagedWorkspace(
          command: event.type,
          requestId:
              event.payload['request_id']?.toString() ??
              envelope['request_id']?.toString(),
          sessionId: sessionId,
          deviceId: deviceId,
          payload: event.payload,
          originClient: originClient,
          clientTag: clientTag,
        );
        return;
      }
      if (_isRemoteMcpReplaceCommand(event.type)) {
        await _rejectRemoteMcpManagement(
          command: event.type,
          requestId:
              event.payload['request_id']?.toString() ??
              envelope['request_id']?.toString(),
          sessionId: sessionId,
          deviceId: deviceId,
          clientTag: clientTag,
        );
        return;
      }
      if (_isRemoteMcpManagementCommand(event.type)) {
        await _dispatchManagedMcp(
          command: event.type,
          requestId:
              event.payload['request_id']?.toString() ??
              envelope['request_id']?.toString(),
          sessionId: sessionId,
          deviceId: deviceId,
          payload: event.payload,
          originClient: originClient,
          clientTag: clientTag,
        );
        return;
      }
      if (DeviceCommandAdmission.isDeviceControlCommand(event.type)) {
        await _dispatchDeviceControl(
          command: event.type,
          requestId:
              event.payload['request_id']?.toString() ??
              envelope['request_id']?.toString(),
          sessionId: sessionId,
          deviceId: deviceId,
          payload: event.payload,
          originClient: originClient,
          clientTag: clientTag,
        );
        return;
      }
      if (_isMismatchedCloudDevice(deviceId)) {
        await _rejectWrongDevice(
          requestId:
              event.payload['request_id']?.toString() ??
              envelope['request_id']?.toString(),
          sessionId: sessionId,
          deviceId: deviceId,
          clientTag: clientTag,
        );
        return;
      }

      final bridge = getIt<PlatformRuntimeBridge>();
      await handleIncomingProtocolEvent(
        event: event,
        runtimeBridge: bridge,
        onResponse: (responseEnvelope) =>
            _emitCommandReply(responseEnvelope, clientTag: clientTag),
        envelope: envelope,
      );
    });

    _socket!.connect();
  }

  Future<void> _synchronizeAuthentication() async {
    _authSynchronizationPending = true;
    if (_authSynchronizationFuture != null) {
      return _authSynchronizationFuture!;
    }

    final operation = () async {
      while (_authSynchronizationPending) {
        _authSynchronizationPending = false;
        await _synchronizeAuthenticationInternal();
      }
    }();
    _authSynchronizationFuture = operation;
    try {
      await operation;
    } finally {
      _authSynchronizationFuture = null;
      if (_authSynchronizationPending) {
        unawaited(_synchronizeAuthentication());
      }
    }
  }

  Future<void> _synchronizeAuthenticationInternal() async {
    final authManager = getIt<AuthManager>();
    if (!authManager.canAuthenticateCloudAgent) {
      _registeredDeviceId = null;
      _socket?.disconnect();
      _socket?.dispose();
      _socket = null;
      // Socket.dispose() clears every listener and `io.io()` reuses the cached
      // Socket for the same host, so the next initialize() may receive this very
      // instance back with no listeners. Forget the binding here, otherwise the
      // identity check in initialize() keeps the binary relay detached and the
      // relay events are silently dropped for the life of the process.
      _binaryRelaySocket = null;
      _logger.info('Cloud Gateway disconnected without Agent authorization.');
      return;
    }

    if (_socket == null) {
      await initialize();
      return;
    }
    if (_socket!.connected) {
      await _register();
    } else {
      _socket!.connect();
    }
  }

  bool _isRemoteWorkspaceManagementCommand(String? command) =>
      command != null && _remoteWorkspaceManagementCommands.contains(command);

  Future<void> _dispatchManagedWorkspace({
    required String command,
    required String? requestId,
    required String sessionId,
    required String deviceId,
    required Map<String, dynamic> payload,
    Map<String, dynamic>? originClient,
    String? clientTag,
  }) async {
    if (_isMismatchedCloudDevice(deviceId)) {
      await _rejectWrongDevice(
        requestId: requestId,
        sessionId: sessionId,
        deviceId: deviceId,
        clientTag: clientTag,
      );
      return;
    }
    final commandEnvelope = {
      'command': command,
      'device_id': deviceId,
      'origin_client': ?originClient,
      'payload': {
        ...payload,
        'request_id': ?requestId,
        'session_id': sessionId,
        'device_id': deviceId,
        'managed_remote': true,
      },
    };
    await handleIncomingCommand(
      envelope: commandEnvelope,
      runtimeBridge: getIt<PlatformRuntimeBridge>(),
      onResponse: (resp) => _emitCommandReply(resp, clientTag: clientTag),
    );
  }

  bool _isRemoteMcpReplaceCommand(String? command) =>
      command != null && _remoteMcpReplaceCommands.contains(command);

  bool _isRemoteMcpManagementCommand(String? command) =>
      command != null && _remoteMcpManagementCommands.contains(command);

  Future<void> _dispatchManagedMcp({
    required String command,
    required String? requestId,
    required String sessionId,
    required String deviceId,
    required Map<String, dynamic> payload,
    Map<String, dynamic>? originClient,
    String? clientTag,
  }) async {
    if (_isMismatchedCloudDevice(deviceId)) {
      await _rejectWrongDevice(
        requestId: requestId,
        sessionId: sessionId,
        deviceId: deviceId,
        clientTag: clientTag,
      );
      return;
    }
    final commandEnvelope = {
      'command': command,
      'device_id': deviceId,
      'origin_client': ?originClient,
      'payload': {
        ...payload,
        'request_id': ?requestId,
        'session_id': sessionId,
        'device_id': deviceId,
        'cloud_admitted': true,
      },
    };
    await handleIncomingCommand(
      envelope: commandEnvelope,
      runtimeBridge: getIt<PlatformRuntimeBridge>(),
      onResponse: (resp) => _emitCommandReply(resp, clientTag: clientTag),
    );
  }

  Future<void> _rejectRemoteMcpManagement({
    required String command,
    required String? requestId,
    required String sessionId,
    required String deviceId,
    String? clientTag,
  }) async {
    _logger.warning('Blocking remote MCP command');
    await _emitCommandReply({
      'device_id': _registeredDeviceId ?? deviceId,
      'type': 'event',
      'event': 'error',
      'payload': {
        'request_id': requestId,
        'code': _remoteMcpManagementDisabledCode,
        'message': _remoteMcpManagementDisabledMessage,
      },
      'session_id': sessionId,
    }, clientTag: clientTag);
  }

  Future<void> _dispatchDeviceControl({
    required String command,
    required String? requestId,
    required String sessionId,
    required String deviceId,
    required Map<String, dynamic> payload,
    Map<String, dynamic>? originClient,
    String? clientTag,
  }) async {
    if (_isMismatchedCloudDevice(deviceId)) {
      await _rejectWrongDevice(
        requestId: requestId,
        sessionId: sessionId,
        deviceId: deviceId,
        clientTag: clientTag,
      );
      return;
    }
    final commandEnvelope = {
      'command': command,
      'device_id': deviceId,
      'origin_client': ?originClient,
      'payload': {
        ...payload,
        'request_id': ?requestId,
        'session_id': sessionId,
      },
    };
    await handleIncomingCommand(
      envelope: commandEnvelope,
      runtimeBridge: getIt<PlatformRuntimeBridge>(),
      onResponse: (resp) => _emitCommandReply(resp, clientTag: clientTag),
    );
  }

  bool _isMismatchedCloudDevice(String deviceId) {
    final registered = _registeredDeviceId?.trim() ?? '';
    final requested = deviceId.trim();
    return registered.isNotEmpty &&
        requested.isNotEmpty &&
        requested != registered;
  }

  Future<void> _rejectWrongDevice({
    required String? requestId,
    required String sessionId,
    required String deviceId,
    String? clientTag,
  }) async {
    await _emitCommandReply({
      'device_id': _registeredDeviceId ?? deviceId,
      'type': 'event',
      'event': 'error',
      'payload': DeviceControlError(
        code: DeviceControlErrorCodes.wrongDevice,
        message: 'The command targeted a different device.',
        requestId: requestId,
        deviceId: deviceId,
      ).toPayload(),
      'session_id': sessionId,
    }, clientTag: clientTag);
  }

  /// The one hosted dictation relay of this device.
  ///
  /// It shares the single [DictationService] the local channel uses, so the
  /// lease, engine, residency, and vocabulary are one implementation. It is
  /// created lazily so a daemon that never receives a hosted dictation command
  /// pays nothing. The relay always correlates by request id, so the
  /// delivery-presence interest gate must not suppress its events.
  HostedDictationRelay get _dictationRelay =>
      _hostedDictation ??= HostedDictationRelay(
        service: getIt<DictationService>(),
        registeredDeviceId: () => _registeredDeviceId ?? '',
        emitDeviceEvent: (envelope, {clientTag}) => unawaited(
          _emitAgentEvent(envelope, egressClaimed: true, clientTag: clientTag),
        ),
      );

  Future<void> _requestRegistration({String? challengeNonce}) {
    final active = _registrationFuture;
    if (active != null) {
      _registrationPending = true;
      if (challengeNonce != null) {
        _pendingRegistrationChallengeNonce = challengeNonce;
      }
      return active;
    }

    late final Future<void> operation;
    operation = (() async {
      try {
        await _drainRegistrationRequests(challengeNonce);
      } finally {
        if (identical(_registrationFuture, operation)) {
          _registrationFuture = null;
        }
      }
    })();
    _registrationFuture = operation;
    return operation;
  }

  Future<void> _drainRegistrationRequests(String? challengeNonce) async {
    var nextChallengeNonce = challengeNonce;
    while (true) {
      _registrationPending = false;
      try {
        await _register(challengeNonce: nextChallengeNonce);
      } on AuthFileLockTimeout {
        final targetSocket = _socket;
        if (targetSocket == null || !targetSocket.connected) return;
        _logger.warning('Authentication is busy; retrying cloud registration.');
        await _registrationRetryDelay(_registrationLockRetryDelay);
        if (!identical(_socket, targetSocket) || !targetSocket.connected) {
          return;
        }

        // Any challenge received before or during the lock timeout may expire.
        // Restart from a credential-only registration to obtain a fresh nonce.
        _registrationPending = false;
        _pendingRegistrationChallengeNonce = null;
        nextChallengeNonce = null;
        continue;
      } catch (error) {
        _logger.severe(
          'Cloud registration attempt failed: ${error.runtimeType}',
        );
        return;
      }

      if (!_registrationPending) return;
      nextChallengeNonce = _pendingRegistrationChallengeNonce;
      _pendingRegistrationChallengeNonce = null;
    }
  }

  Future<void> _register({String? challengeNonce}) async {
    final targetSocket = _socket;
    if (targetSocket == null) return;
    final authManager = getIt<AuthManager>();
    await authManager.reload();
    final isPairing = authManager.hasPendingDevicePairing;
    final requiresKeyProof = authManager.deviceToken != null || isPairing;
    if (requiresKeyProof && challengeNonce == null) {
      targetSocket.emit('request_device_challenge');
      return;
    }
    final identity = requiresKeyProof ? await identityLoader() : null;
    if (identity != null) {
      await calibrateIdentityTime(
        logger: _logger,
        httpClient: _httpClient,
        identity: identity,
        portalUrl: getIt<Config>().portalUrl,
      );
    }
    final deviceProof = identity != null
        ? await identity.gatewayProof(challengeNonce!)
        : null;
    final capabilities = await loadSanadCapabilities();
    if (!identical(_socket, targetSocket) || !targetSocket.connected) return;

    final payload = {
      if (isPairing) ...{
        'pairing_token': authManager.pairingToken,
        'proposed_device_token': authManager.pendingDeviceToken,
        'public_jwk': identity!.publicJwk,
        'device_proof': deviceProof,
      } else ...{
        if (authManager.deviceToken != null)
          'device_token': authManager.deviceToken,
        'device_proof': ?deviceProof,
      },
      'hardware_id': authManager.hardwareId,
      // `Platform.operatingSystem` owns this label: it yields the same
      // `windows`/`macos`/`linux` names every other Agent surface sends.
      'platform': Platform.operatingSystem,
      ...capabilities.toJson(),
      'transport_capabilities': const [deliveryPresenceCapability],
    };

    _logger.info('⬆️ [gateway] Registering Agent device');
    _logger.fine(
      '⬆️ [gateway] Registration fields: ${payload.keys.join(', ')}',
    );

    targetSocket.emit('register_device', payload);
  }

  void _rememberSessionClientTag(String sessionId, String clientTag) {
    if (sessionId.isEmpty) return;
    _sessionClientTags.remove(sessionId);
    _sessionClientTags[sessionId] = clientTag;
    while (_sessionClientTags.length > _maxSessionClientTags) {
      _sessionClientTags.remove(_sessionClientTags.keys.first);
    }
  }

  /// Emits a reply to a command received on this cloud socket. A correlated
  /// reply (it carries the request's `request_id`) has a known cloud
  /// requester, so delivery interest must not suppress it: right after a
  /// Client cloud reconnect the Gateway's interest set can still omit that
  /// Client, and a suppressed reply is never retried. Uncorrelated egress keeps
  /// the interest gate.
  Future<void> _emitCommandReply(
    Map<String, dynamic> envelope, {
    String? clientTag,
  }) {
    final payload = envelope['payload'];
    final requestId =
        envelope['request_id'] ?? (payload is Map ? payload['request_id'] : null);
    final correlated = requestId != null && requestId.toString().isNotEmpty;
    return _emitAgentEvent(
      envelope,
      egressClaimed: correlated,
      clientTag: clientTag,
    );
  }

  Future<void> _emitAgentEvent(
    Map<String, dynamic> envelope, {
    bool egressClaimed = false,
    Set<String> localDeliveryExclusions = const <String>{},
    String? clientTag,
  }) async {
    if (!egressClaimed && deliveryPresence?.claimCloudEgress() == false) return;
    if (_socket == null || !_socket!.connected) {
      return;
    }

    final deviceId = _registeredDeviceId;
    if (deviceId == null || deviceId.isEmpty) {
      _logger.warning(
        'Skipping device event before gateway registration completes.',
      );
      return;
    }

    final authManager = getIt<AuthManager>();
    final canonicalEnvelope = {
      ...envelope,
      'device_id': deviceId,
      'hardware_id': authManager.hardwareId,
      if (localDeliveryExclusions.isNotEmpty)
        'local_delivery_client_instance_ids': (localDeliveryExclusions.toList()
          ..sort()),
    };
    final eventType =
        canonicalEnvelope['event'] ?? canonicalEnvelope['type'] ?? 'unknown';
    final sessionId =
        (envelope['session_id'] ?? canonicalEnvelope['session_id'])?.toString();
    final deliveryScope = toMap(
      canonicalEnvelope['delivery'],
    )['scope']?.toString();
    final correlatedClientTag =
        clientTag ?? (sessionId != null ? _sessionClientTags[sessionId] : null);
    final resolvedClientTag = switch (deliveryScope) {
      'platform_family' || 'hardware' => 'clients',
      'origin' => correlatedClientTag ?? transportName,
      _ => correlatedClientTag ?? transportName,
    };
    if (eventType == 'thought_stream' ||
        eventType == 'reasoning_stream' ||
        // Dictation rides origin delivery only, and a streaming transcript emits
        // many events per session: type-level detail stays out of the info log.
        eventType == HostedDictationRelay.eventName) {
      _logger.fine('⬆️ [$resolvedClientTag] Emitting device_event: $eventType');
    } else {
      _logger.info('⬆️ [$resolvedClientTag] Emitting device_event: $eventType');
    }
    logFinePayload(
      '⬆️ [$resolvedClientTag] Device event payload:',
      canonicalEnvelope,
    );

    _socket!.emit('device_event', canonicalEnvelope);
  }

  @override
  Future<void> sendResponse(GatewayResponse response) async {
    final localDeliveryExclusions =
        deliveryPresence?.takeLocalDelivery(response.eventId) ??
        const <String>{};
    // The interest gate precedes canonical translation/serialization; a
    // notification instruction is exempt (communication_protocols.md §7.5)
    // because the relay owns the push tokens and the target may be offline.
    final notification = NotificationWire.isInstructionEvent(
      response.message.metadata?['canonical_event_type']?.toString(),
    );
    if (deliveryPresence?.claimCloudEgress(always: notification) == false) {
      return;
    }
    final canonicalEvent = _protocolBridge.translateResponse(response);
    await _emitAgentEvent(
      _protocolBridge.buildAgentEventEnvelope(canonicalEvent),
      egressClaimed: true,
      localDeliveryExclusions: localDeliveryExclusions,
    );
  }

  @override
  Future<void> dispose() async {
    await _authChangeSubscription?.cancel();
    _authChangeSubscription = null;
    await _hostedDictation?.closeAll();
    _hostedDictation = null;
    await _eventController.close();
    await _voiceSessions.closeAll();
    _socket?.dispose();
    _binaryRelaySocket = null;
  }
}
