import 'dart:async';

import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/data/daemon/local_daemon_controller.dart';
import 'package:sanad_client/features/devices/data/daemon/standalone_daemon_controller.dart';
import 'package:sanad_client/infrastructure/socket/event_deduplicator.dart';
import 'package:sanad_client/infrastructure/socket/sanad_socket_service.dart';
import 'package:sanad_client/utils/app_platform.dart';

enum ConnectionScope { cloud, local }

class ResolvedAgentEndpoint {
  final DeviceConfig agent;
  final ConnectionScope scope;
  final SanadSocketService socketService;
  final bool isLocalReachable;

  const ResolvedAgentEndpoint({
    required this.agent,
    required this.scope,
    required this.socketService,
    required this.isLocalReachable,
  });

  String get protocolDeviceId => switch (scope) {
    ConnectionScope.local => agent.hardwareId ?? agent.id,
    ConnectionScope.cloud => agent.accountDeviceId ?? agent.id,
  };
}

class DeviceConnectionCoordinator {
  final SanadSocketService _cloudSocketService;
  final SanadSocketService _localSocketService;
  final String _currentDeviceId;
  final LocalDaemonController _serviceManager;
  final String expectedVersion;

  /// Phase 27 — shared cross-transport event deduplicator. Both socket
  /// services consult this instance so a same-device client never applies
  /// the same canonical event twice when local and cloud deliver it.
  final EventDeduplicator _eventDeduplicator = EventDeduplicator();

  final _changesController = StreamController<void>.broadcast();
  Stream<void> get changes => _changesController.stream;

  StreamSubscription? _cloudLifecycleSubscription;
  StreamSubscription? _localLifecycleSubscription;
  SocketLifecycleState _lastCloudLifecycle = SocketLifecycleState.disconnected;
  SocketLifecycleState _lastLocalLifecycle = SocketLifecycleState.disconnected;
  int _cloudTransportGeneration = 0;
  int _localTransportGeneration = 0;
  bool _isDisposed = false;
  Future<void>? _localConnectionFuture;
  Future<bool>? _localDaemonCheck;
  AgentLifecycleResult? _localAgentLifecycle;
  bool _isUpdatingLocalAgent = false;
  bool _localDaemonCheckForced = false;
  final Set<String> _cloudInterestDeviceIds = {};
  String? _lastPublishedCloudInterestSignature;

  DeviceConnectionCoordinator({
    required SanadSocketService cloudSocketService,
    required SanadSocketService localSocketService,
    required String currentDeviceId,
    LocalDaemonController? daemonController,
    this.expectedVersion = '1.0.0',
  }) : _cloudSocketService = cloudSocketService,
       _localSocketService = localSocketService,
       _currentDeviceId = currentDeviceId,
       _serviceManager = daemonController ?? const StandaloneDaemonController() {
    _lastCloudLifecycle = _cloudSocketService.lifecycleState;
    _lastLocalLifecycle = _localSocketService.lifecycleState;
    _cloudLifecycleSubscription = _cloudSocketService.lifecycleStateStream.listen((state) {
      _noteLifecycleChange(cloud: true, state: state);
      if (state == SocketLifecycleState.ready) {
        _lastPublishedCloudInterestSignature = null;
        _publishCloudInterests();
      }
      _emitChange();
    });
    _localLifecycleSubscription = _localSocketService.lifecycleStateStream.listen((state) {
      _noteLifecycleChange(cloud: false, state: state);
      _emitChange();
    });
    // Phase 27 — share one deduplicator across both transports.
    _cloudSocketService.eventDeduplicator = _eventDeduplicator;
    _localSocketService.eventDeduplicator = _eventDeduplicator;
  }

  void _noteLifecycleChange({required bool cloud, required SocketLifecycleState state}) {
    final previous = cloud ? _lastCloudLifecycle : _lastLocalLifecycle;
    if (previous == state) return;
    if (state == SocketLifecycleState.ready || previous == SocketLifecycleState.ready) {
      if (cloud) {
        _cloudTransportGeneration++;
      } else {
        _localTransportGeneration++;
      }
    }
    if (cloud) {
      _lastCloudLifecycle = state;
    } else {
      _lastLocalLifecycle = state;
    }
  }

  /// Authoritative epoch of the socket transport currently resolved for
  /// [endpoint]. A later request on a different epoch must not join a flight
  /// bound to the retired transport, and a late reply from it cannot own fresh
  /// state.
  int transportGenerationFor(ResolvedAgentEndpoint endpoint) =>
      endpoint.scope == ConnectionScope.local ? _localTransportGeneration : _cloudTransportGeneration;

  SanadSocketService get cloudSocketService => _cloudSocketService;
  SanadSocketService get localSocketService => _localSocketService;
  LocalDaemonController get serviceManager => _serviceManager;
  String get currentDeviceId => _currentDeviceId;
  List<Stream<Map<String, dynamic>>> get eventStreams => [
    _cloudSocketService.events,
    _localSocketService.events,
  ];

  /// Phase 27 — clears the cross-transport dedupe state. Call on full logout
  /// only, NOT on a transport switch for the same device.
  void clearEventDeduplicationState() => _eventDeduplicator.clear();

  void _emitChange() {
    if (!_isDisposed && !_changesController.isClosed) {
      _changesController.add(null);
    }
  }

  /// The most recent local agent lifecycle result, for Settings and notices.
  AgentLifecycleResult? get localAgentLifecycle => _localAgentLifecycle;

  /// The target version while a pairing update is in flight, else `null`.
  ///
  /// Startup surfaces (the splash) name this version instead of reporting a
  /// generic gateway check for the whole pairing window.
  String? get updatingLocalAgentTargetVersion {
    final version = expectedVersion.trim();
    return _isUpdatingLocalAgent && version.isNotEmpty ? version : null;
  }

  bool get isUpdatingLocalAgent => _isUpdatingLocalAgent;

  Future<bool> _pairLocalAgent() async {
    var updateBegan = false;
    try {
      final result = await _serviceManager.updateDaemon(
        targetVersion: expectedVersion,
        onUpdateStarted: () {
          updateBegan = true;
          _isUpdatingLocalAgent = true;
          _emitChange();
        },
      );
      // Name the version the old agent is still running so callers can tell
      // a usable old agent from no agent at all. The probe is the
      // controller's own bounded health read.
      String? runningVersion = result.agentVersion;
      if (!result.isSuccess && runningVersion == null) {
        try {
          runningVersion = await _serviceManager.getDaemonVersion();
        } catch (_) {}
      }
      // An auth refusal means the update request was rejected before any
      // update began, even when the controller signalled its attempt.
      final attempted = updateBegan && result.status != AgentLifecycleStatus.authFailed;
      _localAgentLifecycle = attempted != result.updateAttempted || runningVersion != result.agentVersion
          ? AgentLifecycleResult(
              result.status,
              message: result.message,
              agentVersion: runningVersion,
              updateAttempted: attempted,
            )
          : result;
      return result.isSuccess;
    } finally {
      _isUpdatingLocalAgent = false;
      _emitChange();
    }
  }

  /// Ensures the local agent runs at [expectedVersion] when allowed.
  ///
  /// Concurrent callers share one attempt so two bootstrap paths never update
  /// or install the same executable at once. A forced caller that joined an
  /// unforced attempt which failed retries once with force.
  Future<bool> checkAndStartLocalDaemon({bool force = false}) async {
    if (!AppPlatform.isDesktop) return false;

    final inFlight = _localDaemonCheck;
    if (inFlight != null) {
      final inFlightForced = _localDaemonCheckForced;
      final result = await inFlight;
      if (result || inFlightForced || !force) return result;
      return checkAndStartLocalDaemon(force: true);
    }

    final attempt = _checkAndStartLocalDaemon(force: force);
    _localDaemonCheck = attempt;
    _localDaemonCheckForced = force;
    try {
      return await attempt;
    } finally {
      if (identical(_localDaemonCheck, attempt)) _localDaemonCheck = null;
    }
  }

  Future<bool> _checkAndStartLocalDaemon({required bool force}) async {
    if (await _serviceManager.isDaemonRunning()) {
      return _pairLocalAgent();
    }

    if (!_serviceManager.shouldAutoStart && !force) return false;

    if (_serviceManager.ownsStoppedAgentLifecycle) {
      // The controller validates, replaces, registers, and starts the stopped
      // agent itself, so an incompatible binary is never started first.
      return _pairLocalAgent();
    }

    if (!_serviceManager.isServiceInstalled()) return false;
    final started = await _serviceManager.startDaemon();
    if (!started) return false;
    for (var attempt = 0; attempt < 8; attempt++) {
      if (await _serviceManager.isDaemonRunning()) {
        return _pairLocalAgent();
      }
      await Future<void>.delayed(Duration(milliseconds: 300 + attempt * 250));
    }
    return false;
  }

  Future<void> ensureLocalConnection() async {
    if (!AppPlatform.isDesktop || _localSocketService.isConnected) return;
    final inFlight = _localConnectionFuture;
    if (inFlight != null) return inFlight;

    final attempt = _connectLocal();
    _localConnectionFuture = attempt;
    try {
      await attempt;
    } finally {
      _localConnectionFuture = null;
      _emitChange();
    }
  }

  Future<void> _connectLocal() async {
    await checkAndStartLocalDaemon();
    await _reconnectLocalSocket();
  }

  /// Reconnects the local socket only — never pairs or updates the agent.
  ///
  /// Callers that just ran [checkAndStartLocalDaemon] (the failed-update
  /// retry) use this so one action cannot start a second sequential update
  /// through [ensureLocalConnection].
  Future<void> reconnectLocalSocket() async {
    if (!AppPlatform.isDesktop || _localSocketService.isConnected) return;
    final inFlight = _localConnectionFuture;
    if (inFlight != null) return inFlight;
    final attempt = _reconnectLocalSocket();
    _localConnectionFuture = attempt;
    try {
      await attempt;
    } finally {
      if (identical(_localConnectionFuture, attempt)) _localConnectionFuture = null;
      _emitChange();
    }
  }

  Future<void> _reconnectLocalSocket() async {
    try {
      await _localSocketService.connect();
    } catch (_) {
      // A later call starts a fresh attempt; failed futures are never retained.
    }
  }

  ResolvedAgentEndpoint resolve(DeviceConfig agent) {
    final localReachable = isLocalReachable(agent);
    final scope = localReachable ? ConnectionScope.local : ConnectionScope.cloud;
    return ResolvedAgentEndpoint(
      agent: agent,
      scope: scope,
      socketService: localReachable ? _localSocketService : _cloudSocketService,
      isLocalReachable: localReachable,
    );
  }

  Future<ResolvedAgentEndpoint> ensureConnectedEndpointForAgent(
    DeviceConfig agent,
  ) async {
    await synchronizeDeliveryPresence(agent);
    await ensureLocalConnection();
    var endpoint = resolve(agent);
    if (!endpoint.socketService.isConnected) {
      try {
        await endpoint.socketService.connect();
      } catch (_) {}
      endpoint = resolve(agent);
    }
    return endpoint;
  }

  Future<void> synchronizeDeliveryPresence(DeviceConfig agent) async {
    await _synchronizeDeliveryPresence(agent);
  }

  /// Replaces the Gateway interest set with every account device currently in
  /// the authoritative inventory. Per-device route synchronization may add an
  /// entry before inventory hydration, but it must never remove other devices.
  void synchronizeCloudInterests(Iterable<DeviceConfig> devices) {
    final deviceList = devices.toList(growable: false);
    _cloudInterestDeviceIds
      ..clear()
      ..addAll(
        deviceList.map((device) => device.accountDeviceId).whereType<String>().where((deviceId) => deviceId.isNotEmpty),
      );

    if (_cloudSocketService.isConnected) {
      _publishCloudInterests();
    }
  }

  void _publishCloudInterests() {
    final deviceIds = _cloudInterestDeviceIds.toList()..sort();
    final signature = deviceIds.join('\u0000');
    if (deviceIds.isEmpty && _lastPublishedCloudInterestSignature == null) return;
    if (_lastPublishedCloudInterestSignature == signature) return;
    _cloudSocketService.emit('delivery_presence_interest', {
      'device_ids': deviceIds,
    });
    _lastPublishedCloudInterestSignature = signature;
  }

  Future<void> _synchronizeDeliveryPresence(DeviceConfig agent) async {
    final deviceId = agent.accountDeviceId;
    if (deviceId == null || deviceId.isEmpty) return;

    _cloudInterestDeviceIds.add(deviceId);
    if (_cloudSocketService.isConnected) {
      _publishCloudInterests();
    }
  }

  Future<SanadSocketService?> ensureConnectedLocalRuntimeSocket() async {
    if (_localSocketService.isConnected) {
      return _localSocketService;
    }
    await ensureLocalConnection();
    if (!_localSocketService.isConnected) {
      try {
        await _localSocketService.connect();
      } catch (_) {}
    }
    if (!_localSocketService.isConnected) {
      return null;
    }
    return _localSocketService;
  }

  bool isLocalReachable(DeviceConfig agent) {
    if (!AppPlatform.isDesktop) {
      return false;
    }

    final sameDevice = agent.hardwareId != null && agent.hardwareId == _currentDeviceId;
    return sameDevice && _localSocketService.isConnected;
  }

  bool isLocalCandidate(DeviceConfig agent) {
    final sameDevice = agent.hardwareId != null && agent.hardwareId == _currentDeviceId;
    return AppPlatform.isDesktop && sameDevice;
  }

  bool isTransitioningToLocal(DeviceConfig agent) {
    if (!isLocalCandidate(agent)) return false;
    final state = _localSocketService.lifecycleState;
    return state == SocketLifecycleState.connecting || state == SocketLifecycleState.authenticating;
  }

  bool isTransportReadyForAgent(DeviceConfig agent) {
    final endpoint = resolve(agent);
    if (endpoint.scope == ConnectionScope.cloud && isTransitioningToLocal(agent)) {
      return false;
    }
    return endpoint.socketService.isConnected;
  }

  DeviceConfig decorateAgent(DeviceConfig agent) {
    final endpoint = resolve(agent);
    final metadata = <String, dynamic>{
      ...?agent.metadata,
      'is_local_reachable': endpoint.isLocalReachable,
      'preferred_connection_scope': endpoint.scope.name,
      'is_local_candidate': isLocalCandidate(agent),
    };
    return agent.copyWith(
      metadata: metadata,
      isOnline: agent.isOnline || endpoint.isLocalReachable,
    );
  }

  void dispose() {
    _isDisposed = true;
    _cloudInterestDeviceIds.clear();
    final cloudSubscription = _cloudLifecycleSubscription;
    if (cloudSubscription != null) {
      unawaited(cloudSubscription.cancel());
    }
    final subscription = _localLifecycleSubscription;
    if (subscription != null) {
      unawaited(subscription.cancel());
    }
    unawaited(_changesController.close());
  }
}
