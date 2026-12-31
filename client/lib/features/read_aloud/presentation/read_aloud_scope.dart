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

  late final ReadAloudCubit _cubit =
      widget.cubit ??
      ReadAloudCubit(
        client: ReadAloudClient(getIt<DeviceConnectionCoordinator>()),
        player: ReadAloudPlayer(session: _session, onHandoff: () => _cubit.stop()),
        session: _session,
      );

  late final StreamSubscription<void> _connectionChanges;

  /// The Agent's `read_aloud.state` answers, by device id. The capability
  /// projection drops `read_aloud`, so a phone over the cloud relay asks.
  final Map<String, bool> _stateAvailable = {};
  String? _scheduledAskDeviceId;
  int _askGeneration = 0;

  @override
  void initState() {
    super.initState();
    _syncAvailability(askState: true);
    _connectionChanges = _cubit.connectionChanges.listen((_) => _syncAvailability(askState: true));
  }

  @override
  void didUpdateWidget(covariant ReadAloudScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changedDevice = oldWidget.deviceId != widget.deviceId;
    if (changedDevice || oldWidget.sessionId != widget.sessionId) _cubit.stop();
    if (changedDevice) scheduleMicrotask(() => _syncAvailability(askState: true));
  }

  @override
  void dispose() {
    unawaited(_connectionChanges.cancel());
    unawaited(_cubit.close());
    super.dispose();
  }

  void _showError(BuildContext context, ReadAloudState state) {
    final l10n = AppLocalizations.of(context)!;
    ToastUtils.showError(context, switch (state.error) {
      'not_installed' => l10n.readAloudNotInstalled,
      'unsupported_language' => l10n.readAloudUnsupportedLanguage,
      _ => l10n.readAloudFailed,
    });
  }

  void _syncAvailability({bool askState = false}) {
    if (!mounted) return;
    final deviceId = widget.deviceId ?? '';
    final agents = switch (context.read<DeviceCubit>().state) {
      DeviceActive(:final activeAgent, :final agents) => [activeAgent, ...agents],
      DeviceNoActive(:final agents) => agents,
      _ => const <DeviceConfig>[],
    };
    final device = agents.where((agent) => agent.representsDeviceId(deviceId)).firstOrNull;
    final declared = context.read<DeviceCapabilitiesCubit>().state.getForAgent(deviceId).supportsReadAloud;
    final inCall = context.read<VoiceStreamCubit>().state.isSessionActive;
    _cubit.setDevice(device, capable: (declared || _stateAvailable[deviceId] == true) && !inCall);
    if (askState && device != null && !declared && _cubit.isLive(device)) {
      _askState(deviceId, device);
    }
  }

  /// Asks the Agent whether it can read aloud now. The triggers of one turn
  /// share one question; only the current device's latest answer is kept, and
  /// an old Agent leaves it unknown and shows no error.
  void _askState(String deviceId, DeviceConfig device) {
    if (_scheduledAskDeviceId == deviceId) return;
    _scheduledAskDeviceId = deviceId;
    scheduleMicrotask(() {
      _scheduledAskDeviceId = null;
      unawaited(_runStateAsk(deviceId, device));
    });
  }

  Future<void> _runStateAsk(String deviceId, DeviceConfig device) async {
    if (!mounted || widget.deviceId != deviceId) return;
    final generation = ++_askGeneration;
    final available = await _cubit.askState(device);
    if (!mounted || generation != _askGeneration || widget.deviceId != deviceId) return;
    if (available == null || _stateAvailable[deviceId] == available) return;
    _stateAvailable[deviceId] = available;
    _syncAvailability();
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
        BlocListener<DeviceCubit, DeviceState>(listener: (_, _) => _syncAvailability(askState: true)),
        BlocListener<DeviceCapabilitiesCubit, DeviceCapabilitiesState>(
          listener: (_, _) => _syncAvailability(askState: true),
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
