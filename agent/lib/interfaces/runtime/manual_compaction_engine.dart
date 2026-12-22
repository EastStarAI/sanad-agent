import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/compaction/compaction.dart';
import 'package:sanad_agent/engine/context/context_compaction_engine.dart';
import 'package:sanad_agent/engine/runtime/compaction_coordinator.dart';
import 'package:sanad_agent/engine/runtime/compaction_request_factory.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/evolution/db/compaction_boundary_repository.dart';
import 'package:sanad_agent/evolution/db/session_history_revision_repository.dart';

import 'local_runtime_orchestrator.dart';

/// The engine side of one manual `/compact`: availability, the durable
/// started-row probe, the pinned input revision, preparation, and execution.
///
/// [SessionCompactAdmission] owns the ordering and the reservation state; this
/// class is the only place that reads the compaction engine from the container,
/// so admission stays a pure decision that tests can drive without a database.
class ManualCompactionEngine {
  const ManualCompactionEngine();

  bool get isAvailable =>
      getIt.isRegistered<CompactionCoordinator>() &&
      getIt.isRegistered<CompactionBoundaryRepository>();

  /// A started row for this session (including one from another process)
  /// blocks a second manual compaction.
  bool hasStartedRow(String sessionId) =>
      getIt.isRegistered<CompactionBoundaryRepository>() &&
      getIt<CompactionBoundaryRepository>().findStartedForSession(sessionId) !=
          null;

  /// The exact conversation revision the summary input is frozen at.
  ///
  /// Null when the revision owner is absent (isolated tests): the claim then
  /// only rechecks the owner and the busy projection.
  Object? pinInput(String sessionId) =>
      getIt.isRegistered<SessionHistoryRevisionRepository>()
      ? getIt<SessionHistoryRevisionRepository>().read(sessionId)
      : null;

  bool isInputCurrent(String sessionId, Object? pinnedInput) =>
      pinnedInput == null || pinInput(sessionId) == pinnedInput;

  /// Builds the engine request outside the session chain.
  Future<CompactionEngineRequest?> prepare({
    required String sessionId,
    required String compactionId,
    required RunCancellationScope cancellationScope,
  }) async {
    final compactionRunner = getIt<AgentRunner>(param1: sessionId);
    // Task 118b: the seed carries the per-turn tools and runtime context of
    // the next ordinary request, so its fixed overhead is what that request
    // will transmit and the summary pass keeps the ordinary tool list.
    final runtimeSystemPrompt = getIt.isRegistered<LocalRuntimeOrchestrator>()
        ? await getIt<LocalRuntimeOrchestrator>().prepareIdleRequest(
            agentRunner: compactionRunner,
            sessionId: sessionId,
          )
        : null;
    final providerSeed = await compactionRunner.prepareCompactionProviderSeed(
      runtimeSystemPrompt: runtimeSystemPrompt,
    );
    return CompactionRequestFactory.forSession(
      sessionId: sessionId,
      trigger: CompactionTrigger.manual,
      compactionId: compactionId,
      providerProjection: providerSeed.projection,
      providerTools: providerSeed.tools,
      providerRequestOptions: providerSeed.options.copyWith(
        cancellationScope: cancellationScope,
      ),
    );
  }

  /// Runs the summary. [onClaimed] fires once the durable claim committed, so
  /// admission can answer the accepted id before summary I/O.
  Future<CompactionOutcome?> run(
    CompactionEngineRequest request, {
    void Function()? onClaimed,
  }) => getIt<CompactionCoordinator>().runCompaction(
    request: request,
    force: true,
    onClaimed: onClaimed,
  );
}
