import 'dart:async';

import 'continuation_checkpoint_coordinator.dart';
import 'run_cancellation_scope.dart';

/// Outcome of admitting a tool call that may have been held by a restart
/// freeze.
enum ToolStartAdmission {
  /// The tool may start now.
  proceed,

  /// The run was stopped; the tool must not start and nothing is persisted.
  cancelled,

  /// The restart is proceeding; the tool never started and is reported to the
  /// model as not run.
  notRun,
}

/// One admitted (or held) tool start.
class ToolStartLease {
  ToolStartLease._(this.admission, this._onSettled);

  final ToolStartAdmission admission;
  final void Function()? _onSettled;
  bool _settled = false;

  /// True when this lease waited on a restart freeze before resolving.
  bool get wasHeld => _onSettled != null;

  /// Marks a released not-run hold as fully checkpointed on its batch.
  void markSettled() {
    if (_settled) return;
    _settled = true;
    _onSettled?.call();
  }

  static ToolStartLease immediate(ToolStartAdmission admission) =>
      ToolStartLease._(admission, null);
}

class _PendingToolStart {
  final Completer<ToolStartLease> decision = Completer<ToolStartLease>();
  final Completer<void> settled = Completer<void>();
}

/// Manages provider request admission, in-flight state tracking,
/// controlled restart draining, tool-start freezing, and cancellation scopes
/// for the runner.
class RunnerAdmissionGate {
  bool stopRequested = false;
  bool providerRequestInFlight = false;
  Completer<void>? _restartDrainRelease;
  RunCancellationScope? _cancellationScope;
  bool _toolStartFrozen = false;
  bool _toolStartNotRunLatched = false;
  final List<_PendingToolStart> _pendingToolStarts = [];

  RunCancellationScope? get cancellationScope => _cancellationScope;

  bool get canPublishRunEvents => _cancellationScope?.isPublicationOpen ?? true;

  void markProviderResponseTerminalCommitted({
    required ContinuationCheckpointCoordinator checkpointCoordinator,
    required CheckpointContext checkpointCtx,
  }) {
    settleProviderRequest(
      checkpointCoordinator: checkpointCoordinator,
      checkpointCtx: checkpointCtx,
    );
  }

  void settleProviderRequest({
    required ContinuationCheckpointCoordinator checkpointCoordinator,
    required CheckpointContext checkpointCtx,
  }) {
    checkpointCoordinator.markModelRequestSettled(ctx: checkpointCtx);
    providerRequestInFlight = false;
  }

  void beginControlledRestartDrain() {
    _restartDrainRelease ??= Completer<void>();
    _toolStartFrozen = true;
    _toolStartNotRunLatched = false;
  }

  void cancelControlledRestartDrain() {
    final release = _restartDrainRelease;
    _restartDrainRelease = null;
    if (release != null && !release.isCompleted) release.complete();
    _releaseHeldToolStarts(ToolStartAdmission.proceed);
  }

  /// Synchronously admits a tool start, or returns null when the restart
  /// freeze is holding it.
  ToolStartLease? tryAcquireToolStart() {
    if (stopRequested) {
      return ToolStartLease.immediate(ToolStartAdmission.cancelled);
    }
    if (_toolStartNotRunLatched) {
      return ToolStartLease.immediate(ToolStartAdmission.notRun);
    }
    if (_toolStartFrozen) return null;
    return ToolStartLease.immediate(ToolStartAdmission.proceed);
  }

  /// Waits for the restart freeze to release [tryAcquireToolStart].
  Future<ToolStartLease> acquireToolStart() {
    final immediate = tryAcquireToolStart();
    if (immediate != null) return Future<ToolStartLease>.value(immediate);
    final pending = _PendingToolStart();
    _pendingToolStarts.add(pending);
    return pending.decision.future;
  }

  /// Releases every held tool start with [admission].
  ///
  /// For [ToolStartAdmission.notRun] the future completes only after every
  /// released lease called [ToolStartLease.markSettled], so a restart can wait
  /// for the not-run results to reach their durable checkpoint.
  Future<void> releaseHeldToolStarts(ToolStartAdmission admission) =>
      _releaseHeldToolStarts(admission);

  Future<void> _releaseHeldToolStarts(ToolStartAdmission admission) {
    switch (admission) {
      case ToolStartAdmission.proceed:
        _toolStartFrozen = false;
        _toolStartNotRunLatched = false;
      case ToolStartAdmission.notRun:
        // Keep the freeze closed for the rest of this process so no later
        // event can start a tool once the restart is committed.
        _toolStartFrozen = true;
        _toolStartNotRunLatched = true;
      case ToolStartAdmission.cancelled:
        _toolStartFrozen = true;
        _toolStartNotRunLatched = false;
    }
    if (_pendingToolStarts.isEmpty) return Future<void>.value();
    final pending = List<_PendingToolStart>.of(_pendingToolStarts);
    _pendingToolStarts.clear();
    final waits = <Future<void>>[];
    for (final hold in pending) {
      ToolStartLease lease;
      if (admission == ToolStartAdmission.notRun) {
        waits.add(hold.settled.future);
        lease = ToolStartLease._(admission, () {
          if (!hold.settled.isCompleted) hold.settled.complete();
        });
      } else {
        lease = ToolStartLease.immediate(admission);
      }
      if (!hold.decision.isCompleted) hold.decision.complete(lease);
    }
    return waits.isEmpty ? Future<void>.value() : Future.wait(waits);
  }

  /// Atomically claims permission to invoke the provider after any restart
  /// drain has been released.
  ///
  /// The drain check, [persistInFlightCheckpoint] (the durable
  /// `model_request_in_flight` marker) and the in-memory in-flight marker
  /// deliberately execute without an intervening await. This prevents a
  /// restart safety scan from observing a safe checkpoint after this run has
  /// passed its gate but before it becomes visible as a provider blocker. The
  /// callback runs after any drain wait, so it reads the runner's current
  /// history and checkpoint context rather than values captured before it.
  Future<bool> claimProviderRequestAfterRestartDrain({
    required void Function() persistInFlightCheckpoint,
  }) async {
    while (true) {
      final release = _restartDrainRelease;
      if (release != null) {
        await release.future;
        continue;
      }
      if (stopRequested) return false;
      persistInFlightCheckpoint();
      providerRequestInFlight = true;
      return true;
    }
  }

  void requestStop() {
    stopRequested = true;
    providerRequestInFlight = false;
    final release = _restartDrainRelease;
    _restartDrainRelease = null;
    if (release != null && !release.isCompleted) release.complete();
    unawaited(_releaseHeldToolStarts(ToolStartAdmission.cancelled));
    _cancellationScope?.invalidate(reason: RunCancellationReason.userStop);
  }

  void resetStopRequested() {
    stopRequested = false;
    _toolStartFrozen = false;
    _toolStartNotRunLatched = false;
  }

  void attachCancellationScope(RunCancellationScope scope) {
    _cancellationScope = scope;
  }

  void detachCancellationScope(RunCancellationScope scope) {
    if (identical(_cancellationScope, scope)) {
      _cancellationScope = null;
    }
  }

  void clearCancellationScope() {
    _cancellationScope = null;
  }
}
