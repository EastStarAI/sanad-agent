import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/presentation/utils/text_utils.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_header_actions.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/utils/device_ui_mapper.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_toggle_button.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:window_manager/window_manager.dart';

import 'sidebar/sidebar_composition.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';

class ConversationAppBar extends StatelessWidget implements PreferredSizeWidget {
  final String? sessionTitle;
  final DeviceWorkspace? workspace;

  /// Active device shown on the narrow context line, carrying the operating
  /// system icon colored by its connection state.
  final DeviceConfig? device;
  final bool isMobile;

  /// Whether the workspace's one fixed panel toggle exists. When it does not,
  /// the bar reserves no space for it.
  final bool showRightPanelToggle;
  final VoidCallback? onMenuPressed;
  final VoidCallback? onMenuHoverEnter;
  final VoidCallback? onMenuHoverExit;

  const ConversationAppBar({
    super.key,
    this.sessionTitle,
    this.workspace,
    this.device,
    this.isMobile = false,
    this.showRightPanelToggle = true,
    this.onMenuPressed,
    this.onMenuHoverEnter,
    this.onMenuHoverExit,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final alignsWithMacOSTitleBar = AppPlatform.isMacOS && isMobile;
    final isRtl = Directionality.of(context) == TextDirection.rtl;

    final borderRadius = BorderRadius.circular(12);
    // Window chrome stays physical: macOS title-bar bleed and traffic lights
    // live on the physical left and the window edge inset on the physical
    // right, in both reading directions. Only content order mirrors.
    Widget mainContent = Container(
      margin: EdgeInsets.only(
        left: alignsWithMacOSTitleBar ? 0 : (AppPlatform.isMacOS ? 4 : 0),
        right: AppPlatform.isMacOS ? SidebarBreakpoints.macOSWindowEdgeInset : 0,
        top: AppPlatform.isMacOS ? 8 : 0,
      ),
      child: ClipRRect(
        borderRadius: borderRadius,
        child: GlassBackdropFilter(
          filter: ImageFilter.blur(sigmaX: 15, sigmaY: 15),
          child: Container(
            padding: _contentPadding(
              alignsWithMacOSTitleBar: alignsWithMacOSTitleBar,
              isRtl: isRtl,
              topInset: MediaQuery.paddingOf(context).top + 8,
            ),
            decoration: BoxDecoration(
              color: Colors.transparent,
              borderRadius: borderRadius,
              border: Border.all(
                color: theme.colorScheme.outline.withValues(alpha: 0.3),
              ),
            ),
            child: isMobile
                ? _buildMobileLayout(context, theme, isRtl: isRtl)
                : _buildDesktopLayout(context, theme),
          ),
        ),
      ),
    );

    if (AppPlatform.isDesktop && !isMobile) {
      mainContent = DragToMoveArea(child: mainContent);
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: SidebarBreakpoints.maxConversationWidth,
        ),
        child: mainContent,
      ),
    );
  }

  Widget _buildDesktopLayout(BuildContext context, ThemeData theme) {
    final hasWorkspace = workspace != null;
    final titleDirection = TextUtils.getTextDirection(sessionTitle);
    final workspaceDirection = hasWorkspace ? TextUtils.getTextDirection(workspace!.name) : TextDirection.ltr;
    final isRtl = titleDirection == TextDirection.rtl || workspaceDirection == TextDirection.rtl;

    return Row(
      // textDirection: isRtl ? TextDirection.rtl : TextDirection.ltr,
      children: [
        if (hasWorkspace) ...[
          Flexible(
            child: Text(
              workspace!.name,
              textDirection: workspaceDirection,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onPrimaryContainer,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text(
              '/',
              textDirection: isRtl ? TextDirection.rtl : TextDirection.ltr,
              style: TextStyle(
                fontSize: 16,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
        Flexible(
          child: Text(
            sessionTitle ?? AppLocalizations.of(context)!.conversationTitle,
            textDirection: titleDirection,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
              color: theme.colorScheme.onSurface,
            ),
            overflow: TextOverflow.ellipsis,
            maxLines: 1,
          ),
        ),
      ],
    );
  }

  Widget _buildMobileLayout(BuildContext context, ThemeData theme, {required bool isRtl}) {
    final titleDirection = TextUtils.getTextDirection(sessionTitle);

    // The narrow layout mirrors with the ambient locale direction: header
    // actions (menu) sit on the leading side and titles align to start.
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ConversationHeaderActions(
          onMenuPressed: onMenuPressed,
          onMenuHoverEnter: onMenuHoverEnter,
          onMenuHoverExit: onMenuHoverExit,
        ),
        const SizedBox(width: 4),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                sessionTitle ?? AppLocalizations.of(context)!.conversationTitle,
                textDirection: titleDirection,
                textAlign: TextAlign.start,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: theme.colorScheme.onSurface,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              if (device != null || workspace != null)
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: _buildContextLine(context, theme),
                ),
            ],
          ),
        ),
      ],
    );

  }

  /// Device and workspace context line under the session title.
  ///
  /// Mirrors the sidebar device dropdown: the operating-system icon, the device
  /// name, then the workspace it scopes. The icon carries the connection status
  /// color and the separator chevron flips with the reading direction.
  Widget _buildContextLine(BuildContext context, ThemeData theme) {
    final device = this.device;
    final workspace = this.workspace;

    if (device == null) {
      return Text(
        workspace!.name,
        textDirection: TextUtils.getTextDirection(workspace.name),
        textAlign: TextAlign.start,
        style: _contextTextStyle(theme, muted: true),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Same status coloring as the sidebar device dropdown: the primary
        // accent while the device is online, muted grey when it is disconnected.
        device.buildIcon(context, size: 16),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            device.name,
            textDirection: TextUtils.getTextDirection(device.name),
            textAlign: TextAlign.start,
            style: _contextTextStyle(theme),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (workspace != null) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            // `chevron_right` mirrors with the reading direction, so it points
            // from the device to its workspace in both languages: `›` in English
            // and `‹` in Arabic.
            child: Icon(
              Icons.chevron_right,
              size: 14,
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
            ),
          ),
          Flexible(
            child: Text(
              workspace.name,
              textDirection: TextUtils.getTextDirection(workspace.name),
              textAlign: TextAlign.start,
              style: _contextTextStyle(theme, muted: true),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ],
    );
  }

  /// Device name styling that matches the sidebar device dropdown row.
  TextStyle? _contextTextStyle(ThemeData theme, {bool muted = false}) {
    final base = theme.textTheme.bodySmall ?? const TextStyle();
    return base.copyWith(
      fontSize: 13,
      fontWeight: muted ? FontWeight.w400 : FontWeight.w500,
      color: muted
          ? theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.8)
          : theme.colorScheme.onSurface,
    );
  }

  /// Padding between the app bar card border and its content.
  ///
  /// macOS keeps its window chrome geometry physical in both reading
  /// directions: the native window buttons sit on the physical left, so a
  /// mirrored desktop layout reserves that area exactly as the sidebar row
  /// does, and the window edge inset stays on the physical right. The compact
  /// layout bleeds into the native title bar instead. Every other platform
  /// mirrors fully, so the menu keeps the same small leading inset in both
  /// directions.
  @visibleForTesting
  static EdgeInsetsGeometry contentPaddingFor({
    required bool isMacOS,
    required bool isMobile,
    required bool alignsWithMacOSTitleBar,
    required bool isRtl,
    required double topInset,
    bool showRightPanelToggle = true,
  }) {
    // The workspace fixes one panel toggle at the logical end over the app
    // bar's top row; on phones and narrow windows the bar spans the window,
    // so its content keeps the toggle's inset, target and gap clear. Without
    // the toggle (no conversation) there is nothing to clear.
    final toggleReserve = isMobile && showRightPanelToggle
        ? RightPanelToggleButton.edgeInset(isRtl: isRtl, isMacOS: isMacOS) +
              RightPanelToggleButton.targetSize +
              RightPanelToggleButton.edgeGap
        : 0.0;
    if (isMacOS) {
      final baseLeft = alignsWithMacOSTitleBar
          ? 0.0
          : (isRtl ? SidebarBreakpoints.macOSTrafficLightsLeadingInset : 16.0);
      final baseRight = alignsWithMacOSTitleBar && isRtl ? 4.0 : 16.0;
      return EdgeInsets.only(
        top: alignsWithMacOSTitleBar ? 3 : topInset,
        left: isRtl && toggleReserve > baseLeft ? toggleReserve : baseLeft,
        right: !isRtl && toggleReserve > baseRight ? toggleReserve : baseRight,
        bottom: 8,
      );
    }
    return EdgeInsetsDirectional.only(
      top: topInset,
      start: isMobile ? 4 : 16,
      end: toggleReserve > 16 ? toggleReserve : 16,
      bottom: 8,
    );
  }

  EdgeInsetsGeometry _contentPadding({
    required bool alignsWithMacOSTitleBar,
    required bool isRtl,
    required double topInset,
  }) {
    return contentPaddingFor(
      isMacOS: AppPlatform.isMacOS,
      isMobile: isMobile,
      alignsWithMacOSTitleBar: alignsWithMacOSTitleBar,
      isRtl: isRtl,
      topInset: topInset,
      showRightPanelToggle: showRightPanelToggle,
    );
  }

  @override
  Size get preferredSize => const Size.fromHeight(64);
}
