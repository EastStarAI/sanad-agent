import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_state.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/read_aloud/data/read_aloud_client.dart';
import 'package:sanad_client/features/read_aloud/data/read_aloud_player.dart';
import 'package:sanad_client/features/read_aloud/presentation/read_aloud_cubit.dart';
import 'package:sanad_client/features/voice/presentation/bloc/voice_stream_cubit.dart';
import 'package:sanad_client/features/voice/presentation/bloc/voice_stream_state.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/toast_utils.dart';

/// Owns reading aloud for the open conversation: another conversation, another
/// device, leaving the page, or a voice call stops it.
class ReadAloudScope extends StatefulWidget {
  const ReadAloudScope({
    super.key,
    required this.deviceId,
    required this.sessionId,
    required this.child,
    this.cubit,
  });

  final String? deviceId;
  final String? sessionId;
  final Widget child;

  @visibleForTesting
  final ReadAloudCubit? cubit;

  @override
  State<ReadAloudScope> createState() => _ReadAloudScopeState();
}

class _ReadAloudScopeState extends State<ReadAloudScope> {
  // One phone session shared by the player (applies it around the stream)
  // and the cubit (pauses on interruptions).
  final ReadAloudAudioSession _session = PhoneReadAloudSession();

  late final ReadAloudCubit _cubit = widget.cubit ?? _resolveCubit();

  /// False when the cubit came from the app-scoped provider: the scope
  /// drives it for the conversation but must not close it, so the
  /// settings sample surfaces share the one player.
  bool _ownsCubit = true;

  ReadAloudCubit _resolveCubit() {
    try {
      final cubit = context.read<ReadAloudCubit>();
      _ownsCubit = false;
      return cubit;
    } on ProviderNotFoundException {
      return ReadAloudCubit(
        client: ReadAloudClient(getIt<DeviceConnectionCoordinator>()),
        player: ReadAloudPlayer(session: _session, onHandoff: () => _cubit.stop()),
        session: _session,
      );
    }
  }

  late final StreamSubscription<void> _connectionChanges;
  StreamSubscription<String>? _capabilityRefreshes;

  /// The presented cloud route the Agent's `read_aloud.state` answer belongs
  /// to, that answer, and the route whose one question is in flight. The
  /// capability projection drops `read_aloud`, so a phone over the cloud relay
  /// asks; only the present route's answer counts. A null answer is
  /// unanswered (unknown); an answered false is known but not ready.
  Object? _route;
  bool? _stateAvailable;
  Object? _askedRoute;
  int _askGeneration = 0;

  @override
  void initState() {
    super.initState();
    _syncAvailability();
    _connectionChanges = _cubit.connectionChanges.listen((_) => _syncAvailability());
    _capabilityRefreshes = context.read<DeviceCapabilitiesCubit>().refreshedDevices.listen(_onCapabilitiesRefreshed);
  }

  @override
  void didUpdateWidget(covariant ReadAloudScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changedDevice = oldWidget.deviceId != widget.deviceId;
    if (changedDevice || oldWidget.sessionId != widget.sessionId) _cubit.stop();
    if (changedDevice) scheduleMicrotask(_syncAvailability);
  }

  @override
  void dispose() {
    unawaited(_connectionChanges.cancel());
    unawaited(_capabilityRefreshes?.cancel());
    if (_ownsCubit) {
      unawaited(_cubit.close());
    } else if (_cubit.state.sampleVoice == null && !_cubit.isClosed) {
      _cubit.stop();
    }
    super.dispose();
  }

  void _showError(BuildContext context, ReadAloudState state) {
    final l10n = AppLocalizations.of(context)!;
    ToastUtils.showError(context, switch (state.error) {
      'not_installed' => l10n.readAloudNotInstalled,
      'unsupported_language' => l10n.readAloudUnsupportedLanguage,
      'terms_required' => l10n.readAloudTermsRequired,
      _ => l10n.readAloudFailed,
    });
  }

  DeviceConfig? _presented(String deviceId) {
    final agents = switch (context.read<DeviceCubit>().state) {
      DeviceActive(:final activeAgent, :final agents) => [activeAgent, ...agents],
      DeviceNoActive(:final agents) => agents,
      _ => const <DeviceConfig>[],
    };
    return agents.where((agent) => agent.representsDeviceId(deviceId)).firstOrNull;
  }

  /// A successful capability refresh may change an Agent's readiness without
  /// changing the projection, so the presented route is asked again.
  void _onCapabilitiesRefreshed(String agentId) {
    final device = _presented(widget.deviceId ?? '');
    if (device == null || !device.representsDeviceId(agentId)) return;
    _syncAvailability(refreshed: true);
  }

  void _syncAvailability({bool refreshed = false}) {
    if (!mounted) return;
    final deviceId = widget.deviceId ?? '';
    final device = _presented(deviceId);
    final declared = context.read<DeviceCapabilitiesCubit>().state.getForAgent(deviceId);
    final inCall = context.read<VoiceStreamCubit>().state.isSessionActive;
    final route = device == null || declared.readAloudKnown ? null : _cubit.cloudRoute(device);
    final changed = route != _route;
    if (changed) {
      // The old route's answer and question are retired: a local route only
      // uses what the Agent declared.
      _route = route;
      _stateAvailable = null;
      _askedRoute = null;
      _askGeneration++;
    }
    _cubit.setDevice(
      device,
      known: (declared.readAloudKnown || _stateAvailable != null) && !inCall,
      ready: (declared.supportsReadAloud || _stateAvailable == true) && !inCall,
    );
    if (device != null && route != null && (changed || refreshed)) _askState(device, route);
  }

  /// One question per route at a time: triggers arriving together share it,
  /// and an answer counts only while its route is still present. An old Agent
  /// leaves the answer unknown, which means no button and no error.
  void _askState(DeviceConfig device, Object route) {
    if (_askedRoute == route) return;
    _askedRoute = route;
    final generation = ++_askGeneration;
    unawaited(
      _cubit.askState(device).then((available) {
        if (!mounted || generation != _askGeneration) return;
        _askedRoute = null;
        if (_stateAvailable == available) return;
        _stateAvailable = available;
        _syncAvailability();
      }),
    );
  }

  @override
  Widget build(BuildContext context) => BlocProvider.value(
    value: _cubit,
    child: MultiBlocListener(
      listeners: [
        BlocListener<ReadAloudCubit, ReadAloudState>(
          listenWhen: (_, state) => state.error != null,
          listener: _showError,
        ),
        BlocListener<DeviceCubit, DeviceState>(listener: (_, _) => _syncAvailability()),
        BlocListener<DeviceCapabilitiesCubit, DeviceCapabilitiesState>(
          listener: (_, _) => _syncAvailability(),
        ),
        // Release the output and disable admission before the call opens it, not on the next frame.
        BlocListener<VoiceStreamCubit, VoiceStreamState>(
          listenWhen: (previous, state) => previous.isSessionActive != state.isSessionActive,
          listener: (_, _) => _syncAvailability(),
        ),
      ],
      child: widget.child,
    ),
  );
}
