import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_release_contract/release_contract.dart';
import 'package:sanad_client/features/devices/data/daemon/local_daemon_controller.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_state.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/settings/data/device_agent_update_flow.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// Informational notice for the local agent's last lifecycle outcome.
///
/// Renders when an installed agent newer than this client was kept and is in
/// use, and when a startup update failed while the old agent kept running
/// (with a retry that reruns the same pairing update). Every other outcome
/// renders nothing; with no agent running the caller's offline surface
/// stands as it is.
///
/// With [sidebarDevice] set, the failed-update notice takes the sidebar
/// status-banner look and renders only for that device when it is this
/// computer's own local agent; both presentations share the one retry.
class LocalAgentLifecycleNotice extends StatefulWidget {
  const LocalAgentLifecycleNotice({super.key, required this.coordinator, this.sidebarDevice});

  final DeviceConnectionCoordinator coordinator;
  final DeviceConfig? sidebarDevice;

  @override
  State<LocalAgentLifecycleNotice> createState() => _LocalAgentLifecycleNoticeState();
}

class _LocalAgentLifecycleNoticeState extends State<LocalAgentLifecycleNotice> {
  StreamSubscription<void>? _changes;
  bool _retrying = false;

  @override
  void initState() {
    super.initState();
    _changes = widget.coordinator.changes.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    unawaited(_changes?.cancel());
    super.dispose();
  }

  Future<void> _retryUpdate() async {
    if (_retrying || widget.coordinator.isUpdatingLocalAgent) return;
    setState(() => _retrying = true);
    try {
      await widget.coordinator.checkAndStartLocalDaemon(force: true);
      // Reconnect only: ensureLocalConnection would pair (update) again
      // whenever the socket is down, doubling one tap into two updates.
      await widget.coordinator.reconnectLocalSocket();
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final result = widget.coordinator.localAgentLifecycle;
    if (result == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;

    final sidebarDevice = widget.sidebarDevice;
    if (sidebarDevice != null) {
      if (!result.isFailedUpdate || !widget.coordinator.isLocalCandidate(sidebarDevice)) {
        return const SizedBox.shrink();
      }
      return _sidebarBanner(context, result.agentVersion!);
    }

    if (result.status == AgentLifecycleStatus.newerAgentInUse) {
      final message = l10n.newerAgentInUseNotice(
        result.agentVersion ?? '',
        widget.coordinator.expectedVersion,
      );
      return Padding(
        key: const Key('local_agent_newer_notice'),
        padding: const EdgeInsets.only(top: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.info_outline, size: 16, color: theme.colorScheme.primary),
            const SizedBox(width: 8),
            Expanded(child: Text(message, style: theme.textTheme.bodySmall)),
          ],
        ),
      );
    }

    if (!result.isFailedUpdate) return const SizedBox.shrink();
    final runningVersion = result.agentVersion!;

    final busy = _retrying || widget.coordinator.isUpdatingLocalAgent;
    return Padding(
      key: const Key('local_agent_update_failed_notice'),
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.warning_amber_outlined, size: 16, color: theme.colorScheme.error),
          const SizedBox(width: 8),
          Expanded(child: Text(l10n.agentUpdateFailedRunningVersion(runningVersion), style: theme.textTheme.bodySmall)),
          TextButton(
            key: const Key('local_agent_update_retry_button'),
            onPressed: busy ? null : _retryUpdate,
            child: Text(l10n.tryAgain),
          ),
        ],
      ),
    );
  }

  /// The failed-update notice in the sidebar status-banner look: same
  /// container and text size as `_SidebarStatusBanner`, as a compact
  /// one-line row (owner decision, card 749): short text, icon-button retry,
  /// and the full version + Try again detail on hover/long-press.
  Widget _sidebarBanner(BuildContext context, String runningVersion) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    final tooltip = '${l10n.agentUpdateFailedRunningVersion(runningVersion)} ${l10n.tryAgain}';
    final busy = _retrying || widget.coordinator.isUpdatingLocalAgent;
    return Padding(
      key: const Key('sidebar_local_agent_update_failed_notice'),
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      child: Semantics(
        container: true,
        liveRegion: true,
        label: tooltip,
        child: CompactNoticeRow(
          icon: Icon(Icons.warning_amber_outlined, size: 16, color: theme.colorScheme.onSurfaceVariant),
          text: l10n.agentUpdateFailedShort,
          tooltipMessage: tooltip,
          action: IconButton(
            key: const Key('sidebar_local_agent_update_retry_button'),
            onPressed: busy ? null : _retryUpdate,
            iconSize: 16,
            icon: busy
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh, size: 16),
          ),
        ),
      ),
    );
  }
}

/// A compact one-line notice row in the sidebar banner look: icon, short
/// ellipsized text, a hover/long-press [tooltipMessage] over the whole row,
/// and one trailing [action]. Reusable by the next compact sidebar notice.
class CompactNoticeRow extends StatelessWidget {
  const CompactNoticeRow({
    super.key,
    required this.icon,
    required this.text,
    required this.tooltipMessage,
    required this.action,
  });

  final Widget icon;
  final String text;
  final String tooltipMessage;
  final Widget action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // Desktop windows keep the selector-height 28px target; phone-width
    // windows get the standard 44px minimum tap target (the row grows
    // there, never on desktop).
    final compactTarget = MediaQuery.sizeOf(context).width >= 600;
    return Tooltip(
      message: tooltipMessage,
      child: Theme(
        data: theme.copyWith(
          iconButtonTheme: IconButtonThemeData(
            style: IconButton.styleFrom(
              minimumSize: Size(compactTarget ? 28 : 44, compactTarget ? 28 : 44),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              padding: const EdgeInsets.all(4),
            ),
          ),
        ),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: theme.colorScheme.outline.withValues(alpha: 0.4)),
          ),
          child: Row(
            children: [
              icon,
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: theme.colorScheme.onSurfaceVariant, fontSize: 11, height: 1.35),
                ),
              ),
              action,
            ],
          ),
        ),
      ),
    );
  }
}

ReleaseVersion? _tryParseReleaseVersion(String? value) {
  final trimmed = value?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  try {
    return ReleaseVersion.parse(trimmed);
  } catch (_) {
    return null;
  }
}

/// Sidebar notice (card 750): the selected device's Agent is older than this
/// Client. Shown only when the device is online, its version is known
/// (inventory metadata, then capability — the same lookup the update
/// reconnect uses) and parses older than the Client version, and no
/// higher-priority notice owns the slot: the failed-local-update notice and
/// the connection (stale-error) banner both win. Its button runs the shared
/// [DeviceAgentUpdateFlow], which owns the per-device run state this notice
/// only listens to; the notice leaves when the new version reports.
class OldAgentVersionNotice extends StatelessWidget {
  const OldAgentVersionNotice({
    super.key,
    required this.device,
    this.coordinator,
    this.updateFlow,
    this.hasStaleError = false,
  });

  final DeviceConfig device;
  final DeviceConnectionCoordinator? coordinator;
  final DeviceAgentUpdateFlow? updateFlow;

  /// The connection banner is showing for this device.
  final bool hasStaleError;

  void _runUpdate(BuildContext context) {
    final flow = updateFlow;
    if (flow == null || flow.isRunningFor(device.id)) return;
    unawaited(
      flow.update(context: context, device: device, inventory: context.read<DeviceCubit>().agentRepository),
    );
  }

  @override
  Widget build(BuildContext context) {
    final coordinator = this.coordinator;
    if (!device.isOnline || hasStaleError || coordinator == null) {
      return const SizedBox.shrink();
    }
    final flow = updateFlow;
    return StreamBuilder<void>(
      stream: coordinator.changes,
      builder: (context, _) {
        // The failed-local-update notice wins over this one.
        if (coordinator.isLocalCandidate(device) && (coordinator.localAgentLifecycle?.isFailedUpdate ?? false)) {
          return const SizedBox.shrink();
        }
        // The coordinator already knows the local Agent is source-managed,
        // or an update check answered source-managed for this device.
        if (coordinator.isLocalCandidate(device) &&
            coordinator.localAgentLifecycle?.status == AgentLifecycleStatus.sourceManaged) {
          return const SizedBox.shrink();
        }
        if (flow != null && flow.isSourceManagedDevice(device.id)) {
          return const SizedBox.shrink();
        }
        return BlocSelector<DeviceCapabilitiesCubit, DeviceCapabilitiesState, String?>(
          selector: (state) => state.getForAgent(device.id).agentVersion,
          builder: (context, capabilityVersion) {
            final metadataVersion = device.metadata?['version']?.toString().trim();
            final versionText = (metadataVersion != null && metadataVersion.isNotEmpty)
                ? metadataVersion
                : capabilityVersion;
            final agentVersion = _tryParseReleaseVersion(versionText);
            final clientVersion = _tryParseReleaseVersion(coordinator.expectedVersion);
            if (agentVersion == null || clientVersion == null || agentVersion.compareTo(clientVersion) >= 0) {
              return const SizedBox.shrink();
            }
            final theme = Theme.of(context);
            final l10n = AppLocalizations.of(context)!;
            final tooltip =
                '${l10n.agentVersionOlderThanClient(versionText!.trim(), coordinator.expectedVersion)} ${l10n.pressToUpdateAgent}';
            Widget row(BuildContext rowContext, bool busy) => Padding(
              key: const Key('sidebar_old_agent_version_notice'),
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
              child: Semantics(
                container: true,
                liveRegion: true,
                label: tooltip,
                child: CompactNoticeRow(
                  icon: Icon(Icons.warning_amber_outlined, size: 16, color: theme.colorScheme.onSurfaceVariant),
                  text: l10n.agentVersionOldShort,
                  tooltipMessage: tooltip,
                  action: IconButton(
                    key: const Key('sidebar_old_agent_update_button'),
                    onPressed: busy || flow == null ? null : () => _runUpdate(rowContext),
                    iconSize: 16,
                    icon: busy
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.download, size: 16),
                  ),
                ),
              ),
            );
            if (flow == null) return row(context, false);
            return ListenableBuilder(
              listenable: flow,
              builder: (context, _) => row(context, flow.isRunningFor(device.id)),
            );
          },
        );
      },
    );
  }
}

/// Runs a Client-requested agent restart and shows the one failure message.
///
/// The daemon controller already waited for the agent and started the
/// registered service once, so a false result is the final outcome: a slow
/// startup is not reported as a failure, and a real one is not silent.
Future<void> restartLocalAgentWithNotice(
  BuildContext context,
  Future<bool> Function() restart,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final message = AppLocalizations.of(context)!.localAgentRestartFailed;
  if (await restart()) return;
  messenger?.showSnackBar(SnackBar(content: Text(message)));
}
