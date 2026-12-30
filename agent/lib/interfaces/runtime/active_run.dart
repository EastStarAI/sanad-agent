import 'dart:async';

import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/engine/runtime/work_notification_attribution.dart';
import 'package:sanad_agent/interfaces/runtime/stream_delta_sequencer.dart';

/// One live turn's ownership token.
///
/// It carries the run identity, the agent runner, the run's cancellation
/// scope, and the stream subscription that scope owns. The executor creates
/// it, every owner check compares against it, and Stop invalidates its scope
/// synchronously before awaiting bounded cleanup.
class ActiveRun {
  final String sessionId;
  final int generation;
  final String runId;
  final String? workItemId;
  final Completer<void> completer;
  String? _turnId;
  final AgentRunner agentRunner;
  final RunCancellationScope cancellationScope;

  /// Allocates this run's `stream_seq` values.
  ///
  /// One instance per run, shared by every assistant delta source (thought,
  /// reasoning, streamed content, and the suspended-resume continuation), so a
  /// stream keeps exactly one counter and a resumed run cannot restart it for
  /// an already sequenced stream key.
  final StreamDeltaSequencer streamDeltaSequencer;
  StreamSubscription<String>? _subscription;
  RunCancellationResourceHandle? _subscriptionHandle;
  bool stopRequested = false;
  bool invalidated = false;

  ActiveRun({
    required this.sessionId,
    required this.generation,
    required this.runId,
    required this.workItemId,
    required this.completer,
    required this.agentRunner,
    String? turnId,
    WorkNotificationAttribution attribution = WorkNotificationAttribution.user,
  }) : _turnId = turnId,
       streamDeltaSequencer = StreamDeltaSequencer(runId: runId),
       cancellationScope = RunCancellationScope(
         sessionId: sessionId,
         runId: runId,
         workItemId: workItemId,
         generation: generation,
         attribution: attribution,
       );

  String? get turnId => _turnId;

  void bindTurnId(String turnId) {
    if (turnId.isEmpty) {
      throw ArgumentError.value(turnId, 'turnId', 'must not be empty');
    }
    final current = _turnId;
    if (current != null && current != turnId) {
      throw StateError('Active run turn identity cannot change.');
    }
    _turnId = turnId;
  }

  void attach(StreamSubscription<String> subscription) {
    _subscription = subscription;
    _subscriptionHandle?.release();
    _subscriptionHandle = cancellationScope.register(
      'turn_stream_subscription',
      () async {
        await subscription.cancel();
      },
    );
  }

  Future<void> requestStop({
    Duration cleanupDeadline = RunCancellationScope.defaultCleanupDeadline,
  }) async {
    stopRequested = true;
    invalidated = true;
    agentRunner.requestStop();
    await cancellationScope.cancel(
      reason: RunCancellationReason.userStop,
      cleanupDeadline: cleanupDeadline,
    );
    _subscription = null;
    _subscriptionHandle?.release();
    _subscriptionHandle = null;
    complete();
  }

  Future<void> cancelSubscription() async {
    final subscription = _subscription;
    if (subscription == null) {
      return;
    }
    _subscription = null;
    _subscriptionHandle?.release();
    _subscriptionHandle = null;
    await subscription.cancel();
  }

  void complete() {
    if (!completer.isCompleted) {
      completer.complete();
    }
  }

  void completeError(Object error, StackTrace stackTrace) {
    if (!completer.isCompleted) {
      completer.completeError(error, stackTrace);
    }
  }
}
