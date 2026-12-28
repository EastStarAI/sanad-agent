import '../../capabilities/hooks/hook_settings.dart';
import '../../capabilities/hooks/session_start_hooks.dart';
import '../../core/di.dart';
import '../../core/models/message.dart';
import 'run_cancellation_scope.dart';

/// Runs configured SessionStart hooks for one agent runner through the
/// runner's own machine-entry append path.
mixin RunnerSessionStartHookHost implements SessionStartHookHost {
  String get sessionId;
  RunCancellationScope? get cancellationScope;
  Future<void> appendMachineEntry(Message message);

  @override
  Future<void> runSessionStartTurnHooks({required bool hasPriorHistory}) async {
    if (!getIt.isRegistered<SessionStartHookService>()) return;
    await getIt<SessionStartHookService>().runForTurn(
      sessionId: sessionId,
      source: hasPriorHistory ? HookSource.resume : HookSource.startup,
      appendEntry: appendMachineEntry,
      cancellationScope: cancellationScope,
    );
  }

  @override
  Future<void> runSessionStartCompactionHooks({
    RunCancellationScope? cancellationScope,
  }) async {
    if (!getIt.isRegistered<SessionStartHookService>()) return;
    await getIt<SessionStartHookService>().runForCompaction(
      sessionId: sessionId,
      appendEntry: appendMachineEntry,
      cancellationScope: cancellationScope ?? this.cancellationScope,
    );
  }
}
