import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../../../../l10n/app_localizations.dart';
import '../../bloc/recent_conversations_state.dart';
import 'recent_conversation_row.dart';

/// The cross-device switcher surface.
///
/// Presentation only: it renders the highlighted row and reports the row the
/// user picked. Reveal, cycling, and commit stay with the host so one state
/// machine owns the keyboard contract.
class RecentSwitcherOverlay extends StatelessWidget {
  final RecentConversationsState state;

  /// Index into [RecentConversationsState.windowItems].
  final int highlightedIndex;

  final bool isCompact;
  final ValueChanged<int> onSelected;
  final VoidCallback onDismiss;

  const RecentSwitcherOverlay({
    super.key,
    required this.state,
    required this.highlightedIndex,
    required this.isCompact,
    required this.onSelected,
    required this.onDismiss,
  });

  static const double desktopMaxWidth = 560;
  static const double desktopMaxHeight = 420;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    final items = state.windowItems;
    final height = MediaQuery.sizeOf(context).height;

    return Positioned.fill(
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              key: const Key('recent_switcher_barrier'),
              behavior: HitTestBehavior.opaque,
              onTap: onDismiss,
              child: ColoredBox(color: Colors.black.withValues(alpha: 0.16)),
            ),
          ),
          Align(
            alignment: isCompact ? Alignment.bottomCenter : Alignment.topCenter,
            child: Padding(
              padding: isCompact
                  ? EdgeInsets.zero
                  : const EdgeInsets.only(top: 96),
              child: Material(
                key: const Key('recent_switcher_panel'),
                elevation: 14,
                color: theme.colorScheme.surface,
                borderRadius: isCompact
                    ? const BorderRadius.vertical(top: Radius.circular(16))
                    : BorderRadius.circular(12),
                clipBehavior: Clip.antiAlias,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: isCompact ? double.infinity : desktopMaxWidth,
                    maxHeight: isCompact ? height * 0.7 : desktopMaxHeight,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _Header(isLoading: state.isLoading, count: items.length),
                      const Divider(height: 1),
                      Flexible(
                        child: items.isEmpty
                            ? Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 24,
                                ),
                                child: Text(
                                  // An empty list the device failed to refresh is
                                  // not "no conversations": say so instead of
                                  // letting a stale answer read as an empty one.
                                  state.hasFailedFetch
                                      ? l10n.conversationsUnavailable
                                      : l10n.noRecentConversations,
                                  key: state.hasFailedFetch
                                      ? const Key('recent_switcher_unavailable')
                                      : const Key('recent_switcher_empty'),
                                  style: TextStyle(
                                    color: theme.colorScheme.onSurfaceVariant,
                                    fontSize: 12,
                                  ),
                                ),
                              )
                            : ListView.builder(
                                key: const Key('recent_switcher_list'),
                                shrinkWrap: true,
                                padding: const EdgeInsets.symmetric(
                                  vertical: 4,
                                ),
                                itemCount: items.length,
                                itemBuilder: (context, index) {
                                  final entry = items[index];
                                  return RecentConversationAttentionRow(
                                    key: ValueKey(
                                      'recent_conversation_row:${entry.deviceId}:${entry.conversationId}',
                                    ),
                                    entry: entry,
                                    isHighlighted: index == highlightedIndex,
                                    showDeviceName: true,
                                    showWorkspaceName: true,
                                    onTap: () => onSelected(index),
                                  );
                                },
                              ),
                      ),
                      _Hint(isCompact: isCompact),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  final bool isLoading;
  final int count;

  const _Header({required this.isLoading, required this.count});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      child: Row(
        children: [
          Icon(
            Symbols.history,
            size: 15,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              l10n.allDevices,
              key: const Key('recent_switcher_title'),
              style: TextStyle(
                color: theme.colorScheme.onSurface,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (isLoading)
            SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(
                strokeWidth: 1.5,
                valueColor: AlwaysStoppedAnimation(
                  theme.colorScheme.onSurfaceVariant,
                ),
              ),
            )
          else
            Text(
              '$count',
              style: TextStyle(
                color: theme.colorScheme.onSurfaceVariant,
                fontSize: 10,
              ),
            ),
        ],
      ),
    );
  }
}

class _Hint extends StatelessWidget {
  final bool isCompact;

  const _Hint({required this.isCompact});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    if (isCompact) {
      return Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).padding.bottom + 8,
        ),
        child: const SizedBox(height: 1),
      );
    }
    return Container(
      key: const Key('recent_switcher_hint'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(
            color: theme.colorScheme.outline.withValues(alpha: 0.2),
          ),
        ),
      ),
      child: Text(
        l10n.recentSwitcherHint,
        style: TextStyle(
          color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.85),
          fontSize: 10,
        ),
      ),
    );
  }
}
