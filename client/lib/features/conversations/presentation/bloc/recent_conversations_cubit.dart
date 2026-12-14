import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/conversation_resource_state.dart';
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
class RecentConversationsCubit extends Cubit<RecentConversationsState> {
  /// Rows shown by the cross-device window and the sidebar flat view.
  static const int defaultLimit = 20;

  /// Conversations requested from each online device when the window opens.
  static const int perDeviceLimit = 10;

  final ConversationRepository _repository;
  final ConversationCacheRepository _cacheRepository;
  final DeviceCubit _deviceCubit;

  StreamSubscription<DeviceState>? _deviceSubscription;
  final Map<String, List<Session>> _freshByDevice = {};
  final Map<String, Future<void>> _inFlight = {};
  final Map<String, DeviceConfig> _devices = {};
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
    _deviceSubscription = _deviceCubit.stream.listen(_onDevicesChanged);
    _publish();
  }

  // ---------------------------------------------------------------------------
  // Intents
  // ---------------------------------------------------------------------------

  /// Paint from cache, then refresh every online device with [limit] rows each.
  ///
  /// This is the cross-device window's open intent.
  Future<void> refreshAll({int limit = perDeviceLimit}) async {
    final generation = ++_generation;
    _publish();
    final online = _devices.values
        .where((device) => device.isOnline)
        .toList(growable: false);
    await Future.wait([
      for (final device in online)
        _refreshDevice(device, limit: limit, generation: generation),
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
  }) async {
    // Keyed by generation: a newer open supersedes an older in-flight request
    // instead of joining it, so the newer list is never blocked behind a slow
    // answer that will be discarded anyway.
    final key = '${device.id}:$limit:$generation';
    final existing = _inFlight[key];
    if (existing != null) return existing;

    _setDeviceState(device.id, ConversationResourceState.loading);
    final future = _runRefresh(device, limit: limit, generation: generation);
    _inFlight[key] = future;
    return future.whenComplete(() {
      if (identical(_inFlight[key], future)) unawaited(_inFlight.remove(key));
    });
  }

  Future<void> _runRefresh(
    DeviceConfig device, {
    required int limit,
    required int generation,
  }) async {
    try {
      final result = await _repository.getSessions(
        device,
        query: SessionQueryRequest(limit: limit),
      );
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

  void _onDevicesChanged(DeviceState state) {
    if (_closed) return;
    final next = _devicesFrom(state);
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

  /// Recomputes the merged list from cache plus the freshest device answers.
  void _publish() {
    if (_closed) return;
    final entries = <RecentConversation>[];
    for (final device in _devices.values) {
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
            deviceId: device.id,
            deviceName: device.name,
            deviceOnline: device.isOnline,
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
    emit(state.copyWith(items: List<RecentConversation>.unmodifiable(entries)));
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
    return super.close();
  }
}
