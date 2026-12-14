import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/conversation_resource_state.dart';
import 'package:sanad_client/features/conversations/domain/models/device_conversation_cache_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/device_conversation_context.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/recent_conversation.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/session_query.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/features/conversations/domain/utils/session_recency.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';

import 'recent_conversations_state.dart';

/// Owner of the merged recent-conversation projection.
///
/// Cache first, then one device-scoped `get_sessions` query per online device.
/// The device query is a refresh of what is already visible, never a
/// precondition for painting: an offline device contributes its cached
/// conversations, and one failing device never drops the others.
///
/// A monotonic generation rejects a late answer from an older open, so a fast
/// re-open can never overwrite the newer list.
///
/// The store, not a device answer, is what the projection cannot do without:
/// the cubit subscribes to the cache snapshot stream and re-projects on every
/// change, so conversations the sidebar loaded while the window was closed are
/// rows here too. A session that reached the store is therefore never invisible
/// to the window, even when the last device query answered from a stale client
/// cache or the device registry is momentarily empty.
class RecentConversationsCubit extends Cubit<RecentConversationsState> {
  /// Rows shown by the cross-device window and the sidebar flat view.
  static const int defaultLimit = 20;

  /// Conversations requested from each online device when the window opens.
  static const int perDeviceLimit = 10;

  final ConversationRepository _repository;
  final ConversationCacheRepository _cacheRepository;
  final DeviceCubit _deviceCubit;

  StreamSubscription<DeviceState>? _deviceSubscription;
  StreamSubscription<DeviceConversationCacheSnapshot>? _cacheSubscription;
  final Map<String, List<Session>> _freshByDevice = {};
  final Map<String, Future<void>> _inFlight = {};
  final Map<String, DeviceConfig> _devices = {};

  /// The last config seen for every device id.
  ///
  /// A device registry state that carries no agents (`DeviceLoading`, a
  /// reconnect window, a zero-device frame) must not blank rows the store still
  /// holds: the owning device of a cached session is remembered here until both
  /// the registry and the store have forgotten it.
  final Map<String, DeviceConfig> _knownDevices = {};
  int _generation = 0;
  bool _closed = false;

  RecentConversationsCubit({
    required ConversationRepository repository,
    required ConversationCacheRepository cacheRepository,
    required DeviceCubit deviceCubit,
    int limit = defaultLimit,
  }) : _repository = repository,
       _cacheRepository = cacheRepository,
       _deviceCubit = deviceCubit,
       super(RecentConversationsState(limit: limit)) {
    _devices.addAll(_devicesFrom(_deviceCubit.state));
    _knownDevices.addAll(_devices);
    _deviceSubscription = _deviceCubit.stream.listen(_onDevicesChanged);
    _cacheSubscription = _cacheRepository.snapshotStream.listen(_onCacheChanged);
    _publish();
  }

  // ---------------------------------------------------------------------------
  // Intents
  // ---------------------------------------------------------------------------

  /// Paint from cache, then refresh every online device with [limit] rows each.
  ///
  /// This is the cross-device window's open intent. When the projection is
  /// empty or a device failed last time, the refresh is authoritative rather
  /// than a read of the client's session-query cache: that cache can hold the
  /// empty answer that produced this state, and re-asking it is how the window
  /// stays empty with no request in the device log.
  Future<void> refreshAll({int limit = perDeviceLimit}) async {
    final generation = ++_generation;
    _publish();
    final online = _devices.values
        .where((device) => device.isOnline)
        .toList(growable: false);
    final force = state.items.isEmpty || _anyDeviceFailed;
    await Future.wait([
      for (final device in online)
        _refreshDevice(device, limit: limit, generation: generation, force: force),
    ]);
  }

  /// Refresh one device for the sidebar flat view.
  Future<void> refreshDevice(
    DeviceConfig device, {
    int limit = defaultLimit,
  }) async {
    final generation = ++_generation;
    _devices[device.id] = device;
    _publish();
    if (!device.isOnline) {
      _setDeviceState(device.id, ConversationResourceState.staleError);
      return;
    }
    await _refreshDevice(device, limit: limit, generation: generation);
  }

  // ---------------------------------------------------------------------------
  // Internals
  // ---------------------------------------------------------------------------

  Future<void> _refreshDevice(
    DeviceConfig device, {
    required int limit,
    required int generation,
    bool force = false,
  }) async {
    // Keyed by generation: a newer open supersedes an older in-flight request
    // instead of joining it, so the newer list is never blocked behind a slow
    // answer that will be discarded anyway.
    final key = '${device.id}:$limit:$generation';
    final existing = _inFlight[key];
    if (existing != null) return existing;

    _setDeviceState(device.id, ConversationResourceState.loading);
    final future = _runRefresh(
      device,
      limit: limit,
      generation: generation,
      force: force,
    );
    _inFlight[key] = future;
    return future.whenComplete(() {
      if (identical(_inFlight[key], future)) unawaited(_inFlight.remove(key));
    });
  }

  Future<void> _runRefresh(
    DeviceConfig device, {
    required int limit,
    required int generation,
    required bool force,
  }) async {
    try {
      final query = SessionQueryRequest(limit: limit);
      // `refreshSessions` is the repository's authoritative read: it bypasses
      // the transport's session-query cache instead of replaying its answer.
      final result = force
          ? await _repository.refreshSessions(device, query: query)
          : await _repository.getSessions(device, query: query);
      if (_closed || generation != _generation) return;
      _freshByDevice[device.id] = mergeSessionsByRecency([
        ...result.sessions,
        ...?_freshByDevice[device.id],
      ]).take(limit).toList(growable: false);
      _setDeviceState(device.id, ConversationResourceState.ready);
      _publish();
    } catch (_) {
      if (_closed || generation != _generation) return;
      _setDeviceState(device.id, ConversationResourceState.staleError);
    }
  }

  /// A store change invalidates the projection, never the device list.
  ///
  /// Sessions the sidebar loaded, canonical events that arrived while the
  /// window was closed, and the persisted snapshot restoring at startup all
  /// reach the projection through here.
  void _onCacheChanged(DeviceConversationCacheSnapshot snapshot) {
    if (_closed) return;
    _publish(snapshot.contexts);
  }

  void _onDevicesChanged(DeviceState state) {
    if (_closed) return;
    final next = _devicesFrom(state);
    _knownDevices.addAll(next);
    if (next.isEmpty && _devices.isEmpty) return;
    var changed = next.length != _devices.length;
    for (final entry in next.entries) {
      final previous = _devices[entry.key];
      if (previous == null ||
          previous.isOnline != entry.value.isOnline ||
          previous.name != entry.value.name) {
        changed = true;
      }
    }
    _devices
      ..clear()
      ..addAll(next);
    if (!changed) return;
    _publish();
  }

  void _setDeviceState(
    String deviceId,
    ConversationResourceState resourceState,
  ) {
    if (_closed) return;
    emit(
      state.copyWith(
        deviceStates: {...state.deviceStates, deviceId: resourceState},
      ),
    );
  }

  /// Whether any device's last refresh failed.
  bool get _anyDeviceFailed => state.deviceStates.values.any(
    (deviceState) => deviceState == ConversationResourceState.staleError,
  );

  /// Recomputes the merged list from cache plus the freshest device answers.
  ///
  /// [contexts] is the store slice the caller already holds, so a snapshot event
  /// does not have to build a second one.
  void _publish([Map<String, DeviceConversationContext>? contexts]) {
    if (_closed) return;
    final storeContexts = contexts ?? _cacheRepository.snapshot.contexts;
    // A remembered device survives only while the store or the registry still
    // knows it, so a removed device cannot leave rows behind.
    _knownDevices.removeWhere(
      (deviceId, _) =>
          !_devices.containsKey(deviceId) && !storeContexts.containsKey(deviceId),
    );
    final entries = <RecentConversation>[];
    for (final device in _projectionDevices(storeContexts)) {
      // The registered workspace list is the only authoritative source of a
      // workspace label: a session's own `workspace_name` can be an id.
      final registeredNames = <String, String>{
        for (final workspace
            in _cacheRepository.sidebarSnapshotFor(device.id)?.workspaces ??
                const <DeviceWorkspace>[])
          workspace.id: workspace.name,
      };
      final sessions = mergeSessionsByRecency([
        ..._cacheRepository.sessionsForDevice(device.id),
        ...?_freshByDevice[device.id],
      ]);
      for (final session in sessions) {
        entries.add(
          RecentConversation(
            session: session,
            device: device,
            registeredWorkspaceName:
                registeredNames[session.workspaceId?.trim()],
          ),
        );
      }
    }
    entries.sort((a, b) {
      final byRecency = compareSessionsByRecency(a.session, b.session);
      if (byRecency != 0) return byRecency;
      return a.deviceId.compareTo(b.deviceId);
    });
    // The cache stream publishes on every mutation: repainting an identical
    // projection would rebuild three surfaces for nothing.
    if (listEquals(entries, state.items)) return;
    emit(state.copyWith(items: List<RecentConversation>.unmodifiable(entries)));
  }

  /// The devices the projection renders: the registry's devices plus every
  /// device the store still holds sessions for.
  ///
  /// A registry state with no agents is not evidence that the conversations
  /// vanished, so a device the store knows keeps contributing its rows through
  /// [_knownDevices].
  List<DeviceConfig> _projectionDevices(
    Map<String, DeviceConversationContext> contexts,
  ) {
    final devices = <String, DeviceConfig>{..._devices};
    for (final deviceId in contexts.keys) {
      final device = _knownDevices[deviceId];
      if (device != null) devices.putIfAbsent(deviceId, () => device);
    }
    return devices.values.toList(growable: false);
  }

  static Map<String, DeviceConfig> _devicesFrom(DeviceState state) {
    final devices = switch (state) {
      DeviceActive(:final agents, :final activeAgent) =>
        agents.isEmpty ? <DeviceConfig>[activeAgent] : agents,
      DeviceNoActive(:final agents) => agents,
      _ => const <DeviceConfig>[],
    };
    return {for (final device in devices) device.id: device};
  }

  @override
  Future<void> close() async {
    _closed = true;
    await _deviceSubscription?.cancel();
    await _cacheSubscription?.cancel();
    return super.close();
  }
}
