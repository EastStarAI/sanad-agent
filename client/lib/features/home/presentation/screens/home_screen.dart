import 'dart:async';

import 'package:sanad_client/features/settings/data/workspace_security_client.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/core/navigation/account_landing.dart';
import 'package:sanad_client/core/navigation/app_routes.dart';
import 'package:sanad_client/core/navigation/conversation_destination.dart';
import 'package:sanad_client/core/navigation/conversation_route_ownership.dart';
import 'package:sanad_client/core/navigation/nav_trace.dart';
import 'package:sanad_client/core/navigation/navigation_history_controller.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/session_attention_state.dart';
import 'package:sanad_client/features/conversations/domain/models/session_workspace_scope.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_visual_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_state.dart';
import 'package:sanad_client/features/conversations/presentation/utils/pending_card_reveal_controller.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_app_bar.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_media_loader_resolver.dart';
import 'package:sanad_client/features/devices/domain/device_preferences_repository.dart';
import 'package:sanad_client/features/conversations/presentation/screens/brain_activity_view.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/background_tool_controls.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/sidebar/sidebar_composition.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_scope.dart';
import 'package:sanad_client/features/auth/presentation/bloc/auth_cubit.dart';
import 'package:sanad_client/features/auth/presentation/bloc/auth_state.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/sidebar/conversation_search_panel.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/sidebar/conversation_sidebar_scope.dart';
import 'package:sanad_client/features/home/presentation/widgets/conversation_workspace_layout.dart';
import 'package:sanad_client/features/home/presentation/widgets/history_transition_overlay.dart';
import 'package:sanad_client/features/home/presentation/widgets/home_keyboard_dismiss_host.dart';
import 'package:sanad_client/features/home/presentation/widgets/provider_setup_gate.dart';
import 'package:sanad_client/features/home/presentation/widgets/home_shell_scaffold.dart';
import 'package:sanad_client/features/right_panel/domain/right_panel_tab.dart';
import 'package:sanad_client/features/right_panel/domain/workspace_file_source.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_controller.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_open_intent.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_registry.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_tab_registry_composition.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/file_viewer_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/files_tab.dart';
import 'package:sanad_client/features/notifications/presentation/notification_presence_reporter.dart';
import 'package:sanad_client/features/home/presentation/widgets/sidebar_drawer.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_readiness_dto.dart';
import 'package:sanad_client/infrastructure/local_tools/local_tool_runtime_service.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_tool_runtime_context.dart';
import 'package:sanad_client/infrastructure/platform/window_manager_service.dart';

import 'package:sanad_client/features/schedules/presentation/schedules_chrome_scope.dart';

/// The root home screen.  It is an "orchestration screen" that spans the
/// [auth], [devices], and [conversations] features.  Placed in its own
/// [home] feature following the Widget Composition rule.
class HomeScreen extends StatefulWidget {
  final ConversationDestination? destination;

  /// A device-scoped surface rendered in the chrome's content slot instead of
  /// the conversation (Task 139 C1).
  ///
  /// The two Schedules routes are hosted here, because their pages must keep the
  /// real device chrome and sidebar and the sidebar needs this screen's provider
  /// tree. When set, the conversation routing of this screen does not run: the
  /// route owns the content and the URL.
  final Widget? deviceContent;

  const HomeScreen({
    super.key,
    this.destination,
    this.deviceContent,
  });

  @visibleForTesting
  static Session resolveRouteSession({
    required ConversationDestination destination,
    required Session? selectedSession,
    required DateTime placeholderTime,
  }) {
    // Session ids are the identity. A selected session that matches the route
    // is presented even when its device projection has not settled yet (a
    // session the Client just created is selected before its device id is
    // known). Replacing it with the identity placeholder pinned the header on
    // "Loading..." for the whole conversation.
    if (selectedSession?.id == destination.sessionId) {
      return selectedSession!;
    }
    return Session(
      id: destination.sessionId!,
      title: 'Loading...',
      deviceId: destination.deviceId,
      createdAt: placeholderTime,
      updatedAt: placeholderTime,
    );
  }

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  /// The destination Home itself navigated to (a restore, alignment, or
  /// fallback), as opposed to one the user opened. Applying it must not count
  /// as a device pick: it neither persists the device nor ends a
  /// remembered-device fallback.
  ConversationDestination? _automaticRoute;

  void _markAutomaticRoute(ConversationDestination destination) {
    _automaticRoute = destination;
  }

  @override
  void initState() {
    super.initState();
    _applyInitialDestination();
  }

  @override
  void didUpdateWidget(covariant HomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldDest = oldWidget.destination;
    final newDest = widget.destination;
    if (oldDest?.deviceId != newDest?.deviceId ||
        oldDest?.isNewConversation != newDest?.isNewConversation ||
        oldDest?.sessionId != newDest?.sessionId ||
        oldDest?.workspaceId != newDest?.workspaceId) {
      _applyInitialDestination();
    }
  }

  void _applyInitialDestination() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final routeDestination = widget.destination;
      final isAutomatic = routeDestination != null && routeDestination == _automaticRoute;
      _automaticRoute = null;
      if (routeDestination == null || !mounted) {
        navTrace('home.applyRoute', 'route=null mounted=$mounted branch=skip');
        return;
      }
      // A route the user opened meanwhile owns the surface; a stale widget
      // must not reconcile its superseded destination into the history.
      if (!ConversationRouteOwnership.owns(context, routeDestination)) {
        navTrace('home.applyRoute', 'route=${destTrace(routeDestination)} branch=superseded');
        return;
      }
      final dest = routeDestination.isConversationsList
          ? ConversationDestination.newConversation(deviceId: routeDestination.deviceId)
          : routeDestination;

      // Sync with navigation history controller for external route changes
      // (browser pop/forward, deep link). Stack reconciliation has exactly one
      // implementation, owned by the controller.
      final historyCtrl = getIt<ConversationHistoryController>();
      final before = historyCtrl.snapshot;
      final branch = historyCtrl.reconcile(dest);
      navTrace(
        'home.applyRoute',
        'route=${destTrace(dest)} | '
            '${historyTrace(back: before.backStack, current: before.current, forward: before.forwardStack)} '
            'branch=${branch.name}',
      );

      // Set active agent. Session selection is applied by _HomeScreenContent,
      // whose BuildContext is below the SessionCubit provider created here.
      // A route Home produced itself already belongs to the active device and
      // is not a user pick, so it must not persist or end a fallback.
      if (isAutomatic) {
        navTrace('home.applyRoute', 'route=${destTrace(dest)} device=automatic');
        return;
      }
      // A presented route is the user's latest intent: it fulfills or
      // supersedes any destination a notification asked for.
      historyCtrl.settleRequestedDestination(dest);
      unawaited(context.read<DeviceCubit>().setActiveAgent(dest.deviceId));
    });
  }

  @override
  Widget build(BuildContext context) {
    final conversationRepository = getIt<ConversationRepository>();
    final conversationCacheRepository = getIt<ConversationCacheRepository>();
    final preferencesRepository = getIt<IDevicePreferencesRepository>();

    return MultiBlocProvider(
      providers: [
        RepositoryProvider<ConversationRepository>.value(value: conversationRepository),
        RepositoryProvider<ConversationCacheRepository>.value(
          value: conversationCacheRepository,
        ),
        RepositoryProvider<IDevicePreferencesRepository>.value(value: preferencesRepository),
      ],
      child: ConversationSidebarScope(
        child: MultiBlocProvider(
          providers: [
            BlocProvider(
              create: (context) => SessionMessagesCubit(
                agentCubit: context.read<DeviceCubit>(),
                sessionCubit: context.read<SessionCubit>(),
                conversationRepository: context.read<ConversationRepository>(),
                conversationCacheRepository: context.read<ConversationCacheRepository>(),
                preferencesRepository: context.read<IDevicePreferencesRepository>(),
                capabilitiesStore: getIt<DeviceCapabilitiesStore>(),
                localToolRuntime: getIt<LocalToolRuntimeService>(),
                workspaceRuntimeContext: getIt<WorkspaceToolRuntimeContext>(),
                workspaceSecurityClient: getIt.isRegistered<WorkspaceSecurityClient>()
                    ? getIt<WorkspaceSecurityClient>()
                    : null,
              ),
            ),
            BlocProvider(
              create: (context) => ConversationInputCubit(
                messagesCubit: context.read<SessionMessagesCubit>(),
              ),
            ),
          ],
          child: NotificationPresenceReporter(
            destination: widget.destination,
            child: _HomeScreenContent(
              destination: widget.destination,
              deviceContent: widget.deviceContent,
            ),
          ),
        ),
      ),
    );
  }
}

// ─── Content ─────────────────────────────────────────────────────────────────

class _HomeScreenContent extends StatefulWidget {
  final ConversationDestination? destination;

  /// See [HomeScreen.deviceContent].
  final Widget? deviceContent;

  const _HomeScreenContent({this.destination, this.deviceContent});

  @override
  State<_HomeScreenContent> createState() => _HomeScreenContentState();
}

class _HomeScreenContentState extends State<_HomeScreenContent> {
  /// Routes to a destination Home chose on its own (see
  /// [_HomeScreenState._automaticRoute]).
  ///
  /// [from] is the destination the decision was made for; null is Home.
  /// Returns whether the route moved.
  bool _goAutomatically(
    ConversationDestination destination, {
    ConversationDestination? from,
  }) {
    if (!ConversationRouteOwnership.owns(context, from)) {
      navTrace('home.autoRoute', 'skip ${destTrace(destination)} from=${destTrace(from)}');
      return false;
    }
    context.findAncestorStateOfType<_HomeScreenState>()?._markAutomaticRoute(destination);
    context.go(destination.routePath);
    return true;
  }

  static const double _tabletBreakpoint = SidebarBreakpoints.tablet;
  bool _isCheckingProviderSetup = false;
  DeviceConfig? _providerSetupDevice;
  String? _lastCheckedDeviceId;
  String? _skippedDeviceId;
  StreamSubscription<DeletedSessionIdentity>? _deletedSessionSubscription;
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  late final RightPanelController _rightPanelController;
  late final bool _ownsRightPanelController;
  late final RightPanelTabRegistry _rightPanelTabRegistry;
  late final FilesTreeController _filesTreeController;
  late final FileViewerStore _fileViewerStore;

  /// One reveal intent from the Background tasks tab to the conversation.
  final PendingCardRevealController _pendingCardReveal = PendingCardRevealController();

  void _openPendingCard(String sessionId, String requestId) =>
      _pendingCardReveal.reveal(sessionId, requestId);

  void _syncOpenFileTabs() {
    _fileViewerStore.syncOpenPaths(
      _rightPanelController.tabs
          .where((tab) => tab.kind == RightPanelTabKind.files && tab.filePath != null)
          .map((tab) => tab.filePath!),
    );
  }

  /// One stable callback for the conversation's open-file intent: a tear-off of
  /// this State's method keeps its identity across builds, so the inherited
  /// intent never notifies for an unchanged controller.
  void _openFileInRightPanel(String path) {
    _rightPanelController.openFile(path);
  }

  /// Stops one background task through the same request the tool row's x
  /// sends; the tab never writes a terminal state itself.
  void _cancelBackgroundTask(String toolCallId) {
    if (!mounted) return;
    unawaited(context.read<ConversationInputCubit>().cancelToolCall(toolCallId: toolCallId));
  }

  @override
  void initState() {
    super.initState();
    final providedController = context.read<RightPanelController?>();
    _ownsRightPanelController = providedController == null;
    _rightPanelController = (providedController ?? RightPanelController())..addListener(_syncOpenFileTabs);
    final fileSource = WorkspaceFileContentSource(context.read<ConversationCacheRepository>());
    _filesTreeController = FilesTreeController(source: fileSource);
    _fileViewerStore = FileViewerStore(source: fileSource);
    _rightPanelTabRegistry = composeRightPanelTabRegistry(
      controller: _rightPanelController,
      filesTreeController: _filesTreeController,
      fileViewerStore: _fileViewerStore,
      onCancelBackgroundTask: _cancelBackgroundTask,
      onOpenPendingCard: _openPendingCard,
    );
    _applyInitialSessionSelection();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _leaveHomeWhenNoDeviceSurface();
      _deletedSessionSubscription = context.read<SessionCubit>().deletedSessions.listen((deleted) {
        if (!mounted) return;
        _rightPanelController.forgetConversation(deleted.deviceId, deleted.sessionId);
        context.read<SessionMessagesCubit>().invalidateDeletedSession(
          deleted.deviceId,
          deleted.sessionId,
        );
      });
      unawaited(
        _checkProviderSetupForActiveDevice(context.read<DeviceCubit>().state),
      );
    });
  }

  @override
  void dispose() {
    unawaited(_deletedSessionSubscription?.cancel());
    _rightPanelController.removeListener(_syncOpenFileTabs);
    if (_ownsRightPanelController) _rightPanelController.dispose();
    _filesTreeController.dispose();
    _fileViewerStore.dispose();
    _pendingCardReveal.dispose();
    super.dispose();
  }

  /// Home is not a surface a non-desktop account with zero registered devices
  /// may sit on: it renders a composer it cannot send from and offers no route
  /// back to "Add a Remote Device". The eligible surface is the zero-device
  /// onboarding screen, chosen by the same rule the cold-start bootstrap uses
  /// ([AccountLanding]).
  void _leaveHomeWhenNoDeviceSurface() {
    if (!mounted) return;
    if (!AccountLanding.shouldLeaveHome(context.read<DeviceCubit>().state)) return;
    context.go(AppRoutes.onboarding);
  }

  @override
  void didUpdateWidget(covariant _HomeScreenContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldDest = oldWidget.destination;
    final newDest = widget.destination;
    if (oldDest?.sessionId != newDest?.sessionId ||
        oldDest?.deviceId != newDest?.deviceId ||
        oldDest?.isNewConversation != newDest?.isNewConversation ||
        oldDest?.workspaceId != newDest?.workspaceId) {
      _applyInitialSessionSelection();
    }
  }

  void _applyInitialSessionSelection() {
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final dest = widget.destination;
      if (!mounted) return;
      // A hosted device surface owns the content slot and the URL; conversation
      // routing must not redirect away from it.
      if (widget.deviceContent != null) {
        // Opening one is a manual route, so a notification request that no
        // route presented yet is no longer the user's intent. The startup
        // redirect never presents a hosted surface, so it stays protected.
        getIt<ConversationHistoryController>().dropRequestedDestination();
        return;
      }
      // A destination opened meanwhile owns the surface; write nothing.
      if (!ConversationRouteOwnership.owns(context, dest)) {
        navTrace('home.applySession', 'route=${destTrace(dest)} branch=superseded');
        return;
      }

      if (dest == null) {
        final history = getIt<ConversationHistoryController>();
        final requested = history.requestedDestination;
        if (requested != null) {
          // The user opened this destination while an automatic start route was
          // landing. Present it again instead of restoring the last conversation:
          // the requested destination is the one that must be shown.
          navTrace('home.applySession', 'route=null requested=${destTrace(requested)} branch=requested');
          context.go(requested.routePath);
          return;
        }
        final deviceState = context.read<DeviceCubit>().state;
        final activeDevice = deviceState is DeviceActive ? deviceState.activeAgent : null;
        if (activeDevice == null) {
          navTrace('home.applySession', 'route=null device=none branch=abort');
          return;
        }
        final restored = context.read<SessionCubit>().resolveDeviceDestination(activeDevice.id);
        // The history records only the destination Home actually presents.
        final moved = mounted && _goAutomatically(restored);
        final branch = moved ? history.reconcile(restored) : null;
        navTrace(
          'home.applySession',
          'route=null restored=${destTrace(restored)} '
              'selected=${shortId(context.read<SessionCubit>().state.selectedSession?.id)} '
              'branch=${branch == null ? 'skip:route-moved' : 'restore:${branch.name}'}',
        );
        return;
      }

      final selectedSessionId = context.read<SessionCubit>().state.selectedSession?.id;
      navTrace(
        'home.applySession',
        'route=${destTrace(dest)} selected=${shortId(selectedSessionId)} branch=enter',
      );

      final devices = switch (context.read<DeviceCubit>().state) {
        DeviceActive(:final agents) => agents,
        DeviceNoActive(:final agents) => agents,
        _ => const <DeviceConfig>[],
      };
      final destinationAgent = devices.where((candidate) => candidate.id == dest.deviceId).firstOrNull;
      if (destinationAgent == null) {
        final fallbackAgent = devices.firstOrNull;
        if (fallbackAgent == null) return;
        // The requested device is not in the inventory. Its typed destination is
        // unknowable here, so the active conversation falls back to New
        // Conversation through the single owner of that intent.
        final resolved = await context.read<SessionCubit>().startNewChat(
          fallbackAgent,
          owns: () => mounted && ConversationRouteOwnership.owns(context, dest),
        );
        if (mounted && resolved != null) _goAutomatically(resolved, from: dest);
        return;
      }

      if (dest.isSession && dest.sessionId != null) {
        if (selectedSessionId == dest.sessionId) {
          navTrace('home.applySession', 'route=${destTrace(dest)} branch=already-selected');
          return;
        }
        // Absence from `agentSessions` is absence from a per-section,
        // first-page-only projection that is replaced wholesale on every
        // refresh, so it is never proof that the destination is invalid. Route
        // sessions are presented as-is: the matching selected session when it
        // is already known, otherwise the typed placeholder that the atomic
        // history swap fills in. A session that truly does not exist fails that
        // load and surfaces the existing failure/retry presentation.
        final routeSession = HomeScreen.resolveRouteSession(
          destination: dest,
          selectedSession: context.read<SessionCubit>().state.selectedSession,
          placeholderTime: DateTime.now(),
        );
        await context.read<SessionCubit>().selectSession(routeSession);
      } else if (dest.isNewConversation) {
        final resolved = await context.read<SessionCubit>().startNewChat(
          destinationAgent,
          workspaceId: dest.workspaceId,
          owns: () => mounted && ConversationRouteOwnership.owns(context, dest),
        );
        // The New Conversation surface must have a single route identity. The
        // resolver may attach the restored workspace this route arrived
        // without, so make that resolved destination the visible URL instead of
        // leaving the history current destination and the URL disagreeing.
        if (mounted && resolved != null && resolved != dest) {
          navTrace('home.applySession', 'route=${destTrace(dest)} -> ${destTrace(resolved)} branch=new-align');
          _goAutomatically(resolved, from: dest);
        }
      } else if (dest.isConversationsList) {
        // The device conversation list is not a typed destination of its own:
        // it presents the resolved New Conversation destination for the device.
        final resolved = await context.read<SessionCubit>().startNewChat(
          destinationAgent,
          owns: () => mounted && ConversationRouteOwnership.owns(context, dest),
        );
        if (mounted && resolved != null) {
          navTrace('home.applySession', 'route=${destTrace(dest)} -> ${destTrace(resolved)} branch=conversationsList');
          _goAutomatically(resolved, from: dest);
        }
      }
    });
  }

  Future<void> _checkProviderSetupForActiveDevice(DeviceState state) async {
    final activeDevice = switch (state) {
      DeviceActive(:final activeAgent) => activeAgent,
      _ => null,
    };

    if (activeDevice == null || !activeDevice.isOnline) {
      // A transport restart is not evidence that provider configuration was
      // removed. Keep the last authoritative readiness result while offline.
      return;
    }

    if (_providerSetupDevice?.id == activeDevice.id ||
        _skippedDeviceId == activeDevice.id ||
        _lastCheckedDeviceId == activeDevice.id ||
        _isCheckingProviderSetup) {
      return;
    }

    final inputCubit = context.read<ConversationInputCubit>();
    final preferencesRepository = context.read<IDevicePreferencesRepository>();
    final cacheRepository = context.read<ConversationCacheRepository>();
    _isCheckingProviderSetup = true;
    try {
      final readiness = await getIt<ProviderSetupClient>().runtimeCheck(
        agent: activeDevice,
      );
      if (readiness.runtimeReady) {
        _initializeProviderSelection(
          device: activeDevice,
          readiness: readiness,
          inputCubit: inputCubit,
          preferencesRepository: preferencesRepository,
          cacheRepository: cacheRepository,
        );
      }
      if (!mounted) return;
      setState(() {
        _lastCheckedDeviceId = activeDevice.id;
        _providerSetupDevice = (!readiness.hasProvider) ? activeDevice : null;
      });
    } catch (_) {
      // Connection failures are indeterminate, not a "no providers" result.
      // Leave the current UI intact and allow a later reconnect to retry.
      if (mounted) {
        setState(() => _lastCheckedDeviceId = null);
      }
    } finally {
      _isCheckingProviderSetup = false;
    }
  }

  void _initializeProviderSelection({
    required DeviceConfig device,
    required ProviderReadinessDto readiness,
    required ConversationInputCubit inputCubit,
    required IDevicePreferencesRepository preferencesRepository,
    required ConversationCacheRepository cacheRepository,
    bool replaceExisting = false,
  }) {
    final providerId = readiness.activeProvider?.trim();
    final model = readiness.activeModel?.trim();
    if (providerId == null || providerId.isEmpty || model == null || model.isEmpty) {
      return;
    }

    final draft = cacheRepository.newConversationDraft(device.id);
    final hasExistingProvider =
        inputCubit.state.nextMessageProviderId?.trim().isNotEmpty == true ||
        preferencesRepository.getLastProvider(device.id)?.trim().isNotEmpty == true ||
        draft.providerId?.trim().isNotEmpty == true;
    final hasExistingModel =
        inputCubit.state.nextMessageModel?.trim().isNotEmpty == true ||
        preferencesRepository.getLastModel(device.id)?.trim().isNotEmpty == true ||
        draft.model?.trim().isNotEmpty == true;
    if (!replaceExisting && hasExistingProvider && hasExistingModel) return;

    if (!inputCubit.isClosed) {
      inputCubit.initializeProviderSelection(
        providerId: providerId,
        model: model,
        replaceExisting: replaceExisting,
      );
    }
    cacheRepository.setNewConversationDraft(
      device.id,
      providerId: providerId,
      model: model,
    );
    unawaited(
      Future.wait([
        preferencesRepository.setLastProvider(device.id, providerId),
        preferencesRepository.setLastModel(device.id, model),
      ]),
    );
  }

  void _dismissProviderSetupGate({
    bool skipped = false,
    ProviderReadinessDto? readiness,
  }) {
    final activeDevice = switch (context.read<DeviceCubit>().state) {
      DeviceActive(:final activeAgent) => activeAgent,
      _ => null,
    };
    if (!mounted) return;
    if (!skipped && activeDevice != null && readiness != null && readiness.runtimeReady) {
      _initializeProviderSelection(
        device: activeDevice,
        readiness: readiness,
        inputCubit: context.read<ConversationInputCubit>(),
        preferencesRepository: context.read<IDevicePreferencesRepository>(),
        cacheRepository: context.read<ConversationCacheRepository>(),
        replaceExisting: true,
      );
    }
    setState(() {
      if (skipped) {
        _skippedDeviceId = activeDevice?.id;
      } else {
        _skippedDeviceId = null;
      }
      _providerSetupDevice = null;
      _lastCheckedDeviceId = activeDevice?.id;
    });
  }

  @override
  Widget build(BuildContext context) {
    // The panel binds to the selected conversation's own device and id - the
    // same identity the details tab renders - never to the active device or to
    // a still-hydrating history, so a cold switch cannot mix new metadata with
    // the previous conversation's execution or usage.
    final selectedSession = context.select<SessionCubit, Session?>(
      (cubit) => cubit.state.selectedSession,
    );
    _rightPanelController.bind(
      deviceId: selectedSession?.deviceId,
      sessionId: selectedSession?.id,
    );

    return ConversationSearchShortcut(
      child: BlocListener<SessionCubit, SessionState>(
      listenWhen: (previous, current) {
        final previousSession = previous.selectedSession;
        final currentSession = current.selectedSession;
        return previousSession?.id != currentSession?.id || previousSession?.deviceId != currentSession?.deviceId;
      },
      listener: (context, state) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!context.mounted) return;
          final session = state.selectedSession;
          final deviceId = session?.deviceId;
          if (session == null || deviceId == null || session.id.isEmpty) return;
          // Only the first send that still owns its route may move it: the
          // typed draft it started from is carried by the submission, never
          // read back from the current history. Every other selection change
          // belongs to an explicit navigation (sidebar tap, Back/Forward, deep
          // link) that already owns the route, so it must never be overridden.
          final draft = context
              .read<SessionMessagesCubit>()
              .takeFirstTurnDraft(session.id);
          if (draft == null) return;
          final historyCtrl = getIt<ConversationHistoryController>();
          final destination = ConversationDestination.session(
            deviceId: deviceId,
            sessionId: session.id,
          );
          navTrace(
            'home.selectionListener',
            'promote ${destTrace(draft)} -> ${destTrace(destination)}',
          );
          if (_goAutomatically(destination, from: draft)) {
            historyCtrl.replaceCurrent(destination);
          }
        });
      },
      child: BlocListener<DeviceCubit, DeviceState>(
        listenWhen: (previous, current) {
          final previousDevice = previous is DeviceActive ? previous.activeAgent : null;
          final currentDevice = current is DeviceActive ? current.activeAgent : null;
          if (previousDevice?.id != currentDevice?.id) return true;
          // Entering the zero-device state is a Home-eligibility change even
          // when the active device did not change shape (pending -> empty).
          if (AccountLanding.shouldLeaveHome(current)) return true;
          return previousDevice?.isOnline != currentDevice?.isOnline;
        },
        listener: (context, state) {
          _leaveHomeWhenNoDeviceSurface();
          final activeDevice = state is DeviceActive ? state.activeAgent : null;
          if (_skippedDeviceId != null && _skippedDeviceId != activeDevice?.id) {
            _skippedDeviceId = null;
          }
          unawaited(_checkProviderSetupForActiveDevice(state));
        },
        child: LayoutBuilder(
          builder: (context, constraints) {
            final isDesktop = constraints.maxWidth > _tabletBreakpoint;

            return ValueListenableBuilder<bool>(
              valueListenable: WindowManagerService.compactModeListenable,
              builder: (context, isCompactWindow, _) {
                final deviceContent = widget.deviceContent;
                // One layout, always mounted: it owns the single right panel
                // presentation (dock or sheet), so crossing the 900 boundary
                // never remounts the conversation or hands the panel off
                // between two owners. At narrow widths the pinned sidebar is
                // suppressed because the drawer is Home's.
                final workspace = ConversationWorkspaceLayout(
                  showSidebar: isDesktop,
                  onSearch: () => unawaited(openConversationSearchShortcut(context)),
                  rightPanelController: _rightPanelController,
                  rightPanelTabRegistry: _rightPanelTabRegistry,
                  child:
                      deviceContent ??
                      _MainContent(
                        isMobile: !isDesktop,
                        rightPanelController: _rightPanelController,
                        onOpenFile: _openFileInRightPanel,
                        pendingCardReveal: _pendingCardReveal,
                      ),
                );
                return SchedulesChromeScope(
                  child: HomeKeyboardDismissHost(
                    hasDeviceContent: deviceContent != null,
                    child: HomeShellScaffold(
                      scaffoldKey: _scaffoldKey,
                      drawer: isDesktop ? null : const SidebarDrawer(),
                      body: Stack(
                        children: [
                          Positioned.fill(child: workspace),
                          if (_providerSetupDevice != null && deviceContent == null)
                            ProviderSetupGate(
                              device: _providerSetupDevice!,
                              onReady: (readiness) => _dismissProviderSetupGate(
                                readiness: readiness,
                              ),
                              onSkip: () => _dismissProviderSetupGate(skipped: true),
                            ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            );
          },
        ),
      ), // end BlocListener<DeviceCubit>
      ), // end ConversationSearchShortcut
    );
  }
}

// ─── Main content ─────────────────────────────────────────────────────────────

class _MainContent extends StatelessWidget {
  final bool isMobile;
  final RightPanelController? rightPanelController;
  final ValueChanged<String>? onOpenFile;
  final PendingCardRevealController pendingCardReveal;

  const _MainContent({
    required this.isMobile,
    required this.pendingCardReveal,
    this.rightPanelController,
    this.onOpenFile,
  });

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<DeviceCubit, DeviceState>(
      builder: (context, deviceState) {
        return BlocBuilder<SessionMessagesCubit, SessionMessagesState>(
          builder: (context, messagesState) {
            return BlocBuilder<SessionCubit, SessionState>(
              builder: (context, sessionState) {
                final visualState = messagesState.visualState;
                final activeDevice = deviceState is DeviceActive ? deviceState.activeAgent : null;
                final presentedSession = _resolvePresentedSession(
                  activeSessionId: messagesState.activeSessionId,
                  requestedSessionId: messagesState.requestedSessionId,
                  selectedSession: sessionState.selectedSession,
                  agentSessions: sessionState.agentSessions,
                );
                // The tool row of a background task is the remaining entry
                // point; it reads the presented Agent's capability here and
                // the plus menu reads the same capability through its
                // registry entry.
                final backgroundTasksAvailable = context.select<DeviceCapabilitiesCubit, bool>(
                  (cubit) => cubit.state
                      .getForAgent(presentedSession?.deviceId ?? '')
                      .backgroundCapableTools
                      .isNotEmpty,
                );
                final mainContent = _buildChat(
                  context,
                  presentedDeviceId: presentedSession?.deviceId,
                  messagesState: messagesState,
                  visualState: visualState,
                  backgroundTasksAvailable: backgroundTasksAvailable,
                );

                final conversation = Stack(
                  children: [
                    Positioned.fill(child: mainContent),
                    if (visualState.showAppBar)
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        child: ConversationAppBar(
                          key: ValueKey('app_bar_${presentedSession?.id ?? 'pending'}'),
                          sessionTitle: presentedSession?.title,
                          workspace: _workspaceFromSession(presentedSession),
                          device: activeDevice,
                          isMobile: isMobile,
                          onMenuPressed: isMobile ? () => Scaffold.of(context).openDrawer() : null,
                        ),
                      ),
                  ],
                );
                return Stack(
                  children: [
                    Positioned.fill(child: conversation),
                    if (messagesState.showDelayedLoading || messagesState.historyLoadError != null)
                      HistoryTransitionOverlay(
                        error: messagesState.historyLoadError,
                        onRetry: messagesState.historyLoadError == null
                            ? null
                            : context.read<SessionMessagesCubit>().retryHistoryLoad,
                      ),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }

  DeviceWorkspace? _workspaceFromSession(Session? session) {
    if (session == null) return null;
    final workspaceId = session.workspaceId?.trim();
    final execRoot =
        session.metadata?['execution_root']?.toString().trim() ??
        (session.workspacePath?.trim().isNotEmpty == true ? session.workspacePath!.trim() : null);

    if (workspaceId == null || workspaceId.isEmpty) {
      if (execRoot != null && execRoot.isNotEmpty) {
        final folderName = execRoot.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty).lastOrNull ?? 'Workspace';
        return DeviceWorkspace(
          id: execRootWorkspaceId(execRoot),
          name: folderName,
          path: execRoot,
          trustState: 'untrusted',
        );
      }
      return null;
    }

    final folderName = session.workspaceName?.trim().isNotEmpty == true
        ? session.workspaceName!.trim()
        : (execRoot != null && execRoot.isNotEmpty
              ? execRoot.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty).lastOrNull ?? 'Workspace'
              : workspaceId);

    return DeviceWorkspace(
      id: workspaceId,
      name: folderName,
      path: session.workspacePath ?? (execRoot ?? ''),
      trustState: session.workspaceTrustState ?? 'untrusted',
    );
  }

  Session? _resolvePresentedSession({
    required String? activeSessionId,
    String? requestedSessionId,
    required Session? selectedSession,
    required Map<String, List<Session>> agentSessions,
  }) {
    final targetId = activeSessionId ?? requestedSessionId ?? selectedSession?.id;
    if (targetId == null) return null;
    if (selectedSession?.id == targetId) return selectedSession;
    for (final sessions in agentSessions.values) {
      final match = sessions.where((s) => s.id == targetId).firstOrNull;
      if (match != null) return match;
    }
    return selectedSession;
  }

  Widget _buildChat(
    BuildContext context, {
    required String? presentedDeviceId,
    required SessionMessagesState messagesState,
    required ConversationVisualState visualState,
    required bool backgroundTasksAvailable,
  }) {
    final inputCubit = context.read<ConversationInputCubit>();
    final messagesCubit = context.read<SessionMessagesCubit>();
    final cacheRepository = context.read<ConversationCacheRepository>();
    final sessionId = messagesState.activeSessionId;
    final composerSessionId = messagesState.requestedSessionId ?? sessionId;
    final viewportAnchorEventId = presentedDeviceId == null || sessionId == null
        ? null
        : cacheRepository.sessionViewportAnchor(presentedDeviceId, sessionId);
    final hasActiveWork = messagesState.executionSnapshot?.hasActiveWork ?? messagesState.isProcessing;
    final activityEligible =
        messagesState.error == null &&
        messagesState.attentionState?.visualState == SessionAttentionVisualState.runningOrResuming;
    final mediaLoaders = getIt<ConversationMediaLoaderResolver>().resolve(
      presentedDeviceId,
    );
    final supportsPendingSteerSendNow = context.select<DeviceCapabilitiesCubit, bool>(
      (cubit) => cubit.state.getForAgent(presentedDeviceId ?? '').supportsPendingSteerSendNow,
    );

    final authOwnershipEpoch = context.select<AuthCubit?, String>((auth) {
      if (auth == null) return 'anonymous';
      final ownership = auth.ownershipGeneration;
      final state = auth.state;
      return state is AuthAuthenticated ? 'user:${state.userId}:$ownership' : 'anonymous:$ownership';
    });
    final markdownScopeKey =
        '${presentedDeviceId ?? ''}|${sessionId ?? ''}|'
        '${messagesState.historyOpenRevision}|$authOwnershipEpoch';

    final conversation = MarkdownRenderScope(
      scopeKey: markdownScopeKey,
      child: BackgroundToolControlsHost(
        deviceId: presentedDeviceId,
        child: BrainActivityView(
        key: ValueKey('$sessionId:${messagesState.historyOpenRevision}'),
        messagesStream: null,
        initialMessages: messagesState.messages,
        sessionId: sessionId,
        composerSessionId: composerSessionId,
        pendingCardReveal: pendingCardReveal,
        viewImageMediaLoader: mediaLoaders.viewImage,
        userAttachmentMediaLoader: mediaLoaders.attachment,
        attachmentCapability: () => context.read<DeviceCapabilitiesCubit>().state.getForAgent(presentedDeviceId ?? ''),
        initialViewportAnchorEventId: viewportAnchorEventId,
        followLatestOnOpen: hasActiveWork,
        activityEligible: activityEligible,
        executionSnapshot: messagesState.executionSnapshot,
        onViewportAnchorChanged: presentedDeviceId == null || sessionId == null
            ? null
            : (eventId) => cacheRepository.recordSessionViewportAnchor(
                presentedDeviceId,
                sessionId,
                eventId,
              ),
        visualState: visualState,
        pendingSteerCancellationRequestIds: messagesState.pendingSteerCancellationRequestIds,
        pendingSteerSendNowInFlightMessageIds: messagesState.pendingSteerSendNowInFlightMessageIds,
        supportsPendingSteerSendNow: supportsPendingSteerSendNow,
        hasOlderHistory: messagesState.hasOlderHistory,
        isOlderHistoryLoading: messagesState.isOlderHistoryLoading,
        olderHistoryError: messagesState.olderHistoryError,
        onLoadOlderHistory: messagesState.isHistoryLoading || messagesState.requestedSessionId != null
            ? null
            : messagesCubit.loadOlderHistory,
        hasNewerHistory: messagesState.hasNewerHistory,
        isNewerHistoryLoading: messagesState.isNewerHistoryLoading,
        newerHistoryError: messagesState.newerHistoryError,
        onLoadNewerHistory: messagesState.isHistoryLoading || messagesState.requestedSessionId != null
            ? null
            : messagesCubit.loadNewerHistory,
        onLoadAnchoredHistory: messagesState.isHistoryLoading || messagesState.requestedSessionId != null
            ? null
            : messagesCubit.loadAnchoredHistory,
        onSendMessage: (text, {intent = MessageDeliveryIntent.auto, sendStamp}) async {
          await inputCubit.sendMessage(text, intent: intent, sendStamp: sendStamp);
        },
        onStop: () async {
          await inputCubit.stop();
        },
      ),
      ),
    );
    return RightPanelOpenIntent(
      openFile: rightPanelController == null ? null : onOpenFile,
      openBackgroundTasks: rightPanelController == null || !backgroundTasksAvailable
          ? null
          : () => rightPanelController!.open(const RightPanelTab.backgroundTasks()),
      child: conversation,
    );
  }
}
