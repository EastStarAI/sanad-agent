import 'dart:async';

import 'package:mockito/mockito.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/user_attachment.dart';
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
import '../../support/isolated_sanad_test_home.dart';

/// Proves the ordering the title change is about: the placeholder is published
/// before anything else, the model title starts on the admitted turn's first
/// stream signal — while the turn is still running — and a long turn never
/// gates it. Every assertion is synchronized on an event, not on a delay.
void main() {
  useIsolatedSanadTestHome();
  late MockAgentRunner mockAgentRunner;
  late MockSessionManager mockSessionManager;
  late MockSessionDB mockSessionDb;
  late MockTitleService mockTitleService;
  late SessionRunOrchestrator orchestrator;
  late Map<String, SessionState> rows;
  late Map<String, SessionTitleStatus> createdTitleStatuses;
  late List<GatewayResponse> responses;

  /// Completes when the orchestrator publishes a response matching [test].
  Completer<GatewayResponse> completesWhen(
    bool Function(GatewayResponse response) test,
  ) {
    final completer = Completer<GatewayResponse>();
    final subscription = orchestrator.responses.listen((response) {
      if (!completer.isCompleted && test(response)) {
        completer.complete(response);
      }
    });
    addTearDown(subscription.cancel);
    return completer;
  }

  Completer<GatewayResponse> terminalContaining(String text) => completesWhen(
    (response) =>
        response.isComplete &&
        !response.isSessionCreated &&
        !response.isSessionUpdated &&
        response.message.role == MessageRole.assistant &&
        (response.message.content ?? '').contains(text),
  );

  final terminalTimeout = const Duration(seconds: 5);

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
    when(mockAgentRunner.configureRootMessageCommitted(any)).thenReturn(null);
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
    when(
      mockSessionManager.latestActiveDurableMessage(
        sessionId: anyNamed('sessionId'),
        role: anyNamed('role'),
        requestId: anyNamed('requestId'),
        runId: anyNamed('runId'),
      ),
    ).thenReturn(null);
    when(mockSessionManager.latestActiveTurnId(any)).thenReturn(null);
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
    when(mockTitleService.titleAttempts).thenReturn(TitleAttemptGate());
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

  test(
    'publishes the placeholder first and starts the title on the first chunk',
    () async {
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
      final created = completesWhen((response) => response.isSessionCreated);
      final updated = completesWhen((response) => response.isSessionUpdated);
      final terminal = terminalContaining('The completed answer.');
      final titleRequested = Completer<void>();
      var titleRequests = 0;
      String? titleOpener;
      when(
        mockTitleService.generateTitle(
          sessionId: 'admission-session',
          openingMessage: anyNamed('openingMessage'),
        ),
      ).thenAnswer((invocation) async {
        titleRequests++;
        titleOpener =
            (invocation.namedArguments[#openingMessage] as Message).content;
        if (!titleRequested.isCompleted) titleRequested.complete();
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

      // The placeholder is the published creation projection, and it is pending.
      final createdResponse = await created.future.timeout(terminalTimeout);
      expect(
        createdResponse.message.content,
        'the pending title needs an upgrade',
      );
      // The row this projection published was pending at creation time.
      expect(
        createdTitleStatuses['admission-session'],
        SessionTitleStatus.pending,
      );
      // No title request before the turn's own stream has produced a signal.
      expect(titleRequests, 0);

      // The first stream signal starts the model title while the turn runs.
      stream.add('The completed answer.');
      await titleRequested.future.timeout(terminalTimeout);
      final updatedResponse = await updated.future.timeout(terminalTimeout);
      expect(updatedResponse.isSessionUpdated, isTrue);
      expect(titleOpener, 'the pending title needs an upgrade');
      expect(rows['admission-session']?.title, 'Upgrade the pending title');
      // The turn has not finished: its terminal answer is still unpublished.
      expect(terminal.isCompleted, isFalse);

      await stream.close();
      await turn;
      final terminalResponse = await terminal.future.timeout(terminalTimeout);
      expect(
        terminalResponse.message.content,
        contains('The completed answer.'),
      );
      // Exactly one title request for the whole turn.
      expect(titleRequests, 1);
    },
  );

  test('a long tool-heavy turn does not gate the title', () async {
    final stream = StreamController<String>();
    final streamAttached = Completer<void>();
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
      if (!streamAttached.isCompleted) streamAttached.complete();
      return stream.stream;
    });
    final created = completesWhen((response) => response.isSessionCreated);
    final updated = completesWhen((response) => response.isSessionUpdated);
    final terminal = terminalContaining('Everything passes now.');
    final titleRequested = Completer<void>();
    var titleRequests = 0;
    final titleGate = Completer<void>();
    when(
      mockTitleService.generateTitle(
        sessionId: 'tool-session',
        openingMessage: anyNamed('openingMessage'),
      ),
    ).thenAnswer((_) async {
      titleRequests++;
      if (!titleRequested.isCompleted) titleRequested.complete();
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
    await created.future.timeout(terminalTimeout);
    await streamAttached.future.timeout(terminalTimeout);
    expect(titleRequests, 0);

    // A long tool-heavy turn: the first tool event is the turn's first signal,
    // so the title request starts there while the model output stalls.
    await onToolEvent(
      toolName: 'shell_execute',
      input: 'fvm dart test',
      isError: false,
      isStart: true,
      output: null,
    );
    await titleRequested.future.timeout(terminalTimeout);
    expect(updated.isCompleted, isFalse);
    titleGate.complete();
    await updated.future.timeout(terminalTimeout);

    // The title landed while the tools were still running.
    expect(rows['tool-session']?.title, 'Long tool heavy turn');
    expect(stream.isClosed, isFalse);
    expect(terminal.isCompleted, isFalse);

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

    final terminalResponse = await terminal.future.timeout(terminalTimeout);
    expect(
      terminalResponse.message.content,
      contains('Everything passes now.'),
    );
    // Later stream signals never start a second title request.
    expect(titleRequests, 1);
  });

  test(
    'passes the committed root message, attachments included, as the opener',
    () async {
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
      final attachment = UserAttachment(
        id: 'attachment-1',
        safeName: 'invoice.pdf',
        mimeType: 'application/pdf',
        sizeBytes: 1024,
        sha256: List.filled(64, 'a').join(),
        kind: UserAttachmentKind.file,
        agentLocalReference: '/Users/private/store/attachment-1/payload',
        mediaId: 'media-1',
      );
      // The canonical root message carries the attachment; the raw event text
      // does not, so only the committed message can name this turn.
      final committedRoot = Message(
        role: MessageRole.user,
        content: '',
        attachments: [attachment],
        metadata: const {
          'message_id': 'message-1',
          'turn_id': 'turn-1',
          'request_id': 'attachment-request',
          'run_id': 'attachment-run',
        },
      );
      // The runner reports the canonical commit as soon as it binds the turn.
      when(mockAgentRunner.configureRootMessageCommitted(any)).thenAnswer((
        invocation,
      ) {
        final onCommitted =
            invocation.positionalArguments.single as void Function(Message);
        onCommitted(committedRoot);
      });
      final updated = completesWhen((response) => response.isSessionUpdated);
      final titleRequested = Completer<void>();
      Message? titleOpener;
      when(
        mockTitleService.generateTitle(
          sessionId: 'attachment-session',
          openingMessage: anyNamed('openingMessage'),
        ),
      ).thenAnswer((invocation) async {
        titleOpener = invocation.namedArguments[#openingMessage] as Message;
        if (!titleRequested.isCompleted) titleRequested.complete();
        return (
          title: 'Review Invoice PDF',
          outcome: TitleAttemptOutcome.generated,
          providerInstanceId: 'provider-1',
        );
      });

      final turn = orchestrator.handleEvent(
        GatewayEvent(
          sessionId: 'attachment-session',
          platformId: 'test-platform',
          message: Message(
            role: MessageRole.user,
            content: 'see the attached invoice',
          ),
          turnRequest: AgentTurnRequest(
            sessionId: 'attachment-session',
            message: 'see the attached invoice',
            requestId: 'attachment-request',
            providerInstanceId: 'provider-1',
            model: 'deepseek-v4.1-flash',
          ),
        ),
      );
      stream.add('The invoice is attached.');
      await titleRequested.future.timeout(terminalTimeout);
      await updated.future.timeout(terminalTimeout);

      expect(titleOpener, same(committedRoot));
      expect(titleOpener?.attachments, hasLength(1));
      expect(
        titleOpener?.attachments.single.agentLocalReference,
        '/Users/private/store/attachment-1/payload',
      );

      await stream.close();
      await turn;
    },
  );
}

class _NoopMcpRuntimeManager extends McpRuntimeManager {
  _NoopMcpRuntimeManager()
    : super(settingsStore: const SanadSettingsStore(homeDirectoryPath: '/tmp'));

  @override
  Future<List<LocalToolSpec>> listToolSpecs({String? workspacePath}) async {
    return const [];
  }
}
