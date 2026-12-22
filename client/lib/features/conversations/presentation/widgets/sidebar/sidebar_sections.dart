import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/core/navigation/device_product_surface.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/l10n/app_localizations.dart';


import '../../../../devices/domain/models/device_config.dart';
import '../../../domain/models/conversation_resource_state.dart';
import '../../../domain/models/device_workspace.dart';
import '../../../domain/models/sidebar_conversation_group.dart';
import 'sidebar_conversation_row.dart';
import 'sidebar_workspace_group_tile.dart';

/// The "Workspaces" heading and its list of workspace group tiles (Plan 32c).
///
/// This is a layout/heading container. It owns no state beyond the section
/// heading and the create-workspace plus button. Each workspace tile is an
/// independent rebuild unit.
class SidebarWorkspacesSection extends StatelessWidget {
  final List<DeviceWorkspace> workspaces;
  final List<Widget> workspaceTiles;
  final ConversationResourceState workspacesState;
  final bool isDrawerMode;

  final VoidCallback onCreateWorkspace;
  final VoidCallback onRetryWorkspaces;

  @visibleForTesting
  static VoidCallback? debugOnBuild;

  const SidebarWorkspacesSection({
    super.key,
    required this.workspaces,
    required this.workspaceTiles,
    required this.workspacesState,
    required this.onCreateWorkspace,
    required this.onRetryWorkspaces,
    this.isDrawerMode = false,
  });

  @override
  Widget build(BuildContext context) {
    assert(() {
      debugOnBuild?.call();
      return true;
    }());
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            8,
            4,
            8,
            4,
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  AppLocalizations.of(context)!.workspacesSection,
                  style: TextStyle(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.4,
                  ),
                ),
              ),
              IconButton(
                key: const Key('sidebar_create_workspace_btn'),
                tooltip: AppLocalizations.of(context)!.createWorkspace,
                icon: Icon(
                  Icons.create_new_folder_outlined,
                  size: 16,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                onPressed: onCreateWorkspace,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(
                  minWidth: 32,
                  minHeight: 32,
                ),
              ),
            ],
          ),
        ),
        _SectionStatusInline(
          state: workspacesState,
          isDrawerMode: isDrawerMode,
          staleLabel: AppLocalizations.of(context)!.couldNotRefreshWorkspaces,
          onRetry: onRetryWorkspaces,
        ),
        if (workspaces.isEmpty && workspacesState == ConversationResourceState.loading)
          Padding(
            padding: const EdgeInsets.all(16),
            child: const Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: AppProgressIndicator(strokeWidth: 2),
              ),
            ),
          )
        else if (workspaces.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text(
              AppLocalizations.of(context)!.noWorkspaces,
              style: TextStyle(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.38),
                fontSize: 11,
              ),
            ),
          )
        else
          ...workspaceTiles,
      ],
    );
  }
}

/// The "Conversations" section for unscoped sessions (no workspace) (Plan 32c).
///
/// Mirrors [SidebarWorkspacesSection] but has no expansion toggle (always
/// visible). Its heading plus button starts a New Conversation with no
/// workspace binding.
class SidebarUnscopedConversationsSection extends StatelessWidget {
  final DeviceConfig device;
  final SidebarConversationGroup? group;
  final bool isDrawerMode;

  final VoidCallback onLoadMore;
  final VoidCallback onRetry;
  final VoidCallback onNewConversation;
  final void Function(SessionRef session) onSessionSelected;

  @visibleForTesting
  static VoidCallback? debugOnBuild;

  const SidebarUnscopedConversationsSection({
    super.key,
    required this.device,
    required this.group,
    required this.onLoadMore,
    required this.onRetry,
    required this.onNewConversation,
    required this.onSessionSelected,
    this.isDrawerMode = false,
  });

  @override
  Widget build(BuildContext context) {
    assert(() {
      debugOnBuild?.call();
      return true;
    }());
    final theme = Theme.of(context);
    final sessions = group?.sessions ?? const [];
    final state = group?.state ?? ConversationResourceState.notLoaded;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            8,
            12,
            8,
            4,
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  AppLocalizations.of(context)!.conversationsSection,
                  style: TextStyle(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.4,
                  ),
                ),
              ),
              IconButton(
                key: const Key('sidebar_new_unscoped_conversation_btn'),
                tooltip: AppLocalizations.of(
                  context,
                )!.newConversationWithoutWorkspace,
                icon: Icon(
                  Icons.add,
                  size: 16,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                onPressed: onNewConversation,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(
                  minWidth: 32,
                  minHeight: 32,
                ),
              ),
            ],
          ),
        ),
        _SectionStatusInline(
          state: state,
          isDrawerMode: isDrawerMode,
          staleLabel: 'Could not refresh conversations',
          onRetry: onRetry,
        ),
        if (state == ConversationResourceState.loading && sessions.isEmpty)
          Padding(
            padding: const EdgeInsets.all(16),
            child: const Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: AppProgressIndicator(strokeWidth: 2),
              ),
            ),
          )
        else if (sessions.isEmpty && state != ConversationResourceState.notLoaded)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text(
              AppLocalizations.of(context)!.noConversations,
              style: TextStyle(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.38),
                fontSize: 11,
              ),
            ),
          )
        else
          AnimatedListDiffColumn(
            itemIds: sessions.map((session) => session.id).toList(growable: false),
            children: [
              for (final session in sessions)
                SidebarConversationRow(
                  key: ValueKey('unscoped:${session.id}'),
                  device: device,
                  session: session,
                  isDrawerMode: isDrawerMode,
                  onSelected: () => onSessionSelected(SessionRef(id: session.id)),
                ),
            ],
          ),
        if (group?.hasMore ?? false)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
            child: TextButton.icon(
              key: const ValueKey('unscoped-load-more'),
              onPressed: onLoadMore,
              iconAlignment: IconAlignment.end,
              icon: Icon(Icons.expand_more, size: 16, color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.5)),
              label: Text(
                group!.isLoadingMore ? AppLocalizations.of(context)!.loading : AppLocalizations.of(context)!.loadMore,
                style: TextStyle(
                  fontSize: 11,
                  color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
                ),
              ),
              style: TextButton.styleFrom(
                minimumSize: const Size(double.infinity, 36),
                alignment: AlignmentDirectional.centerStart,
                padding: const EdgeInsets.only(
                  left: 25,
                  right: 8,
                  top: 6,
                  bottom: 6,
                ),
                tapTargetSize: MaterialTapTargetSize.padded,
              ),
            ),
          ),
      ],
    );
  }
}

class _SectionStatusInline extends StatelessWidget {
  final ConversationResourceState state;
  final bool isDrawerMode;
  final String staleLabel;
  final VoidCallback onRetry;

  const _SectionStatusInline({
    required this.state,
    required this.isDrawerMode,
    required this.staleLabel,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    if (state != ConversationResourceState.staleError) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        8,
        0,
        8,
        4,
      ),
      child: Row(
        children: [
          Icon(
            Icons.info_outline,
            size: 14,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              staleLabel,
              style: TextStyle(
                color: theme.colorScheme.onSurfaceVariant,
                fontSize: 10,
              ),
            ),
          ),
          TextButton(
            onPressed: onRetry,
            style: TextButton.styleFrom(
              minimumSize: const Size(44, 32),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              tapTargetSize: MaterialTapTargetSize.padded,
            ),
            child: Text(AppLocalizations.of(context)!.retry),
          ),
        ],
      ),
    );
  }
}

/// The `Schedules` row of the device sidebar (Task 139 C1, S12).
///
/// Schedules are a standalone device page, so the sidebar carries one product
/// row above the conversation sections. It is a navigation intent only: the page
/// owns its reads, and this row never asks the Agent for anything.
class SidebarSchedulesRow extends StatelessWidget {
  final VoidCallback onOpen;

  const SidebarSchedulesRow({super.key, required this.onOpen});

  @override
  Widget build(BuildContext context) => SidebarProductRow(
    rowKey: const Key('schedules_sidebar_row'),
    icon: Symbols.calendar_month,
    label: AppLocalizations.of(context)!.schedules,
    selected:
        DeviceProductSurfaceScope.of(context) == DeviceProductSurface.schedules,
    onTap: onOpen,
  );
}

/// The `Capabilities` row of the device sidebar.
///
/// It opens the same capabilities page Settings hosts, inside the main pane and
/// on its Connectors tab, so the page has one entry in the device chrome
/// instead of a second navigation tile in Settings.
class SidebarCapabilitiesRow extends StatelessWidget {
  final VoidCallback onOpen;

  const SidebarCapabilitiesRow({super.key, required this.onOpen});

  @override
  Widget build(BuildContext context) => SidebarProductRow(
    rowKey: const Key('capabilities_sidebar_row'),
    icon: Symbols.extension,
    label: AppLocalizations.of(context)!.capabilities,
    selected: DeviceProductSurfaceScope.of(context) ==
        DeviceProductSurface.capabilities,
    onTap: onOpen,
  );
}

/// One product navigation row of the sidebar.
///
/// Schedule and Capabilities share this exact design so the fixed top section
/// reads as one group instead of two one-off buttons.
class SidebarProductRow extends StatelessWidget {
  final Key rowKey;
  final IconData icon;
  final String label;

  /// Whether this product surface owns the main pane right now.
  final bool selected;

  final VoidCallback onTap;

  const SidebarProductRow({
    super.key,
    required this.rowKey,
    required this.icon,
    required this.label,
    required this.onTap,
    this.selected = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 0, vertical: 0),
      child: Semantics(
        button: true,
        selected: selected,
        child: Material(
          key: rowKey,
          color: selected
              ? theme.colorScheme.surfaceContainer
              : Colors.transparent,
          borderRadius: BorderRadius.circular(6),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            hoverColor: theme.colorScheme.surfaceContainer.withValues(alpha: 0.8),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              child: Row(
                children: [
                  Icon(
                    icon,
                    size: 16,
                    color: selected
                        ? theme.colorScheme.onSurface
                        : theme.colorScheme.onSurface.withValues(alpha: 0.5),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      label,
                      style: TextStyle(
                        color: theme.colorScheme.onSurface,
                        fontSize: 12,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
