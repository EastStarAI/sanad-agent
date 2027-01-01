import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:sanad_client/core/navigation/app_routes.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/app_menu.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';
import 'package:sanad_client/features/auth/presentation/bloc/auth_cubit.dart';
import 'package:sanad_client/features/devices/domain/models/gateway_connection_status.dart';
import 'package:sanad_client/features/devices/presentation/bloc/gateway_connection_cubit.dart';
import 'package:sanad_client/features/devices/presentation/widgets/local_agent_lifecycle_notice.dart';

class GatewayConnectionIndicator extends StatelessWidget {
  const GatewayConnectionIndicator({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<GatewayConnectionCubit, GatewayConnectionStatus>(
      builder: (context, status) {
        final theme = Theme.of(context);
        final isHealthy = status.isLocalConnected || status.isCloudReady;

        return AppMenuButton<GatewayConnectionAction>(
          tooltip: AppLocalizations.of(context)!.gatewayConnection,
          onSelected: (action) => _handleAction(context, action),
          menuBuilder: (context) {
            final l10n = AppLocalizations.of(context)!;
            final scheme = Theme.of(context).colorScheme;
            final muted = AppGlass.mutedInk(context);
            final cloudConnected =
                status.sanadGateway == SanadGatewayStatus.connected ||
                status.sanadGateway == SanadGatewayStatus.authenticatedWithDevices;
            return AppMenu<GatewayConnectionAction>(
              entries: [
                AppMenuItem<GatewayConnectionAction>(
                  enabled: false,
                  label: l10n.localGatewayLabel,
                  details: [AppMenuDetail(status.localGateway.displayLabel)],
                  leading: Icon(
                    status.localGateway == LocalGatewayStatus.connected
                        ? Icons.check_circle
                        : Icons.radio_button_unchecked,
                    size: 20,
                    color: status.localGateway == LocalGatewayStatus.connected ? scheme.primary : muted,
                  ),
                ),
                AppMenuItem<GatewayConnectionAction>(
                  enabled: false,
                  label: l10n.sanadGatewayLabel,
                  details: [AppMenuDetail(status.sanadGateway.displayLabel)],
                  leading: Icon(
                    cloudConnected ? Icons.check_circle : Icons.radio_button_unchecked,
                    size: 20,
                    color: cloudConnected ? scheme.primary : muted,
                  ),
                ),
                if (status.actions.isNotEmpty) ...[
                  const AppMenuDivider<GatewayConnectionAction>(),
                  for (final action in status.actions)
                    AppMenuItem<GatewayConnectionAction>(value: action, label: action.label),
                ],
              ],
            );
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: theme.colorScheme.outline.withValues(alpha: 0.18)),
              color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  isHealthy ? Icons.hub_outlined : Icons.hub,
                  size: 16,
                  color: isHealthy ? theme.colorScheme.primary : theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Text(
                  AppLocalizations.of(context)!.gatewayConnection,
                  style: TextStyle(
                    color: theme.colorScheme.onSurface,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 8),
                Icon(Icons.expand_more, size: 16, color: theme.colorScheme.onSurfaceVariant),
              ],
            ),
          ),
        );
      },
    );
  }

  void _handleAction(BuildContext context, GatewayConnectionAction action) {
    switch (action) {
      case GatewayConnectionAction.signIn:
        unawaited(context.read<AuthCubit>().login());
      case GatewayConnectionAction.retryCloud:
        unawaited(context.read<GatewayConnectionCubit>().retryCloudGateway());
      case GatewayConnectionAction.startLocalAgent:
      case GatewayConnectionAction.repairLocalAgent:
        unawaited(context.read<GatewayConnectionCubit>().startLocalGateway());
      case GatewayConnectionAction.restartLocalAgent:
        unawaited(
          restartLocalAgentWithNotice(
            context,
            context.read<GatewayConnectionCubit>().restartLocalGateway,
          ),
        );
      case GatewayConnectionAction.stopLocalAgent:
        unawaited(context.read<GatewayConnectionCubit>().stopLocalGateway());
      case GatewayConnectionAction.addDevice:
        unawaited(context.push(AppRoutes.addAgent));
    }
  }
}

extension _GatewayConnectionActionLabel on GatewayConnectionAction {
  String get label {
    return switch (this) {
      GatewayConnectionAction.signIn => 'Sign in',
      GatewayConnectionAction.retryCloud => 'Retry cloud connection',
      GatewayConnectionAction.startLocalAgent => 'Start local agent',
      GatewayConnectionAction.repairLocalAgent => 'Repair local agent',
      GatewayConnectionAction.restartLocalAgent => 'Restart local agent',
      GatewayConnectionAction.stopLocalAgent => 'Stop local agent',
      GatewayConnectionAction.addDevice => 'Add device',
    };
  }
}
