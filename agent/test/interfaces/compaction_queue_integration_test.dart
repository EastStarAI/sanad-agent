import 'dart:async';

import 'package:mockito/annotations.dart';
import 'package:mockito/mockito.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/models/tool_schema.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/agent_response.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_rate_limiter.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_notice.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/compaction/compaction.dart';
import 'package:sanad_agent/engine/context/compaction_summarizer.dart';
import 'package:sanad_agent/engine/context/context_compaction_engine.dart';
import 'package:sanad_agent/engine/runtime/compaction_coordinator.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/evolution/compaction/compaction_activation_service.dart';
import 'package:sanad_agent/evolution/compaction/model_projection_builder.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/compaction_boundary_repository.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/db/session_history_revision_repository.dart';
import 'package:sanad_agent/evolution/db/session_projection_revision_repository.dart';
import 'package:sanad_agent/evolution/models/session_execution_snapshot.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/evolution/title_service.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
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
  });

  group('manual compaction provider wait', () {
    const sessionId = 'session-compact-wait';
    late AgentStateDatabase state;
    late CompactionBoundaryRepository boundaries;
    late ProviderInstanceRepository instances;
    late ProviderRateLimiter limiter;
    late RuntimeRecoveryService recovery;
    late PersistedRuntimeStateRepository persisted;
    late SessionManager sessionManager;
    late SanadProtocolBridge bridge;
    late _HangingAdapter upstream;
    late ProviderInstance instance;
    late List<Map<String, dynamic>> notices;
    late List<CompactionLifecycleEvent> lifecycleEvents;

    Future<void> waitUntil(bool Function() condition, String reason) async {
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (!condition()) {
        if (DateTime.now().isAfter(deadline)) fail(reason);
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }

    ProviderInstance provider(String id, {required bool isDefault, String model = 'gpt-4o'}) {
      final now = DateTime.utc(2026, 12, 22);
      return ProviderInstance(
        id: id,
        templateId: 'openai',
        displayName: id,
        protocol: ProviderProtocol.openaiCompatible,
        authMethod: ProviderAuthMethod.apiKey,
        defaultModel: model,
        status: InstanceStatus.ready,
        isDefault: isDefault,
        createdAt: now,
        updatedAt: now,
      );
    }

    /// Runs one manual compaction up to its provider wait and returns the
    /// reservation id together with the waiting notice it published.
    Future<(String, Map<String, dynamic>)> startWaitingCompaction() async {
      limiter.overrideLimit(instance.id, 1);
      expect(limiter.tryAcquire(instance.id, 1).granted, isTrue);
      final reply = await orchestrator
          .handleCompactCommand(
            sessionId: sessionId,
            requestId: 'req-compact-wait',
          )
          .timeout(const Duration(seconds: 10));
      expect(reply['outcome'], 'accepted', reason: '$reply');
      final compactionId = reply['compaction_id'] as String;
      await waitUntil(
        () => notices.any((notice) => notice['status'] == 'waiting'),
        'the manual compaction never published its provider wait: '
        '${boundaries.listLifecycleForSession(sessionId).map((row) => row.status)}',
      );
      return (
        compactionId,
        notices.lastWhere((notice) => notice['status'] == 'waiting'),
      );
    }

    setUp(() {
      state = AgentStateDatabase.inMemory();
      addTearDown(state.dispose);
      getIt.registerSingleton<AgentStateDatabase>(state);
      final historyRevisions = SessionHistoryRevisionRepository(state);
      final projectionRevisions = SessionProjectionRevisionRepository(state);
      boundaries = CompactionBoundaryRepository(state, historyRevisions);
      getIt.registerSingleton<CompactionBoundaryRepository>(boundaries);
      getIt.registerSingleton<SessionHistoryRevisionRepository>(
        historyRevisions,
      );
      getIt.registerSingleton<SessionProjectionRevisionRepository>(
        projectionRevisions,
      );
      final projectionBuilder = ModelProjectionBuilder(
        sessions: SessionDB.fromState(state),
        boundaries: boundaries,
      );
      getIt.registerSingleton<ModelProjectionBuilder>(projectionBuilder);
      instances = ProviderInstanceRepository.fromDatabase(state.db);
      getIt.registerSingleton<ProviderInstanceRepository>(instances);
      limiter = ProviderRateLimiter();
      getIt.registerSingleton<ProviderRateLimiter>(limiter);
      recovery = RuntimeRecoveryService(
        instances,
        limiter,
        autoFailoverEnabled: false,
      );
      notices = <Map<String, dynamic>>[];
      recovery.attachNoticeSink(notices.add);
      getIt.registerSingleton<RuntimeRecoveryService>(recovery);
      getIt.registerSingleton<Config>(Config());
      upstream = _HangingAdapter();
      final runtime = AgentRuntimeService(
        Config(),
        instances,
        rateLimiter: limiter,
        recoveryService: recovery,
        adapterFactory: (_) => upstream,
      );
      getIt.registerSingleton<AgentRuntimeService>(runtime);
      persisted = PersistedRuntimeStateRepository(state.db);
      getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
      lifecycleEvents = <CompactionLifecycleEvent>[];
      getIt.registerSingleton<CompactionCoordinator>(
        CompactionCoordinator(
          engine: ContextCompactionEngine(
            summarizer: ProviderBackedCompactionSummarizer(runtime),
          ),
          boundaries: boundaries,
          activation: CompactionActivationService(
            boundaries: boundaries,
            projectionRevisions: projectionRevisions,
          ),
          projectionBuilder: projectionBuilder,
          onLifecycleEvent: lifecycleEvents.add,
        ),
      );
      setSanadHomeOverride('/tmp/sanad-compaction-wait-test');
      addTearDown(() => setSanadHomeOverride(null));
      SessionManager.resetForTesting();
      sessionManager = SessionManager();
      getIt.registerSingleton<SessionManager>(sessionManager);
      getIt.registerSingleton<AuthManager>(AuthManager());
      bridge = SanadProtocolBridge();
      getIt.registerSingleton<SanadProtocolBridge>(bridge);
      getIt.registerSingleton<LocalRuntimeOrchestrator>(
        _IdleRuntimeOrchestrator(
          getIt<LocalWorkspaceRuntimeService>(),
          getIt<LocalRuntimeCatalog>(),
        ),
      );

      instance = provider(
        'inst-compact-wait',
        isDefault: true,
      );
      instances.createInstance(instance);
      final now = DateTime.utc(2026, 12, 22);
      sessionManager.db.saveSession(
        SessionState(
          sessionId: sessionId,
          model: 'gpt-4o',
          createdAt: now,
          updatedAt: now,
          lastUserMessageAt: now,
        ),
      );
      sessionManager.db.replaceMessages(sessionId, [
        Message(role: MessageRole.user, content: 'goal: wait for the provider'),
        for (var i = 0; i < 160; i++)
          Message(role: MessageRole.user, content: 'filler $i ${'x' * 500}'),
      ]);
      when(
        mockAgentRunner.prepareCompactionProviderSeed(
          runtimeSystemPrompt: anyNamed('runtimeSystemPrompt'),
        ),
      ).thenAnswer(
        (_) async => CompactionProviderSeed(
          projection: [Message(role: MessageRole.system, content: 'system')],
          tools: const [],
          options: const LLMRequestOptions(sessionId: sessionId),
        ),
      );
      orchestrator = SessionRunOrchestrator();
      getIt.registerSingleton<SessionRunOrchestrator>(orchestrator);
    });

    test(
      'a waiting manual compaction is one reservation-owned notice and Stop settles it cancelled once',
      () async {
        final (compactionId, notice) = await startWaitingCompaction();

        expect(notice['request_id'], compactionId);
        expect(notice['run_id'], compactionId);
        expect(notice['actions'], ['stop', 'change_provider']);
        expect(notices.where((n) => n['status'] == 'waiting'), hasLength(1));
        expect(
          boundaries.listLifecycleForSession(sessionId).single.status,
          CompactionStatus.started,
        );
        expect(
          persisted.executionSnapshots.getSnapshot(sessionId).state,
          SessionExecutionState.running,
          reason: 'the manual owner keeps the snapshot running so canStop',
        );
        expect(persisted.findAllWorkItems(sessionId), isEmpty);
        expect(orchestrator.isSessionCompacting(sessionId), isTrue);

        await orchestrator.requestStop(sessionId);

        await waitUntil(
          () => boundaries
              .listLifecycleForSession(sessionId)
              .any((row) => row.status == CompactionStatus.cancelled),
          'Stop never wrote the cancelled terminal',
        );
        await waitUntil(
          () => !orchestrator.isSessionCompacting(sessionId),
          'the reservation was never released',
        );
        expect(
          boundaries.listLifecycleForSession(sessionId).map((row) => row.status),
          [CompactionStatus.cancelled],
        );
        expect(
          lifecycleEvents
              .where((event) => event.status == CompactionStatus.cancelled),
          hasLength(1),
          reason: 'the reservation settles its terminal exactly once',
        );
        expect(recovery.activeNotice(sessionId), isNull);
        expect(notices.where((n) => n['status'] == 'resuming'), isEmpty);
        expect(upstream.generateCalls, 0);
      },
    );

    test(
      'Change provider with the notice id rewrites the route and cancels only that compaction',
      () async {
        final (compactionId, _) = await startWaitingCompaction();
        final other = provider(
          'inst-compact-wait-next',
          isDefault: false,
          model: 'gpt-4o-mini',
        );
        instances.createInstance(other);
        final envelopes = <Map<String, dynamic>>[];
        Future<void> emit(Map<String, dynamic> envelope) async =>
            envelopes.add(envelope);

        Future<void> continueWithProvider(String requestId) =>
            bridge.handleProtocolEvent(
              CanonicalEvent(
                type: CanonicalEventTypes.sessionRuntimeContinueWithProvider,
                sessionId: sessionId,
                payload: {
                  'request_id': requestId,
                  'provider_instance_id': other.id,
                  'model_id': 'gpt-4o-mini',
                },
              ),
              emit,
            );

        await continueWithProvider('stale-compaction-id');

        expect(sessionManager.getSession(sessionId)?.providerId, isNull);
        expect(recovery.activeNotice(sessionId)?.requestId, compactionId);
        expect(
          recovery.activeNotice(sessionId)?.status,
          RuntimeNoticeStatus.waiting,
        );
        expect(orchestrator.isSessionCompacting(sessionId), isTrue);
        expect(
          boundaries.listLifecycleForSession(sessionId).single.status,
          CompactionStatus.started,
        );

        await continueWithProvider(compactionId);

        expect(sessionManager.getSession(sessionId)?.providerId, other.id);
        expect(sessionManager.getSession(sessionId)?.model, 'gpt-4o-mini');
        expect(envelopes, isNotEmpty);
        expect(
          recovery.activeNotice(sessionId)?.status,
          isNot(RuntimeNoticeStatus.resuming),
        );
        await waitUntil(
          () => boundaries
              .listLifecycleForSession(sessionId)
              .any((row) => row.status == CompactionStatus.cancelled),
          'Change provider never cancelled the compaction',
        );
        await waitUntil(
          () => !orchestrator.isSessionCompacting(sessionId),
          'the reservation was never released',
        );
        expect(recovery.activeNotice(sessionId), isNull);
        expect(upstream.generateCalls, 0);
      },
    );
  });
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

class _IdleRuntimeOrchestrator extends LocalRuntimeOrchestrator {
  _IdleRuntimeOrchestrator(super.workspaceRuntimeService, super.catalog);

  @override
  Future<String?> prepareIdleRequest({
    required AgentRunner agentRunner,
    required String sessionId,
  }) async => null;
}

class _HangingAdapter extends LLMAdapter {
  int generateCalls = 0;

  @override
  Future<int> getContextLimit([String? modelOverride]) async => 128000;

  @override
  Future<List<ModelOption>> getAvailableModels() async => const [];

  @override
  Future<AgentResponse> generateResponse(
    List<Message> history, {
    List<ToolSchema>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async {
    generateCalls++;
    throw StateError('the provider must not be called while the wait is live');
  }

  @override
  Stream<AgentResponse> generateStream(
    List<Message> history, {
    List<ToolSchema>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async* {
    generateCalls++;
    throw StateError('the provider must not be called while the wait is live');
  }
}

class _NoopMcpRuntimeManager extends McpRuntimeManager {
  _NoopMcpRuntimeManager()
    : super(settingsStore: const SanadSettingsStore(homeDirectoryPath: '/tmp'));

  @override
  Future<List<LocalToolSpec>> listToolSpecs({String? workspacePath}) async {
    return const [];
  }
}
