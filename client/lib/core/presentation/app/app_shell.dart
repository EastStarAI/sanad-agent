import 'dart:async';

import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/core/navigation/app_router.dart';
import 'package:sanad_client/core/navigation/navigation_history_controller.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_cubit.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_state.dart';
import 'package:sanad_client/core/presentation/bloc/locale/locale_cubit.dart';
import 'package:sanad_client/core/theme/app_themes.dart';
import 'package:sanad_client/features/auth/presentation/bloc/auth_cubit.dart';
import 'package:sanad_client/features/auth/presentation/bloc/auth_state.dart';
import 'package:sanad_client/features/auth/presentation/widgets/device_login_challenge_overlay.dart';
import 'package:sanad_client/features/client_cli/presentation/widgets/client_cli_approval_overlay.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_state.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/devices/presentation/bloc/gateway_connection_cubit.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_controller.dart';
import 'package:sanad_client/core/presentation/widgets/app_background_wrapper.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/responsive_window_wrapper.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

class AppShell extends StatefulWidget {
  final GlobalKey<NavigatorState> navigatorKey;

  const AppShell({
    super.key,
    required this.navigatorKey,
  });

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  AppRouterSetup? _routerSetup;

  /// Last observed authenticated identity. Used to detect sign-out and account
  /// switches, which must not inherit the previous identity's navigation history.
  String? _authenticatedUserId;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _routerSetup ??= AppRouter.createRouter(
      context.read<AuthCubit>(),
      gatewayConnectionCubit: context.read<GatewayConnectionCubit>(),
      navigatorKey: widget.navigatorKey,
      historyController: getIt<ConversationHistoryController>(),
    );
  }

  @override
  Widget build(BuildContext context) {
    return MultiBlocListener(
      listeners: [
        BlocListener<DeviceCubit, DeviceState>(
          listener: (context, deviceState) {
            final agents = switch (deviceState) {
              DeviceActive(:final agents) => agents,
              DeviceNoActive(:final agents) => agents,
              _ => null,
            };
            if (agents != null) {
              // A device that left the inventory takes its panel state with it.
              context.read<RightPanelController>().retainDevices(agents.map((agent) => agent.id));
            }
            if (deviceState is DeviceActive) {
              final activeAgent = deviceState.activeAgent;
              final capsState = context.read<DeviceCapabilitiesCubit>().state;
              var caps = capsState.getForAgent(activeAgent.id);
              if (caps.appearance == null && activeAgent.cloudDeviceId != null) {
                caps = capsState.getForAgent(activeAgent.cloudDeviceId!);
              }
              if (caps.appearance == null && activeAgent.hardwareId != null) {
                caps = capsState.getForAgent(activeAgent.hardwareId!);
              }
              unawaited(
                context.read<AppearanceCubit>().setActiveAgent(
                  activeAgent,
                  remoteAppearance: caps.appearance,
                ),
              );
            }
          },
        ),
        BlocListener<DeviceCapabilitiesCubit, DeviceCapabilitiesState>(
          listener: (context, capsState) {
            final activeAgent = context.read<AppearanceCubit>().activeAgent;
            if (activeAgent != null) {
              var caps = capsState.getForAgent(activeAgent.id);
              if (caps.appearance == null && activeAgent.cloudDeviceId != null) {
                caps = capsState.getForAgent(activeAgent.cloudDeviceId!);
              }
              if (caps.appearance == null && activeAgent.hardwareId != null) {
                caps = capsState.getForAgent(activeAgent.hardwareId!);
              }
              if (caps.appearance != null) {
                unawaited(
                  context.read<AppearanceCubit>().onCapabilitiesReceived(
                    activeAgent.id,
                    caps.appearance,
                  ),
                );
              }
            }
          },
        ),
        BlocListener<AuthCubit, AuthState>(
          listener: (context, authState) {
            final userId = authState is AuthAuthenticated ? authState.userId : null;
            final previousUserId = _authenticatedUserId;
            _authenticatedUserId = userId;
            if (previousUserId == null || previousUserId == userId) return;
            // Navigation history and panel state describe one authenticated
            // identity's own conversations. Sign-out or a different account
            // must not inherit them.
            getIt<ConversationHistoryController>().clear();
            context.read<RightPanelController>().clear();
          },
        ),
      ],
      child: BlocBuilder<AppearanceCubit, AppearanceState>(
        builder: (context, appearance) => BlocBuilder<LocaleCubit, Locale>(
          builder: (context, locale) {
            final activeTheme = AppThemes.themeForStyle(
              appearance.themeStyle,
              fontFamily: appearance.fontFamily,
              primaryColor: appearance.primaryColor,
            );
            return MaterialApp.router(
              routerConfig: _routerSetup!.router,
              title: 'Sanad',
              debugShowCheckedModeBanner: false,
              theme: activeTheme,
              darkTheme: activeTheme,
              themeMode: appearance.themeStyle.themeMode,
              locale: locale,
              supportedLocales: kSupportedLocales,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              builder: (context, child) => BackdropGroup(
                child: MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    textScaler: TextScaler.linear(appearance.fontSizeScale.factor),
                  ),
                  child: DeviceLoginChallengeOverlay(
                    child: ClientCliApprovalOverlay(
                      child: ResponsiveWindowWrapper(
                        child: AppBackgroundWrapper(
                          child: child ?? const SizedBox(),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
