import 'package:flutter/material.dart';

import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// The compact "what runs and what waits" pill beside the conversation timer.
///
/// It shows only an icon and its count for each non-zero group, with the full
/// localized sentence in the tooltip and semantics. It is an entry point of
/// the existing Background tasks tab: it owns no state and starts no request.
class BackgroundTasksStatusIndicator extends StatelessWidget {
  const BackgroundTasksStatusIndicator({
    super.key,
    required this.runningCount,
    required this.waitingCount,
    this.onTap,
  });

  /// Calls still running in the background.
  final int runningCount;

  /// Requests waiting for an answer.
  final int waitingCount;

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final color = theme.colorScheme.primary;
    final parts = <String>[
      if (runningCount > 0) l10n.backgroundTasksRunningInBackground(runningCount),
      if (waitingCount > 0) l10n.backgroundTasksWaitingForYou(waitingCount),
    ];
    if (parts.isEmpty) return const SizedBox.shrink();
    final label = parts.join(l10n.backgroundTasksIndicatorSeparator);

    return Semantics(
      button: onTap != null,
      label: label,
      child: Tooltip(
        message: label,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            key: const Key('background_tasks_status_indicator'),
            onTap: onTap,
            borderRadius: BorderRadius.circular(999),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: color.withValues(alpha: 0.3)),
              ),
              child: ExcludeSemantics(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (runningCount > 0)
                      _countChip(
                        context,
                        key: const Key('background_tasks_status_indicator_running_count'),
                        icon: Icons.sync_rounded,
                        count: runningCount,
                        color: color,
                      ),
                    if (runningCount > 0 && waitingCount > 0) const SizedBox(width: 8),
                    if (waitingCount > 0)
                      _countChip(
                        context,
                        key: const Key('background_tasks_status_indicator_waiting_count'),
                        icon: Icons.front_hand_outlined,
                        count: waitingCount,
                        color: color,
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _countChip(
    BuildContext context, {
    required Key key,
    required IconData icon,
    required int count,
    required Color color,
  }) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 13, color: color),
        const SizedBox(width: 3),
        Text(
          count.toString(),
          key: key,
          style: AppTypography.text(
            context,
            fontSize: 11,
            fontWeight: FontWeight.w600,
            height: 1.2,
            color: color,
          ),
        ),
      ],
    );
  }
}
