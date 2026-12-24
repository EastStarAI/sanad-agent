import 'dart:io';

import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/sanad_home/sanad_home_bootstrap.dart';
import 'package:sanad_agent/engine/compaction/compaction.dart';
import 'package:sanad_agent/evolution/compaction/compaction_activation_service.dart';
import 'package:sanad_agent/evolution/compaction/compaction_boundary_change.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/compaction_boundary_repository.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/session_history_summary.dart';
import 'package:sanad_agent/evolution/db/runtime/session_route_transition_repository.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/db/session_history_revision_repository.dart';
import 'package:sanad_agent/evolution/db/session_projection_revision_repository.dart';
import 'package:sanad_agent/evolution/models/session_route_transition.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
import 'package:test/test.dart';

RouteSignature _route() => const RouteSignature(
  providerInstanceId: 'provider-1',
  templateId: 'openai',
  protocol: 'openai_compatible',
  normalizedBaseUrl: 'https://api.example.com/v1',
  modelId: 'gpt-4o',
  configRevision: 1,
  credentialRevision: 1,
);

CompactionCandidate _candidate({
  required String id,
  required String sessionId,
  required CompactionHistoryRevision revision,
  required CompactionMessageRange sourceRange,
  required CompactionMessageRange retainedTailRange,
  CompactionTrigger trigger = CompactionTrigger.manual,
}) {
  const summary = CompactionInternalSummary(
    currentGoal: 'Ship status',
    remainingWork: 'Verify parity',
  );
  return CompactionCandidate(
    compactionId: id,
    sessionId: sessionId,
    trigger: trigger,
    sourceRevision: revision,
    sourceRange: sourceRange,
    retainedTailRange: retainedTailRange,
    internalSummary: summary,
    continuityResult: CompactionContinuityResult.fromSummary(summary),
    metrics: CompactionMetrics(
      contextWindowTokens: 100000,
      effectiveInputBudgetTokens: 95000,
      autoThresholdTokens: 76000,
      estimatedRequestTokensBefore: 80000,
      estimatedRequestTokensAfter: 20000,
      retainedTailTokens: 5000,
    ),
    routeSignature: _route(),
  );
}

Map<String, dynamic> _summarizeRows(List<Map<String, dynamic>> rows) {
  var userMessages = 0;
  var finalAnswers = 0;
  var toolCalls = 0;
  var toolResults = 0;
  var reasoningRows = 0;
  var thoughtRows = 0;
  for (final row in rows) {
    switch (row['type']?.toString()) {
      case 'user_message':
        userMessages++;
      case 'final_answer':
        finalAnswers++;
      case 'tool_use':
        toolCalls++;
      case 'tool_result':
        toolResults++;
      case 'reasoning':
        reasoningRows++;
      case 'thought':
        thoughtRows++;
    }
  }
  return <String, dynamic>{
    'message_count': rows.length,
    'user_messages': userMessages,
    'final_answers': finalAnswers,
    'tool_calls': toolCalls,
    'tool_results': toolResults,
    'reasoning_rows': reasoningRows,
    'thought_rows': thoughtRows,
  };
}

void main() {
  late Directory tempDir;
  late AgentStateDatabase state;
  late SessionDB sessions;
  late SessionManager manager;
  late PersistedRuntimeStateRepository persisted;
  late CompactionBoundaryRepository boundaries;
  late SessionRouteTransitionRepository routeTransitions;
  late SanadProtocolBridge bridge;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('sanad_status_projection_');
    setSanadHomeOverride(tempDir.path);
    await SanadHomeBootstrap.identity().prepare();
    getIt.allowReassignment = true;
    state = AgentStateDatabase.inMemory();
    getIt.registerSingleton<AgentStateDatabase>(state);
    getIt.registerSingleton<AuthManager>(AuthManager());
    SessionManager.resetForTesting();
    sessions = SessionDB.fromState(state);
    manager = SessionManager();
    getIt.registerSingleton<SessionManager>(manager);
    persisted = PersistedRuntimeStateRepository.fromState(state);
    getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
    boundaries = CompactionBoundaryRepository(
      state,
      SessionHistoryRevisionRepository(state),
    );
    getIt.registerSingleton<CompactionBoundaryRepository>(boundaries);
    routeTransitions = SessionRouteTransitionRepository(state);
    getIt.registerSingleton<SessionRouteTransitionRepository>(routeTransitions);
    bridge = SanadProtocolBridge();
  });

  tearDown(() async {
    SessionManager.resetForTesting();
    await getIt.reset();
    sessions.dispose();
    state.dispose();
    setSanadHomeOverride(null);
    tempDir.deleteSync(recursive: true);
  });

  void seedSession(
    String sessionId, {
    String title = 'Status Session',
    String model = 'gpt-4o',
    DateTime? now,
  }) {
    final at = now ?? DateTime.utc(2026, 12, 17, 10);
    sessions.saveSession(
      SessionState(
        sessionId: sessionId,
        model: model,
        providerId: 'provider-1',
        title: title,
        titleStatus: SessionTitleStatus.finalized,
        createdAt: at,
        updatedAt: at,
        lastUserMessageAt: at,
      ),
    );
  }

  Future<Map<String, dynamic>> commandPayload(
    String command,
    String sessionId, {
    Map<String, dynamic> extra = const {},
  }) async {
    final emitted = <Map<String, dynamic>>[];
    final handled = await bridge.handleCommand({
      'command': command,
      'request_id': 'req-$command',
      'payload': {'session_id': sessionId, ...extra},
    }, (envelope) async {
      emitted.add(envelope);
    });
    expect(handled, isTrue, reason: '$command must be routed by the bridge');
    expect(emitted, hasLength(1));
    final envelope = emitted.single;
    if (command == CanonicalEventTypes.getSessionStatus) {
      expect(envelope['event'], CanonicalEventTypes.sessionStatus);
    }
    expect(envelope['payload'], isA<Map>());
    return Map<String, dynamic>.from(envelope['payload'] as Map);
  }

  test(
    'status is bounded and counts the whole session beyond a history page',
    () async {
      const sessionId = 'session-large';
      seedSession(sessionId);
      sessions.replaceMessages(sessionId, [
        for (var i = 0; i < 230; i++)
          Message(role: MessageRole.user, content: 'message $i'),
      ]);

      final payload = await commandPayload(
        CanonicalEventTypes.getSessionStatus,
        sessionId,
      );

      expect(payload.containsKey('messages'), isFalse);
      expect(payload.containsKey('next_cursor'), isFalse);
      expect(payload['session_id'], sessionId);
      expect(payload['title'], 'Status Session');
      expect(payload['created_at'], isNotNull);
      expect(payload['message_count'], 230);
      expect(payload['summary'], {
        'message_count': 230,
        'user_messages': 230,
        'final_answers': 0,
        'tool_calls': 0,
        'tool_results': 0,
        'reasoning_rows': 0,
        'thought_rows': 0,
      });
      expect(payload['execution_snapshot'], isA<Map>());
    },
  );

  test(
    'status counts failed turns and projects the latest failed_turn descriptor '
    'without messages',
    () async {
      const sessionId = 'session-failed-status';
      seedSession(sessionId);
      sessions.replaceMessages(sessionId, [
        Message(role: MessageRole.user, content: 'first prompt'),
        Message(
          role: MessageRole.assistant,
          content: 'first failure',
          metadata: {
            'display_kind': 'failed_turn',
            'message_id': 'failed-1',
            'turn_id': 'turn-1',
            'request_id': 'req-1',
            'replies_to_message_id': 'root-1',
            'reason': 'auth',
            'retryable': false,
            'title': 'First failure',
            'message': 'first failure',
            'actions': ['change_provider', 'retry'],
            'created_at': '2026-12-17T10:00:00.000Z',
          },
        ),
        Message(role: MessageRole.user, content: 'second prompt'),
        Message(
          role: MessageRole.assistant,
          content: 'latest failure',
          metadata: {
            'display_kind': 'failed_turn',
            'message_id': 'failed-2',
            'turn_id': 'turn-2',
            'request_id': 'req-2',
            'replies_to_message_id': 'root-2',
            'reason': 'invalid_request',
            'retryable': false,
            'title': 'Latest failure',
            'message': 'latest failure',
            'provider_message': 'structured envelope',
            'actions': ['change_provider', 'retry'],
            'created_at': '2026-12-17T10:01:00.000Z',
          },
        ),
      ]);

      final payload = await commandPayload(
        CanonicalEventTypes.getSessionStatus,
        sessionId,
      );

      expect(payload.containsKey('messages'), isFalse);
      expect(payload['failed_turns'], equals(2));
      final latest = payload['latest_failed_turn'] as Map<String, dynamic>;
      expect(latest['message_id'], 'failed-2');
      expect(latest['request_id'], 'req-2');
      expect(latest['replies_to_message_id'], 'root-2');
      expect(latest['reason'], 'invalid_request');
      expect(latest['retryable'], isFalse);
      expect(latest['actions'], ['change_provider', 'retry']);
      expect(latest['title'], 'Latest failure');
      expect(latest['provider_message'], 'structured envelope');
    },
  );

  test(
    'long-session status counts without decoding persisted message rows',
    () async {
      const sessionId = 'session-long-no-decode';
      seedSession(sessionId);
      final messages = <Message>[];
      for (var turn = 0; turn < 120; turn++) {
        messages.add(Message(role: MessageRole.user, content: 'turn $turn'));
        messages.add(
          Message(
            role: MessageRole.assistant,
            metadata: {'message_id': 'assistant-$turn'},
            toolCalls: [
              ToolCall(
                id: 'call-$turn',
                name: 'read_file',
                arguments: const {},
              ),
            ],
          ),
        );
        messages.add(
          Message(
            role: MessageRole.tool,
            toolCallId: 'call-$turn',
            content: 'x' * 4096,
            metadata: {'message_id': 'tool-$turn'},
          ),
        );
      }
      sessions.replaceMessages(sessionId, messages);
      // A full Message.fromJson decode fails on a non-list attachments field.
      // The narrow status scan never reads that field.
      state.db.execute(
        '''
        UPDATE messages
        SET data = json_set(data, '\$.attachments', 'not-a-list')
        WHERE session_id = ? AND id = (
          SELECT MIN(id) FROM messages WHERE session_id = ?
        )
        ''',
        [sessionId, sessionId],
      );

      final payload = await commandPayload(
        CanonicalEventTypes.getSessionStatus,
        sessionId,
      );

      expect(payload['summary'], {
        'message_count': 360,
        'user_messages': 120,
        'final_answers': 0,
        'tool_calls': 120,
        'tool_results': 120,
        'reasoning_rows': 0,
        'thought_rows': 0,
      });
      expect(payload['message_count'], 360);
    },
  );

  test(
    'whole-session summary matches history when compaction, fork, and auto-failover rows are visible',
    () async {
      const sessionId = 'session-synthetic-rows';
      final at = DateTime.utc(2026, 12, 17, 13);
      sessions.saveSession(
        SessionState(
          sessionId: sessionId,
          model: 'gpt-4o',
          providerId: 'provider-1',
          title: 'Synthetic Rows',
          titleStatus: SessionTitleStatus.finalized,
          createdAt: at,
          updatedAt: at,
          lastUserMessageAt: at,
          lineageId: 'lineage-synthetic',
          parentSessionId: 'parent-session',
          forkedFromMessageId: 'm-parent-final',
          forkedFromTurnId: 'turn-parent',
          forkSequence: 1,
        ),
      );
      sessions.replaceMessages(sessionId, [
        Message(
          role: MessageRole.user,
          content: 'turn one',
          metadata: {'message_id': 'm-user-1', 'turn_id': 't-1'},
        ),
        Message(
          role: MessageRole.assistant,
          content: 'answer one',
          metadata: {
            'message_id': 'm-final-1',
            'turn_id': 't-1',
            'terminal_work_item_id': 'wi-1',
          },
        ),
        Message(
          role: MessageRole.user,
          content: 'turn two',
          metadata: {'message_id': 'm-user-2', 'turn_id': 't-2'},
        ),
      ]);
      final rowIds = manager
          .getPersistedMessages(sessionId)
          .map((entry) => entry.rowId)
          .toList();
      final claim = boundaries.tryClaim(
        compactionId: 'cmp-visible',
        sessionId: sessionId,
        trigger: CompactionTrigger.manual,
        sourceRange: CompactionMessageRange(
          start: CompactionMessageIdentity(rowIds[0]),
          end: CompactionMessageIdentity(rowIds[0]),
        ),
        retainedTailRange: CompactionMessageRange(
          start: CompactionMessageIdentity(rowIds[1]),
          end: CompactionMessageIdentity(rowIds[2]),
        ),
        routeSignature: _route(),
        startedAt: at.add(const Duration(seconds: 1)),
      );
      expect(claim.record, isNotNull);
      routeTransitions.insert(
        SessionRouteTransition(
          sessionId: sessionId,
          routeRevision: 2,
          eventId: 'evt-auto-anchored',
          source: SessionRouteSource.autoFailover,
          previousProviderInstanceId: 'provider-1',
          providerInstanceId: 'provider-2',
          model: 'gpt-4o',
          reason: 'rate_limit',
          requestId: 'req-1',
          anchorMessageId: 'm-final-1',
          createdAt: at.add(const Duration(seconds: 2)),
        ),
      );
      routeTransitions.insert(
        SessionRouteTransition(
          sessionId: sessionId,
          routeRevision: 3,
          eventId: 'evt-auto-tail',
          source: SessionRouteSource.autoFailover,
          previousProviderInstanceId: 'provider-2',
          providerInstanceId: 'provider-1',
          model: 'gpt-4o',
          reason: 'timeout',
          requestId: null,
          createdAt: at.add(const Duration(seconds: 3)),
        ),
      );
      routeTransitions.insert(
        SessionRouteTransition(
          sessionId: sessionId,
          routeRevision: 4,
          eventId: 'evt-manual',
          source: SessionRouteSource.user,
          previousProviderInstanceId: 'provider-1',
          providerInstanceId: 'provider-2',
          model: 'gpt-4o',
          reason: null,
          requestId: null,
          createdAt: at.add(const Duration(seconds: 4)),
        ),
      );

      final history = await commandPayload(
        CanonicalEventTypes.getSessionHistory,
        sessionId,
      );
      final historyRows = (history['messages'] as List)
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();
      expect(
        historyRows
            .where(
              (row) => row['type'].toString().startsWith('context_compaction.'),
            )
            .length,
        1,
      );
      expect(
        historyRows
            .where((row) => row['type'] == CanonicalEventTypes.sessionForked)
            .length,
        1,
      );
      expect(
        historyRows
            .where((row) => row['type'] == 'session_route_transition')
            .length,
        2,
      );

      final status = await commandPayload(
        CanonicalEventTypes.getSessionStatus,
        sessionId,
      );

      expect(status['summary'], _summarizeRows(historyRows));
      expect(status['message_count'], historyRows.length);
      expect(status['message_count'], 7);
    },
  );

  test(
    'status excludes invisible compaction and manual route rows like history',
    () async {
      const sessionId = 'session-invisible-synthetic';
      seedSession(sessionId);
      final messageIdRows = [
        Message(
          role: MessageRole.user,
          content: 'row 1',
          metadata: {'message_id': 'invisible-user-1', 'turn_id': 't-1'},
        ),
        Message(
          role: MessageRole.user,
          content: 'row 2',
          metadata: {'message_id': 'invisible-user-2', 'turn_id': 't-2'},
        ),
        Message(
          role: MessageRole.user,
          content: 'row 3',
          metadata: {'message_id': 'invisible-user-3', 'turn_id': 't-3'},
        ),
      ];
      sessions.replaceMessages(sessionId, messageIdRows);
      final rowIds = manager
          .getPersistedMessages(sessionId)
          .map((entry) => entry.rowId)
          .toList();
      final claim = boundaries.tryClaim(
        compactionId: 'cmp-invisible',
        sessionId: sessionId,
        trigger: CompactionTrigger.manual,
        sourceRange: CompactionMessageRange(
          start: CompactionMessageIdentity(rowIds[0]),
          end: CompactionMessageIdentity(rowIds[0]),
        ),
        retainedTailRange: CompactionMessageRange(
          start: CompactionMessageIdentity(rowIds[1]),
          end: CompactionMessageIdentity(rowIds[2]),
        ),
        routeSignature: _route(),
        startedAt: DateTime.utc(2026, 12, 17, 14),
      );
      expect(claim.record, isNotNull);
      routeTransitions.insert(
        SessionRouteTransition(
          sessionId: sessionId,
          routeRevision: 2,
          eventId: 'evt-manual-visible-check',
          source: SessionRouteSource.user,
          previousProviderInstanceId: 'provider-1',
          providerInstanceId: 'provider-2',
          model: 'gpt-4o',
          reason: null,
          requestId: null,
          anchorMessageId: 'invisible-user-1',
          createdAt: DateTime.utc(2026, 12, 17, 14, 1),
        ),
      );
      // Remove the compaction's retained-tail endpoint so its anchor falls
      // outside the active row range; history skips the lifecycle row.
      sessions.replaceMessages(sessionId, messageIdRows.sublist(0, 2));

      final history = await commandPayload(
        CanonicalEventTypes.getSessionHistory,
        sessionId,
      );
      final historyRows = (history['messages'] as List)
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();
      expect(historyRows, hasLength(2));

      final status = await commandPayload(
        CanonicalEventTypes.getSessionStatus,
        sessionId,
      );

      expect(status['compaction'], isNull);
      expect(status['summary'], _summarizeRows(historyRows));
      expect(status['message_count'], 2);
    },
  );

  test(
    'whole-session summary mirrors projected history rows for steer, reasoning, thought, tools, and final answers',
    () async {
      const sessionId = 'session-complex';
      seedSession(sessionId);
      sessions.replaceMessages(sessionId, [
        Message(role: MessageRole.user, content: 'turn one'),
        Message(
          role: MessageRole.assistant,
          content: 'ignored tool chatter',
          reasoning: 'reasoning before tools',
          thought: 'thought before tools',
          toolCalls: [
            ToolCall(id: 'call-1', name: 'read_file', arguments: const {}),
          ],
        ),
        Message(
          role: MessageRole.tool,
          toolCallId: 'call-1',
          content: 'tool output',
          metadata: {
            'steer_messages': [
              {
                'text': 'embedded steer',
                'message_id': 'steer-message-1',
                'request_id': 'req-steer',
              },
              {'text': '   '},
            ],
          },
        ),
        Message(
          role: MessageRole.assistant,
          content: 'superseded thought',
          metadata: {'superseded_by_steer': true},
        ),
        Message(role: MessageRole.user, content: 'turn two'),
        Message(
          role: MessageRole.assistant,
          content: 'durable final answer',
          reasoning: 'final reasoning',
          thought: 'final thought',
          metadata: {'terminal_work_item_id': 'wi-final'},
        ),
      ]);

      final history = await commandPayload(
        CanonicalEventTypes.getSessionHistory,
        sessionId,
      );
      final historyRows = (history['messages'] as List)
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();
      final status = await commandPayload(
        CanonicalEventTypes.getSessionStatus,
        sessionId,
      );

      expect(status.containsKey('messages'), isFalse);
      expect(status['summary'], _summarizeRows(historyRows));
      expect(status['summary'], {
        'message_count': 11,
        'user_messages': 3,
        'final_answers': 1,
        'tool_calls': 1,
        'tool_results': 1,
        'reasoning_rows': 2,
        'thought_rows': 3,
      });
      expect(status['message_count'], 11);
    },
  );

  test(
    'the bounded summary classifies a machine-origin result like the decoded history',
    () async {
      const sessionId = 'session-machine-origin';
      seedSession(sessionId);
      sessions.replaceMessages(sessionId, [
        Message(role: MessageRole.user, content: 'turn one'),
        Message(role: MessageRole.assistant, content: 'working on it'),
        Message(
          role: MessageRole.user,
          content: 'Background task task-1 finished.',
          metadata: {
            'message_id': 'background:task-1',
            MessageHistoryIdentity.originKindKey:
                MessageHistoryIdentity.backgroundResultOriginKind,
            'background_task_id': 'task-1',
            'background_task_status': 'done',
          },
        ),
      ]);

      final status = await commandPayload(
        CanonicalEventTypes.getSessionStatus,
        sessionId,
      );
      final decoded = SessionHistorySummary.fromPersistedMessages(
        manager.getPersistedMessages(sessionId),
      );

      expect(status['summary'], decoded.toPayload());
    },
  );

  test(
    'latest compaction matches full history placement for multiple operations',
    () async {
      const sessionId = 'session-compaction';
      seedSession(sessionId);
      sessions.replaceMessages(sessionId, [
        for (var i = 1; i <= 5; i++)
          Message(role: MessageRole.user, content: 'row $i'),
      ]);
      final rows = manager.getPersistedMessages(sessionId);
      expect(rows, hasLength(5));
      final rowIds = rows.map((entry) => entry.rowId).toList();
      final t1 = DateTime.utc(2026, 12, 17, 11);
      final t2 = t1.add(const Duration(minutes: 1));
      final t3 = t2.add(const Duration(minutes: 1));

      final claim1 = boundaries.tryClaim(
        compactionId: 'cmp-1',
        sessionId: sessionId,
        trigger: CompactionTrigger.manual,
        sourceRange: CompactionMessageRange(
          start: CompactionMessageIdentity(rowIds[0]),
          end: CompactionMessageIdentity(rowIds[0]),
        ),
        retainedTailRange: CompactionMessageRange(
          start: CompactionMessageIdentity(rowIds[1]),
          end: CompactionMessageIdentity(rowIds[2]),
        ),
        routeSignature: _route(),
        startedAt: t1,
      );
      expect(claim1.record, isNotNull);
      final sourceRange1 = CompactionMessageRange(
        start: CompactionMessageIdentity(rowIds[0]),
        end: CompactionMessageIdentity(rowIds[0]),
      );
      final tailRange1 = CompactionMessageRange(
        start: CompactionMessageIdentity(rowIds[1]),
        end: CompactionMessageIdentity(rowIds[2]),
      );
      CompactionActivationService(
        boundaries: boundaries,
        projectionRevisions: SessionProjectionRevisionRepository(state),
        changes: CompactionBoundaryChangeNotifier(),
      ).activateCandidate(
        candidate: _candidate(
          id: 'cmp-1',
          sessionId: sessionId,
          revision: claim1.record!.sourceHistoryRevision,
          sourceRange: sourceRange1,
          retainedTailRange: tailRange1,
        ),
        startedAt: t1,
        completedAt: t1.add(const Duration(seconds: 2)),
      );

      final sourceRange2 = CompactionMessageRange(
        start: CompactionMessageIdentity(rowIds[0]),
        end: CompactionMessageIdentity(rowIds[2]),
      );
      final tailRange2 = CompactionMessageRange(
        start: CompactionMessageIdentity(rowIds[3]),
        end: CompactionMessageIdentity(rowIds[4]),
      );
      final claim2 = boundaries.tryClaim(
        compactionId: 'cmp-2',
        sessionId: sessionId,
        trigger: CompactionTrigger.auto,
        sourceRange: sourceRange2,
        retainedTailRange: tailRange2,
        routeSignature: _route(),
        startedAt: t2,
      );
      expect(claim2.record, isNotNull);
      CompactionActivationService(
        boundaries: boundaries,
        projectionRevisions: SessionProjectionRevisionRepository(state),
        changes: CompactionBoundaryChangeNotifier(),
      ).activateCandidate(
        candidate: _candidate(
          id: 'cmp-2',
          sessionId: sessionId,
          revision: claim2.record!.sourceHistoryRevision,
          sourceRange: sourceRange2,
          retainedTailRange: tailRange2,
          trigger: CompactionTrigger.auto,
        ),
        startedAt: t2,
        completedAt: t2.add(const Duration(seconds: 2)),
      );

      // Started later than cmp-2 but anchored earlier in history; full-history
      // placement puts cmp-2 last, so status must select cmp-2.
      final claim3 = boundaries.tryClaim(
        compactionId: 'cmp-3',
        sessionId: sessionId,
        trigger: CompactionTrigger.manual,
        sourceRange: CompactionMessageRange(
          start: CompactionMessageIdentity(rowIds[0]),
          end: CompactionMessageIdentity(rowIds[1]),
        ),
        retainedTailRange: CompactionMessageRange(
          start: CompactionMessageIdentity(rowIds[2]),
          end: CompactionMessageIdentity(rowIds[3]),
        ),
        routeSignature: _route(),
        startedAt: t3,
      );
      expect(claim3.record, isNotNull);

      final history = await commandPayload(
        CanonicalEventTypes.getSessionHistory,
        sessionId,
      );
      final historyRows = (history['messages'] as List)
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();
      final latestRow = historyRows.reversed.firstWhere(
        (row) => row['type'].toString().startsWith('context_compaction.'),
      );
      final status = await commandPayload(
        CanonicalEventTypes.getSessionStatus,
        sessionId,
      );

      expect(status['compaction'], {
        'compaction_id': latestRow['compaction_id'],
        'status': latestRow['status'],
        'trigger': latestRow['trigger'],
      });
      expect(status['compaction'], {
        'compaction_id': 'cmp-2',
        'status': 'completed',
        'trigger': 'auto',
      });
      expect(status['summary'], _summarizeRows(historyRows));
      expect(status['message_count'], historyRows.length);
    },
  );

  test(
    'status preserves pending request, in-flight snapshot, execution snapshot, and durable notice',
    () async {
      const sessionId = 'session-runtime';
      final now = DateTime.utc(2026, 12, 17, 12);
      seedSession(sessionId, now: now);
      manager.saveSuspendedCheckpoint(
        SuspendedCheckpoint(
          checkpointId: 'chk-1',
          sessionId: sessionId,
          requestId: 'ask-1',
          toolCallId: 'tool-1',
          toolName: 'system_ask_user',
          status: 'awaiting_permission',
          toolArguments: const {},
          permissionPayload: const {
            'request_id': 'ask-1',
            'tool_name': 'system_ask_user',
            'session_id': sessionId,
            'questions': [
              {'question': 'Continue?', 'options': ['yes', 'no']},
            ],
          },
          createdAt: now,
          updatedAt: now,
        ),
      );
      persisted.executionState.enqueueWorkItem(
        workItemId: 'wi-1',
        sessionId: sessionId,
        requestId: 'req-turn',
        providerInstanceId: 'provider-1',
        modelId: 'gpt-4o',
        state: SessionWorkState.waiting,
      );
      persisted.upsertNotice(
        sessionId: sessionId,
        requestId: 'req-turn',
        runId: 'run-1',
        status: 'waiting',
        reason: 'upstreamRateLimit',
        severity: 'warning',
        title: 'Rate limit reached',
        message: 'Retrying automatically.',
        providerInstanceId: 'provider-1',
        providerDisplayName: 'Provider',
        retryAfterMs: 30000,
        resumeAt: now.add(const Duration(seconds: 30)).toIso8601String(),
        retryAttempt: 1,
        retryBudget: 3,
        actions: const ['stop', 'changeProvider'],
      );
      manager.saveInFlightSnapshot(sessionId, {
        'type': 'assistant',
        'content': 'partial response',
        'run_id': 'run-1',
      });

      final status = await commandPayload(
        CanonicalEventTypes.getSessionStatus,
        sessionId,
      );

      expect(status['pending_permission_request'], isA<Map>());
      final pending = Map<String, dynamic>.from(
        status['pending_permission_request'] as Map,
      );
      expect(pending['request_id'], 'ask-1');
      expect(pending['tool_name'], 'system_ask_user');
      expect(status['in_flight'], isA<Map>());
      expect((status['in_flight'] as Map)['run_id'], 'run-1');
      expect(status['execution_snapshot'], isA<Map>());
      expect((status['execution_snapshot'] as Map)['state'], 'waiting');
      expect(status['runtime_notice'], isA<Map>());
      final notice = Map<String, dynamic>.from(status['runtime_notice'] as Map);
      expect(notice['status'], 'waiting');
      expect(notice['reason'], 'upstream_rate_limit');
      expect(notice['retry_attempt'], 1);
      expect(notice['retry_budget'], 3);
      expect(status.containsKey('messages'), isFalse);
    },
  );

  test('unknown session omits identity and returns bounded empty projection', () async {
    final status = await commandPayload(
      CanonicalEventTypes.getSessionStatus,
      'missing-session',
    );

    expect(status['session_id'], 'missing-session');
    expect(status.containsKey('title'), isFalse);
    expect(status.containsKey('created_at'), isFalse);
    expect(status.containsKey('messages'), isFalse);
    expect(status['message_count'], 0);
    expect(status['summary'], {
      'message_count': 0,
      'user_messages': 0,
      'final_answers': 0,
      'tool_calls': 0,
      'tool_results': 0,
      'reasoning_rows': 0,
      'thought_rows': 0,
    });
  });

  test(
    'plain status omits enrichment while explicit persisted context marks the metadata source',
    () async {
      const sessionId = 'session-persisted-context';
      seedSession(sessionId);
      manager.saveSessionMetadata(sessionId, const {
        'context_usage': {
          'input_tokens': 120,
          'context_window_tokens': 1000,
        },
      });

      final plain = await commandPayload(
        CanonicalEventTypes.getSessionStatus,
        sessionId,
      );
      expect((plain['context_usage'] as Map)['input_tokens'], 120);
      expect(plain.containsKey('context_usage_source'), isFalse);
      expect(plain.containsKey('provider_usage'), isFalse);

      final enriched = await commandPayload(
        CanonicalEventTypes.getSessionStatus,
        sessionId,
        extra: const {'include_persisted_context': true},
      );
      expect((enriched['context_usage'] as Map)['input_tokens'], 120);
      expect(enriched['context_usage_source'], 'persisted_metadata');
      expect(enriched.containsKey('provider_usage'), isFalse);

      const withoutMetadata = 'session-no-context';
      seedSession(withoutMetadata);
      final omitted = await commandPayload(
        CanonicalEventTypes.getSessionStatus,
        withoutMetadata,
        extra: const {'include_persisted_context': true},
      );
      expect(omitted.containsKey('context_usage'), isFalse);
      expect(omitted.containsKey('context_usage_source'), isFalse);
    },
  );

  test('missing session_id returns typed invalid request error', () async {
    final emitted = <Map<String, dynamic>>[];
    final handled = await bridge.handleCommand({
      'command': CanonicalEventTypes.getSessionStatus,
      'request_id': 'req-missing',
      'payload': const {},
    }, (envelope) async {
      emitted.add(envelope);
    });

    expect(handled, isTrue);
    expect(emitted, hasLength(1));
    expect(emitted.single['event'], 'error');
    expect((emitted.single['payload'] as Map)['code'], 'invalid_request');
  });
}
