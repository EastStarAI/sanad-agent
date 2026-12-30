import 'dart:async';

import 'package:flutter/material.dart';
import 'package:sanad_client/features/devices/data/daemon/local_daemon_controller.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// Informational notice for the local agent's last lifecycle outcome.
///
/// Renders when an installed agent newer than this client was kept and is in
/// use, and when a startup update failed while the old agent kept running
/// (with a retry that reruns the same pairing update). Every other outcome
/// renders nothing; with no agent running the caller's offline surface
/// stands as it is.
class LocalAgentLifecycleNotice extends StatefulWidget {
  const LocalAgentLifecycleNotice({super.key, required this.coordinator});

  final DeviceConnectionCoordinator coordinator;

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
      await widget.coordinator.ensureLocalConnection();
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

    final runningVersion = result.agentVersion;
    if (result.isSuccess || runningVersion == null || runningVersion.isEmpty) {
      return const SizedBox.shrink();
    }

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
