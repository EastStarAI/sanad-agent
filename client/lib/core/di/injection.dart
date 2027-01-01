import 'package:get_it/get_it.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:universal_io/io.dart';
import 'package:sanad_client/core/config/app_config.dart';
import 'package:sanad_client/core/navigation/navigation_history_controller.dart';
import 'package:sanad_client/features/devices/data/daemon/local_daemon_controller.dart';
import 'package:sanad_client/features/devices/data/daemon/standalone_daemon_controller.dart';
import 'package:sanad_client/features/devices/data/daemon/source_daemon_controller.dart';
import 'package:sanad_client/core/di/modules/socket_module.dart';
import 'package:sanad_client/core/di/modules/storage_module.dart';
import 'package:sanad_client/core/di/local_device_identity_normalizer.dart';
import 'package:sanad_client/core/interfaces/socket_service.dart';
import 'package:sanad_client/features/devices/data/device_client_registry_impl.dart';
import 'package:sanad_client/features/devices/data/device_repository_impl.dart';
import 'package:sanad_client/features/devices/domain/device_client_registry.dart';
import 'package:sanad_client/features/devices/domain/device_repository.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/auth/infrastructure/auth_service.dart';
import 'package:sanad_client/features/auth/domain/auth_repository.dart';
import 'package:sanad_client/features/auth/domain/client_instance_identity.dart';
import 'package:sanad_client/features/auth/data/auth_repository_impl.dart';
import 'package:sanad_client/infrastructure/local_tools/local_tool_runtime_service.dart';
import 'package:sanad_client/features/mcp/data/mcp_runtime_client.dart';
import 'package:sanad_client/features/settings/data/device_settings_client.dart';
import 'package:sanad_client/features/settings/data/provider_page_client.dart';
import 'package:sanad_client/features/settings/domain/capabilities_tab.dart';
import 'package:sanad_client/features/settings/data/tool_groups_client.dart';
import 'package:sanad_client/features/settings/data/account_lifecycle_repository.dart';
import 'package:sanad_client/features/settings/data/device_agent_update_flow.dart';
import 'package:sanad_client/features/settings/data/device_control_client.dart';
import 'package:sanad_client/features/settings/data/workspace_security_client.dart';
import 'package:sanad_client/features/settings/data/device_skills_client.dart';
import 'package:sanad_client/features/settings/data/secrets_client.dart';
import 'package:sanad_client/features/schedules/data/schedules_client.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client_impl.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_runtime_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_tool_runtime_context.dart';
import 'package:sanad_client/infrastructure/local_tools/tool_approval_service.dart';
import 'package:sanad_client/infrastructure/platform/auto_update_service.dart';
import 'package:sanad_client/infrastructure/local_tools/local_tool_execution_coordinator.dart';
import 'package:sanad_client/infrastructure/mcp/mcp_service.dart';
import 'package:sanad_client/infrastructure/socket/sanad_socket_service.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/features/conversations/data/repositories/socket_conversation_repository.dart';
import 'package:sanad_client/features/conversations/domain/conversation_client.dart';
import 'package:sanad_client/features/conversations/data/conversation_client_registry_impl.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/conversations/data/persistence/conversation_cache_persistor.dart';
import 'package:sanad_client/features/conversations/data/persistence/shared_preferences_conversation_cache_persistence.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_cache_persistence.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_media_loader_resolver.dart';
import 'package:sanad_client/features/devices/domain/device_preferences_repository.dart';
import 'package:sanad_client/features/devices/data/device_preferences_repository_impl.dart';
import 'package:sanad_client/features/devices/presentation/state/device_command_handler.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/client_cli/data/client_cli_approval_coordinator.dart';
import 'package:sanad_client/features/client_cli/data/client_cli_host.dart';
import 'package:sanad_client/features/client_cli/domain/client_cli_platform.dart';
import 'package:sanad_client/features/client_cli/presentation/bloc/client_cli_cubit.dart';
import 'package:sanad_client/core/di/modules/client_cli_module.dart';
import 'package:sanad_client/features/notifications/application/notification_platform_readiness.dart';
import 'package:sanad_client/features/notifications/application/notification_presence_store.dart';
import 'package:sanad_client/features/notifications/application/web_push_subscription_service.dart';
import 'package:sanad_client/features/notifications/data/http_web_push_subscription_registrar.dart';
import 'package:sanad_client/features/notifications/data/mobile_push_pending_revocation_store.dart';
import 'package:sanad_client/features/notifications/data/notification_preferences_store.dart';
import 'package:sanad_client/features/notifications/data/web_push_subscription_store.dart';
import 'package:sanad_client/features/notifications/domain/models/mobile_push_transport.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_platform_adapter.dart';
import 'package:sanad_client/features/notifications/domain/repositories/web_push_subscription_registrar.dart';
import 'package:sanad_client/features/notifications/domain/services/web_push_client.dart';
import 'package:sanad_client/features/notifications/infrastructure/mobile_push_token_relay.dart';
import 'package:sanad_client/features/notifications/infrastructure/mobile_push_transport.dart';
import 'package:sanad_client/features/notifications/infrastructure/notification_backend.dart';
import 'package:sanad_client/features/notifications/infrastructure/notification_bundle.dart';
import 'package:sanad_client/infrastructure/platform/desktop_lifecycle_manager.dart';
import 'package:sanad_client/infrastructure/platform/tray_manager_service.dart';
import 'package:sanad_client/core/presentation/state/app_state.dart';

final getIt = GetIt.instance;

Future<void> configureDependencies({
  Future<void> Function(String phase)? startupTrace,
}) async {
  final storageModule = StorageModule();
  final socketModule = SocketModule();

  if (!getIt.isRegistered<SharedPreferences>()) {
    getIt.registerSingleton<SharedPreferences>(await storageModule.prefs());
  }
  await startupTrace?.call('preferences-ready');

  if (!getIt.isRegistered<ClientInstanceIdentity>()) {
    getIt.registerLazySingleton<ClientInstanceIdentity>(
      () => ClientInstanceIdentity(preferences: getIt<SharedPreferences>()),
    );
  }
  if (!getIt.isRegistered<String>(instanceName: 'clientInstanceId')) {
    getIt.registerSingleton<String>(
      await getIt<ClientInstanceIdentity>().load(),
      instanceName: 'clientInstanceId',
    );
  }
  if (!getIt.isRegistered<ClientDisplayMetadata>()) {
    getIt.registerSingleton<ClientDisplayMetadata>(
      await getIt<ClientInstanceIdentity>().metadata(),
    );
  }

  if (!getIt.isRegistered<AuthService>()) {
    getIt.registerLazySingleton<AuthService>(
      () => AuthService(
        clientInstanceId: getIt<String>(instanceName: 'clientInstanceId'),
        clientMetadata: getIt<ClientDisplayMetadata>(),
      ),
    );
  }

  if (!getIt.isRegistered<IAuthRepository>()) {
    getIt.registerLazySingleton<IAuthRepository>(
      () => AuthRepositoryImpl(getIt<AuthService>()),
    );
  }
  if (!getIt.isRegistered<AccountLifecycleRepository>()) {
    getIt.registerLazySingleton<AccountLifecycleRepository>(
      () => AccountLifecycleSocketRepository(
        socket: SanadAccountLifecycleSocket(
          getIt<SanadSocketService>(instanceName: 'cloudSocketService'),
        ),
      ),
      dispose: (repository) => repository.dispose(),
    );
  }

  if (!getIt.isRegistered<WorkspaceToolRuntimeContext>()) {
    getIt.registerLazySingleton<WorkspaceToolRuntimeContext>(
      () => WorkspaceToolRuntimeContext(),
    );
  }

  if (!getIt.isRegistered<McpService>()) {
    getIt.registerLazySingleton<McpService>(
      () => McpService(
        workspaceRuntimeContext: getIt<WorkspaceToolRuntimeContext>(),
      ),
    );
  }

  if (!getIt.isRegistered<LocalToolRuntimeService>()) {
    getIt.registerLazySingleton<LocalToolRuntimeService>(
      () => LocalToolRuntimeService(
        mcpService: getIt<McpService>(),
        workspaceRuntimeContext: getIt<WorkspaceToolRuntimeContext>(),
        conversationRepository: getIt<ConversationRepository>(),
        deviceRepository: getIt<IDeviceRepository>(),
        toolApprovalService: getIt<ToolApprovalService>(),
        prefs: getIt<SharedPreferences>(),
        webSearchService: null,
      ),
    );
  }

  if (!getIt.isRegistered<ToolApprovalService>()) {
    getIt.registerLazySingleton<ToolApprovalService>(
      () => const ToolApprovalService(),
    );
  }

  if (!getIt.isRegistered<String>(instanceName: 'hardwareId')) {
    final hardwareId = await socketModule.hardwareId(
      getIt<SharedPreferences>(),
    );
    getIt.registerSingleton<String>(hardwareId, instanceName: 'hardwareId');
  }
  await LocalDeviceIdentityNormalizer.normalize(
    getIt<SharedPreferences>(),
    getIt<String>(instanceName: 'hardwareId'),
  );
  await startupTrace?.call('hardware-id-ready');

  if (!getIt.isRegistered<String>(instanceName: 'appVersion')) {
    // Single runtime source for the Client release version. The last-resort
    // fallback only applies when the platform package metadata is unavailable.
    var appVersion = '1.0.0';
    try {
      appVersion = (await PackageInfo.fromPlatform()).version.split('+').first;
    } catch (_) {}
    getIt.registerSingleton<String>(appVersion, instanceName: 'appVersion');
  }

  if (!getIt.isRegistered<SanadSocketService>(
    instanceName: 'cloudSocketService',
  )) {
    getIt.registerLazySingleton<SanadSocketService>(
      () => socketModule.socketService(
        hardwareId: getIt<String>(instanceName: 'hardwareId'),
        clientInstanceId: getIt<String>(instanceName: 'clientInstanceId'),
        clientMetadata: getIt<ClientDisplayMetadata>(),
        accessToken: getIt<AuthService>().accessToken,
        notificationDeclaration: _notificationDeclarationProvider,
        notificationLocale: _notificationLocaleProvider,
        notificationCapable: _notificationCapableProvider,
      ),
      instanceName: 'cloudSocketService',
    );
  }

  if (!getIt.isRegistered<SanadSocketService>(
    instanceName: 'localSocketService',
  )) {
    getIt.registerLazySingleton<SanadSocketService>(
      () => socketModule.localSocketService(
        hardwareId: getIt<String>(instanceName: 'hardwareId'),
        clientInstanceId: getIt<String>(instanceName: 'clientInstanceId'),
        clientMetadata: getIt<ClientDisplayMetadata>(),
        notificationDeclaration: _notificationDeclarationProvider,
        notificationLocale: _notificationLocaleProvider,
        notificationCapable: _notificationCapableProvider,
      ),
      instanceName: 'localSocketService',
    );
  }

  if (!getIt.isRegistered<SanadSocketService>()) {
    getIt.registerLazySingleton<SanadSocketService>(
      () => getIt<SanadSocketService>(
        instanceName: !AppPlatform.isDesktop || AppConfig.enableCloudGateway
            ? 'cloudSocketService'
            : 'localSocketService',
      ),
    );
  }

  if (!getIt.isRegistered<ISocketService>()) {
    getIt.registerLazySingleton<ISocketService>(
      () => getIt<SanadSocketService>(),
    );
  }

  if (!getIt.isRegistered<ConversationMediaLoaderResolver>()) {
    getIt.registerLazySingleton<ConversationMediaLoaderResolver>(
      () => ConversationMediaLoaderResolver(
        cloudSocketService: getIt<SanadSocketService>(
          instanceName: 'cloudSocketService',
        ),
        hardwareId: getIt<String>(instanceName: 'hardwareId'),
      ),
    );
  }

  if (!getIt.isRegistered<LocalDaemonController>()) {
    getIt.registerLazySingleton<LocalDaemonController>(() {
      if (AppConfig.isSourceRun) {
        return const SourceDaemonController();
      } else {
        return const StandaloneDaemonController();
      }
    });
  }

  if (!getIt.isRegistered<DeviceConnectionCoordinator>()) {
    getIt.registerLazySingleton<DeviceConnectionCoordinator>(
      () => DeviceConnectionCoordinator(
        cloudSocketService: getIt<SanadSocketService>(
          instanceName: 'cloudSocketService',
        ),
        localSocketService: getIt<SanadSocketService>(
          instanceName: 'localSocketService',
        ),
        currentDeviceId: getIt<String>(instanceName: 'hardwareId'),
        daemonController: getIt<LocalDaemonController>(),
        expectedVersion: getIt<String>(instanceName: 'appVersion'),
      ),
      dispose: (coordinator) => coordinator.dispose(),
    );
  }
  await startupTrace?.call('package-version-ready');

  if (!getIt.isRegistered<DeviceCapabilitiesStore>()) {
    getIt.registerLazySingleton<DeviceCapabilitiesStore>(
      () => DeviceCapabilitiesStore(getIt<DeviceConnectionCoordinator>()),
    );
  }

  if (!getIt.isRegistered<IDeviceClientRegistry>()) {
    getIt.registerFactory<IDeviceClientRegistry>(
      () => DeviceClientRegistryImpl(getIt<DeviceConnectionCoordinator>()),
    );
  }

  if (!getIt.isRegistered<ManagedConversationClientRegistry>()) {
    getIt.registerLazySingleton<ManagedConversationClientRegistry>(
      () => ConversationClientRegistryImpl(
        getIt<DeviceConnectionCoordinator>(),
        getIt<DeviceCapabilitiesStore>(),
      ),
      dispose: (registry) {
        if (registry is ConversationClientRegistryImpl) {
          registry.dispose();
        }
      },
    );
  }

  if (!getIt.isRegistered<ConversationRepository>()) {
    getIt.registerFactory<ConversationRepository>(
      () => SocketConversationRepository(
        getIt<ManagedConversationClientRegistry>(),
      ),
    );
  }

  // Conversation cache store (Plan 32b): single owner of conversation cache,
  // drafts, and per-device state. Lazily hydrated by the persistor.
  if (!getIt.isRegistered<ConversationCacheStore>()) {
    getIt.registerLazySingleton<ConversationCacheStore>(
      () => ConversationCacheStore(),
      dispose: (store) => store.dispose(),
    );
  }

  if (!getIt.isRegistered<ConversationCachePersistence>()) {
    getIt.registerLazySingleton<ConversationCachePersistence>(
      () => SharedPreferencesConversationCachePersistence(
        getIt<SharedPreferences>(),
      ),
    );
  }

  if (!getIt.isRegistered<ConversationCachePersistor>()) {
    getIt.registerLazySingleton<ConversationCachePersistor>(
      () => ConversationCachePersistor(
        store: getIt<ConversationCacheStore>(),
        persistence: getIt<ConversationCachePersistence>(),
      ),
      dispose: (persistor) => persistor.dispose(),
    );
  }

  if (!getIt.isRegistered<ConversationCacheRepository>()) {
    getIt.registerLazySingleton<ConversationCacheRepository>(
      () => ConversationCacheRepository(
        cache: getIt<ConversationCacheStore>(),
        transport: getIt<ConversationRepository>(),
        flushPersistence: getIt<ConversationCachePersistor>().flush,
        debounceDuration: const Duration(milliseconds: 500),
      ),
    );
  }

  if (!getIt.isRegistered<IDeviceRepository>()) {
    // One inventory owner: every consumer (device cubit, conversation default
    // device, and the Client CLI host) must read the same initialized
    // DeviceManager. A factory would hand the Client CLI host an uninitialized
    // repository whose agent list is always empty, silently disabling remote
    // device discovery for `sanad-client`.
    getIt.registerLazySingleton<IDeviceRepository>(
      () => DeviceRepositoryImpl(
        getIt<SanadSocketService>(instanceName: 'cloudSocketService'),
        getIt<DeviceConnectionCoordinator>(),
      ),
    );
  }

  if (!getIt.isRegistered<IDevicePreferencesRepository>()) {
    getIt.registerLazySingleton<IDevicePreferencesRepository>(
      () => DevicePreferencesRepositoryImpl(getIt<SharedPreferences>()),
    );
  }

  if (!getIt.isRegistered<DeviceCommandHandler>()) {
    getIt.registerLazySingleton<DeviceCommandHandler>(
      () => DeviceCommandHandler(
        localToolRuntime: getIt<LocalToolRuntimeService>(),
        sanadSocketController: getIt<SanadSocketService>(),
      ),
    );
  }

  if (!getIt.isRegistered<McpRuntimeClient>()) {
    if (!getIt.isRegistered<DeviceCommandClient>()) {
      getIt.registerLazySingleton<DeviceCommandClient>(
        () => DeviceCommandClient(
          connectionCoordinator: getIt<DeviceConnectionCoordinator>(),
        ),
      );
    }
    getIt.registerLazySingleton<McpRuntimeClient>(
      () => McpRuntimeClient(
        commandClient: getIt<DeviceCommandClient>(),
        defaultDevice: () => getIt<IDeviceRepository>().getActiveAgent(),
      ),
    );
  }

  if (!getIt.isRegistered<CapabilitiesTabMemory>()) {
    getIt.registerLazySingleton<CapabilitiesTabMemory>(
      () => CapabilitiesTabMemory(),
    );
  }

  if (!getIt.isRegistered<DeviceSettingsClient>()) {
    getIt.registerLazySingleton<DeviceSettingsClient>(
      () => DeviceSettingsClient(getIt<DeviceCommandClient>()),
    );
    getIt.registerLazySingleton<DeviceControlClient>(
      () => DeviceControlClient(
        getIt<DeviceCommandClient>(),
        capabilities: getIt<DeviceCapabilitiesStore>(),
      ),
    );
    getIt.registerLazySingleton<DeviceAgentUpdateFlow>(() => DeviceAgentUpdateFlow(getIt<DeviceControlClient>()));
    getIt.registerLazySingleton<DeviceSkillsClient>(
      () => DeviceSkillsClient(getIt<DeviceCommandClient>()),
    );
    getIt.registerLazySingleton<WorkspaceSecurityClient>(
      () => WorkspaceSecurityClient(getIt<DeviceCommandClient>()),
    );
    getIt.registerLazySingleton<SecretsClient>(
      () => SecretsClient(getIt<DeviceCommandClient>()),
    );
    getIt.registerLazySingleton<ToolGroupsClient>(
      () => ToolGroupsClient(commandClient: getIt<DeviceCommandClient>()),
    );
  }

  if (!getIt.isRegistered<SchedulesClient>()) {
    // The schedule protocol's only Client transport (Task 139 C6). It is a thin
    // wrapper over the same DeviceCommandClient, so local and cloud routes are
    // identical and no screen selects a transport.
    getIt.registerLazySingleton<SchedulesClient>(
      () => SchedulesClient(getIt<DeviceCommandClient>()),
    );
  }

  if (!getIt.isRegistered<ProviderSetupClient>()) {
    getIt.registerLazySingleton<ProviderSetupClient>(
      () => ProviderSetupClientImpl(
        connectionCoordinator: getIt<DeviceConnectionCoordinator>(),
        commandClient: getIt<DeviceCommandClient>(),
      ),
    );
  }

  if (!getIt.isRegistered<ProviderPageClient>()) {
    getIt.registerLazySingleton<ProviderPageClient>(
      () => ProviderPageClient(getIt<DeviceCommandClient>()),
    );
  }

  if (!getIt.isRegistered<ProviderUsageCubit>()) {
    getIt.registerLazySingleton<ProviderUsageCubit>(
      () => ProviderUsageCubit(
        client: getIt<ProviderSetupClient>(),
        localDeviceId: getIt<String>(instanceName: 'hardwareId'),
      ),
    );
  }

  // One chat picker catalog owner app-wide: it keeps the last answer read
  // for each device, so a reopened window shows its rows at once.
  if (!getIt.isRegistered<ProviderRuntimeCubit>()) {
    getIt.registerLazySingleton<ProviderRuntimeCubit>(
      () => ProviderRuntimeCubit(
        client: getIt<ProviderSetupClient>(),
        autoLoad: false,
      ),
    );
  }

  if (!getIt.isRegistered<LocalToolExecutionCoordinator>()) {
    getIt.registerLazySingleton<LocalToolExecutionCoordinator>(
      () => LocalToolExecutionCoordinator(
        agentCommandHandler: getIt<DeviceCommandHandler>(),
        sanadSocketController: getIt<SanadSocketService>(),
        localToolRuntime: getIt<LocalToolRuntimeService>(),
      ),
    );
  }

  if (!getIt.isRegistered<AutoUpdateService>()) {
    getIt.registerLazySingleton<AutoUpdateService>(
      () => AutoUpdateService(
        beforeQuitForUpdate: () => getIt<ConversationCachePersistor>().flush(),
      ),
      dispose: (service) => service.dispose(),
    );
  }

  if (!getIt.isRegistered<ConversationHistoryController>()) {
    getIt.registerLazySingleton<ConversationHistoryController>(
      () => ConversationHistoryController(),
      dispose: (ctrl) => ctrl.dispose(),
    );
  }

  if (!getIt.isRegistered<AppState>()) {
    getIt.registerLazySingleton<AppState>(
      () => AppState(
        authService: getIt<AuthService>(),
        mcpController: getIt<McpService>(),
        localToolRuntime: getIt<LocalToolRuntimeService>(),
        brainSocketController: getIt<SanadSocketService>(),
        agentCommandHandler: getIt<DeviceCommandHandler>(),
        toolExecutionCoordinator: getIt<LocalToolExecutionCoordinator>(),
        autoUpdateService: getIt<AutoUpdateService>(),
        hardwareId: getIt<String>(instanceName: 'hardwareId'),
        resynchronizeAfterResume: () {
          if (!getIt.isRegistered<ConversationCacheRepository>()) return Future<void>.value();
          final deviceId = getIt<ConversationCacheRepository>().activeDeviceId;
          if (deviceId == null || deviceId.isEmpty) return Future<void>.value();
          return getIt<ManagedConversationClientRegistry>().resynchronizeAfterResume(agentId: deviceId);
        },
      ),
      dispose: (state) => state.dispose(),
    );
  }

  // Platform-neutral: the approval coordinator carries no native dependency and
  // backs the overlay that is mounted on every platform.
  if (!getIt.isRegistered<ClientCliApprovalCoordinator>()) {
    getIt.registerLazySingleton<ClientCliApprovalCoordinator>(
      () => ClientCliApprovalCoordinator(),
      dispose: (coordinator) => coordinator.dispose(),
    );
  }

  // Client CLI is a desktop-only, same-machine relay endpoint: its host binds a
  // loopback server and resolves the Sanad Home from native process state.
  // Remote-only platforms (Web and mobile) must never register or resolve it;
  // resolving that Home eagerly during shared composition is what broke Web
  // startup in v1.0.18.
  if (ClientCliPlatform.isSupported) {
    const ClientCliModule().register(getIt);
  }

  if (!getIt.isRegistered<DesktopWindowManagerAdapter>()) {
    getIt.registerLazySingleton<DesktopWindowManagerAdapter>(
      () => const DefaultDesktopWindowManagerAdapter(),
    );
  }

  if (!getIt.isRegistered<DesktopLifecycleManager>()) {
    getIt.registerLazySingleton<DesktopLifecycleManager>(
      () => DesktopLifecycleManager(
        windowAdapter: getIt<DesktopWindowManagerAdapter>(),
        onDisposeTray: () async {
          if (getIt.isRegistered<AppTrayService>()) {
            await getIt<AppTrayService>().destroy();
          }
        },
        onStopCliHost: () async {
          if (getIt.isRegistered<ClientCliHost>()) {
            await getIt<ClientCliHost>().stop();
          }
        },
        onFlushCache: () async {
          if (getIt.isRegistered<ConversationCachePersistor>()) {
            await getIt<ConversationCachePersistor>().flush();
          }
        },
        onDisposeAppState: () {
          if (getIt.isRegistered<AppState>()) {
            getIt<AppState>().dispose();
          }
          if (getIt.isRegistered<SanadSocketService>(instanceName: 'cloudSocketService')) {
            getIt<SanadSocketService>(instanceName: 'cloudSocketService').dispose();
          }
          if (getIt.isRegistered<SanadSocketService>(instanceName: 'localSocketService')) {
            getIt<SanadSocketService>(instanceName: 'localSocketService').dispose();
          }
          if (getIt.isRegistered<DeviceConnectionCoordinator>()) {
            getIt<DeviceConnectionCoordinator>().dispose();
          }
        },
        onExitProcess: () => exit(0),
      ),
    );
  }

  if (!getIt.isRegistered<TrayManagerAdapter>()) {
    getIt.registerLazySingleton<TrayManagerAdapter>(
      () => createPlatformTrayManagerAdapter(),
    );
  }

  // Desktop notification pipeline. The presence store and the platform adapter
  // are platform-neutral registrations: the adapter resolves the native backend
  // through a conditional import and reports `isSupported` itself, so Web and
  // mobile compose the same code without a native dependency.
  if (!getIt.isRegistered<NotificationPresenceStore>()) {
    getIt.registerLazySingleton<NotificationPresenceStore>(
      () => NotificationPresenceStore(),
      dispose: (store) => store.dispose(),
    );
  }

  if (!getIt.isRegistered<NotificationPlatformBundle>()) {
    getIt.registerLazySingleton<NotificationPlatformBundle>(
      () => createNotificationPlatformBundle(),
      dispose: (bundle) => bundle.dispose(),
    );
  }

  if (!getIt.isRegistered<NotificationPlatformAdapter>()) {
    getIt.registerLazySingleton<NotificationPlatformAdapter>(
      () => getIt<NotificationPlatformBundle>().adapter,
    );
  }

  // The one readiness signal a permission read waits on: the pipeline releases
  // it once the platform objects exist, so a cold start cannot report a working
  // notification service as unavailable.
  if (!getIt.isRegistered<NotificationPlatformReadiness>()) {
    getIt.registerLazySingleton<NotificationPlatformReadiness>(
      () => NotificationPlatformReadiness(),
    );
  }

  if (!getIt.isRegistered<WebPushClient>()) {
    getIt.registerLazySingleton<WebPushClient>(
      () => getIt<NotificationPlatformBundle>().webPush,
    );
  }

  if (!getIt.isRegistered<WebPushSubscriptionStore>()) {
    getIt.registerLazySingleton<WebPushSubscriptionStore>(
      () => WebPushSubscriptionStore(getIt<SharedPreferences>()),
    );
  }

  if (!getIt.isRegistered<WebPushSubscriptionRegistrar>()) {
    getIt.registerLazySingleton<WebPushSubscriptionRegistrar>(
      () => HttpWebPushSubscriptionRegistrar(
        baseUrl: Uri.parse(AppConfig.backendUrl),
      ),
    );
  }

  if (!getIt.isRegistered<WebPushSubscriptionService>()) {
    getIt.registerLazySingleton<WebPushSubscriptionService>(
      () => WebPushSubscriptionService(
        client: getIt<WebPushClient>(),
        registrar: getIt<WebPushSubscriptionRegistrar>(),
        store: getIt<WebPushSubscriptionStore>(),
        readAccessToken: () => getIt<AuthService>().accessToken,
        readAccountId: () => getIt<AuthService>().userId,
        readClientInstanceId: () => getIt<String>(instanceName: 'clientInstanceId'),
        readVapidPublicKey: () => AppConfig.webPushVapidPublicKey,
      ),
      dispose: (service) => service.dispose(),
    );
  }

  // Mobile push is a wake-up only: the transport carries messages and the device
  // token, and the relay carries the token to the account. Neither one decides
  // whether a notification is shown, so both are registered for every platform
  // and resolve a total no-op where there is no provider.
  if (!getIt.isRegistered<MobilePushTransport>()) {
    getIt.registerLazySingleton<MobilePushTransport>(
      () => createMobilePushTransport(),
      dispose: (transport) => transport.dispose(),
    );
  }

  if (!getIt.isRegistered<MobilePushTokenRelay>()) {
    getIt.registerLazySingleton<MobilePushTokenRelay>(
      () => AccountSessionPushTokenRelay(
        getIt<SanadSocketService>(instanceName: 'cloudSocketService'),
      ),
    );
  }

  // A revocation must survive the socket that could not carry it, so the record
  // of withdrawals still owed is durable. It uses the app-private preferences
  // that already hold the account's refresh token.
  if (!getIt.isRegistered<MobilePushPendingRevocationStore>()) {
    getIt.registerLazySingleton<MobilePushPendingRevocationStore>(
      () => PreferencesMobilePushPendingRevocationStore(getIt<SharedPreferences>()),
    );
  }

  if (!getIt.isRegistered<NotificationPreferencesStore>()) {
    getIt.registerLazySingleton<NotificationPreferencesStore>(
      () => NotificationPreferencesStore(getIt<SharedPreferences>()),
    );
  }

  if (!getIt.isRegistered<AppTrayService>()) {
    getIt.registerLazySingleton<AppTrayService>(
      () => AppTrayService(
        adapter: getIt<TrayManagerAdapter>(),
        conversationCacheStore: getIt<ConversationCacheStore>(),
        clientCliCubit: getIt<ClientCliCubit>(),
        daemonController: getIt<LocalDaemonController>(),
        lifecycleManager: getIt<DesktopLifecycleManager>(),
      ),
      dispose: (service) => service.destroy(),
    );
  }
}

/// The device-scoped notification choices this Client registers with every Agent
/// connection.
///
/// It is read lazily at registration time, so a change made in Settings is
/// carried by the next hello without the socket holding a copy of its own.
Map<String, dynamic> _notificationDeclarationProvider() =>
    getIt<NotificationPreferencesStore>().read().toAgentDeclaration();

String? _notificationLocaleProvider() => getIt<SharedPreferences>().getString('app_locale');

bool _notificationCapableProvider() => getIt<NotificationPlatformAdapter>().isSupported;
