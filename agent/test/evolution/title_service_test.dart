import 'dart:async';

import 'package:logging/logging.dart';
import 'package:test/test.dart';
import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/evolution/title_service.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_http_exception.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/core/models/agent_response.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/capabilities/models/tool_schema.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';

class FakeLLMAdapter implements LLMAdapter {
  AgentResponse? responseToReturn;
  Object? errorToThrow;
  String? lastModelOverride;
  List<Message>? lastHistory;
  LLMRequestOptions? lastOptions;
  final List<LLMRequestOptions> optionsSeen = [];
  final List<Object> scriptedOutcomes = [];
  Duration? responseDelay;

  String? get lastUserContent {
    final history = lastHistory;
    if (history == null || history.isEmpty) return null;
    return history.last.content;
  }

  @override
  Future<AgentResponse> generateResponse(
    List<Message> history, {
    List<ToolSchema>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async {
    lastModelOverride = modelOverride;
    lastHistory = history;
    lastOptions = options;
    optionsSeen.add(options);
    if (responseDelay != null) await Future<void>.delayed(responseDelay!);
    if (scriptedOutcomes.isNotEmpty) {
      final outcome = scriptedOutcomes.removeAt(0);
      if (outcome is AgentResponse) return outcome;
      throw outcome;
    }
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

/// Simulates the routing authority: the persisted session row is the route the
/// request must use, and the live signature is only a fallback.
class _FakeRuntime extends AgentRuntimeService {
  _FakeRuntime(super.config, super.instanceRepo);

  final Map<String, FakeLLMAdapter> providerAdapters = {};
  final List<({String? providerId, String? modelId})> resolvedSignatures = [];
  RouteSignature? liveSignature;

  @override
  RouteSignature? sessionSignature(String sessionId) => liveSignature;

  @override
  RouteSignature resolveSignature({String? providerId, String? modelId}) {
    resolvedSignatures.add((providerId: providerId, modelId: modelId));
    return RouteSignature(
      providerInstanceId: providerId!,
      templateId: 'opencode-go',
      protocol: 'openai',
      normalizedBaseUrl: 'https://opencode.example/v1',
      modelId: modelId!,
      configRevision: 1,
      credentialRevision: 1,
    );
  }

  @override
  LLMAdapter adapterFor(RouteSignature signature) => providerAdapters
      .putIfAbsent(signature.providerInstanceId, FakeLLMAdapter.new);
}

AgentResponse _reply(String content) => AgentResponse(
  message: Message(role: MessageRole.assistant, content: content),
);

Message _opener(String content) =>
    Message(role: MessageRole.user, content: content);

void main() {
  late FakeLLMAdapter adapter;

  setUp(() {
    adapter = FakeLLMAdapter();
  });

  group('opener-only title request', () {
    test('asks for a JSON title from the opening message alone', () async {
      adapter.responseToReturn = _reply(
        '{"title": "Fix flaky daemon restart"}',
      );
      final service = TitleService(adapter: adapter);

      final attempt = await service.generateTitle(
        sessionId: 'opener-only',
        openingMessage: _opener('my daemon restart test flakes on macOS'),
      );

      expect(attempt.outcome, TitleAttemptOutcome.generated);
      expect(attempt.title, 'Fix flaky daemon restart');
      final history = adapter.lastHistory!;
      expect(history, hasLength(2));
      expect(history.first.role, MessageRole.system);
      expect(history.first.content, contains('3 to 7 words'));
      expect(history.first.content, contains('Never answer the message'));
      expect(history.first.content, contains('same language as the user'));
      expect(history.first.content, contains('Reply with JSON only'));
      expect(history.last.role, MessageRole.user);
      expect(history.last.content, 'my daemon restart test flakes on macOS');
      // No assistant side of the conversation is transmitted any more.
      expect(history.last.content, isNot(contains('Assistant')));
    });

    test('bounds the opener to 500 characters', () async {
      adapter.responseToReturn = _reply('{"title": "Bound the opener"}');
      final service = TitleService(adapter: adapter);
      final longOpener = List.filled(520, 'u').join();

      await service.generateTitle(
        sessionId: 'bounded-opener',
        openingMessage: _opener(longOpener),
      );

      expect(adapter.lastUserContent, longOpener.substring(0, 500));
      expect(adapter.lastOptions?.maxOutputTokens, 500);
      expect(adapter.lastOptions?.timeout, const Duration(seconds: 30));
    });
  });

  group('JSON-only reply handling', () {
    test('reads JSON inside a fenced block', () async {
      adapter.responseToReturn = _reply(
        '```json\n{"title": "Fenced JSON Title"}\n```',
      );
      final attempt = await TitleService(adapter: adapter).generateTitle(
        sessionId: 'fenced',
        openingMessage: _opener('fenced reply please'),
      );

      expect(attempt.title, 'Fenced JSON Title');
    });

    test('reads JSON that follows prose', () async {
      adapter.responseToReturn = _reply(
        'Here is the title: {"title": "Prefixed JSON Title"}',
      );
      final attempt = await TitleService(adapter: adapter).generateTitle(
        sessionId: 'prefixed',
        openingMessage: _opener('prefixed reply please'),
      );

      expect(attempt.title, 'Prefixed JSON Title');
    });

    test('rejects a truncated JSON fragment instead of storing it', () async {
      adapter.responseToReturn = _reply('{"title": "Fix the flaky daemon res');
      final attempt = await TitleService(adapter: adapter).generateTitle(
        sessionId: 'fragment',
        openingMessage: _opener('fragment reply please'),
      );

      expect(attempt.outcome, TitleAttemptOutcome.rejectedOutput);
      expect(attempt.title, isNull);
    });

    test('rejects answer-shaped output', () async {
      adapter.responseToReturn = _reply(
        '{"title": "Here is how you can restart the daemon and then verify '
        'that the flaky test passes again on macOS by clearing the temp '
        'directory first"}',
      );
      final attempt = await TitleService(adapter: adapter).generateTitle(
        sessionId: 'answer-shaped',
        openingMessage: _opener('how do I restart the daemon'),
      );

      expect(attempt.outcome, TitleAttemptOutcome.rejectedOutput);
      expect(attempt.title, isNull);
    });

    test('rejects an echo of the prompt examples', () async {
      adapter.responseToReturn = _reply('{"title": "Help with code"}');
      final attempt = await TitleService(adapter: adapter).generateTitle(
        sessionId: 'example-echo',
        openingMessage: _opener('help me with this code'),
      );

      expect(attempt.outcome, TitleAttemptOutcome.rejectedOutput);
      expect(attempt.title, isNull);
    });

    test('keeps the first-line prose fallback and cleans it', () async {
      adapter.responseToReturn = _reply(
        '  "Title: How to Build Flutter Apps"  \n\nExplanation follows.',
      );
      final attempt = await TitleService(adapter: adapter).generateTitle(
        sessionId: 'prose',
        openingMessage: _opener('how do I build Flutter apps'),
      );

      expect(attempt.title, 'How to Build Flutter Apps');
    });

    test('cleans reasoning blocks before extraction', () async {
      adapter.responseToReturn = _reply(
        '<thinking>User wants LLM basics</thinking>'
        '{"title": "Introduction to LLMs"}',
      );
      final attempt = await TitleService(adapter: adapter).generateTitle(
        sessionId: 'reasoning',
        openingMessage: _opener('what is an LLM?'),
      );

      expect(attempt.title, 'Introduction to LLMs');
    });

    test('keeps an Arabic title intact through extraction and cleaning', () async {
      adapter.responseToReturn = _reply(
        '{"title": "تطوير تطبيق ديسكتوب ذكي"}',
      );
      final attempt = await TitleService(adapter: adapter).generateTitle(
        sessionId: 'arabic-title',
        openingMessage: _opener('كيف أنشئ تطبيق ديسكتوب ذكي؟'),
      );

      expect(attempt.outcome, TitleAttemptOutcome.generated);
      expect(attempt.title, 'تطوير تطبيق ديسكتوب ذكي');
    });

    test('reports empty output without a title', () async {
      adapter.responseToReturn = _reply('   ');
      final attempt = await TitleService(adapter: adapter).generateTitle(
        sessionId: 'empty',
        openingMessage: _opener('say nothing'),
      );

      expect(attempt.outcome, TitleAttemptOutcome.emptyOutput);
      expect(attempt.title, isNull);
    });
  });

  group('bare greeting', () {
    test('makes no provider request and writes no title', () async {
      final service = TitleService(adapter: adapter);
      for (final greeting in ['hi!', 'Good morning', 'thanks!', 'السلام عليكم']) {
        final attempt = await service.generateTitle(
          sessionId: 'greeting-$greeting',
          openingMessage: _opener(greeting),
        );
        expect(attempt.outcome, TitleAttemptOutcome.bareGreeting);
        expect(attempt.title, isNull);
      }
      expect(adapter.optionsSeen, isEmpty);
    });

    test('a greeting inside a real request is not a greeting', () async {
      adapter.responseToReturn = _reply('{"title": "Fix failing macOS test"}');
      final attempt = await TitleService(adapter: adapter).generateTitle(
        sessionId: 'greeting-plus-request',
        openingMessage: _opener('hi, fix the failing macOS test'),
      );

      expect(attempt.outcome, TitleAttemptOutcome.generated);
      expect(adapter.optionsSeen, hasLength(1));
    });
  });

  group('route resolution', () {
    test('skips without a request when no route resolves', () async {
      await getIt.reset();
      final state = AgentStateDatabase.inMemory();
      getIt.registerSingleton<AgentStateDatabase>(state);
      final sessions = SessionManager();
      getIt.registerSingleton<SessionManager>(sessions);
      try {
        final now = DateTime.utc(2026, 12, 14);
        sessions.db.saveSession(
          SessionState(
            sessionId: 'no-route',
            model: 'deepseek-v4.1-flash',
            title: 'No route placeholder',
            titleStatus: SessionTitleStatus.pending,
            createdAt: now,
            updatedAt: now,
          ),
        );

        final attempt = await TitleService().generateTitle(
          sessionId: 'no-route',
          openingMessage: _opener('Study the daemon restart path'),
        );

        expect(attempt.outcome, TitleAttemptOutcome.noRoute);
        expect(attempt.title, isNull);
        expect(attempt.providerInstanceId, isNull);
        expect(
          sessions.getSession('no-route')?.titleStatus,
          SessionTitleStatus.pending,
        );
      } finally {
        SessionManager.resetForTesting();
        state.dispose();
        await getIt.reset();
      }
    });

    test('uses the persisted session route over the live signature', () async {
      await getIt.reset();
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
      try {
        final now = DateTime.utc(2026, 12, 14);
        sessions.db.saveSession(
          SessionState(
            sessionId: 'persisted-route',
            model: 'new-model',
            providerId: 'new-provider',
            title: 'Route placeholder',
            titleStatus: SessionTitleStatus.pending,
            createdAt: now,
            updatedAt: now,
          ),
        );
        runtime.liveSignature = const RouteSignature(
          providerInstanceId: 'old-provider',
          templateId: 'opencode-go',
          protocol: 'openai',
          normalizedBaseUrl: 'https://old.example/v1',
          modelId: 'old-model',
          configRevision: 1,
          credentialRevision: 1,
        );
        runtime.providerAdapters['new-provider'] = FakeLLMAdapter()
          ..responseToReturn = _reply('{"title": "Persisted Route Title"}');
        runtime.providerAdapters['old-provider'] = FakeLLMAdapter()
          ..responseToReturn = _reply('{"title": "Stale Live Title"}');

        final attempt = await TitleService().generateTitle(
          sessionId: 'persisted-route',
          openingMessage: _opener('Study the persisted route'),
        );

        expect(attempt.title, 'Persisted Route Title');
        expect(attempt.providerInstanceId, 'new-provider');
        expect(runtime.resolvedSignatures, [
          (providerId: 'new-provider', modelId: 'new-model'),
        ]);
        final routed = runtime.providerAdapters['new-provider']!;
        expect(routed.lastModelOverride, 'new-model');
        expect(routed.lastOptions?.providerInstanceId, 'new-provider');
        expect(runtime.providerAdapters['old-provider']!.lastHistory, isNull);
      } finally {
        SessionManager.resetForTesting();
        state.dispose();
        await getIt.reset();
      }
    });
  });

  group('provider bounds', () {
    test('retries an unsupported output-token parameter once', () async {
      adapter.scriptedOutcomes.addAll([
        const LlmHttpException(
          statusCode: 400,
          body: '{"detail":"Unsupported parameter: max_output_tokens"}',
          headers: {},
          operation: 'generateResponse',
        ),
        _reply('{"title": "Recovered Title"}'),
      ]);

      final attempt = await TitleService(adapter: adapter).generateTitle(
        sessionId: 'unsupported-bound',
        openingMessage: _opener('Repair title generation'),
      );

      expect(attempt.title, 'Recovered Title');
      expect(adapter.optionsSeen, hasLength(2));
      expect(adapter.optionsSeen.first.maxOutputTokens, 500);
      expect(adapter.optionsSeen.last.maxOutputTokens, isNull);
    });

    test('does not retry unrelated HTTP 400 failures', () async {
      adapter.errorToThrow = const LlmHttpException(
        statusCode: 400,
        body: '{"detail":"Invalid model"}',
        headers: {},
        operation: 'generateResponse',
      );

      final attempt = await TitleService(adapter: adapter).generateTitle(
        sessionId: 'invalid-model',
        openingMessage: _opener('Use a valid model'),
      );

      expect(attempt.outcome, TitleAttemptOutcome.unavailable);
      expect(attempt.title, isNull);
      expect(adapter.optionsSeen, hasLength(1));
    });

    test('reports a full-budget timeout without retrying', () async {
      adapter
        ..responseDelay = const Duration(milliseconds: 40)
        ..responseToReturn = _reply('{"title": "Too Late"}');
      final service = TitleService(
        adapter: adapter,
        requestTimeout: const Duration(milliseconds: 5),
      );

      final attempt = await service.generateTitle(
        sessionId: 'service-timeout',
        openingMessage: _opener('Bound the background call'),
      );

      expect(attempt.outcome, TitleAttemptOutcome.timedOut);
      expect(attempt.title, isNull);
      expect(adapter.optionsSeen, hasLength(1));
    });
  });

  group('restart recovery', () {
    late AgentStateDatabase state;
    late SessionManager sessions;
    late _FakeRuntime runtime;

    setUp(() async {
      await getIt.reset();
      SessionManager.resetForTesting();
      state = AgentStateDatabase.inMemory();
      getIt.registerSingleton<AgentStateDatabase>(state);
      sessions = SessionManager();
      getIt.registerSingleton<SessionManager>(sessions);
      runtime = _FakeRuntime(
        Config(
          environment: const {},
          modelAwarePolicy: ModelAwareRuntimePolicy.defaults,
        ),
        ProviderInstanceRepository.fromDatabase(state.db),
      );
      getIt.registerSingleton<AgentRuntimeService>(runtime);
    });

    tearDown(() async {
      SessionManager.resetForTesting();
      state.dispose();
      await getIt.reset();
    });

    void saveSession({
      required String sessionId,
      required String model,
      String? providerId,
      String title = 'Placeholder title',
      SessionTitleStatus titleStatus = SessionTitleStatus.pending,
      List<Message> history = const [],
    }) {
      final now = DateTime.utc(2026, 12, 14);
      sessions.db.saveSession(
        SessionState(
          sessionId: sessionId,
          model: model,
          providerId: providerId,
          title: title,
          titleStatus: titleStatus,
          createdAt: now,
          updatedAt: now,
        ),
      );
      if (history.isNotEmpty) {
        sessions.saveSessionHistory(sessionId, history);
      }
    }

    void routeAdapter(String providerId, String title) {
      runtime.providerAdapters[providerId] = FakeLLMAdapter()
        ..responseToReturn = _reply('{"title": "$title"}');
    }

    test('finalizes from a persisted opener alone', () async {
      saveSession(
        sessionId: 'opener-only-recovery',
        model: 'deepseek-v4.1-flash',
        providerId: 'provider-1',
        history: [_opener('Upgrade the pending title now')],
      );
      routeAdapter('provider-1', 'Upgrade Pending Title');

      final recovered = await TitleService().recoverPendingTitles();

      expect(recovered, 1);
      final session = sessions.getSession('opener-only-recovery');
      expect(session?.title, 'Upgrade Pending Title');
      expect(session?.titleStatus, SessionTitleStatus.finalized);
      expect(
        runtime.providerAdapters['provider-1']!.lastUserContent,
        'Upgrade the pending title now',
      );
    });

    test('still finalizes a pending session with an exchange', () async {
      saveSession(
        sessionId: 'exchange-recovery',
        model: 'deepseek-v4.1-flash',
        providerId: 'provider-1',
        history: [
          _opener('Recover my title'),
          Message(role: MessageRole.assistant, content: 'Recovered answer'),
        ],
      );
      routeAdapter('provider-1', 'Recovered Session Title');

      final recovered = await TitleService().recoverPendingTitles();

      expect(recovered, 1);
      expect(
        sessions.getSession('exchange-recovery')?.titleStatus,
        SessionTitleStatus.finalized,
      );
    });

    test('never invents a title for a greeting opener', () async {
      saveSession(
        sessionId: 'greeting-recovery',
        model: 'deepseek-v4.1-flash',
        providerId: 'provider-1',
        title: 'hi',
        history: [_opener('hi')],
      );
      routeAdapter('provider-1', 'Should Not Apply');

      final recovered = await TitleService().recoverPendingTitles();

      expect(recovered, 0);
      expect(runtime.providerAdapters['provider-1']!.lastHistory, isNull);
      final session = sessions.getSession('greeting-recovery');
      expect(session?.title, 'hi');
      expect(session?.titleStatus, SessionTitleStatus.pending);
    });

    test('skips a session without its own resolvable route', () async {
      saveSession(
        sessionId: 'route-less-recovery',
        model: 'deepseek-v4.1-flash',
        history: [_opener('Study the daemon restart')],
      );

      final recovered = await TitleService().recoverPendingTitles();

      expect(recovered, 0);
      expect(runtime.resolvedSignatures, isEmpty);
      final session = sessions.getSession('route-less-recovery');
      expect(session?.titleStatus, SessionTitleStatus.pending);
      expect(session?.title, 'Placeholder title');
    });

    test('never regenerates a finalized title', () async {
      saveSession(
        sessionId: 'already-titled',
        model: 'deepseek-v4.1-flash',
        providerId: 'provider-1',
        title: 'Daemon Restart Study',
        titleStatus: SessionTitleStatus.finalized,
        history: [_opener('Study the daemon restart')],
      );

      final recovered = await TitleService().recoverPendingTitles();

      expect(recovered, 0);
      expect(runtime.providerAdapters, isEmpty);
      expect(
        sessions.getSession('already-titled')?.title,
        'Daemon Restart Study',
      );
    });

    test('routes the request through the session provider', () async {
      saveSession(
        sessionId: 'routed-recovery',
        model: 'deepseek-v4.1-flash',
        providerId: 'provider-9',
        history: [_opener('Study the daemon restart')],
      );
      routeAdapter('provider-9', 'Daemon Restart Study');

      final recovered = await TitleService().recoverPendingTitles();

      expect(recovered, 1);
      expect(runtime.resolvedSignatures, [
        (providerId: 'provider-9', modelId: 'deepseek-v4.1-flash'),
      ]);
      final routed = runtime.providerAdapters['provider-9']!;
      expect(routed.lastModelOverride, 'deepseek-v4.1-flash');
      expect(routed.lastOptions?.providerInstanceId, 'provider-9');
    });
  });

  group('title logging stays free of conversation content', () {
    late List<LogRecord> records;
    late StreamSubscription<LogRecord> subscription;

    setUp(() {
      records = [];
      hierarchicalLoggingEnabled = true;
      Logger.root.level = Level.ALL;
      subscription = Logger.root.onRecord.listen(records.add);
    });

    tearDown(() async {
      await subscription.cancel();
      Logger.root.level = Level.INFO;
    });

    test('a generated title is logged by size, never by text', () async {
      const marker = 'TITLEMARKER7f3a91';
      adapter.responseToReturn = _reply('{"title": "$marker title"}');

      final attempt = await TitleService(adapter: adapter).generateTitle(
        sessionId: 'log-session',
        openingMessage: _opener('What is the status of the build?'),
      );

      expect(attempt.title, '$marker title');
      expect(records, isNotEmpty);
      for (final record in records) {
        expect(record.message, isNot(contains(marker)));
        expect(record.message, isNot(contains('status of the build')));
      }
    });

    test('a rejected or failed reply is never logged', () async {
      const marker = 'REPLYMARKER7f3a91';
      adapter.responseToReturn = _reply(
        '$marker one two three four five six seven eight nine ten eleven '
        'twelve thirteen fourteen',
      );

      final attempt = await TitleService(adapter: adapter).generateTitle(
        sessionId: 'log-rejected',
        openingMessage: _opener('Name this conversation'),
      );

      expect(attempt.outcome, TitleAttemptOutcome.rejectedOutput);
      for (final record in records) {
        expect(record.message, isNot(contains(marker)));
      }

      records.clear();
      adapter
        ..errorToThrow = Exception('provider body: $marker')
        ..responseToReturn = null;
      final failed = await TitleService(adapter: adapter).generateTitle(
        sessionId: 'log-failure',
        openingMessage: _opener('Name this failure'),
      );

      expect(failed.outcome, TitleAttemptOutcome.unavailable);
      expect(records, isNotEmpty);
      for (final record in records) {
        expect(record.message, isNot(contains(marker)));
      }
    });
  });
}
