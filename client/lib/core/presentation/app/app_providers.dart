import 'dart:async';

import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/core/presentation/bloc/locale/locale_cubit.dart';
import 'package:sanad_client/core/presentation/bloc/app_error_cubit.dart';
import 'package:sanad_client/core/presentation/bloc/connection/connection_cubit.dart';
import 'package:sanad_client/core/presentation/bloc/debug_panel_cubit.dart';
import 'package:sanad_client/core/presentation/bloc/theme/theme_cubit.dart';
import 'package:sanad_client/core/presentation/state/app_log_store.dart';
import 'package:sanad_client/core/presentation/state/app_state.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/device_client_registry.dart';
import 'package:sanad_client/features/devices/domain/device_repository.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/gateway_connection_cubit.dart';
import 'package:sanad_client/features/devices/presentation/state/device_command_handler.dart';
import 'package:sanad_client/features/auth/domain/auth_repository.dart';
import 'package:sanad_client/features/auth/infrastructure/auth_service.dart';
import 'package:sanad_client/features/auth/presentation/bloc/auth_cubit.dart';
import 'package:sanad_client/features/auth/presentation/bloc/auth_state.dart';
import 'package:sanad_client/features/conversations/domain/conversation_client.dart';
import 'package:sanad_client/features/mcp/data/mcp_runtime_client.dart';
import 'package:sanad_client/features/dictation/domain/dictation_audio_capture.dart';
import 'package:sanad_client/features/dictation/domain/dictation_transport_resolver.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_model_cache.dart';
import 'package:sanad_client/features/voice/domain/services/voice_stream_service.dart';
import 'package:sanad_client/features/voice/presentation/bloc/voice_stream_cubit.dart';
import 'package:sanad_client/features/voice/presentation/bloc/voice_stream_state.dart';
import 'package:sanad_client/utils/phone_audio_handoff.dart';
import 'package:sanad_client/infrastructure/local_tools/local_tool_runtime_service.dart';
import 'package:sanad_client/infrastructure/socket/sanad_socket_service.dart';
import 'package:sanad_client/features/notifications/application/notification_platform_readiness.dart';
import 'package:sanad_client/features/notifications/application/notification_presence_store.dart';
import 'package:sanad_client/features/notifications/application/web_push_subscription_service.dart';
import 'package:sanad_client/features/notifications/data/notification_preferences_store.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_platform_adapter.dart';
import 'package:sanad_client/features/notifications/presentation/bloc/notification_settings_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/features/read_aloud/data/read_aloud_client.dart';
import 'package:sanad_client/features/read_aloud/data/read_aloud_player.dart';
import 'package:sanad_client/features/read_aloud/presentation/read_aloud_cubit.dart';
import 'package:sanad_client/features/client_cli/presentation/bloc/client_cli_cubit.dart';
import 'package:sanad_client/features/client_cli/domain/client_cli_platform.dart';
import 'package:sanad_client/features/client_cli/data/client_cli_approval_coordinator.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:provider/provider.dart';
import 'package:toastification/toastification.dart';

import 'package:sanad_client/core/presentation/bloc/appearance/appearance_cubit.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_state.dart';

class AppProviders extends StatelessWidget {
  final ThemeMode initialTheme;
  final Locale initialLocale;
  final AppearanceState initialAppearance;
  final Widget child;

  const AppProviders({
    super.key,
    required this.initialTheme,
    required this.initialLocale,
    this.initialAppearance = const AppearanceState(),
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final appState = getIt<AppState>();
    final authService = appState.authService;
    final socketService = appState.brainSocketController;
    final localToolRuntime = appState.localToolRuntime;
    final agentCommandHandler = appState.agentCommandHandler;
    final logStore = appState.logStore;
    final connectionCoordinator = getIt<DeviceConnectionCoordinator>();
    final notificationPresence = getIt<NotificationPresenceStore>();

    return MultiBlocProvider(
      providers: [
        BlocProvider(
          create: (_) => AppearanceCubit(
            initialAppearance,
            connectionCoordinator: connectionCoordinator,
          ),
        ),
        BlocProvider(create: (_) => ThemeCubit(initialTheme)),
        BlocProvider(
          create: (_) => LocaleCubit(
            initialLocale,
            // A language change while connected re-declares locale and
            // notification_capable on the local socket.
            onLocaleChanged: () => connectionCoordinator.localSocketService.publishNotificationPreferences(),
          ),
        ),
        // What the user is looking at, written by the window lifecycle and the
        // mounted conversation surface. Provided rather than read from the
        // registry by widgets so a surface without the provider stays inert.
        Provider<NotificationPresenceStore>.value(value: notificationPresence),
        BlocProvider(
          create: (_) {
            // One app-scoped owner of permission and preferences: the display
            // pipeline reads it and Settings edits it.
            final cubit = NotificationSettingsCubit(
              store: getIt<NotificationPreferencesStore>(),
              adapter: getIt<NotificationPlatformAdapter>(),
              webPush: getIt<WebPushSubscriptionService>(),
              // The pipeline releases the first permission read once the
              // platform objects exist, so the cold-start probe reports the real
              // answer instead of a race with initialization.
              platformReadiness: getIt<NotificationPlatformReadiness>(),
              // A change belongs to this device, so it is re-declared to the
              // locally attached Agent. It never travels through the account:
              // no other device's choices change, and live cloud declaration
              // waits for the hosted relay (174e); re-authenticating a cloud
              // socket is not a safe update path.
              publishPreferences: (_) {
                connectionCoordinator.localSocketService.publishNotificationPreferences();
              },
            );
            // The first load is driven by the pipeline, not here: it must run
            // after the platform has initialized, and the bridge is what starts
            // that pipeline (see NotificationBridge._startPipeline).
            return cubit;
          },
        ),
        BlocProvider(create: (_) => AppErrorCubit()),
        BlocProvider(create: (_) => DebugPanelCubit()),
        BlocProvider(
          create: (_) {
            final cubit = AuthCubit(authRepository: getIt<IAuthRepository>());
            unawaited(cubit.init());
            return cubit;
          },
        ),
        BlocProvider(
          create: (_) => ConnectionCubit(
            socketService: socketService,
          ),
        ),
        BlocProvider(
          create: (_) {
            final cubit = DeviceCubit(
              socketService: socketService,
              agentRepository: getIt<IDeviceRepository>(),
              agentClientRegistry: getIt<IDeviceClientRegistry>(),
              conversationClientRegistry: getIt<ManagedConversationClientRegistry>(),
            );
            unawaited(cubit.init());
            return cubit;
          },
        ),
        BlocProvider(
          create: (context) => DeviceCapabilitiesCubit(
            capabilities: getIt<DeviceCapabilitiesStore>(),
            agentCubit: context.read<DeviceCubit>(),
          ),
        ),
        BlocProvider(
          create: (context) => GatewayConnectionCubit(
            authCubit: context.read<AuthCubit>(),
            deviceCubit: context.read<DeviceCubit>(),
            connectionCoordinator: getIt<DeviceConnectionCoordinator>(),
          ),
        ),
        BlocProvider(
          create: (context) => VoiceStreamCubit(
            voiceStreamService: VoiceStreamService(),
            connectionCoordinator: getIt<DeviceConnectionCoordinator>(),
          ),
        ),
        BlocProvider(
          create: (_) => DictationCubit(
            resolver: DictationTransportResolver(
              connectionCoordinator: getIt<DeviceConnectionCoordinator>(),
              // The hosted branch reads the Agent's relay advertisement and frame
              // bound from the same capability store the mic button gates on.
              capabilities: getIt<DeviceCapabilitiesStore>(),
            ),
            capture: dictationCaptureFactory(),
            // Known capability answers gate the source choice; an unfetched
            // device falls back to the source projection in the cubit.
            sourceSelectionSupported: (deviceId) =>
                getIt<DeviceCapabilitiesStore>().capabilitiesByAgentId[deviceId]?.supportsDictationSourceSelection,
            modelCache: getIt<DictationModelCache>(),
          ),
        ),
        BlocProvider(
          create: (_) => getIt<ProviderUsageCubit>(),
        ),
        // One app-scoped read-aloud owner: the conversation scope drives
        // readings through it and the Models page samples voices through
        // the same cubit and player, so a sample can never open a second
        // output beside a reply being read.
        BlocProvider(
          create: (context) {
            final voice = context.read<VoiceStreamCubit>();
            final session = PhoneReadAloudSession();
            late final ReadAloudCubit cubit;
            cubit = ReadAloudCubit(
              client: getIt<ReadAloudClient>(),
              player: ReadAloudPlayer(session: session, onHandoff: () => cubit.stop()),
              session: session,
              microphoneBusy: () => voice.state.isSessionActive || PhoneAudioHandoff.shared.dictating,
            );
            return cubit;
          },
        ),
        // Client CLI is desktop-only; remote-only platforms never resolve its
        // host, so they must not mount its settings cubit either.
        if (ClientCliPlatform.isSupported)
          BlocProvider(
            create: (_) {
              final cubit = getIt<ClientCliCubit>();
              unawaited(cubit.load());
              return cubit;
            },
          ),
      ],
      child: MultiProvider(
        providers: [
          Provider<AuthService>.value(value: authService),
          Provider<SanadSocketService>.value(value: socketService),
          Provider<McpRuntimeClient>.value(value: getIt<McpRuntimeClient>()),
          Provider<LocalToolRuntimeService>.value(value: localToolRuntime),
          Provider<DeviceCommandHandler>.value(value: agentCommandHandler),
          Provider<AppLogStore>.value(value: logStore),
          Provider<DeviceConnectionCoordinator>.value(
            value: connectionCoordinator,
          ),
          Provider<ClientCliApprovalCoordinator>.value(
            value: getIt<ClientCliApprovalCoordinator>(),
          ),
          // App-scoped so route changes, locale rebuilds, and conversation
          // switches keep each conversation's in-memory tabs until restart.
          ChangeNotifierProvider<RightPanelController>(
            create: (_) => RightPanelController(),
          ),
        ],
        child: MultiBlocListener(
          listeners: [
            BlocListener<AuthCubit, AuthState>(
              listenWhen: (before, after) =>
                  before is AuthAuthenticated && (after is! AuthAuthenticated || before.userId != after.userId),
              listener: (context, _) => context.read<ReadAloudCubit>().stop(),
            ),
            BlocListener<VoiceStreamCubit, VoiceStreamState>(
              listenWhen: (before, after) => !before.isSessionActive && after.isSessionActive,
              listener: (context, _) => context.read<ReadAloudCubit>().stopSample(),
            ),
          ],
          child: ToastificationWrapper(child: child),
        ),
      ),
    );
  }
}
