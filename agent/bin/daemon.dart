import 'dart:async';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:sanad_agent/capabilities/mcp/workspace_settings_home.dart';
import 'package:sanad_agent/core/auth/secret_vault.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/update/agent_runtime_bundle.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/sanad_home/loopback_policy.dart';
import 'package:sanad_agent/core/sanad_home/runtime_ownership.dart';
import 'package:sanad_agent/core/sanad_home/sanad_home_bootstrap.dart';
import 'package:sanad_agent/core/provider_runtime/serper_key_carry_service.dart';
import 'package:sanad_agent/core/sanad_home/test_runtime_isolation.dart';
import 'package:sanad_agent/interfaces/gateway_manager.dart';
import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/evolution/cron_scheduler.dart';
import 'package:sanad_agent/evolution/db/agent_state_maintenance_service.dart';
import 'package:sanad_agent/evolution/title_service.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/delivery_presence_controller.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_daemon_server_platform.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_gateway_credentials.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_gateway_endpoint_record.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_gateway_security.dart';
import 'package:sanad_agent/engine/adapters/models_dev_service.dart';
import 'package:sanad_agent/engine/request_dump_retention.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/server_sanad_gateway_platform.dart';
import 'package:sanad_agent/evolution/db/compaction_boundary_repository.dart';
import 'package:sanad_agent/evolution/search/search_projection_backfill.dart';
import 'package:sanad_agent/interfaces/runtime/background_task_restart_reconciler.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/elicitation_notification_identity.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_checkpoint_store.dart';
import 'package:sanad_agent/core/termination_cleanup.dart';

import 'package:sanad_agent/core/utils/logger.dart';

SanadHomeFileLockLease? _runtimeOwnership;

Future<void> main(List<String> args) async {
  // A daemon never starts an operating-system authorization dialog. It runs
  // behind the desktop app, a service manager, or a pipe, so nobody is
  // guaranteed to be in front of it, and a dialog it cannot show blocks the
  // reading thread before the listener, the banner, or `/health` exists. Access
  // is granted only by an explicit user action (`sanad vault authorize`), and a
  // vault that stays closed is reported through one state line and `/health`.
  SecretVaultPolicy.apply(
    SecretVaultPolicy.daemonEntryDecision,
    vaultSkipped: false,
  );
  // Must run before DI/config/auth can read or open anything under either
  // configured runtime root. The outer CLI also performs this for supervised
  // launches; keeping it here protects direct daemon entry points and tests.
  requireSanadE2eTestIsolation();
  await SanadHomeBootstrap.prepareAll();
  try {
    _runtimeOwnership ??= await SanadRuntimeOwnership.acquire();
  } on SanadRuntimeOwnershipConflict catch (error) {
    // One bounded line, not an unhandled stack trace: the supervisor above
    // reports only the child's exit status and its first output line, so the
    // holder has to be named here or the operator sees an anonymous conflict.
    stderr.writeln('Error: ${error.message}');
    exit(1);
  }
  setupDI();

  final config = getIt<Config>();
  initLogger(config);

  // Repair a Windows runtime left in rollback after an interrupted swap before
  // any native dictation library can load in this process.
  try {
    await AgentRuntimeBundle.recoverStagedRuntime(
      executablePath: Platform.resolvedExecutable,
    );
  } on Object catch (error) {
    Logger('DaemonStartup').warning(
      'Runtime crash recovery failed: ${error.runtimeType}',
    );
  }

  // Plan 83: open the Agent vault (migrating legacy secret files) after
  // logging starts and before any service resolves a secret, replay vault
  // history a CLI recorded without a log, and follow other processes' writes.
  //
  // The open is deliberately not awaited: an operating-system store that
  // demands an authorization dialog, a locked Secret Service collection, or a
  // competing lock holder must never delay the listener, the banner, or the
  // readiness signal. The vault reports `opening` until it settles, and the one
  // state line is logged when it does.
  final vaults = SecretVaults.beginOpen();
  vaults.startWatching();
  SecretVaults.drainStartupEvents();
  unawaited(vaults.ready.then((_) => vaults.logStartupState()));

  print('--- Sanad Agent Daemon ---');

  await getIt<AuthManager>().initialize();
  try {
    await getIt<ModelsDevService>().ensureLoaded();
  } catch (e) {
    Logger('DaemonStartup').warning('Failed to hydrate models.dev catalog: $e');
  }
  final gatewayManager = getIt<GatewayManager>();

  // Register platforms
  if (config.enableGateway) {
    gatewayManager.registerPlatform(getIt<ServerSanadGatewayPlatform>());
  } else {
    print('Sanad Gateway Platform is disabled via configuration.');
  }

  if (config.enableLocalGateway) {
    // SEC-02 / Gate B: load or create the local gateway credential,
    // enforce loopback bind policy, and wire the security helper into
    // the platform so every HTTP and WebSocket request is gated.
    //
    // This is the only rotation point in the system, and it runs here on
    // purpose: after `SanadRuntimeOwnership.acquire()` above, so this process
    // provably owns the Home, and before the listener serves, so rotating a
    // cloned or legacy credential cannot invalidate a credential another live
    // daemon is still using. No CLI, login, or sanad-dev path may rotate.
    if (!LoopbackPolicy.isLoopbackHost(config.localGatewayHost)) {
      final logger = Logger('DaemonStartup');
      logger.severe(
        'Refusing to start Local Gateway on a non-loopback host. '
        'SEC-02 requires loopback-only.',
      );
      throw LocalGatewayBindViolation(config.localGatewayHost);
    }
    final credential =
        await LocalGatewayCredentials.loadOrCreateForDaemonStart();
    final security = LocalGatewaySecurity(
      config: LocalGatewaySecurityConfig(allowedPort: config.localGatewayPort),
      expectedToken: credential,
    );
    gatewayManager.registerPlatform(
      LocalDaemonServerPlatform(
        security: security,
        deliveryPresence: getIt<DeliveryPresenceController>(),
        viewImageMediaHistoryLoader: getIt<SessionManager>().getMessages,
      ),
    );
  } else {
    print('Local Gateway Platform is disabled via configuration.');
  }

  gatewayManager.registerPlatform(getIt<CronScheduler>());

  // Future: Register more platforms (e.g., SocketPlatform, WebhookPlatform)

  // Gate F.1 — wire the gateway manager to the orchestrator's response +
  // notice streams BEFORE calling `restorePersistedState()` so that any
  // queue-only bootstrap drained during restore (which fires responses and
  // notices asynchronously via `Future.microtask`) is delivered to the
  // registered platforms instead of being dropped on a broadcast stream with
  // zero subscribers.
  gatewayManager.attachOrchestrator();

  await _discardNotificationLeftoversSafely();
  await _restoreDurableStateSafely(getIt<SessionRunOrchestrator>());

  print('Starting Gateway Manager...');
  await gatewayManager.start();
  _installEndpointRecordCleanup();
  // Task 741 - the second entries of a previous daemon's background tasks are
  // handed to the delivery owner only after the transports serve, and the
  // delivery round (a model turn) is never awaited by startup.
  unawaited(_deliverBackgroundResultsSafely());
  unawaited(_recoverPendingTitlesSafely(getIt<TitleService>()));

  print(
    'Daemon is running. Press Ctrl+C to stop (if not in interactive mode).',
  );

  // Issue 479 — the search projection is built before the first search needs it.
  // It starts here, after durable restore, transports, and the readiness signal,
  // and never in front of them: the build is chunked, yields between chunks, and
  // is stopped by the termination hook, so readiness and the request pump are
  // already serving when the first chunk lands. A failure leaves the read path on
  // its exact fallback, which is what a search before the build finishes would
  // use anyway.
  unawaited(_startSearchPrewarmSafely());

  // Task 65 — maintenance starts only after durable restore, transports, and
  // the readiness signal. It waits for a grace period and runtime idleness,
  // then yields between bounded delete batches.
  unawaited(runAgentStateMaintenanceSafely());

  // Diagnostic request dumps are bounded by the owner-configured retention
  // window: one sweep at startup, then daily while the daemon runs.
  startRequestDumpRetentionSafely();

  // Task 546a — workspace settings live under this Home. One bounded pass
  // imports a legacy project-folder document for every registered workspace,
  // so no user loses configuration to the move; the read path repeats the same
  // idempotent import for a workspace registered later.
  await runWorkspaceSettingsMigrationSafely();

  // Plan 746d: the legacy `.env` Serper key carries once into a Serper
  // connection through the secret owner. It starts after readiness and waits a
  // bounded time for the vault; a failure leaves today's key path in use.
  unawaited(runSerperKeyCarrySafely());

  // Task 757 - the connector listing starts once the daemon is ready, so the
  // first message after a restart finds it done or joins the request already
  // running instead of paying the whole discovery in front of its echo.
  unawaited(_startMcpDiscoveryWarmUpSafely());

  // Keep the process alive if needed, though CliPlatform has its own loop.
  // ProcessSignal.sigint.watch().listen((_) async {
  //   print('\nShutting down...');
  //   await gatewayManager.stop();
  //   exit(0);
  // });
}

/// Starts the search-projection prewarm without letting any failure reach the
/// ready daemon.
Future<void> _startSearchPrewarmSafely({
  SessionManager Function()? resolveManager,
  Logger? logger,
}) async {
  try {
    final manager = (resolveManager ?? () => SessionManager())();
    final started = manager.startSearchPrewarmBeforeNeed();
    if (started) {
      (logger ?? Logger('Daemon')).info(
        'Search projection prewarm started after readiness',
      );
    }
  } on Object catch (error) {
    (logger ?? Logger('Daemon')).warning(
      'Search projection prewarm could not start: ${error.runtimeType}',
    );
  }
}

/// Removes this Home's published endpoint record when the daemon stops.
///
/// The daemon had no termination hook, so `sanad-dev stop` (SIGTERM) or Ctrl+C
/// left `.local_gateway_endpoint.json` naming a pid that no longer existed.
/// The same hook is the coordinator's pre-exit cleanup, so a managed pause or
/// stop removes the record as well. Removal is ownership-checked, so a
/// successor runtime that already republished the record keeps it.
///
/// A search-projection backfill started by the first search is stopped first:
/// it is an open-ended write loop over the whole Home, and its owner is this
/// process's lifetime, not the search that kicked it off.
void _installEndpointRecordCleanup() {
  TerminationCleanup(
    cleanup: () async {
      await SearchProjectionBackfill.stopAll();
      await LocalGatewayEndpointRecord.removeOwnedOnExit();
      flushBackgroundToolTerminalWritesOnExit();
    },
  ).install();
}

/// Resolves and runs deferred database maintenance without allowing any
/// maintenance-specific failure to affect the ready daemon.
Future<void> runAgentStateMaintenanceSafely({
  AgentStateMaintenanceService Function()? resolveService,
  bool Function()? hasRuntimeActivity,
  Logger? logger,
}) async {
  try {
    final service =
        (resolveService ?? () => getIt<AgentStateMaintenanceService>())();
    final activity =
        hasRuntimeActivity ??
        () => getIt<SessionRunOrchestrator>().hasMaintenanceBlockingActivity;
    await service.runAfterReady(hasRuntimeActivity: activity);
  } catch (error, stack) {
    (logger ?? Logger('DaemonStartup')).warning(
      'Deferred agent state maintenance failed; daemon remains available.',
      error,
      stack,
    );
  }
}

/// Starts diagnostic request-dump retention without letting a diagnostic
/// failure affect the ready daemon.
///
/// The service sweeps once immediately and then once per configured interval.
/// It only deletes its own expired dump names inside the state Home's
/// `request_dumps` directory, so startup ordering against transports and
/// recovery is irrelevant.
void startRequestDumpRetentionSafely({
  RequestDumpRetentionService Function()? resolveService,
  Logger? logger,
}) {
  try {
    final service =
        (resolveService ?? () => getIt<RequestDumpRetentionService>())();
    service.start();
  } catch (error, stack) {
    (logger ?? Logger('DaemonStartup')).warning(
      'Request dump retention did not start; the daemon remains available.',
      error,
      stack,
    );
  }
}

/// Plan 746d: carries the legacy `.env` Serper key once into a Serper
/// connection without delaying the ready daemon and without naming the key.
Future<void> runSerperKeyCarrySafely({
  Logger? logger,
  SerperKeyCarryService? service,
  Future<void>? vaultReady,
}) async {
  final log = logger ?? Logger('DaemonStartup');
  try {
    final ready = vaultReady ?? SecretVaults.current?.ready;
    if (ready != null) {
      await ready.timeout(_serperKeyCarryVaultWait);
    }
    final carry = service ?? getIt<SerperKeyCarryService>();
    await carry.run();
  } on Object catch (error) {
    // Never log the error object's content: a refusal can carry a secret.
    log.warning('Serper key carry did not run (${error.runtimeType}); the '
        'existing search key path stays in use.');
  }
}

/// Bound on waiting for the Agent vault before the background carry attempt.
const Duration _serperKeyCarryVaultWait = Duration(seconds: 10);

/// Imports every registered workspace's previous settings documents once.
///
/// Task 546a moved workspace settings under the Agent Home. The import is
/// idempotent, never names a path, and is retried by the read path, so neither a
/// missing folder nor a read-only one can affect daemon readiness.
Future<void> runWorkspaceSettingsMigrationSafely({Logger? logger}) async {
  try {
    await migrateRegisteredWorkspaceSettings(
      homeDirectoryPath: getSanadHome(),
      workspaces: [
        for (final record in getIt<SessionManager>().db.getStoredWorkspaces())
          (
            id: record['id']?.toString() ?? '',
            path: record['path']?.toString() ?? '',
          ),
      ],
    );
  } catch (error, stack) {
    (logger ?? Logger('DaemonStartup')).warning(
      'Workspace settings migration did not run; the read path retries it.',
      error,
      stack,
    );
  }
}

Future<void> _deliverBackgroundResultsSafely() async {
  final logger = Logger('DaemonStartup');
  if (!getIt.isRegistered<BackgroundTaskRestartReconciler>()) return;
  try {
    await getIt<BackgroundTaskRestartReconciler>().deliverSettled();
  } catch (error, stack) {
    logger.warning(
      'Failed to hand background results to delivery; the records stay terminal and are retried on the next start.',
      error,
      stack,
    );
  }
}

/// Starts the connector tool listing in the background once the daemon is
/// ready.
///
/// The default scope and every registered workspace are warmed one after the
/// other, so the first message finds an answer or joins a running request. It
/// never delays startup, never opens a disabled connector, never starts a
/// sign-in or shows a card, and a failure stays silent: the first turn lists
/// whatever is still missing.
Future<void> _startMcpDiscoveryWarmUpSafely() async {
  try {
    final workspacePaths = <String?>{
      null,
      for (final record in getIt<SessionManager>().db.getStoredWorkspaces())
        record['path']?.toString(),
    }..removeWhere((path) => path != null && path.trim().isEmpty);
    await getIt<LocalWorkspaceRuntimeService>().mcpRuntimeManager
        .warmUpToolSpecs(workspacePaths: workspacePaths);
  } catch (_) {
    // Opportunistic warm-up: never a startup failure and never user-visible.
  }
}

Future<void> _recoverPendingTitlesSafely(TitleService titleService) async {
  final logger = Logger('DaemonStartup');
  try {
    await titleService.recoverPendingTitles();
  } catch (error, stack) {
    logger.warning(
      'Failed to recover pending session titles; sessions remain pending and eligible for a later real user turn.',
      error,
      stack,
    );
  }
}

/// One bounded pass over notification identities a crashed run left behind:
/// delete them without sending any withdrawal. A second start finds nothing.
Future<void> _discardNotificationLeftoversSafely() async {
  final logger = Logger('DaemonStartup');
  try {
    await discardNotificationLeftovers(
      store: getIt<SuspendedCheckpointStore>(),
    );
  } catch (error, stack) {
    logger.warning(
      'Failed to discard leftover notification identities; they stay for the next start.',
      error,
      stack,
    );
  }
}

/// Gate F.1 — calls `SessionRunOrchestrator.restorePersistedState()` exactly
/// once during startup after Gates C-E ship durable work state, safe
/// continuation checkpoints, and a tested recovery service. Failure is
/// isolated to a logged error: the daemon stays up so the operator can
/// surface a blocked-state UI banner instead of crashing into a silent,
/// empty state where the client cannot reach the orchestrator at all.
Future<void> _restoreDurableStateSafely(
  SessionRunOrchestrator orchestrator,
) async {
  final logger = Logger('DaemonStartup');
  if (getIt.isRegistered<CompactionBoundaryRepository>()) {
    try {
      final recovered = getIt<CompactionBoundaryRepository>()
          .reconcileOrphanedStartedOperations();
      if (recovered > 0) {
        logger.info(
          'Reconciled $recovered orphaned compaction operation(s) on startup.',
        );
      }
    } catch (error, stack) {
      logger.warning(
        'Failed to reconcile orphaned compaction operations on startup; continuing.',
        error,
        stack,
      );
    }
  }
  try {
    await orchestrator.restorePersistedState();
    logger.info('Durable state restored from session_work_items.');
  } catch (error, stack) {
    orchestrator.markRestoreFailureAsBlocked(error: error);
    logger.severe(
      'Failed to restore durable state on startup. '
      'Daemon converted persisted work into blocked startup-recovery notices '
      'so the client can retry, change provider, or stop instead of silently '
      'continuing with an unknown state.',
      error,
      stack,
    );
  }
}
