/// Card 534: the deadline and the answer race on one checkpoint row. One
/// status-checked write (awaiting + no stored decision -> decision_ready)
/// settles who was first; the loser changes nothing. These tests run against
/// the real SessionManager database file under the isolated test Home.
library;

import 'dart:async';

import 'package:sanad_agent/capabilities/runtime/interactive_request_answer.dart';
import 'package:sanad_agent/capabilities/runtime/interactive_user_input.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_checkpoint_store.dart';
import 'package:test/test.dart';

import '../support/isolated_sanad_test_home.dart';

class _RaceBridge extends PlatformRuntimeBridge {
  final Completer<Map<String, dynamic>> decision = Completer();

  @override
  Future<Map<String, dynamic>> requestToolPermission({
    required String sessionId,
    required Map<String, dynamic> payload,
    Duration timeout = const Duration(seconds: 60),
  }) => decision.future;

  @override
  bool cancelPermissionRequest({
    required String requestId,
    String? sessionId,
    String outcome = 'cancelled',
  }) {
    if (!decision.isCompleted) {
      decision.complete({
        'cancelled': true,
        'allowed': false,
        'outcome': outcome,
      });
    }
    return true;
  }
}

void main() {
  useIsolatedSanadTestHome();

  late _RaceBridge bridge;
  late SuspendedCheckpointStore store;
  late InteractiveUserInput input;

  setUp(() {
    bridge = _RaceBridge();
    store = SuspendedCheckpointStore(sessionManager: SessionManager());
    input = InteractiveUserInput(bridge: bridge, checkpointStore: () => store);
  });

  RunCancellationScope makeScope() => RunCancellationScope(
    sessionId: 'race-session',
    runId: 'run-race',
    workItemId: null,
    generation: 1,
  );

  for (final toolName in ['system_ask_user', 'system_request_secret']) {
    final isSecret = toolName == 'system_request_secret';
    final answerDecision = isSecret
        ? const {
            'allowed': true,
            'secret_outcome': 'stored',
            'secret_names': ['DEMO_TOKEN'],
          }
        : const {'answer': 'README.md'};

    test(
      '$toolName: time limit first, later answer refused and unchanged',
      () async {
        final scope = makeScope();
        final asking = input.request(
          toolName: toolName,
          checkpointPrefix: 'race',
          context: ToolContext(
            sessionId: 'race-session',
            toolCallId: 'call-race-$toolName',
            cancellationScope: scope,
          ),
          args: const {},
          fields: const {},
        );
        final requestId = await _requestIdOf(store);
        await scope.cancel(reason: RunCancellationReason.timeout);
        await expectLater(
          asking,
          throwsA(
            isA<InteractiveInputCancelled>().having(
              (e) => e.timedOut,
              'timedOut',
              isTrue,
            ),
          ),
        );

        final settled = await store.getByRequestId(requestId);
        expect(settled, isNotNull, reason: 'the timeout settlement is durable');
        expect(settled!.status, 'decision_ready');
        expect(
          InteractiveRequestAnswer.decisionTimedOut(settled.resolvedDecision!),
          isTrue,
        );
        if (isSecret) {
          expect(
            settled.resolvedDecision!['secret_outcome'],
            'timed_out',
            reason: 'a secret settlement carries the secret outcome key',
          );
        }

        // A later answer cannot claim the settled row or overwrite it.
        final claimed = await store.claimDecision(
          requestId: requestId,
          status: 'decision_ready',
          resolvedDecision: answerDecision,
        );
        expect(claimed, isFalse);
        final after = await store.getByRequestId(requestId);
        expect(after!.status, 'decision_ready');
        expect(
          InteractiveRequestAnswer.decisionTimedOut(after.resolvedDecision!),
          isTrue,
        );
      },
    );

    test(
      '$toolName: answer first, the time limit cannot overwrite it',
      () async {
        final scope = makeScope();
        final asking = input.request(
          toolName: toolName,
          checkpointPrefix: 'race',
          context: ToolContext(
            sessionId: 'race-session',
            toolCallId: 'call-race-$toolName',
            cancellationScope: scope,
          ),
          args: const {},
          fields: const {},
        );
        final requestId = await _requestIdOf(store);
        // Mirror the live admission order: claim first, then complete waiter.
        final claimed = await store.claimDecision(
          requestId: requestId,
          status: 'decision_ready',
          resolvedDecision: answerDecision,
        );
        expect(claimed, isTrue);
        bridge.decision.complete(answerDecision);
        expect(await asking, answerDecision);

        await scope.cancel(reason: RunCancellationReason.timeout);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        final row = await store.getByRequestId(requestId);
        expect(row!.status, 'decision_ready');
        expect(row.resolvedDecision, answerDecision);
        final timeoutClaim = await store.claimDecision(
          requestId: requestId,
          status: 'decision_ready',
          resolvedDecision: InteractiveRequestAnswer.timedOutDecision(toolName),
        );
        expect(timeoutClaim, isFalse);
        expect(
          (await store.getByRequestId(requestId))!.resolvedDecision,
          answerDecision,
        );
      },
    );
  }

  test('a stored decision on an awaiting row is never overwritten', () async {
    final manager = SessionManager();
    final now = DateTime.now();
    SuspendedCheckpoint row(String id, Map<String, dynamic> decision) =>
        SuspendedCheckpoint(
          checkpointId: 'cp-$id',
          sessionId: 'race-session',
          requestId: id,
          toolCallId: 'call-$id',
          toolName: 'system_ask_user',
          status: 'awaiting_permission',
          toolArguments: const {},
          permissionPayload: const {},
          resolvedDecision: decision,
          createdAt: now,
          updatedAt: now,
        );
    manager.saveSuspendedCheckpoint(
      row('req-stored-answer', const {'answer': 'README.md'}),
    );
    manager.saveSuspendedCheckpoint(
      row('req-stored-timeout', const {
        'cancelled': true,
        'outcome': 'timed_out',
      }),
    );

    expect(
      manager.claimSuspendedCheckpointDecision(
        requestId: 'req-stored-answer',
        status: 'decision_ready',
        resolvedDecision: const {'cancelled': true, 'outcome': 'timed_out'},
      ),
      isFalse,
      reason: 'the time limit must not overwrite a stored answer',
    );
    expect(
      manager.claimSuspendedCheckpointDecision(
        requestId: 'req-stored-timeout',
        status: 'decision_ready',
        resolvedDecision: const {'answer': 'too late'},
      ),
      isFalse,
      reason: 'a late answer must not overwrite a stored timeout',
    );
    expect(
      manager
          .getSuspendedCheckpointByRequestId('req-stored-answer')!
          .resolvedDecision,
      const {'answer': 'README.md'},
    );
    expect(
      manager
          .getSuspendedCheckpointByRequestId('req-stored-timeout')!
          .resolvedDecision,
      const {'cancelled': true, 'outcome': 'timed_out'},
    );
  });
}

Future<String> _requestIdOf(SuspendedCheckpointStore store) async {
  for (var i = 0; i < 200; i++) {
    final rows = await store.listAwaitingPermission();
    if (rows.isNotEmpty) return rows.single.requestId;
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  throw StateError('checkpoint was never saved');
}
