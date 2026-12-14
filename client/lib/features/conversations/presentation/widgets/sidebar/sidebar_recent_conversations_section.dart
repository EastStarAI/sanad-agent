import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../../l10n/app_localizations.dart';
import '../../../../devices/domain/models/device_config.dart';
import '../../../domain/models/recent_conversation.dart';
import '../../bloc/session_cubit.dart';
import '../../bloc/session_state.dart';
import '../recent/recent_conversation_row.dart';

/// Flat "all conversations" body for one device.
///
/// Read-only by design: selecting a row navigates, nothing is renamed or
/// deleted here, and the workspace tree keeps those affordances. Every
/// conversation appears exactly once because this body replaces the tree
/// instead of being stacked above it.
class SidebarRecentConversationsSection extends StatelessWidget {
  final DeviceConfig device;
  final List<RecentConversation> items;
  final bool isLoading;
  final bool hasError;
  final bool isDrawerMode;
  final VoidCallback onRetry;
  final ValueChanged<RecentConversation> onSelected;

  const SidebarRecentConversationsSection({
    super.key,
    required this.device,
    required this.items,
    required this.onSelected,
    required this.onRetry,
    this.isLoading = false,
    this.hasError = false,
    this.isDrawerMode = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;

    if (items.isEmpty) {
      if (isLoading) {
        return const Padding(
          padding: EdgeInsets.symmetric(vertical: 18),
          child: Center(
            child: SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        );
      }
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Expanded(
              child: Text(
                hasError
                    ? l10n.conversationsUnavailable
                    : l10n.noRecentConversations,
                key: const Key('sidebar_recent_empty'),
                style: TextStyle(
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.45),
                  fontSize: 11,
                ),
              ),
            ),
            if (hasError)
              TextButton(
                key: const Key('sidebar_recent_retry'),
                onPressed: onRetry,
                style: TextButton.styleFrom(
                  minimumSize: const Size(44, 28),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                child: Text(l10n.retry, style: const TextStyle(fontSize: 11)),
              ),
          ],
        ),
      );
    }

    return BlocSelector<SessionCubit, SessionState, String?>(
      selector: (state) => state.selectedSession?.id,
      builder: (context, selectedSessionId) {
        return Column(
          key: const Key('sidebar_recent_list'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final entry in items)
              RecentConversationAttentionRow(
                key: ValueKey(
                  'sidebar_recent_row:${entry.deviceId}:${entry.conversationId}',
                ),
                entry: entry,
                showDeviceName: false,
                showWorkspaceName: true,
                isCompact: isDrawerMode,
                isHighlighted: selectedSessionId == entry.conversationId,
                onTap: () => onSelected(entry),
              ),
            if (hasError)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 4,
                ),
                child: Text(
                  l10n.conversationsUnavailable,
                  style: TextStyle(
                    color: theme.colorScheme.onSurfaceVariant.withValues(
                      alpha: 0.6,
                    ),
                    fontSize: 10,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
