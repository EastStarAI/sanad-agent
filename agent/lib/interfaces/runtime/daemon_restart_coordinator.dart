import 'dart:async';
import 'dart:io';

import 'package:logging/logging.dart';

import 'session_restart_checkpoint_manager.dart';
import 'session_run_orchestrator.dart';

typedef DaemonExit = void Function(int code);

class DaemonRestartPreparation {
  const DaemonRestartPreparation({
    required this.accepted,
    required this.force,
    required this.timeout,
    this.requesterSessionId,
    this.requesterToolCallId,
    this.blockers = const [],
    this.outcome = 'accepted',
  });

  final bool accepted;
  final bool force;
  final Duration timeout;
  final String? requesterSessionId;
  final String? requesterToolCallId;
  final List<ControlledRestartBlocker> blockers;
  final String outcome;

  Map<String, dynamic> toJson() => {
    'success': accepted,
    'outcome': outcome,
    'force': force,
    'timeout_seconds': timeout.inSeconds,
    if (blockers.isNotEmpty)
      'blockers': blockers.map((blocker) => blocker.toJson()).toList(),
    'message': switch (outcome) {
      'safe' => 'Daemon reached a safe restart checkpoint.',
      'forced' => 'Restart timeout expired. Forced daemon restart accepted.',
      'tools_interrupted' =>
        'Restart freeze expired. Running commands were interrupted with an unknown outcome and the daemon restarted.',
      'provider_requests_interrupted' =>
        'Provider requests exceeded the restart timeout and were cancelled without automatic replay.',
      'already_in_progress' => 'Another daemon restart is already in progress.',
      'cancelled' =>
        'Daemon restart was cancelled by a higher-priority action.',
      'internal_error' => 'Restart safety evaluation failed.',
      _ => 'Restart timed out because runtime work is still executing.',
    },
  };
}

/// Owns transport-neutral daemon exits so HTTP and Sanad protocol commands use
/// the same supervised restart behavior.
///
/// Every exit it performs runs the same bounded pre-exit cleanup first, so a
/// runtime that ends for any reason cannot leave its Home's endpoint record
/// naming a pid that is gone.
class DaemonRestartCoordinator {
  DaemonRestartCoordinator({
    SessionRunOrchestrator? sessionOrchestrator,
    Future<void> Function()? beforeControlledExit,
    Future<void> Function()? beforeDaemonExit,
    Duration beforeDaemonExitTimeout = defaultBeforeDaemonExitTimeout,
    DaemonExit? exitDaemon,
  }) : _sessionOrchestrator = sessionOrchestrator,
       _beforeControlledExit = beforeControlledExit,
       _beforeDaemonExit = beforeDaemonExit,
       _beforeDaemonExitTimeout = beforeDaemonExitTimeout,
       _exitDaemon = exitDaemon ?? exit;

  /// Longest a `beforeDaemonExit` hook may run before the daemon exits anyway.
  ///
  /// The hook only touches local files, so the bound is far above its real
  /// cost; it exists so a stuck cleanup can never turn a requested stop into a
  /// runtime that refuses to exit.
  static const Duration defaultBeforeDaemonExitTimeout = Duration(seconds: 2);

  final SessionRunOrchestrator? _sessionOrchestrator;
  final Future<void> Function()? _beforeControlledExit;
  final Future<void> Function()? _beforeDaemonExit;
  final Duration _beforeDaemonExitTimeout;
  final DaemonExit _exitDaemon;
  final Logger _logger = Logger('DaemonRestartCoordinator');
  bool _restartInProgress = false;
  bool _permanentStopRequested = false;
  int _restartEpoch = 0;
  DaemonRestartPreparation? _activePreparation;

  Future<DaemonRestartPreparation> prepareRestart({
    bool force = false,
    Duration timeout =
        SessionRunOrchestrator.controlledRestartCheckpointTimeout,
    String? requesterSessionId,
    String? requesterToolCallId,
    bool stopToolsAtFreezeDeadline = true,
  }) async {
    if (_permanentStopRequested) {
      return DaemonRestartPreparation(
        accepted: false,
        force: force,
        timeout: timeout,
        outcome: 'cancelled',
      );
    }
    if (_restartInProgress) {
      return DaemonRestartPreparation(
        accepted: false,
        force: force,
        timeout: timeout,
        outcome: 'already_in_progress',
      );
    }
    _restartInProgress = true;
    final restartEpoch = ++_restartEpoch;
    final orchestrator = _sessionOrchestrator;
    try {
      await orchestrator?.beginControlledRestartDrain();
    } on Object catch (error, stackTrace) {
      _logger.severe('Restart drain failed.', error, stackTrace);
      if (restartEpoch == _restartEpoch) {
        orchestrator?.cancelControlledRestartDrain();
        _restartInProgress = false;
      }
      return DaemonRestartPreparation(
        accepted: false,
        force: force,
        timeout: timeout,
        requesterSessionId: requesterSessionId,
        requesterToolCallId: requesterToolCallId,
        outcome: restartEpoch == _restartEpoch ? 'internal_error' : 'cancelled',
      );
    }
    late ControlledRestartCheckpointResult checkpoint;
    var toolsStopped = false;
    try {
      while (true) {
        checkpoint =
            await orchestrator?.waitForControlledRestartCheckpoint(
              timeout: timeout,
              requesterSessionId: requesterSessionId,
              requesterToolCallId: requesterToolCallId,
            ) ??
            ControlledRestartCheckpointResult.safe;

        if (restartEpoch != _restartEpoch) break;
        if (checkpoint.isSafe || force) break;

        final runningTools = checkpoint.blockers
            .where((blocker) => blocker.toolCallIds.isNotEmpty)
            .toList(growable: false);
        if (stopToolsAtFreezeDeadline &&
            !toolsStopped &&
            runningTools.isNotEmpty) {
          toolsStopped = true;
          _logger.info(
            'Restart freeze expired; stopping commands still running in '
            '${runningTools.length} session(s).',
          );
          await _quiesceTools(
            stopBlockers: runningTools,
            requesterSessionId: requesterSessionId,
          );
          if (restartEpoch != _restartEpoch) break;
          checkpoint =
              await orchestrator?.waitForControlledRestartCheckpoint(
                timeout: SessionRestartCheckpointManager
                    .restartToolSettlementTimeout,
                requesterSessionId: requesterSessionId,
                requesterToolCallId: requesterToolCallId,
              ) ??
              ControlledRestartCheckpointResult.safe;
          if (restartEpoch != _restartEpoch) break;
          if (checkpoint.isSafe) break;
        }
        if (!_awaitsProviderRequest(checkpoint)) break;
        _logger.info(
          'Ordinary restart is still waiting for '
          '${checkpoint.blockers.where((blocker) => blocker.providerRequestInFlight).length} '
          'provider request(s) to reach a safe checkpoint.',
        );
      }
    } on Object catch (error, stackTrace) {
      _logger.severe('Restart safety evaluation failed.', error, stackTrace);
      if (restartEpoch == _restartEpoch) {
        orchestrator?.cancelControlledRestartDrain();
        _restartInProgress = false;
      }
      return DaemonRestartPreparation(
        accepted: false,
        force: force,
        timeout: timeout,
        requesterSessionId: requesterSessionId,
        requesterToolCallId: requesterToolCallId,
        outcome: restartEpoch == _restartEpoch ? 'internal_error' : 'cancelled',
      );
    }

    if (restartEpoch != _restartEpoch) {
      return DaemonRestartPreparation(
        accepted: false,
        force: force,
        timeout: timeout,
        requesterSessionId: requesterSessionId,
        requesterToolCallId: requesterToolCallId,
        outcome: 'cancelled',
      );
    }

    final providerOnlyTimeout = _isProviderOnlyTimeout(checkpoint);
    if (!checkpoint.isSafe && force) {
      await orchestrator?.interruptProviderRequestsForRestart(
        checkpoint.blockers,
      );
    }
    if (!checkpoint.isSafe && !providerOnlyTimeout && !force) {
      orchestrator?.cancelControlledRestartDrain();
      _restartInProgress = false;
      return DaemonRestartPreparation(
        accepted: false,
        force: false,
        timeout: timeout,
        requesterSessionId: requesterSessionId,
        requesterToolCallId: requesterToolCallId,
        blockers: checkpoint.blockers,
        outcome: 'timeout',
      );
    }

    final preparation = DaemonRestartPreparation(
      accepted: true,
      force: force,
      timeout: timeout,
      requesterSessionId: requesterSessionId,
      requesterToolCallId: requesterToolCallId,
      blockers: checkpoint.blockers,
      outcome: checkpoint.isSafe
          ? toolsStopped
                ? 'tools_interrupted'
                : 'safe'
          : providerOnlyTimeout
          ? 'provider_requests_interrupted'
          : 'forced',
    );
    _activePreparation = preparation;
    return preparation;
  }

  /// Whether an ordinary restart keeps waiting instead of rejecting: a provider
  /// request in flight is never cut by it, even when tools are open too.
  bool _awaitsProviderRequest(ControlledRestartCheckpointResult checkpoint) =>
      checkpoint.blockers.any((blocker) => blocker.providerRequestInFlight);

  /// Stops the tools the freeze deadline found running and releases held tool
  /// starts as not run. A failure is logged and never blocks the restart.
  Future<void> _quiesceTools({
    Iterable<ControlledRestartBlocker> stopBlockers = const [],
    String? requesterSessionId,
  }) async {
    try {
      await _sessionOrchestrator?.quiesceToolsForRestart(
        stopBlockers: stopBlockers,
        requesterSessionId: requesterSessionId,
      );
    } on Object catch (error, stackTrace) {
      _logger.warning(
        'Restart tool quiesce failed; the restart continues.',
        error,
        stackTrace,
      );
    }
  }

  bool _isProviderOnlyTimeout(ControlledRestartCheckpointResult checkpoint) =>
      !checkpoint.isSafe &&
      checkpoint.blockers.isNotEmpty &&
      checkpoint.blockers.every(
        (blocker) =>
            blocker.providerRequestInFlight &&
            blocker.toolCallIds.isEmpty &&
            blocker.checkpointRecognized,
      );

  /// Cancels the active preparation when its transport response could not be
  /// flushed. The daemon remains running and queued work is released.
  void abandonPreparedRestart(DaemonRestartPreparation preparation) {
    if (!identical(_activePreparation, preparation)) return;
    _sessionOrchestrator?.cancelControlledRestartDrain();
    _activePreparation = null;
    _restartInProgress = false;
  }

  /// Completes a prepared restart after the transport has flushed its single
  /// response. A normal tool-origin restart then waits for that requester tool
  /// result to become durable before exiting.
  Future<void> completePreparedRestart(
    DaemonRestartPreparation preparation, {
    Duration acknowledgementDelay = Duration.zero,
  }) async {
    if (!preparation.accepted || !identical(_activePreparation, preparation)) {
      return;
    }
    try {
      if (acknowledgementDelay > Duration.zero) {
        await Future<void>.delayed(acknowledgementDelay);
      }

      final requesterSessionId = preparation.requesterSessionId;
      final requesterToolCallId = preparation.requesterToolCallId;
      if (!preparation.force) {
        // Held tool starts become durable "did not run" results before the
        // daemon exits; force keeps its present exit without settling.
        await _quiesceTools(requesterSessionId: requesterSessionId);
      }
      if (!preparation.force &&
          requesterSessionId != null &&
          requesterToolCallId != null) {
        final requesterCheckpoint =
            await _sessionOrchestrator?.waitForControlledRestartCheckpoint(
              timeout: preparation.timeout,
              requesterSessionId: requesterSessionId,
              requesterToolCallId: requesterToolCallId,
              requireRequesterCompletion: true,
            ) ??
            ControlledRestartCheckpointResult.safe;
        if (!requesterCheckpoint.isSafe) {
          _logger.warning(
            'Restart requester tool did not reach a durable checkpoint; '
            'leaving the daemon running.',
          );
          abandonPreparedRestart(preparation);
          return;
        }
      }

      if (!identical(_activePreparation, preparation)) {
        return;
      }
      try {
        await _beforeControlledExit?.call();
      } on Object catch (error, stackTrace) {
        _logger.warning(
          'Controlled-exit maintenance failed; restart will continue.',
          error,
          stackTrace,
        );
      }
      _logger.info(
        preparation.outcome == 'forced'
            ? 'Exiting daemon for forced supervised restart...'
            : 'Exiting daemon for supervised restart...',
      );
      await _exitAfterCleanup(0);
      _activePreparation = null;
      _restartInProgress = false;
    } on Object catch (error, stackTrace) {
      _logger.severe(
        'Prepared restart completion failed; leaving the daemon running.',
        error,
        stackTrace,
      );
      abandonPreparedRestart(preparation);
    }
  }

  /// Completes a safe preparation as a resumable permanent shutdown.
  ///
  /// The controlled drain remains closed and durable non-terminal work is left
  /// intact for startup recovery. Unlike [stop], this never calls
  /// `requestStopAll()` and therefore never terminally cancels the work.
  Future<void> completePreparedPause(
    DaemonRestartPreparation preparation, {
    Duration acknowledgementDelay = Duration.zero,
  }) async {
    if (!preparation.accepted || !identical(_activePreparation, preparation)) {
      return;
    }
    _permanentStopRequested = true;
    if (acknowledgementDelay > Duration.zero) {
      await Future<void>.delayed(acknowledgementDelay);
    }
    _logger.info('Exiting daemon with resumable work preserved...');
    await _exitAfterCleanup(123);
    _activePreparation = null;
    _restartInProgress = false;
  }

  /// Completes a safe restart preparation as a destructive permanent shutdown.
  ///
  /// This legacy path is used when an external launcher deliberately takes
  /// ownership and requires the old runtime work to be cancelled.
  Future<void> completePreparedStop(
    DaemonRestartPreparation preparation, {
    Duration acknowledgementDelay = Duration.zero,
  }) async {
    if (!preparation.accepted || !identical(_activePreparation, preparation)) {
      return;
    }
    if (acknowledgementDelay > Duration.zero) {
      await Future<void>.delayed(acknowledgementDelay);
    }
    await stop(acknowledgementDelay: Duration.zero);
  }

  Future<DaemonRestartPreparation> restart({
    bool force = false,
    Duration timeout =
        SessionRunOrchestrator.controlledRestartCheckpointTimeout,
    Duration acknowledgementDelay = const Duration(milliseconds: 500),
  }) async {
    final preparation = await prepareRestart(force: force, timeout: timeout);
    await completePreparedRestart(
      preparation,
      acknowledgementDelay: acknowledgementDelay,
    );
    return preparation;
  }

  Future<void> stop({
    Duration acknowledgementDelay = const Duration(milliseconds: 100),
  }) async {
    _permanentStopRequested = true;
    final activePreparation = _activePreparation;
    if (activePreparation != null) {
      abandonPreparedRestart(activePreparation);
    } else if (_restartInProgress) {
      _restartEpoch += 1;
      _sessionOrchestrator?.cancelControlledRestartDrain();
      _restartInProgress = false;
    }
    // Sessions parked on ask_user/permission survive the managed stop with
    // their durable checkpoint intact; startup recovery restores the exact
    // wait instead of recording an unknown tool outcome.
    await _sessionOrchestrator?.requestStopAll(preserveInteractiveWaits: true);
    await Future<void>.delayed(acknowledgementDelay);
    _logger.info('Exiting daemon permanently...');
    await _exitAfterCleanup(123);
  }

  /// Ends the process after the one bounded pre-exit cleanup.
  ///
  /// The cleanup is the step that keeps this Home's runtime record from
  /// outliving its daemon: `dispose()` is only reached on an orderly platform
  /// shutdown, while a managed pause, stop, or restart ends the process here.
  /// It is bounded twice — a throwing hook and a hook that never completes both
  /// still end the process — because a runtime that refuses to exit is worse
  /// than a leftover record, which already fails closed as stale.
  Future<void> _exitAfterCleanup(int exitCode) async {
    final cleanup = _beforeDaemonExit;
    if (cleanup != null) {
      try {
        await cleanup().timeout(_beforeDaemonExitTimeout);
      } on Object catch (error, stackTrace) {
        _logger.warning(
          'Pre-exit cleanup failed; the daemon still exits.',
          error,
          stackTrace,
        );
      }
    }
    _exitDaemon(exitCode);
  }

  void scheduleRestart({
    bool force = false,
    Duration timeout =
        SessionRunOrchestrator.controlledRestartCheckpointTimeout,
    Duration acknowledgementDelay = const Duration(milliseconds: 500),
  }) {
    unawaited(
      restart(
        force: force,
        timeout: timeout,
        acknowledgementDelay: acknowledgementDelay,
      ),
    );
  }
}
