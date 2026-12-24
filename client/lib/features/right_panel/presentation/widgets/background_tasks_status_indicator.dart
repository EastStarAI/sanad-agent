import 'package:flutter/material.dart';

import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// The one-line "what runs and what waits" chip beside the conversation timer.
///
/// It is an entry point of the existing Background tasks tab: it owns no state
/// and starts no request, it only names the two counts and forwards the tap.
/// A zero count is left out, so one count reads alone; the caller decides when
/// there is nothing to show by passing no indicator at all.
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
        message: l10n.openBackgroundTasksTooltip,
        child: InkWell(
          key: const Key('background_tasks_status_indicator'),
          onTap: onTap,
          borderRadius: BorderRadius.circular(999),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: color.withValues(alpha: 0.3)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.notifications_active_outlined, size: 12, color: color),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    label,
                    key: const Key('background_tasks_status_indicator_text'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.text(
                      context,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: color,
                    ),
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
