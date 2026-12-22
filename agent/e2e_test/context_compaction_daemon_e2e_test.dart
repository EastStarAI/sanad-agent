// Plan 53f F5 — daemon-backed compaction lifecycle and history hydration.
//
// Run with `--concurrency=1` because each case binds a local gateway port.
@Tags(<String>['e2e', 'plan-53'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/models/llm_finish_reason.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/core/models/user_attachment.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/engine/adapters/e2e_fixture_adapter.dart';
import 'package:sanad_agent/engine/compaction/compaction.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/compaction_boundary_repository.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/db/session_history_revision_repository.dart';
import 'package:sanad_agent/evolution/models/compaction_operation_record.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:test/test.dart';

import 'support/local_gateway_test_support.dart';
import '../test/support/isolated_sanad_test_home.dart';
import '../tool/scripted_provider.dart';

const _template = 'openai';
const _authMethod = 'api_key';
const _protocol = 'openai_compatible';

/// Minimal but real PNG header fixture (magic + IHDR) used to seed a
/// structured tool result through the real daemon without binary assets.
const _structuredPngBytes = [
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
];

void main() {
  // In-process seeding and inspection open the temporary state roots the
  // spawned daemons use; declare that isolation for the G0 test guard.
  useIsolatedSanadStateRoot();
  test(
    'F.53.1 manual compact emits lifecycle and history row over real daemon',
    () async {
      final h = await _CompactionHarness.create();
      try {
        final sessionId = 'plan53-compact-${_unique()}';
        await h.seedSession(
          sessionId: sessionId,
          providerInstanceId: h.providerInstanceId,
        );

        final client = await h.startDaemon();
        try {
          final requestId = 'compact-req-${_unique()}';
          final execution = await client.executeCompact(
            sessionId: sessionId,
            requestId: requestId,
            timeout: const Duration(seconds: 30),
          );
          expect(execution.result['compaction_id'], isNotEmpty);
          expect(execution.lifecycle, ['started', 'completed']);

          final history = await client.loadSessionHistory(
            sessionId: sessionId,
            requestId: 'history-${_unique()}',
            timeout: const Duration(seconds: 30),
          );
          final compactionRows = _compactionRows(history);
          expect(compactionRows, hasLength(1));
          expect(
            compactionRows.first['compaction_id'],
            execution.result['compaction_id'],
          );
          expect(compactionRows.first['trigger'], 'manual');
          expect(compactionRows.first['status'], 'completed');
          expect(
            compactionRows.first.containsKey('internal_summary_json'),
            isFalse,
          );
        } finally {
          await client.close();
        }
      } finally {
        await h.dispose();
      }
    },
  );

  test(
    'F.53.2 completed compaction boundary survives daemon restart hydration',
    () async {
      final h = await _CompactionHarness.create();
      try {
        final sessionId = 'plan53-restart-${_unique()}';
        await h.seedSession(
          sessionId: sessionId,
          providerInstanceId: h.providerInstanceId,
        );

        final client1 = await h.startDaemon();
        String compactionId;
        try {
          final execution = await client1.executeCompact(
            sessionId: sessionId,
            requestId: 'compact-restart-${_unique()}',
            timeout: const Duration(seconds: 30),
          );
          expect(execution.lifecycle, ['started', 'completed']);
          compactionId = execution.result['compaction_id'] as String;
        } finally {
          await client1.close();
        }

        await h.killDaemon();
        await h.appendPostCompactionResponse(sessionId);

        final client2 = await h.startDaemon();
        try {
          final history = await client2.loadSessionHistory(
            sessionId: sessionId,
            requestId: 'history-restart-${_unique()}',
            timeout: const Duration(seconds: 30),
          );
          final compactionRows = _compactionRows(history);
          expect(compactionRows, hasLength(1));
          expect(compactionRows.first['compaction_id'], compactionId);
          expect(compactionRows.first['status'], 'completed');
          expect(
            compactionRows.first['event_id'],
            'context_compaction:$compactionId:completed',
          );
          final messages = history['messages'] as List;
          final compactionIndex = messages.indexWhere(
            (row) => row is Map && row['compaction_id'] == compactionId,
          );
          final responseIndex = messages.indexWhere(
            (row) =>
                row is Map &&
                row['content'] == 'response produced after compaction',
          );
          expect(compactionIndex, lessThan(responseIndex));
        } finally {
          await client2.close();
        }
      } finally {
        await h.dispose();
      }
    },
  );

  test(
    'F.53.3 fork materializes completed compaction through the real daemon',
    () async {
      final h = await _CompactionHarness.create();
      try {
        final sessionId = 'plan53-fork-${_unique()}';
        await h.seedSession(
          sessionId: sessionId,
          providerInstanceId: h.providerInstanceId,
        );

        final firstClient = await h.startDaemon();
        late String sourceCompactionId;
        try {
          final execution = await firstClient.executeCompact(
            sessionId: sessionId,
            requestId: 'compact-fork-${_unique()}',
            timeout: const Duration(seconds: 30),
          );
          expect(execution.lifecycle, ['started', 'completed']);
          sourceCompactionId = execution.result['compaction_id'] as String;
        } finally {
          await firstClient.close();
        }
        await h.killDaemon();
        await h.appendPostCompactionResponse(sessionId);

        final secondClient = await h.startDaemon();
        try {
          final sourceHistory = await secondClient.loadSessionHistory(
            sessionId: sessionId,
            requestId: 'history-before-fork-${_unique()}',
            timeout: const Duration(seconds: 30),
          );
          final target = (sourceHistory['messages'] as List)
              .whereType<Map>()
              .map(Map<String, dynamic>.from)
              .singleWhere(
                (row) => row['content'] == 'response produced after compaction',
              );
          final forkResult = await secondClient.executeFork(
            sessionId: sessionId,
            requestId: 'fork-${_unique()}',
            targetMessageId: target['message_id'] as String,
            targetTurnId: target['turn_id'] as String,
            timeout: const Duration(seconds: 30),
          );
          expect(forkResult['outcome'], 'accepted');
          final child = Map<String, dynamic>.from(forkResult['child'] as Map);
          final childSessionId = child['session_id'] as String;

          final childHistory = await secondClient.loadSessionHistory(
            sessionId: childSessionId,
            requestId: 'history-child-${_unique()}',
            timeout: const Duration(seconds: 30),
          );
          final childCompactions = _compactionRows(childHistory);
          expect(childCompactions, hasLength(1));
          expect(
            childCompactions.single['compaction_id'],
            isNot(sourceCompactionId),
          );
          final messages = childHistory['messages'] as List;
          final compactionIndex = messages.indexWhere(
            (row) => row is Map && row['compaction_id'] != null,
          );
          final finalIndex = messages.indexWhere(
            (row) =>
                row is Map &&
                row['content'] == 'response produced after compaction',
          );
          expect(compactionIndex, lessThan(finalIndex));
        } finally {
          await secondClient.close();
        }
      } finally {
        await h.dispose();
      }
    },
  );

  test(
    'F.53.4 auto compaction preserves one follow-up through the daemon',
    () async {
      final h = await _CompactionHarness.create();
      try {
        final sessionId = 'plan53-auto-queue-${_unique()}';
        await h.seedSession(
          sessionId: sessionId,
          providerInstanceId: h.providerInstanceId,
        );

        final client = await h.startDaemon();
        try {
          final execution = await client.executeAutoWithQueuedFollowUp(
            sessionId: sessionId,
            firstRequestId: 'auto-first-${_unique()}',
            queuedRequestId: 'auto-queued-${_unique()}',
            timeout: const Duration(seconds: 30),
          );
          expect(execution.compactionIds, hasLength(1));
          expect(execution.lifecycle, ['started', 'completed']);
          expect(execution.finalAnswers, 2);
          // Provider-backed compaction can complete before the follow-up
          // frame is admitted; either way the follow-up executes exactly once.
          expect(execution.queuedClassifications, lessThanOrEqualTo(1));

          final history = await client.loadSessionHistory(
            sessionId: sessionId,
            requestId: 'history-auto-${_unique()}',
            timeout: const Duration(seconds: 30),
          );
          expect(_compactionRows(history), hasLength(1));
          final messages = history['messages'] as List;
          expect(
            messages.where(
              (row) =>
                  row is Map && row['content'] == 'queued during compaction',
            ),
            hasLength(1),
          );
          expect(
            messages.where(
              (row) => row is Map && row['content'] == 'e2e-success',
            ),
            hasLength(2),
          );
        } finally {
          await client.close();
        }
      } finally {
        await h.dispose();
      }
    },
  );

  test(
    'F.53.5 structured tool-result compaction completes through the real daemon',
    () async {
      final h = await _CompactionHarness.create();
      try {
        final sessionId = 'plan53-structured-${_unique()}';
        await h.seedSession(
          sessionId: sessionId,
          providerInstanceId: h.providerInstanceId,
          withStructuredToolResult: true,
        );

        final client = await h.startDaemon();
        try {
          final execution = await client.executeCompact(
            sessionId: sessionId,
            requestId: 'compact-structured-${_unique()}',
            timeout: const Duration(seconds: 30),
          );

          expect(execution.result['compaction_id'], isNotEmpty);
          expect(execution.lifecycle, ['started', 'completed']);
        } finally {
          await client.close();
        }

        // The canonical structured record stays byte-equivalent after the
        // engine prunes a derived summarizer copy.
        final stateDb = AgentStateDatabase.atPath(h.sanadStateHome.path);
        try {
          final sessions = SessionDB.fromState(stateDb);
          final toolMessage = sessions
              .getMessages(sessionId)
              .firstWhere(
                (message) => message.toolCallId == 'e2e-structured-tool-call',
              );
          final toolResult = toolMessage.toolResult;
          expect(toolResult, isNotNull);
          expect(toolResult!.blocks.whereType<ToolImageBlock>(), hasLength(1));
          expect(
            toolResult.blocks.whereType<ToolImageBlock>().single.dataBase64,
            base64Encode(_structuredPngBytes),
          );
          expect(
            toolResult.blocks.whereType<ToolTextBlock>().single.text,
            'structured payload ${'y' * 1500}',
          );
          expect(toolMessage.content, toolResult.displayText);
        } finally {
          stateDb.dispose();
        }
      } finally {
        await h.dispose();
      }
    },
  );

  test(
    'F.53.6 persisted unsupported thinking choice compacts with the provider default and keeps the stored choice',
    () async {
      // A persisted session thinking preference that the active route does
      // not offer is a carried-over preference: the daemon admits the work
      // with the provider default and records a route-scoped correction
      // instead of rejecting it (docs/technical/provider_protocol.md, thinking
      // admission). The pre-claim rejection path for genuinely invalid
      // selections stays covered by compaction_failure_containment_test.dart.
      final h = await _CompactionHarness.create();
      try {
        final sessionId = 'plan53-thinking-${_unique()}';
        final siblingId = 'plan53-thinking-sibling-${_unique()}';
        await h.seedSession(
          sessionId: sessionId,
          providerInstanceId: h.providerInstanceId,
          thinkingMode: 'high',
        );
        await h.seedSession(
          sessionId: siblingId,
          providerInstanceId: h.providerInstanceId,
        );
        await h.enableThinkingUnsupportedFixture();

        final client = await h.startDaemon();
        try {
          final result = await client.sendCompact(
            sessionId: sessionId,
            requestId: 'compact-thinking-${_unique()}',
            timeout: const Duration(seconds: 30),
          );
          expect(
            result['outcome'],
            'accepted',
            reason:
                'carried unsupported thinking must not reject compaction: '
                '${result['failure_cause'] ?? result}',
          );

          // The daemon stays responsive on the same session.
          final history = await client.loadSessionHistory(
            sessionId: sessionId,
            requestId: 'history-thinking-${_unique()}',
            timeout: const Duration(seconds: 30),
          );
          expect((history['messages'] as List), isNotEmpty);

          // A sibling session still compacts successfully.
          final sibling = await client.sendCompact(
            sessionId: siblingId,
            requestId: 'compact-sibling-${_unique()}',
            timeout: const Duration(seconds: 30),
          );
          expect(
            sibling['outcome'],
            'accepted',
            reason:
                'sibling compact failed: '
                '${sibling['failure_reason'] ?? sibling}',
          );
        } finally {
          await client.close();
        }

        expect(await h.daemonStillRunning(), isTrue);
        // The stored user choice is never lowered or cleared by admission.
        expect(await h.storedThinkingMode(sessionId), 'high');
        expect(await h.compactionLifecycleRowCount(sessionId), greaterThan(0));
      } finally {
        await h.dispose();
      }
    },
  );

  test(
    'F.53.7 auto rich-result and attachment compaction completes through the real daemon',
    () async {
      final h = await _CompactionHarness.create();
      try {
        final sessionId = 'plan53-rich-attachment-${_unique()}';
        await h.seedSession(
          sessionId: sessionId,
          providerInstanceId: h.providerInstanceId,
          withStructuredToolResult: true,
          withAttachment: true,
        );

        final client = await h.startDaemon();
        try {
          final execution = await client.executeAuto(
            sessionId: sessionId,
            requestId: 'auto-rich-${_unique()}',
            timeout: const Duration(seconds: 30),
          );
          expect(execution.compactionIds, hasLength(1));
          expect(execution.lifecycle, ['started', 'completed']);

          final history = await client.loadSessionHistory(
            sessionId: sessionId,
            requestId: 'history-rich-${_unique()}',
            timeout: const Duration(seconds: 30),
          );
          final compactionRows = _compactionRows(history);
          expect(compactionRows, hasLength(1));
          expect(
            compactionRows.first['compaction_id'],
            execution.compactionIds.first,
          );
          expect(compactionRows.first['trigger'], 'auto');
          expect(compactionRows.first['status'], 'completed');

          final messages = history['messages'] as List;
          final userMsg =
              messages.firstWhere(
                    (row) =>
                        row is Map &&
                        row['attachments'] is List &&
                        (row['attachments'] as List).isNotEmpty,
                  )
                  as Map;
          final attachments = userMsg['attachments'] as List;
          expect(attachments, isNotEmpty);
          expect((attachments.first as Map)['safeName'], 'fixture-sample.png');
        } finally {
          await client.close();
        }

        final stateDb = AgentStateDatabase.atPath(h.sanadStateHome.path);
        try {
          final sessions = SessionDB.fromState(stateDb);
          final toolMessage = sessions
              .getMessages(sessionId)
              .firstWhere(
                (message) => message.toolCallId == 'e2e-structured-tool-call',
              );
          final toolResult = toolMessage.toolResult;
          expect(toolResult, isNotNull);
          expect(toolResult!.blocks.whereType<ToolImageBlock>(), hasLength(1));
          expect(
            toolResult.blocks.whereType<ToolImageBlock>().single.dataBase64,
            base64Encode(_structuredPngBytes),
          );

          final userMessage = sessions
              .getMessages(sessionId)
              .firstWhere((message) => message.attachments.isNotEmpty);
          final attachment = userMessage.attachments.first;
          final payloadFile = File(
            '${h.sanadStateHome.path}/attachments/${attachment.id}/payload',
          );
          expect(payloadFile.existsSync(), isTrue);
          expect(await payloadFile.readAsBytes(), _structuredPngBytes);
        } finally {
          stateDb.dispose();
        }
      } finally {
        await h.dispose();
      }
    },
  );

  test(
    'F.53.8 post-claim async failure from real command preserves stage and cause in history',
    () async {
      final h = await _CompactionHarness.create();
      try {
        await h.enableThinkingSupportedFixture();
        final sessionId = 'plan53-claimed-fail-${_unique()}';
        await h.seedSession(
          sessionId: sessionId,
          providerInstanceId: h.providerInstanceId,
          thinkingMode: 'high',
          initialUserContent:
              'goal: test ${E2eFixtureAdapter.summarizationFailurePrompt}',
          fillerCount: 50,
          fillerLength: 50,
        );

        final client = await h.startDaemon();
        try {
          final requestId = 'compact-fail-req-${_unique()}';
          final execution = await client.executeCompact(
            sessionId: sessionId,
            requestId: requestId,
            timeout: const Duration(seconds: 30),
          );
          expect(execution.result['status'], 'failed');
          final compactionId = execution.result['compaction_id'] as String;
          expect(compactionId, isNotEmpty);
          expect(execution.result['failure_reason'], 'summarization_failed');
          expect(execution.result['failure_stage'], 'provider');
          expect(execution.result['failure_cause'], 'timeout');
          expect(execution.lifecycle, ['started', 'failed']);

          final stateDb = AgentStateDatabase.atPath(h.sanadStateHome.path);
          try {
            final historyRepo = SessionHistoryRevisionRepository(stateDb);
            final boundaries = CompactionBoundaryRepository(
              stateDb,
              historyRepo,
            );
            final record = boundaries.findById(compactionId);
            expect(record, isNotNull);
            expect(record!.status, CompactionStatus.failed);
            expect(
              record.failureReason,
              CompactionFailureReason.summarizationFailed,
            );
            expect(record.failureStage, 'provider');
            expect(record.failureCause, 'timeout');
          } finally {
            stateDb.dispose();
          }

          final history = await client.loadSessionHistory(
            sessionId: sessionId,
            requestId: 'history-fail-${_unique()}',
            timeout: const Duration(seconds: 30),
          );
          final failedRows = (history['messages'] as List)
              .whereType<Map>()
              .map(Map<String, dynamic>.from)
              .where(
                (row) =>
                    row['type'] == CanonicalEventTypes.contextCompactionFailed,
              )
              .toList(growable: false);
          expect(failedRows, hasLength(1));
          expect(failedRows.first['compaction_id'], compactionId);
          expect(failedRows.first['failure_reason'], 'summarization_failed');
          expect(failedRows.first['failure_stage'], 'provider');
          expect(failedRows.first['failure_cause'], 'timeout');

          expect(await h.storedThinkingMode(sessionId), 'high');
          expect(await h.findStartedCompaction(sessionId), isNull);

          final usableAnswer = await client.executeThink(
            sessionId: sessionId,
            requestId: 'usable-req-${_unique()}',
            message: 'verify session usable after failed compaction',
            timeout: const Duration(seconds: 30),
          );
          expect(usableAnswer['content'], 'e2e-success');
        } finally {
          await client.close();
        }
      } finally {
        await h.dispose();
      }
    },
  );

  test(
    'F.53.9 active-compaction restart cleanup recovers orphaned started operation and unlocks session',
    () async {
      final h = await _CompactionHarness.create();
      try {
        final sessionId = 'plan53-active-interrupted-${_unique()}';
        await h.seedSession(
          sessionId: sessionId,
          providerInstanceId: h.providerInstanceId,
        );

        final compactionId = 'orphaned-started-${_unique()}';
        final stateDbBefore = AgentStateDatabase.atPath(h.sanadStateHome.path);
        try {
          final historyRepo = SessionHistoryRevisionRepository(stateDbBefore);
          final boundaries = CompactionBoundaryRepository(
            stateDbBefore,
            historyRepo,
          );
          final sessions = SessionDB.fromState(stateDbBefore);
          final messages = sessions.getPersistedMessages(sessionId);
          final count = messages.length;
          final sourceRange = CompactionMessageRange(
            start: CompactionMessageIdentity(messages[count - 30].rowId),
            end: CompactionMessageIdentity(messages[count - 15].rowId),
          );
          final tailRange = CompactionMessageRange(
            start: CompactionMessageIdentity(messages[count - 14].rowId),
            end: CompactionMessageIdentity(messages[count - 1].rowId),
          );
          final claim = boundaries.tryClaim(
            compactionId: compactionId,
            sessionId: sessionId,
            trigger: CompactionTrigger.manual,
            sourceRange: sourceRange,
            retainedTailRange: tailRange,
            routeSignature: RouteSignature(
              providerInstanceId: h.providerInstanceId,
              templateId: _template,
              protocol: _protocol,
              normalizedBaseUrl: 'http://127.0.0.1:9/v1',
              modelId: 'test-model',
              configRevision: 1,
              credentialRevision: 1,
            ),
            startedAt: DateTime.now().toUtc(),
          );
          expect(claim.outcome, CompactionClaimOutcome.claimed);
        } finally {
          stateDbBefore.dispose();
        }

        // Daemon startup executes reconcileOrphanedStartedOperations
        final client = await h.startDaemon();
        try {
          // Verify operation transitioned to failed with failure_reason = interrupted
          final stateDbAfter = AgentStateDatabase.atPath(h.sanadStateHome.path);
          try {
            final historyRepo = SessionHistoryRevisionRepository(stateDbAfter);
            final boundaries = CompactionBoundaryRepository(
              stateDbAfter,
              historyRepo,
            );
            expect(boundaries.findStartedForSession(sessionId), isNull);
            final record = boundaries.findById(compactionId);
            expect(record, isNotNull);
            expect(record!.status, CompactionStatus.failed);
            expect(record.failureReason, CompactionFailureReason.interrupted);
          } finally {
            stateDbAfter.dispose();
          }

          // Verify history hydration projects the interrupted failure event
          final history = await client.loadSessionHistory(
            sessionId: sessionId,
            requestId: 'history-interrupted-${_unique()}',
            timeout: const Duration(seconds: 30),
          );
          final failedRows = (history['messages'] as List)
              .whereType<Map>()
              .map(Map<String, dynamic>.from)
              .where(
                (row) =>
                    row['type'] == CanonicalEventTypes.contextCompactionFailed,
              )
              .toList(growable: false);
          expect(failedRows, hasLength(1));
          expect(failedRows.first['compaction_id'], compactionId);
          expect(failedRows.first['failure_reason'], 'interrupted');

          // Crucial unlock proof: session is unlocked and can immediately run compact
          final execution = await client.executeCompact(
            sessionId: sessionId,
            requestId: 'compact-unlocked-${_unique()}',
            timeout: const Duration(seconds: 30),
          );
          expect(execution.result['compaction_id'], isNotEmpty);
          expect(execution.lifecycle, ['started', 'completed']);
        } finally {
          await client.close();
        }
      } finally {
        await h.dispose();
      }
    },
  );

  test(
    'F.53.10 overflow rich-result and attachment compaction completes through real daemon',
    () async {
      final h = await _CompactionHarness.create();
      try {
        await h.enableThinkingSupportedFixture();
        final sessionId = 'plan53-overflow-${_unique()}';
        final siblingId = 'plan53-overflow-sibling-${_unique()}';
        await h.seedSession(
          sessionId: sessionId,
          providerInstanceId: h.providerInstanceId,
          thinkingMode: 'high',
          withStructuredToolResult: true,
          withAttachment: true,
          fillerCount: 30,
          fillerLength: 50,
        );
        await h.seedSession(
          sessionId: siblingId,
          providerInstanceId: h.providerInstanceId,
          thinkingMode: 'high',
          fillerCount: 10,
          fillerLength: 50,
        );

        final client = await h.startDaemon();
        try {
          final execution = await client.executeAuto(
            sessionId: sessionId,
            requestId: 'overflow-${_unique()}',
            message: E2eFixtureAdapter.overflowFailurePrompt,
            timeout: const Duration(seconds: 30),
          );
          expect(execution.compactionIds, hasLength(1));
          expect(execution.lifecycle, ['started', 'completed']);
          expect(execution.finalAnswer['content'], 'e2e-success');

          final history = await client.loadSessionHistory(
            sessionId: sessionId,
            requestId: 'history-overflow-${_unique()}',
            timeout: const Duration(seconds: 30),
          );
          final compactionRows = _compactionRows(history);
          expect(compactionRows, hasLength(1));
          expect(
            compactionRows.first['compaction_id'],
            execution.compactionIds.first,
          );
          expect(compactionRows.first['trigger'], 'overflow');
          expect(compactionRows.first['status'], 'completed');

          final messages = history['messages'] as List;
          final userMsg =
              messages.firstWhere(
                    (row) =>
                        row is Map &&
                        row['attachments'] is List &&
                        (row['attachments'] as List).isNotEmpty,
                  )
                  as Map;
          final attachments = userMsg['attachments'] as List;
          expect(attachments, isNotEmpty);
          expect((attachments.first as Map)['safeName'], 'fixture-sample.png');

          final stateDb = AgentStateDatabase.atPath(h.sanadStateHome.path);
          try {
            final sessions = SessionDB.fromState(stateDb);
            final toolMessage = sessions
                .getMessages(sessionId)
                .firstWhere(
                  (message) => message.toolCallId == 'e2e-structured-tool-call',
                );
            final toolResult = toolMessage.toolResult;
            expect(toolResult, isNotNull);
            expect(
              toolResult!.blocks.whereType<ToolImageBlock>(),
              hasLength(1),
            );
            expect(
              toolResult.blocks.whereType<ToolImageBlock>().single.dataBase64,
              base64Encode(_structuredPngBytes),
            );
            expect(
              toolResult.blocks.whereType<ToolTextBlock>().single.text,
              'structured payload ${'y' * 1500}',
            );
            expect(toolMessage.content, toolResult.displayText);

            final userMessage = sessions
                .getMessages(sessionId)
                .firstWhere((message) => message.attachments.isNotEmpty);
            final attachment = userMessage.attachments.first;
            final payloadFile = File(
              '${h.sanadStateHome.path}/attachments/${attachment.id}/payload',
            );
            expect(payloadFile.existsSync(), isTrue);
            expect(await payloadFile.readAsBytes(), _structuredPngBytes);
          } finally {
            stateDb.dispose();
          }

          expect(await h.storedThinkingMode(sessionId), 'high');
          expect(await h.findStartedCompaction(sessionId), isNull);

          final nextAnswer = await client.executeThink(
            sessionId: sessionId,
            requestId: 'next-${_unique()}',
            message: 'subsequent command on same session',
            timeout: const Duration(seconds: 30),
          );
          expect(nextAnswer['content'], 'e2e-success');

          final siblingAnswer = await client.executeThink(
            sessionId: siblingId,
            requestId: 'sibling-${_unique()}',
            message: 'subsequent command on sibling session',
            timeout: const Duration(seconds: 30),
          );
          expect(siblingAnswer['content'], 'e2e-success');
        } finally {
          await client.close();
        }
      } finally {
        await h.dispose();
      }
    },
  );

  test(
    'F.53.11 Task 118 Stage3B: true pressure compacts once, a restart and a follow-up do not repeat it, and a small session never compacts',
    () async {
      final h = await _CompactionHarness.create();
      try {
        final sessionId = 'plan53-non-repeat-${_unique()}';
        final smallId = 'plan53-below-threshold-${_unique()}';
        await h.seedSession(
          sessionId: sessionId,
          providerInstanceId: h.providerInstanceId,
          withStructuredToolResult: true,
        );
        await h.seedSession(
          sessionId: smallId,
          providerInstanceId: h.providerInstanceId,
          fillerCount: 3,
          fillerLength: 40,
        );

        final client1 = await h.startDaemon();
        try {
          final execution = await client1.executeAuto(
            sessionId: sessionId,
            requestId: 'auto-non-repeat-${_unique()}',
            timeout: const Duration(seconds: 30),
          );
          expect(execution.compactionIds, hasLength(1));
          expect(execution.lifecycle, ['started', 'completed']);

          await client1.executeThink(
            sessionId: smallId,
            requestId: 'think-small-${_unique()}',
            message: 'a short question',
            timeout: const Duration(seconds: 30),
          );
          expect(await h.compactionLifecycleRowCount(smallId), 0);
        } finally {
          await client1.close();
        }

        await h.killDaemon();

        final client2 = await h.startDaemon();
        try {
          final answer = await client2.executeThink(
            sessionId: sessionId,
            requestId: 'think-after-restart-${_unique()}',
            message: 'continue after the restart',
            timeout: const Duration(seconds: 30),
          );
          expect(answer, isNotEmpty);
          await client2.executeThink(
            sessionId: sessionId,
            requestId: 'think-second-follow-up-${_unique()}',
            message: 'one more step',
            timeout: const Duration(seconds: 30),
          );
          expect(await h.compactionLifecycleRowCount(sessionId), 1);
          expect(await h.compactionLifecycleRowCount(smallId), 0);
        } finally {
          await client2.close();
        }
      } finally {
        await h.dispose();
      }
    },
  );

  test(
    'F.53.12 Send now against a held summary dispatches the promoted steer once',
    () async {
      final fixture = await ScriptedProviderFixture.start(
        holdSummary: true,
        countNeedles: const ['STEER_A', 'FIFO_B'],
      );
      final h = await _CompactionHarness.create(
        providerBaseUrl: fixture.baseUrl,
      );
      try {
        final sessionId = 'plan53-send-now-${_unique()}';
        await h.seedSession(
          sessionId: sessionId,
          providerInstanceId: h.providerInstanceId,
        );
        final client = await h.startDaemon();
        try {
          final compact = client.executeCompact(
            sessionId: sessionId,
            requestId: 'compact-held-${_unique()}',
            timeout: const Duration(seconds: 90),
          );
          await fixture.waitForRequest(' summary ');
          Map<String, dynamic> think(
            String requestId,
            String message, {
            String deliveryIntent = 'auto',
          }) => {
            'type': 'execute_command',
            'command': 'think',
            'payload': <String, dynamic>{
              'request_id': requestId,
              'session_id': sessionId,
              'message': message,
              'provider_instance_id': h.providerInstanceId,
              'model': 'test-model',
              'delivery_intent': deliveryIntent,
            },
          };
          client._send(think('steer-send-now-a', 'STEER_A promoted once'));
          client._send(
            think('fifo-b', 'FIFO_B after the batch', deliveryIntent: 'queue'),
          );
          final messageId = await h.waitForPendingSteerMessageId(
            'steer-send-now-a',
          );
          client._send(<String, dynamic>{
            'type': 'protocol_event',
            'event': <String, dynamic>{
              'type': CanonicalEventTypes.sessionPendingSteerSendNow,
              'session_id': sessionId,
              'payload': <String, dynamic>{
                'session_id': sessionId,
                'request_id': 'send-now-a',
                'message_id': messageId,
              },
            },
          });
          final receipt = await h.waitForSendNowReceipt('send-now-a');
          expect(receipt['outcome'], 'promoted');
          final promoted = (receipt['promoted'] as List).single as Map;
          expect(promoted['message_id'], messageId);
          expect(promoted['turn_id'], isNot(receipt['interrupted_turn_id']));

          final execution = await compact;
          expect(execution.lifecycle, ['started', 'cancelled']);
          final compactionId = execution.result['compaction_id'] as String;
          Future<Map<String, dynamic>> answer() => client.waitForAnswer(
            sessionId: sessionId,
            timeout: const Duration(seconds: 30),
          );
          final steerAnswer = await answer();
          expect(steerAnswer['turn_id'], promoted['turn_id']);
          expect(steerAnswer['content'], ordinaryAnswer);
          File(fixture.summaryReleasePath).createSync();
          await fixture.waitForRequest(' released ');
          final fifoAnswer = await answer();
          expect(fifoAnswer['turn_id'], isNot(promoted['turn_id']));
          expect(fifoAnswer['content'], ordinaryAnswer);
          final history = await client.loadSessionHistory(
            sessionId: sessionId,
            requestId: 'history-after-send-now',
            timeout: const Duration(seconds: 30),
          );
          final fifo = (history['messages'] as List)
              .whereType<Map>()
              .singleWhere(
                (row) =>
                    row['type'] == 'user_message' &&
                    row['content'] == 'FIFO_B after the batch',
              );
          expect(fifoAnswer['turn_id'], fifo['turn_id']);
          final stateDb = AgentStateDatabase.atPath(h.sanadStateHome.path);
          try {
            expect(
              CompactionBoundaryRepository(
                stateDb,
                SessionHistoryRevisionRepository(stateDb),
              ).findById(compactionId)!.status,
              CompactionStatus.cancelled,
            );
          } finally {
            stateDb.dispose();
          }
          final lines = fixture.requests;
          expect(
            lines.where(
              (line) =>
                  line.contains('ordinary') &&
                  line.contains('STEER_A=1') &&
                  line.contains('FIFO_B=0'),
            ),
            hasLength(1),
          );
          expect(
            lines.where((line) => line.contains(' summary ')).first,
            contains('STEER_A=0'),
          );
        } finally {
          await client.close();
        }
      } finally {
        await h.dispose();
        await fixture.stop();
      }
    },
  );

  test(
    'F.53.13 Stop against a held summary cancels the compaction',
    () async {
      final fixture = await ScriptedProviderFixture.start(holdSummary: true);
      final h = await _CompactionHarness.create(
        providerBaseUrl: fixture.baseUrl,
      );
      try {
        final sessionId = 'plan53-stop-held-${_unique()}';
        await h.seedSession(
          sessionId: sessionId,
          providerInstanceId: h.providerInstanceId,
        );
        final client = await h.startDaemon();
        try {
          final compact = client.executeCompact(
            sessionId: sessionId,
            requestId: 'compact-stop-${_unique()}',
            timeout: const Duration(seconds: 90),
          );
          await fixture.waitForRequest(' summary ');
          client._send(<String, dynamic>{
            'type': 'execute_command',
            'command': 'stop',
            'payload': <String, dynamic>{
              'request_id': 'stop-held-${_unique()}',
              'session_id': sessionId,
            },
          });

          final execution = await compact;
          expect(execution.lifecycle, ['started', 'cancelled']);
          final compactionId = execution.result['compaction_id'] as String;
          final stateDb = AgentStateDatabase.atPath(h.sanadStateHome.path);
          try {
            expect(
              CompactionBoundaryRepository(
                stateDb,
                SessionHistoryRevisionRepository(stateDb),
              ).findById(compactionId)!.status,
              CompactionStatus.cancelled,
            );
          } finally {
            stateDb.dispose();
          }
          expect(
            fixture.requests.where((line) => line.contains(' summary ')),
            hasLength(1),
          );
        } finally {
          await client.close();
        }
      } finally {
        await h.dispose();
        await fixture.stop();
      }
    },
  );

  test(
    'F.53.14 a scripted non-streaming summary completes a manual compaction with a pending steer',
    () async {
      final fixture = await ScriptedProviderFixture.start(
        holdSummary: true,
        countNeedles: const ['STEER_A'],
      );
      final h = await _CompactionHarness.create(
        providerBaseUrl: fixture.baseUrl,
      );
      try {
        await h.writeCompactionConfig();
        final sessionId = 'plan53-manual-summary-${_unique()}';
        await h.seedSession(
          sessionId: sessionId,
          providerInstanceId: h.providerInstanceId,
          initialUserContent: 'seed ${'s' * 3990}',
          fillerCount: 3,
          fillerLength: 4000,
        );
        final client = await h.startDaemon();
        try {
          final compact = client.executeCompact(
            sessionId: sessionId,
            requestId: 'compact-summary-${_unique()}',
            timeout: const Duration(seconds: 90),
          );
          await fixture.waitForRequest(' summary ');
          client._send(<String, dynamic>{
            'type': 'execute_command',
            'command': 'think',
            'payload': <String, dynamic>{
              'request_id': 'steer-manual-summary',
              'session_id': sessionId,
              'message': 'STEER_A while the summary is held',
              'provider_instance_id': h.providerInstanceId,
              'model': 'test-model',
              'delivery_intent': 'auto',
            },
          });
          await h.waitForPendingSteerMessageId('steer-manual-summary');
          fixture.releaseSummary();

          final execution = await compact;
          expect(execution.lifecycle, ['started', 'completed']);
          final answer = await client.waitForAnswer(
            sessionId: sessionId,
            timeout: const Duration(seconds: 30),
          );
          expect(answer['content'], ordinaryAnswer);

          final lines = fixture.requests;
          expect(
            lines.where((line) => line.contains(' summary ')),
            hasLength(1),
            reason: 'the accepted summary must not be repaired: $lines',
          );
          expect(
            lines.firstWhere((line) => line.contains(' summary ')),
            contains('STEER_A=0'),
          );
          expect(
            lines.where(
              (line) =>
                  line.contains(' ordinary ') && line.contains('STEER_A=1'),
            ),
            hasLength(1),
          );
        } finally {
          await client.close();
        }
      } finally {
        await h.dispose();
        await fixture.stop();
      }
    },
  );

  test(
    'F.53.15 a scripted non-streaming summary completes an automatic compaction with a pending steer',
    () async {
      final fixture = await ScriptedProviderFixture.start(
        holdSummary: true,
        countNeedles: const ['STEER_A'],
      );
      final h = await _CompactionHarness.create(
        providerBaseUrl: fixture.baseUrl,
      );
      try {
        await h.writeCompactionConfig();
        final sessionId = 'plan53-auto-summary-${_unique()}';
        await h.seedSession(
          sessionId: sessionId,
          providerInstanceId: h.providerInstanceId,
          initialUserContent: 'seed ${'s' * 3990}',
          fillerCount: 3,
          fillerLength: 4000,
        );
        final client = await h.startDaemon();
        try {
          final execution = await client.executeAutoWithPendingSteer(
            sessionId: sessionId,
            firstRequestId: 'auto-summary-first-${_unique()}',
            steerRequestId: 'steer-auto-summary',
            steerMessage: 'STEER_A while the automatic summary is held',
            providerInstanceId: h.providerInstanceId,
            model: 'test-model',
            timeout: const Duration(seconds: 90),
            onSteerSent: () async {
              await h.waitForPendingSteerMessageId('steer-auto-summary');
              fixture.releaseSummary();
            },
          );
          expect(execution.compactionIds, hasLength(1));
          expect(execution.lifecycle, ['started', 'completed']);
          expect(execution.answers, isNotEmpty);

          final lines = fixture.requests;
          expect(
            lines.where((line) => line.contains(' summary ')),
            hasLength(1),
            reason: 'the accepted summary must not be repaired: $lines',
          );
          expect(
            lines.firstWhere((line) => line.contains(' summary ')),
            contains('STEER_A=0'),
          );
          final steerLine = await fixture.waitForRequest('STEER_A=1');
          expect(steerLine, contains(' ordinary '));
        } finally {
          await client.close();
        }
      } finally {
        await h.dispose();
        await fixture.stop();
      }
    },
  );

  test(
    'F.53.16 a summary 429 fails rate_limited without a wait banner',
    () async {
      final fixture = await ScriptedProviderFixture.start(
        rateLimitSummary: true,
      );
      final h = await _CompactionHarness.create(
        providerBaseUrl: fixture.baseUrl,
      );
      try {
        await h.writeCompactionConfig();
        final sessionId = 'plan53-rate-limit-${_unique()}';
        await h.seedSession(
          sessionId: sessionId,
          providerInstanceId: h.providerInstanceId,
          initialUserContent: 'seed ${'s' * 3990}',
          fillerCount: 3,
          fillerLength: 4000,
        );
        final client = await h.startDaemon();
        try {
          final refused = await client.executeCompact(
            sessionId: sessionId,
            requestId: 'compact-429-${_unique()}',
            timeout: const Duration(seconds: 90),
          );
          expect(refused.lifecycle, ['started', 'failed']);
          expect(refused.result['failure_cause'], 'rate_limited');
          expect(
            refused.notices.where((notice) => notice['status'] == 'waiting'),
            isEmpty,
            reason:
                'a refused summary is a terminal rate_limited failure, not a '
                'provider wait owned by the reservation',
          );

          fixture.summaryRateLimitFile.deleteSync();
          final retried = await client.executeCompact(
            sessionId: sessionId,
            requestId: 'compact-429-retry-${_unique()}',
            timeout: const Duration(seconds: 90),
          );
          expect(retried.lifecycle, ['started', 'completed']);
        } finally {
          await client.close();
        }
      } finally {
        await h.dispose();
        await fixture.stop();
      }
    },
  );

  test(
    'F.53.17 a summary 429 during automatic compaction keeps the turn and shows no wait banner',
    () async {
      final fixture = await ScriptedProviderFixture.start(
        rateLimitSummary: true,
      );
      final h = await _CompactionHarness.create(
        providerBaseUrl: fixture.baseUrl,
      );
      try {
        await h.writeCompactionConfig();
        final sessionId = 'plan53-auto-rate-limit-${_unique()}';
        await h.seedSession(
          sessionId: sessionId,
          providerInstanceId: h.providerInstanceId,
          initialUserContent: 'seed ${'s' * 3990}',
          fillerCount: 3,
          fillerLength: 4000,
        );
        final client = await h.startDaemon();
        try {
          final execution = await client.executeAuto(
            sessionId: sessionId,
            requestId: 'auto-429-${_unique()}',
            providerInstanceId: h.providerInstanceId,
            model: 'test-model',
            timeout: const Duration(seconds: 90),
          );
          expect(execution.lifecycle, ['started', 'failed']);
          expect(
            execution.notices.where((notice) => notice['status'] == 'waiting'),
            isEmpty,
            reason:
                'a refused summary is a terminal rate_limited failure, not a '
                'provider wait owned by the reservation',
          );
          expect(execution.finalAnswer['content'], ordinaryAnswer);
        } finally {
          await client.close();
        }
      } finally {
        await h.dispose();
        await fixture.stop();
      }
    },
  );
}

List<Map<String, dynamic>> _compactionRows(Map<String, dynamic> history) {
  return (history['messages'] as List)
      .whereType<Map>()
      .map(Map<String, dynamic>.from)
      .where(
        (row) => row['type'] == CanonicalEventTypes.contextCompactionCompleted,
      )
      .toList(growable: false);
}

class _CompactionHarness {
  _CompactionHarness._({
    required this.sanadHome,
    required this.sanadStateHome,
    required this.gatewayPort,
    required this.providerInstanceId,
    required this.worktreeDir,
    required this.providerBaseUrl,
  });

  final Directory sanadHome;
  final Directory sanadStateHome;
  final int gatewayPort;
  final String providerInstanceId;
  final Directory worktreeDir;

  /// Non-null when the daemon talks to a local scripted HTTP provider instead
  /// of the in-process E2E fixture adapter.
  final String? providerBaseUrl;
  bool get _e2eFixtureMode => providerBaseUrl == null;
  Process? _daemon;
  bool _disposed = false;

  static const _baseGatewayPort = 58980;

  static Future<_CompactionHarness> create({String? providerBaseUrl}) async {
    final worktreeDir = Directory.current;
    final sanadHome = await Directory.systemTemp.createTemp('sanad-53-home-');
    final sanadStateHome = await Directory.systemTemp.createTemp(
      'sanad-53-state-',
    );
    final gatewayPort =
        _baseGatewayPort + (DateTime.now().microsecondsSinceEpoch % 200);
    final providerInstanceId = 'plan53-inst-${_unique()}';

    final harness = _CompactionHarness._(
      sanadHome: sanadHome,
      sanadStateHome: sanadStateHome,
      gatewayPort: gatewayPort,
      providerInstanceId: providerInstanceId,
      worktreeDir: worktreeDir,
      providerBaseUrl: providerBaseUrl,
    );
    await harness._writeEnv();
    await harness._seedProviderInstance();
    return harness;
  }

  Future<void> _writeEnv() async {
    final envFile = File('${sanadHome.path}/.env');
    await envFile.writeAsString('''
SANAD_HOME=${sanadHome.path}
SANAD_STATE_HOME=${sanadStateHome.path}
${_e2eFixtureMode ? 'SANAD_E2E_TEST_MODE=true' : ''}
ENABLE_LOCAL_GATEWAY=true
ENABLE_GATEWAY=false
LOCAL_GATEWAY_PORT=$gatewayPort
LOCAL_GATEWAY_HOST=127.0.0.1
ACTIVE_PROVIDER=$_template
LLM_API_KEY=fake-plan53-test-key
OPENAI_API_KEY=fake-plan53-test-key
OPENAI_MODEL=test-model
OPENAI_API_BASE=${providerBaseUrl ?? 'http://127.0.0.1:9/v1'}
LLM_BASE_URL=${providerBaseUrl ?? 'http://127.0.0.1:9/v1'}
LLM_MODEL=test-model
LOG_LEVEL=INFO
''');
  }

  Future<void> _seedProviderInstance() async {
    final stateDb = AgentStateDatabase.atPath(sanadStateHome.path);
    try {
      final repo = ProviderInstanceRepository(stateDb);
      final now = DateTime.now().toUtc();
      repo.createInstance(
        ProviderInstance(
          id: providerInstanceId,
          templateId: _template,
          authMethod: _authMethod,
          protocol: _protocol,
          baseUrl: providerBaseUrl ?? 'http://127.0.0.1:9/v1',
          displayName: 'Plan 53 E2E Provider',
          defaultModel: 'test-model',
          status: 'ready',
          isDefault: true,
          createdAt: now,
          updatedAt: now,
        ),
      );
    } finally {
      stateDb.dispose();
    }
    await _seedSecretForInstance(providerInstanceId);
  }

  Future<void> _seedSecretForInstance(String instanceId) async {
    final secretFile = File('${sanadHome.path}/provider_secrets.json');
    await secretFile.writeAsString(
      jsonEncode(<String, dynamic>{
        'instances': <String, dynamic>{
          instanceId: <String, dynamic>{
            'instance_id': instanceId,
            'auth_method': _authMethod,
            'api_key': 'fake-plan53-test-key',
            'updated_at': DateTime.now().toUtc().toIso8601String(),
          },
        },
      }),
    );
  }

  Future<void> seedSession({
    required String sessionId,
    required String providerInstanceId,
    String? thinkingMode,
    bool withStructuredToolResult = false,
    bool withAttachment = false,
    int fillerCount = 500,
    int fillerLength = 300,
    String? initialUserContent,
  }) async {
    final stateDb = AgentStateDatabase.atPath(sanadStateHome.path);
    try {
      final sessions = SessionDB.fromState(stateDb);
      final now = DateTime.utc(2026, 8, 29);
      sessions.saveSession(
        SessionState(
          sessionId: sessionId,
          model: 'test-model',
          providerId: providerInstanceId,
          thinkingMode: thinkingMode,
          createdAt: now,
          updatedAt: now,
          lastUserMessageAt: now,
        ),
      );
      UserAttachment? attachment;
      if (withAttachment) {
        final attachmentId = 'e2e-att-${_unique()}';
        final mediaId = 'e2e-media-${_unique()}';
        final payloadFile = File(
          '${sanadStateHome.path}/attachments/$attachmentId/payload',
        );
        await payloadFile.parent.create(recursive: true);
        await payloadFile.writeAsBytes(_structuredPngBytes);
        final attachmentSha = sha256.convert(_structuredPngBytes).toString();
        attachment = UserAttachment(
          id: attachmentId,
          safeName: 'fixture-sample.png',
          mimeType: 'image/png',
          sizeBytes: _structuredPngBytes.length,
          sha256: attachmentSha,
          kind: UserAttachmentKind.image,
          agentLocalReference: 'attachments/$attachmentId/payload',
          mediaId: mediaId,
          status: UserAttachmentStatus.available,
        );
        stateDb.db.execute(
          '''
          INSERT INTO user_attachments (
            attachment_id, media_id, session_id, admission_id, status,
            safe_name, mime_type, byte_size, sha256, kind, relative_path,
            created_at
          ) VALUES (?, ?, ?, ?, 'attached', ?, ?, ?, ?, ?, ?, ?)
          ''',
          [
            attachmentId,
            mediaId,
            sessionId,
            'admission-$sessionId',
            'fixture-sample.png',
            'image/png',
            _structuredPngBytes.length,
            attachmentSha,
            'image',
            '$attachmentId/payload',
            DateTime.now().toUtc().toIso8601String(),
          ],
        );
      }
      sessions.replaceMessages(sessionId, [
        Message(
          role: MessageRole.user,
          content:
              initialUserContent ?? 'goal: daemon compaction e2e validation',
          attachments: attachment == null ? const [] : [attachment],
        ),
        if (withStructuredToolResult) ...[
          Message(
            role: MessageRole.assistant,
            content: 'Calling view_image',
            toolCalls: [
              ToolCall(
                id: 'e2e-structured-tool-call',
                name: 'view_image',
                arguments: const {'path': 'fixture.png'},
              ),
            ],
          ),
          Message(
            role: MessageRole.tool,
            toolCallId: 'e2e-structured-tool-call',
            toolResult: ToolExecutionResult(
              blocks: [
                ToolTextBlock(text: 'structured payload ${'y' * 1500}'),
                ToolImageBlock(
                  dataBase64: base64Encode(_structuredPngBytes),
                  mimeType: 'image/png',
                  width: 1,
                  height: 1,
                  detail: ToolImageDetail.high,
                ),
              ],
            ),
          ),
        ],
        for (var i = 0; i < fillerCount; i++)
          Message(
            role: MessageRole.user,
            content: 'filler $i ${'x' * fillerLength}',
            attachments:
                (withAttachment && i == fillerCount - 1 && attachment != null)
                ? [attachment]
                : const [],
          ),
      ]);
    } finally {
      stateDb.dispose();
    }
  }

  /// Writes the small loopback window and the automatic threshold the live
  /// compaction matrix uses, so a 16000-character seed is real pressure and a
  /// manual compaction is not a no-op.
  Future<void> writeCompactionConfig({
    int windowTokens = 16000,
    double threshold = 0.25,
  }) => File('${sanadHome.path}/config.yaml').writeAsString('''
context:
  modelLimits:
    test-model: $windowTokens
compaction:
  threshold: $threshold
''');

  /// Declares thinking unsupported for the fixture route models and registers
  /// the synthetic E2E provider so an explicit stored selection is rejected
  /// during compaction preparation with `thinking_capability_unsupported`.
  Future<void> enableThinkingUnsupportedFixture() async {
    await File('${sanadHome.path}/config.yaml').writeAsString('''
model_capabilities:
  test-model:
    thinking_control:
      status: unsupported
  e2e-model:
    thinking_control:
      status: unsupported
''');
    final stateDb = AgentStateDatabase.atPath(sanadStateHome.path);
    try {
      ProviderInstanceRepository(stateDb).createInstance(
        ProviderInstance(
          id: 'e2e-provider',
          templateId: _template,
          authMethod: _authMethod,
          protocol: _protocol,
          baseUrl: 'http://127.0.0.1:9/v1',
          displayName: 'Plan 53 E2E Synthetic Route',
          defaultModel: 'e2e-model',
          status: 'ready',
          createdAt: DateTime.now().toUtc(),
          updatedAt: DateTime.now().toUtc(),
        ),
      );
    } finally {
      stateDb.dispose();
    }
  }

  Future<void> enableThinkingSupportedFixture() async {
    await File('${sanadHome.path}/config.yaml').writeAsString('''
model_capabilities:
  test-model:
    thinking_control:
      status: supported
      wire: openai_chat_effort
      options:
        high: high
      default_option: high
  e2e-model:
    thinking_control:
      status: supported
      wire: openai_chat_effort
      options:
        high: high
      default_option: high
''');
    final stateDb = AgentStateDatabase.atPath(sanadStateHome.path);
    try {
      final repo = ProviderInstanceRepository(stateDb);
      if (repo.findById('e2e-provider') == null) {
        repo.createInstance(
          ProviderInstance(
            id: 'e2e-provider',
            templateId: _template,
            authMethod: _authMethod,
            protocol: _protocol,
            baseUrl: 'http://127.0.0.1:9/v1',
            displayName: 'Plan 53 E2E Synthetic Route',
            defaultModel: 'e2e-model',
            status: 'ready',
            createdAt: DateTime.now().toUtc(),
            updatedAt: DateTime.now().toUtc(),
          ),
        );
      }
    } finally {
      stateDb.dispose();
    }
  }

  Future<String?> storedThinkingMode(String sessionId) async {
    final stateDb = AgentStateDatabase.atPath(sanadStateHome.path);
    try {
      return SessionDB.fromState(stateDb).getSession(sessionId)?.thinkingMode;
    } finally {
      stateDb.dispose();
    }
  }

  Future<int> compactionLifecycleRowCount(String sessionId) async {
    final stateDb = AgentStateDatabase.atPath(sanadStateHome.path);
    try {
      final historyRepo = SessionHistoryRevisionRepository(stateDb);
      final boundaries = CompactionBoundaryRepository(stateDb, historyRepo);
      return boundaries.listLifecycleForSession(sessionId).length;
    } finally {
      stateDb.dispose();
    }
  }

  Future<CompactionOperationRecord?> findStartedCompaction(
    String sessionId,
  ) async {
    final stateDb = AgentStateDatabase.atPath(sanadStateHome.path);
    try {
      final historyRepo = SessionHistoryRevisionRepository(stateDb);
      final boundaries = CompactionBoundaryRepository(stateDb, historyRepo);
      return boundaries.findStartedForSession(sessionId);
    } finally {
      stateDb.dispose();
    }
  }

  Future<String> waitForPendingSteerMessageId(
    String requestId,
  ) => _poll<String>(() {
    final stateDb = AgentStateDatabase.atPath(sanadStateHome.path);
    try {
      final rows = stateDb.db.select(
        'SELECT message_id FROM session_pending_steers WHERE request_id = ?',
        [requestId],
      );
      return rows.isEmpty ? null : rows.first['message_id'] as String?;
    } finally {
      stateDb.dispose();
    }
  });

  Future<Map<String, dynamic>> waitForSendNowReceipt(String requestId) =>
      _poll<Map<String, dynamic>>(() {
        final stateDb = AgentStateDatabase.atPath(sanadStateHome.path);
        try {
          final rows = stateDb.db.select(
            'SELECT outcome, interrupted_turn_id, promoted_json '
            'FROM session_pending_steer_send_now_receipts WHERE request_id = ?',
            [requestId],
          );
          if (rows.isEmpty) return null;
          return {
            'outcome': rows.first['outcome'],
            'interrupted_turn_id': rows.first['interrupted_turn_id'],
            'promoted': jsonDecode(rows.first['promoted_json'] as String),
          };
        } finally {
          stateDb.dispose();
        }
      });

  static Future<T> _poll<T>(T? Function() read) async {
    final deadline = DateTime.now().add(const Duration(seconds: 30));
    while (DateTime.now().isBefore(deadline)) {
      final value = read();
      if (value != null) return value;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    throw TimeoutException('durable row did not appear');
  }

  Future<bool> daemonStillRunning() async {
    final proc = _daemon;
    if (proc == null) return false;
    try {
      await proc.exitCode.timeout(const Duration(milliseconds: 400));
      return false;
    } on TimeoutException {
      return true;
    }
  }

  Future<void> appendPostCompactionResponse(String sessionId) async {
    final stateDb = AgentStateDatabase.atPath(sanadStateHome.path);
    try {
      final sessions = SessionDB.fromState(stateDb);
      sessions.replaceMessages(sessionId, [
        ...sessions.getMessages(sessionId),
        Message(
          role: MessageRole.assistant,
          content: 'response produced after compaction',
          finishReason: LLMFinishReason.stop,
        ),
      ]);
    } finally {
      stateDb.dispose();
    }
  }

  Future<_CompactionClient> startDaemon() async {
    final proc = await Process.start(
      Platform.resolvedExecutable,
      <String>['bin/daemon.dart'],
      workingDirectory: worktreeDir.path,
      environment: <String, String>{
        ...Platform.environment,
        'SANAD_HOME': sanadHome.path,
        'SANAD_STATE_HOME': sanadStateHome.path,
        if (_e2eFixtureMode) 'SANAD_E2E_TEST_MODE': 'true',
        'ENABLE_LOCAL_GATEWAY': 'true',
        'ENABLE_GATEWAY': 'false',
        'LOCAL_GATEWAY_PORT': '$gatewayPort',
        'LOCAL_GATEWAY_HOST': '127.0.0.1',
        'LOG_LEVEL': 'INFO',
      },
    );
    _daemon = proc;
    unawaited(
      proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) => stderr.writeln('[daemon] $line'))
          .asFuture<void>(),
    );
    unawaited(
      proc.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) => stderr.writeln('[daemon!] $line'))
          .asFuture<void>(),
    );
    await _waitForHealth(gatewayPort, sanadHome.path);
    return _CompactionClient.connect(
      port: gatewayPort,
      sanadHomePath: sanadHome.path,
    );
  }

  Future<void> killDaemon() async {
    final proc = _daemon;
    _daemon = null;
    if (proc == null) return;
    proc.kill(ProcessSignal.sigkill);
    try {
      await proc.exitCode.timeout(const Duration(seconds: 6));
    } catch (_) {}
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await killDaemon();
    if (sanadHome.existsSync()) {
      try {
        await sanadHome.delete(recursive: true);
      } catch (_) {}
    }
    if (sanadStateHome.existsSync()) {
      try {
        await sanadStateHome.delete(recursive: true);
      } catch (_) {}
    }
  }
}

class _CompactionExecution {
  const _CompactionExecution({
    required this.result,
    required this.lifecycle,
    this.notices = const [],
  });

  final Map<String, dynamic> result;
  final List<String> lifecycle;
  final List<Map<String, dynamic>> notices;
}

class _AutoQueueExecution {
  const _AutoQueueExecution({
    required this.compactionIds,
    required this.lifecycle,
    required this.finalAnswers,
    required this.queuedClassifications,
  });

  final Set<String> compactionIds;
  final List<String> lifecycle;
  final int finalAnswers;
  final int queuedClassifications;
}

class _AutoExecution {
  const _AutoExecution({
    required this.compactionIds,
    required this.lifecycle,
    required this.finalAnswer,
    this.notices = const [],
  });

  final Set<String> compactionIds;
  final List<String> lifecycle;
  final Map<String, dynamic> finalAnswer;
  final List<Map<String, dynamic>> notices;
}

class _AutoSteerExecution {
  const _AutoSteerExecution({
    required this.compactionIds,
    required this.lifecycle,
    required this.answers,
  });

  final Set<String> compactionIds;
  final List<String> lifecycle;
  final List<Map<String, dynamic>> answers;
}

class _CompactionClient {
  _CompactionClient._(this.socket, this.frames);

  final WebSocket socket;
  final StreamIterator<dynamic> frames;

  static Future<_CompactionClient> connect({
    required int port,
    required String sanadHomePath,
  }) async {
    final socket = await connectAuthenticatedLocalGateway(
      port: port,
      sanadHomePath: sanadHomePath,
    );
    final frames = StreamIterator<dynamic>(socket);
    if (!await frames.moveNext()) {
      throw StateError('Local daemon did not send register_success');
    }
    final first = jsonDecode(frames.current as String) as Map<String, dynamic>;
    if (first['type'] != 'register_success') {
      throw StateError('Expected register_success, got ${first['type']}');
    }
    return _CompactionClient._(socket, frames);
  }

  Future<void> close() async {
    try {
      await socket.close();
    } catch (_) {}
  }

  void _send(Map<String, dynamic> envelope) {
    socket.add(jsonEncode(envelope));
  }

  Future<_CompactionExecution> executeCompact({
    required String sessionId,
    required String requestId,
    required Duration timeout,
  }) async {
    _send(<String, dynamic>{
      'type': 'protocol_event',
      'event': <String, dynamic>{
        'type': CanonicalEventTypes.sessionCompact,
        'session_id': sessionId,
        'payload': <String, dynamic>{
          'session_id': sessionId,
          'request_id': requestId,
        },
      },
    });

    final lifecycleById = <String, List<String>>{};
    final terminals = <String, Map<String, dynamic>>{};
    final notices = <Map<String, dynamic>>[];
    String? admittedId;
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final remaining = deadline.difference(DateTime.now());
      final moved = await frames.moveNext().timeout(remaining);
      if (!moved) break;
      final frame =
          jsonDecode(frames.current as String) as Map<String, dynamic>;
      if (frame['type'] != 'device_event') continue;
      final eventName = frame['event']?.toString();
      final payload = frame['payload'] is Map
          ? Map<String, dynamic>.from(frame['payload'] as Map)
          : <String, dynamic>{};
      if (payload['session_id'] != sessionId) continue;
      if (eventName == CanonicalEventTypes.sessionRuntimeNotice) {
        notices.add(payload);
      }

      if (eventName == CanonicalEventTypes.contextCompactionStarted ||
          eventName == CanonicalEventTypes.contextCompactionCompleted ||
          eventName == CanonicalEventTypes.contextCompactionFailed) {
        final compactionId = payload['compaction_id']?.toString();
        if (compactionId == null || compactionId.isEmpty) continue;
        final lifecycle = lifecycleById.putIfAbsent(
          compactionId,
          () => <String>[],
        );
        lifecycle.add(switch (eventName) {
          CanonicalEventTypes.contextCompactionStarted => 'started',
          CanonicalEventTypes.contextCompactionCompleted => 'completed',
          _ when payload['operation_status'] == 'cancelled' => 'cancelled',
          _ => 'failed',
        });
        if (eventName != CanonicalEventTypes.contextCompactionStarted) {
          terminals.putIfAbsent(compactionId, () => payload);
        }
      }

      if (eventName == CanonicalEventTypes.sessionCompactResult &&
          payload['request_id'] == requestId) {
        expect(payload['outcome'], 'accepted', reason: '$payload');
        expect(payload['phase'], 'admitted');
        expect(payload['compaction_id'], isNotEmpty);
        admittedId = payload['compaction_id'] as String;
      }
      final terminal = terminals[admittedId];
      if (terminal != null) {
        return _CompactionExecution(
          result: terminal,
          lifecycle: lifecycleById[admittedId]!,
          notices: notices,
        );
      }
    }
    throw TimeoutException(
      'Timed out waiting for compact admission and terminal on $sessionId',
      timeout,
    );
  }

  Future<_AutoQueueExecution> executeAutoWithQueuedFollowUp({
    required String sessionId,
    required String firstRequestId,
    required String queuedRequestId,
    required Duration timeout,
    String queuedMessage = 'queued during compaction',
    String queuedDeliveryIntent = 'queue',
    String providerInstanceId = 'e2e-provider',
    String model = 'e2e-model',
  }) async {
    void sendThink(
      String requestId,
      String message, {
      String deliveryIntent = 'auto',
    }) {
      _send(<String, dynamic>{
        'type': 'execute_command',
        'command': 'think',
        'payload': <String, dynamic>{
          'request_id': requestId,
          'session_id': sessionId,
          'message': message,
          'provider_instance_id': providerInstanceId,
          'model': model,
          'delivery_intent': deliveryIntent,
        },
      });
    }

    sendThink(firstRequestId, 'trigger automatic compaction');
    final compactionIds = <String>{};
    final lifecycle = <String>[];
    var finalAnswers = 0;
    var queuedClassifications = 0;
    var queuedFollowUpSent = false;
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final remaining = deadline.difference(DateTime.now());
      final moved = await frames.moveNext().timeout(remaining);
      if (!moved) break;
      final frame =
          jsonDecode(frames.current as String) as Map<String, dynamic>;
      if (frame['type'] != 'device_event') continue;
      final payload = frame['payload'] is Map
          ? Map<String, dynamic>.from(frame['payload'] as Map)
          : <String, dynamic>{};
      if ((payload['session_id'] ?? frame['session_id']) != sessionId) continue;
      final eventName = frame['event']?.toString();
      if (eventName == CanonicalEventTypes.contextCompactionStarted ||
          eventName == CanonicalEventTypes.contextCompactionCompleted ||
          eventName == CanonicalEventTypes.contextCompactionFailed) {
        final compactionId = payload['compaction_id']?.toString();
        if (compactionId != null && compactionId.isNotEmpty) {
          compactionIds.add(compactionId);
        }
        lifecycle.add(switch (eventName) {
          CanonicalEventTypes.contextCompactionStarted => 'started',
          CanonicalEventTypes.contextCompactionCompleted => 'completed',
          _ => 'failed',
        });
        if (eventName == CanonicalEventTypes.contextCompactionStarted &&
            !queuedFollowUpSent) {
          queuedFollowUpSent = true;
          sendThink(
            queuedRequestId,
            queuedMessage,
            deliveryIntent: queuedDeliveryIntent,
          );
        }
        continue;
      }
      if (eventName == CanonicalEventTypes.sessionMessageClassified &&
          payload['classification'] == 'queue') {
        queuedClassifications++;
      }
      if (eventName == CanonicalEventTypes.finalAnswer) {
        finalAnswers++;
        if (finalAnswers == 2) {
          return _AutoQueueExecution(
            compactionIds: compactionIds,
            lifecycle: lifecycle,
            finalAnswers: finalAnswers,
            queuedClassifications: queuedClassifications,
          );
        }
      }
    }
    throw TimeoutException(
      'Timed out waiting for auto compaction and queued follow-up on $sessionId '
      '(lifecycle=$lifecycle, finals=$finalAnswers)',
      timeout,
    );
  }

  Future<_AutoExecution> executeAuto({
    required String sessionId,
    required String requestId,
    required Duration timeout,
    String message = 'trigger automatic compaction',
    String providerInstanceId = 'e2e-provider',
    String model = 'e2e-model',
  }) async {
    _send(<String, dynamic>{
      'type': 'execute_command',
      'command': 'think',
      'payload': <String, dynamic>{
        'request_id': requestId,
        'session_id': sessionId,
        'message': message,
        'provider_instance_id': providerInstanceId,
        'model': model,
        'delivery_intent': 'auto',
      },
    });

    final compactionIds = <String>{};
    final lifecycle = <String>[];
    final notices = <Map<String, dynamic>>[];
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final remaining = deadline.difference(DateTime.now());
      final moved = await frames.moveNext().timeout(remaining);
      if (!moved) break;
      final frame =
          jsonDecode(frames.current as String) as Map<String, dynamic>;
      if (frame['type'] != 'device_event') continue;
      final payload = frame['payload'] is Map
          ? Map<String, dynamic>.from(frame['payload'] as Map)
          : <String, dynamic>{};
      if ((payload['session_id'] ?? frame['session_id']) != sessionId) continue;
      final eventName = frame['event']?.toString();
      if (eventName == CanonicalEventTypes.sessionRuntimeNotice) {
        notices.add(payload);
      }
      if (eventName == CanonicalEventTypes.contextCompactionStarted ||
          eventName == CanonicalEventTypes.contextCompactionCompleted ||
          eventName == CanonicalEventTypes.contextCompactionFailed) {
        final compactionId = payload['compaction_id']?.toString();
        if (compactionId != null && compactionId.isNotEmpty) {
          compactionIds.add(compactionId);
        }
        lifecycle.add(switch (eventName) {
          CanonicalEventTypes.contextCompactionStarted => 'started',
          CanonicalEventTypes.contextCompactionCompleted => 'completed',
          _ => 'failed',
        });
        continue;
      }
      if (eventName == CanonicalEventTypes.finalAnswer) {
        return _AutoExecution(
          compactionIds: compactionIds,
          lifecycle: lifecycle,
          finalAnswer: payload,
          notices: notices,
        );
      }
    }
    throw TimeoutException(
      'Timed out waiting for auto compaction on $sessionId (lifecycle=$lifecycle)',
      timeout,
    );
  }

  /// Runs one automatic compaction and sends [steerMessage] once its started
  /// tile appears, returning at the first final answer after the compaction
  /// terminal. The pending steer is proven by the fixture request log, not by
  /// a fixed answer count: it may be folded into the same turn or drained as a
  /// follow-up.
  Future<_AutoSteerExecution> executeAutoWithPendingSteer({
    required String sessionId,
    required String firstRequestId,
    required String steerRequestId,
    required String steerMessage,
    required String providerInstanceId,
    required String model,
    required Duration timeout,
    Future<void> Function()? onSteerSent,
  }) async {
    void sendThink(String requestId, String message) {
      _send(<String, dynamic>{
        'type': 'execute_command',
        'command': 'think',
        'payload': <String, dynamic>{
          'request_id': requestId,
          'session_id': sessionId,
          'message': message,
          'provider_instance_id': providerInstanceId,
          'model': model,
          'delivery_intent': 'auto',
        },
      });
    }

    sendThink(firstRequestId, 'trigger automatic compaction');
    final compactionIds = <String>{};
    final lifecycle = <String>[];
    final answers = <Map<String, dynamic>>[];
    var steerSent = false;
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final remaining = deadline.difference(DateTime.now());
      final moved = await frames.moveNext().timeout(remaining);
      if (!moved) break;
      final frame =
          jsonDecode(frames.current as String) as Map<String, dynamic>;
      if (frame['type'] != 'device_event') continue;
      final payload = frame['payload'] is Map
          ? Map<String, dynamic>.from(frame['payload'] as Map)
          : <String, dynamic>{};
      if ((payload['session_id'] ?? frame['session_id']) != sessionId) continue;
      final eventName = frame['event']?.toString();
      if (eventName == CanonicalEventTypes.contextCompactionStarted ||
          eventName == CanonicalEventTypes.contextCompactionCompleted ||
          eventName == CanonicalEventTypes.contextCompactionFailed) {
        final compactionId = payload['compaction_id']?.toString();
        if (compactionId != null && compactionId.isNotEmpty) {
          compactionIds.add(compactionId);
        }
        lifecycle.add(switch (eventName) {
          CanonicalEventTypes.contextCompactionStarted => 'started',
          CanonicalEventTypes.contextCompactionCompleted => 'completed',
          _ => 'failed',
        });
        if (eventName == CanonicalEventTypes.contextCompactionStarted &&
            !steerSent) {
          steerSent = true;
          sendThink(steerRequestId, steerMessage);
          await onSteerSent?.call();
        }
        continue;
      }
      if (eventName == CanonicalEventTypes.finalAnswer) {
        answers.add(payload);
        if (lifecycle.contains('completed')) {
          return _AutoSteerExecution(
            compactionIds: compactionIds,
            lifecycle: lifecycle,
            answers: answers,
          );
        }
      }
    }
    throw TimeoutException(
      'Timed out waiting for auto compaction and its answer on $sessionId '
      '(lifecycle=$lifecycle, answers=${answers.length})',
      timeout,
    );
  }

  Future<Map<String, dynamic>> executeThink({
    required String sessionId,
    required String requestId,
    required String message,
    required Duration timeout,
  }) async {
    _send(<String, dynamic>{
      'type': 'execute_command',
      'command': 'think',
      'payload': <String, dynamic>{
        'request_id': requestId,
        'session_id': sessionId,
        'message': message,
        'provider_instance_id': 'e2e-provider',
        'model': 'e2e-model',
        'delivery_intent': 'auto',
      },
    });
    return waitForAnswer(sessionId: sessionId, timeout: timeout);
  }

  Future<Map<String, dynamic>> waitForAnswer({
    required String sessionId,
    required Duration timeout,
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final remaining = deadline.difference(DateTime.now());
      final moved = await frames.moveNext().timeout(remaining);
      if (!moved) break;
      final frame =
          jsonDecode(frames.current as String) as Map<String, dynamic>;
      if (frame['type'] != 'device_event') continue;
      final payload = frame['payload'] is Map
          ? Map<String, dynamic>.from(frame['payload'] as Map)
          : <String, dynamic>{};
      if ((payload['session_id'] ?? frame['session_id']) != sessionId) continue;
      final eventName = frame['event']?.toString();
      if (eventName == CanonicalEventTypes.finalAnswer) {
        return payload;
      }
    }
    throw TimeoutException(
      'Timed out waiting for finalAnswer on $sessionId',
      timeout,
    );
  }

  Future<Map<String, dynamic>> sendCompact({
    required String sessionId,
    required String requestId,
    required Duration timeout,
  }) async {
    _send(<String, dynamic>{
      'type': 'protocol_event',
      'event': <String, dynamic>{
        'type': CanonicalEventTypes.sessionCompact,
        'session_id': sessionId,
        'payload': <String, dynamic>{
          'session_id': sessionId,
          'request_id': requestId,
        },
      },
    });

    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final remaining = deadline.difference(DateTime.now());
      final moved = await frames.moveNext().timeout(remaining);
      if (!moved) break;
      final frame =
          jsonDecode(frames.current as String) as Map<String, dynamic>;
      if (frame['type'] != 'device_event') continue;
      if (frame['event'] != CanonicalEventTypes.sessionCompactResult) {
        continue;
      }
      final payload = frame['payload'] is Map
          ? Map<String, dynamic>.from(frame['payload'] as Map)
          : <String, dynamic>{};
      if (payload['session_id'] != sessionId) continue;
      if (payload['request_id'] != requestId) continue;
      return payload;
    }
    throw TimeoutException(
      'Timed out waiting for session.compact_result on $sessionId',
      timeout,
    );
  }

  Future<List<String>> waitForCompactionLifecycle({
    required String sessionId,
    required String compactionId,
    required Duration timeout,
  }) async {
    final order = <String>[];
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      if (order.contains('started') && order.contains('completed')) {
        return order;
      }
      final remaining = deadline.difference(DateTime.now());
      final moved = await frames.moveNext().timeout(remaining);
      if (!moved) break;
      final frame =
          jsonDecode(frames.current as String) as Map<String, dynamic>;
      if (frame['type'] != 'device_event') continue;
      final eventName = frame['event']?.toString();
      if (eventName != CanonicalEventTypes.contextCompactionStarted &&
          eventName != CanonicalEventTypes.contextCompactionCompleted) {
        continue;
      }
      final payload = frame['payload'] is Map
          ? Map<String, dynamic>.from(frame['payload'] as Map)
          : <String, dynamic>{};
      if (payload['session_id'] != sessionId) continue;
      if (payload['compaction_id'] != compactionId) continue;
      if (eventName == CanonicalEventTypes.contextCompactionStarted) {
        order.add('started');
      } else {
        order.add('completed');
      }
    }
    throw TimeoutException(
      'Timed out waiting for compaction lifecycle on $sessionId ($order)',
      timeout,
    );
  }

  Future<Map<String, dynamic>> executeFork({
    required String sessionId,
    required String requestId,
    required String targetMessageId,
    required String targetTurnId,
    required Duration timeout,
  }) async {
    _send(<String, dynamic>{
      'type': 'protocol_event',
      'event': <String, dynamic>{
        'type': CanonicalEventTypes.sessionFork,
        'session_id': sessionId,
        'payload': <String, dynamic>{
          'session_id': sessionId,
          'request_id': requestId,
          'target_message_id': targetMessageId,
          'target_turn_id': targetTurnId,
        },
      },
    });

    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final remaining = deadline.difference(DateTime.now());
      final moved = await frames.moveNext().timeout(remaining);
      if (!moved) break;
      final frame =
          jsonDecode(frames.current as String) as Map<String, dynamic>;
      if (frame['type'] != 'device_event' ||
          frame['event'] != CanonicalEventTypes.sessionForkResult) {
        continue;
      }
      final payload = frame['payload'] is Map
          ? Map<String, dynamic>.from(frame['payload'] as Map)
          : <String, dynamic>{};
      if (payload['request_id'] == requestId) return payload;
    }
    throw TimeoutException(
      'Timed out waiting for session.fork_result on $sessionId',
      timeout,
    );
  }

  Future<Map<String, dynamic>> loadSessionHistory({
    required String sessionId,
    required String requestId,
    required Duration timeout,
  }) async {
    _send(<String, dynamic>{
      'type': 'execute_command',
      'command': 'get_session_history',
      'payload': <String, dynamic>{
        'session_id': sessionId,
        'request_id': requestId,
      },
    });

    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final remaining = deadline.difference(DateTime.now());
      final moved = await frames.moveNext().timeout(remaining);
      if (!moved) break;
      final frame =
          jsonDecode(frames.current as String) as Map<String, dynamic>;
      if (frame['type'] != 'device_event') continue;
      if (frame['event'] != 'session_history') continue;
      final payload = frame['payload'] is Map
          ? Map<String, dynamic>.from(frame['payload'] as Map)
          : <String, dynamic>{};
      if (payload['session_id'] == sessionId) {
        return payload;
      }
    }
    throw TimeoutException(
      'Timed out waiting for session_history on $sessionId',
      timeout,
    );
  }
}

int _unique() =>
    DateTime.now().microsecondsSinceEpoch ^ Random().nextInt(1 << 20);

Future<void> _waitForHealth(int port, String sanadHomePath) async {
  final client = HttpClient();
  final deadline = DateTime.now().add(const Duration(seconds: 25));
  Object? lastError;
  try {
    while (DateTime.now().isBefore(deadline)) {
      try {
        final request = await client.getUrl(
          Uri.parse('http://127.0.0.1:$port/health'),
        );
        authorizeLocalGatewayTestRequest(request, sanadHomePath);
        final response = await request.close();
        final body = await response.transform(utf8.decoder).join();
        if (response.statusCode == 200) {
          final decoded = jsonDecode(body) as Map<String, dynamic>;
          if (decoded['status'] == 'ok') return;
        }
        lastError = StateError('Unexpected health response: $body');
      } catch (error) {
        lastError = error;
      }
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
  } finally {
    client.close(force: true);
  }
  throw StateError(
    'Local daemon health endpoint did not become ready: $lastError',
  );
}
