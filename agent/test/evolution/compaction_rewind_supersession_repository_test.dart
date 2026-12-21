import 'dart:convert';

import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/compaction/compaction.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/compaction_boundary_repository.dart';
import 'package:sanad_agent/evolution/db/compaction_rewind_supersession_repository.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/db/session_history_revision_repository.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:test/test.dart';
import '../support/isolated_sanad_test_home.dart';

void main() {
  useIsolatedSanadStateRoot();
  late AgentStateDatabase state;
  late CompactionBoundaryRepository boundaries;
  late CompactionRewindSupersessionRepository supersession;

  setUp(() {
    state = AgentStateDatabase.inMemory();
    boundaries = CompactionBoundaryRepository(
      state,
      SessionHistoryRevisionRepository(state),
    );
    supersession = CompactionRewindSupersessionRepository(state);
    final sessions = SessionDB.fromState(state);
    final now = DateTime.utc(2026, 8, 29);
    sessions.saveSession(
      SessionState(
        sessionId: 'session-1',
        model: 'gpt-4o',
        createdAt: now,
        updatedAt: now,
        lastUserMessageAt: now,
      ),
    );
    sessions.replaceMessages('session-1', [
      Message(role: MessageRole.user, content: 'one'),
      Message(role: MessageRole.user, content: 'two'),
      Message(role: MessageRole.assistant, content: 'three'),
      Message(role: MessageRole.user, content: 'four'),
    ]);
  });

  tearDown(() => state.dispose());

  test(
    'superseding terminal compactions retains diagnostics and hides active reads',
    () {
      _insertCompaction(
        state,
        id: 'cmp-before',
        status: 'completed',
        tailEnd: 3,
        summary: 'before',
      );
      _insertCompaction(
        state,
        id: 'cmp-completed',
        status: 'completed',
        tailEnd: 4,
        summary: 'completed',
      );
      _insertCompaction(
        state,
        id: 'cmp-failed',
        status: 'failed',
        tailEnd: 4,
        failureReason: CompactionFailureReason.summarizationFailed.wireValue,
        failureDetailJson: '{"stage":"summarizer","cause":"provider_error"}',
      );
      _insertCompaction(
        state,
        id: 'cmp-started',
        status: 'started',
        tailEnd: 4,
      );

      expect(
        supersession.markTerminalSupersededAtOrAfterMessageRow(
          sessionId: 'session-1',
          targetRowId: 4,
          supersededByTurnId: 'turn-replacement',
        ),
        2,
      );
      expect(
        supersession.markTerminalSupersededAtOrAfterMessageRow(
          sessionId: 'session-1',
          targetRowId: 4,
          supersededByTurnId: 'turn-later',
        ),
        0,
      );

      final completed = boundaries.findById('cmp-completed');
      expect(completed, isNotNull);
      expect(completed!.status, CompactionStatus.completed);
      expect(completed.supersededByTurnId, 'turn-replacement');
      expect(completed.internalSummary?.currentGoal, 'completed');
      final failed = boundaries.findById('cmp-failed');
      expect(failed?.status, CompactionStatus.failed);
      expect(
        failed?.failureReason,
        CompactionFailureReason.summarizationFailed,
      );
      expect(failed?.failureStage, 'summarizer');
      expect(failed?.supersededByTurnId, 'turn-replacement');
      final started = boundaries.findById('cmp-started');
      expect(started?.status, CompactionStatus.started);
      expect(started?.supersededByTurnId, isNull);
      final before = boundaries.findById('cmp-before');
      expect(before?.status, CompactionStatus.completed);
      expect(before?.supersededByTurnId, isNull);

      expect(
        boundaries
            .listCompletedForSession('session-1')
            .map((entry) => entry.compactionId),
        ['cmp-before'],
      );
      expect(
        boundaries.findLatestCompletedForSession('session-1')?.compactionId,
        'cmp-before',
      );
      expect(
        boundaries
            .listLifecycleForSession('session-1')
            .map((entry) => entry.compactionId),
        ['cmp-before', 'cmp-started'],
      );
    },
  );
}

void _insertCompaction(
  AgentStateDatabase state, {
  required String id,
  required String status,
  required int tailEnd,
  String? summary,
  String? failureReason,
  String? failureDetailJson,
}) {
  final completed = status == 'completed';
  final failed = status == 'failed';
  state.db.execute(
    '''
    INSERT INTO session_compaction_operations (
      compaction_id, session_id, trigger, status, source_history_revision,
      source_start_message_id, source_end_message_id,
      tail_start_message_id, tail_end_message_id,
      provider_instance_id, model_id, template_id, protocol,
      normalized_base_url, config_revision, credential_revision,
      context_window_tokens, effective_input_budget_tokens,
      auto_threshold_tokens, estimated_request_tokens_before,
      estimated_request_tokens_after, before_measurement_kind,
      retained_tail_tokens, duration_ms, internal_summary_json,
      failure_reason, failure_detail_json, started_at, completed_at
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    ''',
    [
      id,
      'session-1',
      'manual',
      status,
      0,
      1,
      2,
      3,
      tailEnd,
      'provider',
      'model',
      'template',
      'test',
      'https://example.invalid',
      1,
      1,
      if (completed) 1000 else null,
      if (completed) 900 else null,
      if (completed) 800 else null,
      if (completed) 700 else null,
      if (completed) 200 else null,
      'estimated',
      if (completed) 100 else null,
      if (completed) 10 else null,
      if (completed) jsonEncode({'currentGoal': summary}) else null,
      if (failed) failureReason else null,
      if (failed) failureDetailJson else null,
      '2026-08-29T00:00:00Z',
      if (completed || failed) '2026-08-29T00:00:01Z' else null,
    ],
  );
}
