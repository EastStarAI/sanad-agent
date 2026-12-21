import 'dart:async';

import 'package:flutter/material.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/auth/presentation/bloc/auth_cubit.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/settings/domain/account_lifecycle.dart';
import 'package:sanad_client/features/settings/presentation/bloc/account_lifecycle_cubit.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/toast_utils.dart';

class SessionsDevicesPage extends StatefulWidget {
  const SessionsDevicesPage({
    super.key,
    required this.devices,
    required this.onOpenDevice,
  });

  final List<DeviceConfig> devices;
  final ValueChanged<DeviceConfig> onOpenDevice;

  @override
  State<SessionsDevicesPage> createState() => _SessionsDevicesPageState();
}

class _SessionsDevicesPageState extends State<SessionsDevicesPage> {
  @override
  void initState() {
    super.initState();
    unawaited(context.read<AccountLifecycleCubit>().load());
  }

  @override
  Widget build(BuildContext context) {
    return BlocConsumer<AccountLifecycleCubit, AccountLifecycleState>(
      listenWhen: (previous, current) => previous.error != current.error && current.error != null,
      listener: (context, state) => ToastUtils.showError(context, state.error!),
      builder: (context, state) {
        final l10n = AppLocalizations.of(context)!;
        final snapshot = state.snapshot;
        if (snapshot == null && state.loading) {
          return const Center(child: AppProgressIndicator());
        }
        if (snapshot == null) {
          return _CenteredMessage(
            message: state.error ?? l10n.sessionsNoSessions,
            action: TextButton(
              onPressed: state.loading ? null : context.read<AccountLifecycleCubit>().load,
              child: Text(l10n.retry),
            ),
          );
        }
        return RefreshIndicator(
          onRefresh: context.read<AccountLifecycleCubit>().load,
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              Text(l10n.sessionsTitle, style: Theme.of(context).textTheme.headlineSmall),
              const SizedBox(height: 6),
              Text(l10n.sessionsSubtitle),
              if (state.cloudUnavailable) ...[
                const SizedBox(height: 12),
                Text(
                  l10n.sessionsCloudUnavailable,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
              if (state.error != null) ...[
                const SizedBox(height: 12),
                Text(state.error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ],
              const SizedBox(height: 24),
              _SectionTitle(title: l10n.sessionsClientSessions, loading: state.loading),
              if (snapshot.clientSessions.isEmpty)
                _EmptySection(l10n.sessionsNoClientSessions)
              else
                for (final session in snapshot.clientSessions)
                  _PrincipalCard(
                    principal: session,
                    busy: state.inFlightIds.contains(session.id),
                    onRevoke: () => _confirmRevoke(session),
                  ),
              const SizedBox(height: 24),
              _SectionTitle(title: l10n.sessionsConnectedAgents, loading: state.loading),
              if (widget.devices.isEmpty)
                _EmptySection(l10n.sessionsNoAgents)
              else
                for (final device in widget.devices)
                  _AgentCard(
                    device: device,
                    projection: snapshot.agent(device.accountDeviceId ?? device.id),
                    busy: state.inFlightIds.contains(device.accountDeviceId ?? device.id),
                    onOpen: () => widget.onOpenDevice(device),
                    onRevoke: device.accountDeviceId == null
                        ? null
                        : () {
                            final projection = snapshot.agent(device.accountDeviceId!);
                            if (projection != null) {
                              unawaited(_confirmRevoke(projection));
                            }
                          },
                  ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _confirmRevoke(AccountPrincipal principal) async {
    final l10n = AppLocalizations.of(context)!;
    final current = principal.isCurrent;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          current ? l10n.sessionsSignOutTitle : l10n.sessionsRevokeTitle,
        ),
        content: Text(
          current ? l10n.sessionsSignOutBody : l10n.sessionsRevokeBody,
        ),
        actions: [
          TextButton(
            key: const Key('confirm_revoke_cancel_btn'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: const Key('confirm_revoke_action_btn'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(current ? l10n.sessionsSignOut : l10n.sessionsRevoke),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final revokedCurrent = await context.read<AccountLifecycleCubit>().revoke(principal);
    if (revokedCurrent && mounted) await context.read<AuthCubit>().logout();
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.title, required this.loading});
  final String title;
  final bool loading;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(child: Text(title, style: Theme.of(context).textTheme.titleLarge)),
      if (loading) const SizedBox.square(dimension: 18, child: AppProgressIndicator(strokeWidth: 2)),
    ],
  );
}

class _PrincipalCard extends StatelessWidget {
  const _PrincipalCard({required this.principal, required this.busy, required this.onRevoke});
  final AccountPrincipal principal;
  final bool busy;
  final VoidCallback onRevoke;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final platform =
        principal.metadata['platform_family'] ?? l10n.sessionsUnknownPlatform;
    final reference = principal.displayReference;
    final clientLabel = reference == null ? platform : '$platform · #$reference';
    final version = principal.metadata['app_version'];
    return Card(
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        leading: const Icon(Icons.devices_outlined),
        title: Text(
          principal.isCurrent
              ? l10n.sessionsClientCurrent(clientLabel)
              : clientLabel,
        ),
        subtitle: Text(
          [
            if (version != null) l10n.sessionsSanadVersion(version),
            _lastActive(principal.lastActiveAt),
          ].join(' · '),
        ),
        trailing: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _PresenceBadge(principal.status),
            const SizedBox(width: 8),
            IconButton(
              key: Key('revoke_session_btn_${principal.id}'),
              tooltip: principal.isCurrent
                  ? l10n.sessionsSignOutCurrentTooltip
                  : l10n.sessionsRevokeTooltip,
              onPressed: busy ? null : onRevoke,
              icon: busy
                  ? const SizedBox.square(dimension: 18, child: AppProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.logout_outlined),
            ),
          ],
        ),
      ),
    );
  }
}

class _AgentCard extends StatelessWidget {
  const _AgentCard({
    required this.device,
    required this.projection,
    required this.busy,
    required this.onOpen,
    required this.onRevoke,
  });
  final DeviceConfig device;
  final AccountPrincipal? projection;
  final bool busy;
  final VoidCallback onOpen;
  final VoidCallback? onRevoke;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Card(
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        leading: const Icon(Icons.memory_outlined),
        title: Text(device.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(_lastActive(projection?.lastActiveAt)),
        onTap: onOpen,
        trailing: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _PresenceBadge(projection?.status ?? AccountPresenceStatus.unavailable),
            IconButton(
              key: Key('open_agent_overview_btn_${device.id}'),
              tooltip: l10n.sessionsOpenAgentOverview,
              onPressed: onOpen,
              icon: const Icon(Icons.open_in_new),
            ),
            if (onRevoke != null)
              IconButton(
                key: Key('revoke_agent_btn_${device.id}'),
                tooltip: l10n.sessionsRevokeAgent,
                onPressed: busy ? null : onRevoke,
                icon: busy
                    ? const SizedBox.square(dimension: 18, child: AppProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.link_off_outlined),
              ),
          ],
        ),
      ),
    );
  }
}

class _PresenceBadge extends StatelessWidget {
  const _PresenceBadge(this.status);
  final AccountPresenceStatus status;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final (label, color) = switch (status) {
      AccountPresenceStatus.online => (l10n.sessionsOnline, Colors.green),
      AccountPresenceStatus.offline => (l10n.sessionsOffline, Theme.of(context).colorScheme.outline),
      AccountPresenceStatus.unavailable => (
        l10n.sessionsStatusUnavailable,
        Colors.orange,
      ),
    };
    return Semantics(
      label: l10n.sessionsConnectionStatus(label),
      child: Chip(
        visualDensity: VisualDensity.compact,
        avatar: Icon(Icons.circle, size: 9, color: color),
        label: Text(label),
      ),
    );
  }
}

String _lastActive(DateTime? value) {
  if (value == null) return 'Last active unavailable';
  final local = value.toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return 'Last active ${local.year}-${two(local.month)}-${two(local.day)} ${two(local.hour)}:${two(local.minute)}';
}

class _EmptySection extends StatelessWidget {
  const _EmptySection(this.message);
  final String message;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 16),
    child: Text(message),
  );
}

class _CenteredMessage extends StatelessWidget {
  const _CenteredMessage({required this.message, required this.action});
  final String message;
  final Widget action;
  @override
  Widget build(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(message, textAlign: TextAlign.center),
        action,
      ],
    ),
  );
}
