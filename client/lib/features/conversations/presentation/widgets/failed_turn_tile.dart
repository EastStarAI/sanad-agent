import 'package:flutter/material.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// Read-only failed-turn card for durable display-only `failed_turn` rows.
///
/// The daemon-owned message is primary; the optional provider message is
/// secondary. Only the latest active root may Retry or Change model/provider.
class FailedTurnTile extends StatelessWidget {
  final CanonicalEvent event;
  final bool isLatestRoot;
  final bool isReplayPending;
  final Future<void> Function()? onRetry;
  final Future<void> Function()? onChangeModelProvider;

  const FailedTurnTile({
    super.key,
    required this.event,
    required this.isLatestRoot,
    this.isReplayPending = false,
    this.onRetry,
    this.onChangeModelProvider,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final title = event.failedTurnTitle.isNotEmpty ? event.failedTurnTitle : l10n.failedTurnTitle;
    final message = event.failedTurnMessage.isNotEmpty ? event.failedTurnMessage : event.text;
    final providerMessage = event.failedTurnProviderMessage;
    final canRetry = isLatestRoot && event.failedTurnRetryable && onRetry != null;
    final canChangeProvider =
        isLatestRoot && event.failedTurnActions.contains('change_provider') && onChangeModelProvider != null;
    final showsActions = canRetry || canChangeProvider;

    return Container(
      key: Key('failed_turn_card_${event.id}'),
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colorScheme.errorContainer.withValues(alpha: 0.22),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colorScheme.error.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.error_outline, size: 18, color: colorScheme.error),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  key: Key('failed_turn_title_${event.id}'),
                  style: AppTypography.text(
                    context,
                    color: colorScheme.onSurface,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          if (message.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            SelectionArea(
              child: Text(
                message,
                key: Key('failed_turn_message_${event.id}'),
                style: AppTypography.text(
                  context,
                  color: colorScheme.onSurface,
                  fontSize: 13,
                  height: 1.4,
                ),
              ),
            ),
          ],
          if (providerMessage != null) ...[
            const SizedBox(height: 8),
            Text(
              l10n.failedTurnProviderMessageLabel,
              key: Key('failed_turn_provider_label_${event.id}'),
              style: AppTypography.text(
                context,
                color: colorScheme.onSurfaceVariant,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 2),
            SelectionArea(
              child: Text(
                providerMessage,
                key: Key('failed_turn_provider_message_${event.id}'),
                style: AppTypography.text(
                  context,
                  color: colorScheme.onSurfaceVariant,
                  fontSize: 12,
                  height: 1.4,
                ),
              ),
            ),
          ],
          if (showsActions) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (canRetry)
                  OutlinedButton.icon(
                    key: Key('failed_turn_retry_button_${event.id}'),
                    onPressed: isReplayPending ? null : () => onRetry!.call(),
                    icon: isReplayPending
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: AppProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh, size: 16),
                    label: Text(l10n.failedTurnRetry),
                  ),
                if (canChangeProvider)
                  OutlinedButton.icon(
                    key: Key(
                      'failed_turn_change_provider_button_${event.id}',
                    ),
                    onPressed: isReplayPending ? null : () => onChangeModelProvider!.call(),
                    icon: const Icon(Icons.swap_horiz, size: 16),
                    label: Text(l10n.failedTurnChangeProvider),
                  ),
              ],
            ),
          ],
          if (!isLatestRoot) ...[
            const SizedBox(height: 8),
            Tooltip(
              message: l10n.failedTurnActionsUnavailable,
              child: Text(
                l10n.failedTurnActionsUnavailable,
                key: Key('failed_turn_actions_unavailable_${event.id}'),
                style: AppTypography.text(
                  context,
                  color: colorScheme.onSurfaceVariant,
                  fontSize: 12,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
