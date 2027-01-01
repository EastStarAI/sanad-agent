import 'package:flutter/material.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_helpers.dart';
import 'package:sanad_client/shared/widgets/app_menu.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';
import 'package:sanad_client/utils/app_platform.dart';

/// Workspace selector chip: the active workspace label, its loading or locked
/// state, and the workspace menu.
///
/// The chip is deliberately state-agnostic: it reads no cubit and owns no
/// selection. A caller supplies the workspace list it already holds plus the
/// current selection, and receives the user's intent through the callbacks
/// below. That lets the conversation composer and the schedule form share one
/// selector over their own state instead of forking a copy.
class ComposerWorkspaceChip extends StatelessWidget {
  /// Menu value that creates a new workspace folder.
  static const String addNewWorkspaceMenuValue = '__add_new_workspace__';

  /// Menu value that clears the current workspace selection.
  static const String clearWorkspaceMenuValue = '__clear_workspace__';

  final List<DeviceWorkspace> availableWorkspaces;
  final DeviceWorkspace? selectedWorkspace;
  final bool isLoadingWorkspaces;

  /// Whether the caller's flow cannot continue without a workspace, which
  /// marks the empty selection as an error.
  final bool requiresWorkspace;

  /// Whether an active device can accept a workspace selection at all.
  final bool hasActiveAgent;

  /// Whether the current selection is owned by something other than this chip
  /// (a bound conversation session), which makes the chip read-only.
  final bool isLocked;

  final Color chipBgColor;
  final Color borderColor;
  final Color dimTextColor;

  /// Whether opening the menu hides the mobile software keyboard first.
  ///
  /// The composer opts in; other placements keep the keyboard.
  final bool dismissComposerKeyboardOnOpen;

  /// Loads the workspace list. Called from the menu's open hook only when the
  /// caller holds no workspace and is not already loading.
  final VoidCallback onRefreshWorkspaces;

  final ValueChanged<DeviceWorkspace> onWorkspaceSelected;
  final VoidCallback onWorkspaceCleared;

  /// Opens the caller's create-workspace flow for its active device.
  final VoidCallback onAddNewWorkspace;

  /// Session, workspace and device the menu belongs to.
  final Object? menuScope;

  const ComposerWorkspaceChip({
    super.key,
    required this.availableWorkspaces,
    required this.selectedWorkspace,
    required this.isLoadingWorkspaces,
    required this.requiresWorkspace,
    required this.hasActiveAgent,
    required this.isLocked,
    required this.chipBgColor,
    required this.borderColor,
    required this.dimTextColor,
    required this.onRefreshWorkspaces,
    required this.onWorkspaceSelected,
    required this.onWorkspaceCleared,
    required this.onAddNewWorkspace,
    this.dismissComposerKeyboardOnOpen = false,
    this.menuScope,
  });

  @override
  Widget build(BuildContext context) {
    final label = selectedWorkspace?.name ?? (requiresWorkspace ? 'Choose Workspace' : 'Workspace');
    final color = selectedWorkspace == null && requiresWorkspace
        ? Theme.of(context).colorScheme.error.withValues(alpha: 0.9)
        : dimTextColor;

    return AppMenuButton<String>(
      key: const Key('workspace_selector_btn'),
      requestFocus: AppPlatform.isMobile ? false : null,
      tooltip: isLocked
          ? AppLocalizations.of(context)!.workspaceLockedForSession
          : AppLocalizations.of(context)!.selectWorkspace,
      enabled: !isLocked && hasActiveAgent,
      scope: menuScope,
      offset: const Offset(0, 32),
      onOpened: () {
        if (dismissComposerKeyboardOnOpen) dismissComposerKeyboardForOverlay(context);
        if (availableWorkspaces.isEmpty && !isLoadingWorkspaces) {
          onRefreshWorkspaces();
        }
      },
      menuBuilder: (context) {
        final l10n = AppLocalizations.of(context)!;
        final muted = AppGlass.mutedInk(context);
        return AppMenu<String>(
          showCheckSlot: true,
          entries: [
            for (final workspace in availableWorkspaces)
              AppMenuItem<String>(
                key: Key('workspace_item_${workspace.id}'),
                value: workspace.id,
                label: workspace.name,
                leading: Icon(Icons.folder_outlined, size: 20, color: muted),
                details: [AppMenuDetail(workspace.path)],
                selected: workspace.id == selectedWorkspace?.id,
              ),
            if (!requiresWorkspace && selectedWorkspace != null) ...[
              AppMenuItem<String>(
                value: clearWorkspaceMenuValue,
                label: l10n.noWorkspace,
                leading: Icon(Icons.close, size: 20, color: muted),
              ),
              const AppMenuDivider<String>(),
            ],
            AppMenuItem<String>(
              value: addNewWorkspaceMenuValue,
              label: l10n.addNewWorkspace,
              leading: Icon(Icons.create_new_folder_outlined, size: 20, color: muted),
            ),
          ],
        );
      },
      onSelected: (value) {
        if (value == addNewWorkspaceMenuValue) {
          onAddNewWorkspace();
          return;
        }

        if (value == clearWorkspaceMenuValue) {
          onWorkspaceCleared();
          return;
        }

        for (final workspace in availableWorkspaces) {
          if (workspace.id == value) {
            onWorkspaceSelected(workspace);
            return;
          }
        }
      },
      child: _buildChip(
        context,
        Icons.folder_outlined,
        label,
        color: color,
        trailing: isLoadingWorkspaces
            ? Container(
                width: 12,
                height: 12,
                margin: const EdgeInsets.only(left: 6),
                child: const AppProgressIndicator(strokeWidth: 1.5),
              )
            : isLocked
            ? Container(
                margin: const EdgeInsets.only(left: 6),
                child: Icon(Icons.lock_outline, size: 12, color: dimTextColor),
              )
            : Container(
                margin: const EdgeInsets.only(left: 6),
                child: Icon(Icons.keyboard_arrow_down, size: 12, color: dimTextColor),
              ),
      ),
    );
  }

  Widget _buildChip(
    BuildContext context,
    IconData icon,
    String label, {
    Color? color,
    Widget? trailing,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: chipBgColor,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: borderColor),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color ?? dimTextColor),
          const SizedBox(width: 6),
          Text(
            label,
            style: AppTypography.text(context,
              color: color ?? Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.8),
              fontSize: 12,
              fontWeight: FontWeight.w400,
            ),
          ),
          if (trailing != null) trailing,
        ],
      ),
    );
  }
}
