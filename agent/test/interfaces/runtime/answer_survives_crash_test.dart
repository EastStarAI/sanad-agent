import 'dart:async';
import 'dart:convert';

import 'package:logging/logging.dart';
import 'package:mockito/mockito.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/permissions/workspace_policy_store.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/runtime/interactive_user_input.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/capabilities/runtime/runtime_context_builder.dart';
import 'package:sanad_agent/capabilities/secrets/secret_acquisition.dart';
import 'package:sanad_agent/capabilities/secrets/user_secret_vault.dart';
import 'package:sanad_agent/capabilities/skills/skill_load_service.dart';
import 'package:sanad_agent/capabilities/skills/skill_registry.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/tools/tool_execution_outcome.dart';
import 'package:sanad_agent/core/auth/secret_vault.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_rate_limiter.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/core/sanad_home/sanad_home_bootstrap.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/runtime/machine_entry_appender.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/session_execution_state_coordinator.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/background_card_answer_coordinator.dart';
import 'package:sanad_agent/interfaces/runtime/background_result_delivery.dart';
import 'package:sanad_agent/interfaces/runtime/background_task_restart_reconciler.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/session_queue_coordinator.dart';
import 'package:sanad_agent/interfaces/runtime/session_startup_recovery_coordinator.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_checkpoint_store.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_resume_service.dart';
import 'package:test/test.dart';

import '../../support/isolated_sanad_test_home.dart';
import '../../support/memory_agent_secret_store.dart';
import '../interfaces_test.mocks.dart';

/// Task 777 round 5: an answered wait survives a crash right after every
/// durable checkpoint write. One parameterised test drives each row of the
/// task table's crash matrix, then starts the real startup recovery on the
/// same database.
void main() {
  useIsolatedSanadTestHome();

  test(
    'an answered wait survives a crash after every durable checkpoint write',
    () async {
      await SanadHomeBootstrap.identity().prepare();
      final cases = _buildCases();
      final failures = <String>[];
      for (final scenario in cases) {
        try {
          await _runScenario(scenario);
        } catch (error, stackTrace) {
          final head = stackTrace
              .toString()
              .split('\n')
              .take(3)
              .map((line) => '    $line')
              .join('\n');
          failures.add('${scenario.name}: $error\n$head');
        } finally {
          await SecretVaults.closeAll();
          await getIt.reset();
          SessionManager.resetForTesting();
        }
      }
      expect(
        failures,
        isEmpty,
        reason:
            'Crash-after-write rows that failed (${failures.length} of '
            '${cases.length}):\n${failures.join('\n')}',
      );
    },
  );

  test(
    'a stale answered checkpoint with its result in history is removed at startup',
    () async {
      await SanadHomeBootstrap.identity().prepare();
      await getIt.reset();
      getIt.allowReassignment = true;
      SessionManager.resetForTesting();
      final state = AgentStateDatabase.inMemory();
      try {
        getIt.registerSingleton<AgentStateDatabase>(state);
        state.db.execute('''
          INSERT INTO sessions (session_id, model, created_at, updated_at)
          VALUES ('$_sessionId', 'model-a', '2026-12-24', '2026-12-24')
        ''');
        final persisted = PersistedRuntimeStateRepository.fromState(state);
        getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
        final sessionManager = SessionManager();
        getIt.registerSingleton<SessionManager>(sessionManager);
        final scenario = _dummyScenario('shell_execute');
        sessionManager.saveSessionHistory(_sessionId, [
          Message(role: MessageRole.user, content: 'run the tool'),
          Message(
            role: MessageRole.assistant,
            toolCalls: [
              ToolCall(
                id: _toolCallId,
                name: 'shell_execute',
                arguments: _toolArgumentsFor(scenario),
              ),
            ],
          ),
          Message(
            role: MessageRole.tool,
            toolCallId: _toolCallId,
            content: 'hello',
            metadata: const {'tool_call_id': _toolCallId, 'is_error': false},
          ),
        ]);
        await _seedCheckpoint(
          state,
          status: 'decision_ready',
          requestId: _requestId,
          toolCallId: _toolCallId,
          toolName: 'shell_execute',
          arguments: _toolArgumentsFor(scenario),
          resolvedDecision: const {'allowed': true, 'scope': 'once'},
        );
        await _seedWorkItem(
          persisted,
          state: SessionWorkState.waiting,
          toolCallId: _toolCallId,
        );

        final recovery = await _RecoveryHarness.start(state);
        await recovery.recover();

        expect(
          recovery.decisionResumes,
          isEmpty,
          reason:
              'the result is already durable, so the stale checkpoint must '
              'not be resumed again',
        );
        expect(recovery.restoredTurnIsResume, isEmpty);
        expect(
          _checkpointByRequest(state, _requestId),
          isNull,
          reason: 'a checkpoint whose result is in history is removed at startup',
        );
        final toolRows = recovery.sessionManager
            .getMessages(_sessionId)
            .where(
              (message) =>
                  message.role == MessageRole.tool &&
                  message.toolCallId == _toolCallId,
            )
            .toList();
        expect(toolRows, hasLength(1));
      } finally {
        await getIt.reset();
        SessionManager.resetForTesting();
        state.dispose();
      }
    },
  );

  test(
    'a crash after the vault write before the decision update reports unconfirmed',
    () async {
      await SanadHomeBootstrap.identity().prepare();
      await getIt.reset();
      getIt.allowReassignment = true;
      SessionManager.resetForTesting();
      final state = AgentStateDatabase.inMemory();
      SecretVaults? vaults;
      try {
        getIt.registerSingleton<AgentStateDatabase>(state);
        state.db.execute('''
          INSERT INTO sessions (session_id, model, created_at, updated_at)
          VALUES ('$_sessionId', 'model-a', '2026-12-24', '2026-12-24')
        ''');
        final persisted = PersistedRuntimeStateRepository.fromState(state);
        getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
        final sessionManager = SessionManager();
        getIt.registerSingleton<SessionManager>(sessionManager);
        vaults = await SecretVaults.open(store: MemoryAgentSecretStore());
        final crashStore = _CrashAfterVaultStore(
          sessionManager: sessionManager,
        );
        getIt.registerSingleton<SuspendedCheckpointStore>(crashStore);
        final bridge = PlatformRuntimeBridge(
          secretAcquisition: SecretAcquisition(
            vault: UserSecretVault(vaults: () => vaults),
          ),
        );
        bridge.attachResponseSink((_) {});
        final input = InteractiveUserInput(
          bridge: bridge,
          checkpointStore: () => crashStore,
        );
        const scenario = _Scenario(
          'after vault crash',
          phase: 'liveClaim',
          placement: _Placement.foreground,
          answer: 'secret_submit',
        );
        await _seedHistory(
          sessionManager,
          toolName: SecretToolNames.request,
          toolCallId: _toolCallId,
          arguments: _toolArgumentsFor(scenario),
        );
        await _seedWorkItem(persisted, toolCallId: _toolCallId);
        final setupFailure = _capture(
          input.request(
            toolName: SecretToolNames.request,
            checkpointPrefix: 'card',
            context: ToolContext(
              sessionId: _sessionId,
              toolCallId: _toolCallId,
            ),
            args: _toolArgumentsFor(scenario),
            fields: _toolArgumentsFor(scenario),
          ),
        );
        await _pumpUntil(
          () => bridge
              .pendingPermissionRequestIdsForSession(_sessionId)
              .isNotEmpty,
          reason: 'live secret pending not registered',
        );
        final requestId = bridge
            .pendingPermissionRequestIdsForSession(_sessionId)
            .single;
        Object? answerFailure;
        try {
          await bridge.handlePermissionResponse(
            _answerEvent(requestId, 'secret_submit'),
          );
        } catch (error) {
          answerFailure = error;
        }
        expect(answerFailure, isA<_Crash>());
        bridge.cancelPermissionRequest(
          requestId: requestId,
          sessionId: _sessionId,
        );
        await _pumpTurns(20);
        unawaited(setupFailure);
        final afterCrash = _checkpointByRequest(state, requestId);
        expect(
          afterCrash?.resolvedDecision?[SecretAcquisition.outcomeKey],
          'not_saved',
        );
        expect(vaults.custom.read('DEMO_TOKEN'), isNotNull);
        final recovery = await _RecoveryHarness.start(state, vaults: vaults);
        await recovery.recover();
        final output = recovery.decisionResumes.single.forcedOutput;
        expect(output, contains('"status":"not_confirmed"'));
        expect(output, contains('could not be confirmed as saved'));
        expect(output, isNot(contains('"status":"stored"')));
        expect(output, isNot(contains('"status":"not_saved"')));
      } finally {
        await SecretVaults.closeAll();
        await getIt.reset();
        SessionManager.resetForTesting();
        state.dispose();
      }
    },
  );

  test(
    'a waiting card survives startup when history only holds its move notice',
    () async {
      await SanadHomeBootstrap.identity().prepare();
      await getIt.reset();
      getIt.allowReassignment = true;
      SessionManager.resetForTesting();
      final state = AgentStateDatabase.inMemory();
      try {
        getIt.registerSingleton<AgentStateDatabase>(state);
        state.db.execute('''
          INSERT INTO sessions (session_id, model, created_at, updated_at)
          VALUES ('$_sessionId', 'model-a', '2026-12-24', '2026-12-24')
        ''');
        final persisted = PersistedRuntimeStateRepository.fromState(state);
        getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
        final sessionManager = SessionManager();
        getIt.registerSingleton<SessionManager>(sessionManager);
        final scenario = _dummyScenario('shell_execute');
        sessionManager.saveSessionHistory(_sessionId, [
          Message(role: MessageRole.user, content: 'run in background'),
          Message(
            role: MessageRole.assistant,
            toolCalls: [
              ToolCall(
                id: _toolCallId,
                name: 'shell_execute',
                arguments: _toolArgumentsFor(scenario),
              ),
            ],
          ),
          Message(
            role: MessageRole.tool,
            toolCallId: _toolCallId,
            content:
                'partial\nStill running in the background as task $_taskId. '
                'The result will arrive in this conversation by itself.',
            metadata: const {'tool_call_id': _toolCallId, 'is_error': false},
          ),
        ]);
        await _seedCheckpoint(
          state,
          status: 'awaiting_permission',
          requestId: _requestId,
          toolCallId: _toolCallId,
          toolName: 'shell_execute',
          arguments: _toolArgumentsFor(scenario),
        );
        await _seedBackgroundTask(
          persisted,
          toolCallId: _toolCallId,
          toolName: 'shell_execute',
        );

        final recovery = await _RecoveryHarness.start(state);
        await recovery.recover();

        final checkpoint = _checkpointByRequest(state, _requestId);
        expect(
          checkpoint?.status,
          'awaiting_permission',
          reason: 'a move notice is not an outcome and must keep its card',
        );
        final task = recovery.persisted.backgroundTasks.findTask(_taskId);
        expect(task?.status, BackgroundToolTaskStatus.awaitingUser);
      } finally {
        await getIt.reset();
        SessionManager.resetForTesting();
        state.dispose();
      }
    },
  );

  // Card 534: a timeout settlement written before the stop (decision_ready)
  // is delivered once by startup resume; a deadline that passed while the
  // Agent was off settles the same way at startup.
  for (final toolName in ['system_ask_user', SecretToolNames.request]) {
    final isSecret = toolName == SecretToolNames.request;
    final timedOutDecision = <String, dynamic>{
      'cancelled': true,
      'allowed': false,
      'outcome': 'timed_out',
      if (isSecret) SecretAcquisition.outcomeKey: 'timed_out',
    };

    test(
      'stop between the $toolName timeout write and delivery resumes timed '
      'out exactly once after restart',
      () async {
        await SanadHomeBootstrap.identity().prepare();
        await getIt.reset();
        getIt.allowReassignment = true;
        SessionManager.resetForTesting();
        final state = AgentStateDatabase.inMemory();
        try {
          getIt.registerSingleton<AgentStateDatabase>(state);
          state.db.execute('''
            INSERT INTO sessions (session_id, model, created_at, updated_at)
            VALUES ('$_sessionId', 'model-a', '2026-12-24', '2026-12-24')
          ''');
          final persisted = PersistedRuntimeStateRepository.fromState(state);
          getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
          final sessionManager = SessionManager();
          getIt.registerSingleton<SessionManager>(sessionManager);
          await _seedHistory(
            sessionManager,
            toolName: toolName,
            toolCallId: _toolCallId,
          );
          await _seedWorkItem(
            persisted,
            state: SessionWorkState.waiting,
            toolCallId: _toolCallId,
          );
          await _seedCheckpoint(
            state,
            status: 'decision_ready',
            requestId: _requestId,
            toolCallId: _toolCallId,
            toolName: toolName,
            arguments: _toolArgumentsFor(_dummyScenario(toolName)),
            resolvedDecision: timedOutDecision,
          );

          final recovery = await _RecoveryHarness.start(state);
          await recovery.recover();

          expect(recovery.decisionResumes, hasLength(1));
          final output = recovery.decisionResumes.single.forcedOutput;
          if (isSecret) {
            expect(output, contains('"status":"timed_out"'));
          } else {
            expect(output, contains('timed out'));
          }
          recovery.expectNoOpenWait();

          await recovery.recover();
          expect(
            recovery.decisionResumes,
            hasLength(1),
            reason: 'the timed-out outcome is delivered exactly once',
          );
        } finally {
          await getIt.reset();
          SessionManager.resetForTesting();
          state.dispose();
        }
      },
    );

    test(
      'a $toolName whose time ran out while the Agent was off settles timed '
      'out at startup; with time left it stays open',
      () async {
        for (final expired in [true, false]) {
          await SanadHomeBootstrap.identity().prepare();
          await getIt.reset();
          getIt.allowReassignment = true;
          SessionManager.resetForTesting();
          final state = AgentStateDatabase.inMemory();
          try {
            getIt.registerSingleton<AgentStateDatabase>(state);
            state.db.execute('''
              INSERT INTO sessions (session_id, model, created_at, updated_at)
              VALUES ('$_sessionId', 'model-a', '2026-12-24', '2026-12-24')
            ''');
            final persisted = PersistedRuntimeStateRepository.fromState(state);
            getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
            final sessionManager = SessionManager();
            getIt.registerSingleton<SessionManager>(sessionManager);
            final scenario = _dummyScenario(toolName);
            sessionManager.saveSessionHistory(_sessionId, [
              Message(role: MessageRole.user, content: 'ask in background'),
              Message(
                role: MessageRole.assistant,
                toolCalls: [
                  ToolCall(
                    id: _toolCallId,
                    name: toolName,
                    arguments: _toolArgumentsFor(scenario),
                  ),
                ],
              ),
              Message(
                role: MessageRole.tool,
                toolCallId: _toolCallId,
                content:
                    'partial\nStill running in the background as task $_taskId. '
                    'The result will arrive in this conversation by itself.',
                metadata: const {'tool_call_id': _toolCallId, 'is_error': false},
              ),
            ]);
            await _seedCheckpoint(
              state,
              status: 'awaiting_permission',
              requestId: _requestId,
              toolCallId: _toolCallId,
              toolName: toolName,
              arguments: _toolArgumentsFor(scenario),
            );
            await _seedBackgroundTask(
              persisted,
              toolCallId: _toolCallId,
              toolName: toolName,
              deadlineAt: expired
                  ? DateTime.now().toUtc().subtract(
                      const Duration(minutes: 1),
                    )
                  : DateTime.now().toUtc().add(const Duration(hours: 1)),
            );

            final recovery = await _RecoveryHarness.start(state);
            getIt.registerSingleton<PlatformRuntimeBridge>(recovery.bridge);
            await recovery.recover();

            if (expired) {
              expect(recovery.decisionResumes, hasLength(1));
              final output = recovery.decisionResumes.single.forcedOutput;
              if (isSecret) {
                expect(output, contains('"status":"timed_out"'));
              } else {
                expect(output, contains('timed out'));
              }
              recovery.expectNoOpenWait();
              expect(
                recovery.responses.map((response) => response.message.metadata),
                contains(
                  containsPair('canonical_payload', {
                    'session_id': _sessionId,
                    'request_id': _requestId,
                    'outcome': 'timed_out',
                  }),
                ),
              );
              // A client may reconnect after startup's broadcast and still
              // hold the card. Its late response must also resolve that card.
              recovery.responses.clear();
              final late = await recovery.answerThroughBridge(
                _requestId,
                'too late',
              );
              expect(late.errorCode, 'ALREADY_RESOLVED');
              expect(
                recovery.responses.map((response) => response.message.metadata),
                contains(
                  containsPair('canonical_payload', {
                    'session_id': _sessionId,
                    'request_id': _requestId,
                    'outcome': 'already_resolved',
                  }),
                ),
              );
              expect(recovery.decisionResumes, hasLength(1));
            } else {
              expect(
                recovery.decisionResumes,
                isEmpty,
                reason: 'a card whose time is not over stays open',
              );
              expect(
                _checkpointByRequest(state, _requestId)?.status,
                'awaiting_permission',
              );
            }
          } finally {
            await getIt.reset();
            SessionManager.resetForTesting();
            state.dispose();
          }
        }
      },
    );
  }

  test(
    'two expired moved questions of one conversation resume one after the '
    'other; another conversation resumes in parallel and nothing waits',
    () async {
      await SanadHomeBootstrap.identity().prepare();
      await getIt.reset();
      getIt.allowReassignment = true;
      SessionManager.resetForTesting();
      final state = AgentStateDatabase.inMemory();
      try {
        getIt.registerSingleton<AgentStateDatabase>(state);
        state.db.execute('''
          INSERT INTO sessions (session_id, model, created_at, updated_at)
          VALUES ('$_sessionId', 'model-a', '2026-12-24', '2026-12-24')
        ''');
        state.db.execute('''
          INSERT INTO sessions (session_id, model, created_at, updated_at)
          VALUES ('session-other-534', 'model-a', '2026-12-24', '2026-12-24')
        ''');
        final persisted = PersistedRuntimeStateRepository.fromState(state);
        getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
        final sessionManager = SessionManager();
        getIt.registerSingleton<SessionManager>(sessionManager);
        final scenario = _dummyScenario('system_ask_user');
        final args = _toolArgumentsFor(scenario);
        Message moveNotice(String call, String task) => Message(
          role: MessageRole.tool,
          toolCallId: call,
          content:
              'partial\nStill running in the background as task $task. '
              'The result will arrive in this conversation by itself.',
          metadata: {'tool_call_id': call, 'is_error': false},
        );
        sessionManager.saveSessionHistory(_sessionId, [
          Message(role: MessageRole.user, content: 'ask twice'),
          Message(
            role: MessageRole.assistant,
            toolCalls: [
              ToolCall(id: 'call-a1', name: 'system_ask_user', arguments: args),
              ToolCall(id: 'call-a2', name: 'system_ask_user', arguments: args),
            ],
          ),
          moveNotice('call-a1', 'task-a1'),
          moveNotice('call-a2', 'task-a2'),
        ]);
        sessionManager.saveSessionHistory('session-other-534', [
          Message(role: MessageRole.user, content: 'ask elsewhere'),
          Message(
            role: MessageRole.assistant,
            toolCalls: [
              ToolCall(id: 'call-b1', name: 'system_ask_user', arguments: args),
            ],
          ),
          moveNotice('call-b1', 'task-b1'),
        ]);
        final now = DateTime.utc(2026, 12, 24);
        final expiredAt = DateTime.now().toUtc().subtract(
          const Duration(minutes: 1),
        );
        Future<void> seedCard(
          String session,
          String call,
          String task,
          String request,
          int minute, {
          Map<String, dynamic>? decision,
          DateTime? deadlineAt,
        }) async {
          final created = now.add(Duration(minutes: minute));
          SessionDB.fromState(state).saveSuspendedCheckpoint(
            SuspendedCheckpoint(
              checkpointId: 'cp-$request',
              sessionId: session,
              requestId: request,
              toolCallId: call,
              toolName: 'system_ask_user',
              status: decision == null
                  ? 'awaiting_permission'
                  : 'decision_ready',
              toolArguments: args,
              permissionPayload: {
                'request_id': request,
                'tool_name': 'system_ask_user',
                'tool_call_id': call,
                'session_id': session,
                ...args,
              },
              resolvedDecision: decision,
              createdAt: created,
              updatedAt: created,
            ),
          );
          persisted.backgroundTasks.insertTask(
            BackgroundToolTaskRecord(
              taskId: task,
              sessionId: session,
              toolCallId: call,
              toolName: 'system_ask_user',
              runId: 'run-$task',
              generation: 1,
              status: BackgroundToolTaskStatus.awaitingUser,
              movedAt: created,
              deadlineAt: deadlineAt,
              createdAt: created,
              updatedAt: created,
            ),
          );
        }

        await seedCard(
          _sessionId,
          'call-a1',
          'task-a1',
          'req-a1',
          1,
          deadlineAt: expiredAt,
        );
        await seedCard(
          _sessionId,
          'call-a2',
          'task-a2',
          'req-a2',
          2,
          deadlineAt: expiredAt,
        );
        await seedCard(
          'session-other-534',
          'call-b1',
          'task-b1',
          'req-b1',
          3,
          decision: const {'answer': 'other answer'},
        );

        final gate = Completer<void>();
        final recovery = await _RecoveryHarness.start(state, resumeGate: gate);
        await recovery.coordinator.restorePersistedState();
        await _pumpUntil(
          () => recovery.resumeEvents.contains('start:call-a1'),
          reason: 'first expired card did not start',
        );
        await _pumpUntil(
          () => recovery.resumeEvents.contains('start:call-b1'),
          reason: 'the other conversation did not resume in parallel',
        );
        await _pumpTurns(40);
        expect(
          recovery.resumeEvents,
          isNot(contains('start:call-a2')),
          reason: 'one conversation resumes its cards one after the other',
        );
        gate.complete();
        await recovery.reconciler.deliverSettled();
        await _pumpUntil(
          () => recovery.decisionResumes.length == 3,
          reason: 'all three cards did not resume',
        );
        await _pumpTurns(80);

        expect(
          recovery.resumeEvents.indexOf('end:call-a1'),
          lessThan(recovery.resumeEvents.indexOf('start:call-a2')),
        );
        final byCall = {
          for (final r in recovery.decisionResumes) r.toolCallId: r,
        };
        expect(byCall.keys, {'call-a1', 'call-a2', 'call-b1'});
        for (final call in ['call-a1', 'call-a2']) {
          expect(byCall[call]!.forcedOutput, contains('timed out'));
          expect(
            byCall[call]!.forcedErrorCode,
            ToolResultErrorCode.timedOut,
            reason: 'a stored timeout records timedOut like the live one',
          );
        }
        expect(byCall['call-b1']!.forcedOutput, contains('other answer'));
        recovery.expectNoOpenWait();
        expect(_checkpointByRequest(state, 'req-b1'), isNull);
      } finally {
        await getIt.reset();
        SessionManager.resetForTesting();
        state.dispose();
      }
    },
  );
}

const _sessionId = 'session-answer-crash';
const _workItemId = 'work-answer-crash';
const _requestId = 'req-answer-crash';
const _toolCallId = 'call-answer-crash';
const _taskId = 'task-answer-crash';
const _secretValue = 'r5-secret-value-should-never-enter-checkpoint';
const _secretFields = [
  {
    'name': 'DEMO_TOKEN',
    'label': 'Token',
    'masked': true,
    'required': true,
  },
];

enum _Placement { foreground, background, movedRunning }

class _Scenario {
  const _Scenario(
    this.name, {
    required this.phase,
    required this.placement,
    this.answer = '',
    this.recoveryAction = 'answer',
    this.withProgress = false,
  });

  final String name;
  final String phase;
  final _Placement placement;
  final String answer;
  final String recoveryAction;
  final bool withProgress;
}

List<_Scenario> _buildCases() {
  final cases = <_Scenario>[];
  void add(
    String phase,
    _Placement placement, {
    String answer = '',
    String action = 'answer',
    String? label,
    bool withProgress = false,
  }) {
    final name =
        label ??
        '$phase · ${placement.name}'
            '${answer.isEmpty ? '' : ' · $answer'}'
            '${action == 'answer' ? '' : ' · $action'}'
            '${withProgress ? ' · progress' : ''}';
    cases.add(
      _Scenario(
        name,
        phase: phase,
        placement: placement,
        answer: answer,
        recoveryAction: action,
        withProgress: withProgress,
      ),
    );
  }

  // awaiting_permission live writers: crash right after the save.
  add(
    'livePermissionSave',
    _Placement.foreground,
    label: 'awaiting_permission live PermissionManager save · fg · recover allow',
  );
  add(
    'livePermissionSave',
    _Placement.foreground,
    answer: 'deny',
    label: 'awaiting_permission live PermissionManager save · fg · recover deny',
  );
  add(
    'livePermissionSave',
    _Placement.background,
    answer: 'allow',
    label: 'awaiting_permission live PermissionManager save · moved-waiting · recover allow',
  );
  add(
    'livePermissionSave',
    _Placement.background,
    answer: 'deny',
    label: 'awaiting_permission live PermissionManager save · background · recover deny',
  );
  add(
    'livePermissionSave',
    _Placement.background,
    action: 'cancel',
    label: 'awaiting_permission live PermissionManager save · background · recover Cancel',
  );
  add(
    'liveInteractiveSave',
    _Placement.foreground,
    answer: 'question',
    label: 'awaiting_permission live InteractiveUserInput save · fg · question',
  );
  add(
    'liveInteractiveSave',
    _Placement.background,
    answer: 'question',
    action: 'cancel',
    label: 'awaiting_permission live InteractiveUserInput save · moved-waiting · question Cancel',
  );
  add(
    'liveInteractiveSave',
    _Placement.foreground,
    answer: 'secret_skip',
    label: 'awaiting_permission live InteractiveUserInput save · fg · secret skip',
  );
  add(
    'liveInteractiveSave',
    _Placement.foreground,
    answer: 'secret_submit',
    label: 'awaiting_permission live InteractiveUserInput save · fg · secret submit',
  );
  add(
    'liveInteractiveSave',
    _Placement.background,
    answer: 'secret_submit',
    action: 'cancel',
    label: 'awaiting_permission live InteractiveUserInput save · background · secret submit Cancel',
  );

  // decision_ready live claim: every answer, foreground and moved/background.
  for (final placement in [_Placement.foreground, _Placement.background]) {
    for (final answer in [
      'allow',
      'deny',
      'question',
      'secret_skip',
      'secret_submit',
    ]) {
      add('liveClaim', placement, answer: answer);
    }
  }

  // Successful live InteractiveUserInput answer then crash before the tool
  // result transaction; the checkpoint must still own the answer.
  for (final placement in [_Placement.foreground, _Placement.background]) {
    for (final answer in ['question', 'secret_skip', 'secret_submit']) {
      add('liveInteractiveSuccess', placement, answer: answer);
    }
  }

  // decision_ready restored claim: every answer, foreground and background.
  for (final placement in [_Placement.foreground, _Placement.background]) {
    for (final answer in [
      'allow',
      'deny',
      'question',
      'secret_skip',
      'secret_submit',
    ]) {
      add('restoredClaim', placement, answer: answer);
    }
  }

  // Restored fallback claim when no persisted state repository is available.
  for (final answer in ['allow', 'deny', 'question']) {
    add(
      'restoredFallbackClaim',
      _Placement.foreground,
      answer: answer,
      label: 'decision_ready restored fallback claim · fg · $answer',
    );
  }

  // executing_tool: live mark, restored mark, and a started command with
  // persisted shell progress.
  add(
    'liveExecuting',
    _Placement.foreground,
    answer: 'allow',
    label: 'executing_tool live PermissionManager mark · fg · allow',
  );
  add(
    'liveExecuting',
    _Placement.background,
    answer: 'allow',
    label: 'executing_tool live PermissionManager mark · moved-waiting · allow',
  );
  add(
    'liveExecuting',
    _Placement.movedRunning,
    answer: 'allow',
    label: 'executing_tool live PermissionManager mark · moved-running · allow',
  );
  add(
    'restoredExecuting',
    _Placement.foreground,
    answer: 'allow',
    label: 'executing_tool restored SuspendedResumeService mark · fg · allow',
  );
  add(
    'restoredExecuting',
    _Placement.background,
    answer: 'allow',
    label: 'executing_tool restored SuspendedResumeService mark · moved-waiting · allow',
  );
  add(
    'restoredExecuting',
    _Placement.movedRunning,
    answer: 'allow',
    label: 'executing_tool restored SuspendedResumeService mark · moved-running · allow',
  );
  add(
    'executingProgress',
    _Placement.foreground,
    answer: 'allow',
    label: 'executing_tool with saved shell progress · fg · started command interrupted once',
  );

  // Legacy approved/denied rows written by older builds.
  add(
    'legacyApproved',
    _Placement.foreground,
    label: 'legacy approved row · fg · retired and treated as started',
  );
  add(
    'legacyApproved',
    _Placement.background,
    label: 'legacy approved row · background · interrupted once',
  );
  add(
    'legacyApproved',
    _Placement.movedRunning,
    label: 'legacy approved row · moved-running · interrupted once',
  );
  add(
    'legacyDenied',
    _Placement.foreground,
    label: 'legacy denied row · fg · refusal once',
  );
  add(
    'legacyDenied',
    _Placement.background,
    label: 'legacy denied row · background · refusal once',
  );

  return cases;
}

Future<void> _runScenario(_Scenario scenario) async {
  await getIt.reset();
  getIt.allowReassignment = true;
  SessionManager.resetForTesting();

  final state = AgentStateDatabase.inMemory();
  SecretVaults? vaults;
  _ProbingSecretStore? secretStore;
  try {
    getIt.registerSingleton<AgentStateDatabase>(state);
    state.db.execute('''
      INSERT INTO sessions (session_id, model, created_at, updated_at)
      VALUES ('$_sessionId', 'model-a', '2026-12-24', '2026-12-24')
    ''');
    final persisted = PersistedRuntimeStateRepository.fromState(state);
    getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
    SessionManager.resetForTesting();
    final sessionManager = SessionManager();
    getIt.registerSingleton<SessionManager>(sessionManager);

    if (_needsVault(scenario)) {
      secretStore = _ProbingSecretStore();
      vaults = await SecretVaults.open(store: secretStore);
    }

    switch (scenario.phase) {
      case 'livePermissionSave':
        await _runLivePermissionSave(scenario, state, persisted, sessionManager);
      case 'liveInteractiveSave':
        await _runLiveInteractiveSave(
          scenario,
          state,
          persisted,
          sessionManager,
          vaults,
        );
      case 'liveClaim':
        await _runLiveClaim(
          scenario,
          state,
          persisted,
          sessionManager,
          vaults,
        );
      case 'liveInteractiveSuccess':
        await _runLiveInteractiveSuccess(
          scenario,
          state,
          persisted,
          sessionManager,
          vaults,
          secretStore,
        );
      case 'liveExecuting':
        await _runLiveExecuting(
          scenario,
          state,
          persisted,
          sessionManager,
          vaults,
        );
      case 'restoredClaim':
        await _runRestoredClaim(
          scenario,
          state,
          persisted,
          sessionManager,
          vaults,
        );
      case 'restoredFallbackClaim':
        await _runRestoredFallbackClaim(
          scenario,
          state,
          persisted,
          sessionManager,
        );
      case 'restoredExecuting':
        await _runRestoredExecuting(
          scenario,
          state,
          persisted,
          sessionManager,
        );
      case 'executingProgress':
        await _runExecutingProgress(scenario, state, persisted, sessionManager);
      case 'legacyApproved':
        await _runLegacyApproved(scenario, state, persisted, sessionManager);
      case 'legacyDenied':
        await _runLegacyDenied(scenario, state, persisted, sessionManager);
      default:
        throw StateError('unknown phase ${scenario.phase}');
    }
  } finally {
    state.dispose();
  }
}

bool _needsVault(_Scenario scenario) {
  if (scenario.answer.startsWith('secret')) return true;
  if (scenario.phase == 'liveExecuting' ||
      scenario.phase == 'restoredExecuting' ||
      scenario.phase == 'liveClaim' ||
      scenario.phase == 'livePermissionSave') {
    // Live claim uses the bridge; only secret answers touch the vault.
    return scenario.answer.startsWith('secret');
  }
  return false;
}

String _toolNameFor(_Scenario scenario) {
  if (scenario.phase == 'livePermissionSave' ||
      scenario.phase == 'restoredFallbackClaim' ||
      scenario.phase == 'legacyApproved' ||
      scenario.phase == 'legacyDenied') {
    return 'shell_execute';
  }
  switch (scenario.answer) {
    case 'question':
      return 'system_ask_user';
    case 'secret_skip':
    case 'secret_submit':
      return SecretToolNames.request;
    default:
      if (scenario.phase == 'restoredClaim' ||
          scenario.phase == 'liveClaim' ||
          scenario.phase == 'liveExecuting' ||
          scenario.phase == 'restoredExecuting' ||
          scenario.phase == 'executingProgress') {
        return 'shell_execute';
      }
      return 'shell_execute';
  }
}

String _effectiveAnswer(_Scenario scenario) {
  if (scenario.phase == 'livePermissionSave' ||
      scenario.phase == 'restoredFallbackClaim' ||
      scenario.phase == 'liveExecuting' ||
      scenario.phase == 'restoredExecuting' ||
      scenario.phase == 'executingProgress' ||
      scenario.phase == 'legacyApproved' ||
      scenario.phase == 'legacyDenied') {
    return scenario.answer.isEmpty ? 'allow' : scenario.answer;
  }
  if (scenario.phase == 'liveInteractiveSave') return scenario.answer;
  return scenario.answer.isEmpty ? 'allow' : scenario.answer;
}

Map<String, dynamic> _toolArgumentsFor(_Scenario scenario) {
  final tool = _toolNameFor(scenario);
  if (tool == 'system_ask_user') {
    return const {
      'questions': [
        {'question': 'Which file?', 'options': <String>[]},
      ],
    };
  }
  if (tool == SecretToolNames.request) {
    return const {'reason': 'Connect to the demo database', 'fields': _secretFields};
  }
  return const {'command': 'echo hello'};
}

Map<String, dynamic> _permissionPayloadFor(
  _Scenario scenario, {
  required String requestId,
  required String toolCallId,
}) {
  final tool = _toolNameFor(scenario);
  final args = _toolArgumentsFor(scenario);
  return {
    'request_id': requestId,
    'tool_name': tool,
    'tool_call_id': toolCallId,
    'session_id': _sessionId,
    ...args,
  };
}

Map<String, dynamic> _sanitizedDecisionFor(
  _Scenario scenario, {
  required String answer,
}) {
  final tool = _toolNameFor(scenario);
  if (tool == SecretToolNames.request) {
    if (answer == 'secret_submit') {
      return const {
        'session_id': _sessionId,
        'allowed': true,
        SecretAcquisition.outcomeKey: 'not_saved',
      };
    }
    return const {
      'session_id': _sessionId,
      'allowed': false,
      SecretAcquisition.outcomeKey: 'skipped',
    };
  }
  if (tool == 'system_ask_user') {
    return const {'session_id': _sessionId, 'answer': 'README.md'};
  }
  return {
    'session_id': _sessionId,
    'allowed': answer != 'deny',
    if (answer == 'deny') 'comment': 'not now',
    'scope': 'once',
  };
}

Map<String, dynamic> _answerMapFor(String answer) {
  switch (answer) {
    case 'allow':
      return {
        'allowed': true,
        'decision': 'allow',
        'scope': 'once',
      };
    case 'deny':
      return {
        'allowed': false,
        'decision': 'deny',
        'scope': 'once',
        'comment': 'not now',
      };
    case 'question':
      return const {'answer': 'README.md'};
    case 'secret_skip':
      return const {'allowed': false};
    case 'secret_submit':
      return const {
        'allowed': true,
        SecretAcquisition.valuesKey: {'DEMO_TOKEN': _secretValue},
      };
    default:
      return const {};
  }
}

CanonicalEvent _answerEvent(String requestId, String answer) =>
    CanonicalEvent(
      type: CanonicalEventTypes.toolPermissionResponse,
      sessionId: _sessionId,
      payload: {
        'request_id': requestId,
        'session_id': _sessionId,
        ..._answerMapFor(answer),
        CommandAuthority.payloadKey: CommandAuthority.owner.value,
      },
    );

const _shellToolSpec = LocalToolSpec(
  name: 'shell_execute',
  displayName: 'Shell Execute',
  description: 'Run a shell command.',
  inputSchema: {
    'type': 'object',
    'properties': {
      'command': {'type': 'string'},
    },
    'required': ['command'],
  },
  source: {'type': 'platform', 'owner': 'platform', 'id': 'local-ui'},
  category: 'system',
  workspaceRequired: false,
  approval: {
    'mode': 'default',
    'sensitive': true,
    'scope': 'workspace',
    'permission_class': 'shell',
  },
  execution: {'target': 'platform'},
);

Future<void> _seedHistory(
  SessionManager sessionManager, {
  required String toolName,
  required String toolCallId,
  Map<String, dynamic>? arguments,
}) async {
  sessionManager.saveSessionHistory(_sessionId, [
    Message(
      role: MessageRole.user,
      content: 'run the tool',
      metadata: const {'request_id': 'turn-request'},
    ),
    Message(
      role: MessageRole.assistant,
      toolCalls: [
        ToolCall(
          id: toolCallId,
          name: toolName,
          arguments: arguments ?? _toolArgumentsFor(_dummyScenario(toolName)),
        ),
      ],
    ),
  ]);
}

_Scenario _dummyScenario(String toolName) {
  if (toolName == 'system_ask_user') {
    return const _Scenario('', phase: '', placement: _Placement.foreground, answer: 'question');
  }
  if (toolName == SecretToolNames.request) {
    return const _Scenario('', phase: '', placement: _Placement.foreground, answer: 'secret_submit');
  }
  return const _Scenario('', phase: '', placement: _Placement.foreground, answer: 'allow');
}

Future<void> _seedWorkItem(
  PersistedRuntimeStateRepository persisted, {
  SessionWorkState state = SessionWorkState.running,
  required String toolCallId,
  String checkpointKind = AgentRunner.checkpointKindAfterToolResult,
  bool withProgress = false,
}) async {
  final now = DateTime.utc(2026, 12, 24);
  persisted.insertWorkItem(
    SessionWorkItem(
      workItemId: _workItemId,
      sessionId: _sessionId,
      requestId: 'turn-request',
      sequence: 1,
      state: state,
      attempt: 1,
      payload: const {'message': 'run the tool'},
      continuationMetadata: {
        'owner_run_id': 'run-1',
        'owner_generation': 1,
        'checkpoint_kind': checkpointKind,
        'currently_executing_tools': [toolCallId],
        'tool_replay_safety': {toolCallId: false},
        'tool_started_at': {toolCallId: now.toIso8601String()},
        if (withProgress)
          'executing_tool_progress': {
            toolCallId: {
              'tool_name': 'shell_execute',
              'stdout': 'partial command output',
              'stderr': '',
            },
          },
      },
      createdAt: now,
      updatedAt: now,
    ),
  );
}

Future<void> _seedCheckpoint(
  AgentStateDatabase state, {
  required String status,
  required String requestId,
  required String toolCallId,
  required String toolName,
  required Map<String, dynamic> arguments,
  Map<String, dynamic>? permissionPayload,
  Map<String, dynamic>? resolvedDecision,
}) async {
  final now = DateTime.now().toUtc();
  SessionDB.fromState(state).saveSuspendedCheckpoint(
    SuspendedCheckpoint(
      checkpointId: 'cp-$requestId',
      sessionId: _sessionId,
      requestId: requestId,
      toolCallId: toolCallId,
      toolName: toolName,
      status: status,
      toolArguments: Map<String, dynamic>.from(arguments),
      permissionPayload:
          permissionPayload ??
          _permissionPayloadFor(
            _dummyScenario(toolName),
            requestId: requestId,
            toolCallId: toolCallId,
          ),
      resolvedDecision: resolvedDecision,
      createdAt: now,
      updatedAt: now,
    ),
  );
}

Future<void> _seedBackgroundTask(
  PersistedRuntimeStateRepository persisted, {
  required String toolCallId,
  required String toolName,
  BackgroundToolTaskStatus status = BackgroundToolTaskStatus.awaitingUser,
  Map<String, dynamic>? processFingerprint,
  DateTime? deadlineAt,
}) async {
  final now = DateTime.utc(2026, 12, 24);
  persisted.backgroundTasks.insertTask(
    BackgroundToolTaskRecord(
      taskId: _taskId,
      sessionId: _sessionId,
      toolCallId: toolCallId,
      toolName: toolName,
      runId: 'run-bg-1',
      generation: 1,
      status: status,
      movedAt: now,
      deadlineAt: deadlineAt,
      processFingerprint: processFingerprint,
      createdAt: now,
      updatedAt: now,
    ),
  );
}

SuspendedCheckpoint? _checkpointByRequest(
  AgentStateDatabase state,
  String requestId,
) {
  final rows = state.db.select(
    'SELECT * FROM suspended_checkpoints WHERE request_id = ? LIMIT 1',
    [requestId],
  );
  if (rows.isEmpty) return null;
  return SuspendedCheckpoint.fromRow(
    Map<String, dynamic>.from(rows.first),
  );
}

SuspendedCheckpoint? _checkpointByCall(
  AgentStateDatabase state,
  String toolCallId,
) {
  final rows = state.db.select(
    '''SELECT * FROM suspended_checkpoints
       WHERE session_id = ? AND tool_call_id = ?
       ORDER BY created_at DESC LIMIT 2''',
    [_sessionId, toolCallId],
  );
  if (rows.isEmpty) return null;
  return SuspendedCheckpoint.fromRow(
    Map<String, dynamic>.from(rows.first),
  );
}

List<SuspendedCheckpoint> _checkpointsIn(
  AgentStateDatabase state, [
  Set<String>? statuses,
]) {
  final rows = state.db.select('SELECT * FROM suspended_checkpoints');
  return rows
      .map(
        (row) => SuspendedCheckpoint.fromRow(
          Map<String, dynamic>.from(row),
        ),
      )
      .where((checkpoint) => statuses == null || statuses.contains(checkpoint.status))
      .toList(growable: false);
}

Future<Object?> _capture(Future<dynamic> future) async {
  try {
    await future;
    return null;
  } catch (error) {
    return error;
  }
}

Future<void> _pumpUntil(bool Function() condition, {String? reason}) async {
  for (var turn = 0; turn < 500; turn++) {
    if (condition()) return;
    await Future<void>.delayed(Duration.zero);
  }
  throw StateError('condition did not become true: ${reason ?? ''}');
}

Future<void> _pumpTurns([int turns = 40]) async {
  for (var i = 0; i < turns; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

class _Crash implements Exception {
  const _Crash(this.point);
  final String point;
  @override
  String toString() => '_Crash($point)';
}

class _ProbingSecretStore extends MemoryAgentSecretStore {
  void Function(String key, String value)? onWrite;

  @override
  Future<void> write(String key, String value) async {
    onWrite?.call(key, value);
    return super.write(key, value);
  }
}

class _CrashStore extends SuspendedCheckpointStore {
  _CrashStore({
    required super.sessionManager,
    this.afterSave = false,
    this.afterClaim = false,
    this.afterAnyStatusUpdate = false,
    this.afterStatus,
  });

  final bool afterSave;
  final bool afterClaim;
  final bool afterAnyStatusUpdate;
  final String? afterStatus;
  bool dead = false;
  String? hit;

  void _checkDead() {
    if (dead) throw const _Crash('write after crash');
  }

  Never _crash(String point) {
    dead = true;
    hit ??= point;
    throw _Crash(point);
  }

  @override
  Future<void> save(SuspendedCheckpoint checkpoint) async {
    _checkDead();
    await super.save(checkpoint);
    if (afterSave) _crash('save:${checkpoint.status}');
  }

  @override
  Future<bool> claimDecision({
    required String requestId,
    required String status,
    Map<String, dynamic>? resolvedDecision,
  }) async {
    _checkDead();
    final result = await super.claimDecision(
      requestId: requestId,
      status: status,
      resolvedDecision: resolvedDecision,
    );
    if (afterClaim && result) _crash('claim:$status');
    return result;
  }

  @override
  Future<void> updateStatus({
    required String requestId,
    required String status,
  }) async {
    _checkDead();
    await super.updateStatus(requestId: requestId, status: status);
    if (afterAnyStatusUpdate || afterStatus == status) {
      _crash('updateStatus:$status');
    }
  }

  @override
  Future<void> deleteByRequestId(String requestId) async {
    _checkDead();
    await super.deleteByRequestId(requestId);
  }

  @override
  Future<void> deleteUnresolvedByRequestId(String requestId) async {
    _checkDead();
    await super.deleteUnresolvedByRequestId(requestId);
  }
}

class _CrashAfterVaultStore extends SuspendedCheckpointStore {
  _CrashAfterVaultStore({required super.sessionManager});

  @override
  Future<void> updateResolvedDecision({
    required String requestId,
    required Map<String, dynamic> resolvedDecision,
  }) async {
    throw const _Crash('after-vault-before-row-update');
  }
}

class _CrashAfterRestoredClaimRepository extends PersistedRuntimeStateRepository {
  _CrashAfterRestoredClaimRepository(
    super.state, {
    required this.crashForeground,
    required this.crashBackground,
  }) : super.fromState();

  final bool crashForeground;
  final bool crashBackground;

  @override
  SuspendedDecisionClaim? claimSuspendedDecision({
    required SuspendedCheckpoint checkpoint,
    Map<String, dynamic>? decision,
    bool reclaimPersistedDecision = false,
  }) {
    final claim = super.claimSuspendedDecision(
      checkpoint: checkpoint,
      decision: decision,
      reclaimPersistedDecision: reclaimPersistedDecision,
    );
    if (claim != null && crashForeground) {
      throw const _Crash('restored-claim:foreground');
    }
    return claim;
  }

  @override
  SuspendedDecisionClaim? claimBackgroundSuspendedDecision({
    required SuspendedCheckpoint checkpoint,
    Map<String, dynamic>? decision,
    bool reclaimPersistedDecision = false,
  }) {
    final claim = super.claimBackgroundSuspendedDecision(
      checkpoint: checkpoint,
      decision: decision,
      reclaimPersistedDecision: reclaimPersistedDecision,
    );
    if (claim != null && crashBackground) {
      throw const _Crash('restored-claim:background');
    }
    return claim;
  }
}

class _ResumeRecord {
  const _ResumeRecord({
    required this.toolCallId,
    required this.toolName,
    required this.forcedOutput,
    required this.forcedIsError,
    required this.forcedErrorCode,
  });

  final String toolCallId;
  final String toolName;
  final String? forcedOutput;
  final bool forcedIsError;
  final ToolResultErrorCode? forcedErrorCode;

  bool get ranTool =>
      forcedOutput == null && !forcedIsError && forcedErrorCode == null;
}

class _RecordingAppender implements MachineEntryAppender {
  _RecordingAppender(this.sessionManager);
  final SessionManager sessionManager;
  final List<Message> rows = [];

  @override
  Future<void> appendMachineEntry(Message message) async {
    final messageId = message.metadata?['message_id'];
    if (rows.any((row) => row.metadata?['message_id'] == messageId)) return;
    rows.add(message);
    final history = sessionManager.getMessages(_sessionId);
    sessionManager.saveSessionHistory(_sessionId, [...history, message]);
  }
}

class _RecoveryHarness {
  _RecoveryHarness._({
    required this.state,
    required this.persisted,
    required this.sessionManager,
    required this.checkpoints,
    required this.bridge,
    required this.service,
    required this.delivery,
    required this.reconciler,
    required this.registry,
    required this.appender,
    required this.responses,
    required this.decisionResumes,
    required this.restoredTurnIsResume,
    required this.resumeSuspendedCalls,
    required this.wakes,
    required this.terminatedFingerprints,
    required this.resumeEvents,
    required this.coordinator,
  });

  final AgentStateDatabase state;
  final PersistedRuntimeStateRepository persisted;
  final SessionManager sessionManager;
  final SuspendedCheckpointStore checkpoints;
  final PlatformRuntimeBridge bridge;
  final SuspendedResumeService service;
  final BackgroundResultDeliveryService delivery;
  final BackgroundTaskRestartReconciler reconciler;
  final ToolBackgroundRegistry registry;
  final _RecordingAppender appender;
  final List<GatewayResponse> responses;
  final List<_ResumeRecord> decisionResumes;
  final List<bool> restoredTurnIsResume;
  final List<String> resumeSuspendedCalls;
  final List<String> wakes;
  final List<String> terminatedFingerprints;
  final List<String> resumeEvents;
  final SessionStartupRecoveryCoordinator coordinator;

  int get executedTools =>
      decisionResumes.where((resume) => resume.ranTool).length;
  int get interruptedResults => appender.rows.length;

  static Future<_RecoveryHarness> start(
    AgentStateDatabase state, {
    SecretVaults? vaults,
    Completer<void>? resumeGate,
  }) async {
    await getIt.reset();
    getIt.allowReassignment = true;
    SessionManager.resetForTesting();
    getIt.registerSingleton<AgentStateDatabase>(state);
    final persisted = PersistedRuntimeStateRepository.fromState(state);
    getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
    final sessionManager = SessionManager();
    getIt.registerSingleton<SessionManager>(sessionManager);
    final checkpoints = SuspendedCheckpointStore(
      sessionManager: sessionManager,
    );
    getIt.registerSingleton<SuspendedCheckpointStore>(checkpoints);

    final recoveryService = RuntimeRecoveryService(
      ProviderInstanceRepository(state),
      ProviderRateLimiter(),
    )..attachPersistedState(persisted);
    getIt.registerSingleton<RuntimeRecoveryService>(recoveryService);

    final appender = _RecordingAppender(sessionManager);
    final delivery = BackgroundResultDeliveryService(
      repository: () => persisted.backgroundTasks,
      serializeOperation: <T>(String sessionId, Future<T> Function() action) =>
          action(),
      runnerFor: (_) => appender,
      activeRunnerFor: (_) => null,
      isSessionBusy: (_) => false,
      isCompacting: (_) => false,
      hasQueued: (_) => false,
      drainQueue: (_) {},
      startWake: (sessionId, wakeId, _) async {},
      retryAfterCompaction: (_, _) {},
    );

    final decisionResumes = <_ResumeRecord>[];
    final resumeEvents = <String>[];
    final restoredTurnIsResume = <bool>[];
    final resumeSuspendedCalls = <String>[];
    final wakes = <String>[];
    final terminatedFingerprints = <String>[];
    final responses = <GatewayResponse>[];

    final runner = MockAgentRunner();
    when(runner.registry).thenReturn(ToolsRegistry());
    when(runner.currentModelStepId).thenReturn('step-recovery');
    when(runner.getContextTokens()).thenAnswer((_) async => 1);
    when(runner.getContextUsageSnapshot()).thenAnswer((_) async => null);
    when(runner.attachMetadataToLastAssistantMessage(any)).thenReturn(null);
    when(runner.activeModel).thenReturn('model-a');
    when(runner.activeModelDisplay).thenReturn('Model A');
    when(runner.activeProvider).thenReturn('provider-a');
    when(runner.runtimeMs).thenReturn(5);
    when(runner.lastUsage).thenReturn(const {});
    when(runner.accumulatedUsage).thenReturn(const {});
    when(
      runner.beginAuthoritativeRun(
        any,
        workItemId: anyNamed('workItemId'),
        generation: anyNamed('generation'),
      ),
    ).thenReturn(null);
    when(runner.endAuthoritativeRun(any)).thenReturn(null);
    when(
      runner.resumeAfterToolCall(
        toolCallId: anyNamed('toolCallId'),
        toolName: anyNamed('toolName'),
        arguments: anyNamed('arguments'),
        runtimeSystemPrompt: anyNamed('runtimeSystemPrompt'),
        forcedOutput: anyNamed('forcedOutput'),
        forcedIsError: anyNamed('forcedIsError'),
        forcedErrorCode: anyNamed('forcedErrorCode'),
        onToolEvent: anyNamed('onToolEvent'),
        onThoughtDelta: anyNamed('onThoughtDelta'),
        onReasoningDelta: anyNamed('onReasoningDelta'),
      ),
    ).thenAnswer((invocation) async* {
      final toolCallId = invocation.namedArguments[#toolCallId] as String;
      resumeEvents.add('start:$toolCallId');
      decisionResumes.add(
        _ResumeRecord(
          toolCallId: toolCallId,
          toolName: invocation.namedArguments[#toolName] as String,
          forcedOutput: invocation.namedArguments[#forcedOutput] as String?,
          forcedIsError:
              invocation.namedArguments[#forcedIsError] as bool? ?? false,
          forcedErrorCode:
              invocation.namedArguments[#forcedErrorCode]
                  as ToolResultErrorCode?,
        ),
      );
      if (resumeGate != null && toolCallId.startsWith('call-a')) {
        await resumeGate.future;
      }
      yield 'continued';
      resumeEvents.add('end:$toolCallId');
    });
    getIt.registerFactoryParam<AgentRunner, String, void>(
      (sessionId, _) => runner,
    );

    final secretAcquisition = vaults == null
        ? SecretAcquisition()
        : SecretAcquisition(
            vault: UserSecretVault(vaults: () => vaults),
          );
    final bridge = PlatformRuntimeBridge(
      secretAcquisition: secretAcquisition,
    );
    bridge.attachResponseSink(responses.add);
    bridge.registerSessionHandlers(
      _sessionId,
      responseEmitter: (response) async => responses.add(response),
    );

    final permissionManager = PermissionManager(
      policyStore: WorkspacePolicyStore(),
      platformRuntimeBridge: bridge,
      checkpointStore: checkpoints,
    );
    final registry = ToolBackgroundRegistry(
      repository: persisted.backgroundTasks,
      delivery: delivery,
    );
    getIt.registerSingleton<ToolBackgroundRegistry>(registry);
    getIt.registerSingleton<PermissionManager>(permissionManager);
    final skillRegistry = const SkillRegistry();
    final workspaceService = LocalWorkspaceRuntimeService(
      skillRegistry: skillRegistry,
      skillLoadService: SkillLoadService(registry: skillRegistry),
    );
    final catalog = LocalRuntimeCatalog(
      workspaceRuntimeService: workspaceService,
      permissionManager: permissionManager,
      platformRuntimeBridge: bridge,
      mcpRuntimeManager: _NoopMcpRuntimeManager(),
    );
    const contextBuilder = RuntimeContextBuilder(
      skillRegistry: SkillRegistry(),
    );
    final service = SuspendedResumeService(
      checkpointStore: checkpoints,
      sessionManager: sessionManager,
      runtimeCatalog: catalog,
      runtimeContextBuilder: contextBuilder,
      workspaceRuntimeService: workspaceService,
      permissionManager: permissionManager,
      persistedState: persisted,
      backgroundTasks: registry,
    );
    getIt.registerSingleton<SuspendedResumeService>(service);

    final reconciler = BackgroundTaskRestartReconciler(
      repository: () => persisted.backgroundTasks,
      delivery: delivery,
      activeWorkItemFor: persisted.findActiveWorkItem,
      listSuspendedCheckpoints: checkpoints.listRecoverable,
      historyFor: (sessionId) => sessionManager.getMessages(sessionId),
      startWake: (sessionId, wakeId, _) async => wakes.add(wakeId),
      isSessionBusy: (_) => false,
      hasQueuedEvents: (_) => false,
      terminate: (fingerprint) async {
        terminatedFingerprints.add(jsonEncode(fingerprint.toJson()));
        return ToolProcessCleanupReport(
          outcome: ToolProcessCleanupOutcome.exited,
          pid: fingerprint.pid,
        );
      },
    );
    getIt.registerSingleton<BackgroundTaskRestartReconciler>(reconciler);

    final answers = BackgroundCardAnswerCoordinator(
      repository: () => persisted.backgroundTasks,
    );
    final coordinator = SessionStartupRecoveryCoordinator(
      getPersistedState: () => persisted,
      queueCoordinator: SessionQueueCoordinator(
        getPersistedState: () => persisted,
        defaultModelForProvider: (_) => 'model-a',
      ),
      suspendedEvents: {},
      busySessions: {},
      resumePersistedSuspendedDecision:
          ({required checkpoint, required emitResponse}) {
            final decision = checkpoint.resolvedDecision;
            if (decision == null) return Future.value(false);
            return service.resumePersistedDecision(
              requestId: checkpoint.requestId,
              decision: decision,
              emitResponse: emitResponse,
            );
          },
      resumePersistedBackgroundDecision:
          ({required checkpoint, required emitResponse}) async {
            final decision = checkpoint.resolvedDecision;
            if (decision == null) return false;
            final record = answers.recordFor(
              sessionId: checkpoint.sessionId,
              toolCallId: checkpoint.toolCallId,
            );
            if (record == null) return false;
            final resumed = await service.resumeBackgroundDecision(
              requestId: checkpoint.requestId,
              decision: decision,
              emitResponse: emitResponse,
              reclaimPersistedDecision: true,
            );
            if (resumed) answers.settleAnswered(record);
            return resumed;
          },
      emitResponse: responses.add,
      canDrainQueue: (_) => true,
      logger: Logger('test-answer-survives-crash'),
      runRestoredTurnCallback:
          ({
            required event,
            required turnRequest,
            required agentRunner,
            required isResume,
          }) async {
            restoredTurnIsResume.add(isResume);
          },
      resumeRestoredSuspendedCallback: (sessionId) async {
        resumeSuspendedCalls.add(sessionId);
      },
    );

    return _RecoveryHarness._(
      state: state,
      persisted: persisted,
      sessionManager: sessionManager,
      checkpoints: checkpoints,
      bridge: bridge,
      service: service,
      delivery: delivery,
      reconciler: reconciler,
      registry: registry,
      appender: appender,
      responses: responses,
      decisionResumes: decisionResumes,
      restoredTurnIsResume: restoredTurnIsResume,
      resumeSuspendedCalls: resumeSuspendedCalls,
      wakes: wakes,
      terminatedFingerprints: terminatedFingerprints,
      resumeEvents: resumeEvents,
      coordinator: coordinator,
    );
  }

  Future<void> recover() async {
    await coordinator.restorePersistedState();
    // The daemon hands recovered background outcomes to delivery right after
    // session recovery; this is the same second startup step.
    await reconciler.deliverSettled();
    await _pumpTurns(80);
  }

  Future<PermissionDecisionOutcome> answerThroughBridge(
    String requestId,
    String answer,
  ) async {
    final outcome = await bridge.handlePermissionResponse(
      _answerEvent(requestId, answer),
    );
    await _pumpTurns(80);
    return outcome;
  }

  void expectNoOpenWait() {
    expect(
      _checkpointsIn(state, {
        'awaiting_permission',
        'decision_ready',
        'approved',
        'denied',
      }),
      isEmpty,
      reason:
          'a card or legacy wait status survived recovery: '
          '${_checkpointsIn(state).map((cp) => '${cp.requestId}:${cp.status}').toList()}',
    );
    final pendingTasks = persisted.backgroundTasks
        .findTasksForSession(_sessionId)
        .where(
          (task) =>
              task.status == BackgroundToolTaskStatus.awaitingUser ||
              task.status == BackgroundToolTaskStatus.running,
        )
        .toList();
    expect(
      pendingTasks,
      isEmpty,
      reason: 'a background task was left running/waiting: $pendingTasks',
    );
  }

  void expectExactlyOneResume(_Scenario scenario, {required String answer}) {
    expect(
      decisionResumes,
      hasLength(1),
      reason: 'expected exactly one resumed result',
    );
    final resume = decisionResumes.single;
    final toolName = _toolNameFor(scenario);
    expect(resume.toolName, toolName);
    if (toolName == SecretToolNames.request) {
      final secretCommitted =
          scenario.phase == 'liveInteractiveSuccess' ||
          scenario.phase == 'liveInteractiveSave';
      if (answer == 'secret_submit') {
        if (secretCommitted) {
          expect(resume.forcedOutput, contains('"status":"stored"'));
          expect(resume.forcedIsError, isFalse);
        } else {
          expect(
            resume.forcedOutput,
            contains('"status":"not_confirmed"'),
            reason:
                'a crash before or after the vault write must not claim stored',
          );
          expect(
            resume.forcedOutput,
            contains('could not be confirmed as saved'),
          );
          expect(
            resume.forcedOutput,
            contains('Ask the user to provide it again.'),
          );
          expect(resume.forcedOutput, isNot(contains('"status":"stored"')));
          expect(resume.forcedIsError, isTrue);
        }
      } else {
        expect(resume.forcedOutput, contains('"status":"skipped"'));
        expect(resume.forcedIsError, isFalse);
      }
      expect(executedTools, 0);
    } else if (toolName == 'system_ask_user') {
      expect(
        resume.forcedOutput,
        '[{"question":"Which file?","answer":"README.md"}]',
        reason: 'the answer names the question it answers',
      );
      expect(resume.forcedIsError, isFalse);
      expect(executedTools, 0);
    } else if (answer == 'deny') {
      expect(resume.forcedOutput, contains('denied permission'));
      expect(resume.forcedIsError, isTrue);
      expect(resume.forcedErrorCode, ToolResultErrorCode.permissionDenied);
      expect(executedTools, 0);
    } else {
      expect(resume.forcedOutput, isNull);
      expect(resume.forcedIsError, isFalse);
      expect(executedTools, 1);
    }
  }

  void expectCompletedWorkItem() {
    final work = persisted.findWorkItem(_workItemId);
    expect(work?.state, SessionWorkState.completed);
    expect(persisted.findActiveWorkItem(_sessionId), isNull);
  }
}

class _NoopMcpRuntimeManager extends McpRuntimeManager {
  @override
  Future<List<LocalToolSpec>> listToolSpecs({String? workspacePath}) async =>
      const [];
}

// ---------------------------------------------------------------------------
// Scenario runners
// ---------------------------------------------------------------------------

Future<void> _runLivePermissionSave(
  _Scenario scenario,
  AgentStateDatabase state,
  PersistedRuntimeStateRepository persisted,
  SessionManager sessionManager,
) async {
  final tool = _toolNameFor(scenario);
  await _seedHistory(
    sessionManager,
    toolName: tool,
    toolCallId: _toolCallId,
    arguments: _toolArgumentsFor(scenario),
  );
  if (scenario.placement != _Placement.foreground) {
    await _seedBackgroundTask(
      persisted,
      toolCallId: _toolCallId,
      toolName: tool,
      status: BackgroundToolTaskStatus.awaitingUser,
    );
  } else {
    await _seedWorkItem(persisted, toolCallId: _toolCallId);
  }

  final crashStore = _CrashStore(
    sessionManager: sessionManager,
    afterSave: true,
  );
  getIt.registerSingleton<SuspendedCheckpointStore>(crashStore);
  final bridge = PlatformRuntimeBridge();
  bridge.attachResponseSink((_) {});
  final permissionManager = PermissionManager(
    policyStore: WorkspacePolicyStore(),
    platformRuntimeBridge: bridge,
    checkpointStore: crashStore,
  );
  final failure = _capture(
    permissionManager.ensureAuthorized(
      tool: _shellToolSpec,
      arguments: _toolArgumentsFor(scenario),
      context: ToolContext(
        sessionId: _sessionId,
        toolCallId: _toolCallId,
      ),
    ),
  );
  expect(await failure, isA<_Crash>());
  final crashed = _checkpointByCall(state, _toolCallId);
  expect(crashed?.status, 'awaiting_permission');
  expect(crashed?.resolvedDecision, isNull);

  await _recoverAndHandleOpenWait(
    scenario,
    state,
    persisted,
    sessionManager,
    requestId: crashed!.requestId,
  );
}

Future<void> _runLiveInteractiveSave(
  _Scenario scenario,
  AgentStateDatabase state,
  PersistedRuntimeStateRepository persisted,
  SessionManager sessionManager,
  SecretVaults? vaults,
) async {
  final tool = _toolNameFor(scenario);
  await _seedHistory(
    sessionManager,
    toolName: tool,
    toolCallId: _toolCallId,
    arguments: _toolArgumentsFor(scenario),
  );
  if (scenario.placement != _Placement.foreground) {
    await _seedBackgroundTask(
      persisted,
      toolCallId: _toolCallId,
      toolName: tool,
      status: BackgroundToolTaskStatus.awaitingUser,
    );
  } else {
    await _seedWorkItem(persisted, toolCallId: _toolCallId);
  }

  final crashStore = _CrashStore(
    sessionManager: sessionManager,
    afterSave: true,
  );
  getIt.registerSingleton<SuspendedCheckpointStore>(crashStore);
  final bridge = PlatformRuntimeBridge(
    secretAcquisition: vaults == null
        ? null
        : SecretAcquisition(vault: UserSecretVault(vaults: () => vaults)),
  );
  bridge.attachResponseSink((_) {});
  final input = InteractiveUserInput(
    bridge: bridge,
    checkpointStore: () => crashStore,
  );
  final failure = _capture(
    input.request(
      toolName: tool,
      checkpointPrefix: 'card',
      context: ToolContext(
        sessionId: _sessionId,
        toolCallId: _toolCallId,
      ),
      args: _toolArgumentsFor(scenario),
      fields: _toolArgumentsFor(scenario),
    ),
  );
  expect(await failure, isA<_Crash>());
  final crashed = _checkpointByCall(state, _toolCallId);
  expect(crashed?.status, 'awaiting_permission');
  expect(crashed?.resolvedDecision, isNull);
  expect(jsonEncode(crashed!.permissionPayload), isNot(contains(_secretValue)));

  await _recoverAndHandleOpenWait(
    scenario,
    state,
    persisted,
    sessionManager,
    requestId: crashed.requestId,
    vaults: vaults,
  );
}

Future<void> _recoverAndHandleOpenWait(
  _Scenario scenario,
  AgentStateDatabase state,
  PersistedRuntimeStateRepository persisted,
  SessionManager sessionManager, {
  required String requestId,
  SecretVaults? vaults,
}) async {
  final tool = _toolNameFor(scenario);
  final recovery = await _RecoveryHarness.start(state, vaults: vaults);
  await recovery.recover();

  final open = _checkpointByRequest(state, requestId);
  expect(open?.status, 'awaiting_permission');
  if (scenario.placement == _Placement.foreground) {
    final work = recovery.persisted.findWorkItem(_workItemId);
    expect(work?.state, SessionWorkState.waiting);
  } else {
    final task = recovery.persisted.backgroundTasks.findTask(_taskId);
    expect(task?.status, BackgroundToolTaskStatus.awaitingUser);
  }
  expect(recovery.decisionResumes, isEmpty);

  if (scenario.recoveryAction == 'cancel') {
    expect(scenario.placement, isNot(_Placement.foreground));
    expect(
      await recovery.registry.cancelToolCall(_sessionId, _toolCallId),
      isTrue,
    );
    await _pumpTurns(80);
    expect(_checkpointByRequest(state, requestId), isNull);
    final task = recovery.persisted.backgroundTasks.findTask(_taskId);
    expect(task?.status, BackgroundToolTaskStatus.delivered);
    expect(recovery.appender.rows, hasLength(1));
    expect(recovery.decisionResumes, isEmpty);
    expect(recovery.executedTools, 0);
    if (vaults != null) expect(vaults.custom.ids, isEmpty);
    return;
  }

  final answer = _effectiveAnswer(scenario);
  final outcome = await recovery.answerThroughBridge(requestId, answer);
  expect(outcome.isSuccess, isTrue, reason: outcome.errorMessage);
  recovery.expectExactlyOneResume(scenario, answer: answer);
  if (scenario.placement == _Placement.foreground) {
    recovery.expectCompletedWorkItem();
  } else {
    expect(recovery.persisted.backgroundTasks.findTask(_taskId), isNull);
  }
  recovery.expectNoOpenWait();
  if (vaults != null) {
    if (tool == SecretToolNames.request && answer == 'secret_submit') {
      expect(vaults.custom.read('DEMO_TOKEN'), _secretValue);
    } else {
      expect(vaults.custom.ids, isEmpty);
    }
  }
}

Future<void> _runLiveClaim(
  _Scenario scenario,
  AgentStateDatabase state,
  PersistedRuntimeStateRepository persisted,
  SessionManager sessionManager,
  SecretVaults? vaults,
) async {
  final tool = _toolNameFor(scenario);
  final answer = _effectiveAnswer(scenario);
  await _seedHistory(
    sessionManager,
    toolName: tool,
    toolCallId: _toolCallId,
    arguments: _toolArgumentsFor(scenario),
  );
  if (scenario.placement != _Placement.foreground) {
    await _seedBackgroundTask(
      persisted,
      toolCallId: _toolCallId,
      toolName: tool,
      status: BackgroundToolTaskStatus.awaitingUser,
    );
  } else {
    await _seedWorkItem(persisted, toolCallId: _toolCallId);
  }

  final crashStore = _CrashStore(
    sessionManager: sessionManager,
    afterClaim: true,
  );
  getIt.registerSingleton<SuspendedCheckpointStore>(crashStore);
  final bridge = PlatformRuntimeBridge(
    secretAcquisition: vaults == null
        ? null
        : SecretAcquisition(vault: UserSecretVault(vaults: () => vaults)),
  );
  bridge.attachResponseSink((_) {});
  final PermissionManager? permissionManager = tool == 'shell_execute'
      ? PermissionManager(
          policyStore: WorkspacePolicyStore(),
          platformRuntimeBridge: bridge,
          checkpointStore: crashStore,
        )
      : null;
  final InteractiveUserInput? input = permissionManager == null
      ? InteractiveUserInput(
          bridge: bridge,
          checkpointStore: () => crashStore,
        )
      : null;

  Future<Object?>? setupFailure;
  if (permissionManager != null) {
    setupFailure = _capture(
      permissionManager.ensureAuthorized(
        tool: _shellToolSpec,
        arguments: _toolArgumentsFor(scenario),
        context: ToolContext(
          sessionId: _sessionId,
          toolCallId: _toolCallId,
        ),
      ),
    );
  } else {
    setupFailure = _capture(
      input!.request(
        toolName: tool,
        checkpointPrefix: 'card',
        context: ToolContext(
          sessionId: _sessionId,
          toolCallId: _toolCallId,
        ),
        args: _toolArgumentsFor(scenario),
        fields: _toolArgumentsFor(scenario),
      ),
    );
  }
  await _pumpUntil(
    () => bridge.pendingPermissionRequestIdsForSession(_sessionId).isNotEmpty,
    reason: 'live pending request not registered',
  );
  final requestId = bridge
      .pendingPermissionRequestIdsForSession(_sessionId)
      .single;

  Object? answerFailure;
  try {
    await bridge.handlePermissionResponse(_answerEvent(requestId, answer));
  } catch (error) {
    answerFailure = error;
  }
  expect(answerFailure, isA<_Crash>());
  final crashed = _checkpointByRequest(state, requestId);
  expect(crashed?.status, 'decision_ready');
  expect(crashed?.resolvedDecision, isNotNull);
  if (tool == SecretToolNames.request) {
    expect(
      jsonEncode(crashed!.resolvedDecision),
      isNot(contains(_secretValue)),
    );
    expect(jsonEncode(crashed.permissionPayload), isNot(contains(_secretValue)));
  }

  // Close the still-pending live waiter without allowing another durable
  // write; the crash store refuses every write after the crash.
  bridge.cancelPermissionRequest(
    requestId: requestId,
    sessionId: _sessionId,
  );
  await _pumpTurns(20);
  await setupFailure;

  final recovery = await _RecoveryHarness.start(state, vaults: vaults);
  await recovery.recover();
  recovery.expectExactlyOneResume(scenario, answer: answer);
  if (scenario.placement == _Placement.foreground) {
    recovery.expectCompletedWorkItem();
  } else {
    expect(recovery.persisted.backgroundTasks.findTask(_taskId), isNull);
  }
  recovery.expectNoOpenWait();
  if (tool == SecretToolNames.request && answer == 'secret_submit') {
    expect(
      vaults?.custom.ids,
      isEmpty,
      reason: 'a crash before the vault write leaves no stored value',
    );
  }
}

Future<void> _runLiveInteractiveSuccess(
  _Scenario scenario,
  AgentStateDatabase state,
  PersistedRuntimeStateRepository persisted,
  SessionManager sessionManager,
  SecretVaults? vaults,
  _ProbingSecretStore? secretStore,
) async {
  final tool = _toolNameFor(scenario);
  final answer = _effectiveAnswer(scenario);
  await _seedHistory(
    sessionManager,
    toolName: tool,
    toolCallId: _toolCallId,
    arguments: _toolArgumentsFor(scenario),
  );
  if (scenario.placement == _Placement.foreground) {
    await _seedWorkItem(persisted, toolCallId: _toolCallId);
  } else {
    await _seedBackgroundTask(
      persisted,
      toolCallId: _toolCallId,
      toolName: tool,
      status: BackgroundToolTaskStatus.awaitingUser,
    );
  }
  final store = SuspendedCheckpointStore(sessionManager: sessionManager);
  getIt.registerSingleton<SuspendedCheckpointStore>(store);
  final bridge = PlatformRuntimeBridge(
    secretAcquisition: vaults == null
        ? null
        : SecretAcquisition(vault: UserSecretVault(vaults: () => vaults)),
  );
  bridge.attachResponseSink((_) {});
  final input = InteractiveUserInput(
    bridge: bridge,
    checkpointStore: () => store,
  );
  final decisionFuture = input.request(
    toolName: tool,
    checkpointPrefix: 'card',
    context: ToolContext(
      sessionId: _sessionId,
      toolCallId: _toolCallId,
    ),
    args: _toolArgumentsFor(scenario),
    fields: _toolArgumentsFor(scenario),
  );
  await _pumpUntil(
    () => bridge.pendingPermissionRequestIdsForSession(_sessionId).isNotEmpty,
    reason: 'live interactive request not registered',
  );
  final requestId = bridge
      .pendingPermissionRequestIdsForSession(_sessionId)
      .single;
  if (tool == SecretToolNames.request && answer == 'secret_submit') {
    secretStore?.onWrite = (key, value) {
      final during = _checkpointByRequest(state, requestId);
      expect(
        during?.resolvedDecision?[SecretAcquisition.outcomeKey],
        'not_saved',
        reason: 'the claim must not say stored before the vault write',
      );
      expect(during?.resolvedDecision?[SecretAcquisition.namesKey], isNull);
    };
  }
  final outcome = await bridge.handlePermissionResponse(
    _answerEvent(requestId, answer),
  );
  secretStore?.onWrite = null;
  expect(outcome.isSuccess, isTrue, reason: outcome.errorMessage);
  final decision = await decisionFuture;
  expect(decision, isNotNull);
  final remaining = _checkpointByRequest(state, requestId);
  expect(
    remaining?.status,
    'decision_ready',
    reason:
        'the successful live answer must keep its checkpoint until the tool '
        'result transaction deletes it',
  );
  expect(remaining?.resolvedDecision, isNotNull);
  if (tool == SecretToolNames.request) {
    expect(jsonEncode(remaining!.resolvedDecision), isNot(contains(_secretValue)));
    if (answer == 'secret_submit') {
      expect(
        remaining.resolvedDecision?[SecretAcquisition.outcomeKey],
        'stored',
        reason: 'a successful vault commit updates the claim to stored',
      );
      expect(remaining.resolvedDecision?[SecretAcquisition.namesKey], [
        'DEMO_TOKEN',
      ]);
      expect(vaults!.custom.read('DEMO_TOKEN'), _secretValue);
    } else {
      expect(vaults!.custom.ids, isEmpty);
    }
  }

  final recovery = await _RecoveryHarness.start(state, vaults: vaults);
  await recovery.recover();
  recovery.expectExactlyOneResume(scenario, answer: answer);
  if (scenario.placement == _Placement.foreground) {
    recovery.expectCompletedWorkItem();
  } else {
    expect(recovery.persisted.backgroundTasks.findTask(_taskId), isNull);
  }
  recovery.expectNoOpenWait();
}

Future<void> _runLiveExecuting(
  _Scenario scenario,
  AgentStateDatabase state,
  PersistedRuntimeStateRepository persisted,
  SessionManager sessionManager,
  SecretVaults? vaults,
) async {
  final tool = _toolNameFor(scenario);
  final answer = _effectiveAnswer(scenario);
  await _seedHistory(
    sessionManager,
    toolName: tool,
    toolCallId: _toolCallId,
    arguments: _toolArgumentsFor(scenario),
  );
  if (scenario.placement != _Placement.foreground) {
    await _seedBackgroundTask(
      persisted,
      toolCallId: _toolCallId,
      toolName: tool,
      status: scenario.placement == _Placement.movedRunning
          ? BackgroundToolTaskStatus.running
          : BackgroundToolTaskStatus.awaitingUser,
    );
  } else {
    await _seedWorkItem(persisted, toolCallId: _toolCallId);
  }

  final crashStore = _CrashStore(
    sessionManager: sessionManager,
    afterAnyStatusUpdate: true,
  );
  getIt.registerSingleton<SuspendedCheckpointStore>(crashStore);
  final bridge = PlatformRuntimeBridge(
    secretAcquisition: vaults == null
        ? null
        : SecretAcquisition(vault: UserSecretVault(vaults: () => vaults)),
  );
  bridge.attachResponseSink((_) {});
  final permissionManager = PermissionManager(
    policyStore: WorkspacePolicyStore(),
    platformRuntimeBridge: bridge,
    checkpointStore: crashStore,
  );
  final executionFailure = _capture(
    permissionManager.ensureAuthorized(
      tool: _shellToolSpec,
      arguments: _toolArgumentsFor(scenario),
      context: ToolContext(
        sessionId: _sessionId,
        toolCallId: _toolCallId,
      ),
    ),
  );
  await _pumpUntil(
    () => bridge.pendingPermissionRequestIdsForSession(_sessionId).isNotEmpty,
    reason: 'live permission request not registered',
  );
  final requestId = bridge
      .pendingPermissionRequestIdsForSession(_sessionId)
      .single;
  final answerOutcome = await bridge.handlePermissionResponse(
    _answerEvent(requestId, answer),
  );
  expect(answerOutcome.isSuccess, isTrue, reason: answerOutcome.errorMessage);
  expect(await executionFailure, isA<_Crash>());
  final crashed = _checkpointByRequest(state, requestId);
  expect(
    crashed?.status,
    'executing_tool',
    reason: 'allow must mark executing_tool before the side effect',
  );
  expect(crashed?.resolvedDecision, isNotNull);

  await _recoverExecutingCrash(
    scenario,
    state,
    persisted,
    sessionManager,
    crashingStatus: 'executing_tool',
    toolCallId: _toolCallId,
  );
}

Future<void> _runRestoredClaim(
  _Scenario scenario,
  AgentStateDatabase state,
  PersistedRuntimeStateRepository persisted,
  SessionManager sessionManager,
  SecretVaults? vaults,
) async {
  final tool = _toolNameFor(scenario);
  final answer = _effectiveAnswer(scenario);
  final decision = _sanitizedDecisionFor(scenario, answer: answer);
  await _seedHistory(
    sessionManager,
    toolName: tool,
    toolCallId: _toolCallId,
    arguments: _toolArgumentsFor(scenario),
  );
  await _seedCheckpoint(
    state,
    status: 'awaiting_permission',
    requestId: _requestId,
    toolCallId: _toolCallId,
    toolName: tool,
    arguments: _toolArgumentsFor(scenario),
  );
  if (scenario.placement == _Placement.foreground) {
    await _seedWorkItem(
      persisted,
      state: SessionWorkState.waiting,
      toolCallId: _toolCallId,
    );
  } else {
    await _seedBackgroundTask(
      persisted,
      toolCallId: _toolCallId,
      toolName: tool,
      status: BackgroundToolTaskStatus.awaitingUser,
    );
  }
  final checkpoint = _checkpointByRequest(state, _requestId)!;
  final crashRepo = _CrashAfterRestoredClaimRepository(
    state,
    crashForeground: scenario.placement == _Placement.foreground,
    crashBackground: scenario.placement != _Placement.foreground,
  );
  Object? crash;
  try {
    if (scenario.placement == _Placement.foreground) {
      crashRepo.claimSuspendedDecision(
        checkpoint: checkpoint,
        decision: decision,
      );
    } else {
      crashRepo.claimBackgroundSuspendedDecision(
        checkpoint: checkpoint,
        decision: decision,
      );
    }
  } catch (error) {
    crash = error;
  }
  expect(crash, isA<_Crash>());
  final afterClaim = _checkpointByRequest(state, _requestId);
  expect(afterClaim?.status, 'decision_ready');
  expect(afterClaim?.resolvedDecision, isNotNull);
  if (tool == SecretToolNames.request) {
    expect(jsonEncode(afterClaim!.resolvedDecision), isNot(contains(_secretValue)));
  }

  final recovery = await _RecoveryHarness.start(state, vaults: vaults);
  await recovery.recover();
  recovery.expectExactlyOneResume(scenario, answer: answer);
  if (scenario.placement == _Placement.foreground) {
    recovery.expectCompletedWorkItem();
  } else {
    expect(recovery.persisted.backgroundTasks.findTask(_taskId), isNull);
  }
  recovery.expectNoOpenWait();
  if (tool == SecretToolNames.request && answer == 'secret_submit') {
    expect(
      vaults?.custom.ids,
      isEmpty,
      reason: 'a restored claim crashed before the vault write stores nothing',
    );
  }
}

Future<void> _runRestoredFallbackClaim(
  _Scenario scenario,
  AgentStateDatabase state,
  PersistedRuntimeStateRepository persisted,
  SessionManager sessionManager,
) async {
  final tool = _toolNameFor(scenario);
  final answer = _effectiveAnswer(scenario);
  final decision = _sanitizedDecisionFor(scenario, answer: answer);
  await _seedHistory(
    sessionManager,
    toolName: tool,
    toolCallId: _toolCallId,
    arguments: _toolArgumentsFor(scenario),
  );
  await _seedCheckpoint(
    state,
    status: 'awaiting_permission',
    requestId: _requestId,
    toolCallId: _toolCallId,
    toolName: tool,
    arguments: _toolArgumentsFor(scenario),
  );
  await _seedWorkItem(
    persisted,
    state: SessionWorkState.waiting,
    toolCallId: _toolCallId,
  );
  // Force the fallback path by removing the persisted-state repository from
  // GetIt before constructing the resume service.
  getIt.unregister<PersistedRuntimeStateRepository>();
  final crashStore = _CrashStore(
    sessionManager: sessionManager,
    afterClaim: true,
  );
  getIt.registerSingleton<SuspendedCheckpointStore>(crashStore);
  final skillRegistry = const SkillRegistry();
  final workspaces = LocalWorkspaceRuntimeService(
    skillRegistry: skillRegistry,
    skillLoadService: SkillLoadService(registry: skillRegistry),
  );
  final bridge = PlatformRuntimeBridge();
  bridge.attachResponseSink((_) {});
  final permissionManager = PermissionManager(
    policyStore: WorkspacePolicyStore(),
    platformRuntimeBridge: bridge,
    checkpointStore: crashStore,
  );
  final service = SuspendedResumeService(
    checkpointStore: crashStore,
    sessionManager: sessionManager,
    runtimeCatalog: LocalRuntimeCatalog(
      workspaceRuntimeService: workspaces,
      permissionManager: permissionManager,
      platformRuntimeBridge: bridge,
      mcpRuntimeManager: _NoopMcpRuntimeManager(),
    ),
    runtimeContextBuilder: const RuntimeContextBuilder(
      skillRegistry: SkillRegistry(),
    ),
    workspaceRuntimeService: workspaces,
    permissionManager: permissionManager,
    persistedState: null,
  );
  final crash = await _capture(
    service.resumeFromDecision(
      requestId: _requestId,
      decision: decision,
      emitResponse: (_) async {},
    ),
  );
  expect(crash, isA<_Crash>());
  final afterClaim = _checkpointByRequest(state, _requestId);
  expect(afterClaim?.status, 'decision_ready');
  expect(afterClaim?.resolvedDecision, isNotNull);

  final recovery = await _RecoveryHarness.start(state);
  await recovery.recover();
  recovery.expectExactlyOneResume(scenario, answer: answer);
  recovery.expectCompletedWorkItem();
  recovery.expectNoOpenWait();
}

Future<void> _runRestoredExecuting(
  _Scenario scenario,
  AgentStateDatabase state,
  PersistedRuntimeStateRepository persisted,
  SessionManager sessionManager,
) async {
  final tool = _toolNameFor(scenario);
  final answer = _effectiveAnswer(scenario);
  await _seedHistory(
    sessionManager,
    toolName: tool,
    toolCallId: _toolCallId,
    arguments: _toolArgumentsFor(scenario),
  );
  await _seedCheckpoint(
    state,
    status: 'awaiting_permission',
    requestId: _requestId,
    toolCallId: _toolCallId,
    toolName: tool,
    arguments: _toolArgumentsFor(scenario),
  );
  if (scenario.placement == _Placement.foreground) {
    await _seedWorkItem(
      persisted,
      state: SessionWorkState.waiting,
      toolCallId: _toolCallId,
    );
  } else {
    await _seedBackgroundTask(
      persisted,
      toolCallId: _toolCallId,
      toolName: tool,
      status: scenario.placement == _Placement.movedRunning
          ? BackgroundToolTaskStatus.running
          : BackgroundToolTaskStatus.awaitingUser,
    );
  }

  final runner = MockAgentRunner();
  when(runner.registry).thenReturn(ToolsRegistry());
  when(runner.currentModelStepId).thenReturn('step');
  when(runner.getContextTokens()).thenAnswer((_) async => 1);
  when(runner.getContextUsageSnapshot()).thenAnswer((_) async => null);
  when(runner.attachMetadataToLastAssistantMessage(any)).thenReturn(null);
  when(runner.activeModel).thenReturn('model-a');
  when(runner.activeModelDisplay).thenReturn('Model A');
  when(runner.activeProvider).thenReturn('provider-a');
  when(runner.runtimeMs).thenReturn(5);
  when(runner.lastUsage).thenReturn(const {});
  when(runner.accumulatedUsage).thenReturn(const {});
  when(
    runner.beginAuthoritativeRun(
      any,
      workItemId: anyNamed('workItemId'),
      generation: anyNamed('generation'),
    ),
  ).thenReturn(null);
  when(runner.endAuthoritativeRun(any)).thenReturn(null);
  getIt.registerFactoryParam<AgentRunner, String, void>(
    (sessionId, _) => runner,
  );

  final crashStore = _CrashStore(
    sessionManager: sessionManager,
    afterStatus: 'executing_tool',
  );
  getIt.registerSingleton<SuspendedCheckpointStore>(crashStore);
  final bridge = PlatformRuntimeBridge();
  bridge.attachResponseSink((_) {});
  final permissionManager = PermissionManager(
    policyStore: WorkspacePolicyStore(),
    platformRuntimeBridge: bridge,
    checkpointStore: crashStore,
  );
  final registry = ToolBackgroundRegistry(
    repository: persisted.backgroundTasks,
    delivery: null,
  );
  getIt.registerSingleton<ToolBackgroundRegistry>(registry);
  final skillRegistry = const SkillRegistry();
  final workspaces = LocalWorkspaceRuntimeService(
    skillRegistry: skillRegistry,
    skillLoadService: SkillLoadService(registry: skillRegistry),
  );
  final service = SuspendedResumeService(
    checkpointStore: crashStore,
    sessionManager: sessionManager,
    runtimeCatalog: LocalRuntimeCatalog(
      workspaceRuntimeService: workspaces,
      permissionManager: permissionManager,
      platformRuntimeBridge: bridge,
      mcpRuntimeManager: _NoopMcpRuntimeManager(),
    ),
    runtimeContextBuilder: const RuntimeContextBuilder(
      skillRegistry: SkillRegistry(),
    ),
    workspaceRuntimeService: workspaces,
    permissionManager: permissionManager,
    persistedState: persisted,
    backgroundTasks: registry,
  );
  final decision = _sanitizedDecisionFor(scenario, answer: answer);
  final crash = await _capture(
    scenario.placement == _Placement.foreground
        ? service.resumeFromDecision(
            requestId: _requestId,
            decision: decision,
            emitResponse: (_) async {},
          )
        : service.resumeBackgroundDecision(
            requestId: _requestId,
            decision: decision,
            emitResponse: (_) async {},
          ),
  );
  expect(crash, isA<_Crash>());
  final afterMark = _checkpointByRequest(state, _requestId);
  expect(afterMark?.status, 'executing_tool');

  await _recoverExecutingCrash(
    scenario,
    state,
    persisted,
    sessionManager,
    crashingStatus: 'executing_tool',
    toolCallId: _toolCallId,
  );
}

Future<void> _recoverExecutingCrash(
  _Scenario scenario,
  AgentStateDatabase state,
  PersistedRuntimeStateRepository persisted,
  SessionManager sessionManager, {
  required String crashingStatus,
  required String toolCallId,
}) async {
  final recovery = await _RecoveryHarness.start(state);
  await recovery.recover();
  expect(recovery.decisionResumes, isEmpty);
  expect(recovery.executedTools, 0);
  if (scenario.placement == _Placement.foreground) {
    if (scenario.phase == 'restoredExecuting') {
      expect(
        recovery.resumeSuspendedCalls,
        hasLength(1),
        reason: 'the existing automatic unknown-outcome path resumes once',
      );
      final work = recovery.persisted.findWorkItem(_workItemId);
      expect(work?.state, isNot(SessionWorkState.blocked));
    } else {
      expect(
        recovery.restoredTurnIsResume,
        hasLength(1),
        reason: 'the existing automatic unknown-outcome path resumes once',
      );
      final work = recovery.persisted.findWorkItem(_workItemId);
      expect(work?.state, isNot(SessionWorkState.waiting));
    }
    expect(
      _checkpointsIn(state, {
        'awaiting_permission',
        'decision_ready',
        'approved',
        'denied',
      }),
      isEmpty,
    );
  } else {
    expect(
      recovery.appender.rows,
      hasLength(1),
      reason: 'background recovery delivers one interrupted entry',
    );
    expect(recovery.appender.rows.single.content ?? '', isNotEmpty);
    final task = recovery.persisted.backgroundTasks.findTask(_taskId);
    expect(task?.status, BackgroundToolTaskStatus.delivered);
    expect(task?.resultMessageId, isNotNull);
    expect(
      _checkpointsIn(state, {
        'awaiting_permission',
        'decision_ready',
        'approved',
        'denied',
      }),
      isEmpty,
    );
    if (scenario.placement == _Placement.movedRunning &&
        recovery.terminatedFingerprints.isNotEmpty) {
      expect(recovery.terminatedFingerprints, hasLength(1));
    }
  }
  expect(
    _checkpointByRequest(state, _requestId)?.status,
    isNot(crashingStatus == 'executing_tool' ? 'awaiting_permission' : ''),
  );
}

Future<void> _runExecutingProgress(
  _Scenario scenario,
  AgentStateDatabase state,
  PersistedRuntimeStateRepository persisted,
  SessionManager sessionManager,
) async {
  await _seedHistory(
    sessionManager,
    toolName: 'shell_execute',
    toolCallId: _toolCallId,
  );
  await _seedCheckpoint(
    state,
    status: 'executing_tool',
    requestId: _requestId,
    toolCallId: _toolCallId,
    toolName: 'shell_execute',
    arguments: _toolArgumentsFor(scenario),
  );
  await _seedWorkItem(
    persisted,
    state: SessionWorkState.running,
    toolCallId: _toolCallId,
    withProgress: true,
  );

  final recovery = await _RecoveryHarness.start(state);
  await recovery.recover();
  expect(recovery.decisionResumes, isEmpty);
  expect(recovery.executedTools, 0);
  final messages = recovery.sessionManager.getMessages(_sessionId);
  final toolResults = messages
      .where(
        (message) =>
            message.role == MessageRole.tool &&
            message.toolCallId == _toolCallId,
      )
      .toList();
  expect(
    toolResults,
    hasLength(1),
    reason: 'the started command ends as one interrupted result',
  );
  expect(
    toolResults.single.content,
    contains('partial command output'),
  );
  expect(
    toolResults.single.content,
    contains('interrupted'),
  );
  expect(recovery.restoredTurnIsResume, hasLength(1));
  recovery.expectNoOpenWait();
}

Future<void> _runLegacyApproved(
  _Scenario scenario,
  AgentStateDatabase state,
  PersistedRuntimeStateRepository persisted,
  SessionManager sessionManager,
) async {
  await _seedHistory(
    sessionManager,
    toolName: 'shell_execute',
    toolCallId: _toolCallId,
  );
  await _seedCheckpoint(
    state,
    status: 'approved',
    requestId: _requestId,
    toolCallId: _toolCallId,
    toolName: 'shell_execute',
    arguments: _toolArgumentsFor(scenario),
  );
  if (scenario.placement == _Placement.foreground) {
    await _seedWorkItem(persisted, toolCallId: _toolCallId);
  } else {
    await _seedBackgroundTask(
      persisted,
      toolCallId: _toolCallId,
      toolName: 'shell_execute',
      status: scenario.placement == _Placement.movedRunning
          ? BackgroundToolTaskStatus.running
          : BackgroundToolTaskStatus.awaitingUser,
    );
  }

  final recovery = await _RecoveryHarness.start(state);
  await recovery.recover();
  expect(recovery.decisionResumes, isEmpty);
  expect(recovery.executedTools, 0);
  expect(
    _checkpointsIn(state, {'approved', 'denied'}),
    isEmpty,
    reason: 'legacy approved/denied statuses must be retired on startup',
  );
  if (scenario.placement == _Placement.foreground) {
    expect(recovery.restoredTurnIsResume, hasLength(1));
    expect(
      _checkpointByRequest(state, _requestId)?.status,
      'executing_tool',
    );
  } else {
    expect(recovery.appender.rows, hasLength(1));
    final task = recovery.persisted.backgroundTasks.findTask(_taskId);
    expect(task?.status, BackgroundToolTaskStatus.delivered);
  }
}

Future<void> _runLegacyDenied(
  _Scenario scenario,
  AgentStateDatabase state,
  PersistedRuntimeStateRepository persisted,
  SessionManager sessionManager,
) async {
  await _seedHistory(
    sessionManager,
    toolName: 'shell_execute',
    toolCallId: _toolCallId,
  );
  await _seedCheckpoint(
    state,
    status: 'denied',
    requestId: _requestId,
    toolCallId: _toolCallId,
    toolName: 'shell_execute',
    arguments: _toolArgumentsFor(scenario),
  );
  if (scenario.placement == _Placement.foreground) {
    await _seedWorkItem(persisted, toolCallId: _toolCallId);
  } else {
    await _seedBackgroundTask(
      persisted,
      toolCallId: _toolCallId,
      toolName: 'shell_execute',
      status: BackgroundToolTaskStatus.awaitingUser,
    );
  }

  final recovery = await _RecoveryHarness.start(state);
  await recovery.recover();
  expect(recovery.decisionResumes, hasLength(1));
  expect(recovery.decisionResumes.single.forcedOutput, contains('denied permission'));
  expect(recovery.decisionResumes.single.forcedErrorCode, ToolResultErrorCode.permissionDenied);
  expect(recovery.executedTools, 0);
  if (scenario.placement == _Placement.foreground) {
    recovery.expectCompletedWorkItem();
  } else {
    expect(recovery.persisted.backgroundTasks.findTask(_taskId), isNull);
  }
  recovery.expectNoOpenWait();
}
