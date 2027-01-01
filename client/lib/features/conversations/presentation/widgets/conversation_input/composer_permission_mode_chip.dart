import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/core/theme/app_color_scheme.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_workspace_coordinator.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_helpers.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/app_menu.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:sanad_client/utils/toast_utils.dart';

/// Permission-mode selector chip with its approval-gated menu.
class ComposerPermissionModeChip extends StatelessWidget {
  final WorkspacePermissionMode permissionMode;
  final bool isLoadingPermissionMode;
  final Color dimTextColor;
  final Color chipBgColor;
  final Color borderColor;
  final Future<bool> Function() onConfirmFullAccess;
  final String? workspacePath;

  /// The target this menu acts on; it closes and the confirmation writes
  /// nothing when any of them changes.
  final String? deviceId;
  final String? sessionId;
  final String? workspaceId;

  /// Narrow rows show only the shield; the menu and wide rows keep the words.
  final bool iconOnly;

  const ComposerPermissionModeChip({
    required this.permissionMode,
    required this.isLoadingPermissionMode,
    required this.dimTextColor,
    required this.chipBgColor,
    required this.borderColor,
    required this.onConfirmFullAccess,
    this.workspacePath,
    this.deviceId,
    this.sessionId,
    this.workspaceId,
    this.iconOnly = false,
  });

  Object get _target => (deviceId, sessionId, workspaceId, workspacePath?.trim());

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    // A pending reload keeps the previous mode visible; the menu is disabled
    // until the new mode arrives.
    final label = l10n != null ? _modeLabel(permissionMode, l10n) : permissionMode.value;
    final path = workspacePath?.trim();
    final tooltipText = path != null && path.isNotEmpty
        ? (l10n != null
              ? l10n.workspacePermissionModeTooltipWithRoot(
                  _modeLabel(permissionMode, l10n),
                  path,
                )
              : 'Permission: ${permissionMode.value}\nExecution Root: $path')
        : (l10n != null
              ? [_modeLabel(permissionMode, l10n), l10n.workspacePermissionModeTooltip].join(' — ')
              : 'Select Permission Mode');

    Object? permissionTarget;
    return AppMenuButton<WorkspacePermissionMode>(
      key: const Key('permission_mode_selector_button'),
      requestFocus: AppPlatform.isMobile ? false : null,
      onOpened: AppPlatform.isMobile ? () => dismissComposerKeyboardForOverlay(context) : null,
      tooltip: tooltipText,
      enabled: !isLoadingPermissionMode,
      scope: _target,
      openAboveAnchorKey: AppMenuAnchorScope.maybeOf(context)?.anchorKey,
      openAboveAlign: AppMenuAlign.buttonStartInAnchor,
      menuBuilder: (context) {
        permissionTarget = context.read<ConversationInputCubit?>()?.messagesCubit.workspacePermissionTarget;
        final l10n = AppLocalizations.of(context);
        final muted = AppGlass.mutedInk(context);
        return AppMenu<WorkspacePermissionMode>(
          title: l10n?.workspacePermissionModeMenuTitle,
          titleKey: const Key('composer_permission_menu_title'),
          width: 250,
          showCheckSlot: true,
          entries: [
            for (final mode in WorkspacePermissionMode.values)
              AppMenuItem<WorkspacePermissionMode>(
                key: Key('composer_permission_mode_${mode.value}'),
                value: mode,
                label: l10n != null ? _modeLabel(mode, l10n) : mode.value,
                labelKey: Key('composer_permission_mode_label_${mode.value}'),
                details: [
                  if (l10n != null)
                    AppMenuDetail(
                      mode == WorkspacePermissionMode.fullAccess
                          ? l10n.workspacePermissionModeFullAccessHint
                          : l10n.workspacePermissionModeDefaultHint,
                      key: Key('composer_permission_mode_detail_${mode.value}'),
                    ),
                ],
                leading: Icon(
                  Icons.shield_outlined,
                  size: 20,
                  color: mode == WorkspacePermissionMode.fullAccess
                      ? Theme.of(context).colorScheme.warningColor
                      : muted,
                ),
                selected: permissionMode == mode,
                checkKey: Key('composer_permission_mode_check_${mode.value}'),
              ),
          ],
        );
      },
      child: _buildChip(context, label, tooltipText),
      onSelected: (mode) async {
        final target = _target;
        final input = context.read<ConversationInputCubit?>();
        if (input == null || input.messagesCubit.workspacePermissionTarget != permissionTarget) return;
        // The local copy of the mode can be stale (a session event may describe
        // an older authority than the Agent enforces), so a selection always
        // sends the command: the Agent applies it idempotently and answers with
        // the durable mode. Skipping the send on a stale "already selected" is
        // what turned "Full access" into a silent no-op.
        if (mode == WorkspacePermissionMode.fullAccess) {
          final confirmed = await onConfirmFullAccess();
          if (!context.mounted || !confirmed) return;
        }
        if (!context.mounted) return;
        // The confirmation may have taken a while: only the session, workspace
        // and device the menu was opened for may be written.
        if ((context.widget as ComposerPermissionModeChip)._target != target) return;
        if (input.messagesCubit.workspacePermissionTarget != permissionTarget) return;
        final failure = await input.setWorkspacePermissionMode(mode);
        if (failure != null && context.mounted) {
          final l10n = AppLocalizations.of(context)!;
          ToastUtils.showError(
            context,
            failure == WorkspacePolicyChangeFailure.staleRevision
                ? l10n.workspacePolicyChangedRetry
                : l10n.workspacePermissionModeChangeFailed,
          );
        }
      },
    );
  }

  String _modeLabel(
    WorkspacePermissionMode mode,
    AppLocalizations l10n,
  ) {
    switch (mode) {
      case WorkspacePermissionMode.defaultMode:
        return l10n.workspacePermissionModeDefault;
      case WorkspacePermissionMode.fullAccess:
        return l10n.workspacePermissionModeFullAccess;
    }
  }

  Widget _buildChip(BuildContext context, String text, String tooltipText) {
    final theme = Theme.of(context);
    final isFullAccess = permissionMode == WorkspacePermissionMode.fullAccess;
    final color = isFullAccess ? theme.colorScheme.warningColor : dimTextColor;
    final tint = iconOnly && isFullAccess ? color : null;
    final decoration = BoxDecoration(
      color: tint?.withValues(alpha: 0.10) ?? chipBgColor.withValues(alpha: 0.50),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: tint?.withValues(alpha: 0.20) ?? borderColor),
    );

    if (iconOnly) {
      return Semantics(
        label: tooltipText,
        button: true,
        child: Container(
          width: 36,
          height: 36,
          decoration: decoration,
          alignment: Alignment.center,
          child: Icon(Icons.shield_outlined, size: 20, color: color),
        ),
      );
    }

    return Container(
      constraints: const BoxConstraints(minHeight: 36),
      padding: const EdgeInsets.symmetric(horizontal: 7),
      decoration: decoration,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.shield_outlined,
            size: 16,
            color: color,
          ),
          const SizedBox(width: 5),
          Text(
            text,
            style: AppTypography.text(context, color: color, fontSize: 12),
          ),
          const SizedBox(width: 5),
          Icon(
            Icons.keyboard_arrow_down,
            size: 13,
            color: color,
          ),
        ],
      ),
    );
  }
}
