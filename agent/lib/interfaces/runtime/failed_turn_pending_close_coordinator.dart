import 'dart:async';

import 'package:logging/logging.dart';

import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/core/provider_runtime/terminal_failure_record.dart';
import 'package:sanad_agent/core/storage/storage_full_failure.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/runtime/failed_turn_closer.dart';

class _PendingFailedTurnClose {
  final String sessionId;
  final String platformId;
  final String runId;
  final int generation;
  final String? workItemId;
  final String? turnId;
  final TerminalFailureRecord record;
  final List<Message> history;
  final String? requestId;
  final String? model;
  final String? modelDisplay;
  final String? provider;
  final String? modelStepId;
  final Map<String, dynamic>? usage;
  final int? runtimeMs;
  final void Function() invalidateRun;
  final FutureOr<void> Function() onClosed;

  _PendingFailedTurnClose({
    required this.sessionId,
    required this.platformId,
    required this.runId,
    required this.generation,
    required this.workItemId,
    required this.turnId,
    required this.record,
    required List<Message> history,
    required this.requestId,
    required this.model,
    required this.modelDisplay,
    required this.provider,
    required this.modelStepId,
    required this.usage,
    required this.runtimeMs,
    required this.invalidateRun,
    required this.onClosed,
  }) : history = List<Message>.unmodifiable(history);
}

/// Owns the pending-close lifecycle of a terminal failed turn after its atomic
/// SQLite transaction rolled back: it retains the consumed failure record,
/// surfaces the storage failure, and re-attempts the owner-checked close before
/// any later send is admitted or queued.
class FailedTurnPendingCloseCoordinator {
  static final Logger _logger = Logger('FailedTurnPendingCloseCoordinator');

  static const String errorCode = 'failed_turn_pending_close';

  final PersistedRuntimeStateRepository? Function() _getPersistedState;
  final RuntimeRecoveryService? Function() _getRecovery;
  final void Function(GatewayResponse response) _emitResponse;
  final Map<String, _PendingFailedTurnClose> _pending = {};

  FailedTurnPendingCloseCoordinator({
    required PersistedRuntimeStateRepository? Function() getPersistedState,
    required RuntimeRecoveryService? Function() getRecovery,
    required void Function(GatewayResponse response) emitResponse,
  }) : _getPersistedState = getPersistedState,
       _getRecovery = getRecovery,
       _emitResponse = emitResponse;

  Future<FailedTurnCloseResult> closeTurn({
    required String sessionId,
    required String platformId,
    required String runId,
    required int generation,
    required String? workItemId,
    required String? turnId,
    required TerminalFailureRecord record,
    required List<Message> history,
    required void Function() invalidateRun,
    required FutureOr<void> Function()? onTurnClosed,
    String? requestId,
    String? model,
    String? modelDisplay,
    String? provider,
    String? modelStepId,
    Map<String, dynamic>? usage,
    int? runtimeMs,
  }) async {
    final entry = _PendingFailedTurnClose(
      sessionId: sessionId,
      platformId: platformId,
      runId: runId,
      generation: generation,
      workItemId: workItemId,
      turnId: turnId,
      record: record,
      history: history,
      requestId: requestId,
      model: model,
      modelDisplay: modelDisplay,
      provider: provider,
      modelStepId: modelStepId,
      usage: usage,
      runtimeMs: runtimeMs,
      invalidateRun: invalidateRun,
      onClosed: () async {
        invalidateRun();
        await onTurnClosed?.call();
      },
    );
    final result = await _attempt(entry);
    if (result.outcome == FailedTurnCloseOutcome.pendingClose) {
      _pending[sessionId] = entry;
      invalidateRun();
      _surfaceStorageFailure(entry, result.persistenceError);
    } else {
      _pending.remove(sessionId);
      if (result.outcome == FailedTurnCloseOutcome.staleOwner) {
        invalidateRun();
      }
    }
    return result;
  }

  /// Returns true when admission may proceed. A retained pending close is
  /// retried against the exact durable owner first; another failure rejects
  /// the send instead of admitting or queuing behind the dead owner.
  Future<bool> retryBeforeAdmission(GatewayEvent event) async {
    final entry = _pending[event.sessionId];
    if (entry == null) return true;
    final result = await _attempt(entry);
    switch (result.outcome) {
      case FailedTurnCloseOutcome.committed:
        _pending.remove(event.sessionId);
        return true;
      case FailedTurnCloseOutcome.staleOwner:
        _pending.remove(event.sessionId);
        entry.invalidateRun();
        if (_getPersistedState()?.findActiveWorkItem(event.sessionId) == null) {
          await entry.onClosed();
        }
        return true;
      case FailedTurnCloseOutcome.pendingClose:
        _surfaceStorageFailure(
          entry,
          result.persistenceError,
          triggerEvent: event,
        );
        return false;
    }
  }

  Future<FailedTurnCloseResult> _attempt(_PendingFailedTurnClose entry) async {
    final closer = FailedTurnCloser(
      getPersistedState: _getPersistedState,
      getRecovery: _getRecovery,
      emitResponse: _emitResponse,
    );
    try {
      return await closer.close(
        sessionId: entry.sessionId,
        platformId: entry.platformId,
        runId: entry.runId,
        generation: entry.generation,
        workItemId: entry.workItemId,
        turnId: entry.turnId,
        record: entry.record,
        history: entry.history,
        onClosed: entry.onClosed,
        requestId: entry.requestId,
        model: entry.model,
        modelDisplay: entry.modelDisplay,
        provider: entry.provider,
        modelStepId: entry.modelStepId,
        usage: entry.usage,
        runtimeMs: entry.runtimeMs,
      );
    } catch (error) {
      return FailedTurnCloseResult(
        FailedTurnCloseOutcome.pendingClose,
        persistenceError: error,
      );
    }
  }

  void _surfaceStorageFailure(
    _PendingFailedTurnClose entry,
    Object? error, {
    GatewayEvent? triggerEvent,
  }) {
    final storageFull = error != null && StorageFullFailure.matches(error);
    final requestId = triggerEvent == null
        ? entry.requestId
        : (triggerEvent.turnRequest?.requestId ??
              triggerEvent.runId ??
              entry.requestId);
    final message = storageFull
        ? 'Error: The failed turn could not be saved because local storage '
              'is full. Free disk space and send a new message to retry '
              'saving it.'
        : 'Error: The failed turn could not be saved because local storage '
              'is unavailable. Restore storage access and send a new message '
              'to retry saving it.';
    _logger.severe(
      'Failed turn close pending for session ${entry.sessionId}, '
      'run ${entry.runId}: '
      '${storageFull ? 'storage_full' : 'persistence_failed'}.',
    );
    _emitResponse(
      GatewayResponse(
        sessionId: entry.sessionId,
        platformId: triggerEvent?.platformId ?? entry.platformId,
        message: Message(
          role: MessageRole.assistant,
          content: message,
          metadata: {
            'error_code': errorCode,
            'pending_close': true,
            if (storageFull) 'storage_full': true,
            if (requestId != null && requestId.isNotEmpty)
              'request_id': requestId,
          },
        ),
        isComplete: true,
        runId: triggerEvent?.runId ?? entry.runId,
        turnId: triggerEvent == null ? entry.turnId : null,
        requestId: requestId,
      ),
    );
  }
}
