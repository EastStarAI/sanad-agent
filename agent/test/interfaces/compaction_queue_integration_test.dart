import 'dart:async';

import 'package:mockito/annotations.dart';
import 'package:mockito/mockito.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/engine/context/compaction_summarizer.dart';
import 'package:sanad_agent/engine/context/context_compaction_engine.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/runtime/compaction_coordinator.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/evolution/compaction/compaction_activation_service.dart';
import 'package:sanad_agent/evolution/compaction/model_projection_builder.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/compaction_boundary_repository.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/session_execution_snapshot_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/session_execution_state_coordinator.dart';
import 'package:sanad_agent/evolution/db/runtime/session_work_item_repository.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/db/session_history_revision_repository.dart';
import 'package:sanad_agent/evolution/db/session_projection_revision_repository.dart';
import 'package:sanad_agent/evolution/models/session_execution_snapshot.dart';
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
        _coordinatorFor(
          boundaries: boundaries,
          state: state,
          summarizer: _ThrowingSummarizer(),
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
        expect(orchestrator.getQueuedEvents('session-compact-queue'), isEmpty);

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
        expect(orchestrator.getQueuedEvents('session-compact-queue'), isEmpty);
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

    group('settlement under failure', () {
      setUp(() {
        final sessions = SessionDB.fromState(state);
        final now = DateTime.utc(2026, 8, 29);
        sessions.saveSession(
          SessionState(
            sessionId: 'session-compact-queue',
            model: 'gpt-4o',
            createdAt: now,
            updatedAt: now,
            lastUserMessageAt: now,
          ),
        );
        sessions.replaceMessages('session-compact-queue', [
          Message(role: MessageRole.user, content: 'goal: compact me'),
          for (var i = 0; i < 100; i++)
            Message(role: MessageRole.user, content: 'filler $i ${'x' * 2000}'),
        ]);
        getIt.registerSingleton<ModelProjectionBuilder>(
          ModelProjectionBuilder(sessions: sessions, boundaries: boundaries),
        );
        getIt.registerSingleton<SessionHistoryRevisionRepository>(
          SessionHistoryRevisionRepository(state),
        );
        getIt.registerSingleton<SessionProjectionRevisionRepository>(
          SessionProjectionRevisionRepository(state),
        );
        getIt.registerSingleton<AgentRuntimeService>(
          _TestRuntimeService(
            Config(),
            ProviderInstanceRepository.fromDatabase(state.db),
          ),
        );
        when(
          mockAgentRunner.prepareCompactionProviderSeed(
            runtimeSystemPrompt: anyNamed('runtimeSystemPrompt'),
          ),
        ).thenAnswer(
          (_) async => CompactionProviderSeed(
            projection: const [],
            tools: const [],
            options: const LLMRequestOptions(),
          ),
        );
      });

      test(
        'a failed cancel write keeps the owner for the Stop retry',
        () async {
          final summary = _GatedSummarizer();
          final coordinator =
              _coordinatorFor(
                    boundaries: boundaries,
                    state: state,
                    summarizer: summary,
                    flakyCancel: true,
                  )
                  as _FlakyCancelCoordinator;
          getIt.registerSingleton<CompactionCoordinator>(coordinator);

          final acks = <String>[];
          final responses = orchestrator.responses.listen((response) {
            final type = response.message.metadata?['canonical_event_type'];
            if (type != null) acks.add(type.toString());
          });
          addTearDown(responses.cancel);

          final pending = orchestrator.handleCompactCommand(
            sessionId: 'session-compact-queue',
            requestId: 'compact-retry-stop',
          );
          await gated.entered.future;
          gated.release.complete();
          await summary.entered.future;
          await pending;
          expect(
            boundaries.findStartedForSession('session-compact-queue'),
            isNotNull,
          );

          await expectLater(
            orchestrator.requestStop('session-compact-queue'),
            throwsA(isA<StateError>()),
          );
          await pump();

          expect(
            orchestrator.isSessionCompacting('session-compact-queue'),
            isTrue,
            reason: 'a failed cancel write keeps the exact owner mapped',
          );
          expect(
            boundaries.findStartedForSession('session-compact-queue'),
            isNotNull,
          );
          expect(acks, isNot(contains('stopped')));

          await orchestrator.requestStop('session-compact-queue');

          expect(
            orchestrator.isSessionCompacting('session-compact-queue'),
            isFalse,
          );
          expect(
            boundaries.findStartedForSession('session-compact-queue'),
            isNull,
          );
          expect(acks.where((type) => type == 'stopped').length, 1);

          summary.release.complete();
          await pump();

          expect(
            acks.where((type) => type == 'stopped').length,
            1,
            reason: 'the late provider finally settles nothing again',
          );
          expect(coordinator.cancelCalls, 2);
        },
      );

      test(
        'Stop settles without projecting and the late finally is a no-op',
        () async {
          final summary = _GatedSummarizer();
          getIt.registerSingleton<CompactionCoordinator>(
            _coordinatorFor(
              boundaries: boundaries,
              state: state,
              summarizer: summary,
            ),
          );
          // The claim projects once; a projection from Stop would throw here.
          final observed = _ObservedRuntimeStateRepository(
            state,
            throwOnCall: 2,
          );
          getIt.registerSingleton<PersistedRuntimeStateRepository>(observed);

          final pending = orchestrator.handleCompactCommand(
            sessionId: 'session-compact-queue',
            requestId: 'compact-settle-once',
          );
          await gated.entered.future;
          gated.release.complete();
          await summary.entered.future;
          await pending;
          final afterClaim = observed.observed.recomputes;

          await orchestrator.requestStop('session-compact-queue');

          expect(
            observed.observed.recomputes,
            afterClaim,
            reason: 'Stop clears and publishes without projecting the owner',
          );
          expect(
            orchestrator.isSessionCompacting('session-compact-queue'),
            isFalse,
          );
          expect(
            SessionExecutionSnapshotRepository(
              state,
            ).getSnapshot('session-compact-queue').state,
            SessionExecutionState.idle,
          );

          summary.release.complete();
          await pump();

          expect(
            observed.observed.recomputes,
            afterClaim,
            reason: 'the late provider finally finds no exact owner',
          );
          expect(
            boundaries.findStartedForSession('session-compact-queue'),
            isNull,
          );
        },
      );

      test(
        'a projection throw on release still drains the queued Send once',
        () async {
          final summary = _GatedSummarizer();
          getIt.registerSingleton<CompactionCoordinator>(
            _coordinatorFor(
              boundaries: boundaries,
              state: state,
              summarizer: summary,
            ),
          );
          final observed = _ObservedRuntimeStateRepository(
            state,
            throwOnCall: 2,
          );
          getIt.registerSingleton<PersistedRuntimeStateRepository>(observed);

          var sends = 0;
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
            sends += 1;
            return Stream.value('done');
          });

          final pending = orchestrator.handleCompactCommand(
            sessionId: 'session-compact-queue',
            requestId: 'compact-release-throw',
          );
          await gated.entered.future;
          gated.release.complete();
          await summary.entered.future;
          await pending;

          await orchestrator.handleEvent(
            GatewayEvent(
              sessionId: 'session-compact-queue',
              platformId: 'test-platform',
              message: Message(role: MessageRole.user, content: 'Behind owner'),
              turnRequest: AgentTurnRequest(
                sessionId: 'session-compact-queue',
                message: 'Behind owner',
                requestId: 'send-during-release',
              ),
            ),
          );
          expect(
            orchestrator.getQueuedEvents('session-compact-queue').length,
            1,
          );
          expect(sends, 0);

          summary.release.complete();
          await pump();

          expect(
            sends,
            1,
            reason: 'the finally drain survives the projection throw',
          );
          expect(
            orchestrator.getQueuedEvents('session-compact-queue'),
            isEmpty,
          );
          expect(observed.observed.recomputes, 2);
        },
      );
    });
  });
}

CompactionCoordinator _coordinatorFor({
  required CompactionBoundaryRepository boundaries,
  required AgentStateDatabase state,
  required CompactionSummarizer summarizer,
  bool flakyCancel = false,
}) {
  final engine = ContextCompactionEngine(summarizer: summarizer);
  final activation = CompactionActivationService(
    boundaries: boundaries,
    projectionRevisions: SessionProjectionRevisionRepository(state),
  );
  final projectionBuilder = ModelProjectionBuilder(
    sessions: SessionDB.fromState(state),
    boundaries: boundaries,
  );
  if (flakyCancel) {
    return _FlakyCancelCoordinator(
      engine: engine,
      boundaries: boundaries,
      activation: activation,
      projectionBuilder: projectionBuilder,
    );
  }
  return CompactionCoordinator(
    engine: engine,
    boundaries: boundaries,
    activation: activation,
    projectionBuilder: projectionBuilder,
  );
}

class _GatedSummarizer implements CompactionSummarizer {
  final entered = Completer<void>();
  final release = Completer<void>();

  @override
  Future<String> summarize({required String prompt}) async {
    entered.complete();
    await release.future;
    return 'synthetic summary';
  }
}

class _FlakyCancelCoordinator extends CompactionCoordinator {
  _FlakyCancelCoordinator({
    required super.engine,
    required super.boundaries,
    required super.activation,
    required super.projectionBuilder,
  });

  int cancelCalls = 0;

  @override
  void cancelClaimed(String compactionId) {
    cancelCalls += 1;
    if (cancelCalls == 1) {
      throw StateError('synthetic cancel failure');
    }
    super.cancelClaimed(compactionId);
  }
}

class _TestRuntimeService extends AgentRuntimeService {
  _TestRuntimeService(super.config, super.repo);

  @override
  RouteSignature resolveSignature({String? providerId, String? modelId}) {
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
}

class _ObservedExecutionState extends SessionExecutionStateCoordinator {
  _ObservedExecutionState({
    required this.database,
    required super.state,
    required super.workItems,
    required super.snapshots,
    this.throwOnCall,
  });

  final AgentStateDatabase database;
  final int? throwOnCall;
  int recomputes = 0;

  @override
  SessionExecutionSnapshotChange recompute(String sessionId) {
    recomputes += 1;
    if (recomputes == throwOnCall) {
      throw StateError('synthetic projection failure');
    }
    return super.recompute(sessionId);
  }
}

class _ObservedRuntimeStateRepository extends PersistedRuntimeStateRepository {
  _ObservedRuntimeStateRepository(AgentStateDatabase state, {int? throwOnCall})
    : this._(
        _ObservedExecutionState(
          database: state,
          state: state,
          workItems: SessionWorkItemRepository(state),
          snapshots: SessionExecutionSnapshotRepository(state),
          throwOnCall: throwOnCall,
        ),
      );

  _ObservedRuntimeStateRepository._(this.observed)
    : super.fromState(observed.database);

  final _ObservedExecutionState observed;

  @override
  SessionExecutionStateCoordinator get executionState => observed;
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
