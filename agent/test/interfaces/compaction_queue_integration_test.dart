import 'dart:async';

import 'package:mockito/annotations.dart';
import 'package:mockito/mockito.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/context/compaction_summarizer.dart';
import 'package:sanad_agent/engine/context/context_compaction_engine.dart';
import 'package:sanad_agent/engine/runtime/compaction_coordinator.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/evolution/compaction/compaction_activation_service.dart';
import 'package:sanad_agent/evolution/compaction/model_projection_builder.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/compaction_boundary_repository.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/db/session_history_revision_repository.dart';
import 'package:sanad_agent/evolution/db/session_projection_revision_repository.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/evolution/title_service.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/runtime/local_runtime_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:test/test.dart';

import 'compaction_queue_integration_test.mocks.dart';

@GenerateMocks([AgentRunner, SessionManager, TitleService])
void main() {
  late MockAgentRunner mockAgentRunner;
  late MockSessionManager mockSessionManager;
  late SessionRunOrchestrator orchestrator;

  Future<void> pump() => Future<void>.delayed(const Duration(milliseconds: 50));

  setUp(() {
    getIt.allowReassignment = true;
    mockAgentRunner = MockAgentRunner();
    mockSessionManager = MockSessionManager();

    when(mockAgentRunner.registry).thenReturn(ToolsRegistry());
    when(mockAgentRunner.accumulatedUsage).thenReturn(const {
      'prompt_tokens': 0,
      'completion_tokens': 0,
      'total_tokens': 0,
    });
    when(mockAgentRunner.lastUsage).thenReturn(const {
      'prompt_tokens': 0,
      'completion_tokens': 0,
      'total_tokens': 0,
    });
    when(mockAgentRunner.runtimeMs).thenReturn(100);
    when(mockAgentRunner.activeModel).thenReturn('mock/gpt');
    when(mockAgentRunner.activeModelDisplay).thenReturn('Mock');
    when(mockAgentRunner.activeProvider).thenReturn('mock');
    when(mockAgentRunner.currentModelStepId).thenReturn('step-1');
    when(mockAgentRunner.getContextTokens()).thenAnswer((_) async => 4000);
    when(
      mockAgentRunner.getContextUsageSnapshot(),
    ).thenAnswer((_) async => null);
    when(
      mockAgentRunner.attachMetadataToLastAssistantMessage(any),
    ).thenReturn(null);
    when(mockAgentRunner.requestStop()).thenReturn(null);
    when(
      mockAgentRunner.beginAuthoritativeRun(
        any,
        workItemId: anyNamed('workItemId'),
        generation: anyNamed('generation'),
      ),
    ).thenReturn(null);
    when(mockAgentRunner.endAuthoritativeRun(any)).thenReturn(null);
    when(
      mockAgentRunner.attachCancellationScope(
        argThat(isA<RunCancellationScope>()),
      ),
    ).thenReturn(null);
    when(
      mockAgentRunner.detachCancellationScope(
        argThat(isA<RunCancellationScope>()),
      ),
    ).thenReturn(null);
    when(mockAgentRunner.canPublishRunEvents).thenReturn(true);
    when(mockAgentRunner.setTurnRequestId(any)).thenReturn(null);
    when(mockAgentRunner.configureUserAttachments(any)).thenReturn(null);
    when(
      mockAgentRunner.commitUserMessage(
        any,
        requestId: anyNamed('requestId'),
        receivedAt: anyNamed('receivedAt'),
      ),
    ).thenAnswer((invocation) async {
      final requestId = invocation.namedArguments[#requestId]?.toString();
      return Message(
        role: MessageRole.user,
        content: invocation.positionalArguments.first?.toString(),
        metadata: {
          'request_id': ?requestId,
          'message_id': 'message-${requestId ?? 'legacy'}',
          'turn_id': 'turn-${requestId ?? 'legacy'}',
          'input_kind': 'root_turn',
          'history_status': 'active',
          'replay_eligible': requestId != null,
        },
      );
    });

    final testSession = SessionState(
      sessionId: 'session-compact-queue',
      model: 'gpt-4o',
      createdAt: DateTime.utc(2026, 8, 29),
      updatedAt: DateTime.utc(2026, 8, 29),
      lastUserMessageAt: DateTime.utc(2026, 8, 29),
    );
    when(mockSessionManager.getSession(any)).thenReturn(testSession);
    when(mockSessionManager.getSessionRecord(any)).thenReturn(testSession);
    when(mockSessionManager.getMessages(any)).thenReturn(const []);
    when(
      mockSessionManager.latestActiveDurableMessage(
        sessionId: anyNamed('sessionId'),
        role: anyNamed('role'),
        requestId: anyNamed('requestId'),
        runId: anyNamed('runId'),
      ),
    ).thenReturn(null);
    when(mockSessionManager.latestActiveTurnId(any)).thenReturn(null);
    when(
      mockSessionManager.recordCanonicalUserMessageAccepted(any, any),
    ).thenReturn(null);
    when(mockSessionManager.saveSessionMetadata(any, any)).thenReturn(null);
    when(mockSessionManager.getSessionMetadata(any)).thenReturn(null);
    when(mockSessionManager.getInFlightSnapshot(any)).thenReturn(null);
    when(mockSessionManager.saveInFlightSnapshot(any, any)).thenReturn(null);
    when(mockSessionManager.hasInFlightSnapshot(any)).thenReturn(false);
    when(mockSessionManager.inFlightRunId(any)).thenReturn(null);
    when(
      mockSessionManager.appendInFlightDelta(
        sessionId: anyNamed('sessionId'),
        runId: anyNamed('runId'),
        turnId: anyNamed('turnId'),
        modelStepId: anyNamed('modelStepId'),
        type: anyNamed('type'),
        delta: anyNamed('delta'),
      ),
    ).thenReturn(null);
    when(mockSessionManager.clearInFlightSnapshot(any)).thenReturn(null);

    getIt.registerSingleton<SessionManager>(mockSessionManager);
    final mockTitleService = MockTitleService();
    when(mockTitleService.titleAttempts).thenReturn(TitleAttemptGate());
    getIt.registerSingleton<TitleService>(mockTitleService);
    getIt.registerSingleton<LocalWorkspaceRuntimeService>(
      LocalWorkspaceRuntimeService(
        sanadHomePath: '/tmp/sanad-compaction-queue-test',
        currentWorkingDirectory: '/tmp/sanad-compaction-queue-test',
      ),
    );
    getIt.registerSingleton<LocalRuntimeCatalog>(
      LocalRuntimeCatalog(
        workspaceRuntimeService: getIt<LocalWorkspaceRuntimeService>(),
        mcpRuntimeManager: _NoopMcpRuntimeManager(),
      ),
    );
    getIt.registerSingleton<LocalRuntimeOrchestrator>(
      LocalRuntimeOrchestrator(
        getIt<LocalWorkspaceRuntimeService>(),
        getIt<LocalRuntimeCatalog>(),
      ),
    );
    getIt.registerFactoryParam<AgentRunner, String?, dynamic>(
      (sessionId, _) => mockAgentRunner,
    );

    orchestrator = SessionRunOrchestrator();
    getIt.registerSingleton<SessionRunOrchestrator>(orchestrator);
  });

  tearDown(() async {
    await getIt.reset();
  });

  test('queues user messages while compaction barrier is active', () async {
    orchestrator.debugEnterCompactionBarrier('session-compact-queue');

    await orchestrator.handleEvent(
      GatewayEvent(
        sessionId: 'session-compact-queue',
        platformId: 'test-platform',
        message: Message(role: MessageRole.user, content: 'During compact'),
        turnRequest: AgentTurnRequest(
          sessionId: 'session-compact-queue',
          message: 'During compact',
          requestId: 'queued-during-compact',
          deliveryIntent: MessageDeliveryIntent.auto,
        ),
      ),
    );

    expect(orchestrator.isSessionCompacting('session-compact-queue'), isTrue);
    expect(orchestrator.getQueuedEvents('session-compact-queue').length, 1);
    expect(
      orchestrator
          .getQueuedEvents('session-compact-queue')
          .first
          .message
          .content,
      'During compact',
    );
    verifyNever(
      mockAgentRunner.streamMessage(
        any,
        runtimeSystemPrompt: anyNamed('runtimeSystemPrompt'),
        providerId: anyNamed('providerId'),
        model: anyNamed('model'),
        thinkingMode: anyNamed('thinkingMode'),
        receivedAt: anyNamed('receivedAt'),
        onToolEvent: anyNamed('onToolEvent'),
        onSteerContinuation: anyNamed('onSteerContinuation'),
        onThoughtDelta: anyNamed('onThoughtDelta'),
        onReasoningDelta: anyNamed('onReasoningDelta'),
      ),
    );
  });

  test('drains queued messages FIFO after compaction barrier clears', () async {
    final completer = Completer<String>();
    when(
      mockAgentRunner.streamMessage(
        any,
        runtimeSystemPrompt: anyNamed('runtimeSystemPrompt'),
        providerId: anyNamed('providerId'),
        model: anyNamed('model'),
        thinkingMode: anyNamed('thinkingMode'),
        receivedAt: anyNamed('receivedAt'),
        onToolEvent: anyNamed('onToolEvent'),
        onSteerContinuation: anyNamed('onSteerContinuation'),
        onThoughtDelta: anyNamed('onThoughtDelta'),
        onReasoningDelta: anyNamed('onReasoningDelta'),
      ),
    ).thenAnswer((_) => Stream.fromFuture(completer.future));

    orchestrator.debugEnterCompactionBarrier('session-compact-queue');
    await orchestrator.handleEvent(
      GatewayEvent(
        sessionId: 'session-compact-queue',
        platformId: 'test-platform',
        message: Message(role: MessageRole.user, content: 'Queued one'),
        turnRequest: AgentTurnRequest(
          sessionId: 'session-compact-queue',
          message: 'Queued one',
          requestId: 'queued-one',
        ),
      ),
    );
    expect(orchestrator.getQueuedEvents('session-compact-queue').length, 1);

    orchestrator.debugExitCompactionBarrier('session-compact-queue');
    await pump();

    expect(orchestrator.getQueuedEvents('session-compact-queue'), isEmpty);
    verify(
      mockAgentRunner.streamMessage(
        any,
        runtimeSystemPrompt: anyNamed('runtimeSystemPrompt'),
        providerId: anyNamed('providerId'),
        model: anyNamed('model'),
        thinkingMode: anyNamed('thinkingMode'),
        receivedAt: anyNamed('receivedAt'),
        onToolEvent: anyNamed('onToolEvent'),
        onSteerContinuation: anyNamed('onSteerContinuation'),
        onThoughtDelta: anyNamed('onThoughtDelta'),
        onReasoningDelta: anyNamed('onReasoningDelta'),
      ),
    ).called(1);

    completer.complete('done');
  });

  test(
    'drains two queued messages FIFO after compaction barrier clears',
    () async {
      final first = Completer<String>();
      final second = Completer<String>();
      var calls = 0;
      when(
        mockAgentRunner.streamMessage(
          any,
          runtimeSystemPrompt: anyNamed('runtimeSystemPrompt'),
          providerId: anyNamed('providerId'),
          model: anyNamed('model'),
          thinkingMode: anyNamed('thinkingMode'),
          receivedAt: anyNamed('receivedAt'),
          onToolEvent: anyNamed('onToolEvent'),
          onSteerContinuation: anyNamed('onSteerContinuation'),
          onThoughtDelta: anyNamed('onThoughtDelta'),
          onReasoningDelta: anyNamed('onReasoningDelta'),
        ),
      ).thenAnswer((_) {
        calls += 1;
        return Stream.fromFuture(calls == 1 ? first.future : second.future);
      });

      orchestrator.debugEnterCompactionBarrier('session-compact-queue');
      for (final (index, content) in ['Queued one', 'Queued two'].indexed) {
        await orchestrator.handleEvent(
          GatewayEvent(
            sessionId: 'session-compact-queue',
            platformId: 'test-platform',
            message: Message(role: MessageRole.user, content: content),
            turnRequest: AgentTurnRequest(
              sessionId: 'session-compact-queue',
              message: content,
              requestId: 'queued-${index + 1}',
            ),
          ),
        );
      }
      expect(orchestrator.getQueuedEvents('session-compact-queue').length, 2);

      orchestrator.debugExitCompactionBarrier('session-compact-queue');
      await pump();

      // The first message owns the session; the second keeps its FIFO place
      // until that turn closes.
      expect(orchestrator.getQueuedEvents('session-compact-queue').length, 1);
      expect(calls, 1);

      first.complete('done');
      await pump();

      expect(orchestrator.getQueuedEvents('session-compact-queue'), isEmpty);
      expect(
        calls,
        2,
        reason: 'the second message runs after the first closes',
      );

      second.complete('done');
    },
  );

  group('manual owner and Stop', () {
    late AgentStateDatabase state;
    late CompactionBoundaryRepository boundaries;
    late _GatedRuntimeOrchestrator gated;

    setUp(() {
      state = AgentStateDatabase.inMemory();
      addTearDown(state.dispose);
      boundaries = CompactionBoundaryRepository(
        state,
        SessionHistoryRevisionRepository(state),
      );
      getIt.registerSingleton<CompactionBoundaryRepository>(boundaries);
      getIt.registerSingleton<CompactionCoordinator>(
        CompactionCoordinator(
          engine: ContextCompactionEngine(summarizer: _ThrowingSummarizer()),
          boundaries: boundaries,
          activation: CompactionActivationService(
            boundaries: boundaries,
            projectionRevisions: SessionProjectionRevisionRepository(state),
          ),
          projectionBuilder: ModelProjectionBuilder(
            sessions: SessionDB.fromState(state),
            boundaries: boundaries,
          ),
        ),
      );
      gated = _GatedRuntimeOrchestrator(
        getIt<LocalWorkspaceRuntimeService>(),
        getIt<LocalRuntimeCatalog>(),
      );
      getIt.registerSingleton<LocalRuntimeOrchestrator>(gated);
    });

    test(
      'Stop before the claim releases the manual owner without a started boundary',
      () async {
        when(
          mockAgentRunner.streamMessage(
            any,
            runtimeSystemPrompt: anyNamed('runtimeSystemPrompt'),
            providerId: anyNamed('providerId'),
            model: anyNamed('model'),
            thinkingMode: anyNamed('thinkingMode'),
            receivedAt: anyNamed('receivedAt'),
            onToolEvent: anyNamed('onToolEvent'),
            onSteerContinuation: anyNamed('onSteerContinuation'),
            onThoughtDelta: anyNamed('onThoughtDelta'),
            onReasoningDelta: anyNamed('onReasoningDelta'),
          ),
        ).thenAnswer((_) => Stream.value('done'));

        final pending = orchestrator.handleCompactCommand(
          sessionId: 'session-compact-queue',
          requestId: 'compact-stop-before-claim',
        );
        await gated.entered.future;
        expect(
          orchestrator.isSessionCompacting('session-compact-queue'),
          isTrue,
        );

        await orchestrator.requestStop('session-compact-queue');

        expect(
          orchestrator.isSessionCompacting('session-compact-queue'),
          isFalse,
          reason: 'Stop cancels the manual owner synchronously',
        );
        expect(
          boundaries.findStartedForSession('session-compact-queue'),
          isNull,
        );

        // A Send after the Stop is not swallowed: it runs exactly once.
        await orchestrator.handleEvent(
          GatewayEvent(
            sessionId: 'session-compact-queue',
            platformId: 'test-platform',
            message: Message(role: MessageRole.user, content: 'After stop'),
            turnRequest: AgentTurnRequest(
              sessionId: 'session-compact-queue',
              message: 'After stop',
              requestId: 'send-after-stop',
            ),
          ),
        );
        await pump();
        expect(
          orchestrator.getQueuedEvents('session-compact-queue'),
          isEmpty,
        );

        gated.release.complete();
        final reply = await pending;
        expect(reply.containsKey('compaction_id'), isFalse, reason: '$reply');
      },
    );

    test(
      'a Send before the claim stays queued behind the manual owner and runs once',
      () async {
        final turn = Completer<String>();
        var calls = 0;
        when(
          mockAgentRunner.streamMessage(
            any,
            runtimeSystemPrompt: anyNamed('runtimeSystemPrompt'),
            providerId: anyNamed('providerId'),
            model: anyNamed('model'),
            thinkingMode: anyNamed('thinkingMode'),
            receivedAt: anyNamed('receivedAt'),
            onToolEvent: anyNamed('onToolEvent'),
            onSteerContinuation: anyNamed('onSteerContinuation'),
            onThoughtDelta: anyNamed('onThoughtDelta'),
            onReasoningDelta: anyNamed('onReasoningDelta'),
          ),
        ).thenAnswer((_) {
          calls += 1;
          return Stream.fromFuture(turn.future);
        });

        final pending = orchestrator.handleCompactCommand(
          sessionId: 'session-compact-queue',
          requestId: 'compact-send-before-claim',
        );
        await gated.entered.future;

        await orchestrator.handleEvent(
          GatewayEvent(
            sessionId: 'session-compact-queue',
            platformId: 'test-platform',
            message: Message(role: MessageRole.user, content: 'Before claim'),
            turnRequest: AgentTurnRequest(
              sessionId: 'session-compact-queue',
              message: 'Before claim',
              requestId: 'send-before-claim',
            ),
          ),
        );

        expect(orchestrator.getQueuedEvents('session-compact-queue').length, 1);
        expect(calls, 0, reason: 'the owner keeps the session');

        gated.release.complete();
        await pending;
        await pump();

        expect(orchestrator.getQueuedEvents('session-compact-queue'), isEmpty);
        expect(
          calls,
          1,
          reason: 'the queued Send runs once after the owner releases',
        );

        turn.complete('done');
      },
    );

    test(
      'Stop after the owner completed leaves the settled owner untouched',
      () async {
        final turn = Completer<String>();
        when(
          mockAgentRunner.streamMessage(
            any,
            runtimeSystemPrompt: anyNamed('runtimeSystemPrompt'),
            providerId: anyNamed('providerId'),
            model: anyNamed('model'),
            thinkingMode: anyNamed('thinkingMode'),
            receivedAt: anyNamed('receivedAt'),
            onToolEvent: anyNamed('onToolEvent'),
            onSteerContinuation: anyNamed('onSteerContinuation'),
            onThoughtDelta: anyNamed('onThoughtDelta'),
            onReasoningDelta: anyNamed('onReasoningDelta'),
          ),
        ).thenAnswer((_) => Stream.fromFuture(turn.future));

        final pending = orchestrator.handleCompactCommand(
          sessionId: 'session-compact-queue',
          requestId: 'compact-completion-first',
        );
        await gated.entered.future;
        gated.release.complete();
        final reply = await pending;
        expect(reply.containsKey('compaction_id'), isFalse, reason: '$reply');
        expect(
          orchestrator.isSessionCompacting('session-compact-queue'),
          isFalse,
        );

        // A Send runs after the owner's terminal; Stop now targets only that
        // turn and must not settle the already settled owner again.
        unawaited(
          orchestrator.handleEvent(
            GatewayEvent(
              sessionId: 'session-compact-queue',
              platformId: 'test-platform',
              message: Message(role: MessageRole.user, content: 'After owner'),
              turnRequest: AgentTurnRequest(
                sessionId: 'session-compact-queue',
                message: 'After owner',
                requestId: 'send-after-owner',
              ),
            ),
          ),
        );
        await pump();

        await orchestrator.requestStop('session-compact-queue');

        expect(
          orchestrator.isSessionCompacting('session-compact-queue'),
          isFalse,
        );
        expect(
          boundaries.findStartedForSession('session-compact-queue'),
          isNull,
        );
        expect(
          orchestrator.getQueuedEvents('session-compact-queue'),
          isEmpty,
        );
        verify(mockAgentRunner.requestStop()).called(1);

        turn.complete('done');
      },
    );
    test(
      'a Send that classified idle before the reservation is queued, not run',
      () async {
        final workspace = _GatedWorkspaceService();
        getIt.registerSingleton<LocalWorkspaceRuntimeService>(workspace);
        when(mockSessionManager.db).thenReturn(SessionDB.fromState(state));
        final now = DateTime.utc(2026, 8, 29);
        when(mockSessionManager.getSession(any)).thenReturn(
          SessionState(
            sessionId: 'session-compact-queue',
            model: 'gpt-4o',
            workspaceId: 'ws-old',
            createdAt: now,
            updatedAt: now,
            lastUserMessageAt: now,
          ),
        );
        final gatedRuntime = _GatedRuntimeOrchestrator(
          workspace,
          getIt<LocalRuntimeCatalog>(),
        );
        getIt.registerSingleton<LocalRuntimeOrchestrator>(gatedRuntime);
        when(
          mockAgentRunner.streamMessage(
            any,
            runtimeSystemPrompt: anyNamed('runtimeSystemPrompt'),
            providerId: anyNamed('providerId'),
            model: anyNamed('model'),
            thinkingMode: anyNamed('thinkingMode'),
            receivedAt: anyNamed('receivedAt'),
            onToolEvent: anyNamed('onToolEvent'),
            onSteerContinuation: anyNamed('onSteerContinuation'),
            onThoughtDelta: anyNamed('onThoughtDelta'),
            onReasoningDelta: anyNamed('onReasoningDelta'),
          ),
        ).thenAnswer((_) => Stream.value('done'));

        // The Send classifies idle, then yields in workspace resolution.
        final send = orchestrator.handleEvent(
          GatewayEvent(
            sessionId: 'session-compact-queue',
            platformId: 'test-platform',
            message: Message(role: MessageRole.user, content: 'Races compact'),
            turnRequest: AgentTurnRequest(
              sessionId: 'session-compact-queue',
              message: 'Races compact',
              requestId: 'send-races-compact',
              workspaceId: 'ws-late',
            ),
          ),
        );
        await workspace.entered.future;

        // /compact reserves while the Send has not acquired the chain yet.
        final pendingCompact = orchestrator.handleCompactCommand(
          sessionId: 'session-compact-queue',
          requestId: 'compact-races-send',
        );
        await gatedRuntime.entered.future;

        workspace.release.complete();
        await send;

        expect(
          orchestrator.getQueuedEvents('session-compact-queue').length,
          1,
          reason: 'the Send is queued behind the manual owner',
        );
        expect(orchestrator.isSessionBusy('session-compact-queue'), isFalse);
        verifyNever(
          mockAgentRunner.streamMessage(
            any,
            runtimeSystemPrompt: anyNamed('runtimeSystemPrompt'),
            providerId: anyNamed('providerId'),
            model: anyNamed('model'),
            thinkingMode: anyNamed('thinkingMode'),
            receivedAt: anyNamed('receivedAt'),
            onToolEvent: anyNamed('onToolEvent'),
            onSteerContinuation: anyNamed('onSteerContinuation'),
            onThoughtDelta: anyNamed('onThoughtDelta'),
            onReasoningDelta: anyNamed('onReasoningDelta'),
          ),
        );

        gatedRuntime.release.complete();
        await pendingCompact;
      },
    );
  });
}

class _GatedWorkspaceService extends LocalWorkspaceRuntimeService {
  _GatedWorkspaceService()
    : super(
        sanadHomePath: '/tmp/sanad-compaction-queue-test',
        currentWorkingDirectory: '/tmp/sanad-compaction-queue-test',
      );

  final entered = Completer<void>();
  final release = Completer<void>();

  @override
  Future<Map<String, dynamic>?> describeWorkspace(
    String workspaceIdOrPath,
  ) async {
    entered.complete();
    await release.future;
    return null;
  }
}

class _GatedRuntimeOrchestrator extends LocalRuntimeOrchestrator {
  _GatedRuntimeOrchestrator(super.workspaceRuntimeService, super.catalog);

  final entered = Completer<void>();
  final release = Completer<void>();

  @override
  Future<String?> prepareIdleRequest({
    required AgentRunner agentRunner,
    required String sessionId,
  }) async {
    entered.complete();
    await release.future;
    return null;
  }
}

class _ThrowingSummarizer implements CompactionSummarizer {
  @override
  Future<String> summarize({required String prompt}) =>
      throw StateError('synthetic summarizer failure');
}

class _NoopMcpRuntimeManager extends McpRuntimeManager {
  _NoopMcpRuntimeManager()
    : super(settingsStore: const SanadSettingsStore(homeDirectoryPath: '/tmp'));

  @override
  Future<List<LocalToolSpec>> listToolSpecs({String? workspacePath}) async {
    return const [];
  }
}
