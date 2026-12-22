import 'dart:async';

import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/core/provider_runtime/terminal_failure_record.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/failed_turn_commit_repository.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/runtime/interrupted_tool_resolver.dart';

enum FailedTurnCloseOutcome { committed, staleOwner, pendingClose }

class FailedTurnCloseResult {
  final FailedTurnCloseOutcome outcome;
  final Object? persistenceError;

  const FailedTurnCloseResult(this.outcome, {this.persistenceError});

  bool get committed => outcome == FailedTurnCloseOutcome.committed;
}

/// Closes a turn that reached a terminal failure.
///
/// It validates the run/work ownership, resolves interrupted tools, commits
/// the atomic failed-turn transaction, then publishes in the locked order:
/// notice cleared, authoritative snapshot, canonical failed-turn response,
/// and finally the in-memory cleanup plus FIFO drain callback.
class FailedTurnCloser {
  final PersistedRuntimeStateRepository? Function() _getPersistedState;
  final RuntimeRecoveryService? Function() _getRecovery;
  final void Function(GatewayResponse response) _emitResponse;
  final InterruptedToolResolver _toolResolver;

  const FailedTurnCloser({
    required PersistedRuntimeStateRepository? Function() getPersistedState,
    required RuntimeRecoveryService? Function() getRecovery,
    required void Function(GatewayResponse response) emitResponse,
    InterruptedToolResolver toolResolver = const InterruptedToolResolver(),
  }) : _getPersistedState = getPersistedState,
       _getRecovery = getRecovery,
       _emitResponse = emitResponse,
       _toolResolver = toolResolver;

  Future<FailedTurnCloseResult> close({
    required String sessionId,
    required String platformId,
    required String runId,
    required int generation,
    required String? workItemId,
    required String? turnId,
    required TerminalFailureRecord record,
    required List<Message> history,
    required FutureOr<void> Function() onClosed,
    String? requestId,
    String? model,
    String? modelDisplay,
    String? provider,
    String? modelStepId,
    Map<String, dynamic>? usage,
    int? runtimeMs,
  }) async {
    final store = _getPersistedState();
    if (store == null) {
      final fallbackRecord = record.copyWith(turnId: turnId);
      _emitResponse(
        GatewayResponse(
          sessionId: sessionId,
          platformId: platformId,
          message: fallbackRecord.toHistoryMessage(),
          isComplete: true,
          runId: runId,
          turnId: turnId,
          requestId: requestId ?? fallbackRecord.requestId,
          modelStepId: modelStepId,
          usage: usage,
          runtimeMs: runtimeMs,
          model: model,
          modelDisplay: modelDisplay,
          provider: provider,
        ),
      );
      await onClosed();
      return const FailedTurnCloseResult(FailedTurnCloseOutcome.committed);
    }

    final activeItem = workItemId == null
        ? null
        : store.findWorkItem(workItemId);
    if (activeItem == null ||
        activeItem.workItemId != workItemId ||
        (activeItem.state != SessionWorkState.running &&
            activeItem.state != SessionWorkState.resuming &&
            activeItem.state != SessionWorkState.waiting) ||
        activeItem.continuationMetadata['owner_run_id'] != runId ||
        activeItem.continuationMetadata['owner_generation'] != generation) {
      return const FailedTurnCloseResult(FailedTurnCloseOutcome.staleOwner);
    }

    final prepared = await _toolResolver.prepare(
      sessionId: sessionId,
      continuationMetadata: activeItem.continuationMetadata,
      history: history,
      durableHistory: store.findActiveMessages(sessionId),
      runId: runId,
      generation: generation,
      includeUnpairedToolCalls: true,
      reason: 'turn_failed',
    );
    final result = FailedTurnCommitRepository(store).commit(
      sessionId: sessionId,
      workItemId: activeItem.workItemId,
      runId: runId,
      generation: generation,
      record: record,
      interruptedCheckpointOutputs: prepared.checkpointOutputs,
      interruptedHistoryMessages: prepared.historyMessages,
    );
    switch (result.outcome) {
      case FailedTurnCommitOutcome.staleOwner:
        return const FailedTurnCloseResult(
          FailedTurnCloseOutcome.staleOwner,
        );
      case FailedTurnCommitOutcome.persistenceFailed:
        return FailedTurnCloseResult(
          FailedTurnCloseOutcome.pendingClose,
          persistenceError: result.error,
        );
      case FailedTurnCommitOutcome.committed:
        break;
    }

    final committedRecord = result.record!;
    final recovery = _getRecovery();
    if (recovery != null) {
      recovery.clear(sessionId, emit: result.hadNotice, runId: runId);
    }
    final executionChange = result.executionChange;
    if (executionChange != null) {
      store.executionState.publishCommittedChange(executionChange);
    }
    _emitResponse(
      GatewayResponse(
        sessionId: sessionId,
        platformId: platformId,
        message: result.message!,
        isComplete: true,
        runId: runId,
        turnId: committedRecord.turnId ?? turnId,
        requestId: requestId ?? committedRecord.requestId,
        modelStepId: modelStepId,
        usage: usage,
        runtimeMs: runtimeMs,
        model: model,
        modelDisplay: modelDisplay,
        provider: provider,
      ),
    );
    await onClosed();
    return const FailedTurnCloseResult(FailedTurnCloseOutcome.committed);
  }
}
