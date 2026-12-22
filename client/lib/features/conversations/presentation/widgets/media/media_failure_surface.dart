import 'package:flutter/material.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// Temporary conversation media failure.
///
/// It states that the item could not be loaded right now and offers one
/// user-initiated retry. It never retries on its own, so a shared surface cannot
/// amplify demand on the hosted relay.
class TemporaryMediaSurface extends StatelessWidget {
  const TemporaryMediaSurface({
    super.key,
    required this.message,
    required this.retryKey,
    required this.onRetry,
  });

  final String message;

  /// Stable identifier of the retry control, independent of the locale.
  final Key retryKey;

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      constraints: const BoxConstraints(minHeight: 96),
      padding: const EdgeInsets.all(12),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            message,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 4),
          TextButton.icon(
            key: retryKey,
            onPressed: onRetry,
            icon: const Icon(Icons.refresh_rounded, size: 16),
            label: Text(AppLocalizations.of(context)!.retry),
          ),
        ],
      ),
    );
  }
}
