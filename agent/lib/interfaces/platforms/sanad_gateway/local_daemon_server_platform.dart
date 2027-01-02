import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:sanad_agent/evolution/attachments/attachment_store.dart';
import 'package:sanad_agent/evolution/media/tool_result_media_store.dart';
import 'package:logging/logging.dart';
import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/core/auth/colocated_auth_coupling.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/sanad_home/loopback_policy.dart';
import 'package:sanad_agent/core/sanad_home/sanad_home_identity.dart';
import 'package:sanad_agent/core/utils/logger.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_service.dart';
import 'package:sanad_agent/interfaces/models/delivery/models.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/notifications/client_instance_profiles.dart';
import 'package:sanad_agent/interfaces/platforms/base_platform.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_gateway_credentials.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_gateway_endpoint_record.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_gateway_security.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/server_sanad_gateway_platform.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/daemon_restart_coordinator.dart';

import 'capabilities_loader.dart';
import 'delivery_presence_controller.dart';
import 'local_daemon/http_control_routes.dart';
import 'local_daemon/local_e2e_fixture_handler.dart';
import 'local_daemon/local_media_stream_handler.dart';
import 'sanad_protocol_bridge.dart';
import 'protocol/authenticated_command_origin.dart';
import 'protocol/canonical_events.dart';
import 'channels/websocket_session_channel.dart';
import 'sanad_gateway_behavior.dart';
import 'package:sanad_agent/infrastructure/voice/voice_engine.dart';
import 'package:sanad_agent/infrastructure/voice/voice_transport_channel.dart';
import 'package:sanad_agent/infrastructure/voice/gemini_voice_provider.dart';

class LocalDaemonServerPlatform extends BasePlatform with SanadGatewayBehavior {
  final _logger = Logger('LocalDaemonServerPlatform');

  /// Local Gateway security policy. Dependency composition may inject it;
  /// otherwise initialization loads the owner-only local credential before
  /// the server binds. There is no tokenless fallback.
  LocalGatewaySecurity? _security;

  /// Injected co-located enrollment coupling. The HTTP control routes own it
  /// once they serve `/auth/coupling`.
  final ColocatedAuthCoupling? _injectedAuthCoupling;
  final Future<void> Function()? beforeUpgradeAuthentication;
  final DeliveryPresenceController? deliveryPresence;

  /// Per-instance display facts registered by an authenticated `client.hello`:
  /// the interface locale notification copy is rendered in, and whether the
  /// instance can raise a notification at all.
  final ClientInstanceProfiles? clientProfiles;

  final ViewImageMediaHistoryLoader? viewImageMediaHistoryLoader;

  @override
  Logger get logger => _logger;

  @override
  SanadProtocolBridge get protocolBridge => _protocolBridge;

  @override
  String get transportName => 'client';

  /// Every request on this transport passed loopback binding and the
  /// owner-only local credential, so it acts for the device owner. A sender
  /// may still lower its own authority.
  @override
  CommandAuthority get ingressAuthority => CommandAuthority.owner;

  final _eventController = StreamController<GatewayEvent>.broadcast();
  final _clients = <WebSocket>{};
  final _sessionClients = <String, WebSocket>{};
  final _sessionDeviceIds = <String, String>{};

  /// Home identity of this runtime, computed once when the listener starts.
  String? _homeId;
  final _sessionHardwareIds = <String, String>{};

  /// Phase 27 — per-socket device_id registry. When a socket sends a
  /// command, we record its device_id so that later platform_family
  /// broadcasts can stamp each socket's copy with the device_id it expects.
  /// Before the first command, the Agent hardware id is the local inventory
  /// identity. Explicit session identity remains authoritative.
  final _socketDeviceIds = <WebSocket, String>{};
  final _clientInstances = <WebSocket, String>{};
  final _clientOrigins = <WebSocket, AuthenticatedCommandOrigin>{};

  String get _localDeviceId {
    final hardwareId = getIt<AuthManager>().hardwareId;
    if (hardwareId == null || hardwareId.isEmpty) {
      throw StateError(
        'Local Gateway started before hardware identity was initialized.',
      );
    }
    return hardwareId;
  }

  final _voiceEngines = <VoiceEngine>[];

  /// The daemon's single dictation owner, shared with the hosted relay and the
  /// Device settings projection.
  DictationService get _dictationService => getIt<DictationService>();

  HttpServer? _server;
  StreamSubscription<void>? _authChangeSubscription;

  @override
  String get platformId => 'local_gateway';

  @override
  PlatformDescriptor get descriptor => const PlatformDescriptor.sanadClient(
    transport: PlatformTransport.local,
    platformInstanceId: 'local-daemon',
  );

  @override
  bool get shouldReceiveUserEcho => true;

  @override
  Stream<GatewayEvent> get eventStream => _eventController.stream;

  SanadProtocolBridge get _protocolBridge => getIt<SanadProtocolBridge>();
  final PlatformRuntimeBridge? _injectedPlatformRuntimeBridge;
  PlatformRuntimeBridge get _platformRuntimeBridge =>
      _injectedPlatformRuntimeBridge ??
      (getIt.isRegistered<PlatformRuntimeBridge>()
          ? getIt<PlatformRuntimeBridge>()
          : PlatformRuntimeBridge());
  Config get _config => getIt<Config>();
  bool get _e2eTestModeEnabled =>
      Platform.environment['SANAD_E2E_TEST_MODE']?.trim().toLowerCase() ==
      'true';

  bool _cloudRegistered() =>
      getIt.isRegistered<ServerSanadGatewayPlatform>() &&
      getIt<ServerSanadGatewayPlatform>().isCloudRegistered;

  /// HTTP control surface: `/auth/*`, `/health`, `/update`, `/logs`,
  /// `/restart`, `/shutdown`, `/stop`, `/authentication-exchange`, and
  /// `/capabilities`.
  late final LocalDaemonHttpControlRoutes _controlRoutes =
      LocalDaemonHttpControlRoutes(
        config: _config,
        platformId: platformId,
        logger: _logger,
        authManager: () => getIt<AuthManager>(),
        restartCoordinator: () => getIt<DaemonRestartCoordinator>(),
        cloudRegistered: _cloudRegistered,
        homeId: () => _homeId,
        writeJsonResponse: _writeJsonResponse,
        authCoupling: _injectedAuthCoupling,
      );

  /// Attachment and `view_image` streaming for the authenticated media routes.
  late final LocalMediaStreamHandler _mediaStreamHandler =
      LocalMediaStreamHandler(
        localDeviceId: () => _localDeviceId,
        attachmentStore: () => getIt<AttachmentStore>(),
        viewImageMediaHistoryLoader: viewImageMediaHistoryLoader,
        toolResultMediaStore: _toolResultMediaStore,
      );

  final ToolResultMediaStore? _injectedToolResultMediaStore;

  ToolResultMediaStore? get _toolResultMediaStore =>
      _injectedToolResultMediaStore ??
      (getIt.isRegistered<ToolResultMediaStore>()
          ? getIt<ToolResultMediaStore>()
          : null);

  LocalDaemonServerPlatform({
    LocalGatewaySecurity? security,
    ColocatedAuthCoupling? authCoupling,
    this.beforeUpgradeAuthentication,
    this.deliveryPresence,
    this.clientProfiles,
    this.viewImageMediaHistoryLoader,
    PlatformRuntimeBridge? platformRuntimeBridge,
    ToolResultMediaStore? toolResultMediaStore,
  }) : _security = security,
       _injectedAuthCoupling = authCoupling,
       _injectedPlatformRuntimeBridge = platformRuntimeBridge,
       _injectedToolResultMediaStore = toolResultMediaStore;

  @override
  Future<void> initialize() async {
    _authChangeSubscription ??= getIt<AuthManager>().changes.listen((_) {
      unawaited(_broadcastAuthenticationExchange());
    });

    final host = _config.localGatewayHost;
    final port = _config.localGatewayPort;

    // SEC-02 / INV-1: refuse any non-loopback bind. We log one warning
    // and rethrow so the daemon entry point can exit non-zero. We never
    // silently fall back to loopback.
    if (!LoopbackPolicy.isLoopbackHost(host)) {
      _logger.warning(
        'Refusing to bind local gateway to a non-loopback host. '
        'SEC-02 requires loopback-only.',
      );
      throw LocalGatewayBindViolation(host);
    }

    _security ??= LocalGatewaySecurity(
      config: LocalGatewaySecurityConfig(allowedPort: port),
      // Daemon process fallback: this runs inside the owning daemon before it
      // binds, which is the only place rotation is allowed.
      expectedToken: await LocalGatewayCredentials.loadOrCreateForDaemonStart(),
    );

    try {
      _server = await HttpServer.bind(host, port, shared: true);
    } on SocketException catch (e, stack) {
      _logger.severe(
        'Failed to bind local gateway on ${_config.localGatewayUrl}. '
        'Local platform disabled while other platforms continue.',
        e,
        stack,
      );
      rethrow;
    }

    _logger.info('Local daemon gateway listening');
    _homeId ??= sanadHomeIdentity(getSanadHome());
    // Publish the endpoint this Home's daemon owns. A Home-selected CLI call
    // resolves this record instead of probing the default port or a port
    // range, so it can never attach to another Home's runtime. A failure here
    // is severe, not cosmetic: every Home-selected call would then report a
    // missing record while the daemon is running, so the log must say why.
    try {
      await LocalGatewayEndpointRecord.write(host: host, port: _server!.port);
    } catch (error) {
      _logger.severe(
        'Could not publish the local gateway runtime record: $error. A '
        'Home-selected CLI call cannot discover this runtime until it is '
        'published; check the Home permissions and restart the Agent.',
      );
    }
    unawaited(_listen());
  }

  Future<void> _listen() async {
    final server = _server;
    if (server == null) {
      return;
    }

    await for (final request in server) {
      unawaited(_dispatchHttpRequest(request));
    }
  }

  Future<void> _dispatchHttpRequest(HttpRequest request) async {
    try {
      await _handleHttpRequest(request);
    } on Object catch (error, stackTrace) {
      _logger.warning(
        'Local daemon request failed for ${request.uri.path}.',
        error,
        stackTrace,
      );
      try {
        request.response.statusCode = HttpStatus.internalServerError;
        await request.response.close();
      } on Object {
        // The peer may already have disconnected.
      }
    }
  }

  Future<void> _handleHttpRequest(HttpRequest request) async {
    final isWebSocketUpgrade =
        request.uri.path == '/ws' &&
        WebSocketTransformer.isUpgradeRequest(request);
    final peerKey = request.connectionInfo?.remoteAddress.address ?? 'unknown';
    if (isWebSocketUpgrade && !_security!.tryReserveUpgrade(peerKey)) {
      await _writeAuthFailure(
        request.response,
        LocalGatewayAuthResult.budgetExhausted('preauth_handshake_budget'),
      );
      return;
    }
    if (isWebSocketUpgrade) {
      try {
        await beforeUpgradeAuthentication?.call();
      } on Object {
        _security!.releaseUpgrade(peerKey);
        rethrow;
      }
    }

    // SEC-02 / INV-2, INV-3: gate every HTTP request through the
    // LocalGatewaySecurity policy before any business logic runs.
    final gate = _security!.verifyHttp(
      headers: request.headers,
      remoteAddress: request.connectionInfo?.remoteAddress,
    );
    if (!gate.isOk) {
      if (isWebSocketUpgrade) {
        _security!.releaseUpgrade(peerKey);
      }
      await _writeAuthFailure(request.response, gate);
      return;
    }

    // The control routes and the media routes match disjoint paths, so neither
    // owner can shadow the other.
    if (await _controlRoutes.handle(request)) {
      return;
    }
    if (await _mediaStreamHandler.handle(request)) {
      return;
    }

    if (isWebSocketUpgrade) {
      try {
        final socket = await WebSocketTransformer.upgrade(request);
        final type = request.uri.queryParameters['type'];
        if (type == 'voice') {
          final sessionId =
              request.uri.queryParameters['session_id'] ?? 'default';
          final deviceId = request.uri.queryParameters['device_id'] ?? '';
          _acceptVoiceClient(socket, sessionId, deviceId);
        } else if (type == 'dictation') {
          _acceptDictationClient(socket);
        } else if (type == 'logs') {
          agentLogWebSockets.add(socket);
          socket.done.then((_) => agentLogWebSockets.remove(socket));
        } else {
          _acceptClient(socket);
        }
      } finally {
        // The budget protects only the unauthenticated HTTP upgrade
        // handshake. Authenticated socket lifetime is not pre-auth work.
        _security!.releaseUpgrade(peerKey);
      }
      return;
    }

    request.response.statusCode = HttpStatus.notFound;
    await request.response.close();
  }

  void _acceptClient(WebSocket socket) {
    _clients.add(socket);
    _socketDeviceIds[socket] = _localDeviceId;
    // Anonymous local probes (CLI status/history queries) are transport-only:
    // they stay FINE until a valid `client.hello` identifies a live Client.
    _logger.fine(
      '🔌 [client] Local client socket accepted. Active local clients: ${_clients.length}',
    );

    final welcomePayload = {
      'type': 'register_success',
      'platform_id': platformId,
      'url': _config.localGatewayUrl,
    };
    _logger.fine('⬆️ [client] Sending register_success to client');
    logFinePayload('⬆️ [client] Welcome payload:', welcomePayload);
    _sendToSocket(socket, welcomePayload);

    socket.listen(
      (data) async {
        await _handleClientMessage(socket, data);
      },
      onDone: () {
        final identifiedOrigin = _clientOrigins[socket];
        final wasIdentified = _clientInstances.containsKey(socket)
            || identifiedOrigin != null;
        _clients.remove(socket);
        _socketDeviceIds.remove(socket);
        // The instance registration belongs to this socket: release only this
        // connection's claim, so a reconnect or a second window holding the
        // same instance id keeps the locale and capability it announced.
        clientProfiles?.forget(
          _clientInstances.remove(socket),
          connectionKey: socket,
        );
        _clientOrigins.remove(socket);
        deliveryPresence?.removeLocalMember(socket);
        readAloud?.localClientLeft(socket);
        _platformRuntimeBridge.unregisterChannel(
          WebSocketSessionChannel(socket),
        );
        final closedSessionIds = <String>[];
        _sessionClients.removeWhere((sessionId, client) {
          final matches = identical(client, socket);
          if (matches) {
            closedSessionIds.add(sessionId);
          }
          return matches;
        });
        for (final sessionId in closedSessionIds) {
          _sessionDeviceIds.remove(sessionId);
          _sessionHardwareIds.remove(sessionId);
        }
        if (wasIdentified) {
          final tag = identifiedOrigin?.displayTag ?? 'client';
          _logger.info(
            '🔌 [$tag] Local client disconnected. Active local clients: ${_clients.length}',
          );
        } else {
          _logger.fine(
            '🔌 [client] Local client disconnected. Active local clients: ${_clients.length}',
          );
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        _logger.warning(
          '❌ [client] Local client error: $error',
          error,
          stackTrace,
        );
      },
      cancelOnError: true,
    );
  }

  Future<void> _handleClientMessage(WebSocket socket, dynamic data) async {
    final envelope = _decodeMessage(data);
    if (envelope == null) {
      _logger.warning('⬇️ [client] Ignoring malformed local client message.');
      return;
    }

    final type = envelope['type'] as String?;
    _logger.fine('⬇️ [client] Received message type: $type');
    if (type == 'client.hello') {
      final instanceId = envelope['client_instance_id']?.toString() ?? '';
      final valid =
          envelope['protocol'] == 'sanad.identity_presence' &&
          envelope['version'] == 1 &&
          RegExp(
            r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
            caseSensitive: false,
          ).hasMatch(instanceId);
      if (!valid) {
        _sendToSocket(socket, const {
          'type': 'client.hello_rejected',
          'code': 'INVALID_CLIENT_INSTANCE',
        });
        return;
      }
      // Display facts only: the locale notification copy is rendered in and
      // whether this instance can notify at all. Absent values keep the
      // documented fallback; they never grant or deny anything. The facts are
      // held per connection so one closing socket cannot erase a registration
      // another live socket still holds.
      final previousInstanceId = _clientInstances[socket];
      final wasIdentified = _clientInstances.containsKey(socket)
          || _clientOrigins.containsKey(socket);
      _clientInstances[socket] = instanceId;
      if (previousInstanceId != null && previousInstanceId != instanceId) {
        clientProfiles?.forget(previousInstanceId, connectionKey: socket);
      }
      clientProfiles?.registerFromHello(envelope, connectionKey: socket);
      _clientOrigins[socket] = AuthenticatedCommandOrigin.fromLocalHello(
        envelope,
      );
      deliveryPresence?.updateLocalMember(socket, clientInstanceId: instanceId);
      if (!wasIdentified) {
        final tag = _clientOrigins[socket]?.displayTag ?? 'client';
        _logger.info(
          '🔌 [$tag] Local client connected. Active local clients: ${_clients.length}',
        );
      }
      _sendToSocket(socket, const {
        'type': 'client.hello_ack',
        'protocol': 'sanad.identity_presence',
        'version': 1,
      });
      return;
    }
    if (type == 'authentication_exchange') {
      if (envelope.length != 1) {
        _logger.warning(
          'Ignoring authentication_exchange with unexpected fields.',
        );
        return;
      }
      // The notification carries no credentials and grants no state. The
      // owner-only shared document remains the sole authentication authority.
      await getIt<AuthManager>().reload(notifyIfChanged: true);
      return;
    }

    logFinePayload('⬇️ [client] Message payload:', envelope);
    _rememberSocketIdentity(socket, envelope);

    if (type == 'get_capabilities') {
      final capabilities = await loadSanadCapabilities();
      final capabilitiesPayload = {
        'type': 'capabilities',
        if (envelope['device_id'] != null) 'device_id': envelope['device_id'],
        if (envelope['hardware_id'] != null)
          'hardware_id': envelope['hardware_id'],
        'payload': capabilities.toJson(),
        if (envelope['request_id'] != null)
          'request_id': envelope['request_id'],
      };
      _logger.info('⬆️ [client] Sending capabilities to client');
      logFinePayload('⬆️ [client] Capabilities payload:', capabilitiesPayload);
      _sendToSocket(socket, capabilitiesPayload);
      return;
    }

    if (type == 'protocol_event') {
      final rawEvent = envelope['event'];
      final eventMap = toMap(rawEvent);
      if (eventMap.isEmpty) {
        return;
      }
      final canonicalEvent = CanonicalEvent.fromJson(eventMap);
      if (_e2eTestModeEnabled &&
          await handleLocalE2eFixtureProtocolEvent(canonicalEvent)) {
        return;
      }
      await handleIncomingProtocolEvent(
        event: canonicalEvent,
        runtimeBridge: _platformRuntimeBridge,
        onResponse: (responseEnvelope) =>
            _sendAgentEventToSocket(socket, responseEnvelope),
        envelope: eventMap,
        authenticatedOrigin: _clientOrigins[socket],
      );
      return;
    }

    final commandEnvelope =
        type == 'execute_command' || envelope.containsKey('command')
        ? envelope
        : null;
    if (commandEnvelope == null) {
      return;
    }

    final payload = toMap(commandEnvelope['payload']);
    final sessionId = payload['session_id'] as String?;
    final deviceId = commandEnvelope['device_id'] as String?;
    final hardwareId = commandEnvelope['hardware_id'] as String?;
    if (sessionId != null) {
      _sessionClients[sessionId] = socket;
      if (deviceId != null && deviceId.isNotEmpty) {
        _sessionDeviceIds[sessionId] = deviceId;
      }
      if (hardwareId != null && hardwareId.isNotEmpty) {
        _sessionHardwareIds[sessionId] = hardwareId;
      }
      _platformRuntimeBridge.registerSessionClient(
        sessionId,
        WebSocketSessionChannel(socket, deviceId: deviceId),
        deviceId: deviceId,
      );
      _platformRuntimeBridge.registerSessionHandlers(
        sessionId,
        responseEmitter: (response) => sendResponse(response),
        channelScopedEmitter: true,
      );
    }

    final handled = await handleIncomingCommand(
      envelope: commandEnvelope,
      runtimeBridge: _platformRuntimeBridge,
      onResponse: (responseEnvelope) => _sendAgentEventToSocket(
        socket,
        _withCommandIdentity(responseEnvelope, commandEnvelope),
      ),
      authenticatedOrigin: _clientOrigins[socket],
      localClient: socket,
    );
    if (handled) {
      return;
    }

    final commandName = commandEnvelope['command'] ?? 'unknown';
    // The local envelope has no authenticated origin block, so the instance id
    // bound by this socket's `client.hello` travels with the command. It is
    // routing identity for notification targeting, never an authority: a
    // client-supplied `origin_client` or `client_instance_id` is dropped before
    // translation, so only the hello-bound id can name this connection.
    final clientInstanceId = _clientInstances[socket];
    final routedEnvelope = Map<String, dynamic>.from(commandEnvelope)
      ..remove('origin_client')
      ..remove('client_instance_id');
    if (clientInstanceId != null) {
      routedEnvelope['client_instance_id'] = clientInstanceId;
    }
    final gatewayEvent = _protocolBridge.translateCommand(
      routedEnvelope,
      platformId,
    );
    if (gatewayEvent == null) {
      _logger.warning('Unknown or unhandled command: $commandName');
      return;
    }
    final resolvedSessionId = gatewayEvent.sessionId;

    _sessionClients[resolvedSessionId] = socket;
    if (deviceId != null && deviceId.isNotEmpty) {
      _sessionDeviceIds[resolvedSessionId] = deviceId;
    }
    if (hardwareId != null && hardwareId.isNotEmpty) {
      _sessionHardwareIds[resolvedSessionId] = hardwareId;
    }
    _platformRuntimeBridge.registerSessionClient(
      resolvedSessionId,
      WebSocketSessionChannel(socket, deviceId: deviceId),
      deviceId: deviceId,
    );
    _platformRuntimeBridge.registerSessionHandlers(
      resolvedSessionId,
      responseEmitter: (response) => sendResponse(response),
      channelScopedEmitter: true,
    );

    _eventController.add(gatewayEvent);
  }

  Map<String, dynamic>? _decodeMessage(dynamic data) {
    try {
      if (data is String) {
        final decoded = jsonDecode(data);
        if (decoded is Map<String, dynamic>) {
          return decoded;
        }
        if (decoded is Map) {
          return Map<String, dynamic>.from(decoded);
        }
      } else if (data is List<int>) {
        return _decodeMessage(utf8.decode(data));
      } else if (data is Map<String, dynamic>) {
        return data;
      } else if (data is Map) {
        return Map<String, dynamic>.from(data);
      }
    } catch (e) {
      _logger.warning('Failed to decode local client message: $e');
    }
    return null;
  }

  bool _isFineResponseEvent(String eventType) =>
      eventType == 'thought_stream' ||
      eventType == 'reasoning_stream' ||
      eventType == CanonicalEventTypes.readAloudAudio ||
      eventType == CanonicalEventTypes.sessionStatus ||
      eventType == CanonicalEventTypes.sessionHistory;

  Future<void> _sendAgentEventToSocket(
    WebSocket socket,
    Map<String, dynamic> envelope,
  ) async {
    final payload = {
      'message_type': envelope['type'],
      ..._withSocketIdentity(envelope, socket),
      'type': 'device_event',
    };
    final eventType = payload['event'] ?? payload['type'] ?? 'unknown';
    final clientTag = _clientOrigins[socket]?.displayTag ?? 'client';
    if (_isFineResponseEvent(eventType)) {
      _logger.fine('⬆️ [$clientTag] Sending device_event: $eventType');
    } else {
      _logger.info('⬆️ [$clientTag] Sending device_event: $eventType');
    }
    logFinePayload('⬆️ [$clientTag] Device event payload:', payload);
    await _sendToSocket(socket, payload);
  }

  Future<void> _sendToSocket(
    WebSocket socket,
    Map<String, dynamic> data,
  ) async {
    socket.add(jsonEncode(data));
  }

  Future<void> _broadcastAuthenticationExchange() async {
    const event = <String, dynamic>{'type': 'authentication_exchange'};
    for (final client in _clients.toList(growable: false)) {
      try {
        await _sendToSocket(client, event);
      } on Object {
        // Socket lifecycle cleanup owns disconnected clients.
      }
    }
  }

  Future<void> _writeJsonResponse(
    HttpResponse response,
    Map<String, dynamic> data, {
    int statusCode = HttpStatus.ok,
  }) async {
    response.statusCode = statusCode;
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(data));
    await response.close();
  }

  Future<void> _writeAuthFailure(
    HttpResponse response,
    LocalGatewayAuthResult result,
  ) async {
    switch (result.outcome) {
      case LocalGatewayAuthOutcome.missingCredential:
        response.statusCode = HttpStatus.unauthorized;
        response.headers.set('WWW-Authenticate', 'Sanad realm="local-gateway"');
        await _writeJsonResponse(response, {
          'status': 'unauthorized',
          'reason': 'missing_credential',
        }, statusCode: HttpStatus.unauthorized);
        return;
      case LocalGatewayAuthOutcome.invalidCredential:
        await _writeJsonResponse(response, {
          'status': 'unauthorized',
          'reason': 'invalid_credential',
        }, statusCode: HttpStatus.unauthorized);
        return;
      case LocalGatewayAuthOutcome.peerRejected:
        await _writeJsonResponse(response, {
          'status': 'forbidden',
          'reason': 'peer_not_loopback',
        }, statusCode: HttpStatus.forbidden);
        return;
      case LocalGatewayAuthOutcome.hostRejected:
        await _writeJsonResponse(response, {
          'status': 'forbidden',
          'reason': 'host_not_allowed',
        }, statusCode: HttpStatus.forbidden);
        return;
      case LocalGatewayAuthOutcome.originRejected:
        await _writeJsonResponse(response, {
          'status': 'forbidden',
          'reason': 'origin_not_allowed',
        }, statusCode: HttpStatus.forbidden);
        return;
      case LocalGatewayAuthOutcome.budgetExhausted:
        response.statusCode = HttpStatus.tooManyRequests;
        response.headers.set('Retry-After', '30');
        await _writeJsonResponse(response, {
          'status': 'rate_limited',
          'reason': 'preauth_budget',
        }, statusCode: HttpStatus.tooManyRequests);
        return;
      case LocalGatewayAuthOutcome.ok:
        await _writeJsonResponse(response, {'status': 'ok'});
        return;
    }
  }

  @override
  Future<void> sendResponse(GatewayResponse response) async {
    deliveryPresence?.recordLocalEvent();
    final canonicalEnvelope = _protocolBridge.buildAgentEventEnvelope(
      _protocolBridge.translateResponse(response),
    );
    final deviceId = _sessionDeviceIds[response.sessionId];
    final hardwareId = _sessionHardwareIds[response.sessionId];
    final envelope = {
      'message_type': canonicalEnvelope['type'],
      ..._withDeviceIdentity(
        canonicalEnvelope,
        deviceId: deviceId,
        hardwareId: hardwareId,
      ),
      'type': 'device_event',
    };

    final eventType =
        envelope['event'] ?? envelope['message_type'] ?? 'unknown';
    // Phase 27 — delivery-aware local routing. The runtime sets the scope;
    // the platform resolves it to concrete sockets.
    final delivery = response.delivery;
    final originSocket = delivery.scope == DeliveryScope.origin
        ? _sessionClients[response.sessionId]
        : null;
    final clientTag = switch (delivery.scope) {
      DeliveryScope.origin =>
        originSocket == null
            ? 'client'
            : (_clientOrigins[originSocket]?.displayTag ?? 'client'),
      DeliveryScope.platformFamily || DeliveryScope.hardware => 'clients',
      DeliveryScope.device => 'client',
    };
    if (_isFineResponseEvent(eventType)) {
      _logger.fine('⬆️ [$clientTag] Sending device_event response: $eventType');
    } else {
      _logger.info('⬆️ [$clientTag] Sending device_event response: $eventType');
    }
    logFinePayload('⬆️ [$clientTag] Response payload:', envelope);
    switch (delivery.scope) {
      case DeliveryScope.origin:
        final targetSocket = _sessionClients[response.sessionId];
        if (targetSocket != null) {
          await _sendToSocket(
            targetSocket,
            _withSocketIdentity(
              envelope,
              targetSocket,
              preserveEnvelopeDeviceId: deviceId?.isNotEmpty == true,
            ),
          );
        } else {
          _logger.warning(
            '⬆️ [client] origin delivery for session ${response.sessionId} '
            'has no bound socket (fail closed).',
          );
        }
      case DeliveryScope.platformFamily:
        // Fan out locally first. Only successful sends may be excluded later
        // from this event's Cloud copy.
        final sessionClient = _sessionClients[response.sessionId];
        final deliveredInstances = <String>{};
        for (final client in _clients.toList()) {
          try {
            final isSessionClient = identical(client, sessionClient);
            await _sendToSocket(
              client,
              _withSocketIdentity(
                envelope,
                client,
                preserveEnvelopeDeviceId:
                    isSessionClient && deviceId?.isNotEmpty == true,
              ),
            );
            final instanceId = _clientInstances[client];
            if (instanceId != null) deliveredInstances.add(instanceId);
          } on Object {
            // Cloud remains eligible when a Local write does not complete.
          }
        }
        deliveryPresence?.recordLocalDelivery(
          response.eventId,
          deliveredInstances,
        );
      case DeliveryScope.hardware:
        final target = delivery.targetHardwareId;
        final matched = <WebSocket>{};
        for (final entry in _sessionHardwareIds.entries) {
          if (entry.value == target) {
            final socket = _sessionClients[entry.key];
            if (socket != null) matched.add(socket);
          }
        }
        if (matched.isEmpty) {
          _logger.warning(
            '⬆️ [client] hardware delivery target=$target reached 0 sockets '
            '(fail closed).',
          );
        }
        for (final socket in matched) {
          await _sendToSocket(
            socket,
            _withSocketIdentity(
              envelope,
              socket,
              preserveEnvelopeDeviceId: deviceId?.isNotEmpty == true,
            ),
          );
        }
      case DeliveryScope.device:
        // App → daemon direction: not applicable on the local server platform
        // (this IS the daemon). No-op.
        _logger.fine(
          '⬆️ [client] device scope ignored on local daemon server.',
        );
    }
  }

  void _acceptDictationClient(WebSocket socket) {
    // Local dictation: microphone PCM in, transcript events out. Recognition
    // runs in this daemon, on an isolate, never in the client.
    _logger.info('🎙️ [dictation] dictation client connected on this device');
    unawaited(
      _dictationService.handleSocket(socket).catchError((Object error) {
        _logger.warning('dictation socket failed: $error');
      }),
    );
  }

  void _acceptVoiceClient(WebSocket socket, String sessionId, String deviceId) {
    _logger.info(
      '🔌 [client] Local voice client connected for session: $sessionId',
    );
    final channel = LocalWebSocketTransportChannel(socket);
    final provider = GeminiRealtimeVoiceProvider();
    final engine = VoiceEngine(
      channel: channel,
      provider: provider,
      sessionId: sessionId,
    );
    _voiceEngines.add(engine);

    unawaited(
      engine
          .start({'session_id': sessionId, 'device_id': deviceId})
          .catchError((Object err) {
            _logger.severe('Failed to start VoiceEngine: $err');
          })
          .whenComplete(() {
            _voiceEngines.remove(engine);
          }),
    );
  }

  @override
  Future<void> dispose() async {
    await _authChangeSubscription?.cancel();
    _authChangeSubscription = null;
    await _eventController.close();
    for (final client in _clients.toList()) {
      await client.close();
    }
    _clients.clear();
    _sessionClients.clear();
    _sessionDeviceIds.clear();
    _sessionHardwareIds.clear();
    _socketDeviceIds.clear();
    for (final engine in _voiceEngines.toList()) {
      await engine.close();
    }
    _voiceEngines.clear();
    final boundPort = _server?.port;
    await _server?.close(force: true);
    if (boundPort != null) {
      await LocalGatewayEndpointRecord.removeIfOwned(port: boundPort);
    }
  }

  Map<String, dynamic> _withCommandIdentity(
    Map<String, dynamic> envelope,
    Map<String, dynamic> commandEnvelope,
  ) {
    return _withDeviceIdentity(
      envelope,
      deviceId: commandEnvelope['device_id'] as String?,
      hardwareId: commandEnvelope['hardware_id'] as String?,
    );
  }

  void _rememberSocketIdentity(
    WebSocket socket,
    Map<String, dynamic> envelope,
  ) {
    final deviceId = envelope['device_id'] as String?;
    if (deviceId != null && deviceId.isNotEmpty) {
      _socketDeviceIds[socket] = deviceId;
    }
  }

  Map<String, dynamic> _withSocketIdentity(
    Map<String, dynamic> envelope,
    WebSocket socket, {
    bool preserveEnvelopeDeviceId = false,
  }) {
    final envelopeDeviceId = envelope['device_id'] as String?;
    final deviceId =
        preserveEnvelopeDeviceId && envelopeDeviceId?.isNotEmpty == true
        ? envelopeDeviceId
        : (_socketDeviceIds[socket] ?? _localDeviceId);
    return _withDeviceIdentity(envelope, deviceId: deviceId);
  }

  Map<String, dynamic> _withDeviceIdentity(
    Map<String, dynamic> envelope, {
    String? deviceId,
    String? hardwareId,
  }) {
    final next = Map<String, dynamic>.from(envelope);
    if (deviceId != null && deviceId.isNotEmpty) {
      next['device_id'] = deviceId;
    }
    if (hardwareId != null && hardwareId.isNotEmpty) {
      next['hardware_id'] = hardwareId;
    }
    return next;
  }
}
