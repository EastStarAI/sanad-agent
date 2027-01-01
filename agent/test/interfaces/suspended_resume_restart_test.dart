import 'dart:async';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:mockito/mockito.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/permissions/workspace_policy_store.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/capabilities/runtime/runtime_context_builder.dart';
import 'package:sanad_agent/capabilities/secrets/secret_acquisition.dart';
import 'package:sanad_agent/capabilities/skills/skill_load_service.dart';
import 'package:sanad_agent/capabilities/skills/skill_registry.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/tools/system/process_tree_controller.dart';
import 'package:sanad_agent/capabilities/models/tool_schema.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/core/models/view_image_media_metadata.dart';
import 'package:sanad_agent/engine/runtime/continuation_checkpoint_coordinator.dart';
import 'package:sanad_agent/engine/runtime/machine_entry_appender.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/engine/runtime/tool_execution_coordinator.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/notifications/session_notification_switch.dart';
import 'package:sanad_agent/interfaces/runtime/background_card_answer_coordinator.dart';
import 'package:sanad_agent/interfaces/runtime/background_result_delivery.dart';
import 'package:sanad_agent/interfaces/runtime/background_task_restart_reconciler.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/session_queue_coordinator.dart';
import 'package:sanad_agent/interfaces/runtime/session_startup_recovery_coordinator.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_checkpoint_store.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_resume_service.dart';
import 'package:sanad_agent/plugins/plugin_manager.dart';
import 'package:test/test.dart';

import 'interfaces_test.mocks.dart';
import '../support/isolated_sanad_test_home.dart';

void main() {
  useIsolatedSanadTestHome();
  group('SuspendedResumeService restart recovery', () {
    late AgentStateDatabase stateDb;
    late PersistedRuntimeStateRepository repo;
    late MockAgentRunner mockAgentRunner;
    late MockSessionManager mockSessionManager;
    late MockSessionDB mockSessionDb;
    late LocalRuntimeCatalog runtimeCatalog;
    late LocalWorkspaceRuntimeService workspaceRuntimeService;

    setUp(() async {
      await getIt.reset();
      SessionManager.resetForTesting();
      getIt.allowReassignment = true;

      stateDb = AgentStateDatabase.inMemory();
      repo = PersistedRuntimeStateRepository(stateDb.db);
      getIt.registerSingleton<AgentStateDatabase>(stateDb);
      getIt.registerSingleton<PersistedRuntimeStateRepository>(repo);

      mockAgentRunner = MockAgentRunner();
      mockSessionManager = MockSessionManager();
      mockSessionDb = MockSessionDB();

      when(mockSessionManager.db).thenReturn(mockSessionDb);
      when(mockSessionDb.saveSession(any)).thenReturn(null);
      when(mockSessionManager.getSessionMetadata(any)).thenReturn(null);
      when(mockSessionManager.saveSessionMetadata(any, any)).thenReturn(null);
      // No durable row by default: the resume publishes its terminal copy.
      // A test that pins live-equals-stored stubs the committed row itself.
      when(
        mockSessionManager.latestActiveDurableMessage(
          sessionId: anyNamed('sessionId'),
          role: anyNamed('role'),
          requestId: anyNamed('requestId'),
          runId: anyNamed('runId'),
        ),
      ).thenReturn(null);

      when(mockAgentRunner.accumulatedUsage).thenReturn({
        'prompt_tokens': 0,
        'completion_tokens': 0,
        'total_tokens': 0,
      });
      when(mockAgentRunner.lastUsage).thenReturn({
        'prompt_tokens': 0,
        'completion_tokens': 0,
        'total_tokens': 0,
      });
      when(mockAgentRunner.runtimeMs).thenReturn(50);
      when(mockAgentRunner.activeModel).thenReturn('mock-model');
      when(mockAgentRunner.activeModelDisplay).thenReturn('Mock Model');
      when(mockAgentRunner.activeProvider).thenReturn('mock-provider');
      when(mockAgentRunner.currentModelStepId).thenReturn('step-restart-1');
      when(mockAgentRunner.getContextTokens()).thenAnswer((_) async => 100);
      when(
        mockAgentRunner.getContextUsageSnapshot(),
      ).thenAnswer((_) async => null);
      when(
        mockAgentRunner.attachMetadataToLastAssistantMessage(any),
      ).thenReturn(null);
      when(mockAgentRunner.registry).thenReturn(ToolsRegistry());
      when(mockAgentRunner.endAuthoritativeRun(any)).thenReturn(null);

      getIt.registerFactoryParam<AgentRunner, String, void>(
        (sessionId, _) => mockAgentRunner,
      );

      final skillRegistry = const SkillRegistry();
      workspaceRuntimeService = LocalWorkspaceRuntimeService(
        skillRegistry: skillRegistry,
        skillLoadService: SkillLoadService(registry: skillRegistry),
      );
      getIt.registerSingleton<LocalWorkspaceRuntimeService>(
        workspaceRuntimeService,
      );

      final permissionManager = PermissionManager(
        policyStore: WorkspacePolicyStore(),
        platformRuntimeBridge: PlatformRuntimeBridge(),
        checkpointStore: SuspendedCheckpointStore(
          sessionManager: mockSessionManager,
        ),
      );
      getIt.registerSingleton<PermissionManager>(permissionManager);

      runtimeCatalog = LocalRuntimeCatalog(
        workspaceRuntimeService: workspaceRuntimeService,
        permissionManager: permissionManager,
        platformRuntimeBridge: PlatformRuntimeBridge(),
        mcpRuntimeManager: _NoopMcpRuntimeManager(),
      );
      getIt.registerSingleton<LocalRuntimeCatalog>(runtimeCatalog);
      getIt.registerSingleton<RuntimeContextBuilder>(
        const RuntimeContextBuilder(skillRegistry: SkillRegistry()),
      );
    });

    tearDown(() async {
      SessionManager.resetForTesting();
      await getIt.reset();
      stateDb.dispose();
    });

    test(
      'resumePersistedDecision reclaims decision_ready checkpoint exactly once and resumes successfully',
      () async {
        final now = DateTime.now().toUtc();
        const sessionId = 'session-restart-ready';
        const toolCallId = 'call-restart-ready';
        const requestId = 'req-restart-ready';

        stateDb.db.execute(
          "INSERT INTO sessions (session_id, model, created_at, updated_at) VALUES ('$sessionId', 'gpt-4o', ?, ?)",
          [now.toIso8601String(), now.toIso8601String()],
        );

        final readyCheckpoint = SuspendedCheckpoint(
          checkpointId: 'checkpoint-ready',
          sessionId: sessionId,
          requestId: requestId,
          toolCallId: toolCallId,
          toolName: 'system_ask_user',
          status: 'decision_ready',
          toolArguments: const {'questions': []},
          permissionPayload: const {'questions': []},
          resolvedDecision: const {'answer': 'resumed from persisted decision'},
          createdAt: now,
          updatedAt: now,
        );
        SessionDB.fromState(stateDb).saveSuspendedCheckpoint(readyCheckpoint);

        repo.insertWorkItem(
          SessionWorkItem(
            workItemId: 'work-restart-ready',
            sessionId: sessionId,
            requestId: 'turn-restart-ready',
            sequence: 0,
            state: SessionWorkState.waiting,
            attempt: 0,
            continuationMetadata: const {
              'owner_run_id': 'run-restart-ready',
              'owner_generation': 2,
              'currently_executing_tools': [toolCallId],
            },
            payload: const {
              'eventMetadata': {
                'payload': {
                  'session_metadata': {runCommandTurnMetadataKey: true},
                },
              },
            },
            createdAt: now,
            updatedAt: now,
          ),
        );

        when(
          mockSessionManager.getSuspendedCheckpointByRequestId(requestId),
        ).thenReturn(readyCheckpoint);
        when(
          mockSessionManager.deleteSuspendedCheckpointByRequestId(requestId),
        ).thenAnswer((_) {
          SessionDB.fromState(
            stateDb,
          ).deleteSuspendedCheckpointByRequestId(requestId);
        });

        when(
          mockAgentRunner.beginAuthoritativeRun(
            'run-restart-ready',
            workItemId: 'work-restart-ready',
            generation: 2,
          ),
        ).thenReturn(null);

        when(
          mockAgentRunner.resumeAfterToolCall(
            toolCallId: toolCallId,
            toolName: 'system_ask_user',
            arguments: readyCheckpoint.toolArguments,
            runtimeSystemPrompt: anyNamed('runtimeSystemPrompt'),
            forcedOutput:
                '[{"question":"","answer":"resumed from persisted decision"}]',
            forcedIsError: false,
            onToolEvent: anyNamed('onToolEvent'),
            onThoughtDelta: anyNamed('onThoughtDelta'),
            onReasoningDelta: anyNamed('onReasoningDelta'),
          ),
        ).thenAnswer((_) async* {
          yield 'reclaimed restart output';
        });

        final checkpointStore = SuspendedCheckpointStore(
          sessionManager: mockSessionManager,
        );
        final service = SuspendedResumeService(
          checkpointStore: checkpointStore,
          sessionManager: mockSessionManager,
          runtimeCatalog: runtimeCatalog,
          runtimeContextBuilder: const RuntimeContextBuilder(
            skillRegistry: SkillRegistry(),
          ),
          workspaceRuntimeService: workspaceRuntimeService,
          permissionManager: getIt<PermissionManager>(),
          persistedState: repo,
        );

        // 1. Fresh response on decision_ready checkpoint must be rejected (requires awaiting_permission)
        final freshRejected = await service.resumeFromDecision(
          requestId: requestId,
          decision: const {'answer': 'attempt fresh answer'},
          emitResponse: (_) async {},
        );
        expect(
          freshRejected,
          isFalse,
          reason: 'resumeFromDecision must reject decision_ready checkpoint',
        );

        // The resumed reply publishes its committed durable row, so the
        // live footer instant is exactly the stored completion instant.
        when(
          mockSessionManager.latestActiveDurableMessage(
            sessionId: anyNamed('sessionId'),
            role: anyNamed('role'),
            requestId: anyNamed('requestId'),
            runId: anyNamed('runId'),
          ),
        ).thenAnswer((_) {
          final rows = SessionDB.fromState(stateDb)
              .getMessages(sessionId)
              .where((m) => m.role == MessageRole.assistant)
              .toList();
          return rows.isEmpty ? null : rows.last;
        });

        // 2. resumePersistedDecision on decision_ready checkpoint must succeed and resume
        final responses = <GatewayResponse>[];
        final firstReclaimed = await service.resumePersistedDecision(
          requestId: requestId,
          decision: readyCheckpoint.resolvedDecision!,
          emitResponse: (resp) async => responses.add(resp),
        );
        expect(
          firstReclaimed,
          isTrue,
          reason:
              'resumePersistedDecision must succeed on decision_ready checkpoint',
        );
        expect(responses.last.isComplete, isTrue);
        expect(
          responses.last.message.content,
          equals('reclaimed restart output'),
        );
        expect(
          repo.findWorkItem('work-restart-ready')?.state,
          SessionWorkState.completed,
        );
        final storedReply = SessionDB.fromState(stateDb)
            .getMessages(sessionId)
            .singleWhere((m) => m.role == MessageRole.assistant);
        expect(storedReply.metadata?['completed_at'], isNotNull);
        expect(
          responses.last.message.metadata?['terminal_work_item_id'],
          'work-restart-ready',
        );
        expect(
          responses.last.message.metadata?['completed_at'],
          storedReply.metadata?['completed_at'],
        );
        // The answered card of a delegated turn keeps its per-turn marker:
        // rebuilding tools for the resumed turn disables background moves.
        expect(mockAgentRunner.registry.backgroundToolsAllowed, isFalse);

        // 3. Persisted decision must be reclaimed exactly once
        when(
          mockSessionManager.getSuspendedCheckpointByRequestId(requestId),
        ).thenReturn(null);
        final secondReclaim = await service.resumePersistedDecision(
          requestId: requestId,
          decision: readyCheckpoint.resolvedDecision!,
          emitResponse: (_) async {},
        );
        expect(
          secondReclaim,
          isFalse,
          reason:
              'resumePersistedDecision must fail on second reclaim (exactly once)',
        );
      },
    );

    test(
      'resumeFromDecision requires awaiting_permission and resumePersistedDecision rejects awaiting_permission',
      () async {
        final now = DateTime.now().toUtc();
        const sessionId = 'session-awaiting-check';
        const toolCallId = 'call-awaiting-check';
        const requestId = 'req-awaiting-check';

        stateDb.db.execute(
          "INSERT INTO sessions (session_id, model, created_at, updated_at) VALUES ('$sessionId', 'gpt-4o', ?, ?)",
          [now.toIso8601String(), now.toIso8601String()],
        );

        final awaitingCheckpoint = SuspendedCheckpoint(
          checkpointId: 'checkpoint-awaiting',
          sessionId: sessionId,
          requestId: requestId,
          toolCallId: toolCallId,
          toolName: 'system_ask_user',
          status: 'awaiting_permission',
          toolArguments: const {'questions': []},
          permissionPayload: const {'questions': []},
          createdAt: now,
          updatedAt: now,
        );
        SessionDB.fromState(
          stateDb,
        ).saveSuspendedCheckpoint(awaitingCheckpoint);

        repo.insertWorkItem(
          SessionWorkItem(
            workItemId: 'work-awaiting-check',
            sessionId: sessionId,
            requestId: 'turn-awaiting-check',
            sequence: 0,
            state: SessionWorkState.waiting,
            attempt: 0,
            continuationMetadata: const {
              'owner_run_id': 'run-awaiting-check',
              'owner_generation': 1,
              'currently_executing_tools': [toolCallId],
            },
            createdAt: now,
            updatedAt: now,
          ),
        );

        when(
          mockSessionManager.getSuspendedCheckpointByRequestId(requestId),
        ).thenReturn(awaitingCheckpoint);
        when(
          mockSessionManager.deleteSuspendedCheckpointByRequestId(requestId),
        ).thenAnswer((_) {
          SessionDB.fromState(
            stateDb,
          ).deleteSuspendedCheckpointByRequestId(requestId);
        });

        when(
          mockAgentRunner.beginAuthoritativeRun(
            'run-awaiting-check',
            workItemId: 'work-awaiting-check',
            generation: 1,
          ),
        ).thenReturn(null);

        when(
          mockAgentRunner.resumeAfterToolCall(
            toolCallId: toolCallId,
            toolName: 'system_ask_user',
            arguments: awaitingCheckpoint.toolArguments,
            runtimeSystemPrompt: anyNamed('runtimeSystemPrompt'),
            forcedOutput: '[{"question":"","answer":"fresh answer provided"}]',
            forcedIsError: false,
            onToolEvent: anyNamed('onToolEvent'),
            onThoughtDelta: anyNamed('onThoughtDelta'),
            onReasoningDelta: anyNamed('onReasoningDelta'),
          ),
        ).thenAnswer((invocation) async* {
          final onToolEvent =
              invocation.namedArguments[#onToolEvent] as ToolEventCallback?;
          await onToolEvent?.call(
            toolName: 'system_ask_user',
            output: 'fresh answer result',
            isError: false,
            isStart: false,
            toolRunId: toolCallId,
          );
          yield 'fresh turn completed';
        });

        final checkpointStore = SuspendedCheckpointStore(
          sessionManager: mockSessionManager,
        );
        final service = SuspendedResumeService(
          checkpointStore: checkpointStore,
          sessionManager: mockSessionManager,
          runtimeCatalog: runtimeCatalog,
          runtimeContextBuilder: const RuntimeContextBuilder(
            skillRegistry: SkillRegistry(),
          ),
          workspaceRuntimeService: workspaceRuntimeService,
          permissionManager: getIt<PermissionManager>(),
          persistedState: repo,
        );

        // 1. resumePersistedDecision on awaiting_permission checkpoint must be rejected
        final persistedRejected = await service.resumePersistedDecision(
          requestId: requestId,
          decision: const {'answer': 'attempt persisted on awaiting'},
          emitResponse: (_) async {},
        );
        expect(
          persistedRejected,
          isFalse,
          reason:
              'resumePersistedDecision must reject awaiting_permission status',
        );

        // 2. resumeFromDecision on awaiting_permission checkpoint must succeed
        final freshResponses = <GatewayResponse>[];
        final freshSucceeded = await service.resumeFromDecision(
          requestId: requestId,
          decision: const {'answer': 'fresh answer provided'},
          emitResponse: (resp) async => freshResponses.add(resp),
        );
        expect(
          freshSucceeded,
          isTrue,
          reason:
              'resumeFromDecision must succeed on awaiting_permission checkpoint',
        );
        expect(freshResponses.last.isComplete, isTrue);
        expect(
          freshResponses.last.message.content,
          equals('fresh turn completed'),
        );
        expect(
          freshResponses
              .where((response) => response.isToolResult)
              .single
              .message
              .metadata?['background'],
          isNull,
          reason: 'an ordinary resume carries no background state',
        );
        expect(
          repo.findWorkItem('work-awaiting-check')?.state,
          SessionWorkState.completed,
        );
      },
    );

    test(
      'resumePersistedDecision preserves session affinity and kind validation',
      () async {
        final now = DateTime.now().toUtc();
        const askSessionId = 'session-ask-val';
        const permSessionId = 'session-perm-val';
        const askToolCallId = 'call-ask-check';
        const askRequestId = 'req-ask-check';
        const permToolCallId = 'call-perm-check';
        const permRequestId = 'req-perm-check';

        stateDb.db.execute(
          "INSERT INTO sessions (session_id, model, created_at, updated_at) VALUES ('$askSessionId', 'gpt-4o', ?, ?)",
          [now.toIso8601String(), now.toIso8601String()],
        );
        stateDb.db.execute(
          "INSERT INTO sessions (session_id, model, created_at, updated_at) VALUES ('$permSessionId', 'gpt-4o', ?, ?)",
          [now.toIso8601String(), now.toIso8601String()],
        );

        final askCheckpoint = SuspendedCheckpoint(
          checkpointId: 'checkpoint-ask-val',
          sessionId: askSessionId,
          requestId: askRequestId,
          toolCallId: askToolCallId,
          toolName: 'system_ask_user',
          status: 'decision_ready',
          toolArguments: const {'questions': []},
          permissionPayload: const {'questions': []},
          resolvedDecision: const {'answer': 'valid answer'},
          createdAt: now,
          updatedAt: now,
        );
        SessionDB.fromState(stateDb).saveSuspendedCheckpoint(askCheckpoint);

        final permCheckpoint = SuspendedCheckpoint(
          checkpointId: 'checkpoint-perm-val',
          sessionId: permSessionId,
          requestId: permRequestId,
          toolCallId: permToolCallId,
          toolName: 'bash',
          status: 'decision_ready',
          toolArguments: const {'command': 'ls'},
          permissionPayload: const {'tool_name': 'bash'},
          resolvedDecision: const {'allowed': true},
          createdAt: now,
          updatedAt: now,
        );
        SessionDB.fromState(stateDb).saveSuspendedCheckpoint(permCheckpoint);

        repo.insertWorkItem(
          SessionWorkItem(
            workItemId: 'work-ask-val',
            sessionId: askSessionId,
            requestId: 'turn-ask-val',
            sequence: 0,
            state: SessionWorkState.waiting,
            attempt: 0,
            continuationMetadata: const {
              'owner_run_id': 'run-ask-val',
              'owner_generation': 1,
              'currently_executing_tools': [askToolCallId],
            },
            createdAt: now,
            updatedAt: now,
          ),
        );

        repo.insertWorkItem(
          SessionWorkItem(
            workItemId: 'work-perm-val',
            sessionId: permSessionId,
            requestId: 'turn-perm-val',
            sequence: 1,
            state: SessionWorkState.waiting,
            attempt: 0,
            continuationMetadata: const {
              'owner_run_id': 'run-perm-val',
              'owner_generation': 1,
              'currently_executing_tools': [permToolCallId],
            },
            createdAt: now,
            updatedAt: now,
          ),
        );

        when(
          mockSessionManager.getSuspendedCheckpointByRequestId(askRequestId),
        ).thenReturn(askCheckpoint);
        when(
          mockSessionManager.getSuspendedCheckpointByRequestId(permRequestId),
        ).thenReturn(permCheckpoint);

        when(
          mockAgentRunner.beginAuthoritativeRun(
            'run-perm-val',
            workItemId: 'work-perm-val',
            generation: 1,
          ),
        ).thenReturn(null);

        when(
          mockAgentRunner.resumeAfterToolCall(
            toolCallId: permToolCallId,
            toolName: 'bash',
            arguments: permCheckpoint.toolArguments,
            runtimeSystemPrompt: anyNamed('runtimeSystemPrompt'),
            forcedOutput: null,
            forcedIsError: false,
            onToolEvent: anyNamed('onToolEvent'),
            onThoughtDelta: anyNamed('onThoughtDelta'),
            onReasoningDelta: anyNamed('onReasoningDelta'),
          ),
        ).thenAnswer((_) async* {
          yield 'tool executed and resumed';
        });

        final checkpointStore = SuspendedCheckpointStore(
          sessionManager: mockSessionManager,
        );
        final service = SuspendedResumeService(
          checkpointStore: checkpointStore,
          sessionManager: mockSessionManager,
          runtimeCatalog: runtimeCatalog,
          runtimeContextBuilder: const RuntimeContextBuilder(
            skillRegistry: SkillRegistry(),
          ),
          workspaceRuntimeService: workspaceRuntimeService,
          permissionManager: getIt<PermissionManager>(),
          persistedState: repo,
        );

        // 1. Cross-session rejection: mismatched session_id must return false
        final crossSessionResult = await service.resumePersistedDecision(
          requestId: askRequestId,
          decision: const {
            'session_id': 'mismatched-session-id',
            'answer': 'valid answer',
          },
          emitResponse: (_) async {},
        );
        expect(
          crossSessionResult,
          isFalse,
          reason: 'Cross-session decision must be rejected',
        );

        // 2. Ask User kind validation: missing or empty answer must return false
        final emptyAnswerResult = await service.resumePersistedDecision(
          requestId: askRequestId,
          decision: const {'answer': '   '},
          emitResponse: (_) async {},
        );
        expect(
          emptyAnswerResult,
          isFalse,
          reason: 'Empty answer must be rejected',
        );

        final wrongKindForAskUser = await service.resumePersistedDecision(
          requestId: askRequestId,
          decision: const {'allowed': true},
          emitResponse: (_) async {},
        );
        expect(
          wrongKindForAskUser,
          isFalse,
          reason: 'Allowed decision for ask-user question must be rejected',
        );

        // 3. Tool permission kind validation: missing allowed/decision must return false
        final wrongKindForTool = await service.resumePersistedDecision(
          requestId: permRequestId,
          decision: const {'answer': 'some answer'},
          emitResponse: (_) async {},
        );
        expect(
          wrongKindForTool,
          isFalse,
          reason: 'Answer decision for tool permission must be rejected',
        );

        // 4. Valid tool permission restart reclaim succeeds
        final toolResponses = <GatewayResponse>[];
        final toolReclaimSucceeded = await service.resumePersistedDecision(
          requestId: permRequestId,
          decision: const {'allowed': true},
          emitResponse: (resp) async => toolResponses.add(resp),
        );
        expect(
          toolReclaimSucceeded,
          isTrue,
          reason: 'Valid tool permission restart reclaim must succeed',
        );
        expect(toolResponses.last.isComplete, isTrue);
        expect(
          toolResponses.last.message.content,
          equals('tool executed and resumed'),
        );
        expect(
          repo.findWorkItem('work-perm-val')?.state,
          SessionWorkState.completed,
        );
      },
    );

    test(
      'a secret-request checkpoint resumes with the value-free result and never re-runs the tool',
      () async {
        final now = DateTime.now().toUtc();
        const sessionId = 'session-secret-resume';
        const toolCallId = 'call-secret-resume';
        const requestId = 'req-secret-resume';
        stateDb.db.execute(
          "INSERT INTO sessions (session_id, model, created_at, updated_at) VALUES ('$sessionId', 'gpt-4o', ?, ?)",
          [now.toIso8601String(), now.toIso8601String()],
        );
        final checkpoint = SuspendedCheckpoint(
          checkpointId: 'checkpoint-secret',
          sessionId: sessionId,
          requestId: requestId,
          toolCallId: toolCallId,
          toolName: SecretToolNames.request,
          status: 'awaiting_permission',
          toolArguments: const {'reason': 'r', 'fields': []},
          permissionPayload: const {'fields': []},
          createdAt: now,
          updatedAt: now,
        );
        SessionDB.fromState(stateDb).saveSuspendedCheckpoint(checkpoint);
        repo.insertWorkItem(
          SessionWorkItem(
            workItemId: 'work-secret-resume',
            sessionId: sessionId,
            requestId: 'turn-secret-resume',
            sequence: 0,
            state: SessionWorkState.waiting,
            attempt: 0,
            continuationMetadata: const {
              'owner_run_id': 'run-secret-resume',
              'owner_generation': 1,
              'currently_executing_tools': [toolCallId],
            },
            createdAt: now,
            updatedAt: now,
          ),
        );
        when(
          mockSessionManager.getSuspendedCheckpointByRequestId(requestId),
        ).thenReturn(checkpoint);
        when(
          mockSessionManager.deleteSuspendedCheckpointByRequestId(requestId),
        ).thenAnswer((_) {
          SessionDB.fromState(
            stateDb,
          ).deleteSuspendedCheckpointByRequestId(requestId);
        });
        when(
          mockAgentRunner.beginAuthoritativeRun(
            'run-secret-resume',
            workItemId: 'work-secret-resume',
            generation: 1,
          ),
        ).thenReturn(null);
        const decision = {
          'allowed': true,
          SecretAcquisition.outcomeKey: 'stored',
          SecretAcquisition.namesKey: ['DEMO_TOKEN'],
        };
        final expected = SecretAcquisition.resultFor(decision);
        when(
          mockAgentRunner.resumeAfterToolCall(
            toolCallId: toolCallId,
            toolName: SecretToolNames.request,
            arguments: checkpoint.toolArguments,
            runtimeSystemPrompt: anyNamed('runtimeSystemPrompt'),
            forcedOutput: expected.text,
            forcedIsError: false,
            onToolEvent: anyNamed('onToolEvent'),
            onThoughtDelta: anyNamed('onThoughtDelta'),
            onReasoningDelta: anyNamed('onReasoningDelta'),
          ),
        ).thenAnswer((_) async* {
          yield 'secret turn completed';
        });

        final service = SuspendedResumeService(
          checkpointStore: SuspendedCheckpointStore(
            sessionManager: mockSessionManager,
          ),
          sessionManager: mockSessionManager,
          runtimeCatalog: runtimeCatalog,
          runtimeContextBuilder: const RuntimeContextBuilder(
            skillRegistry: SkillRegistry(),
          ),
          workspaceRuntimeService: workspaceRuntimeService,
          permissionManager: getIt<PermissionManager>(),
          persistedState: repo,
        );
        final responses = <GatewayResponse>[];
        final resumed = await service.resumeFromDecision(
          requestId: requestId,
          decision: decision,
          emitResponse: (response) async => responses.add(response),
        );

        expect(resumed, isTrue);
        expect(responses.last.message.content, 'secret turn completed');
        expect(
          repo.findWorkItem('work-secret-resume')?.state,
          SessionWorkState.completed,
        );
      },
    );

    test(
      'resumeBackgroundDecision answers a moved call exactly once without a work item',
      () async {
        final now = DateTime.now().toUtc();
        const sessionId = 'session-bg-restart';
        const toolCallId = 'call-bg-restart';
        const requestId = 'req-bg-restart';

        stateDb.db.execute(
          "INSERT INTO sessions (session_id, model, created_at, updated_at) VALUES ('$sessionId', 'gpt-4o', ?, ?)",
          [now.toIso8601String(), now.toIso8601String()],
        );

        final checkpoint = SuspendedCheckpoint(
          checkpointId: 'checkpoint-bg',
          sessionId: sessionId,
          requestId: requestId,
          toolCallId: toolCallId,
          toolName: 'system_ask_user',
          status: 'awaiting_permission',
          toolArguments: const {'questions': []},
          permissionPayload: const {'questions': []},
          createdAt: now,
          updatedAt: now,
        );
        SessionDB.fromState(stateDb).saveSuspendedCheckpoint(checkpoint);

        // The call has moved: the work item no longer executes it.
        repo.insertWorkItem(
          SessionWorkItem(
            workItemId: 'work-bg-restart',
            sessionId: sessionId,
            requestId: 'turn-bg-restart',
            sequence: 0,
            state: SessionWorkState.waiting,
            attempt: 0,
            continuationMetadata: const {
              'owner_run_id': 'run-turn-restart',
              'owner_generation': 1,
              'currently_executing_tools': ['call-other'],
            },
            createdAt: now,
            updatedAt: now,
          ),
        );
        repo.backgroundTasks.insertTask(
          BackgroundToolTaskRecord(
            taskId: 'task-bg-restart',
            sessionId: sessionId,
            toolCallId: toolCallId,
            toolName: 'system_ask_user',
            runId: 'run-bg-restart',
            generation: 5,
            status: BackgroundToolTaskStatus.awaitingUser,
            movedAt: now,
            createdAt: now,
            updatedAt: now,
          ),
        );

        when(
          mockSessionManager.getSuspendedCheckpointByRequestId(requestId),
        ).thenReturn(checkpoint);
        when(
          mockSessionManager.deleteSuspendedCheckpointByRequestId(requestId),
        ).thenAnswer((_) {
          SessionDB.fromState(
            stateDb,
          ).deleteSuspendedCheckpointByRequestId(requestId);
        });
        when(
          mockAgentRunner.beginAuthoritativeRun(
            'run-bg-restart',
            generation: 5,
          ),
        ).thenReturn(null);
        when(
          mockAgentRunner.endAuthoritativeRun('run-bg-restart'),
        ).thenReturn(null);
        when(
          mockAgentRunner.resumeAfterToolCall(
            toolCallId: toolCallId,
            toolName: 'system_ask_user',
            arguments: checkpoint.toolArguments,
            runtimeSystemPrompt: anyNamed('runtimeSystemPrompt'),
            forcedOutput: '[{"question":"","answer":"answer from background"}]',
            forcedIsError: false,
            onToolEvent: anyNamed('onToolEvent'),
            onThoughtDelta: anyNamed('onThoughtDelta'),
            onReasoningDelta: anyNamed('onReasoningDelta'),
          ),
        ).thenAnswer((_) async* {
          yield 'background turn completed';
        });

        final service = SuspendedResumeService(
          checkpointStore: SuspendedCheckpointStore(
            sessionManager: mockSessionManager,
          ),
          sessionManager: mockSessionManager,
          runtimeCatalog: runtimeCatalog,
          runtimeContextBuilder: const RuntimeContextBuilder(
            skillRegistry: SkillRegistry(),
          ),
          workspaceRuntimeService: workspaceRuntimeService,
          permissionManager: getIt<PermissionManager>(),
          persistedState: repo,
        );

        // The ordinary route cannot answer it: no waiting work item executes
        // the moved call.
        final ordinary = await service.resumeFromDecision(
          requestId: requestId,
          decision: const {'answer': 'answer from background'},
          emitResponse: (_) async {},
        );
        expect(ordinary, isFalse);

        final responses = <GatewayResponse>[];
        final resumed = await service.resumeBackgroundDecision(
          requestId: requestId,
          decision: const {'answer': 'answer from background'},
          emitResponse: (response) async => responses.add(response),
        );
        expect(resumed, isTrue);
        expect(responses.last.isComplete, isTrue);
        expect(responses.last.message.content, 'background turn completed');
        expect(
          repo.findWorkItem('work-bg-restart')?.state,
          SessionWorkState.waiting,
          reason: 'the background answer never transitions a work item',
        );
        expect(
          repo.backgroundTasks.findTask('task-bg-restart')?.status,
          BackgroundToolTaskStatus.awaitingUser,
          reason: 'settling the background record belongs to 741',
        );

        // Exactly once: the durable checkpoint is already claimed.
        final second = await service.resumeBackgroundDecision(
          requestId: requestId,
          decision: const {'answer': 'again'},
          emitResponse: (_) async {},
        );
        expect(second, isFalse);
      },
    );

    test(
      'resumeBackgroundDecision reports a skipped secret without permission_denied',
      () async {
        final now = DateTime.now().toUtc();
        const sessionId = 'session-bg-secret-restart';
        const toolCallId = 'call-bg-secret-restart';
        const requestId = 'req-bg-secret-restart';
        const decision = {
          'allowed': false,
          SecretAcquisition.outcomeKey: 'skipped',
        };
        final expected = SecretAcquisition.resultFor(decision);

        stateDb.db.execute(
          "INSERT INTO sessions (session_id, model, created_at, updated_at) VALUES ('$sessionId', 'gpt-4o', ?, ?)",
          [now.toIso8601String(), now.toIso8601String()],
        );
        final checkpoint = SuspendedCheckpoint(
          checkpointId: 'checkpoint-bg-secret',
          sessionId: sessionId,
          requestId: requestId,
          toolCallId: toolCallId,
          toolName: SecretToolNames.request,
          status: 'awaiting_permission',
          toolArguments: const {'fields': []},
          permissionPayload: const {'fields': []},
          createdAt: now,
          updatedAt: now,
        );
        SessionDB.fromState(stateDb).saveSuspendedCheckpoint(checkpoint);
        repo.backgroundTasks.insertTask(
          BackgroundToolTaskRecord(
            taskId: 'task-bg-secret-restart',
            sessionId: sessionId,
            toolCallId: toolCallId,
            toolName: SecretToolNames.request,
            runId: 'run-bg-secret-restart',
            generation: 2,
            status: BackgroundToolTaskStatus.awaitingUser,
            movedAt: now,
            createdAt: now,
            updatedAt: now,
          ),
        );

        when(
          mockSessionManager.getSuspendedCheckpointByRequestId(requestId),
        ).thenReturn(checkpoint);
        when(
          mockSessionManager.deleteSuspendedCheckpointByRequestId(requestId),
        ).thenAnswer((_) {
          SessionDB.fromState(
            stateDb,
          ).deleteSuspendedCheckpointByRequestId(requestId);
        });
        when(
          mockAgentRunner.beginAuthoritativeRun(
            'run-bg-secret-restart',
            generation: 2,
          ),
        ).thenReturn(null);
        when(
          mockAgentRunner.endAuthoritativeRun('run-bg-secret-restart'),
        ).thenReturn(null);
        when(
          mockAgentRunner.resumeAfterToolCall(
            toolCallId: toolCallId,
            toolName: SecretToolNames.request,
            arguments: checkpoint.toolArguments,
            runtimeSystemPrompt: anyNamed('runtimeSystemPrompt'),
            forcedOutput: expected.text,
            forcedIsError: expected.isError,
            forcedErrorCode: null,
            onToolEvent: anyNamed('onToolEvent'),
            onThoughtDelta: anyNamed('onThoughtDelta'),
            onReasoningDelta: anyNamed('onReasoningDelta'),
          ),
        ).thenAnswer((_) async* {
          yield 'secret skipped cleanly';
        });

        final service = SuspendedResumeService(
          checkpointStore: SuspendedCheckpointStore(
            sessionManager: mockSessionManager,
          ),
          sessionManager: mockSessionManager,
          runtimeCatalog: runtimeCatalog,
          runtimeContextBuilder: const RuntimeContextBuilder(
            skillRegistry: SkillRegistry(),
          ),
          workspaceRuntimeService: workspaceRuntimeService,
          permissionManager: getIt<PermissionManager>(),
          persistedState: repo,
        );

        final responses = <GatewayResponse>[];
        final resumed = await service.resumeBackgroundDecision(
          requestId: requestId,
          decision: decision,
          emitResponse: (response) async => responses.add(response),
        );
        expect(resumed, isTrue);
        expect(responses.last.message.content, 'secret skipped cleanly');
        expect(
          await service.resumeBackgroundDecision(
            requestId: requestId,
            decision: decision,
            emitResponse: (_) async {},
          ),
          isFalse,
        );
      },
    );

    test('approved background command after restart owns spawn identity and '
        'cancellation, kills tree on second restart, delivers one interrupted '
        'entry, and does not replay executing_tool', () async {
      final now = DateTime.now().toUtc();
      const sessionId = 'session-bg-approve-r2';
      const toolCallId = 'call-bg-approve-r2';
      const requestId = 'req-bg-approve-r2';
      const taskId = 'task-bg-approve-r2';

      stateDb.db.execute(
        "INSERT INTO sessions (session_id, model, created_at, updated_at) "
        "VALUES ('$sessionId', 'gpt-4o', ?, ?)",
        [now.toIso8601String(), now.toIso8601String()],
      );
      final checkpoint = SuspendedCheckpoint(
        checkpointId: 'cp-bg-approve-r2',
        sessionId: sessionId,
        requestId: requestId,
        toolCallId: toolCallId,
        toolName: 'shell_execute',
        status: 'awaiting_permission',
        toolArguments: const {'command': 'sleep 60'},
        permissionPayload: const {'command': 'sleep 60'},
        createdAt: now,
        updatedAt: now,
      );
      final sessionDb = SessionDB.fromState(stateDb);
      sessionDb.saveSuspendedCheckpoint(checkpoint);
      repo.backgroundTasks.insertTask(
        BackgroundToolTaskRecord(
          taskId: taskId,
          sessionId: sessionId,
          toolCallId: toolCallId,
          toolName: 'shell_execute',
          runId: 'run-bg-approve-r2',
          generation: 3,
          status: BackgroundToolTaskStatus.awaitingUser,
          movedAt: now,
          createdAt: now,
          updatedAt: now,
        ),
      );

      final bgRegistry = ToolBackgroundRegistry(
        repository: repo.backgroundTasks,
      );
      getIt.registerSingleton<ToolBackgroundRegistry>(bgRegistry);

      final spawned = Completer<Process>();
      final releaseTool = Completer<void>();
      var executions = 0;
      final liveRegistry = ToolsRegistry()
        ..registerTool(
          _BgShellTestTool(
            onRun: (context) async {
              executions++;
              final proc = await Process.start('sh', ['-c', 'sleep 60']);
              final tree = ProcessTreeController.attach(
                proc,
                usesProcessGroup: false,
              );
              context!.onExecutionProgress?.call({
                'process': tree.fingerprint.toJson(),
              });
              context.cancellationScope?.register(
                'shell_execute:$toolCallId',
                () async {
                  await tree.terminate(
                    gracePeriod: const Duration(milliseconds: 100),
                  );
                },
              );
              if (!spawned.isCompleted) spawned.complete(proc);
              await releaseTool.future;
              await proc.exitCode;
              return ToolExecutionResult.text('unexpected completion');
            },
          ),
        );
      final toolCoordinator = ToolExecutionCoordinator(
        sessionId: sessionId,
        registry: liveRegistry,
        sessionManager: mockSessionManager,
        pluginManager: PluginManager(),
        checkpointCoordinator: ContinuationCheckpointCoordinator(
          sessionId: sessionId,
        ),
      );

      when(
        mockSessionManager.getSuspendedCheckpointByRequestId(requestId),
      ).thenAnswer(
        (_) => sessionDb.getSuspendedCheckpointByRequestId(requestId),
      );
      when(
        mockSessionManager.updateSuspendedCheckpointStatus(
          requestId: requestId,
          status: anyNamed('status'),
        ),
      ).thenAnswer((invocation) {
        sessionDb.updateSuspendedCheckpointStatus(
          requestId: requestId,
          status: invocation.namedArguments[#status] as String,
        );
      });
      when(
        mockSessionManager.listSuspendedCheckpoints(),
      ).thenAnswer((_) => sessionDb.listSuspendedCheckpoints());
      when(
        mockSessionManager.deleteSuspendedCheckpointByRequestId(requestId),
      ).thenAnswer((_) {
        sessionDb.deleteSuspendedCheckpointByRequestId(requestId);
      });
      when(mockAgentRunner.registry).thenReturn(liveRegistry);
      when(
        mockAgentRunner.beginAuthoritativeRun(
          'run-bg-approve-r2',
          generation: 3,
        ),
      ).thenReturn(null);
      when(
        mockAgentRunner.endAuthoritativeRun('run-bg-approve-r2'),
      ).thenReturn(null);
      when(
        mockAgentRunner.resumeAfterToolCall(
          toolCallId: toolCallId,
          toolName: 'shell_execute',
          arguments: checkpoint.toolArguments,
          runtimeSystemPrompt: anyNamed('runtimeSystemPrompt'),
          forcedOutput: null,
          forcedIsError: false,
          forcedErrorCode: null,
          onToolEvent: anyNamed('onToolEvent'),
          onThoughtDelta: anyNamed('onThoughtDelta'),
          onReasoningDelta: anyNamed('onReasoningDelta'),
        ),
      ).thenAnswer((_) async* {
        await toolCoordinator.executeSingleToolCall(
          ToolCall(
            id: toolCallId,
            name: 'shell_execute',
            arguments: checkpoint.toolArguments,
          ),
          callbacks: _NoopToolCallbacks(),
          adoptClaimedBackgroundTask: true,
        );
        yield 'done';
      });

      final checkpointStore = SuspendedCheckpointStore(
        sessionManager: mockSessionManager,
      );
      getIt.registerSingleton<SuspendedCheckpointStore>(checkpointStore);
      final service = SuspendedResumeService(
        checkpointStore: checkpointStore,
        sessionManager: mockSessionManager,
        runtimeCatalog: runtimeCatalog,
        runtimeContextBuilder: const RuntimeContextBuilder(
          skillRegistry: SkillRegistry(),
        ),
        workspaceRuntimeService: workspaceRuntimeService,
        permissionManager: getIt<PermissionManager>(),
        persistedState: repo,
      );

      final resumeFuture = service.resumeBackgroundDecision(
        requestId: requestId,
        decision: const {'allowed': true},
        emitResponse: (_) async {},
      );

      Process? child;
      try {
        child = await spawned.future.timeout(const Duration(seconds: 5));
        final liveRecord = repo.backgroundTasks.findTask(taskId)!;
        expect(executions, 1);
        expect(liveRecord.status, BackgroundToolTaskStatus.running);
        expect(liveRecord.processFingerprint, isNotNull);
        expect(liveRecord.processFingerprint!['pid'], child.pid);
        expect(bgRegistry.task(taskId), isNotNull);
        expect(
          sessionDb.getSuspendedCheckpointByRequestId(requestId)?.status,
          'executing_tool',
        );
        expect(
          repo.backgroundTasks.findTasksForSession(sessionId),
          hasLength(1),
        );

        // Simulate a second daemon restart while the command is still running:
        // a fresh empty registry + reconciler + startup recovery.
        final appender = _RecordingHistoryAppender();
        final delivery = BackgroundResultDeliveryService(
          repository: () => repo.backgroundTasks,
          serializeOperation: _runNow,
          runnerFor: (_) => appender,
          activeRunnerFor: (_) => null,
          isSessionBusy: (_) => false,
          isCompacting: (_) => false,
          hasQueued: (_) => false,
          drainQueue: (_) {},
          startWake: (_, _, _) async {},
          retryAfterCompaction: (_, _) {},
        );
        final reconciler = BackgroundTaskRestartReconciler(
          repository: () => repo.backgroundTasks,
          delivery: delivery,
          activeWorkItemFor: repo.findActiveWorkItem,
          listSuspendedCheckpoints: checkpointStore.listRecoverable,
          historyFor: (_) => appender.rows,
          startWake: (_, _, _) async {},
          isSessionBusy: (_) => false,
          hasQueuedEvents: (_) => false,
        );
        getIt.registerSingleton<BackgroundTaskRestartReconciler>(reconciler);

        var replayed = 0;
        final recovery = SessionStartupRecoveryCoordinator(
          getPersistedState: () => repo,
          queueCoordinator: SessionQueueCoordinator(
            getPersistedState: () => repo,
            defaultModelForProvider: (_) => 'gpt-4o',
          ),
          suspendedEvents: {},
          busySessions: {},
          resumePersistedSuspendedDecision:
              ({required checkpoint, required emitResponse}) async {
                replayed++;
                return false;
              },
          emitResponse: (_) {},
          canDrainQueue: (_) => true,
          logger: Logger('test'),
          runRestoredTurnCallback:
              ({
                required event,
                required turnRequest,
                required agentRunner,
                required isResume,
              }) async {},
          resumeRestoredSuspendedCallback: (_) async {},
        );
        await recovery.restorePersistedState();
        await reconciler.deliverSettled();
        await pumpEventQueue();

        // Real process tree must be gone.
        final probe = await Process.run('kill', ['-0', '${child.pid}']);
        expect(probe.exitCode, isNot(0));
        expect(appender.rows, hasLength(1));
        expect(
          appender.rows.single.metadata?['message_id'],
          'background:$taskId',
        );
        expect(appender.rows.single.content, contains('interrupted'));
        expect(
          appender.rows.single.content,
          contains(
            'The restart check did not detect a running process after cleanup.',
          ),
        );
        expect(replayed, 0);
        expect(executions, 1);
      } finally {
        if (child != null) {
          child.kill(ProcessSignal.sigkill);
        }
        if (!releaseTool.isCompleted) releaseTool.complete();
        await resumeFuture.timeout(const Duration(seconds: 5));
      }
    }, skip: Platform.isWindows);

    test('crash after decision_ready reclaims background decision once and '
        'settles from history when a real result already exists', () async {
      final now = DateTime.now().toUtc();
      const sessionId = 'session-bg-reclaim-r2';
      const callReclaim = 'call-bg-reclaim';
      const reqReclaim = 'req-bg-reclaim';
      const taskReclaim = 'task-bg-reclaim';
      const callSettled = 'call-bg-settled';
      const reqSettled = 'req-bg-settled';
      const taskSettled = 'task-bg-settled';

      stateDb.db.execute(
        "INSERT INTO sessions (session_id, model, created_at, updated_at) "
        "VALUES ('$sessionId', 'gpt-4o', ?, ?)",
        [now.toIso8601String(), now.toIso8601String()],
      );
      final sessionDb = SessionDB.fromState(stateDb);
      final cpReclaim = SuspendedCheckpoint(
        checkpointId: 'cp-bg-reclaim',
        sessionId: sessionId,
        requestId: reqReclaim,
        toolCallId: callReclaim,
        toolName: 'system_ask_user',
        status: 'decision_ready',
        toolArguments: const {'questions': []},
        permissionPayload: const {'questions': []},
        resolvedDecision: const {'answer': 'saved answer'},
        createdAt: now,
        updatedAt: now,
      );
      final cpSettled = SuspendedCheckpoint(
        checkpointId: 'cp-bg-settled',
        sessionId: sessionId,
        requestId: reqSettled,
        toolCallId: callSettled,
        toolName: 'system_ask_user',
        status: 'decision_ready',
        toolArguments: const {'questions': []},
        permissionPayload: const {'questions': []},
        resolvedDecision: const {'answer': 'old answer'},
        createdAt: now,
        updatedAt: now,
      );
      sessionDb.saveSuspendedCheckpoint(cpReclaim);
      sessionDb.saveSuspendedCheckpoint(cpSettled);
      repo.backgroundTasks.insertTask(
        BackgroundToolTaskRecord(
          taskId: taskReclaim,
          sessionId: sessionId,
          toolCallId: callReclaim,
          toolName: 'system_ask_user',
          runId: 'run-bg-reclaim',
          generation: 1,
          status: BackgroundToolTaskStatus.awaitingUser,
          movedAt: now,
          createdAt: now,
          updatedAt: now,
        ),
      );
      repo.backgroundTasks.insertTask(
        BackgroundToolTaskRecord(
          taskId: taskSettled,
          sessionId: sessionId,
          toolCallId: callSettled,
          toolName: 'system_ask_user',
          runId: 'run-bg-settled',
          generation: 1,
          status: BackgroundToolTaskStatus.awaitingUser,
          movedAt: now,
          createdAt: now,
          updatedAt: now,
        ),
      );

      when(
        mockSessionManager.getSuspendedCheckpointByRequestId(reqReclaim),
      ).thenAnswer(
        (_) => sessionDb.getSuspendedCheckpointByRequestId(reqReclaim),
      );
      when(
        mockSessionManager.getSuspendedCheckpointByRequestId(reqSettled),
      ).thenAnswer(
        (_) => sessionDb.getSuspendedCheckpointByRequestId(reqSettled),
      );
      when(
        mockSessionManager.listSuspendedCheckpoints(),
      ).thenAnswer((_) => sessionDb.listSuspendedCheckpoints());
      when(
        mockSessionManager.deleteSuspendedCheckpointByRequestId(reqReclaim),
      ).thenAnswer((_) {
        sessionDb.deleteSuspendedCheckpointByRequestId(reqReclaim);
      });
      when(
        mockAgentRunner.beginAuthoritativeRun('run-bg-reclaim', generation: 1),
      ).thenReturn(null);
      when(
        mockAgentRunner.endAuthoritativeRun('run-bg-reclaim'),
      ).thenReturn(null);

      var reclaimedCalls = 0;
      var settledCalls = 0;
      when(
        mockAgentRunner.resumeAfterToolCall(
          toolCallId: callReclaim,
          toolName: 'system_ask_user',
          arguments: cpReclaim.toolArguments,
          runtimeSystemPrompt: anyNamed('runtimeSystemPrompt'),
          forcedOutput: '[{"question":"","answer":"saved answer"}]',
          forcedIsError: false,
          forcedErrorCode: null,
          onToolEvent: anyNamed('onToolEvent'),
          onThoughtDelta: anyNamed('onThoughtDelta'),
          onReasoningDelta: anyNamed('onReasoningDelta'),
        ),
      ).thenAnswer((_) async* {
        reclaimedCalls++;
        yield 'reclaimed ok';
      });

      final checkpointStore = SuspendedCheckpointStore(
        sessionManager: mockSessionManager,
      );
      getIt.registerSingleton<SuspendedCheckpointStore>(checkpointStore);
      final service = SuspendedResumeService(
        checkpointStore: checkpointStore,
        sessionManager: mockSessionManager,
        runtimeCatalog: runtimeCatalog,
        runtimeContextBuilder: const RuntimeContextBuilder(
          skillRegistry: SkillRegistry(),
        ),
        workspaceRuntimeService: workspaceRuntimeService,
        permissionManager: getIt<PermissionManager>(),
        persistedState: repo,
      );
      final appender = _RecordingHistoryAppender();
      final delivery = BackgroundResultDeliveryService(
        repository: () => repo.backgroundTasks,
        serializeOperation: _runNow,
        runnerFor: (_) => appender,
        activeRunnerFor: (_) => null,
        isSessionBusy: (_) => false,
        isCompacting: (_) => false,
        hasQueued: (_) => false,
        drainQueue: (_) {},
        startWake: (_, _, _) async {},
        retryAfterCompaction: (_, _) {},
      );
      final reconciler = BackgroundTaskRestartReconciler(
        repository: () => repo.backgroundTasks,
        delivery: delivery,
        activeWorkItemFor: repo.findActiveWorkItem,
        listSuspendedCheckpoints: checkpointStore.listRecoverable,
        historyFor: (_) => [
          Message(
            role: MessageRole.tool,
            toolCallId: callSettled,
            content: 'real committed result',
          ),
        ],
        startWake: (_, _, _) async {},
        isSessionBusy: (_) => false,
        hasQueuedEvents: (_) => false,
      );
      getIt.registerSingleton<BackgroundTaskRestartReconciler>(reconciler);

      final answers = BackgroundCardAnswerCoordinator(
        repository: () => repo.backgroundTasks,
      );
      final recovery = SessionStartupRecoveryCoordinator(
        getPersistedState: () => repo,
        queueCoordinator: SessionQueueCoordinator(
          getPersistedState: () => repo,
          defaultModelForProvider: (_) => 'gpt-4o',
        ),
        suspendedEvents: {},
        busySessions: {},
        resumePersistedSuspendedDecision: null,
        resumePersistedBackgroundDecision:
            ({required checkpoint, required emitResponse}) async {
              if (checkpoint.toolCallId == callSettled) settledCalls++;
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
        emitResponse: (_) {},
        canDrainQueue: (_) => true,
        logger: Logger('test'),
        runRestoredTurnCallback:
            ({
              required event,
              required turnRequest,
              required agentRunner,
              required isResume,
            }) async {},
        resumeRestoredSuspendedCallback: (_) async {},
      );

      await recovery.restorePersistedState();
      await pumpEventQueue();
      // A second startup recovery does not reclaim again.
      await recovery.restorePersistedState();
      await pumpEventQueue();

      expect(reclaimedCalls, 1);
      expect(settledCalls, 0);
      expect(repo.backgroundTasks.findTask(taskReclaim), isNull);
      expect(repo.backgroundTasks.findTask(taskSettled), isNull);
      expect(sessionDb.getSuspendedCheckpointByRequestId(reqReclaim), isNull);
      expect(appender.rows, isEmpty);
    });

    test(
      'a background-owned resume ends its task row on the real result',
      () async {
        final now = DateTime.now().toUtc();
        const sessionId = 'session-bg-terminal';
        stateDb.db.execute(
          "INSERT INTO sessions (session_id, model, created_at, updated_at) "
          "VALUES ('$sessionId', 'gpt-4o', ?, ?)",
          [now.toIso8601String(), now.toIso8601String()],
        );
        final sessionDb = SessionDB.fromState(stateDb);
        final bgRegistry = ToolBackgroundRegistry(
          repository: repo.backgroundTasks,
        );
        when(
          mockSessionManager.updateSuspendedCheckpointStatus(
            requestId: anyNamed('requestId'),
            status: anyNamed('status'),
          ),
        ).thenAnswer((invocation) {
          sessionDb.updateSuspendedCheckpointStatus(
            requestId: invocation.namedArguments[#requestId] as String,
            status: invocation.namedArguments[#status] as String,
          );
        });
        final service = SuspendedResumeService(
          checkpointStore: SuspendedCheckpointStore(
            sessionManager: mockSessionManager,
          ),
          sessionManager: mockSessionManager,
          runtimeCatalog: runtimeCatalog,
          runtimeContextBuilder: const RuntimeContextBuilder(
            skillRegistry: SkillRegistry(),
          ),
          workspaceRuntimeService: workspaceRuntimeService,
          permissionManager: getIt<PermissionManager>(),
          persistedState: repo,
          backgroundTasks: bgRegistry,
        );

        // Every answer kind a moved card can send: the real result event must
        // carry the task's terminal state, and an allowed command reports the
        // state of its own end.
        final cases =
            <
              ({
                String name,
                String toolName,
                Map<String, dynamic> decision,
                bool isError,
                String? errorCode,
                String expected,
                RunCancellationReason? reason,
              })
            >[
              (
                name: 'question',
                toolName: 'system_ask_user',
                decision: const {'answer': 'README.md'},
                isError: false,
                errorCode: null,
                expected: 'done',
                reason: null,
              ),
              (
                name: 'secret-skip',
                toolName: SecretToolNames.request,
                decision: const {
                  'allowed': false,
                  SecretAcquisition.outcomeKey: 'skipped',
                },
                isError: false,
                errorCode: null,
                expected: 'done',
                reason: null,
              ),
              (
                name: 'allow',
                toolName: 'shell_execute',
                decision: const {'allowed': true},
                isError: false,
                errorCode: null,
                expected: 'done',
                reason: null,
              ),
              (
                name: 'allow-timeout',
                toolName: 'shell_execute',
                decision: const {'allowed': true},
                isError: true,
                errorCode: 'timed_out',
                expected: 'timedOut',
                reason: RunCancellationReason.timeout,
              ),
              (
                name: 'deny',
                toolName: 'shell_execute',
                decision: const {'allowed': false},
                isError: true,
                errorCode: 'permission_denied',
                expected: 'error',
                reason: null,
              ),
            ];

        for (final answer in cases) {
          final requestId = 'req-${answer.name}';
          final toolCallId = 'call-${answer.name}';
          final taskId = 'task-${answer.name}';
          final runId = 'run-${answer.name}';
          final checkpoint = SuspendedCheckpoint(
            checkpointId: 'cp-${answer.name}',
            sessionId: sessionId,
            requestId: requestId,
            toolCallId: toolCallId,
            toolName: answer.toolName,
            status: 'awaiting_permission',
            toolArguments: const {'command': 'true'},
            permissionPayload: const {'command': 'true'},
            createdAt: now,
            updatedAt: now,
          );
          sessionDb.saveSuspendedCheckpoint(checkpoint);
          repo.backgroundTasks.insertTask(
            BackgroundToolTaskRecord(
              taskId: taskId,
              sessionId: sessionId,
              toolCallId: toolCallId,
              toolName: answer.toolName,
              runId: runId,
              generation: 1,
              status: BackgroundToolTaskStatus.awaitingUser,
              movedAt: now,
              createdAt: now,
              updatedAt: now,
            ),
          );
          when(
            mockSessionManager.getSuspendedCheckpointByRequestId(requestId),
          ).thenAnswer(
            (_) => sessionDb.getSuspendedCheckpointByRequestId(requestId),
          );
          when(
            mockSessionManager.deleteSuspendedCheckpointByRequestId(requestId),
          ).thenAnswer((_) {
            sessionDb.deleteSuspendedCheckpointByRequestId(requestId);
          });
          when(
            mockAgentRunner.beginAuthoritativeRun(runId, generation: 1),
          ).thenReturn(null);
          when(mockAgentRunner.endAuthoritativeRun(runId)).thenReturn(null);
          when(
            mockAgentRunner.resumeAfterToolCall(
              toolCallId: toolCallId,
              toolName: answer.toolName,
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
            final onToolEvent =
                invocation.namedArguments[#onToolEvent] as ToolEventCallback?;
            if (answer.reason != null) {
              bgRegistry
                  .taskForToolCall(sessionId, toolCallId)!
                  .cancellationScope
                  .invalidate(reason: answer.reason!);
            }
            await onToolEvent?.call(
              toolName: answer.toolName,
              output: 'real result of ${answer.name}',
              isError: answer.isError,
              isStart: false,
              toolRunId: toolCallId,
              errorCode: answer.errorCode,
            );
            yield 'turn after ${answer.name}';
          });

          final responses = <GatewayResponse>[];
          final resumed = await service.resumeBackgroundDecision(
            requestId: requestId,
            decision: answer.decision,
            emitResponse: (response) async => responses.add(response),
          );

          expect(resumed, isTrue, reason: answer.name);
          final toolResult = responses
              .where((response) => response.isToolResult)
              .single;
          final background = toolResult.message.metadata?['background'] as Map?;
          expect(background?['task_id'], taskId, reason: answer.name);
          expect(background?['state'], answer.expected, reason: answer.name);
        }
      },
    );

    test('a claimed call cancelled while it runs ends once with its cancelled '
        'state instead of its late output', () async {
      final now = DateTime.now().toUtc();
      const sessionId = 'session-bg-stop-r2';
      const toolCallId = 'call-bg-stop-r2';
      const requestId = 'req-bg-stop-r2';
      const taskId = 'task-bg-stop-r2';
      const runId = 'run-bg-stop-r2';

      stateDb.db.execute(
        "INSERT INTO sessions (session_id, model, created_at, updated_at) "
        "VALUES ('$sessionId', 'gpt-4o', ?, ?)",
        [now.toIso8601String(), now.toIso8601String()],
      );
      final sessionDb = SessionDB.fromState(stateDb);
      final checkpoint = SuspendedCheckpoint(
        checkpointId: 'cp-bg-stop-r2',
        sessionId: sessionId,
        requestId: requestId,
        toolCallId: toolCallId,
        toolName: 'shell_execute',
        status: 'awaiting_permission',
        toolArguments: const {'command': 'sleep 60'},
        permissionPayload: const {'command': 'sleep 60'},
        createdAt: now,
        updatedAt: now,
      );
      sessionDb.saveSuspendedCheckpoint(checkpoint);
      repo.backgroundTasks.insertTask(
        BackgroundToolTaskRecord(
          taskId: taskId,
          sessionId: sessionId,
          toolCallId: toolCallId,
          toolName: 'shell_execute',
          runId: runId,
          generation: 3,
          status: BackgroundToolTaskStatus.awaitingUser,
          movedAt: now,
          createdAt: now,
          updatedAt: now,
        ),
      );
      final bgRegistry = ToolBackgroundRegistry(
        repository: repo.backgroundTasks,
      );
      getIt.registerSingleton<ToolBackgroundRegistry>(bgRegistry);

      final spawned = Completer<Process>();
      final cleanupRan = Completer<void>();
      final releaseTool = Completer<void>();
      final liveRegistry = ToolsRegistry()
        ..registerTool(
          _BgShellTestTool(
            onRun: (context) async {
              final proc = await Process.start('sh', ['-c', 'sleep 60']);
              final tree = ProcessTreeController.attach(
                proc,
                usesProcessGroup: false,
              );
              context!.cancellationScope?.register(
                'shell_execute:$toolCallId',
                () async {
                  await tree.terminate(
                    gracePeriod: const Duration(milliseconds: 100),
                  );
                  if (!cleanupRan.isCompleted) cleanupRan.complete();
                },
              );
              if (!spawned.isCompleted) spawned.complete(proc);
              // A tool that ignores the cancellation until it returns: its
              // late output must never be published as the call's outcome.
              await releaseTool.future;
              return ToolExecutionResult.text('late stale output');
            },
          ),
        );
      final toolCoordinator = ToolExecutionCoordinator(
        sessionId: sessionId,
        registry: liveRegistry,
        sessionManager: mockSessionManager,
        pluginManager: PluginManager(),
        checkpointCoordinator: ContinuationCheckpointCoordinator(
          sessionId: sessionId,
        ),
      );

      when(
        mockSessionManager.getSuspendedCheckpointByRequestId(requestId),
      ).thenAnswer(
        (_) => sessionDb.getSuspendedCheckpointByRequestId(requestId),
      );
      when(
        mockSessionManager.updateSuspendedCheckpointStatus(
          requestId: requestId,
          status: anyNamed('status'),
        ),
      ).thenAnswer((invocation) {
        sessionDb.updateSuspendedCheckpointStatus(
          requestId: requestId,
          status: invocation.namedArguments[#status] as String,
        );
      });
      when(
        mockSessionManager.listSuspendedCheckpoints(),
      ).thenAnswer((_) => sessionDb.listSuspendedCheckpoints());
      when(
        mockSessionManager.deleteSuspendedCheckpointByRequestId(requestId),
      ).thenAnswer((_) {
        sessionDb.deleteSuspendedCheckpointByRequestId(requestId);
      });
      when(mockAgentRunner.registry).thenReturn(liveRegistry);
      when(
        mockAgentRunner.beginAuthoritativeRun(runId, generation: 3),
      ).thenReturn(null);
      when(mockAgentRunner.endAuthoritativeRun(runId)).thenReturn(null);
      when(
        mockAgentRunner.resumeAfterToolCall(
          toolCallId: toolCallId,
          toolName: 'shell_execute',
          arguments: checkpoint.toolArguments,
          runtimeSystemPrompt: anyNamed('runtimeSystemPrompt'),
          forcedOutput: null,
          forcedIsError: false,
          forcedErrorCode: null,
          onToolEvent: anyNamed('onToolEvent'),
          onThoughtDelta: anyNamed('onThoughtDelta'),
          onReasoningDelta: anyNamed('onReasoningDelta'),
        ),
      ).thenAnswer((invocation) async* {
        await toolCoordinator.executeSingleToolCall(
          ToolCall(
            id: toolCallId,
            name: 'shell_execute',
            arguments: checkpoint.toolArguments,
          ),
          callbacks: _NoopToolCallbacks(),
          onToolEvent:
              invocation.namedArguments[#onToolEvent] as ToolEventCallback?,
          adoptClaimedBackgroundTask: true,
        );
        yield 'done';
      });

      final checkpointStore = SuspendedCheckpointStore(
        sessionManager: mockSessionManager,
      );
      getIt.registerSingleton<SuspendedCheckpointStore>(checkpointStore);
      final service = SuspendedResumeService(
        checkpointStore: checkpointStore,
        sessionManager: mockSessionManager,
        runtimeCatalog: runtimeCatalog,
        runtimeContextBuilder: const RuntimeContextBuilder(
          skillRegistry: SkillRegistry(),
        ),
        workspaceRuntimeService: workspaceRuntimeService,
        permissionManager: getIt<PermissionManager>(),
        persistedState: repo,
      );

      final responses = <GatewayResponse>[];
      final resumeFuture = service.resumeBackgroundDecision(
        requestId: requestId,
        decision: const {'allowed': true},
        emitResponse: (response) async => responses.add(response),
      );

      Process? child;
      try {
        child = await spawned.future.timeout(const Duration(seconds: 5));
        final cancelFuture = bgRegistry.cancelToolCall(sessionId, toolCallId);
        await cleanupRan.future.timeout(const Duration(seconds: 5));
        releaseTool.complete();
        await resumeFuture.timeout(const Duration(seconds: 5));
        await cancelFuture.timeout(const Duration(seconds: 5));

        final toolResult = responses
            .where((response) => response.isToolResult)
            .single;
        final background = toolResult.message.metadata?['background'] as Map?;
        expect(background?['state'], 'cancelled');
        expect(background?['task_id'], taskId);
        expect(toolResult.isToolError, isTrue);
        expect(
          toolResult.message.content,
          isNot(contains('late stale output')),
        );
      } finally {
        if (child != null) child.kill(ProcessSignal.sigkill);
        if (!releaseTool.isCompleted) releaseTool.complete();
        await resumeFuture.timeout(const Duration(seconds: 5));
      }
    }, skip: Platform.isWindows);

    test(
      'list Cancel loses to a restored answer before its result commits',
      () async {
        final now = DateTime.now().toUtc();
        const sessionId = 'session-bg-answer-cancel-r4';
        stateDb.db.execute(
          "INSERT INTO sessions (session_id, model, created_at, updated_at) "
          "VALUES ('$sessionId', 'gpt-4o', ?, ?)",
          [now.toIso8601String(), now.toIso8601String()],
        );
        final sessionDb = SessionDB.fromState(stateDb);
        final bgRegistry = ToolBackgroundRegistry(
          repository: repo.backgroundTasks,
        );
        getIt.registerSingleton<ToolBackgroundRegistry>(bgRegistry);
        addTearDown(() {
          if (getIt.isRegistered<ToolBackgroundRegistry>() &&
              identical(getIt<ToolBackgroundRegistry>(), bgRegistry)) {
            getIt.unregister<ToolBackgroundRegistry>();
          }
        });
        final service = SuspendedResumeService(
          checkpointStore: SuspendedCheckpointStore(
            sessionManager: mockSessionManager,
          ),
          sessionManager: mockSessionManager,
          runtimeCatalog: runtimeCatalog,
          runtimeContextBuilder: const RuntimeContextBuilder(
            skillRegistry: SkillRegistry(),
          ),
          workspaceRuntimeService: workspaceRuntimeService,
          permissionManager: getIt<PermissionManager>(),
          persistedState: repo,
          backgroundTasks: bgRegistry,
        );
        final cases =
            <
              ({
                String name,
                String toolName,
                Map<String, dynamic> decision,
                bool isError,
                String? errorCode,
                String expectedState,
              })
            >[
              (
                name: 'question',
                toolName: 'system_ask_user',
                decision: const {'answer': 'README.md'},
                isError: false,
                errorCode: null,
                expectedState: 'done',
              ),
              (
                name: 'secret-skip',
                toolName: SecretToolNames.request,
                decision: const {
                  'allowed': false,
                  SecretAcquisition.outcomeKey: 'skipped',
                },
                isError: false,
                errorCode: null,
                expectedState: 'done',
              ),
              (
                name: 'secret-submit',
                toolName: SecretToolNames.request,
                decision: const {
                  'allowed': true,
                  SecretAcquisition.outcomeKey: 'stored',
                },
                isError: false,
                errorCode: null,
                expectedState: 'done',
              ),
              (
                name: 'deny',
                toolName: 'shell_execute',
                decision: const {'allowed': false},
                isError: true,
                errorCode: 'permission_denied',
                expectedState: 'error',
              ),
            ];

        for (final answer in cases) {
          final requestId = 'req-answer-cancel-${answer.name}';
          final toolCallId = 'call-answer-cancel-${answer.name}';
          final taskId = 'task-answer-cancel-${answer.name}';
          final runId = 'run-answer-cancel-${answer.name}';
          final checkpoint = SuspendedCheckpoint(
            checkpointId: 'cp-answer-cancel-${answer.name}',
            sessionId: sessionId,
            requestId: requestId,
            toolCallId: toolCallId,
            toolName: answer.toolName,
            status: 'awaiting_permission',
            toolArguments: const {'command': 'true'},
            permissionPayload: const {'command': 'true'},
            createdAt: now,
            updatedAt: now,
          );
          sessionDb.saveSuspendedCheckpoint(checkpoint);
          repo.backgroundTasks.insertTask(
            BackgroundToolTaskRecord(
              taskId: taskId,
              sessionId: sessionId,
              toolCallId: toolCallId,
              toolName: answer.toolName,
              runId: runId,
              generation: 1,
              status: BackgroundToolTaskStatus.awaitingUser,
              movedAt: now,
              createdAt: now,
              updatedAt: now,
            ),
          );
          when(
            mockSessionManager.getSuspendedCheckpointByRequestId(requestId),
          ).thenAnswer(
            (_) => sessionDb.getSuspendedCheckpointByRequestId(requestId),
          );
          when(
            mockSessionManager.deleteSuspendedCheckpointByRequestId(requestId),
          ).thenAnswer((_) {
            sessionDb.deleteSuspendedCheckpointByRequestId(requestId);
          });
          when(
            mockSessionManager.updateSuspendedCheckpointStatus(
              requestId: requestId,
              status: anyNamed('status'),
            ),
          ).thenAnswer((invocation) {
            sessionDb.updateSuspendedCheckpointStatus(
              requestId: invocation.namedArguments[#requestId] as String,
              status: invocation.namedArguments[#status] as String,
            );
          });
          when(
            mockAgentRunner.beginAuthoritativeRun(runId, generation: 1),
          ).thenReturn(null);
          when(mockAgentRunner.endAuthoritativeRun(runId)).thenReturn(null);
          when(
            mockAgentRunner.resumeAfterToolCall(
              toolCallId: toolCallId,
              toolName: answer.toolName,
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
            final onToolEvent =
                invocation.namedArguments[#onToolEvent] as ToolEventCallback?;
            await onToolEvent?.call(
              toolName: answer.toolName,
              output: 'restored result of ${answer.name}',
              isError: answer.isError,
              isStart: false,
              toolRunId: toolCallId,
              errorCode: answer.errorCode,
            );
            yield 'turn after ${answer.name}';
          });

          final resultSeen = Completer<void>();
          final release = Completer<void>();
          final responses = <GatewayResponse>[];
          final resumed = service.resumeBackgroundDecision(
            requestId: requestId,
            decision: answer.decision,
            emitResponse: (response) async {
              responses.add(response);
              if (response.isToolResult && !resultSeen.isCompleted) {
                resultSeen.complete();
                await release.future;
              }
            },
          );

          await resultSeen.future.timeout(const Duration(seconds: 5));
          expect(
            bgRegistry.taskForToolCall(sessionId, toolCallId),
            isNotNull,
            reason: '${answer.name}: the answer attached its task',
          );

          final cancelFuture = bgRegistry.cancelToolCall(sessionId, toolCallId);
          await Future<void>.delayed(Duration.zero);
          release.complete();

          expect(
            await cancelFuture.timeout(const Duration(seconds: 5)),
            isFalse,
            reason: '${answer.name}: the claimed answer wins over Cancel',
          );
          expect(await resumed.timeout(const Duration(seconds: 5)), isTrue);

          final toolResults = responses
              .where((response) => response.isToolResult)
              .toList();
          expect(toolResults, hasLength(1), reason: answer.name);
          final toolResult = toolResults.single;
          expect(toolResult.isToolError, answer.isError, reason: answer.name);
          final background = toolResult.message.metadata?['background'] as Map?;
          expect(background?['task_id'], taskId, reason: answer.name);
          expect(
            background?['state'],
            answer.expectedState,
            reason: answer.name,
          );
        }
      },
    );

    test('a claimed call re-arms its reserved timeout after restart and ends '
        'timed out once', () async {
      final now = DateTime.now().toUtc();
      const sessionId = 'session-bg-timeout-r2';
      const toolCallId = 'call-bg-timeout-r2';
      const requestId = 'req-bg-timeout-r2';
      const taskId = 'task-bg-timeout-r2';
      const runId = 'run-bg-timeout-r2';

      stateDb.db.execute(
        "INSERT INTO sessions (session_id, model, created_at, updated_at) "
        "VALUES ('$sessionId', 'gpt-4o', ?, ?)",
        [now.toIso8601String(), now.toIso8601String()],
      );
      final sessionDb = SessionDB.fromState(stateDb);
      final checkpoint = SuspendedCheckpoint(
        checkpointId: 'cp-bg-timeout-r2',
        sessionId: sessionId,
        requestId: requestId,
        toolCallId: toolCallId,
        toolName: 'shell_execute',
        status: 'awaiting_permission',
        toolArguments: const {'command': 'sleep 60', 'timeout_ms': 400},
        permissionPayload: const {'command': 'sleep 60'},
        createdAt: now,
        updatedAt: now,
      );
      sessionDb.saveSuspendedCheckpoint(checkpoint);
      repo.backgroundTasks.insertTask(
        BackgroundToolTaskRecord(
          taskId: taskId,
          sessionId: sessionId,
          toolCallId: toolCallId,
          toolName: 'shell_execute',
          runId: runId,
          generation: 3,
          status: BackgroundToolTaskStatus.awaitingUser,
          movedAt: now,
          createdAt: now,
          updatedAt: now,
        ),
      );
      final bgRegistry = ToolBackgroundRegistry(
        repository: repo.backgroundTasks,
      );
      getIt.registerSingleton<ToolBackgroundRegistry>(bgRegistry);

      final spawned = Completer<Process>();
      final cleanupRan = Completer<void>();
      final releaseTool = Completer<void>();
      final liveRegistry = ToolsRegistry()
        ..registerTool(
          _BgShellTestTool(
            onRun: (context) async {
              final proc = await Process.start('sh', ['-c', 'sleep 60']);
              final tree = ProcessTreeController.attach(
                proc,
                usesProcessGroup: false,
              );
              context!.cancellationScope?.register(
                'shell_execute:$toolCallId',
                () async {
                  await tree.terminate(
                    gracePeriod: const Duration(milliseconds: 100),
                  );
                  if (!cleanupRan.isCompleted) cleanupRan.complete();
                },
              );
              if (!spawned.isCompleted) spawned.complete(proc);
              await releaseTool.future;
              return ToolExecutionResult.text('late stale output');
            },
          ),
        );
      final toolCoordinator = ToolExecutionCoordinator(
        sessionId: sessionId,
        registry: liveRegistry,
        sessionManager: mockSessionManager,
        pluginManager: PluginManager(),
        checkpointCoordinator: ContinuationCheckpointCoordinator(
          sessionId: sessionId,
        ),
      );

      when(
        mockSessionManager.getSuspendedCheckpointByRequestId(requestId),
      ).thenAnswer(
        (_) => sessionDb.getSuspendedCheckpointByRequestId(requestId),
      );
      when(
        mockSessionManager.updateSuspendedCheckpointStatus(
          requestId: requestId,
          status: anyNamed('status'),
        ),
      ).thenAnswer((invocation) {
        sessionDb.updateSuspendedCheckpointStatus(
          requestId: requestId,
          status: invocation.namedArguments[#status] as String,
        );
      });
      when(
        mockSessionManager.listSuspendedCheckpoints(),
      ).thenAnswer((_) => sessionDb.listSuspendedCheckpoints());
      when(
        mockSessionManager.deleteSuspendedCheckpointByRequestId(requestId),
      ).thenAnswer((_) {
        sessionDb.deleteSuspendedCheckpointByRequestId(requestId);
      });
      when(mockAgentRunner.registry).thenReturn(liveRegistry);
      when(
        mockAgentRunner.beginAuthoritativeRun(runId, generation: 3),
      ).thenReturn(null);
      when(mockAgentRunner.endAuthoritativeRun(runId)).thenReturn(null);
      when(
        mockAgentRunner.resumeAfterToolCall(
          toolCallId: toolCallId,
          toolName: 'shell_execute',
          arguments: checkpoint.toolArguments,
          runtimeSystemPrompt: anyNamed('runtimeSystemPrompt'),
          forcedOutput: null,
          forcedIsError: false,
          forcedErrorCode: null,
          onToolEvent: anyNamed('onToolEvent'),
          onThoughtDelta: anyNamed('onThoughtDelta'),
          onReasoningDelta: anyNamed('onReasoningDelta'),
        ),
      ).thenAnswer((invocation) async* {
        await toolCoordinator.executeSingleToolCall(
          ToolCall(
            id: toolCallId,
            name: 'shell_execute',
            arguments: checkpoint.toolArguments,
          ),
          callbacks: _NoopToolCallbacks(),
          onToolEvent:
              invocation.namedArguments[#onToolEvent] as ToolEventCallback?,
          adoptClaimedBackgroundTask: true,
        );
        yield 'done';
      });

      final checkpointStore = SuspendedCheckpointStore(
        sessionManager: mockSessionManager,
      );
      getIt.registerSingleton<SuspendedCheckpointStore>(checkpointStore);
      final service = SuspendedResumeService(
        checkpointStore: checkpointStore,
        sessionManager: mockSessionManager,
        runtimeCatalog: runtimeCatalog,
        runtimeContextBuilder: const RuntimeContextBuilder(
          skillRegistry: SkillRegistry(),
        ),
        workspaceRuntimeService: workspaceRuntimeService,
        permissionManager: getIt<PermissionManager>(),
        persistedState: repo,
      );

      final responses = <GatewayResponse>[];
      final resumeFuture = service.resumeBackgroundDecision(
        requestId: requestId,
        decision: const {'allowed': true},
        emitResponse: (response) async => responses.add(response),
      );

      Process? child;
      try {
        child = await spawned.future.timeout(const Duration(seconds: 5));
        // The reserved timeout is the call's budget: it must expire for
        // real after the restart, without any wall-clock deadline row.
        await cleanupRan.future.timeout(const Duration(seconds: 5));
        expect(
          bgRegistry.task(taskId)?.cancellationScope.reason,
          RunCancellationReason.timeout,
        );
        releaseTool.complete();
        await resumeFuture.timeout(const Duration(seconds: 5));

        final toolResult = responses
            .where((response) => response.isToolResult)
            .single;
        final background = toolResult.message.metadata?['background'] as Map?;
        expect(background?['state'], 'timedOut');
        expect(background?['task_id'], taskId);
        expect(
          toolResult.message.content,
          isNot(contains('late stale output')),
        );
      } finally {
        if (child != null) child.kill(ProcessSignal.sigkill);
        if (!releaseTool.isCompleted) releaseTool.complete();
        await resumeFuture.timeout(const Duration(seconds: 5));
      }
    }, skip: Platform.isWindows);

    test('a late throw after the deadline ends the claimed call once with the '
        'authoritative result', () async {
      final now = DateTime.now().toUtc();
      const sessionId = 'session-bg-order-r2';
      const toolCallId = 'call-bg-order-r2';
      const taskId = 'task-bg-order-r2';

      stateDb.db.execute(
        "INSERT INTO sessions (session_id, model, created_at, updated_at) "
        "VALUES ('$sessionId', 'gpt-4o', ?, ?)",
        [now.toIso8601String(), now.toIso8601String()],
      );
      final record = BackgroundToolTaskRecord(
        taskId: taskId,
        sessionId: sessionId,
        toolCallId: toolCallId,
        toolName: 'shell_execute',
        runId: 'run-bg-order-r2',
        generation: 2,
        status: BackgroundToolTaskStatus.running,
        movedAt: now,
        createdAt: now,
        updatedAt: now,
      );
      repo.backgroundTasks.insertTask(record);
      final bgRegistry = ToolBackgroundRegistry(
        repository: repo.backgroundTasks,
      );
      getIt.registerSingleton<ToolBackgroundRegistry>(bgRegistry);
      final task = bgRegistry.attachClaimed(
        record: record,
        arguments: const {'command': 'sleep 60'},
      );
      bgRegistry.armClaimedDeadline(task, const Duration(milliseconds: 300));

      final spawned = Completer<Process>();
      final cleanupRan = Completer<void>();
      final releaseTool = Completer<void>();
      final liveRegistry = ToolsRegistry()
        ..registerTool(
          _BgShellTestTool(
            onRun: (context) async {
              final proc = await Process.start('sh', ['-c', 'sleep 60']);
              final tree = ProcessTreeController.attach(
                proc,
                usesProcessGroup: false,
              );
              context!.cancellationScope?.register(
                'shell_execute:$toolCallId',
                () async {
                  await tree.terminate(
                    gracePeriod: const Duration(milliseconds: 100),
                  );
                  if (!cleanupRan.isCompleted) cleanupRan.complete();
                },
              );
              if (!spawned.isCompleted) spawned.complete(proc);
              await releaseTool.future;
              return ToolExecutionResult.text('late stale output');
            },
          ),
        );
      final toolCoordinator = ToolExecutionCoordinator(
        sessionId: sessionId,
        registry: liveRegistry,
        sessionManager: mockSessionManager,
        pluginManager: PluginManager(),
        checkpointCoordinator: ContinuationCheckpointCoordinator(
          sessionId: sessionId,
        ),
      );
      final callbacks = _RecordingTypedCallbacks();
      final events =
          <
            ({String? output, bool isError, Map<String, dynamic>? background})
          >[];

      Process? child;
      try {
        final execution = toolCoordinator.executeSingleToolCall(
          ToolCall(
            id: toolCallId,
            name: 'shell_execute',
            arguments: const {'command': 'sleep 60'},
          ),
          callbacks: callbacks,
          onToolEvent:
              ({
                required String toolName,
                String? input,
                String? output,
                ViewImageMediaMetadata? media,
                required bool isError,
                required bool isStart,
                String? toolRunId,
                DateTime? startedAt,
                DateTime? terminalAt,
                int? runtimeMs,
                String? errorCode,
                Map<String, dynamic>? background,
                bool? backgroundMove,
                String? displayError,
                bool? executionStarted,
              }) async {
                if (isStart) return;
                callbacks.order.add('event');
                events.add((
                  output: output,
                  isError: isError,
                  background: background,
                ));
              },
          adoptClaimedBackgroundTask: true,
        );
        child = await spawned.future.timeout(const Duration(seconds: 5));
        await cleanupRan.future.timeout(const Duration(seconds: 5));
        releaseTool.completeError(StateError('late stale failure'));
        await execution.timeout(const Duration(seconds: 5));

        expect(callbacks.order, ['append', 'event']);
        final row = callbacks.rows.single;
        final background = row.metadata?['background'] as Map?;
        expect(background?['state'], 'timedOut');
        expect(background?['task_id'], taskId);
        expect(events.single.background?['state'], 'timedOut');
        expect(events.single.isError, isTrue);
        expect(events.single.output, contains('Tool execution timed out'));
        expect(events.single.output, isNot(contains('late stale failure')));
      } finally {
        if (child != null) child.kill(ProcessSignal.sigkill);
        if (!releaseTool.isCompleted) releaseTool.complete();
      }
    }, skip: Platform.isWindows);

    for (final ending in _claimedEndings) {
      test(
        'a ${ending.name} resume commits its block before it emits',
        () async {
          final now = DateTime.now().toUtc();
          final sessionId = 'session-ending-${ending.slug}';
          final toolCallId = 'call-ending-${ending.slug}';
          final taskId = 'task-ending-${ending.slug}';
          stateDb.db.execute(
            "INSERT INTO sessions (session_id, model, created_at, updated_at) "
            "VALUES ('$sessionId', 'gpt-4o', ?, ?)",
            [now.toIso8601String(), now.toIso8601String()],
          );
          final record = BackgroundToolTaskRecord(
            taskId: taskId,
            sessionId: sessionId,
            toolCallId: toolCallId,
            toolName: 'shell_execute',
            runId: 'run-ending-${ending.slug}',
            generation: 1,
            status: BackgroundToolTaskStatus.running,
            movedAt: now,
            createdAt: now,
            updatedAt: now,
          );
          repo.backgroundTasks.insertTask(record);
          final bgRegistry = ToolBackgroundRegistry(
            repository: repo.backgroundTasks,
          );
          getIt.registerSingleton<ToolBackgroundRegistry>(bgRegistry);
          bgRegistry.attachClaimed(record: record);

          final liveRegistry = ToolsRegistry()
            ..registerTool(
              _BgShellTestTool(
                onRun: (context) async {
                  final reason = ending.cancelReason;
                  if (reason != null) {
                    await context!.cancellationScope!.cancel(reason: reason);
                  }
                  if (ending.throws) throw StateError('late failure');
                  return ToolExecutionResult.text(
                    ending.isError ? 'command failed' : 'command output',
                    isError: ending.isError,
                  );
                },
              ),
            );
          final toolCoordinator = ToolExecutionCoordinator(
            sessionId: sessionId,
            registry: liveRegistry,
            sessionManager: mockSessionManager,
            pluginManager: PluginManager(),
            checkpointCoordinator: ContinuationCheckpointCoordinator(
              sessionId: sessionId,
            ),
          );
          final callbacks = _RecordingTypedCallbacks();
          final blocks = <Map<String, dynamic>?>[];

          await toolCoordinator.executeSingleToolCall(
            ToolCall(
              id: toolCallId,
              name: 'shell_execute',
              arguments: const {},
            ),
            callbacks: callbacks,
            onToolEvent:
                ({
                  required String toolName,
                  String? input,
                  String? output,
                  ViewImageMediaMetadata? media,
                  required bool isError,
                  required bool isStart,
                  String? toolRunId,
                  DateTime? startedAt,
                  DateTime? terminalAt,
                  int? runtimeMs,
                  String? errorCode,
                  Map<String, dynamic>? background,
                  bool? backgroundMove,
                  String? displayError,
                  bool? executionStarted,
                }) async {
                  if (isStart) return;
                  callbacks.order.add('event');
                  blocks.add(background);
                },
            forcedOutput: ending.forcedOutput,
            forcedIsError: ending.isError,
            adoptClaimedBackgroundTask: true,
          );

          expect(callbacks.order, ['append', 'event'], reason: ending.name);
          final row = callbacks.rows.single;
          expect(
            (row.metadata?['background'] as Map?)?['state'],
            ending.state,
            reason: ending.name,
          );
          expect(blocks.single?['state'], ending.state, reason: ending.name);
        },
        skip: Platform.isWindows,
      );
    }

    test('a missing folder refuses every kind before claim, foreground and '
        'background, and the same answer succeeds once it returns', () async {
      final tempRoot = Directory.systemTemp.createTempSync(
        'suspended-missing-root-',
      );
      addTearDown(() {
        try {
          if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
        } catch (_) {}
      });
      final sessionDb = SessionDB.fromState(stateDb);
      const cases =
          <
            ({
              String label,
              String toolName,
              String slug,
              Map<String, dynamic> decision,
              bool background,
            })
          >[
            (
              label: 'permission-foreground',
              toolName: 'shell_execute',
              slug: 'permission-fg',
              decision: {'allowed': false},
              background: false,
            ),
            (
              label: 'question-foreground',
              toolName: 'system_ask_user',
              slug: 'question-fg',
              decision: {'answer': 'yes'},
              background: false,
            ),
            (
              label: 'secret-foreground',
              toolName: SecretToolNames.request,
              slug: 'secret-fg',
              decision: {
                'allowed': false,
                SecretAcquisition.outcomeKey: 'skipped',
              },
              background: false,
            ),
            (
              label: 'permission-background',
              toolName: 'shell_execute',
              slug: 'permission-bg',
              decision: {'allowed': false},
              background: true,
            ),
            (
              label: 'question-background',
              toolName: 'system_ask_user',
              slug: 'question-bg',
              decision: {'answer': 'yes'},
              background: true,
            ),
            (
              label: 'secret-background',
              toolName: SecretToolNames.request,
              slug: 'secret-bg',
              decision: {
                'allowed': false,
                SecretAcquisition.outcomeKey: 'skipped',
              },
              background: true,
            ),
          ];

      for (final item in cases) {
        final now = DateTime.now().toUtc();
        final sessionId = 'session-missing-${item.slug}';
        final requestId = 'req-missing-${item.slug}';
        final toolCallId = 'call-missing-${item.slug}';
        final workItemId = 'work-missing-${item.slug}';
        final backgroundTaskId = 'task-missing-${item.slug}';
        final root = Directory('${tempRoot.path}/${item.slug}')..createSync();
        root.deleteSync();
        stateDb.db.execute(
          "INSERT INTO sessions (session_id, model, created_at, updated_at) "
          "VALUES ('$sessionId', 'gpt-4o', ?, ?)",
          [now.toIso8601String(), now.toIso8601String()],
        );
        sessionDb.saveSuspendedCheckpoint(
          SuspendedCheckpoint(
            checkpointId: 'checkpoint-missing-${item.slug}',
            sessionId: sessionId,
            requestId: requestId,
            toolCallId: toolCallId,
            toolName: item.toolName,
            status: 'awaiting_permission',
            toolArguments: const {'command': 'echo never'},
            permissionPayload: const {'command': 'echo never'},
            createdAt: now,
            updatedAt: now,
          ),
        );
        if (item.background) {
          repo.backgroundTasks.insertTask(
            BackgroundToolTaskRecord(
              taskId: backgroundTaskId,
              sessionId: sessionId,
              toolCallId: toolCallId,
              toolName: item.toolName,
              runId: 'run-missing-${item.slug}',
              generation: 1,
              status: BackgroundToolTaskStatus.awaitingUser,
              movedAt: now,
              createdAt: now,
              updatedAt: now,
            ),
          );
        } else {
          repo.insertWorkItem(
            SessionWorkItem(
              workItemId: workItemId,
              sessionId: sessionId,
              requestId: 'turn-missing-${item.slug}',
              sequence: 0,
              state: SessionWorkState.waiting,
              attempt: 0,
              continuationMetadata: {
                'owner_run_id': 'run-missing-${item.slug}',
                'owner_generation': 1,
                'currently_executing_tools': [toolCallId],
              },
              payload: const {
                'message': 'run the command',
                'eventMetadata': <String, dynamic>{},
              },
              createdAt: now,
              updatedAt: now,
            ),
          );
        }
        when(
          mockSessionManager.getSessionMetadata(sessionId),
        ).thenReturn({'execution_root': root.path, 'model': 'mock-model'});
        when(
          mockSessionManager.getSuspendedCheckpointByRequestId(requestId),
        ).thenAnswer(
          (_) => sessionDb.getSuspendedCheckpointByRequestId(requestId),
        );
        when(
          mockSessionManager.deleteSuspendedCheckpointByRequestId(requestId),
        ).thenAnswer((_) {
          sessionDb.deleteSuspendedCheckpointByRequestId(requestId);
        });

        final checkpointStore = SuspendedCheckpointStore(
          sessionManager: mockSessionManager,
        );
        final service = SuspendedResumeService(
          checkpointStore: checkpointStore,
          sessionManager: mockSessionManager,
          runtimeCatalog: runtimeCatalog,
          runtimeContextBuilder: const RuntimeContextBuilder(
            skillRegistry: SkillRegistry(),
          ),
          workspaceRuntimeService: workspaceRuntimeService,
          permissionManager: getIt<PermissionManager>(),
          persistedState: repo,
        );
        final responses = <GatewayResponse>[];
        Future<bool> answer() => item.background
            ? service.resumeBackgroundDecision(
                requestId: requestId,
                decision: item.decision,
                emitResponse: (response) async => responses.add(response),
              )
            : service.resumeFromDecision(
                requestId: requestId,
                decision: item.decision,
                emitResponse: (response) async => responses.add(response),
              );

        expect(await answer(), isFalse, reason: item.label);
        expect(responses, isEmpty, reason: item.label);
        expect(
          sessionDb.getSuspendedCheckpointByRequestId(requestId)?.status,
          'awaiting_permission',
          reason: 'nothing claimed for ${item.label}',
        );
        if (item.background) {
          expect(
            repo.backgroundTasks.findTask(backgroundTaskId)?.status,
            BackgroundToolTaskStatus.awaitingUser,
            reason: 'background record untouched for ${item.label}',
          );
        } else {
          expect(
            repo.findWorkItem(workItemId)?.state,
            SessionWorkState.waiting,
            reason: item.label,
          );
          expect(
            repo.findActiveWorkItem(sessionId),
            isNotNull,
            reason: item.label,
          );
        }

        root.createSync(recursive: true);
        when(
          mockAgentRunner.resumeAfterToolCall(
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
        ).thenAnswer((_) async* {
          yield 'restored ${item.label}';
        });
        expect(await answer(), isTrue, reason: item.label);
        expect(responses, isNotEmpty, reason: item.label);
        expect(
          responses.last.isComplete,
          isTrue,
          reason: 'restored answer completes for ${item.label}',
        );
        expect(
          responses.last.message.content,
          contains('restored ${item.label}'),
          reason: item.label,
        );
        expect(
          sessionDb.getSuspendedCheckpointByRequestId(requestId),
          isNull,
          reason: 'the answered checkpoint is consumed for ${item.label}',
        );
      }
    });
  });
}

/// One ending of a background-owned resume: what the call does and the
/// terminal state its row must record before the event.
const _claimedEndings =
    <
      ({
        String name,
        String slug,
        String? forcedOutput,
        bool isError,
        bool throws,
        RunCancellationReason? cancelReason,
        String state,
      })
    >[
      (
        name: 'question answer',
        slug: 'answer',
        forcedOutput: 'README.md',
        isError: false,
        throws: false,
        cancelReason: null,
        state: 'done',
      ),
      (
        name: 'secret skip',
        slug: 'skip',
        forcedOutput: 'Secret request skipped.',
        isError: false,
        throws: false,
        cancelReason: null,
        state: 'done',
      ),
      (
        name: 'secret save',
        slug: 'save',
        forcedOutput: 'Secret stored.',
        isError: false,
        throws: false,
        cancelReason: null,
        state: 'done',
      ),
      (
        name: 'denied permission',
        slug: 'deny',
        forcedOutput: 'Error executing tool: User denied permission.',
        isError: true,
        throws: false,
        cancelReason: null,
        state: 'error',
      ),
      (
        name: 'command success',
        slug: 'success',
        forcedOutput: null,
        isError: false,
        throws: false,
        cancelReason: null,
        state: 'done',
      ),
      (
        name: 'command failure',
        slug: 'failure',
        forcedOutput: null,
        isError: true,
        throws: false,
        cancelReason: null,
        state: 'error',
      ),
      (
        name: 'stop',
        slug: 'stop',
        forcedOutput: null,
        isError: false,
        throws: false,
        cancelReason: RunCancellationReason.userStop,
        state: 'cancelled',
      ),
      (
        name: 'deadline',
        slug: 'deadline',
        forcedOutput: null,
        isError: false,
        throws: false,
        cancelReason: RunCancellationReason.timeout,
        state: 'timedOut',
      ),
      (
        name: 'late return',
        slug: 'late-return',
        forcedOutput: null,
        isError: true,
        throws: false,
        cancelReason: RunCancellationReason.userStop,
        state: 'cancelled',
      ),
      (
        name: 'late throw',
        slug: 'late-throw',
        forcedOutput: null,
        isError: false,
        throws: true,
        cancelReason: RunCancellationReason.timeout,
        state: 'timedOut',
      ),
    ];

/// Deterministic MCP facade for suites that resume runtime context without an
/// ambient prepared Sanad home; the suites under test do not exercise MCP.
class _NoopMcpRuntimeManager extends McpRuntimeManager {
  @override
  Future<List<LocalToolSpec>> listToolSpecs({String? workspacePath}) async =>
      const [];
}

class _BgShellTestTool extends BaseTool {
  _BgShellTestTool({required this.onRun});

  final Future<ToolExecutionResult> Function(ToolContext? context) onRun;

  @override
  bool get backgroundCapable => true;

  @override
  bool get isCooperativelyCancellable => true;

  @override
  ToolSchema get schema => ToolSchema(
    name: 'shell_execute',
    description: 'test shell',
    parameters: const {
      'type': 'object',
      'properties': {
        'command': {'type': 'string'},
      },
    },
  );

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) => onRun(context);

  @override
  Future<String> execute(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => (await executeResult(args, context: context)).displayText;
}

class _NoopToolCallbacks extends ToolExecutionCallbacks {
  @override
  Future<void> addToolMessage(
    ToolCall toolCall,
    String result, {
    required bool isError,
    DateTime? startedAt,
    DateTime? terminalAt,
    int? runtimeMs,
  }) async {}

  @override
  void applyPendingSteerToToolResults(int numToolCalls) {}

  @override
  int currentHistoryLength() => 0;

  @override
  bool isToolMessagePresent(String toolCallId) => false;

  @override
  void saveHistory() {}
}

class _RecordingTypedCallbacks extends ToolExecutionCallbacks
    implements TypedToolExecutionCallbacks {
  final List<String> order = [];
  final List<Message> rows = [];

  @override
  Future<void> addTypedToolMessage(
    ToolCall toolCall,
    ToolExecutionResult result, {
    DateTime? startedAt,
    DateTime? terminalAt,
    int? runtimeMs,
    Map<String, dynamic>? background,
    bool? backgroundMove,
  }) async {
    order.add('append');
    rows.add(
      Message(
        role: MessageRole.tool,
        toolCallId: toolCall.id,
        toolResult: result,
        metadata: {
          'tool_call_id': toolCall.id,
          'is_error': result.isError,
          'started_at': ?startedAt?.toIso8601String(),
          'terminal_at': ?terminalAt?.toIso8601String(),
          'runtime_ms': ?runtimeMs,
          'background': ?background,
        },
      ),
    );
  }

  @override
  Future<void> addToolMessage(
    ToolCall toolCall,
    String result, {
    required bool isError,
    DateTime? startedAt,
    DateTime? terminalAt,
    int? runtimeMs,
  }) async {}

  @override
  void applyPendingSteerToToolResults(int numToolCalls) {}

  @override
  int currentHistoryLength() => rows.length;

  @override
  bool isToolMessagePresent(String toolCallId) =>
      rows.any((message) => message.toolCallId == toolCallId);

  @override
  void saveHistory() {}
}

class _RecordingHistoryAppender implements MachineEntryAppender {
  final List<Message> rows = [];

  @override
  Future<void> appendMachineEntry(Message message) async {
    rows.add(message);
  }
}

Future<T> _runNow<T>(String _, Future<T> Function() action) => action();
