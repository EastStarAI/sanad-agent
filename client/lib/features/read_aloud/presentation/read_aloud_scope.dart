import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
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
  late final ReadAloudCubit _cubit =
      widget.cubit ??
      ReadAloudCubit(
        client: ReadAloudClient(getIt<DeviceConnectionCoordinator>()),
        player: ReadAloudPlayer(),
      );

  @override
  void didUpdateWidget(covariant ReadAloudScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sessionId != widget.sessionId) _cubit.stop();
  }

  @override
  void dispose() {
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

  @override
  Widget build(BuildContext context) {
    final deviceId = widget.deviceId ?? '';
    final capable = context.select<DeviceCapabilitiesCubit, bool>(
      (cubit) => cubit.state.getForAgent(deviceId).supportsReadAloud,
    );
    final device = context.select<DeviceCubit, DeviceConfig?>((cubit) {
      final agents = switch (cubit.state) {
        DeviceActive(:final activeAgent, :final agents) => [activeAgent, ...agents],
        DeviceNoActive(:final agents) => agents,
        _ => const <DeviceConfig>[],
      };
      return agents.where((agent) => agent.representsDeviceId(deviceId)).firstOrNull;
    });
    // The call shares the one native output, so it and reading exclude each other.
    final inCall = context.select<VoiceStreamCubit, bool>((cubit) => cubit.state.isSessionActive);
    return StreamBuilder<void>(
      stream: _cubit.connectionChanges,
      builder: (_, _) {
        _cubit.setDevice(device, capable: capable && !inCall);
        return BlocProvider.value(
          value: _cubit,
          child: MultiBlocListener(
            listeners: [
              BlocListener<ReadAloudCubit, ReadAloudState>(
                listenWhen: (_, state) => state.error != null,
                listener: _showError,
              ),
              // Not left to the rebuild above: the output must be released
              // before the call opens it.
              BlocListener<VoiceStreamCubit, VoiceStreamState>(
                listenWhen: (previous, state) => !previous.isSessionActive && state.isSessionActive,
                listener: (_, _) => _cubit.stop(),
              ),
            ],
            child: widget.child,
          ),
        );
      },
    );
  }
}
