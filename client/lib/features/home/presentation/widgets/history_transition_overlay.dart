import 'package:flutter/material.dart';

import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// The floating notice shown over the conversation while history transitions.
class HistoryTransitionOverlay extends StatelessWidget {
  final String? error;
  final VoidCallback? onRetry;

  const HistoryTransitionOverlay({this.error, this.onRetry});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final topOffset = MediaQuery.paddingOf(context).top + 64.0;
    return Positioned(
      top: topOffset,
      left: 16,
      right: 16,
      child: Center(
        child: Material(
          key: const Key('history_transition_overlay'),
          color: theme.colorScheme.surfaceContainerHigh,
          elevation: 4,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: error == null
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox.square(
                        dimension: 18,
                        child: AppProgressIndicator(strokeWidth: 2),
                      ),
                      SizedBox(width: 10),
                      Text(
                        AppLocalizations.of(context)!.loadingConversation,
                      ),
                    ],
                  )
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.error_outline_rounded, size: 20),
                      const SizedBox(width: 10),
                      Flexible(
                        child: Text(
                          AppLocalizations.of(
                            context,
                          )!.couldNotLoadConversation,
                        ),
                      ),
                      const SizedBox(width: 8),
                      TextButton(
                        key: const Key('retry_history_load_button'),
                        onPressed: onRetry,
                        child: Text(AppLocalizations.of(context)!.retry),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}
