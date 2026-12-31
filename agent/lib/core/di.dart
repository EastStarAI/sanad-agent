import 'dart:io';

import 'package:sanad_agent/core/app_config.dart';
import 'package:sanad_agent/core/provider_runtime/vault_secret_store.dart';
import 'package:sanad_agent/core/auth/secret_vault.dart';
import 'package:sanad_agent/core/auth/agent_secret_store.dart';
import 'package:sanad_agent/engine/runtime/thinking_field_rejection.dart';

import 'package:get_it/get_it.dart';
import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/sanad_home/test_runtime_isolation.dart';
import 'package:sanad_agent/core/update/agent_update_service.dart';
import 'package:sanad_agent/infrastructure/stt/cloud_provider_directory.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_service.dart';
import 'package:sanad_agent/infrastructure/tts/egyptian_tts_worker.dart';
import 'package:sanad_agent/core/e2e_agent_runtime_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_dispatch_hold_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_rate_limiter.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/core/provider_runtime/session_queue_provider_override.dart';
import 'package:sanad_agent/core/provider_runtime/route_capability_resolver.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/models_dev_service.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/registry/toolsets.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/capabilities/runtime/web_search/web_search_service.dart';
import 'package:sanad_agent/capabilities/runtime/web_search/web_fetch_service.dart';
import 'package:sanad_agent/capabilities/runtime/runtime_context_builder.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/permissions/workspace_policy_store.dart';
import 'package:sanad_agent/core/di_hooks.dart';
import 'package:sanad_agent/core/di_read_aloud.dart';
import 'package:sanad_agent/capabilities/secrets/secret_acquisition.dart';
import 'package:sanad_agent/capabilities/secrets/user_secret_catalog.dart';
import 'package:sanad_agent/capabilities/secrets/user_secret_vault.dart';
import 'package:sanad_agent/capabilities/skills/skill_load_service.dart';
import 'package:sanad_agent/capabilities/skills/skill_registry.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/evolution/attachments/attachment_store.dart';
import 'package:sanad_agent/evolution/media/tool_result_media_store.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/search/session_search_executor.dart';
import 'package:sanad_agent/evolution/db/agent_state_maintenance_service.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/session_route_mutation_coordinator.dart';
import 'package:sanad_agent/evolution/db/runtime/session_route_transition_repository.dart';
import 'package:sanad_agent/evolution/db/session_history_revision_repository.dart';
import 'package:sanad_agent/evolution/db/compaction_boundary_repository.dart';
import 'package:sanad_agent/engine/context/context.dart';
import 'package:sanad_agent/engine/runtime/compaction_coordinator.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/engine/request_dump_retention.dart';
import 'package:sanad_agent/evolution/compaction/model_projection_builder.dart';
import 'package:sanad_agent/evolution/db/session_projection_revision_repository.dart';
import 'package:sanad_agent/evolution/db/user_secret_metadata_repository.dart';
import 'package:sanad_agent/evolution/compaction/compaction_activation_service.dart';
import 'package:sanad_agent/evolution/compaction/compaction_boundary_change.dart';
import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/plugins/plugin_manager.dart';
import 'package:sanad_agent/evolution/cron_scheduler.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/delivery_presence_controller.dart';
import 'package:sanad_agent/interfaces/notifications/client_instance_profiles.dart';
import 'package:sanad_agent/interfaces/notifications/notification_ask.dart';
import 'package:sanad_agent/interfaces/notifications/notification_dispatcher.dart';
import 'package:sanad_agent/interfaces/notifications/notification_presence.dart';
import 'package:sanad_agent/interfaces/notifications/session_notification_switch.dart';
import 'package:sanad_agent/interfaces/notifications/work_notification_producer.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_daemon_server_platform.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_gateway_endpoint_record.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/schedule_run_failure_notice.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/server_sanad_gateway_platform.dart';
import 'package:sanad_agent/interfaces/runtime/local_runtime_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_checkpoint_store.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_resume_service.dart';
import 'package:sanad_agent/interfaces/gateway_manager.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/compaction_lifecycle_relay.dart';
import 'package:sanad_agent/interfaces/runtime/background_card_answer_coordinator.dart';
import 'package:sanad_agent/interfaces/runtime/background_result_delivery.dart';
import 'package:sanad_agent/interfaces/runtime/background_task_restart_reconciler.dart';
import 'package:sanad_agent/interfaces/runtime/background_task_summary_publisher.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/daemon_restart_coordinator.dart';
import 'package:sanad_agent/interfaces/runtime/device_settings_service.dart';
import 'package:sanad_agent/interfaces/runtime/device_command_admission.dart';
import 'package:sanad_agent/interfaces/runtime/workspace_file_content_reader.dart';
import 'package:sanad_agent/core/provider_runtime/env_file_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_store.dart';
import 'package:sanad_agent/core/provider_runtime/provider_catalog_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_state_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_resolver.dart';
import 'package:sanad_agent/core/provider_runtime/provider_auth_session_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_readiness_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_config_service.dart';
import 'package:sanad_agent/core/provider_runtime/model_options_service.dart';
import 'package:sanad_agent/core/provider_runtime/model_selection_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_service.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/codex_image_binding.dart';
import 'package:sanad_agent/core/provider_runtime/secret_store.dart';
import 'package:sanad_agent/core/provider_runtime/serper_search_key.dart';
import 'package:sanad_agent/core/provider_runtime/secure_file_secret_store.dart';
import 'package:sanad_agent/core/provider_runtime/provider_model_cache_service.dart';
import 'package:sanad_agent/core/provider_runtime/recent_model_selection_service.dart';
import 'package:sanad_agent/core/provider_usage/provider_usage_adapter.dart';
import 'package:sanad_agent/core/provider_usage/provider_usage_di.dart';
import 'package:sanad_agent/core/provider_usage/provider_usage_service.dart';
import 'package:sanad_agent/core/provider_thinking/provider_thinking_di.dart';
import 'package:sanad_agent/core/provider_thinking/provider_thinking_policy.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_capability_assembler.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_control_cache_resolver.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_route_preference_store.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_route_revalidator.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_route_session_sync.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_selection_resolver.dart';

import 'package:sanad_agent/core/recovered_title_announcer.dart';
import 'package:sanad_agent/evolution/title_service.dart';

final GetIt getIt = GetIt.instance;

/// Gives pending background tool records a final write attempt before exit.
void flushBackgroundToolTerminalWritesOnExit() {
  if (getIt.isRegistered<ToolBackgroundRegistry>() &&
      getIt.checkLazySingletonInstanceExists<ToolBackgroundRegistry>()) {
    getIt<ToolBackgroundRegistry>().flushPendingTerminalWrites(deliver: false);
  }
}

void setupDI() {
  final e2eTestMode = isSanadE2eTestMode();
  requireSanadE2eTestIsolation();

  // The daemon opens its vault without waiting for the operating-system store,
  // so auth reads a bounded readiness gate and one store per process: the same
  // backend the vault already owns, never a second Keychain/DPAPI/Secret Service
  // instance and never a second authorization dialog.
  getIt.registerLazySingleton<AuthManager>(
    () => AuthManager(
      secretStore: getIt<AgentSecretStore>(),
      awaitVaultReady: () =>
          SecretVaults.current?.readyWithin(secretVaultStartupReadyDeadline) ??
          Future.value(true),
    ),
  );
  getIt.registerLazySingleton<DeviceCommandAdmission>(
    () => DeviceCommandAdmission(
      registeredDeviceId: () {
        if (!getIt.isRegistered<ServerSanadGatewayPlatform>()) return '';
        return getIt<ServerSanadGatewayPlatform>().registeredDeviceId ?? '';
      },
      additionalDeviceIds: () => [getIt<AuthManager>().hardwareId ?? ''],
    ),
  );
  getIt.registerLazySingleton<Config>(() => Config());
  getIt.registerLazySingleton<ModelsDevService>(() => ModelsDevService());
  getIt.registerLazySingleton<SessionRunOrchestrator>(
    () => SessionRunOrchestrator(
      resumePersistedSuspendedDecision:
          ({required checkpoint, required emitResponse}) {
            final decision = checkpoint.resolvedDecision;
            if (decision == null) return Future.value(false);
            return getIt<SuspendedResumeService>().resumePersistedDecision(
              requestId: checkpoint.requestId,
              decision: decision,
              emitResponse: emitResponse,
            );
          },
      resumePersistedBackgroundDecision:
          ({required checkpoint, required emitResponse}) async {
            final decision = checkpoint.resolvedDecision;
            if (decision == null) return false;
            final answers = BackgroundCardAnswerCoordinator();
            final record = answers.recordFor(
              sessionId: checkpoint.sessionId,
              toolCallId: checkpoint.toolCallId,
            );
            if (record == null) return false;
            final resumed = await getIt<SuspendedResumeService>()
                .resumeBackgroundDecision(
                  requestId: checkpoint.requestId,
                  decision: decision,
                  emitResponse: emitResponse,
                  reclaimPersistedDecision: true,
                );
            if (resumed) answers.settleAnswered(record);
            return resumed;
          },
    ),
  );
  getIt.registerLazySingleton<SessionQueueProviderOverride>(
    () => getIt<SessionRunOrchestrator>(),
  );
  getIt.registerLazySingleton<GatewayManager>(() => GatewayManager());

  // ── Agent State Database (single SQLite connection owner) ──────────────
  // Registered before SessionDB/SessionManager and the provider repository so
  // they can all share one connection to state.db and never open it twice.
  getIt.registerLazySingleton<AgentStateDatabase>(() => AgentStateDatabase());
  getIt.registerLazySingleton<AttachmentStore>(
    () => AttachmentStore(getIt<AgentStateDatabase>()),
  );
  // Durable conversation media for tool-result images. Bytes stay outside the
  // model-facing history and outside every public projection.
  getIt.registerLazySingleton<ToolResultMediaStore>(
    () => ToolResultMediaStore(state: getIt<AgentStateDatabase>()),
  );

  // Persisted runtime state repository (post-Plan 30): durable mirror of
  // suspended runs, queued messages, and active runtime notices.
  getIt.registerLazySingleton<PersistedRuntimeStateRepository>(
    () => PersistedRuntimeStateRepository.fromState(
      getIt<AgentStateDatabase>(),
      attachmentStore: getIt<AttachmentStore>(),
      // Task 927: every committed background task write publishes the
      // session's new live counts on the family channel.
      onBackgroundTasksChanged: (sessionId) {
        if (!getIt.isRegistered<BackgroundTaskSummaryPublisher>()) return;
        getIt<BackgroundTaskSummaryPublisher>().publishFor(sessionId);
      },
    ),
  );
  getIt.registerLazySingleton<BackgroundTaskSummaryPublisher>(
    () => BackgroundTaskSummaryPublisher(
      repository: () =>
          getIt<PersistedRuntimeStateRepository>().backgroundTasks,
      publishFamilyEvent: (event) =>
          getIt<GatewayManager>().publishFamilyEvent(event),
    ),
  );
  // The one scheduled-run close: delivery and the restart reconciler ask;
  // the producer's close table decides and notifies.
  void closeScheduledRun({
    required String sessionId,
    required String scheduleId,
    required String runId,
    required ScheduledRunCloseReason reason,
    String? activeTurnRunId,
  }) {
    if (!getIt.isRegistered<WorkNotificationProducer>()) return;
    getIt<WorkNotificationProducer>().closeScheduledRun(
      sessionId: sessionId,
      scheduleId: scheduleId,
      runId: runId,
      reason: reason,
      activeTurnRunId: activeTurnRunId,
    );
  }

  // The second entry of a finished background task: one delivery service in
  // the session decision chain, shared by the running-turn append and the
  // idle wake.
  getIt.registerLazySingleton<BackgroundResultDeliveryService>(
    () => BackgroundResultDeliveryService(
      repository: () =>
          getIt<PersistedRuntimeStateRepository>().backgroundTasks,
      serializeOperation: getIt<SessionRunOrchestrator>()
          .stopCoordinator
          .serializeSessionOperation,
      runnerFor: (sessionId) => getIt<AgentRunner>(param1: sessionId),
      activeRunnerFor: getIt<SessionRunOrchestrator>().activeRunnerFor,
      isSessionBusy: getIt<SessionRunOrchestrator>().isSessionBusy,
      isCompacting: getIt<SessionRunOrchestrator>().isSessionCompacting,
      hasQueued: getIt<SessionRunOrchestrator>().hasQueuedEvents,
      drainQueue: getIt<SessionRunOrchestrator>().drainNextQueuedEvent,
      startWake: getIt<SessionRunOrchestrator>().startBackgroundWake,
      retryAfterCompaction:
          getIt<SessionRunOrchestrator>().retryAfterCompaction,
      // The same canonical family channel the runtime already uses for a
      // conversation's events: the live copy of the second entry reaches every
      // open Client (and a second device) without a plugin hook.
      publishFamilyEvent: (event) {
        if (!getIt.isRegistered<GatewayManager>()) return;
        getIt<GatewayManager>().publishFamilyEvent(event);
      },
      onTaskSettledNotification:
          ({
            required String sessionId,
            required String taskId,
            required WorkNotificationAttribution attribution,
          }) {
            if (!getIt.isRegistered<WorkNotificationProducer>()) return;
            getIt<WorkNotificationProducer>().onBackgroundTaskSettled(
              sessionId: sessionId,
              taskId: taskId,
              attribution: attribution,
            );
          },
      onScheduledRunClose: closeScheduledRun,
    ),
  );
  registerHookServices(getIt);
  // One background task owner per daemon. It holds the session in the
  // orchestrator's existing busy projection while a moved tool runs, so a
  // queued send, the snapshot and Stop all see the same state.
  getIt.registerLazySingleton<ToolBackgroundRegistry>(
    () => ToolBackgroundRegistry(
      repository: getIt<PersistedRuntimeStateRepository>().backgroundTasks,
      busySessions: getIt<SessionRunOrchestrator>().busySessions,
      delivery: getIt<BackgroundResultDeliveryService>(),
      onRequestEnded: (sessionId, requestId, toolName) {
        if (!getIt.isRegistered<NotificationDispatcher>()) return;
        getIt<NotificationDispatcher>().onAskResolved(
          sessionId: sessionId,
          requestId: requestId,
          kind: PendingPermissionEntry.notificationKindForToolName(toolName),
          reason: NotificationWithdrawReason.resolved,
        );
      },
    ),
  );
  // Settles the durable background records a previous daemon left behind:
  // before session recovery it decides each record's outcome, after recovery
  // the one delivery owner writes the second entries.
  getIt.registerLazySingleton<BackgroundTaskRestartReconciler>(
    () => BackgroundTaskRestartReconciler(
      repository: () =>
          getIt<PersistedRuntimeStateRepository>().backgroundTasks,
      delivery: getIt<BackgroundResultDeliveryService>(),
      activeWorkItemFor: (sessionId) => getIt<PersistedRuntimeStateRepository>()
          .findActiveWorkItem(sessionId),
      listSuspendedCheckpoints: () =>
          getIt.isRegistered<SuspendedCheckpointStore>()
          ? getIt<SuspendedCheckpointStore>().listRecoverable()
          : Future<List<SuspendedCheckpoint>>.value(const []),
      historyFor: (sessionId) => getIt<SessionManager>().getMessages(sessionId),
      startWake: (sessionId, wakeId, attribution) =>
          getIt<SessionRunOrchestrator>().startBackgroundWake(
            sessionId,
            wakeId,
            attribution,
          ),
      isSessionBusy: (sessionId) =>
          getIt<SessionRunOrchestrator>().isSessionBusy(sessionId),
      hasQueuedEvents: (sessionId) =>
          getIt<SessionRunOrchestrator>().hasQueuedEvents(sessionId),
      onScheduledRunClose: closeScheduledRun,
    ),
  );
  getIt.registerLazySingleton<AgentStateMaintenanceService>(
    () => AgentStateMaintenanceService(getIt<AgentStateDatabase>()),
  );
  // Diagnostic request dumps are mutable diagnostic state, not user data; the
  // daemon bounds them with the owner-configured retention window.
  getIt.registerLazySingleton<RequestDumpRetentionService>(
    () => RequestDumpRetentionService(
      policy: getIt<Config>().requestDumpRetention,
    ),
  );
  getIt.registerLazySingleton<SessionRouteTransitionRepository>(
    () => SessionRouteTransitionRepository(getIt<AgentStateDatabase>()),
  );
  getIt.registerLazySingleton<SessionHistoryRevisionRepository>(
    () => SessionHistoryRevisionRepository(getIt<AgentStateDatabase>()),
  );
  getIt.registerLazySingleton<SessionProjectionRevisionRepository>(
    () => SessionProjectionRevisionRepository(getIt<AgentStateDatabase>()),
  );
  getIt.registerLazySingleton<CompactionBoundaryRepository>(
    () => CompactionBoundaryRepository(
      getIt<AgentStateDatabase>(),
      getIt<SessionHistoryRevisionRepository>(),
    ),
  );
  getIt.registerLazySingleton<SessionRouteMutationCoordinator>(
    () => SessionRouteMutationCoordinator(
      state: getIt<AgentStateDatabase>(),
      workItems: getIt<PersistedRuntimeStateRepository>().workItems,
      transitions: getIt<SessionRouteTransitionRepository>(),
      providerInstances: getIt<ProviderInstanceRepository>(),
      executionState: getIt<PersistedRuntimeStateRepository>().executionState,
    ),
  );

  // ── Provider Runtime (Plan 19) ───────────────────────────────────────
  getIt.registerLazySingleton<EnvFileService>(() => EnvFileService());
  // Plan 29: instance/template repository sharing the AgentStateDatabase
  // connection. Plan 29 tables live inside state.db.
  getIt.registerLazySingleton<ProviderInstanceRepository>(
    () => ProviderInstanceRepository(getIt<AgentStateDatabase>()),
  );
  // Plan 29: instance-keyed secret store (atomic, locked, owner-only).
  // Plan 83 (Task 83c): provider credentials live in the Agent vault once the
  // daemon or CLI opened it for the active Home; a Home this process never
  // opened (temporary test Homes) keeps the owner-only file store.
  getIt.registerLazySingleton<SecretStore>(() {
    final vaults = SecretVaults.current;
    return vaults != null ? VaultSecretStore(vaults) : SecureFileSecretStore();
  });
  getIt.registerLazySingleton<AgentSecretStore>(
    () => SecretVaults.current?.store ?? createAgentSecretStore(),
  );
  // Plan 29: instance credential edits (keep/replace/remove) + summaries.
  getIt.registerLazySingleton<ProviderCredentialService>(
    () => ProviderCredentialService(
      getIt<ProviderInstanceRepository>(),
      getIt<SecretStore>(),
    ),
  );
  // Plan 746d: which Serper key a web search uses.
  getIt.registerLazySingleton<SerperSearchKey>(
    () => SerperSearchKey(
      getIt<Config>(),
      getIt<ProviderInstanceRepository>(),
      getIt<ProviderCredentialService>(),
    ),
  );
  // Plan 29: instance CRUD + name suggestion + draft/ready lifecycle.
  getIt.registerLazySingleton<ProviderInstanceService>(
    () => ProviderInstanceService(
      getIt<ProviderInstanceRepository>(),
      modelsDevLookup: getIt<ModelsDevService>().modelEntrySync,
    ),
  );
  getIt.registerLazySingleton<ProviderCredentialStore>(
    () => ProviderCredentialStore(),
  );
  getIt.registerLazySingleton<ProviderCatalogService>(
    () => ProviderCatalogService(),
  );
  getIt.registerLazySingleton<ProviderStateService>(
    () => ProviderStateService(
      getIt<EnvFileService>(),
      getIt<ProviderCredentialStore>(),
    ),
  );
  getIt.registerLazySingleton<ProviderCredentialResolver>(
    () => ProviderCredentialResolver(
      getIt<EnvFileService>(),
      getIt<ProviderCredentialStore>(),
      // The resolver is synchronous, so it reads the vault's readiness instead of
      // waiting: a key that is unknown because the store has not answered is
      // reported as `vault_not_ready`, never as a missing key.
      vaultReadiness: () => SecretVaults.current,
    ),
  );
  getIt.registerLazySingleton<ProviderAuthSessionService>(
    () => ProviderAuthSessionService(
      getIt<ProviderCredentialStore>(),
      credService: getIt<ProviderCredentialService>(),
      instanceService: getIt<ProviderInstanceService>(),
    ),
  );
  getIt.registerLazySingleton<ProviderReadinessService>(
    () => ProviderReadinessService(
      getIt<ProviderInstanceRepository>(),
      getIt<SecretStore>(),
    ),
  );
  getIt.registerLazySingleton<ProviderConfigService>(
    () => ProviderConfigService(
      getIt<EnvFileService>(),
      getIt<ProviderCredentialStore>(),
    ),
  );
  getIt.registerLazySingleton<ModelOptionsService>(
    () => ModelOptionsService(
      getIt<EnvFileService>(),
      getIt<ProviderCredentialResolver>(),
    ),
  );
  getIt.registerLazySingleton<ModelSelectionService>(
    () => ModelSelectionService(getIt<EnvFileService>()),
  );

  getIt.registerLazySingleton<SessionManager>(() => SessionManager());
  // Conversation search runs on its own isolate with a read-only connection, so
  // a long statement can never stall the canonical event pump. The executor is
  // created on first use: an in-memory state database keeps the in-process path
  // because it has no file for a second connection to open.
  getIt.registerLazySingleton<SessionSearchExecutor>(() {
    final state = getIt<SessionManager>().db.state;
    final path = state.databasePath;
    return path == null
        ? InlineSessionSearchExecutor(state.db)
        : IsolateSessionSearchExecutor(path);
  });
  getIt.registerLazySingleton<CompactionBoundaryChangeNotifier>(
    () => CompactionBoundaryChangeNotifier(),
  );
  getIt.registerLazySingleton<CompactionActivationService>(
    () => CompactionActivationService(
      boundaries: getIt<CompactionBoundaryRepository>(),
      projectionRevisions: getIt<SessionProjectionRevisionRepository>(),
      changes: getIt<CompactionBoundaryChangeNotifier>(),
    ),
  );
  getIt.registerLazySingleton<ContextCompactionEngine>(
    () => ContextCompactionEngine(
      summarizer: ProviderBackedCompactionSummarizer(
        getIt<AgentRuntimeService>(),
      ),
    ),
  );
  getIt.registerLazySingleton<CompactionCoordinator>(
    () => CompactionCoordinator(
      engine: getIt<ContextCompactionEngine>(),
      boundaries: getIt<CompactionBoundaryRepository>(),
      activation: getIt<CompactionActivationService>(),
      projectionBuilder: getIt<ModelProjectionBuilder>(),
      projectionRevisions: getIt<SessionProjectionRevisionRepository>(),
      runtime: getIt<AgentRuntimeService>(),
      onLifecycleEvent: CompactionLifecycleRelay.publish,
    ),
  );
  getIt.registerLazySingleton<ModelProjectionBuilder>(
    () => ModelProjectionBuilder(
      sessions: getIt<SessionManager>().db,
      boundaries: getIt<CompactionBoundaryRepository>(),
    ),
  );
  // Task 139 S16: a terminalized failed run reaches every Sanad client through
  // one live, model-invisible notice. The notice is the scheduler's injected
  // failure sink, so `CronScheduler` keeps no dependency on the gateway layer and
  // no handler grows to publish it.
  getIt.registerLazySingleton<ScheduleRunFailureNotice>(
    () => ScheduleRunFailureNotice(
      publishFamilyEvent: (event) {
        if (!getIt.isRegistered<GatewayManager>()) return;
        getIt<GatewayManager>().publishFamilyEvent(event);
      },
      scheduleName: (scheduleId) =>
          getIt<CronScheduler>().getSchedule(scheduleId)?.name,
    ),
  );
  getIt.registerLazySingleton<CronScheduler>(
    () => CronScheduler(
      runFailureSink: getIt<ScheduleRunFailureNotice>().publish,
      runFinishedSink:
          ({
            required String scheduleId,
            required String runId,
            required String sessionId,
            required bool succeeded,
          }) {
            if (!getIt.isRegistered<WorkNotificationProducer>()) return;
            getIt<WorkNotificationProducer>().onScheduledRunEnded(
              sessionId: sessionId,
              runId: runId,
              succeeded: succeeded,
            );
          },
    ),
  );
  getIt.registerLazySingleton<TitleService>(
    () => TitleService(
      // Recovery has no turn to emit through; the announcer publishes the
      // same full session_updated envelope every other update carries.
      onTitleRecovered: publishRecoveredTitleUpdate,
    ),
  );

  // ── Agent Runtime (Plan 24: composite adapter cache) ──────────────────
  // Registered before LLMAdapter/AgentRunner so they can depend on it.
  // Plan 30: rate limiter + recovery service must be registered first so the
  // runtime can wire them into every turn-scoped adapter.
  // Issue 442: a provider usage-window hold is durable provider state beside
  // the provider tables, so every session and every rebuilt runtime admits
  // against the same deadline.
  getIt.registerLazySingleton<ProviderDispatchHoldRepository>(
    () => ProviderDispatchHoldRepository(getIt<AgentStateDatabase>().db),
  );
  getIt.registerLazySingleton<ProviderRateLimiter>(
    () => ProviderRateLimiter(
      holdRepository: getIt<ProviderDispatchHoldRepository>(),
    ),
  );

  getIt.registerLazySingleton<RuntimeRecoveryService>(
    () => RuntimeRecoveryService(
      getIt<ProviderInstanceRepository>(),
      getIt<ProviderRateLimiter>(),
      autoFailoverEnabled: getIt<Config>().providerAutoFailover,
      modelsDevLookup: getIt<ModelsDevService>().modelEntrySync,
    )..attachPersistedState(getIt<PersistedRuntimeStateRepository>()),
  );
  getIt.registerLazySingleton<DaemonRestartCoordinator>(
    () => DaemonRestartCoordinator(
      sessionOrchestrator: getIt<SessionRunOrchestrator>(),
      beforeControlledExit: () async {
        getIt<AgentStateMaintenanceService>().runPendingVacuum();
      },
      // A managed pause or stop ends this process from the coordinator, not
      // from `dispose()`: without this hook the Home kept an endpoint record
      // naming a pid that was gone, and the next Home-selected call reported a
      // Home that stopped cleanly as stale.
      beforeDaemonExit: () async {
        try {
          await LocalGatewayEndpointRecord.removeOwnedOnExit();
          flushBackgroundToolTerminalWritesOnExit();
        } finally {
          await EgyptianTtsWorker.closeStarted();
        }
      },
    ),
  );
  getIt.registerLazySingleton<DeviceSettingsService>(
    () => DeviceSettingsService(
      config: getIt<Config>(),
      envFileService: getIt<EnvFileService>(),
      runtimeRecovery: getIt<RuntimeRecoveryService>(),
      serperKey: getIt<SerperSearchKey>(),
      dictation: getIt<DictationService>(),
    ),
  );

  // One dictation owner per daemon: the local socket channel, the hosted relay,
  // the capability projection, and the Device settings projection all resolve
  // this instance, so the session lease, engine residency, and catalog state can
  // never diverge.
  //
  // The runtime re-install retry is injected from the update layer: a failed
  // `agent-runtime` download or verification disables dictation only, and the
  // readiness reason is what the owner retries from the Client.
  getIt.registerLazySingleton<DictationService>(
    () => DictationService(
      sanadHome: getSanadHome(),
      // A cloud transcription source names a provider connection and reads its
      // key from the provider runtime's store (746h).
      cloudProviders: ProviderRuntimeCloudDirectory(
        getIt<ProviderInstanceRepository>(),
        getIt<SecretStore>(),
      ),
      runtimeInstaller: () => AgentUpdateService(
        currentVersion: getIt<Config>().version,
        executablePath: Platform.resolvedExecutable,
        isSourceManaged: AppConfig.isSourceRun,
      ).refreshRuntime(),
    ),
  );

  registerReadAloudServices(getIt);

  getIt.registerLazySingleton<AgentRuntimeService>(
    () => e2eTestMode
        ? E2eAgentRuntimeService(
            getIt<Config>(),
            getIt<ProviderInstanceRepository>(),
          )
        : AgentRuntimeService(
            getIt<Config>(),
            getIt<ProviderInstanceRepository>(),
            modelsDevService: getIt<ModelsDevService>(),
            credentialResolver: getIt<ProviderCredentialResolver>(),
            credService: getIt<ProviderCredentialService>(),
            rateLimiter: getIt<ProviderRateLimiter>(),
            recoveryService: getIt<RuntimeRecoveryService>(),
          ),
  );

  // Resolve the current default on every compatibility lookup. The runtime
  // still caches real adapters by RouteSignature, while a MissingProviderAdapter
  // resolved before onboarding is never frozen in dependency injection.
  getIt.registerFactory<LLMAdapter>(
    () => getIt<AgentRuntimeService>().defaultAdapter(),
  );

  // Session-scoped, in-memory record of routes whose provider rejected the
  // thinking field (reactive 400 recovery); never persisted.
  getIt.registerLazySingleton<SessionThinkingFieldSuppression>(
    () => SessionThinkingFieldSuppression(),
  );
  getIt.registerLazySingleton<ProviderThinkingRegistry>(
    () => buildProviderThinkingRegistry(),
  );
  getIt.registerLazySingleton<ThinkingCapabilityAssembler>(
    () => ThinkingCapabilityAssembler(
      getIt<ProviderThinkingRegistry>(),
      getIt<Config>(),
      getIt.isRegistered<ModelsDevService>()
          ? getIt<ModelsDevService>().modelEntrySync
          : null,
    ),
  );

  getIt.registerLazySingleton<ThinkingControlCacheResolver>(
    () => ThinkingControlCacheResolver(getIt<ProviderInstanceRepository>()),
  );
  getIt.registerLazySingleton<ThinkingSelectionResolver>(
    () => ThinkingSelectionResolver(
      instances: getIt<ProviderInstanceRepository>(),
      cacheResolver: getIt<ThinkingControlCacheResolver>(),
      assembler: getIt<ThinkingCapabilityAssembler>(),
      registry: getIt<ProviderThinkingRegistry>(),
      config: getIt<Config>(),
    ),
  );
  getIt.registerLazySingleton<RouteCapabilityResolver>(
    () => RouteCapabilityResolver(
      instances: getIt<ProviderInstanceRepository>(),
      config: getIt<Config>(),
      modelsDevService: getIt.isRegistered<ModelsDevService>()
          ? getIt<ModelsDevService>()
          : null,
      thinkingResolver: getIt<ThinkingSelectionResolver>(),
    ),
  );
  getIt.registerLazySingleton<ThinkingRoutePreferenceStore>(
    () => ThinkingRoutePreferenceStore(getIt<SessionManager>()),
  );
  getIt.registerLazySingleton<ThinkingRouteRevalidator>(
    () => ThinkingRouteRevalidator(
      resolver: getIt<ThinkingSelectionResolver>(),
      store: getIt<ThinkingRoutePreferenceStore>(),
    ),
  );
  getIt.registerLazySingleton<ThinkingRouteSessionSync>(
    () => ThinkingRouteSessionSync(
      revalidator: getIt<ThinkingRouteRevalidator>(),
      store: getIt<ThinkingRoutePreferenceStore>(),
      sessions: getIt<SessionManager>(),
    ),
  );

  getIt.registerLazySingleton<ProviderModelCacheService>(
    () => ProviderModelCacheService(
      getIt<ProviderInstanceRepository>(),
      getIt<AgentRuntimeService>(),
      getIt<ThinkingCapabilityAssembler>(),
      config: getIt<Config>(),
      instances: getIt<ProviderInstanceService>(),
      credentialConfigured: (instanceId) =>
          getIt<ProviderCredentialService>().summary(instanceId).configured,
      modelsDevService: getIt.isRegistered<ModelsDevService>()
          ? getIt<ModelsDevService>()
          : null,
    ),
  );

  getIt.registerLazySingleton<RecentModelSelectionService>(
    () => RecentModelSelectionService(getIt<ProviderInstanceRepository>()),
  );

  // ── Task 55: Provider account usage limits ─────────────────────────────
  getIt.registerLazySingleton<ProviderUsageRegistry>(
    () => buildProviderUsageRegistry(),
  );
  getIt.registerLazySingleton<ProviderUsageService>(
    () => ProviderUsageService(
      instanceRepository: getIt<ProviderInstanceRepository>(),
      secretStore: getIt<SecretStore>(),
      registry: getIt<ProviderUsageRegistry>(),
      httpClientFactory: defaultProductionHttpClient,
    ),
  );

  // ── Plan 30: Rate limiter + runtime recovery ───────────────────────────
  // (Registered earlier, before AgentRuntimeService, so the runtime can wire
  // them into every turn-scoped adapter. Kept here as a no-op marker for the
  // dependency graph; the actual singletons live above.)

  getIt.registerLazySingleton<ToolsRegistry>(() {
    final registry = ToolsRegistry();
    registry.registerTools(Toolsets.coreTools);
    return registry;
  });
  getIt.registerLazySingleton<SkillRegistry>(() => const SkillRegistry());
  getIt.registerLazySingleton<SkillLoadService>(
    () => SkillLoadService(registry: getIt<SkillRegistry>()),
  );
  getIt.registerLazySingleton<RuntimeContextBuilder>(
    () => RuntimeContextBuilder(skillRegistry: getIt<SkillRegistry>()),
  );
  // Task 140 A1-A3: the non-secret metadata of a user secret, its single read
  // model, and the acquisition hook that records `source = agent_request` when
  // a value arrives through the composer card. Wiring only.
  getIt.registerLazySingleton<UserSecretMetadataRepository>(
    () => UserSecretMetadataRepository(getIt<AgentStateDatabase>()),
  );
  getIt.registerLazySingleton<UserSecretCatalog>(
    () => UserSecretCatalog(
      vault: UserSecretVault(),
      metadata: getIt<UserSecretMetadataRepository>(),
    ),
  );
  // Plan 174: the Agent decides which session events notify, renders and
  // redacts the copy, names the target, and owns the escalation timer. The
  // hosted relay only transports the finished instruction.
  getIt.registerLazySingleton<ClientInstanceProfiles>(
    () => ClientInstanceProfiles(),
  );
  getIt.registerLazySingleton<NotificationDispatcher>(
    dispose: (dispatcher) => dispatcher.dispose(),
    () => NotificationDispatcher(
      presence: DeliveryPresenceTargetPresence(
        getIt<DeliveryPresenceController>(),
      ),
      profiles: getIt<ClientInstanceProfiles>(),
      sessionTitle: (sessionId) =>
          getIt<SessionManager>().getSessionTitle(sessionId),
      titlePending: (sessionId) =>
          getIt<SessionManager>().getSessionRecord(sessionId)?.titleStatus ==
          SessionTitleStatus.pending,
      presenceChanges: getIt<DeliveryPresenceController>().changes,
      // The one per-conversation check: absent metadata is on, and an off
      // conversation is never dispatched to on any transport.
      notificationsEnabled: (sessionId) => sessionNotificationsEnabled(
        getIt<SessionManager>().getSessionMetadata(sessionId),
      ),
      // The single owner of "is this request still open": a moved question's
      // checkpoint survives the turn that started it, so turn end keeps its
      // notification until the answer, cancel, timeout, or deletion ends it.
      isRequestOpen: (sessionId, requestId) =>
          getIt<SessionManager>().isRequestOpen(sessionId, requestId),
      sink: (instruction) {
        if (!getIt.isRegistered<GatewayManager>()) return;
        getIt<GatewayManager>().publishFamilyEvent(
          CanonicalEvent(
            type: instruction.eventType,
            payload: instruction.payload,
            sessionId: instruction.sessionId,
          ),
        );
      },
    ),
  );
  getIt.registerLazySingleton<WorkNotificationProducer>(
    () => WorkNotificationProducer(
      dispatcher: getIt<NotificationDispatcher>(),
      hasQueuedEvents: getIt<SessionRunOrchestrator>().hasQueuedEvents,
      isSessionBusy: getIt<SessionRunOrchestrator>().isSessionBusy,
      hasRunningBackgroundTasks: (sessionId) =>
          getIt<ToolBackgroundRegistry>().hasRunningTasksFor(sessionId),
      hasPendingBackgroundDelivery:
          getIt<BackgroundResultDeliveryService>().hasPendingDelivery,
      sessionOrigin: (sessionId) => getIt.isRegistered<PlatformRuntimeBridge>()
          ? getIt<PlatformRuntimeBridge>().sessionOrigin(sessionId)
          : null,
      hasOpenRunWork: (sessionId, runId) => hasOpenRunWorkFor(
        getIt<PersistedRuntimeStateRepository>().backgroundTasks,
        sessionId,
        runId,
      ),
      onScheduledRunTerminal:
          ({
            required String sessionId,
            required String scheduleId,
            required String runId,
            required bool succeeded,
          }) => terminalizeScheduledRunRow(
            persisted: getIt<PersistedRuntimeStateRepository>(),
            recorder: getIt<CronScheduler>().runRecorder,
            sessionId: sessionId,
            scheduleId: scheduleId,
            runId: runId,
            succeeded: succeeded,
            onRunFailed: getIt<ScheduleRunFailureNotice>().publish,
          ),
    ),
  );
  getIt.registerLazySingleton<PlatformRuntimeBridge>(
    () => PlatformRuntimeBridge(
      secretAcquisition: SecretAcquisition(
        metadata: getIt<UserSecretMetadataRepository>(),
      ),
      notifications: getIt<NotificationDispatcher>(),
      checkpointStore: getIt<SuspendedCheckpointStore>(),
      backgroundTasks: getIt<ToolBackgroundRegistry>(),
    ),
  );
  getIt.registerLazySingleton<SuspendedCheckpointStore>(
    () => SuspendedCheckpointStore(sessionManager: getIt<SessionManager>()),
  );
  // Plan 83: every stored workspace policy change reaches every client.
  getIt.registerLazySingleton<WorkspacePolicyAnnouncer>(
    () => WorkspacePolicyAnnouncer((workspaceId, policy) {
      if (!getIt.isRegistered<GatewayManager>()) return;
      getIt<GatewayManager>().publishFamilyEvent(
        CanonicalEvent(
          type: CanonicalEventTypes.workspacePolicyChanged,
          payload: {'workspace_id': workspaceId, 'policy': policy.toJson()},
        ),
      );
    }),
  );
  getIt.registerLazySingleton<WorkspacePolicyStore>(
    () => WorkspacePolicyStore(),
  );
  // The Client-addressable read path: the trusted root is the registered
  // workspace binding (never a path from the request), the session binding is
  // read from daemon state, and only devices this daemon admits are callers.
  getIt.registerLazySingleton<WorkspaceFileContentReader>(
    () => WorkspaceFileContentReader(
      resolveTrustedRoot: (workspaceId) async =>
          (await getIt<WorkspacePolicyStore>().resolveBinding(
            workspaceId,
          ))?.canonicalPath,
      sessionWorkspaceId: (sessionId) =>
          getIt<SessionManager>().getSessionRecord(sessionId)?.workspaceId,
      acceptedDeviceIds: () =>
          getIt<DeviceCommandAdmission>().acceptedDeviceIds,
    ),
  );
  getIt.registerLazySingleton<PermissionManager>(
    () => PermissionManager(
      policyStore: getIt<WorkspacePolicyStore>(),
      platformRuntimeBridge: getIt<PlatformRuntimeBridge>(),
      checkpointStore: getIt<SuspendedCheckpointStore>(),
      // A call waiting for approval must not spend its deadline waiting.
      onApprovalWaitStarted: (sessionId, toolCallId) =>
          getIt<ToolBackgroundRegistry>().pauseDeadlineForApproval(
            sessionId,
            toolCallId,
          ),
      onApprovalWaitEnded: (sessionId, toolCallId) =>
          getIt<ToolBackgroundRegistry>().resumeDeadlineAfterApproval(
            sessionId,
            toolCallId,
          ),
    ),
  );
  getIt.registerLazySingleton<WebSearchService>(
    () => WebSearchService(
      serperApiKeyResolver: () => getIt<SerperSearchKey>().resolve().key,
      preferredProviderResolver: () => getIt<Config>().webSearchProvider,
    ),
  );
  getIt.registerLazySingleton<WebFetchService>(() => WebFetchService());

  getIt.registerLazySingleton<LocalRuntimeCatalog>(() {
    final workspaceRuntimeService = getIt<LocalWorkspaceRuntimeService>();
    return LocalRuntimeCatalog(
      workspaceRuntimeService: workspaceRuntimeService,
      mcpRuntimeManager: workspaceRuntimeService.mcpRuntimeManager,
      permissionManager: getIt<PermissionManager>(),
      platformRuntimeBridge: getIt<PlatformRuntimeBridge>(),
      webSearchService: getIt<WebSearchService>(),
      webFetchService: getIt<WebFetchService>(),
      workspacePolicyStore: getIt<WorkspacePolicyStore>(),
      toolResultMediaStore: getIt<ToolResultMediaStore>(),
      imageGenerationBindingResolver: () => resolveCodexImageGenerationBinding(
        trialEnabled: getIt<Config>().imageGenerationTrial,
        instances: getIt<ProviderInstanceRepository>(),
        credentials: getIt<ProviderCredentialService>(),
      ),
    );
  });

  getIt.registerLazySingleton<SanadProtocolBridge>(() => SanadProtocolBridge());
  getIt.registerLazySingleton<LocalWorkspaceRuntimeService>(
    () => LocalWorkspaceRuntimeService(
      skillRegistry: getIt<SkillRegistry>(),
      skillLoadService: getIt<SkillLoadService>(),
      sessionDb: getIt<SessionManager>().db,
    ),
  );
  getIt.registerLazySingleton<LocalRuntimeOrchestrator>(
    () => LocalRuntimeOrchestrator(
      getIt<LocalWorkspaceRuntimeService>(),
      getIt<LocalRuntimeCatalog>(),
      runtimeContextBuilder: getIt<RuntimeContextBuilder>(),
    ),
  );
  getIt.registerLazySingleton<SuspendedResumeService>(
    () => SuspendedResumeService(
      checkpointStore: getIt<SuspendedCheckpointStore>(),
      sessionManager: getIt<SessionManager>(),
      runtimeCatalog: getIt<LocalRuntimeCatalog>(),
      runtimeContextBuilder: getIt<RuntimeContextBuilder>(),
      workspaceRuntimeService: getIt<LocalWorkspaceRuntimeService>(),
      permissionManager: getIt<PermissionManager>(),
      onTerminalCommitted: (sessionId) => getIt<SessionRunOrchestrator>()
          .reconcilePersistedSuspendedTerminal(sessionId),
    ),
  );
  getIt.registerLazySingleton<DeliveryPresenceController>(
    () => DeliveryPresenceController(),
  );
  getIt.registerLazySingleton<ServerSanadGatewayPlatform>(
    () => ServerSanadGatewayPlatform(
      deliveryPresence: getIt<DeliveryPresenceController>(),
    ),
  );
  getIt.registerLazySingleton<LocalDaemonServerPlatform>(
    () => LocalDaemonServerPlatform(
      deliveryPresence: getIt<DeliveryPresenceController>(),
      clientProfiles: getIt<ClientInstanceProfiles>(),
    ),
  );

  getIt.registerLazySingleton<PluginManager>(() => PluginManager());

  getIt.registerFactoryParam<AgentRunner, String?, void>(
    (sessionId, _) => AgentRunner(
      getIt<LLMAdapter>(),
      getIt<ToolsRegistry>().copy(),
      getIt<SessionManager>(),
      pluginManager: getIt<PluginManager>(),
      existingSessionId: sessionId,
    ),
  );
}
