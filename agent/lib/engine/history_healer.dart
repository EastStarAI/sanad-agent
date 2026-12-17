import 'package:logging/logging.dart';
import '../core/models/message.dart';
import '../core/utils/turn_stage_trace.dart';
import '../evolution/db/persisted_runtime_state_repository.dart';
import '../evolution/session_manager.dart';
import 'runtime/deferred_tool_result.dart';

/// Counts and monotonic duration of one session history-heal pass.
///
/// These are diagnostics only: no message content or file path is retained.
class HistoryHealReport {
  final int historyRows;
  final int workItemQueries;
  final int suspendedCheckpoints;
  final int deferredToolCallIds;
  final int activeToolCallIds;
  final int insertedToolResults;
  final bool rewroteHistory;
  final Duration duration;

  const HistoryHealReport({
    required this.historyRows,
    required this.workItemQueries,
    required this.suspendedCheckpoints,
    required this.deferredToolCallIds,
    required this.activeToolCallIds,
    required this.insertedToolResults,
    required this.rewroteHistory,
    required this.duration,
  });
}

/// Pure heal result: the healed list plus the synthetic results it adds.
class HistoryHealPlan {
  final List<Message> messages;
  final int insertedToolResults;
  final Set<String> healedToolCallIds;
  final HistoryHealReport? report;

  const HistoryHealPlan({
    required this.messages,
    required this.insertedToolResults,
    required this.healedToolCallIds,
    this.report,
  });

  bool get changed => insertedToolResults > 0;
}

class HistoryHealer {
  static final Logger _logger = Logger('HistoryHealer');

  static Set<String> deferredToolCallIds({
    required Iterable<SessionWorkItem> workItems,
    required String sessionId,
  }) {
    final protectedIds = <String>{};
    for (final item in workItems) {
      if (item.sessionId != sessionId ||
          item.state == SessionWorkState.completed ||
          item.state == SessionWorkState.cancelled) {
        continue;
      }
      final deferredResults = Map<String, dynamic>.from(
        item.continuationMetadata['deferred_tool_results'] as Map? ?? const {},
      );
      for (final entry in deferredResults.entries) {
        final descriptor = DeferredToolResultDescriptor.tryParseMetadata(
          entry.value,
        );
        if (descriptor != null &&
            descriptor.requesterSessionId == sessionId &&
            descriptor.requesterToolCallId == entry.key) {
          protectedIds.add(entry.key);
        }
      }
    }
    return protectedIds;
  }

  /// Loads the active heal state for [sessionId] and returns a read-only plan.
  ///
  /// Neither the supplied [history] nor durable state is mutated. A caller
  /// that owns the current execution guard persists the plan through
  /// `HistoryHealRepairCoordinator`.
  static HistoryHealPlan planForSession({
    required List<Message> history,
    required SessionManager sessionManager,
    required String sessionId,
    PersistedRuntimeStateRepository? persistedState,
  }) {
    final trace = TurnStageTrace.current;
    final watch = trace?.begin();
    final suspendedToolCallIds = sessionManager
        .listSuspendedCheckpoints(status: 'awaiting_permission')
        .where((checkpoint) => checkpoint.sessionId == sessionId)
        .map((checkpoint) => checkpoint.toolCallId)
        .toSet();
    Set<String> deferredToolCallIds = const <String>{};
    Set<String> activeToolCallIds = const <String>{};
    var workItemQueries = 0;
    if (persistedState != null) {
      final workItems = persistedState.findAllWorkItems(sessionId);
      deferredToolCallIds = HistoryHealer.deferredToolCallIds(
        workItems: workItems,
        sessionId: sessionId,
      );
      activeToolCallIds = workItems
          .where(
            (item) =>
                item.state != SessionWorkState.completed &&
                item.state != SessionWorkState.cancelled,
          )
          .expand(
            (item) => List<String>.from(
              item.continuationMetadata['currently_executing_tools'] as List? ??
                  const [],
            ),
          )
          .toSet();
      if (trace != null) {
        workItemQueries = 1;
      }
    }
    final healed = computeHealedMessages(
      history: history,
      sessionId: sessionId,
      suspendedToolCallIds: suspendedToolCallIds,
      deferredToolCallIds: deferredToolCallIds,
      activeToolCallIds: activeToolCallIds,
    );
    HistoryHealReport? report;
    if (trace != null && watch != null) {
      report = HistoryHealReport(
        historyRows: history.length,
        workItemQueries: workItemQueries,
        suspendedCheckpoints: suspendedToolCallIds.length,
        deferredToolCallIds: deferredToolCallIds.length,
        activeToolCallIds: activeToolCallIds.length,
        insertedToolResults: healed.insertedToolResults,
        rewroteHistory: healed.changed,
        duration: watch.finish(),
      );
    }
    return healed.withReport(report);
  }

  /// Backwards-compatible read-only inspection used by construction traces.
  static HistoryHealReport? healForSession({
    required List<Message> history,
    required SessionManager sessionManager,
    required String sessionId,
    PersistedRuntimeStateRepository? persistedState,
  }) {
    return planForSession(
      history: history,
      sessionManager: sessionManager,
      sessionId: sessionId,
      persistedState: persistedState,
    ).report;
  }

  /// Pure computation over a copy of [history]: never writes through any
  /// `SessionManager`.
  static HistoryHealPlan computeHealedMessages({
    required List<Message> history,
    required String sessionId,
    Set<String> suspendedToolCallIds = const {},
    Set<String> deferredToolCallIds = const {},
    Set<String> activeToolCallIds = const {},
  }) {
    final healed = List<Message>.of(history);
    final healedToolCallIds = <String>{};
    if (healed.isEmpty) {
      return HistoryHealPlan(
        messages: healed,
        insertedToolResults: 0,
        healedToolCallIds: healedToolCallIds,
      );
    }

    for (int i = 0; i < healed.length; i++) {
      final msg = healed[i];
      if (msg.role == MessageRole.assistant &&
          msg.toolCalls != null &&
          msg.toolCalls!.isNotEmpty) {
        final pendingToolCallIds = msg.toolCalls!.map((tc) => tc.id).toSet();

        // Search for matching tool result messages that follow this assistant message
        for (int j = i + 1; j < healed.length; j++) {
          final nextMsg = healed[j];
          if (nextMsg.role == MessageRole.tool && nextMsg.toolCallId != null) {
            pendingToolCallIds.remove(nextMsg.toolCallId);
          }
          if (nextMsg.role == MessageRole.user ||
              nextMsg.role == MessageRole.assistant) {
            break;
          }
        }

        // Suspended and deferred tools have authoritative result owners. They
        // must survive restart without a synthetic cancellation being inserted
        // before the user decision or launcher transaction resolves.
        pendingToolCallIds
          ..removeAll(suspendedToolCallIds)
          ..removeAll(deferredToolCallIds)
          ..removeAll(activeToolCallIds);

        // A call without a remaining durable owner was interrupted by a
        // previous daemon lifetime. Only an explicit Stop is user-cancelled.
        if (pendingToolCallIds.isNotEmpty) {
          _logger.warning(
            'History heal plan: unanswered tool calls $pendingToolCallIds in session $sessionId.',
          );

          int insertIndex = i + 1;
          while (insertIndex < healed.length &&
              healed[insertIndex].role == MessageRole.tool) {
            insertIndex++;
          }

          final healMessages = pendingToolCallIds
              .map(
                (id) => Message(
                  role: MessageRole.tool,
                  content:
                      'The tool execution was interrupted because the agent stopped unexpectedly. Its outcome is unknown.',
                  toolCallId: id,
                  metadata: const {
                    'status': 'interrupted',
                    'reason': 'daemon_interrupted',
                    'is_error': true,
                  },
                ),
              )
              .toList();

          healed.insertAll(insertIndex, healMessages);
          healedToolCallIds.addAll(pendingToolCallIds);
          i += healMessages.length;
        }
      }
    }

    return HistoryHealPlan(
      messages: healed,
      insertedToolResults: healedToolCallIds.length,
      healedToolCallIds: healedToolCallIds,
    );
  }

  /// In-memory heal for direct callers. Pure: no result is persisted here.
  static HistoryHealPlan healHistory({
    required List<Message> history,
    SessionManager? sessionManager,
    required String sessionId,
    Set<String> suspendedToolCallIds = const {},
    Set<String> deferredToolCallIds = const {},
    Set<String> activeToolCallIds = const {},
  }) {
    final plan = computeHealedMessages(
      history: history,
      sessionId: sessionId,
      suspendedToolCallIds: suspendedToolCallIds,
      deferredToolCallIds: deferredToolCallIds,
      activeToolCallIds: activeToolCallIds,
    );
    history
      ..clear()
      ..addAll(plan.messages);
    return plan;
  }
}

extension _HistoryHealPlanReport on HistoryHealPlan {
  HistoryHealPlan withReport(HistoryHealReport? report) => HistoryHealPlan(
    messages: messages,
    insertedToolResults: insertedToolResults,
    healedToolCallIds: healedToolCallIds,
    report: report,
  );
}
