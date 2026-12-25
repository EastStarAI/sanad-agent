import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:provider/provider.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/core/navigation/conversation_destination.dart';
import 'package:sanad_client/core/navigation/nav_trace.dart';
import 'package:sanad_client/core/navigation/navigation_history_controller.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/session_sidebar.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/sidebar/sidebar_composition.dart';
import 'package:sanad_client/features/home/data/sidebar_preferences.dart';
import 'package:sanad_client/features/home/presentation/widgets/workspace_shortcut_handler.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_controller.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_registry.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_widths.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_dock.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_sheet.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_toggle_button.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/infrastructure/platform/window_manager_service.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sanad_client/shared/widgets/workspace_glass_surface.dart';

class ConversationWorkspaceLayout extends StatefulWidget {
  final Widget child;
  final bool showChrome;

  /// Whether this layout owns the pinned sidebar and its chrome. At narrow
  /// widths Home keeps the drawer instead, so the layout only provides the
  /// conversation and the right panel.
  final bool showSidebar;
  final SidebarPreferences? sidebarPreferences;

  /// Right panel state shared with the app bar action and the sheet. When
  /// null the layout is exactly the pre-panel workspace.
  final RightPanelController? rightPanelController;
  final RightPanelTabRegistry? rightPanelTabRegistry;

  /// Whether the one fixed panel toggle exists. A page with no conversation
  /// behind it has nothing to detail and no files path, so it hides the
  /// button while the controller and its presentation chain stay mounted.
  final bool showRightPanelToggle;

  /// Opens the conversation search. The workspace handler owns the desktop
  /// shortcut, so the page that can act on it passes the action down instead
  /// of letting the handler swallow Ctrl+F with no listener.
  final VoidCallback? onSearch;

  const ConversationWorkspaceLayout({
    super.key,
    required this.child,
    this.showChrome = true,
    this.showSidebar = true,
    this.sidebarPreferences,
    this.rightPanelController,
    this.rightPanelTabRegistry,
    this.showRightPanelToggle = true,
    this.onSearch,
  });

  @override
  State<ConversationWorkspaceLayout> createState() => ConversationWorkspaceLayoutState();

  static ConversationWorkspaceLayoutState? of(BuildContext context) {
    return context.findAncestorStateOfType<ConversationWorkspaceLayoutState>();
  }
}

class ConversationWorkspaceLayoutState extends State<ConversationWorkspaceLayout> {
  static const double _resizeHandleWidth = 10;

  /// The one timing of the workspace chrome: the pinned sidebar and the
  /// docked right panel open, close and re-pin with it.
  static const Duration chromeAnimationDuration = Duration(milliseconds: 250);
  static const Curve chromeAnimationCurve = Curves.easeInOut;

  SidebarPreferences? _sidebarPreferences;
  double _sidebarWidth = SidebarBreakpoints.desktopWidth;
  bool _isPinned = true;
  bool _isHovered = false;
  bool _isResizing = false;

  bool get isPinned => _isPinned;

  @override
  void initState() {
    super.initState();
    _sidebarPreferences =
        widget.sidebarPreferences ??
        (getIt.isRegistered<SharedPreferences>() ? SidebarPreferences(getIt<SharedPreferences>()) : null);
    final savedWidth = _sidebarPreferences?.sidebarWidth;
    if (savedWidth != null && savedWidth.isFinite) {
      _sidebarWidth = savedWidth
          .clamp(
            SidebarBreakpoints.minWidth,
            SidebarBreakpoints.maxWidth,
          )
          .toDouble();
    }
  }

  /// Whether the window can afford the docked presentation at all: a pinned
  /// sidebar, a desktop platform and the conversation's 360 budget.
  bool _canDock(double availableWidth) =>
      widget.showSidebar &&
      !AppPlatform.isMobile &&
      RightPanelWidths.maxDockWidth(availableWidth) != null;

  /// Re-provides the conversation scope inside the sheet route, which is a
  /// sibling of this subtree rather than a descendant of it.
  Widget _scopeSheetContent(BuildContext context, Widget child) {
    final sessionCubit = context.read<SessionCubit?>();
    final deviceCubit = context.read<DeviceCubit?>();
    final messagesCubit = context.read<SessionMessagesCubit?>();
    // Waiting cards inside the sheet answer through the same input cubit as
    // the timeline; the route is not a descendant of the conversation.
    final inputCubit = context.read<ConversationInputCubit?>();
    // The plus menu reads the Agent capability inside the sheet route; the
    // route is not a descendant of the pushing widget, so re-provide it here
    // when the app scope has it.
    final capabilitiesCubit = context.read<DeviceCapabilitiesCubit?>();
    return MultiProvider(
      providers: [
        if (sessionCubit != null) BlocProvider<SessionCubit>.value(value: sessionCubit),
        if (deviceCubit != null) BlocProvider<DeviceCubit>.value(value: deviceCubit),
        if (messagesCubit != null) BlocProvider<SessionMessagesCubit>.value(value: messagesCubit),
        if (inputCubit != null) BlocProvider<ConversationInputCubit>.value(value: inputCubit),
        if (capabilitiesCubit != null)
          BlocProvider<DeviceCapabilitiesCubit>.value(value: capabilitiesCubit),
      ],
      child: child,
    );
  }

  void togglePin() {
    setState(() {
      _isPinned = !_isPinned;
      if (_isPinned) {
        _isHovered = false;
      } else {
        _isHovered = true;
      }
    });
  }

  void setHovered(bool hovered) {
    if (!_isPinned && _isHovered != hovered) {
      setState(() {
        _isHovered = hovered;
      });
    }
  }

  void _onDragStart(DragStartDetails details) {
    setState(() {
      _isResizing = true;
    });
  }

  void _resizeSidebar(DragUpdateDetails details) {
    final isRtl = Directionality.of(context) == TextDirection.rtl;
    final delta = isRtl ? -details.delta.dx : details.delta.dx;
    setState(() {
      _sidebarWidth = (_sidebarWidth + delta).clamp(
        SidebarBreakpoints.minWidth,
        SidebarBreakpoints.maxWidth,
      );
    });
  }

  void _onDragEnd(DragEndDetails details) {
    setState(() {
      _isResizing = false;
    });
    final sidebarPreferences = _sidebarPreferences;
    if (sidebarPreferences != null) {
      unawaited(sidebarPreferences.setSidebarWidth(_sidebarWidth));
    }
  }

  void _onDragCancel() {
    setState(() {
      _isResizing = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dividerColor = theme.colorScheme.outline.withValues(alpha: 0.24);
    final duration = _isResizing ? Duration.zero : chromeAnimationDuration;
    final isRtl = Directionality.of(context) == TextDirection.rtl;

    final permanentSidebar = AnimatedContainer(
      duration: duration,
      curve: Curves.easeInOut,
      width: _isPinned ? _sidebarWidth : 0,
      child: const SizedBox(),
    );

    final resizeHandle = AnimatedContainer(
      duration: duration,
      curve: Curves.easeInOut,
      width: _isPinned ? _resizeHandleWidth : 0,
      child: ClipRect(
        child: MouseRegion(
          cursor: SystemMouseCursors.resizeLeftRight,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onHorizontalDragStart: _onDragStart,
            onHorizontalDragUpdate: _resizeSidebar,
            onHorizontalDragEnd: _onDragEnd,
            onHorizontalDragCancel: _onDragCancel,
            child: SizedBox(
              width: _resizeHandleWidth,
              child: Center(
                child: Container(
                  width: 0,
                  color: dividerColor,
                ),
              ),
            ),
          ),
        ),
      ),
    );

    final isMacOS = AppPlatform.isMacOS;
    final toggleEdgeInset = RightPanelToggleButton.edgeInset(isRtl: isRtl, isMacOS: isMacOS);

    final historyController = getIt.isRegistered<ConversationHistoryController>()
        ? getIt<ConversationHistoryController>()
        : null;

    void navigate(ConversationDestination? destination, String source) {
      navTrace(
        'ui.$source',
        'dest=${destTrace(destination)} -> ${destination?.routePath} back=${historyController?.snapshot.backStack.length} fwd=${historyController?.snapshot.forwardStack.length}',
      );
      if (destination != null) context.go(destination.routePath);
    }

    Widget buildButtonRow() {
      if (historyController == null) return const SizedBox.shrink();
      return AnimatedBuilder(
        animation: historyController,
        builder: (context, _) {
          final hasBack = historyController.snapshot.canGoBack;
          final hasForward = historyController.snapshot.canGoForward;
          return Container(
            // height: buttonRowHeight,
            padding: EdgeInsets.only(
              left: isRtl ? 0 : SidebarBreakpoints.topRowTrafficLightInset(isMacOS),
              right: isRtl ? SidebarBreakpoints.topRowPlainInset : 0,
              top: SidebarBreakpoints.topRowTopInset(isMacOS),
              bottom: 4,
            ),
            child: IconButtonTheme(
              data: IconButtonThemeData(
                style: IconButton.styleFrom(
                  minimumSize: const Size(
                    SidebarBreakpoints.topRowButtonSize,
                    SidebarBreakpoints.topRowButtonSize,
                  ),
                  maximumSize: const Size(
                    SidebarBreakpoints.topRowButtonSize,
                    SidebarBreakpoints.topRowButtonSize,
                  ),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  padding: EdgeInsets.zero,
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.start,
                children: [
                  IconButton(
                    key: const Key('sidebar_toggle_btn'),
                    onPressed: togglePin,
                    icon: Icon(
                      _isPinned
                          ? (isRtl ? Symbols.dock_to_right : Symbols.dock_to_left)
                          : (isRtl ? Symbols.dock_to_left : Symbols.dock_to_right),
                      size: SidebarBreakpoints.topRowIconSize,
                      // Only the glyph states the docked/undocked intent; the
                      // button keeps one colour in both states.
                      color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                    ),
                    constraints: const BoxConstraints(
                      minWidth: SidebarBreakpoints.topRowButtonSize,
                      minHeight: SidebarBreakpoints.topRowButtonSize,
                      maxWidth: SidebarBreakpoints.topRowButtonSize,
                      maxHeight: SidebarBreakpoints.topRowButtonSize,
                    ),
                    padding: EdgeInsets.zero,
                  ),
                  if (AppPlatform.isDesktop) ...[
                    const SizedBox(width: 4),
                    ValueListenableBuilder<bool>(
                      valueListenable: WindowManagerService.compactModeListenable,
                      builder: (context, isCompact, _) => IconButton(
                        key: const Key('desktop_compact_window_btn'),
                        tooltip: isCompact
                            ? AppLocalizations.of(context)!.restoreWindowSize
                            : AppLocalizations.of(context)!.phoneWindowSize,
                        onPressed: WindowManagerService.toggleCompactMode,
                        icon: Icon(
                          isCompact ? Symbols.open_in_full : Symbols.phone_iphone,
                          size: SidebarBreakpoints.topRowIconSize,
                          color: isCompact
                              ? theme.colorScheme.primary
                              : theme.colorScheme.onSurface.withValues(alpha: 0.6),
                        ),
                        constraints: const BoxConstraints(
                          minWidth: SidebarBreakpoints.topRowButtonSize,
                          minHeight: SidebarBreakpoints.topRowButtonSize,
                          maxWidth: SidebarBreakpoints.topRowButtonSize,
                          maxHeight: SidebarBreakpoints.topRowButtonSize,
                        ),
                        padding: EdgeInsets.zero,
                      ),
                    ),
                  ],
                  const SizedBox(width: 4),
                  IconButton(
                    key: const Key('sidebar_back_btn'),
                    onPressed: hasBack ? () => navigate(historyController.goBack(), 'back') : null,
                    icon: const Icon(
                      Icons.arrow_back_rounded,
                      size: SidebarBreakpoints.topRowIconSize,
                    ),
                    constraints: const BoxConstraints(
                      minWidth: SidebarBreakpoints.topRowButtonSize,
                      minHeight: SidebarBreakpoints.topRowButtonSize,
                      maxWidth: SidebarBreakpoints.topRowButtonSize,
                      maxHeight: SidebarBreakpoints.topRowButtonSize,
                    ),
                    padding: EdgeInsets.zero,
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    key: const Key('sidebar_forward_btn'),
                    onPressed: hasForward ? () => navigate(historyController.goForward(), 'forward') : null,
                    icon: const Icon(
                      Icons.arrow_forward_rounded,
                      size: SidebarBreakpoints.topRowIconSize,
                    ),
                    constraints: const BoxConstraints(
                      minWidth: SidebarBreakpoints.topRowButtonSize,
                      minHeight: SidebarBreakpoints.topRowButtonSize,
                      maxWidth: SidebarBreakpoints.topRowButtonSize,
                      maxHeight: SidebarBreakpoints.topRowButtonSize,
                    ),
                    padding: EdgeInsets.zero,
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 95,
                    height: 16,
                    child: SvgPicture.asset(
                      key: const Key('sidebar_wordmark_logo'),
                      Theme.of(context).brightness == Brightness.dark
                          ? 'assets/brand/sanad-wordmark-horizontal-dark.svg'
                          : 'assets/brand/sanad-wordmark-horizontal.svg',
                      fit: BoxFit.contain,
                      alignment: isRtl ? Alignment.centerLeft : Alignment.centerRight,
                      colorFilter: ColorFilter.mode(
                        theme.colorScheme.onSurface.withValues(alpha: 0.6),
                        BlendMode.srcIn,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      );
    }

    return WorkspaceShortcutHandler(
      historyController: historyController,
      onToggleSidebar: togglePin,
      onSearch: widget.onSearch,
      onNavigate: (destination) => navigate(destination, 'shortcut'),
      child: Stack(
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final availableWidth = constraints.maxWidth - (_isPinned ? _sidebarWidth + _resizeHandleWidth : 0.0);
              final canDock = _canDock(availableWidth);
              final row = Row(
                // A Row inside an RTL Directionality lays out its children from
                // the right edge automatically, so the same child order works
                // for both directions and keeps the conversation space reserved.
                children: [
                  if (widget.showSidebar) ...[
                    permanentSidebar,
                    Transform.translate(
                      offset: Offset(
                        isRtl ? (isMacOS ? 8 : (_resizeHandleWidth / 2)) : (isMacOS ? -8 : -(_resizeHandleWidth / 2)),
                        0,
                      ),
                      child: resizeHandle,
                    ),
                  ],
                  // Keyed so the conversation keeps its element when the pinned
                  // sidebar and the dock are inserted around it at the same time.
                  Expanded(key: const ValueKey('workspace_conversation_slot'), child: widget.child),
                  if (widget.showSidebar && !AppPlatform.isMobile && widget.rightPanelController != null)
                    RightPanelDock(
                      controller: widget.rightPanelController!,
                      registry: widget.rightPanelTabRegistry!,
                      availableWidth: availableWidth,
                      duration: chromeAnimationDuration,
                      curve: chromeAnimationCurve,
                    ),
                ],
              );
              final controller = widget.rightPanelController;
              if (controller == null) return row;
              // The sheet presentation lives over the same Row, so crossing
              // the guard swaps only the presentation and never remounts the
              // conversation subtree.
              return RightPanelSheetHost(
                controller: controller,
                registry: widget.rightPanelTabRegistry!,
                // The dock presents whenever the window can afford it; the
                // sheet owns every other case (narrow windows, phones) and
                // stays dismissed while the panel is closed.
                enabled: !canDock,
                sheetScope: _scopeSheetContent,
                child: AnimatedBuilder(
                  animation: controller,
                  builder: (context, child) {
                    // Escape is scoped to the presentation that is actually
                    // open: a docked file tab closes, and everything else (a
                    // details-only dock, the closed panel) leaves the key to
                    // navigation. The wrapper is always present with an empty
                    // map instead of appearing and disappearing, so the row
                    // below is never remounted and keeps the conversation's
                    // and the dock's state across tab switches and closes.
                    final closeDockedFileTab = canDock && controller.isOpen && controller.canCloseActiveFileTab
                        ? controller.closeActiveFileTab
                        : null;
                    return CallbackShortcuts(
                      bindings: <ShortcutActivator, VoidCallback>{
                        if (closeDockedFileTab != null)
                          const SingleActivator(LogicalKeyboardKey.escape): closeDockedFileTab,
                      },
                      child: child!,
                    );
                  },
                  child: row,
                ),
              );
            },
          ),
          if (widget.showSidebar && !_isPinned)
            // Hover trigger area on the edge (16 pixels)
            Positioned(
              left: isRtl ? null : 0,
              right: isRtl ? 0 : null,
              top: 0,
              bottom: 0,
              width: 16,
              child: MouseRegion(
                key: const Key('sidebar_edge_hover_trigger'),
                onEnter: (_) => setHovered(true),
              ),
            ),
          // Animated unified sidebar (slides/blurs based on state)
          if (widget.showSidebar)
            AnimatedPositioned(
              duration: duration,
              curve: chromeAnimationCurve,
              left: isRtl ? null : (_isPinned ? 0 : (_isHovered ? 0 : -_sidebarWidth - 10)),
              right: isRtl ? (_isPinned ? 0 : (_isHovered ? 0 : -_sidebarWidth - 10)) : null,
              top: 0,
              bottom: 0,
              width: _sidebarWidth,
              child: MouseRegion(
                onExit: (_) => setHovered(false),
                child: Container(
                  margin: isMacOS ? const EdgeInsets.all(8) : EdgeInsets.zero,
                  child: WorkspaceGlassSurface(
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: theme.colorScheme.outline.withValues(alpha: 0.25)),
                    child: SessionSidebar(
                      width: _sidebarWidth - (isMacOS ? 16 : 0),
                      showChrome: widget.showChrome,
                    ),
                  ),
                ),
              ),
            ),
          if (widget.showSidebar)
            Positioned(
              left: isRtl ? null : 0,
              right: isRtl ? 0 : null,
              top: 0,
              width: isMacOS ? 300 : 240,
              child: MouseRegion(
                onEnter: (_) => setHovered(true),
                child: Directionality(
                  textDirection: isRtl ? TextDirection.rtl : TextDirection.ltr,
                  child: buildButtonRow(),
                ),
              ),
            ),
          // One toggle for the whole window, fixed at the logical end: it
          // opens and closes the panel in place and never moves between the
          // two states. It stands over both the dock's header and the app bar.
          // Hiding it removes only this child: the conversation and the dock
          // keep their elements, so the first message never remounts them.
          if (widget.rightPanelController != null && widget.showRightPanelToggle)
            Positioned(
              // Same top row as the sidebar's buttons, so the toggle, the
              // docked tabs, and that row share one vertical centre.
              top: MediaQuery.paddingOf(context).top + SidebarBreakpoints.topRowTopInset(isMacOS),
              left: isRtl ? toggleEdgeInset : null,
              right: isRtl ? null : toggleEdgeInset,
              child: RightPanelToggleButton(controller: widget.rightPanelController!),
            ),
        ],
      ),
    );
  }
}
