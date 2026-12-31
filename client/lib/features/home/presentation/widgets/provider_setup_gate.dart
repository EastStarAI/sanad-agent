import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/models/gateway_connection_status.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/devices/presentation/bloc/gateway_connection_cubit.dart';
import 'package:sanad_client/features/devices/presentation/utils/device_ui_mapper.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_readiness_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/add_provider/add_provider_flow.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// The blocking provider-setup overlay shown over Home for a device that
/// cannot start a conversation until a provider is ready.
///
/// Task 1282: the overlay hosts the three Add provider steps inline for the
/// selected (possibly remote) device. It ends only once a chat provider is
/// ready on that device; closing the steps restarts them.
///
/// 1282 review headers: on the pick step the gate shows its own title,
/// sentence and single close (the skip) while the flow hides its header;
/// on later steps the gate header goes away and the step's own header
/// shows, its close acting as the skip.
class ProviderSetupGate extends StatefulWidget {
  final DeviceConfig device;
  final ValueChanged<ProviderReadinessDto> onReady;
  final VoidCallback onSkip;

  const ProviderSetupGate({
    super.key,
    required this.device,
    required this.onReady,
    required this.onSkip,
  });

  @override
  State<ProviderSetupGate> createState() => _ProviderSetupGateState();
}

class _ProviderSetupGateState extends State<ProviderSetupGate> {
  late ProviderSetupCubit _cubit;
  late FirstStartCompletionOwner _completer;
  int _flowGeneration = 0;
  bool _leaving = false;
  bool _showGateHeader = true;

  ProviderSetupCubit _createCubit(DeviceConfig device) => ProviderSetupCubit(
    client: getIt<ProviderSetupClient>(),
    agent: device,
    addFlow: true,
  );

  FirstStartCompletionOwner _createCompleter(DeviceConfig device) => FirstStartCompletionOwner(
    client: getIt<ProviderSetupClient>(),
    agent: device,
  );

  @override
  void initState() {
    super.initState();
    _cubit = _createCubit(widget.device);
    _completer = _createCompleter(widget.device);
  }

  @override
  void didUpdateWidget(covariant ProviderSetupGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.device.id != widget.device.id) {
      unawaited(_cleanupAndClose(_cubit));
      _cubit = _createCubit(widget.device);
      _completer = _createCompleter(widget.device);
      _flowGeneration++;
      _leaving = false;
      _showGateHeader = true;
    }
  }

  @override
  void dispose() {
    unawaited(_cleanupAndClose(_cubit));
    super.dispose();
  }

  Future<void> _cleanupAndClose(ProviderSetupCubit cubit) async {
    if (cubit.isClosed) return;
    // A sign-in still running when the gate closes is ended and its
    // provisional connection removed before the cubit closes.
    await cubit.cleanupProvisional();
    await cubit.close();
  }

  /// One verdict handling for a finished step (1283): ready routes
  /// through onReady, an authoritative not-ready restarts the steps, and
  /// no answer keeps the finished step until the reconnect or its Done
  /// button asks again.
  void _applyVerdict(FirstStartChatVerdict verdict) {
    if (!mounted) return;
    switch (verdict.outcome) {
      case FirstStartChatOutcome.ready:
        widget.onReady(verdict.readiness!);
      case FirstStartChatOutcome.notReady:
        setState(() {
          _flowGeneration++;
          _showGateHeader = true;
        });
      case FirstStartChatOutcome.noAnswer:
        break;
    }
  }

  Future<void> _onStepsClosed() async {
    if (!mounted) return;
    _applyVerdict(await _completer.verify());
  }

  Future<void> _retryPendingAnswer() async {
    final verdict = await _completer.retryIfAwaitingAnswer();
    if (verdict != null) _applyVerdict(verdict);
  }

  /// The last step's X (1283): the flow has already waited for any pending
  /// save. Committed chat routes through readiness — ready to onReady,
  /// anything else to the skip; unfinished setup skips as before.
  Future<void> _onHeaderClose(bool committed) async {
    if (!committed) {
      await _onSkipPressed();
      return;
    }
    final verdict = await _completer.verify();
    if (!mounted) return;
    if (verdict.outcome == FirstStartChatOutcome.ready) {
      widget.onReady(verdict.readiness!);
    } else {
      await _onSkipPressed();
    }
  }

  bool _deviceOnline(DeviceState state) {
    final agents = switch (state) {
      DeviceActive(:final agents) => agents,
      DeviceNoActive(:final agents) => agents,
      _ => const <DeviceConfig>[],
    };
    return agents.any(
      (candidate) => candidate.id == widget.device.id && candidate.isOnline,
    );
  }

  void _onPickStepChanged(bool isPickStep) {
    if (!mounted || _showGateHeader == isPickStep) return;
    setState(() => _showGateHeader = isPickStep);
  }

  Future<void> _onSkipPressed() async {
    if (_leaving) return;
    _leaving = true;
    await _cubit.cleanupProvisional();
    if (mounted) widget.onSkip();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    // A bounded overlay has to fit the device it is shown on: a fixed 760x700
    // card is clamped by the viewport anyway, so state the clamp explicitly and
    // give a phone its width back instead of relying on silent clamping.
    final viewport = MediaQuery.sizeOf(context);
    final margin = viewport.width < 600 ? 12.0 : 24.0;
    // A finished step left waiting for a readiness answer asks again when
    // the connection comes back (1283); the owner ignores every retry
    // while nothing is pending.
    return MultiBlocListener(
      listeners: [
        BlocListener<GatewayConnectionCubit, GatewayConnectionStatus>(
          listener: (context, status) {
            if (status.localGateway == LocalGatewayStatus.connected) {
              unawaited(_retryPendingAnswer());
            }
          },
        ),
        BlocListener<DeviceCubit, DeviceState>(
          listener: (context, state) {
            if (_deviceOnline(state)) unawaited(_retryPendingAnswer());
          },
        ),
      ],
      child: Positioned.fill(
        child: ColoredBox(
          color: theme.colorScheme.scrim.withValues(alpha: 0.72),
          child: Center(
            child: Container(
              key: const Key('provider_setup_gate'),
              width: math.min(760, viewport.width - margin * 2),
              constraints: BoxConstraints(
                maxWidth: 760,
                maxHeight: math.min(700, viewport.height - margin * 2),
              ),
              margin: EdgeInsets.all(margin),
              // Phone padding is 8, not 16: the steps were designed for the
              // full-width sheet, and at 402 the gate's margin plus 16px of
              // padding squeezed a link row past its width (1282).
              padding: EdgeInsets.all(viewport.width < 600 ? 8 : 24),
              decoration: BoxDecoration(
                color: theme.colorScheme.surface,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(
                  color: theme.colorScheme.outline.withValues(alpha: 0.16),
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.24),
                    blurRadius: 36,
                    spreadRadius: 4,
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_showGateHeader) ...[
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            l10n.providerSetupRequired,
                            style: theme.textTheme.headlineSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        IconButton(
                          key: const Key('provider_setup_gate_close'),
                          onPressed: () => unawaited(_onSkipPressed()),
                          icon: const Icon(Icons.close),
                          tooltip: l10n.closeProviderSetup,
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      l10n.providerSetupBody(widget.device.name),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                        height: 1.45,
                      ),
                    ),
                    const SizedBox(height: 20),
                  ],
                  Expanded(
                    child: AddProviderFlow(
                      key: ValueKey('provider_setup_gate_flow_$_flowGeneration'),
                      cubit: _cubit,
                      deviceName: widget.device.displayName(l10n),
                      tasks: const [],
                      onClose: _onStepsClosed,
                      hidePickHeader: true,
                      onHeaderClose: _onHeaderClose,
                      onPickStepChanged: _onPickStepChanged,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
