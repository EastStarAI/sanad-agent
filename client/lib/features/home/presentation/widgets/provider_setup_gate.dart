import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_readiness_dto.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/provider_setup_flow.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// The blocking provider-setup overlay shown over Home for a device that
/// cannot start a conversation until a provider is ready.
class ProviderSetupGate extends StatelessWidget {
  final DeviceConfig device;
  final ValueChanged<ProviderReadinessDto> onReady;
  final VoidCallback onSkip;

  const ProviderSetupGate({
    required this.device,
    required this.onReady,
    required this.onSkip,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // A bounded overlay has to fit the device it is shown on: a fixed 760x700
    // card is clamped by the viewport anyway, so state the clamp explicitly and
    // give a phone its width back instead of relying on silent clamping.
    final viewport = MediaQuery.sizeOf(context);
    final margin = viewport.width < 600 ? 12.0 : 24.0;
    return Positioned.fill(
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
            padding: EdgeInsets.all(viewport.width < 600 ? 16 : 24),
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
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        AppLocalizations.of(context)!.providerSetupRequired,
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      key: const Key('provider_setup_gate_close'),
                      onPressed: onSkip,
                      icon: const Icon(Icons.close),
                      tooltip: AppLocalizations.of(
                        context,
                      )!.closeProviderSetup,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  AppLocalizations.of(
                    context,
                  )!.providerSetupBody(device.name),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 20),
                Expanded(
                  child: ProviderSetupFlow(
                    device: device,
                    showReadyState: false,
                    onReady: onReady,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
