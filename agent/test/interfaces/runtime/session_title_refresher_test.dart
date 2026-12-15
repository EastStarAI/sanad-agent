import 'dart:async';

import 'package:test/test.dart';
import 'package:sanad_agent/capabilities/models/tool_schema.dart';
import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/agent_response.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/evolution/title_service.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/interfaces/runtime/session_title_refresher.dart';

AgentResponse _reply(String title) => AgentResponse(
  message: Message(role: MessageRole.assistant, content: '{"title": "$title"}'),
);

Message _opener(String content) =>
    Message(role: MessageRole.user, content: content);

class _FakeTitleAdapter implements LLMAdapter {
  AgentResponse? responseToReturn;
  Object? errorToThrow;
  Completer<AgentResponse>? gate;
  Completer<void>? entered;
  Duration? responseDelay;
  final List<LLMRequestOptions> optionsSeen = [];

  @override
  Future<AgentResponse> generateResponse(
    List<Message> history, {
    List<ToolSchema>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async {
    optionsSeen.add(options);
    if (entered != null && !entered!.isCompleted) entered!.complete();
    if (responseDelay != null) await Future<void>.delayed(responseDelay!);
    final pending = gate;
    if (pending != null) return pending.future;
    if (errorToThrow != null) throw errorToThrow!;
    return responseToReturn!;
  }

  @override
  Stream<AgentResponse> generateStream(
    List<Message> history, {
    List<ToolSchema>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) => Stream.empty();

  @override
  Future<List<ModelOption>> getAvailableModels() async => [];

  @override
  Future<int> getContextLimit([String? modelOverride]) async => 4096;
}

class _FakeRuntime extends AgentRuntimeService {
  _FakeRuntime(super.config, super.instanceRepo);

  final Map<String, _FakeTitleAdapter> providerAdapters = {};
  RouteSignature? liveSignature;

  @override
  RouteSignature? sessionSignature(String sessionId) => liveSignature;

  @override
  RouteSignature resolveSignature({String? providerId, String? modelId}) =>
      RouteSignature(
        providerInstanceId: providerId!,
        templateId: 'opencode-go',
        protocol: 'openai',
        normalizedBaseUrl: 'https://opencode.example/v1',
        modelId: modelId!,
        configRevision: 1,
        credentialRevision: 1,
      );

  @override
  LLMAdapter adapterFor(RouteSignature signature) => providerAdapters
      .putIfAbsent(signature.providerInstanceId, _FakeTitleAdapter.new);
}

void main() {
  late AgentStateDatabase state;
  late SessionManager sessions;
  late _FakeTitleAdapter adapter;
  late List<GatewayResponse> emitted;

  setUp(() async {
    await getIt.reset();
    SessionManager.resetForTesting();
    state = AgentStateDatabase.inMemory();
    getIt.registerSingleton<AgentStateDatabase>(state);
    sessions = SessionManager();
    getIt.registerSingleton<SessionManager>(sessions);
    adapter = _FakeTitleAdapter();
    getIt.registerSingleton<TitleService>(TitleService(adapter: adapter));
    emitted = [];
  });

  tearDown(() async {
    SessionManager.resetForTesting();
    state.dispose();
    await getIt.reset();
  });

  SessionTitleRefresher refresher() =>
      SessionTitleRefresher(emitResponse: emitted.add);

  void savePendingSession({
    String sessionId = 'title-session',
    String title = 'Placeholder title',
    String? providerId,
    SessionTitleStatus titleStatus = SessionTitleStatus.pending,
  }) {
    final now = DateTime.utc(2026, 12, 14);
    sessions.db.saveSession(
      SessionState(
        sessionId: sessionId,
        model: 'deepseek-v4.1-flash',
        providerId: providerId,
        title: title,
        titleStatus: titleStatus,
        createdAt: now,
        updatedAt: now,
      ),
    );
  }

  test(
    'a greeting stays provisional and a later message upgrades it',
    () async {
      savePendingSession(title: 'hi');
      final owner = refresher();

      await owner.startForAdmittedTurn(
        sessionId: 'title-session',
        platformId: 'local',
        opener: _opener('hi'),
      );

      expect(adapter.optionsSeen, isEmpty);
      expect(emitted, isEmpty);
      var session = sessions.getSession('title-session');
      expect(session?.title, 'hi');
      expect(session?.titleStatus, SessionTitleStatus.pending);

      adapter.responseToReturn = _reply('Fix failing macOS test');
      await owner.startForAdmittedTurn(
        sessionId: 'title-session',
        platformId: 'local',
        opener: _opener('the macOS test for dictation keeps failing'),
      );

      session = sessions.getSession('title-session');
      expect(session?.title, 'Fix failing macOS test');
      expect(session?.titleStatus, SessionTitleStatus.finalized);
      expect(emitted, hasLength(1));
      expect(emitted.single.isSessionUpdated, isTrue);
    },
  );

  test('a provider failure leaves the placeholder upgradeable', () async {
    savePendingSession(title: 'Placeholder title');
    final owner = refresher();
    adapter.errorToThrow = Exception('provider down');

    await owner.startForAdmittedTurn(
      sessionId: 'title-session',
      platformId: 'local',
      opener: _opener('restart the failing daemon'),
    );

    var session = sessions.getSession('title-session');
    expect(session?.title, 'Placeholder title');
    expect(session?.titleStatus, SessionTitleStatus.pending);
    expect(emitted, isEmpty);

    adapter
      ..errorToThrow = null
      ..responseToReturn = _reply('Restart failing daemon');
    await owner.startForAdmittedTurn(
      sessionId: 'title-session',
      platformId: 'local',
      opener: _opener('restart the failing daemon'),
    );

    session = sessions.getSession('title-session');
    expect(session?.title, 'Restart failing daemon');
    expect(session?.titleStatus, SessionTitleStatus.finalized);
    expect(emitted, hasLength(1));
  });

  test('a manual rename wins over a late generated title', () async {
    savePendingSession(title: 'Placeholder title');
    final owner = refresher();
    adapter.gate = Completer<AgentResponse>();

    final inFlight = owner.startForAdmittedTurn(
      sessionId: 'title-session',
      platformId: 'local',
      opener: _opener('summarize the release notes'),
    );
    sessions.updateSessionTitle('title-session', 'Manual Release Notes');

    adapter.gate!.complete(_reply('Ignored Generated Title'));
    await inFlight;

    final session = sessions.getSession('title-session');
    expect(session?.title, 'Manual Release Notes');
    expect(session?.titleStatus, SessionTitleStatus.finalized);
    expect(emitted, isEmpty);
  });

  test('writes once per attempt and stops after the title is final', () async {
    savePendingSession(title: 'Placeholder title');
    final owner = refresher();
    adapter.responseToReturn = _reply('Upgraded Title');

    await owner.startForAdmittedTurn(
      sessionId: 'title-session',
      platformId: 'local',
      opener: _opener('upgrade this title'),
    );
    await owner.startForAdmittedTurn(
      sessionId: 'title-session',
      platformId: 'local',
      opener: _opener('upgrade this title again'),
    );

    expect(adapter.optionsSeen, hasLength(1));
    expect(emitted, hasLength(1));
    expect(sessions.getSession('title-session')?.title, 'Upgraded Title');
  });

  test('spends at most three attempts while the session is pending', () async {
    savePendingSession(title: 'Placeholder title');
    final owner = refresher();
    adapter.errorToThrow = Exception('provider down');

    for (var attempt = 0; attempt < 5; attempt++) {
      await owner.startForAdmittedTurn(
        sessionId: 'title-session',
        platformId: 'local',
        opener: _opener('restart the failing daemon number $attempt'),
      );
    }

    expect(adapter.optionsSeen, hasLength(SessionTitleRefresher.maxAttempts));
    expect(
      sessions.getSession('title-session')?.titleStatus,
      SessionTitleStatus.pending,
    );
  });

  test(
    'never asks again after a full-budget timeout on that provider',
    () async {
      await getIt.reset();
      SessionManager.resetForTesting();
      final state = AgentStateDatabase.inMemory();
      getIt.registerSingleton<AgentStateDatabase>(state);
      final sessions = SessionManager();
      getIt.registerSingleton<SessionManager>(sessions);
      final runtime = _FakeRuntime(
        Config(
          environment: const {},
          modelAwarePolicy: ModelAwareRuntimePolicy.defaults,
        ),
        ProviderInstanceRepository.fromDatabase(state.db),
      );
      getIt.registerSingleton<AgentRuntimeService>(runtime);
      getIt.registerSingleton<TitleService>(
        TitleService(requestTimeout: const Duration(milliseconds: 5)),
      );
      final now = DateTime.utc(2026, 12, 14);
      sessions.db.saveSession(
        SessionState(
          sessionId: 'timed-out',
          model: 'deepseek-v4.1-flash',
          providerId: 'provider-1',
          title: 'Placeholder title',
          titleStatus: SessionTitleStatus.pending,
          createdAt: now,
          updatedAt: now,
        ),
      );
      final routed = _FakeTitleAdapter()
        ..responseDelay = const Duration(milliseconds: 40)
        ..responseToReturn = _reply('Too Late Title');
      runtime.providerAdapters['provider-1'] = routed;
      final owner = SessionTitleRefresher(emitResponse: emitted.add);
      try {
        await owner.startForAdmittedTurn(
          sessionId: 'timed-out',
          platformId: 'local',
          opener: _opener('restart the failing daemon'),
        );
        expect(routed.optionsSeen, hasLength(1));
        expect(
          sessions.getSession('timed-out')?.titleStatus,
          SessionTitleStatus.pending,
        );

        await owner.startForAdmittedTurn(
          sessionId: 'timed-out',
          platformId: 'local',
          opener: _opener('restart the failing daemon'),
        );

        expect(routed.optionsSeen, hasLength(1));
        expect(emitted, isEmpty);
      } finally {
        SessionManager.resetForTesting();
        state.dispose();
        await getIt.reset();
      }
    },
  );

  test(
    'charges a budget only for an attempted session and prunes it',
    () async {
      final owner = refresher();
      savePendingSession(title: 'Placeholder title');
      adapter.errorToThrow = Exception('provider down');

      await owner.startForAdmittedTurn(
        sessionId: 'title-session',
        platformId: 'local',
        opener: _opener('restart the failing daemon'),
      );
      expect(owner.trackedBudgetSessions, 1);

      // A greeting spends no attempt and creates no entry.
      savePendingSession(sessionId: 'greeting-only', title: 'hi');
      await owner.startForAdmittedTurn(
        sessionId: 'greeting-only',
        platformId: 'local',
        opener: _opener('hi'),
      );
      expect(owner.trackedBudgetSessions, 1);

      // A manual rename finalizes the session and prunes its entry.
      sessions.updateSessionTitle('title-session', 'Manual Title');
      await owner.startForAdmittedTurn(
        sessionId: 'title-session',
        platformId: 'local',
        opener: _opener('restart the failing daemon'),
      );
      expect(owner.trackedBudgetSessions, 0);

      // A deleted session is pruned too.
      savePendingSession(sessionId: 'deleted-session');
      await owner.startForAdmittedTurn(
        sessionId: 'deleted-session',
        platformId: 'local',
        opener: _opener('restart the failing daemon'),
      );
      expect(owner.trackedBudgetSessions, 1);
      sessions.deleteSession('deleted-session');
      await owner.startForAdmittedTurn(
        sessionId: 'deleted-session',
        platformId: 'local',
        opener: _opener('restart the failing daemon'),
      );
      expect(owner.trackedBudgetSessions, 0);
    },
  );

  test('keeps tracked budgets bounded by evicting the oldest', () async {
    final owner = refresher();
    adapter.errorToThrow = Exception('provider down');
    for (
      var index = 0;
      index <= SessionTitleRefresher.maxTrackedSessions;
      index++
    ) {
      final sessionId = 'bounded-$index';
      savePendingSession(sessionId: sessionId);
      await owner.startForAdmittedTurn(
        sessionId: sessionId,
        platformId: 'local',
        opener: _opener('restart the failing daemon $index'),
      );
    }

    expect(
      owner.trackedBudgetSessions,
      SessionTitleRefresher.maxTrackedSessions,
    );
  });

  test(
    'keys timeout suppression to the provider the route resolves to',
    () async {
      await getIt.reset();
      SessionManager.resetForTesting();
      final state = AgentStateDatabase.inMemory();
      getIt.registerSingleton<AgentStateDatabase>(state);
      final sessions = SessionManager();
      getIt.registerSingleton<SessionManager>(sessions);
      final runtime = _FakeRuntime(
        Config(
          environment: const {},
          modelAwarePolicy: ModelAwareRuntimePolicy.defaults,
        ),
        ProviderInstanceRepository.fromDatabase(state.db),
      );
      runtime.liveSignature = const RouteSignature(
        providerInstanceId: 'provider-live',
        templateId: 'opencode-go',
        protocol: 'openai',
        normalizedBaseUrl: 'https://opencode.example/v1',
        modelId: 'deepseek-v4.1-flash',
        configRevision: 1,
        credentialRevision: 1,
      );
      getIt.registerSingleton<AgentRuntimeService>(runtime);
      getIt.registerSingleton<TitleService>(
        TitleService(requestTimeout: const Duration(milliseconds: 5)),
      );
      final now = DateTime.utc(2026, 12, 14);
      sessions.db.saveSession(
        SessionState(
          sessionId: 'live-route',
          model: 'deepseek-v4.1-flash',
          // The row recorded no provider: the route comes from the live signature.
          providerId: null,
          title: 'Placeholder title',
          titleStatus: SessionTitleStatus.pending,
          createdAt: now,
          updatedAt: now,
        ),
      );
      final routed = _FakeTitleAdapter()
        ..responseDelay = const Duration(milliseconds: 40)
        ..responseToReturn = _reply('Too Late Title');
      runtime.providerAdapters['provider-live'] = routed;
      final owner = SessionTitleRefresher(emitResponse: emitted.add);
      try {
        await owner.startForAdmittedTurn(
          sessionId: 'live-route',
          platformId: 'local',
          opener: _opener('restart the failing daemon'),
        );
        expect(routed.optionsSeen, hasLength(1));
        expect(owner.trackedBudgetSessions, 1);

        await owner.startForAdmittedTurn(
          sessionId: 'live-route',
          platformId: 'local',
          opener: _opener('restart the failing daemon'),
        );

        expect(routed.optionsSeen, hasLength(1));
        expect(emitted, isEmpty);
      } finally {
        SessionManager.resetForTesting();
        state.dispose();
        await getIt.reset();
      }
    },
  );

  test(
    'restart recovery shares the in-flight guard with a live attempt',
    () async {
      savePendingSession(sessionId: 'shared-guard');
      sessions.saveSessionHistory('shared-guard', [
        _opener('restart the failing daemon'),
      ]);
      final owner = refresher();
      adapter
        ..gate = Completer<AgentResponse>()
        ..entered = Completer<void>();

      final inFlight = owner.startForAdmittedTurn(
        sessionId: 'shared-guard',
        platformId: 'local',
        opener: _opener('restart the failing daemon'),
      );
      await adapter.entered!.future.timeout(const Duration(seconds: 5));

      final recovered = await getIt<TitleService>().recoverPendingTitles();

      expect(recovered, 0);
      expect(adapter.optionsSeen, hasLength(1));

      adapter.gate!.complete(_reply('Shared Guard Title'));
      await inFlight;

      expect(sessions.getSession('shared-guard')?.title, 'Shared Guard Title');
      expect(owner.trackedBudgetSessions, 0);
    },
  );

  test(
    'restart recovery spends the same three-attempt budget as admission',
    () async {
      savePendingSession(sessionId: 'recovery-budget');
      sessions.saveSessionHistory('recovery-budget', [
        _opener('restart the failing daemon'),
      ]);
      adapter.errorToThrow = Exception('provider down');
      final titleService = getIt<TitleService>();

      for (var pass = 0; pass < 5; pass++) {
        expect(await titleService.recoverPendingTitles(), 0);
      }

      expect(adapter.optionsSeen, hasLength(SessionTitleRefresher.maxAttempts));
      expect(
        sessions.getSession('recovery-budget')?.titleStatus,
        SessionTitleStatus.pending,
      );
    },
  );

  test('makes no request when the session route cannot resolve', () async {
    await getIt.reset();
    SessionManager.resetForTesting();
    final state = AgentStateDatabase.inMemory();
    getIt.registerSingleton<AgentStateDatabase>(state);
    final sessions = SessionManager();
    getIt.registerSingleton<SessionManager>(sessions);
    getIt.registerSingleton<TitleService>(TitleService());
    final now = DateTime.utc(2026, 12, 14);
    sessions.db.saveSession(
      SessionState(
        sessionId: 'no-route',
        model: 'deepseek-v4.1-flash',
        title: 'Placeholder title',
        titleStatus: SessionTitleStatus.pending,
        createdAt: now,
        updatedAt: now,
      ),
    );
    final owner = SessionTitleRefresher(emitResponse: emitted.add);
    try {
      await owner.startForAdmittedTurn(
        sessionId: 'no-route',
        platformId: 'local',
        opener: _opener('restart the failing daemon'),
      );

      expect(emitted, isEmpty);
      final session = sessions.getSession('no-route');
      expect(session?.title, 'Placeholder title');
      expect(session?.titleStatus, SessionTitleStatus.pending);
    } finally {
      SessionManager.resetForTesting();
      state.dispose();
      await getIt.reset();
    }
  });
}
