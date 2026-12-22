import 'package:logging/logging.dart';
import 'package:sanad_client/core/navigation/app_routes.dart';
import 'package:sanad_client/core/navigation/conversation_destination.dart';
import 'package:sanad_client/core/navigation/device_product_surface.dart';
import 'package:sanad_client/core/navigation/nav_trace.dart';
import 'package:sanad_client/core/navigation/navigation_history_controller.dart';
import 'package:sanad_client/core/navigation/route_refresh_notifier.dart';
import 'package:sanad_client/features/auth/presentation/bloc/auth_cubit.dart';
import 'package:sanad_client/features/auth/presentation/bloc/auth_state.dart';
import 'package:sanad_client/features/auth/presentation/screens/splash_screen.dart';
import 'package:sanad_client/features/devices/presentation/bloc/gateway_connection_cubit.dart';
import 'package:sanad_client/features/devices/domain/models/gateway_connection_status.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:sanad_client/features/home/presentation/screens/home_screen.dart';
import 'package:sanad_client/features/settings/presentation/screens/settings_screen.dart';
import 'package:sanad_client/features/devices/presentation/screens/add_device_screen.dart';
import 'package:sanad_client/features/devices/presentation/screens/onboarding_setup_screen.dart';
import 'package:sanad_client/features/mcp/presentation/screens/mcp_server_management_screen.dart';
import 'package:sanad_client/features/mcp/presentation/screens/add_mcp_server_screen.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_runtime_models.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_server_config.dart';
import 'package:sanad_client/features/schedules/presentation/screens/schedules_route_surface.dart';
import 'package:sanad_client/features/settings/domain/capabilities_tab.dart';
import 'package:sanad_client/features/settings/presentation/screens/capabilities_route_surface.dart';
import 'package:sanad_client/core/presentation/screens/not_found_screen.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

typedef AppRouteBuilder = Widget Function(BuildContext context, GoRouterState state);
typedef AppRouteErrorBuilder = Widget Function(BuildContext context, GoRouterState state);

class AppRouterBuilders {
  const AppRouterBuilders({
    this.splashBuilder,
    this.loginBuilder,
    this.homeBuilder,
    this.settingsBuilder,
    this.stdioMcpSettingsBuilder,
    this.mcpServersBuilder,
    this.addMcpServerBuilder,
    this.agentsBuilder,
    this.addAgentBuilder,
    this.onboardingBuilder,
    this.schedulesBuilder,
    this.scheduleDetailBuilder,
    this.capabilitiesBuilder,
    this.errorBuilder,
  });

  final AppRouteBuilder? splashBuilder;
  final AppRouteBuilder? loginBuilder;
  final AppRouteBuilder? homeBuilder;
  final AppRouteBuilder? settingsBuilder;
  final AppRouteBuilder? stdioMcpSettingsBuilder;
  final AppRouteBuilder? mcpServersBuilder;
  final AppRouteBuilder? addMcpServerBuilder;
  final AppRouteBuilder? agentsBuilder;
  final AppRouteBuilder? addAgentBuilder;
  final AppRouteBuilder? onboardingBuilder;

  /// Overrides the device schedule list page (Task 139 C1).
  final AppRouteBuilder? schedulesBuilder;

  /// Overrides the schedule detail page (Task 139 C1).
  final AppRouteBuilder? scheduleDetailBuilder;

  /// Overrides the main-pane capabilities surface.
  final AppRouteBuilder? capabilitiesBuilder;

  final AppRouteErrorBuilder? errorBuilder;
}

/// Holds the [GoRouter] instance together with its [GoRouterHistorySync].
///
/// Returned by [AppRouter.createRouter] so callers get both the router config
/// and the history synchronization object in one bundle.
class AppRouterSetup {
  final GoRouter router;
  final GoRouterHistorySync historySync;

  AppRouterSetup({
    required this.router,
    required this.historySync,
  });
}

class AppRouter {
  static AppRouterSetup createRouter(
    AuthCubit authCubit, {
    GatewayConnectionCubit? gatewayConnectionCubit,
    String? initialLocation,
    GlobalKey<NavigatorState>? navigatorKey,
    AppRouterBuilders builders = const AppRouterBuilders(),
    ConversationHistoryController? historyController,
  }) {
    final controller = historyController ?? ConversationHistoryController();

    final router = GoRouter(
      navigatorKey: navigatorKey,
      initialLocation: initialLocation ?? AppRoutes.splash,
      refreshListenable: RouteRefreshNotifier(
        authCubit.stream,
        gatewayConnectionCubit?.stream,
      ),
      redirect: (context, state) {
        return handleRedirect(
          authCubit.state,
          uri: state.uri,
          matchedLocation: state.matchedLocation,
          gatewayStatus: gatewayConnectionCubit?.state,
        );
      },
      routes: [
        GoRoute(
          path: AppRoutes.splash,
          pageBuilder: (context, state) => _buildSplashPage(
            context,
            state,
            builders.splashBuilder ?? builders.loginBuilder,
            bootstrapGateway: true,
          ),
        ),
        GoRoute(
          path: AppRoutes.login,
          pageBuilder: (context, state) => _buildSplashPage(
            context,
            state,
            builders.loginBuilder ?? builders.splashBuilder,
            bootstrapGateway: false,
          ),
        ),
        GoRoute(
          path: AppRoutes.home,
          pageBuilder: (context, state) => _buildHomePage(
            context,
            state,
            builders.homeBuilder,
          ),
        ),
        GoRoute(
          path: AppRoutes.conversations,
          pageBuilder: (context, state) => _buildHomePage(
            context,
            state,
            builders.homeBuilder,
          ),
        ),
        GoRoute(
          path: AppRoutes.newConversation,
          pageBuilder: (context, state) => _buildHomePage(
            context,
            state,
            builders.homeBuilder,
          ),
        ),
        // The schedule routes are declared before [AppRoutes.session]: both
        // `/conversations/:deviceId/schedules` and a session path have three
        // segments, and GoRouter matches in declaration order, so `schedules`
        // must not be captured as a session id.
        GoRoute(
          path: AppRoutes.schedules,
          pageBuilder: (context, state) => _buildPlainPage(
            context,
            state,
            builders.schedulesBuilder ?? _defaultSchedulesBuilder,
          ),
        ),
        GoRoute(
          path: AppRoutes.scheduleDetail,
          pageBuilder: (context, state) => _buildPlainPage(
            context,
            state,
            builders.scheduleDetailBuilder ?? _defaultScheduleDetailBuilder,
          ),
        ),
        // The capabilities surface is hosted by HomeScreen like the schedule
        // pages, and declared before [AppRoutes.session] for the same reason:
        // `capabilities` must not be captured as a session id.
        GoRoute(
          path: AppRoutes.capabilities,
          pageBuilder: (context, state) => _buildPlainPage(
            context,
            state,
            builders.capabilitiesBuilder ?? _defaultCapabilitiesBuilder,
          ),
        ),
        GoRoute(
          path: AppRoutes.session,
          pageBuilder: (context, state) => _buildHomePage(
            context,
            state,
            builders.homeBuilder,
          ),
        ),
        GoRoute(
          path: AppRoutes.settings,
          builder: builders.settingsBuilder ?? (context, state) => const SettingsScreen(),
        ),
        GoRoute(
          path: AppRoutes.stdioMcpSettings,
          // A legacy deep link to the removed MCP destination opens the
          // capabilities page on its Connectors tab instead of a second entry.
          redirect: (context, state) => _legacyCapabilitiesLocation('connectors'),
          builder: builders.stdioMcpSettingsBuilder ?? (context, state) => const McpServerManagementScreen(),
        ),
        GoRoute(
          path: AppRoutes.mcpServers,
          redirect: (context, state) => _legacyCapabilitiesLocation('connectors'),
          builder: builders.mcpServersBuilder ?? (context, state) => const McpServerManagementScreen(),
        ),
        GoRoute(
          path: AppRoutes.addMcpServer,
          builder:
              builders.addMcpServerBuilder ??
              (context, state) {
                final extra = state.extra;
                final payload = extra is Map ? Map<String, dynamic>.from(extra) : const <String, dynamic>{};
                return AddMcpServerScreen(
                  device: payload['device'] as DeviceConfig?,
                  workspaceId: payload['workspaceId']?.toString(),
                  scopeLabel: payload['scopeLabel']?.toString(),
                  scope: payload['scope'] is McpConfigScope
                      ? payload['scope'] as McpConfigScope
                      : McpConfigScope.global,
                  initialConfig: payload['initialConfig'] as McpServerConfig?,
                );
              },
        ),
        GoRoute(
          path: AppRoutes.agents,
          redirect: builders.agentsBuilder == null ? (context, state) => '${AppRoutes.settings}?section=device' : null,
          builder: builders.agentsBuilder ?? (context, state) => const SettingsScreen(),
        ),
        GoRoute(
          path: AppRoutes.addAgent,
          builder: builders.addAgentBuilder ?? (context, state) => const AddDeviceScreen(),
        ),
        GoRoute(
          path: AppRoutes.onboarding,
          builder: builders.onboardingBuilder ?? (context, state) => const OnboardingSetupScreen(),
        ),
      ],
      errorBuilder:
          builders.errorBuilder ??
          (context, state) => NotFoundScreen(
            errorMessage: state.uri.path,
          ),
    );

    final historySync = GoRouterHistorySync(
      controller: controller,
      router: router,
    );

    return AppRouterSetup(
      router: router,
      historySync: historySync,
    );
  }

  static String? handleRedirect(
    AuthState authState, {
    required Uri uri,
    required String matchedLocation,
    GatewayConnectionStatus? gatewayStatus,
  }) {
    navTrace('router.redirect', 'uri=${uri.path} matched=$matchedLocation');
    final currentUri = uri;
    final isLoggingIn = matchedLocation == AppRoutes.login;
    final isSplash = matchedLocation == AppRoutes.splash;
    final isOnboarding = matchedLocation == AppRoutes.onboarding;
    final isAddAgent = matchedLocation == AppRoutes.addAgent;

    final isLocalInstalled =
        AppPlatform.isDesktop && gatewayStatus != null && gatewayStatus.localGateway != LocalGatewayStatus.notFound;
    final isLocalReady = AppPlatform.isDesktop && gatewayStatus?.isLocalConnected == true;

    // A ready desktop-local Agent is sufficient runtime authority even when
    // cloud authentication is absent. If bootstrap previously fell back to an
    // unauthenticated surface, route refresh must recover to Home without a
    // manual Run Local action.
    if (authState is! AuthAuthenticated &&
        authState is! AuthCompleting &&
        isLocalReady &&
        (isSplash || isLoggingIn || isOnboarding)) {
      final requestedLocation = currentUri.queryParameters['from'];
      return _debugRedirect(
        requestedLocation != null && requestedLocation.isNotEmpty
            ? requestedLocation
            : (gatewayStatus?.recommendedRoute ?? AppRoutes.home),
        authState: authState,
        uri: currentUri,
        matchedLocation: matchedLocation,
        reason: 'desktop_local_ready_redirect',
      );
    }

    // 1. Authenticated state
    if (authState is AuthAuthenticated) {
      if (isLoggingIn) {
        final requestedLocation = _authenticatedAppLocation(
          currentUri.queryParameters['from'],
        );
        if (requestedLocation != null) {
          return _debugRedirect(
            Uri(
              path: AppRoutes.splash,
              queryParameters: {'from': requestedLocation},
            ).toString(),
            authState: authState,
            uri: currentUri,
            matchedLocation: matchedLocation,
            reason: 'authenticated_login_redirect_to_bootstrap_with_from',
          );
        }
        return _debugRedirect(
          AppRoutes.splash,
          authState: authState,
          uri: currentUri,
          matchedLocation: matchedLocation,
          reason: 'authenticated_login_redirect_to_bootstrap',
        );
      }

      // If the user is on the splash screen but bootstrapping is already complete,
      // redirect them to the requested or recommended route to avoid race conditions.
      if (isSplash) {
        final isReady = AppPlatform.isDesktop
            ? (gatewayStatus?.isLocalConnected == true || gatewayStatus?.isCloudReady == true)
            : (gatewayStatus?.isCloudReady == true || gatewayStatus?.sanadGateway == SanadGatewayStatus.disconnected);
        if (isReady) {
          final requestedLocation = _authenticatedAppLocation(
            currentUri.queryParameters['from'],
          );
          final recommendedLocation = _authenticatedAppLocation(
            gatewayStatus?.recommendedRoute,
          );
          final target = requestedLocation ?? recommendedLocation ?? AppRoutes.home;
          return _debugRedirect(
            target,
            authState: authState,
            uri: currentUri,
            matchedLocation: matchedLocation,
            reason: 'authenticated_bootstrap_complete_redirect',
          );
        }
      }

      return _debugRedirect(
        null,
        authState: authState,
        uri: currentUri,
        matchedLocation: matchedLocation,
        reason: 'allowed',
      );
    }

    // 2. Unauthenticated / Loading / Initial on Desktop with Local Gateway (Offline Mode)
    if (isLocalInstalled) {
      return _debugRedirect(
        null,
        authState: authState,
        uri: currentUri,
        matchedLocation: matchedLocation,
        reason: 'desktop_offline_mode_allowed',
      );
    }

    // 3. Unauthenticated / Loading / Initial without Local Gateway
    if (authState is AuthInitial || authState is AuthLoading || authState is AuthCompleting) {
      if (isSplash || isLoggingIn || (AppPlatform.isDesktop && isOnboarding)) {
        return _debugRedirect(
          null,
          authState: authState,
          uri: currentUri,
          matchedLocation: matchedLocation,
          reason: 'auth_bootstrap_route_allowed',
        );
      }
      return _debugRedirect(
        _authLocationWithReturnTo(AppRoutes.splash, currentUri),
        authState: authState,
        uri: currentUri,
        matchedLocation: matchedLocation,
        reason: 'auth_bootstrap_required',
      );
    }

    // AuthUnauthenticated / AuthError without Local Gateway
    if (AppPlatform.isDesktop) {
      if (isSplash || isLoggingIn || isOnboarding || isAddAgent) {
        return _debugRedirect(
          null,
          authState: authState,
          uri: currentUri,
          matchedLocation: matchedLocation,
          reason: 'desktop_unauth_route_allowed',
        );
      }
      return _debugRedirect(
        _authLocationWithReturnTo(AppRoutes.splash, currentUri),
        authState: authState,
        uri: currentUri,
        matchedLocation: matchedLocation,
        reason: 'desktop_unauth_bootstrap_required',
      );
    }

    // Non-desktop (Mobile/Web) unauthenticated
    if (isSplash) {
      return _debugRedirect(
        AppRoutes.login,
        authState: authState,
        uri: currentUri,
        matchedLocation: matchedLocation,
        reason: 'non_desktop_unauth_login_required',
      );
    }
    if (isLoggingIn) {
      return _debugRedirect(
        null,
        authState: authState,
        uri: currentUri,
        matchedLocation: matchedLocation,
        reason: 'login_allowed',
      );
    }
    return _debugRedirect(
      _authLocationWithReturnTo(AppRoutes.login, currentUri),
      authState: authState,
      uri: currentUri,
      matchedLocation: matchedLocation,
      reason: 'login_required',
    );
  }

  static final _logger = Logger('AppRouter');

  static String? _debugRedirect(
    String? redirect, {
    required AuthState authState,
    required Uri uri,
    required String matchedLocation,
    required String reason,
  }) {
    final redirectPath = redirect == null ? 'allow' : Uri.parse(redirect).path;
    // Noise reduction: the allow case fires on every navigation and drowns the
    // actionable redirect decisions. Keep allow at fine, redirects at info.
    final logLine =
        'AppRouterRedirect: auth=${authState.runtimeType} '
        'desktop=${AppPlatform.isDesktop} location=$matchedLocation '
        'uriPath=${uri.path} redirectPath=$redirectPath reason=$reason';
    if (redirect == null) {
      _logger.fine(logLine);
    } else {
      _logger.info(logLine);
    }
    return redirect;
  }

  static String? _authenticatedAppLocation(String? location) {
    if (location == null || location.isEmpty) return null;
    final uri = Uri.tryParse(location);
    if (uri == null || uri.hasScheme || uri.host.isNotEmpty) return null;
    final path = uri.path;
    if (path.isEmpty || path == AppRoutes.splash || path == AppRoutes.login) {
      return null;
    }
    return uri.toString();
  }

  static String _authLocationWithReturnTo(String authPath, Uri currentUri) {
    final requestedLocation = _requestedLocation(currentUri);
    if (requestedLocation == authPath) return authPath;
    return Uri(
      path: authPath,
      queryParameters: {
        'from': requestedLocation,
      },
    ).toString();
  }

  static String _requestedLocation(Uri uri) {
    final path = uri.path.isEmpty ? AppRoutes.splash : uri.path;
    final query = Map<String, String>.from(uri.queryParameters)..remove('from');
    return Uri(path: path, queryParameters: query.isEmpty ? null : query).toString();
  }

  static Page<void> _buildHomePage(
    BuildContext context,
    GoRouterState state,
    AppRouteBuilder? overrideBuilder,
  ) {
    final destination = ConversationDestination.fromRouteParams(
      deviceId: state.pathParameters['deviceId'],
      sessionId: state.pathParameters['sessionId'],
      queryParameters: state.uri.queryParameters,
      isNew: state.matchedLocation == AppRoutes.newConversation || state.uri.path.endsWith('/new'),
    );

    navTrace('router.buildHome', 'uri=${state.uri} parsed=${destTrace(destination)}');

    final child =
        overrideBuilder?.call(context, state) ??
        HomeScreen(
          destination: destination,
        );

    return NoTransitionPage<void>(
      key: const ValueKey('home-router-page'),
      child: child,
    );
  }

  /// The device schedule list page (Task 139 C1).
  ///
  /// 139-07 hosts both Schedules routes in the device chrome, so the page keeps
  /// the real sidebar and the chrome's one device-scoped schedules cubit.
  static Widget buildSchedulesPage({required String deviceId}) =>
      DeviceProductSurfaceScope(
        surface: DeviceProductSurface.schedules,
        child: HomeScreen(deviceContent: SchedulesRouteSurface(deviceId: deviceId)),
      );

  /// The schedule detail page (Task 139 C1), hosted the same way.
  static Widget buildScheduleDetailPage({required String deviceId, required String scheduleId}) =>
      DeviceProductSurfaceScope(
        surface: DeviceProductSurface.schedules,
        child: HomeScreen(
          deviceContent: SchedulesRouteSurface(deviceId: deviceId, scheduleId: scheduleId),
        ),
      );

  static Widget _defaultSchedulesBuilder(BuildContext context, GoRouterState state) =>
      buildSchedulesPage(deviceId: state.pathParameters['deviceId'] ?? '');

  static Widget _defaultScheduleDetailBuilder(BuildContext context, GoRouterState state) =>
      buildScheduleDetailPage(
        deviceId: state.pathParameters['deviceId'] ?? '',
        scheduleId: state.pathParameters['scheduleId'] ?? '',
      );

  /// The capabilities surface hosted in the device chrome.
  static Widget buildCapabilitiesPage({required String deviceId, String? tab}) =>
      DeviceProductSurfaceScope(
        surface: DeviceProductSurface.capabilities,
        child: HomeScreen(
          deviceContent: CapabilitiesRouteSurface(
            deviceId: deviceId,
            initialTab: CapabilityTab.fromWire(tab) ?? CapabilityTab.connectors,
          ),
        ),
      );

  static Widget _defaultCapabilitiesBuilder(BuildContext context, GoRouterState state) =>
      buildCapabilitiesPage(
        deviceId: state.pathParameters['deviceId'] ?? '',
        tab: state.uri.queryParameters['tab'],
      );

  /// The capabilities location that owns a removed Settings destination.
  ///
  /// Kept as one owner so every legacy deep link lands on the same page and
  /// tab instead of reopening a destination that no longer exists.
  static String _legacyCapabilitiesLocation(String tab) => Uri(
    path: AppRoutes.settings,
    queryParameters: {'section': 'capabilities', 'tab': tab},
  ).toString();

  /// A device-scoped route that is not the conversation surface itself.
  static Page<void> _buildPlainPage(
    BuildContext context,
    GoRouterState state,
    AppRouteBuilder builder,
  ) => NoTransitionPage<void>(
    key: ValueKey('device-page-${state.matchedLocation}'),
    child: builder(context, state),
  );

  static Page<void> _buildSplashPage(    BuildContext context,
    GoRouterState state,
    AppRouteBuilder? overrideBuilder, {
    required bool bootstrapGateway,
  }) {
    final child =
        overrideBuilder?.call(context, state) ??
        SplashScreen(
          requestedLocation: state.uri.queryParameters['from'],
          bootstrapGateway: bootstrapGateway,
        );
    return NoTransitionPage<void>(
      key: ValueKey(bootstrapGateway ? 'auth-bootstrap-page' : 'login-page'),
      child: child,
    );
  }
}
