import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/engine/compaction/compaction.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/models/compaction_operation_codec.dart';
import 'package:sanad_agent/evolution/models/compaction_operation_record.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:test/test.dart';

RouteSignature _route() {
  return const RouteSignature(
    providerInstanceId: 'provider-1',
    templateId: 'openai',
    protocol: 'openai_compatible',
    normalizedBaseUrl: 'https://api.example.com/v1',
    modelId: 'gpt-4o',
    configRevision: 1,
    credentialRevision: 1,
  );
}

CompactionCandidate _candidate() {
  const summary = CompactionInternalSummary(
    currentGoal: 'Ship compaction',
    remainingWork: 'Persist boundary',
  );
  return CompactionCandidate(
    compactionId: 'cmp-1',
    sessionId: 'session-1',
    trigger: CompactionTrigger.auto,
    sourceRevision: const CompactionHistoryRevision(4),
    sourceRange: CompactionMessageRange(
      start: const CompactionMessageIdentity(1),
      end: const CompactionMessageIdentity(3),
    ),
    retainedTailRange: CompactionMessageRange(
      start: const CompactionMessageIdentity(4),
      end: const CompactionMessageIdentity(6),
    ),
    internalSummary: summary,
    continuityResult: CompactionContinuityResult.fromSummary(summary),
    metrics: CompactionMetrics(
      contextWindowTokens: 128_000,
      estimatedRequestTokensBefore: 100_000,
      estimatedRequestTokensAfter: 30_000,
      retainedTailTokens: 8_000,
    ),
    routeSignature: _route(),
  );
}

void main() {
  group('CompactionOperationRecord', () {
    test('started row forbids terminal fields', () {
      final started = CompactionOperationRecord(
        compactionId: 'cmp-1',
        sessionId: 'session-1',
        trigger: CompactionTrigger.manual,
        status: CompactionStatus.started,
        sourceHistoryRevision: const CompactionHistoryRevision(2),
        sourceRange: CompactionMessageRange(
          start: const CompactionMessageIdentity(1),
          end: const CompactionMessageIdentity(2),
        ),
        retainedTailRange: CompactionMessageRange(
          start: const CompactionMessageIdentity(3),
          end: const CompactionMessageIdentity(4),
        ),
        routeSignature: _route(),
        startedAt: DateTime.utc(2026, 8, 29),
      );

      expect(started.isTerminal, isFalse);
      expect(started.isAuthoritativeProjection, isFalse);
    });

    test('fromCandidate builds completed authoritative row', () {
      final completed = CompactionOperationRecord.fromCandidate(
        candidate: _candidate(),
        startedAt: DateTime.utc(2026, 8, 29, 1),
        completedAt: DateTime.utc(2026, 8, 29, 2),
      );

      expect(completed.isAuthoritativeProjection, isTrue);
      expect(completed.sourceHistoryRevision.value, 4);
    });
  });

  group('CompactionOperationCodec', () {
    test('reads a cancelled row with no summary, metrics or reason', () {
      final state = AgentStateDatabase.inMemory();
      addTearDown(state.dispose);
      final sessions = SessionDB.fromState(state);
      addTearDown(sessions.dispose);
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
      state.db.execute('''
        INSERT INTO session_compaction_operations (
          compaction_id, session_id, trigger, status,
          source_history_revision, source_start_message_id,
          source_end_message_id, tail_start_message_id, tail_end_message_id,
          provider_instance_id, model_id, template_id, protocol,
          normalized_base_url, config_revision, credential_revision,
          started_at, completed_at
        ) VALUES (
          'cmp-cancelled', 'session-1', 'manual', 'cancelled',
          1, 1, 2, 3, 4, 'provider-1', 'gpt-4o', 'openai',
          'openai_compatible', 'https://api.example.com/v1', 1, 1,
          '2026-08-29T01:00:00.000Z', '2026-08-29T01:05:00.000Z'
        )
      ''');

      final record = CompactionOperationCodec.fromRow(
        state.db.select(
          "SELECT * FROM session_compaction_operations WHERE compaction_id = 'cmp-cancelled'",
        ),
      );

      expect(record.status, CompactionStatus.cancelled);
      expect(record.isTerminal, isTrue);
      expect(record.isAuthoritativeProjection, isFalse);
      expect(record.internalSummary, isNull);
      expect(record.metrics, isNull);
      expect(record.failureReason, isNull);
      expect(record.completedAt, isNotNull);
    });
  });

  group('CompactionBoundaryValidity', () {
    test('rejects boundary when message rows were removed', () {
      final boundary = CompactionOperationRecord.fromCandidate(
        candidate: _candidate(),
        startedAt: DateTime.utc(2026, 8, 29),
        completedAt: DateTime.utc(2026, 8, 29, 1),
      );

      expect(
        CompactionBoundaryValidity.isProjectionEligible(
          boundary: boundary,
          existingMessageRowIds: {2, 3, 4, 5, 6},
          currentRevision: const SessionHistoryRevision(4),
        ),
        isFalse,
      );
    });

    test('accepts boundary when ranges and revision remain valid', () {
      final boundary = CompactionOperationRecord.fromCandidate(
        candidate: _candidate(),
        startedAt: DateTime.utc(2026, 8, 29),
        completedAt: DateTime.utc(2026, 8, 29, 1),
      );

      expect(
        CompactionBoundaryValidity.isProjectionEligible(
          boundary: boundary,
          existingMessageRowIds: {1, 2, 3, 4, 5, 6},
          currentRevision: const SessionHistoryRevision(5),
        ),
        isTrue,
      );
    });

    test('accepts numeric gaps when both durable range endpoints exist', () {
      final boundary = CompactionOperationRecord.fromCandidate(
        candidate: _candidate(),
        startedAt: DateTime.utc(2026, 8, 29),
        completedAt: DateTime.utc(2026, 8, 29, 1),
      );

      expect(
        CompactionBoundaryValidity.isProjectionEligible(
          boundary: boundary,
          existingMessageRowIds: {1, 3, 4, 6},
          currentRevision: const SessionHistoryRevision(5),
        ),
        isTrue,
      );
    });

    test('accepts a rewritten retained-tail suffix when start survives', () {
      final boundary = CompactionOperationRecord.fromCandidate(
        candidate: _candidate(),
        startedAt: DateTime.utc(2026, 8, 29),
        completedAt: DateTime.utc(2026, 8, 29, 1),
      );

      expect(
        CompactionBoundaryValidity.isProjectionEligible(
          boundary: boundary,
          existingMessageRowIds: {1, 3, 4, 7, 8},
          currentRevision: const SessionHistoryRevision(5),
        ),
        isTrue,
      );
    });

    test('missing source end marks boundary ineligible with source_end_missing reason', () {
      // _candidate() has sourceRange: 1..3, sourceRevision: 4.
      final boundary = CompactionOperationRecord.fromCandidate(
        candidate: _candidate(),
        startedAt: DateTime.utc(2026, 8, 29),
        completedAt: DateTime.utc(2026, 8, 29, 1),
      );

      // Source start 1 exists, source end 3 is missing.
      expect(
        CompactionBoundaryValidity.ineligibilityReason(
          boundary: boundary,
          existingMessageRowIds: {1, 4, 5, 6},
          currentRevision: const SessionHistoryRevision(5),
        ),
        'source_end_missing',
      );
      expect(
        CompactionBoundaryValidity.isProjectionEligible(
          boundary: boundary,
          existingMessageRowIds: {1, 4, 5, 6},
          currentRevision: const SessionHistoryRevision(5),
        ),
        isFalse,
      );
    });

    test('detects impossible row ordering as ineligible', () {
      final boundary = CompactionOperationRecord.fromCandidate(
        candidate: _candidate(),
        startedAt: DateTime.utc(2026, 8, 29),
        completedAt: DateTime.utc(2026, 8, 29, 1),
      );

      // Missing source start with present source end is impossible under prefix deletion.
      expect(
        CompactionBoundaryValidity.ineligibilityReason(
          boundary: boundary,
          existingMessageRowIds: {3, 4, 5, 6},
          currentRevision: const SessionHistoryRevision(5),
        ),
        'impossible_ordering_source_start_missing',
      );

      // Missing tail start with present tail end is impossible under prefix deletion.
      expect(
        CompactionBoundaryValidity.ineligibilityReason(
          boundary: boundary,
          existingMessageRowIds: {1, 2, 3, 6},
          currentRevision: const SessionHistoryRevision(5),
        ),
        'impossible_ordering_tail_start_missing',
      );
    });

    test('identifies missing ranges and future revision ineligibility', () {
      final boundary = CompactionOperationRecord.fromCandidate(
        candidate: _candidate(),
        startedAt: DateTime.utc(2026, 8, 29),
        completedAt: DateTime.utc(2026, 8, 29, 1),
      );

      // Both source endpoints missing.
      expect(
        CompactionBoundaryValidity.ineligibilityReason(
          boundary: boundary,
          existingMessageRowIds: {4, 5, 6},
          currentRevision: const SessionHistoryRevision(5),
        ),
        'source_range_missing',
      );

      // Tail start missing.
      expect(
        CompactionBoundaryValidity.ineligibilityReason(
          boundary: boundary,
          existingMessageRowIds: {1, 2, 3},
          currentRevision: const SessionHistoryRevision(5),
        ),
        'tail_start_missing',
      );

      // Future history revision.
      expect(
        CompactionBoundaryValidity.ineligibilityReason(
          boundary: boundary,
          existingMessageRowIds: {1, 2, 3, 4, 5, 6},
          currentRevision: const SessionHistoryRevision(3),
        ),
        'history_revision_future',
      );
    });
  });
}
