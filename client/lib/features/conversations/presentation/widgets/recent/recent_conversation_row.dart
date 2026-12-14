import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../../l10n/app_localizations.dart';
import '../../../../../features/devices/presentation/widgets/device_identity.dart';
import '../../../domain/models/recent_conversation.dart';
import '../../../domain/models/session_attention_state.dart';
import '../../bloc/session_cubit.dart';
import '../../bloc/session_state.dart';
import '../../utils/text_utils.dart';
import '../conversation_state_indicator.dart';
import '../sidebar/sidebar_conversation_row.dart' show formatCompactRelativeTime;

/// One recent conversation row, shared by the cross-device switcher and the
/// sidebar "all conversations" view.
///
/// The two surfaces differ only in which metadata they reveal: the switcher
/// names the owning device, the sidebar view does not, because it is already
/// scoped to one device. The row itself stays one implementation so both
/// surfaces keep the same order, density, and disabled semantics.
///
/// The leading slot is the conversation-state vocabulary
/// ([ConversationStateIndicator]) — the same widget, colours and icon sizes the
/// sidebar conversation rows use — so a session waiting for an answer, a
/// permission decision, a queue slot or a running turn is visible in the window
/// at a glance. The device segment is [DeviceIdentity], so the operating-system
/// glyph and the reachability colour match the sidebar header instead of being
/// re-derived here.
class RecentConversationRow extends StatelessWidget {
  final RecentConversation entry;
  final bool isHighlighted;
  final bool showDeviceName;
  final bool showWorkspaceName;

  /// Kept for touch layouts: a taller row keeps the same anatomy.
  final bool isCompact;

  /// The owning session's attention snapshot, when the caller has one. Null
  /// renders no state, exactly like a normal session.
  final SessionAttentionState? attention;

  final VoidCallback? onTap;

  const RecentConversationRow({
    super.key,
    required this.entry,
    this.isHighlighted = false,
    this.showDeviceName = false,
    this.showWorkspaceName = true,
    this.isCompact = false,
    this.attention,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    final title = entry.session.title.replaceAll(RegExp(r'\n'), ' ').trim();
    final isPlaceholder =
        title.isEmpty ||
        entry.session.isIdentityPlaceholder ||
        title == 'New Chat';
    final displayTitle = isPlaceholder ? l10n.untitledConversation : title;
    final workspaceLabel = showWorkspaceName ? entry.workspaceName : '';
    final metaStyle = TextStyle(
      color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.75),
      fontSize: 10,
    );
    final separator = Text(' · ', style: metaStyle);

    final row = Container(
      margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: isHighlighted
            ? theme.colorScheme.surfaceContainer
            : Colors.transparent,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(6),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: entry.deviceOnline ? onTap : null,
          hoverColor: theme.colorScheme.surfaceContainer.withValues(alpha: 0.8),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: 8,
              vertical: isCompact ? 8 : 5,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ConversationStateIndicator(attention: attention),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        displayTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textDirection: TextUtils.getTextDirection(displayTitle),
                        style: TextStyle(
                          color: entry.deviceOnline
                              ? theme.colorScheme.onSurface
                              : theme.colorScheme.onSurface.withValues(
                                  alpha: 0.55,
                                ),
                          fontSize: 12,
                          fontStyle: isPlaceholder
                              ? FontStyle.italic
                              : FontStyle.normal,
                          fontWeight: isHighlighted
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Row(
                        children: [
                          Text(
                            formatCompactRelativeTime(
                              entry.recency,
                              localeOverride: Localizations.localeOf(context),
                            ),
                            style: metaStyle,
                          ),
                          if (showDeviceName) ...[
                            separator,
                            Flexible(
                              child: DeviceIdentity(
                                device: entry.device,
                                iconSize: 11,
                                dotSize: 5,
                                nameGap: 4,
                                dotGap: 4,
                                nameStyle: metaStyle,
                                nameDirection: TextUtils.getTextDirection(
                                  entry.deviceName,
                                ),
                                dotKey: ValueKey(
                                  'recent_device_status_dot:${entry.deviceId}',
                                ),
                              ),
                            ),
                          ],
                          if (workspaceLabel.isNotEmpty) ...[
                            separator,
                            Flexible(
                              child: Text(
                                workspaceLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: metaStyle,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
                if (!entry.deviceOnline)
                  Padding(
                    padding: const EdgeInsets.only(left: 6, top: 1),
                    child: Text(
                      l10n.deviceOffline,
                      style: TextStyle(
                        color: theme.colorScheme.onSurfaceVariant.withValues(
                          alpha: 0.7,
                        ),
                        fontSize: 10,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );

    return Semantics(
      button: true,
      selected: isHighlighted,
      enabled: entry.deviceOnline,
      label: showDeviceName
          ? '${entry.session.title}, ${entry.deviceName}'
          : entry.session.title,
      child: row,
    );
  }
}

/// [RecentConversationRow] bound to the live attention snapshot of its session.
///
/// Both the cross-device window and the sidebar's "all conversations" list use
/// this binding, so neither surface decides which state to pass and the two
/// cannot show different states for the same session.
class RecentConversationAttentionRow extends StatelessWidget {
  final RecentConversation entry;
  final bool isHighlighted;
  final bool showDeviceName;
  final bool showWorkspaceName;
  final bool isCompact;
  final VoidCallback? onTap;

  const RecentConversationAttentionRow({
    super.key,
    required this.entry,
    this.isHighlighted = false,
    this.showDeviceName = false,
    this.showWorkspaceName = true,
    this.isCompact = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return BlocSelector<SessionCubit, SessionState, SessionAttentionState?>(
      selector: (state) =>
          state.attentionStateFor(entry.deviceId, entry.conversationId),
      builder: (context, attention) => RecentConversationRow(
        entry: entry,
        isHighlighted: isHighlighted,
        showDeviceName: showDeviceName,
        showWorkspaceName: showWorkspaceName,
        isCompact: isCompact,
        attention: attention,
        onTap: onTap,
      ),
    );
  }
}
