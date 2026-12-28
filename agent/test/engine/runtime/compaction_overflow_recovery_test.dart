import 'dart:io';

import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/agent_response.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/capabilities/models/tool_schema.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_rate_limiter.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_failure_reason.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_notice.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_exception.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/core/sanad_home/sanad_home_bootstrap.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_http_exception.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/compaction/compaction.dart';
import 'package:sanad_agent/engine/context/context.dart';
import 'package:sanad_agent/engine/runtime/compaction_coordinator.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/evolution/attachments/attachment_store.dart';
import 'package:sanad_agent/evolution/compaction/compaction_activation_service.dart';
import 'package:sanad_agent/evolution/compaction/model_projection_builder.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/compaction_boundary_repository.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/db/session_history_revision_repository.dart';
import 'package:sanad_agent/evolution/db/session_projection_revision_repository.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:test/test.dart';

class _OverflowAdapter implements LLMAdapter {
  _OverflowAdapter({this.contextLimit = 4_096});

  final int contextLimit;

  @override
  Future<int> getContextLimit([String? modelOverride]) async => contextLimit;

  @override
  Future<List<ModelOption>> getAvailableModels() async => const [];

  @override
  Future<AgentResponse> generateResponse(
    List<Message> history, {
    List<ToolSchema>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async {
    throw UnsupportedError('not used');
  }

  @override
  Stream<AgentResponse> generateStream(
    List<Message> history, {
    List<ToolSchema>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async* {
    throw UnsupportedError('not used');
  }
}

/// Models the adapter returning a termination for the owning scope: the
/// production summarizer converts it into [CompactionCancelled].
class _CancelledSummarizer
    implements CompactionSummarizer, ProviderProjectionCompactionSummarizer {
  @override
  Future<String> summarize({required String prompt}) async =>
      throw const CompactionCancelled();

  @override
  Future<CompactionProviderResult> summarizeProvider(
    CompactionProviderRequest request,
  ) async => throw const CompactionCancelled();
}

/// Models Stop winning the terminal while an overflow pass is in flight: the
/// coordinator reports the committed cancelled operation.
class _CancelledOutcomeCoordinator extends CompactionCoordinator {
  _CancelledOutcomeCoordinator({
    required super.engine,
    required super.boundaries,
    required super.activation,
    required super.projectionBuilder,
  });

  int calls = 0;

  @override
  Future<CompactionOutcome?> runCompaction({
    required CompactionEngineRequest request,
    bool force = false,
    void Function()? onClaimed,
  }) async {
    calls++;
    return CompactionOutcome.cancelled(
      compactionId: 'overflow',
      trigger: CompactionTrigger.overflow,
    );
  }
}

class _FakeRuntimeService extends AgentRuntimeService {
  _FakeRuntimeService(super.config, super.repo);

  LLMAdapter? turnAdapter;

  @override
  LLMAdapter adapterForTurn(
    RouteSignature signature, {
    required String sessionId,
    String? requestId,
    String? runId,
    String? workItemId,
    int? generation,
    String? compactionId,
  }) =>
      turnAdapter ??
      super.adapterForTurn(
        signature,
        sessionId: sessionId,
        requestId: requestId,
        runId: runId,
        workItemId: workItemId,
        generation: generation,
        compactionId: compactionId,
      );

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

class _CapturingProviderSummarizer
    implements CompactionSummarizer, ProviderProjectionCompactionSummarizer {
  CompactionProviderRequest? request;

  @override
  Future<String> summarize({required String prompt}) =>
      throw UnsupportedError('provider projection expected');

  @override
  Future<CompactionProviderResult> summarizeProvider(
    CompactionProviderRequest request,
  ) async {
    this.request = request;
    return const CompactionProviderResult(
      content:
          '{"schemaVersion":1,"currentGoal":"recover from overflow","latestUserRequest":"الطلب الفاشل","successCriteria":"success","constraints":"none","completedWork":"none","activeState":"recovering","criticalContext":"الطلب الفاشل","decisions":"none","blockers":"overflow","filesAndPaths":"none","pendingAsks":"الطلب الفاشل","remainingWork":"retry once"}',
      usage: {'prompt_tokens': 1000, 'completion_tokens': 100},
      duration: Duration(milliseconds: 1),
    );
  }
}

void main() {
  late AgentStateDatabase state;
  late SessionDB sessions;
  late SessionManager sessionManager;
  late CompactionBoundaryRepository boundaries;
  late List<CompactionTrigger> triggers;
  late AgentRunner runner;
  late Directory sanadHome;

  setUp(() async {
    sanadHome = Directory.systemTemp.createTempSync('compaction_overflow_');
    setSanadHomeOverride(sanadHome.path);
    await SanadHomeBootstrap.identity().prepare();
    getIt.allowReassignment = true;
    state = AgentStateDatabase.inMemory();
    getIt.registerSingleton<AgentStateDatabase>(state);
    SessionManager.resetForTesting();
    sessionManager = SessionManager();
    sessions = sessionManager.db;
    boundaries = CompactionBoundaryRepository(
      state,
      SessionHistoryRevisionRepository(state),
    );
    triggers = [];
    final activation = CompactionActivationService(
      boundaries: boundaries,
      projectionRevisions: SessionProjectionRevisionRepository(state),
    );
    getIt.registerSingleton<CompactionCoordinator>(
      CompactionCoordinator(
        engine: ContextCompactionEngine(
          summarizer: StructuredCompactionSummarizer(),
        ),
        boundaries: boundaries,
        activation: activation,
        projectionBuilder: ModelProjectionBuilder(
          sessions: sessions,
          boundaries: boundaries,
        ),
        onLifecycleEvent: (event) => triggers.add(event.trigger),
      ),
    );
    getIt.registerSingleton<ModelProjectionBuilder>(
      ModelProjectionBuilder(sessions: sessions, boundaries: boundaries),
    );
    getIt.registerSingleton<SessionHistoryRevisionRepository>(
      SessionHistoryRevisionRepository(state),
    );
    getIt.registerSingleton<SessionProjectionRevisionRepository>(
      SessionProjectionRevisionRepository(state),
    );
    final repo = ProviderInstanceRepository.fromDatabase(state.db);
    getIt.registerSingleton<ProviderInstanceRepository>(repo);
    getIt.registerSingleton<ProviderRateLimiter>(ProviderRateLimiter());
    getIt.registerSingleton<RuntimeRecoveryService>(
      RuntimeRecoveryService(repo, getIt<ProviderRateLimiter>()),
    );
    getIt.registerSingleton<Config>(Config());
    getIt.registerSingleton<AgentRuntimeService>(
      _FakeRuntimeService(Config(), repo),
    );

    final now = DateTime.utc(2026, 8, 29);
    sessions.saveSession(
      SessionState(
        sessionId: 'session-overflow',
        model: 'gpt-4o',
        createdAt: now,
        updatedAt: now,
        lastUserMessageAt: now,
      ),
    );
    sessions.replaceMessages('session-overflow', [
      Message(role: MessageRole.user, content: 'goal: recover from overflow'),
      for (var i = 0; i < 20; i++)
        Message(role: MessageRole.user, content: 'filler $i ${'x' * 200}'),
    ]);

    runner = AgentRunner(
      _OverflowAdapter(),
      ToolsRegistry(),
      sessionManager,
      existingSessionId: 'session-overflow',
    );
  });

  tearDown(() async {
    SessionManager.resetForTesting();
    await getIt.reset();
    state.dispose();
    setSanadHomeOverride(null);
    sanadHome.deleteSync(recursive: true);
  });

  test('recovers once from context overflow before stream starts', () async {
    final recovered = await runner.debugTryOverflowCompactionRecovery(
      error: const LlmHttpException(
        statusCode: 400,
        body: 'maximum context length exceeded',
        headers: {},
        operation: 'chat.completions',
      ),
      providerInstanceId: 'provider-1',
      modelId: 'gpt-4o',
    );

    expect(
      recovered,
      isTrue,
      reason: boundaries
          .listLifecycleForSession('session-overflow')
          .map((operation) => operation.failureReason)
          .toList()
          .toString(),
    );
    expect(triggers, contains(CompactionTrigger.overflow));
  });

  test(
    'overflow compaction reuses the exact failed provider projection',
    () async {
      final summarizer = _CapturingProviderSummarizer();
      // Task 106 G7: the overflow path must carry the verified attachment
      // store and the resolved route context without losing any option.
      final attachmentStore = AttachmentStore(state, stateHome: sanadHome.path);
      await attachmentStore.initialize();
      getIt.registerSingleton<AttachmentStore>(attachmentStore);
      getIt.registerSingleton<CompactionCoordinator>(
        CompactionCoordinator(
          engine: ContextCompactionEngine(summarizer: summarizer),
          boundaries: boundaries,
          activation: CompactionActivationService(
            boundaries: boundaries,
            projectionRevisions: getIt<SessionProjectionRevisionRepository>(),
          ),
          projectionBuilder: getIt<ModelProjectionBuilder>(),
        ),
      );
      final failedProjection = [
        Message(role: MessageRole.system, content: 'نفس النظام'),
        Message(role: MessageRole.user, content: 'الطلب الفاشل'),
      ];
      final recovered = await runner.debugTryOverflowCompactionRecovery(
        error: const LlmHttpException(
          statusCode: 400,
          body: 'maximum context length exceeded',
          headers: {},
          operation: 'chat.completions',
        ),
        providerInstanceId: 'provider-1',
        modelId: 'gpt-4o',
        failedProviderProjection: failedProjection,
      );

      expect(recovered, isTrue);
      expect(summarizer.request, isNotNull);
      expect(summarizer.request!.baseProjection, hasLength(2));
      expect(
        identical(
          summarizer.request!.baseProjection.last,
          failedProjection.last,
        ),
        isTrue,
      );
      final options = summarizer.request!.options;
      expect(options.sessionId, 'session-overflow');
      expect(options.providerInstanceId, 'provider-1');
      expect(options.requestId, startsWith('compaction:overflow:'));
      expect(options.attachmentStore, same(attachmentStore));
      expect(options.routeCapabilityProfile, isNotNull);
    },
  );

  test(
    'an adapter-returned cancellation exits before retry or failure',
    () async {
      getIt.registerSingleton<CompactionCoordinator>(
        CompactionCoordinator(
          engine: ContextCompactionEngine(
            summarizer: _CancelledSummarizer(),
          ),
          boundaries: boundaries,
          activation: CompactionActivationService(
            boundaries: boundaries,
            projectionRevisions: getIt<SessionProjectionRevisionRepository>(),
          ),
          projectionBuilder: getIt<ModelProjectionBuilder>(),
          onLifecycleEvent: (event) => triggers.add(event.trigger),
        ),
      );

      await expectLater(
        runner.debugTryOverflowCompactionRecovery(
          error: const LlmHttpException(
            statusCode: 400,
            body: 'maximum context length exceeded',
            headers: {},
            operation: 'chat.completions',
          ),
          providerInstanceId: 'provider-1',
          modelId: 'gpt-4o',
          failedProviderProjection: [
            Message(role: MessageRole.system, content: 'system'),
            Message(role: MessageRole.user, content: 'the failed request'),
          ],
        ),
        throwsA(isA<RuntimeRecoveryCancelled>()),
      );
      expect(
        boundaries
            .listLifecycleForSession('session-overflow')
            .where((operation) => operation.status == CompactionStatus.failed),
        isEmpty,
        reason: 'a cancellation is never closed as a failure',
      );
    },
  );

  test(
    'a cancelled overflow outcome exits before retry or failure',
    () async {
      final coordinator = _CancelledOutcomeCoordinator(
        engine: ContextCompactionEngine(
          summarizer: StructuredCompactionSummarizer(),
        ),
        boundaries: boundaries,
        activation: CompactionActivationService(
          boundaries: boundaries,
          projectionRevisions: getIt<SessionProjectionRevisionRepository>(),
        ),
        projectionBuilder: getIt<ModelProjectionBuilder>(),
      );
      getIt.registerSingleton<CompactionCoordinator>(coordinator);

      await expectLater(
        runner.debugTryOverflowCompactionRecovery(
          error: const LlmHttpException(
            statusCode: 400,
            body: 'maximum context length exceeded',
            headers: {},
            operation: 'chat.completions',
          ),
          providerInstanceId: 'provider-1',
          modelId: 'gpt-4o',
          failedProviderProjection: [
            Message(role: MessageRole.system, content: 'system'),
            Message(role: MessageRole.user, content: 'the failed request'),
          ],
        ),
        throwsA(isA<RuntimeRecoveryCancelled>()),
      );
      expect(coordinator.calls, 1);
    },
  );

  test('a completed overflow compaction starts the automatic compaction '
      'cooldown', () async {
    const overflowError = LlmHttpException(
      statusCode: 400,
      body: 'maximum context length exceeded',
      headers: {},
      operation: 'chat.completions',
    );
    final adapter = _OverflowAdapter(contextLimit: 400_000);
    (getIt<AgentRuntimeService>() as _FakeRuntimeService).turnAdapter = adapter;
    final cooldownRunner = AgentRunner(
      adapter,
      ToolsRegistry(),
      sessionManager,
      existingSessionId: 'session-overflow',
    );

    final recovered = await cooldownRunner.debugTryOverflowCompactionRecovery(
      error: overflowError,
      providerInstanceId: 'provider-1',
      modelId: 'gpt-4o',
    );
    expect(recovered, isTrue);
    expect(boundaries.listLifecycleForSession('session-overflow'), hasLength(1));

    final prospective = cooldownRunner.buildEffectiveHistory();
    cooldownRunner.debugSetConfirmedInputUsageBaseline(
      ConfirmedInputUsageBaseline(
        routeSignature: getIt<AgentRuntimeService>().resolveSignature(
          providerId: 'provider-1',
          modelId: 'gpt-4o',
        ),
        inputTokens: 370_000,
        conversationMessages: prospective,
        systemPrompt: '',
        runtimeContext: '',
        toolSchemas: [
          for (final schema in cooldownRunner.registry.payloadSchemas)
            schema.toJson(),
        ],
      ),
    );

    getIt.registerSingleton<ContextCompactionEngine>(
      ContextCompactionEngine(summarizer: StructuredCompactionSummarizer()),
    );
    await cooldownRunner.debugPrepareProviderHistory();

    final pressure = cooldownRunner.debugLastPreflightPressure;
    expect(pressure?.exceedsThreshold, isTrue, reason: '$pressure');
    expect(
      pressure!.estimatedRequestTokens,
      lessThanOrEqualTo(pressure.effectiveInputBudget),
    );
    expect(
      boundaries.listLifecycleForSession('session-overflow'),
      hasLength(1),
      reason: 'the cooldown must block a second automatic compaction right '
          'after an overflow compaction',
    );
  });

  test('does not retry overflow compaction twice', () async {
    await runner.debugTryOverflowCompactionRecovery(
      error: const LlmHttpException(
        statusCode: 400,
        body: 'maximum context length exceeded',
        headers: {},
        operation: 'chat.completions',
      ),
      providerInstanceId: 'provider-1',
      modelId: 'gpt-4o',
    );
    triggers.clear();

    final second = await runner.debugTryOverflowCompactionRecovery(
      error: const LlmHttpException(
        statusCode: 400,
        body: 'maximum context length exceeded',
        headers: {},
        operation: 'chat.completions',
      ),
      providerInstanceId: 'provider-1',
      modelId: 'gpt-4o',
    );

    expect(second, isFalse);
    expect(triggers, isEmpty);
  });

  test(
    'a promoted batch step stops on hard overflow instead of re-compacting',
    () async {
      final before = sessions.getMessages('session-overflow');
      runner.compactionOrchestrator.armPromotedBatchContinuation();
      expect(runner.compactionOrchestrator.takePromotedBatchStep(), isTrue);

      final recovered = await runner.debugTryOverflowCompactionRecovery(
        error: const LlmHttpException(
          statusCode: 400,
          body: 'maximum context length exceeded',
          headers: {},
          operation: 'chat.completions',
        ),
        providerInstanceId: 'provider-1',
        modelId: 'gpt-4o',
      );

      expect(recovered, isFalse);
      expect(triggers, isEmpty, reason: 'hard overflow must not re-enter compaction');
      final notice = getIt<RuntimeRecoveryService>().activeNotice(
        'session-overflow',
      );
      expect(notice?.reason, RuntimeFailureReason.contextOverflow);
      expect(notice?.status, RuntimeNoticeStatus.fatal);
      expect(
        notice?.actions,
        contains(RuntimeNoticeAction.changeProvider),
        reason: 'the existing overflow surface keeps its route action',
      );
      expect(
        boundaries.listLifecycleForSession('session-overflow'),
        isEmpty,
        reason: 'no summary may be started for the promoted attempt',
      );
      expect(
        sessions.getMessages('session-overflow'),
        hasLength(before.length),
        reason: 'the boundary and the promoted content stay intact',
      );

      expect(runner.compactionOrchestrator.takePromotedBatchStep(), isFalse);
      final recoveredNext = await runner.debugTryOverflowCompactionRecovery(
        error: const LlmHttpException(
          statusCode: 400,
          body: 'maximum context length exceeded',
          headers: {},
          operation: 'chat.completions',
        ),
        providerInstanceId: 'provider-1',
        modelId: 'gpt-4o',
      );

      expect(recoveredNext, isTrue);
      expect(triggers, contains(CompactionTrigger.overflow));
    },
  );

  test(
    'skips overflow compaction after visible stream output started',
    () async {
      final recovered = await runner.debugTryOverflowCompactionRecovery(
        error: const LlmHttpException(
          statusCode: 400,
          body: 'maximum context length exceeded',
          headers: {},
          operation: 'chat.completions',
        ),
        providerInstanceId: 'provider-1',
        modelId: 'gpt-4o',
        streamStarted: true,
      );

      expect(recovered, isFalse);
      expect(triggers, isEmpty);
    },
  );
}
