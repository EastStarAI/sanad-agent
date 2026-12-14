import 'dart:async';

import 'package:mockito/mockito.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/evolution/title_service.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/runtime/local_runtime_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:test/test.dart';

import '../interfaces_test.mocks.dart';

/// Proves the ordering the title change is about: the placeholder is published
/// before anything else, the model title starts at admission — while the turn is
/// still running — and a long turn never gates it.
void main() {
  late MockAgentRunner mockAgentRunner;
  late MockSessionManager mockSessionManager;
  late MockSessionDB mockSessionDb;
  late MockTitleService mockTitleService;
  late SessionRunOrchestrator orchestrator;
  late Map<String, SessionState> rows;
  late Map<String, SessionTitleStatus> createdTitleStatuses;
  late List<GatewayResponse> responses;

  Future<void> pump() => Future<void>.delayed(const Duration(milliseconds: 50));

  void stubAgentRunner() {
    when(mockAgentRunner.registry).thenReturn(ToolsRegistry());
    when(mockAgentRunner.accumulatedUsage).thenReturn(const {});
    when(mockAgentRunner.lastUsage).thenReturn(const {});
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
      mockAgentRunner.configureRootMessageCommitted(any),
    ).thenReturn(null);
    when(mockAgentRunner.activeProviderInstanceId).thenReturn('provider-1');
  }

  void stubSessionManager() {
    when(mockSessionManager.db).thenReturn(mockSessionDb);
    when(mockSessionDb.saveSession(any)).thenAnswer((invocation) {
      final session = invocation.positionalArguments.first as SessionState;
      rows[session.sessionId] = session;
      createdTitleStatuses.putIfAbsent(
        session.sessionId,
        () => session.titleStatus,
      );
    });
    when(mockSessionManager.getSession(any)).thenAnswer(
      (invocation) => rows[invocation.positionalArguments.first as String],
    );
    when(mockSessionManager.getSessionRecord(any)).thenAnswer(
      (invocation) => rows[invocation.positionalArguments.first as String],
    );
    when(mockSessionManager.getMessages(any)).thenReturn(const []);
    when(mockSessionManager.getSessionMetadata(any)).thenReturn(null);
    when(mockSessionManager.saveSessionMetadata(any, any)).thenReturn(null);
    when(mockSessionManager.getInFlightSnapshot(any)).thenReturn(null);
    when(mockSessionManager.saveInFlightSnapshot(any, any)).thenReturn(null);
    when(mockSessionManager.hasInFlightSnapshot(any)).thenReturn(false);
    when(mockSessionManager.inFlightRunId(any)).thenReturn(null);
    when(mockSessionManager.clearInFlightSnapshot(any)).thenReturn(null);
    when(
      mockSessionManager.recordCanonicalUserMessageAccepted(any, any),
    ).thenReturn(null);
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
    when(
      mockSessionManager.updateSessionTitleIfCurrent(
        any,
        expectedTitle: anyNamed('expectedTitle'),
        title: anyNamed('title'),
      ),
    ).thenAnswer((invocation) {
      final sessionId = invocation.positionalArguments.first as String;
      final title = invocation.namedArguments[#title] as String;
      final current = rows[sessionId];
      if (current == null) return false;
      rows[sessionId] = SessionState(
        sessionId: current.sessionId,
        model: current.model,
        providerId: current.providerId,
        thinkingMode: current.thinkingMode,
        title: title,
        titleStatus: SessionTitleStatus.finalized,
        workspaceId: current.workspaceId,
        createdAt: current.createdAt,
        updatedAt: DateTime.now(),
      );
      return true;
    });
  }

  setUp(() {
    getIt.allowReassignment = true;
    rows = {};
    createdTitleStatuses = {};
    responses = [];
    mockAgentRunner = MockAgentRunner();
    mockSessionManager = MockSessionManager();
    mockSessionDb = MockSessionDB();
    mockTitleService = MockTitleService();
    stubAgentRunner();
    stubSessionManager();

    getIt.registerSingleton<SessionManager>(mockSessionManager);
    getIt.registerSingleton<TitleService>(mockTitleService);
    getIt.registerSingleton<LocalWorkspaceRuntimeService>(
      LocalWorkspaceRuntimeService(
        sanadHomePath: '/tmp/sanad-title-admission-test',
        currentWorkingDirectory: '/tmp/sanad-title-admission-test',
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
    orchestrator.responses.listen(responses.add);
  });

  tearDown(() async {
    await getIt.reset();
  });

  test('publishes the placeholder first and starts the title mid-turn', () async {
    final stream = StreamController<String>();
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
    ).thenAnswer((_) => stream.stream);
    var titleRequests = 0;
    when(
      mockTitleService.generateTitle(
        sessionId: 'admission-session',
        openingMessage: anyNamed('openingMessage'),
      ),
    ).thenAnswer((_) async {
      titleRequests++;
      return (
        title: 'Upgrade the pending title',
        outcome: TitleAttemptOutcome.generated,
        providerInstanceId: 'provider-1',
      );
    });

    final turn = orchestrator.handleEvent(
      GatewayEvent(
        sessionId: 'admission-session',
        platformId: 'test-platform',
        message: Message(
          role: MessageRole.user,
          content: 'the pending title needs an upgrade',
        ),
        turnRequest: AgentTurnRequest(
          sessionId: 'admission-session',
          message: 'the pending title needs an upgrade',
          requestId: 'admission-request',
          providerInstanceId: 'provider-1',
          model: 'deepseek-v4.1-flash',
        ),
      ),
    );
    await pump();

    // The placeholder is the published creation projection, and it is pending.
    expect(responses, isNotEmpty);
    final createdIndex = responses.indexWhere(
      (response) => response.isSessionCreated,
    );
    expect(createdIndex, isNonNegative);
    expect(
      responses[createdIndex].message.content,
      'the pending title needs an upgrade',
    );
    // The row this projection published was pending at creation time.
    expect(
      createdTitleStatuses['admission-session'],
      SessionTitleStatus.pending,
    );

    // The title request was made while the turn was still running, and its
    // session_updated arrived before the turn's terminal answer.
    expect(titleRequests, 1);
    expect(
      responses.where((response) => response.isSessionUpdated),
      hasLength(1),
    );
    final updatedIndex = responses.indexWhere(
      (response) => response.isSessionUpdated,
    );
    expect(updatedIndex, greaterThan(createdIndex));
    expect(
      responses.where(
        (response) => response.message.content == 'The completed answer.',
      ),
      isEmpty,
    );
    expect(rows['admission-session']?.title, 'Upgrade the pending title');

    stream.add('The completed answer.');
    await stream.close();
    await turn;

    final terminalIndex = responses.indexWhere(
      (response) => response.message.content == 'The completed answer.',
    );
    expect(terminalIndex, greaterThan(updatedIndex));
    // Exactly one title request for the whole turn.
    expect(titleRequests, 1);
  });

  test('a long tool-heavy turn does not gate the title', () async {
    final stream = StreamController<String>();
    dynamic onToolEvent;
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
    ).thenAnswer((invocation) {
      onToolEvent = invocation.namedArguments[#onToolEvent];
      return stream.stream;
    });
    final titleGate = Completer<void>();
    when(
      mockTitleService.generateTitle(
        sessionId: 'tool-session',
        openingMessage: anyNamed('openingMessage'),
      ),
    ).thenAnswer((_) async {
      await titleGate.future;
      return (
        title: 'Long tool heavy turn',
        outcome: TitleAttemptOutcome.generated,
        providerInstanceId: 'provider-1',
      );
    });

    final turn = orchestrator.handleEvent(
      GatewayEvent(
        sessionId: 'tool-session',
        platformId: 'test-platform',
        message: Message(
          role: MessageRole.user,
          content: 'run the whole test suite and fix everything',
        ),
        turnRequest: AgentTurnRequest(
          sessionId: 'tool-session',
          message: 'run the whole test suite and fix everything',
          requestId: 'tool-request',
          providerInstanceId: 'provider-1',
          model: 'deepseek-v4.1-flash',
        ),
      ),
    );
    await pump();

    // A long tool-heavy turn: several tools run while the model output stalls.
    await onToolEvent(
      toolName: 'shell_execute',
      input: 'fvm dart test',
      isError: false,
      isStart: true,
      output: null,
    );
    await pump();
    expect(
      responses.where((response) => response.isSessionUpdated),
      isEmpty,
    );
    titleGate.complete();
    await pump();

    // The title landed while the tools were still running.
    expect(
      responses.where((response) => response.isSessionUpdated),
      hasLength(1),
    );
    expect(rows['tool-session']?.title, 'Long tool heavy turn');
    expect(stream.isClosed, isFalse);

    await onToolEvent(
      toolName: 'shell_execute',
      input: 'fvm dart test',
      isError: false,
      isStart: false,
      output: 'All tests passed.',
    );
    stream.add('Everything passes now.');
    await stream.close();
    await turn;

    expect(
      responses
          .where(
            (response) =>
                response.isComplete &&
                !response.isSessionUpdated &&
                !response.isSessionCreated,
          )
          .last
          .message
          .content,
      contains('Everything passes now.'),
    );
  });
}

class _NoopMcpRuntimeManager extends McpRuntimeManager {
  _NoopMcpRuntimeManager()
    : super(settingsStore: const SanadSettingsStore(homeDirectoryPath: '/tmp'));

  @override
  Future<List<LocalToolSpec>> listToolSpecs({String? workspacePath}) async {
    return const [];
  }
}
