import 'dart:async';

import 'package:mockito/annotations.dart';
import 'package:mockito/mockito.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/compaction/compaction.dart';
import 'package:sanad_agent/engine/context/context_compaction_engine.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/evolution/title_service.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/runtime/local_runtime_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/manual_compaction_reservation.dart';
import 'package:sanad_agent/interfaces/runtime/session_compact_admission.dart';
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

  test('drains two queued messages FIFO after compaction barrier clears', () async {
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
    expect(calls, 2, reason: 'the second message runs after the first closes');

    second.complete('done');
  });

  group('manual compaction reservation', () {
    late Map<String, ManualCompactionReservation> owners;
    late Map<String, Future<void>> tails;
    late int drains;
    late bool busy;
    late Object? revision;
    late int prepareCalls;
    late int runCalls;

    Future<T> serialize<T>(String sessionId, Future<T> Function() action) {
      final previous = tails[sessionId];
      final completer = Completer<void>();
      tails[sessionId] = completer.future;
      return () async {
        if (previous != null) {
          try {
            await previous;
          } catch (_) {}
        }
        try {
          return await action();
        } finally {
          completer.complete();
        }
      }();
    }

    SessionCompactAdmission admission({
      required Completer<void> prepareLatch,
      required Future<CompactionOutcome?> Function(
        CompactionEngineRequest request, {
        void Function()? onClaimed,
      })
      run,
    }) => SessionCompactAdmission(
      owners: owners,
      isSessionBusy: (_) => busy,
      pinInput: (_) => revision,
      isInputCurrent: (_, pinned) => pinned == revision,
      serializeOperation: serialize,
      drainNextQueuedEvent: (_) => drains++,
      prepare:
          ({
            required sessionId,
            required compactionId,
            required cancellationScope,
          }) async {
            prepareCalls++;
            await prepareLatch.future;
            return _engineRequest(
              sessionId: sessionId,
              compactionId: compactionId,
            );
          },
      runCompaction: run,
      hasStartedRow: (_) => false,
      isAvailable: () => true,
    );

    setUp(() {
      owners = {};
      tails = {};
      drains = 0;
      busy = false;
      revision = 1;
      prepareCalls = 0;
      runCalls = 0;
    });

    test('Send is served while preparation is blocked and a duplicate '
        '/compact is busy with no second preparation', () async {
      final prepareLatch = Completer<void>();
      final admissionUnderTest = admission(
        prepareLatch: prepareLatch,
        run: (request, {onClaimed}) async {
          runCalls++;
          onClaimed?.call();
          return null;
        },
      );

      final first = admissionUnderTest.admit(
        sessionId: 'session-manual',
        requestId: 'compact-1',
      );
      await Future<void>.delayed(Duration.zero);
      expect(prepareCalls, 1);
      expect(owners.containsKey('session-manual'), isTrue);

      // A Send (and any other chain user) settles although preparation runs.
      final send = serialize(
        'session-manual',
        () async => 'send-settled',
      ).timeout(const Duration(seconds: 1));

      final duplicate = await admissionUnderTest.admit(
        sessionId: 'session-manual',
        requestId: 'compact-2',
      );
      expect(duplicate['outcome'], 'compaction_in_progress');
      expect(prepareCalls, 1);

      expect(await send, 'send-settled');
      prepareLatch.complete();
      expect((await first)['outcome'], 'accepted');
      expect(runCalls, 1);
    });

    test('an immediate Send before claim refuses the reservation', () async {
      final prepareLatch = Completer<void>();
      final admissionUnderTest = admission(
        prepareLatch: prepareLatch,
        run: (request, {onClaimed}) async {
          runCalls++;
          return null;
        },
      );
      final first = admissionUnderTest.admit(
        sessionId: 'session-manual',
        requestId: 'compact-1',
      );
      await Future<void>.delayed(Duration.zero);
      busy = true;
      prepareLatch.complete();
      expect((await first)['outcome'], 'session_busy');
      expect(runCalls, 0);
      expect(owners, isEmpty);
    });

    test('a changed pinned input is a no-op at claim', () async {
      final prepareLatch = Completer<void>();
      final admissionUnderTest = admission(
        prepareLatch: prepareLatch,
        run: (request, {onClaimed}) async {
          runCalls++;
          return null;
        },
      );
      final first = admissionUnderTest.admit(
        sessionId: 'session-manual',
        requestId: 'compact-1',
      );
      await Future<void>.delayed(Duration.zero);
      revision = 2;
      prepareLatch.complete();
      expect((await first)['outcome'], 'no_op');
      expect(runCalls, 0);
    });

    test('a Stop before claim leaves no row and no accepted id', () async {
      final prepareLatch = Completer<void>();
      final admissionUnderTest = admission(
        prepareLatch: prepareLatch,
        run: (request, {onClaimed}) async {
          runCalls++;
          return null;
        },
      );
      final first = admissionUnderTest.admit(
        sessionId: 'session-manual',
        requestId: 'compact-1',
      );
      await Future<void>.delayed(Duration.zero);
      owners['session-manual']!.requestStop();
      prepareLatch.complete();
      final result = await first;
      expect(result['outcome'], 'no_op');
      expect(result.containsKey('compaction_id'), isFalse);
      expect(runCalls, 0);
    });

    test('the accepted id is answered after the claim and before summary '
        'I/O, and the terminal releases once', () async {
      final prepareLatch = Completer<void>();
      final summaryLatch = Completer<void>();
      final admissionUnderTest = admission(
        prepareLatch: prepareLatch,
        run: (request, {onClaimed}) async {
          runCalls++;
          onClaimed?.call();
          await summaryLatch.future;
          return null;
        },
      );
      final first = admissionUnderTest.admit(
        sessionId: 'session-manual',
        requestId: 'compact-1',
      );
      prepareLatch.complete();
      final result = await first.timeout(const Duration(seconds: 1));
      expect(result['outcome'], 'accepted');
      expect(result['compaction_id'], isNotEmpty);
      expect(runCalls, 1);
      expect(summaryLatch.isCompleted, isFalse);
      expect(drains, 0);
      expect(
        owners.containsKey('session-manual'),
        isTrue,
        reason: 'the reply does not release the owner; the terminal does',
      );

      summaryLatch.complete();
      await pump();
      expect(owners, isEmpty);
      expect(drains, 1);
    });
  });
}

CompactionEngineRequest _engineRequest({
  required String sessionId,
  required String compactionId,
}) => CompactionEngineRequest(
  compactionId: compactionId,
  sessionId: sessionId,
  trigger: CompactionTrigger.manual,
  sourceRevision: const CompactionHistoryRevision(1),
  routeSignature: const RouteSignature(
    providerInstanceId: 'provider',
    templateId: 'template',
    protocol: 'openai',
    normalizedBaseUrl: 'http://127.0.0.1',
    modelId: 'mock/gpt',
    configRevision: 1,
    credentialRevision: 1,
  ),
  contextWindowTokens: 128000,
  timeline: const [],
  systemPrompt: '',
  runtimeContext: '',
  toolSchemas: const [],
  providerTools: const [],
  providerRequestOptions: const LLMRequestOptions(),
  projectionRevision: 1,
  targetRequestTokens: 1000,
  thresholdRatio: 0.8,
);

class _NoopMcpRuntimeManager extends McpRuntimeManager {
  _NoopMcpRuntimeManager()
    : super(settingsStore: const SanadSettingsStore(homeDirectoryPath: '/tmp'));

  @override
  Future<List<LocalToolSpec>> listToolSpecs({String? workspacePath}) async {
    return const [];
  }
}
