import 'dart:async';
import 'dart:math';

import 'package:logging/logging.dart';
import 'package:test/test.dart';
import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/user_attachment.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_rate_limiter.dart';
import 'package:sanad_agent/core/provider_runtime/route_capability_resolver.dart';
import 'package:sanad_agent/core/provider_thinking/native_thinking_directive.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_control_models.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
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
  void Function()? onCall;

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
    onCall?.call();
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

/// Rejects the optional output bound with a structured 400, exactly like a
/// provider that does not support `max_output_tokens`.
class _BoundRejectingAdapter extends FakeLLMAdapter {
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
    onCall?.call();
    if (options.maxOutputTokens != null) {
      throw const LlmHttpException(
        statusCode: 400,
        body: '{"detail":"Unsupported parameter: max_output_tokens"}',
        headers: {},
        operation: 'generateResponse',
      );
    }
    return responseToReturn!;
  }
}

/// Simulates the routing authority: the persisted session row is the route the
/// request must use, and the live signature is only a fallback.
class _FakeRuntime extends AgentRuntimeService {
  _FakeRuntime(
    super.config,
    super.instanceRepo, {
    super.rateLimiter,
    super.recoveryService,
  });

  final Map<String, FakeLLMAdapter> providerAdapters = {};
  final List<({String? providerId, String? modelId})> resolvedSignatures = [];
  final Set<String> unresolvableProviders = {};
  RouteSignature? liveSignature;

  @override
  RouteSignature? sessionSignature(String sessionId) => liveSignature;

  @override
  RouteSignature resolveSignature({String? providerId, String? modelId}) {
    resolvedSignatures.add((providerId: providerId, modelId: modelId));
    if (unresolvableProviders.contains(providerId)) {
      throw StateError('Provider instance $providerId was deleted.');
    }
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

/// Serves one fixed thinking descriptor; an explicit selection resolves to
/// the directive registered for it in [directivesBySelection].
class _FakeRouteCapabilityResolver extends RouteCapabilityResolver {
  _FakeRouteCapabilityResolver(this.descriptor, this.directivesBySelection);

  final ThinkingControlDescriptor descriptor;
  final Map<String, NativeThinkingDirective> directivesBySelection;

  @override
  RouteCapabilityProfile resolveSync({
    required String providerInstanceId,
    required String modelId,
    String? thinkingMode,
    String? baseUrl,
  }) {
    final selection = thinkingMode?.trim();
    return RouteCapabilityProfile(
      providerInstanceId: providerInstanceId,
      modelId: modelId,
      imageSupport: RouteImageSupport.supported,
      thinkingDescriptor: descriptor,
      thinkingDirective: selection == null
          ? const UseProviderDefault()
          : directivesBySelection[selection],
      thinkingSelectionId: selection,
      evidenceSource: 'test',
    );
  }
}

AgentResponse _reply(String content) => AgentResponse(
  message: Message(role: MessageRole.assistant, content: content),
);

/// A random source that never adds wait jitter, so short waits stay exact.
class _ZeroRandom implements Random {
  @override
  int nextInt(int max) => 0;

  @override
  double nextDouble() => 0;

  @override
  bool nextBool() => false;
}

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
      // No catalogue evidence: the provider default may think, so the bound
      // leaves room for thinking instead of starving the text.
      expect(adapter.lastOptions?.maxOutputTokens, 4096);
      expect(adapter.lastOptions?.timeout, const Duration(seconds: 30));
    });

    test('never splits a surrogate pair at the opener bound', () async {
      adapter.responseToReturn = _reply('{"title": "Safe Opener Bound"}');
      final opener = '${List.filled(499, 'u').join()}😀tail';

      await TitleService(adapter: adapter).generateTitle(
        sessionId: 'surrogate-opener',
        openingMessage: _opener(opener),
      );

      expect(adapter.lastUserContent, List.filled(499, 'u').join());
    });

    test(
      'names an attachment-only opener from its safe attachment names',
      () async {
        adapter.responseToReturn = _reply('{"title": "Review Invoice PDF"}');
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

        final attempt = await TitleService(adapter: adapter).generateTitle(
          sessionId: 'attachment-opener',
          openingMessage: Message(
            role: MessageRole.user,
            content: '',
            attachments: [attachment],
          ),
        );

        expect(attempt.title, 'Review Invoice PDF');
        expect(adapter.lastUserContent, 'Attached: invoice.pdf (file)');
        expect(adapter.lastUserContent, isNot(contains('/Users/')));
      },
    );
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

    test('keeps a prompt example when it is the user opener itself', () async {
      adapter.responseToReturn = _reply('{"title": "Help with code"}');
      final attempt = await TitleService(adapter: adapter).generateTitle(
        sessionId: 'opener-is-example',
        openingMessage: _opener('Help with code'),
      );

      expect(attempt.outcome, TitleAttemptOutcome.generated);
      expect(attempt.title, 'Help with code');
    });

    test('strips a prose preamble that ends in a title label', () async {
      adapter.responseToReturn = _reply(
        'Here is a title for this conversation: Debugging the daemon restart',
      );
      final attempt = await TitleService(adapter: adapter).generateTitle(
        sessionId: 'paragraph-preamble',
        openingMessage: _opener('my daemon restart hangs on macOS'),
      );

      expect(attempt.outcome, TitleAttemptOutcome.generated);
      expect(attempt.title, 'Debugging the daemon restart');
    });

    test('keeps a title that merely mentions a title label', () async {
      adapter.responseToReturn = _reply('Fix the title: update README');
      final attempt = await TitleService(adapter: adapter).generateTitle(
        sessionId: 'title-mention',
        openingMessage: _opener('the README title is outdated'),
      );

      expect(attempt.outcome, TitleAttemptOutcome.generated);
      expect(attempt.title, 'Fix the title: update README');
    });

    test('rejects a title label that carries nothing after it', () async {
      adapter.responseToReturn = _reply(
        'Here is a title for this conversation:',
      );
      final attempt = await TitleService(adapter: adapter).generateTitle(
        sessionId: 'empty-preamble',
        openingMessage: _opener('my daemon restart hangs on macOS'),
      );

      expect(attempt.outcome, TitleAttemptOutcome.emptyOutput);
      expect(attempt.title, isNull);
    });

    test(
      'skips a brace in the preamble and reads the JSON title after it',
      () async {
        adapter.responseToReturn = _reply(
          'Use {this} as the label: {"title": "Braced Preamble Title"}',
        );
        final attempt = await TitleService(adapter: adapter).generateTitle(
          sessionId: 'braced-preamble',
          openingMessage: _opener('name the braced preamble work'),
        );

        expect(attempt.outcome, TitleAttemptOutcome.generated);
        expect(attempt.title, 'Braced Preamble Title');
      },
    );

    test('never splits a surrogate pair at the stored title cap', () async {
      final longTitle = '${List.filled(79, 't').join()}😀extra';
      adapter.responseToReturn = _reply('{"title": "$longTitle"}');
      final attempt = await TitleService(adapter: adapter).generateTitle(
        sessionId: 'surrogate-title',
        openingMessage: _opener('trim the long generated title'),
      );

      expect(attempt.title, List.filled(79, 't').join());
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

    test(
      'keeps an Arabic title intact through extraction and cleaning',
      () async {
        adapter.responseToReturn = _reply(
          '{"title": "تطوير تطبيق ديسكتوب ذكي"}',
        );
        final attempt = await TitleService(adapter: adapter).generateTitle(
          sessionId: 'arabic-title',
          openingMessage: _opener('كيف أنشئ تطبيق ديسكتوب ذكي؟'),
        );

        expect(attempt.outcome, TitleAttemptOutcome.generated);
        expect(attempt.title, 'تطوير تطبيق ديسكتوب ذكي');
      },
    );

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
      for (final greeting in [
        'hi!',
        'Good morning',
        'thanks!',
        'السلام عليكم',
      ]) {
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

    test(
      'recovers the opener from the first real user message, not a machine entry',
      () async {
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
              sessionId: 'machine-first',
              model: 'new-model',
              providerId: 'new-provider',
              title: 'Placeholder',
              titleStatus: SessionTitleStatus.pending,
              createdAt: now,
              updatedAt: now,
            ),
          );
          sessions.db.replaceMessages('machine-first', [
            Message(
              role: MessageRole.user,
              content: 'Background task t finished.',
              metadata: const {
                'message_id': 'background:t',
                MessageHistoryIdentity.originKindKey:
                    MessageHistoryIdentity.backgroundResultOriginKind,
              },
            ),
            Message(
              role: MessageRole.user,
              content: 'Fix the daemon restart',
              metadata: const {'request_id': 'r1'},
            ),
          ]);
          runtime.liveSignature = const RouteSignature(
            providerInstanceId: 'new-provider',
            templateId: 'opencode-go',
            protocol: 'openai',
            normalizedBaseUrl: 'https://new.example/v1',
            modelId: 'new-model',
            configRevision: 1,
            credentialRevision: 1,
          );
          runtime.providerAdapters['new-provider'] = FakeLLMAdapter()
            ..responseToReturn = _reply('{"title": "Fix Daemon Restart"}');

          final updated = await TitleService().recoverPendingTitles();

          expect(updated, 1);
          expect(
            sessions.getSession('machine-first')!.title,
            'Fix Daemon Restart',
          );
          expect(
            runtime.providerAdapters['new-provider']!.lastHistory!.last.content,
            'Fix the daemon restart',
          );
        } finally {
          SessionManager.resetForTesting();
          state.dispose();
          await getIt.reset();
        }
      },
    );

    test('waits behind the turn for the shared rate-limit permit', () async {
      await getIt.reset();
      SessionManager.resetForTesting();
      final state = AgentStateDatabase.inMemory();
      getIt.registerSingleton<AgentStateDatabase>(state);
      final sessions = SessionManager();
      getIt.registerSingleton<SessionManager>(sessions);
      final repo = ProviderInstanceRepository.fromDatabase(state.db);
      final now = DateTime.utc(2026, 12, 14, 12);
      repo.createInstance(
        ProviderInstance(
          id: 'limited-provider',
          templateId: 'opencode-go',
          displayName: 'Limited provider',
          protocol: 'openai',
          authMethod: ProviderAuthMethod.apiKey,
          defaultModel: 'new-model',
          status: InstanceStatus.ready,
          requestsPerMinute: 1,
          createdAt: now,
          updatedAt: now,
        ),
      );
      // The shared window already holds the turn's request; the next tick
      // lands exactly inside it and the one after opens the next window.
      final ticks = <DateTime>[
        now,
        now.add(const Duration(seconds: 1)),
        now.add(const Duration(minutes: 1, seconds: 1)),
      ];
      var clockReads = 0;
      final limiter = ProviderRateLimiter(
        now: () {
          final tick =
              ticks[clockReads < ticks.length ? clockReads : ticks.length - 1];
          clockReads++;
          return tick;
        },
        random: Random(1),
      );
      final notices = <Map<String, dynamic>>[];
      final recovery = RuntimeRecoveryService(
        repo,
        limiter,
        noticeSink: notices.add,
      );
      final runtime = _FakeRuntime(
        Config(
          environment: const {},
          modelAwarePolicy: ModelAwareRuntimePolicy.defaults,
        ),
        repo,
        rateLimiter: limiter,
        recoveryService: recovery,
      );
      getIt.registerSingleton<AgentRuntimeService>(runtime);
      try {
        sessions.db.saveSession(
          SessionState(
            sessionId: 'rate-limited-route',
            model: 'new-model',
            providerId: 'limited-provider',
            title: 'Rate limit placeholder',
            titleStatus: SessionTitleStatus.pending,
            createdAt: now,
            updatedAt: now,
          ),
        );
        final calls = <String>[];
        final provider = FakeLLMAdapter()
          ..responseToReturn = _reply('{"title": "Waits Behind Turn"}')
          ..onCall = () => calls.add('provider');
        runtime.providerAdapters['limited-provider'] = provider;

        final signature = runtime.resolveSignature(
          providerId: 'limited-provider',
          modelId: 'new-model',
        );
        await runtime
            .adapterForTurn(signature, sessionId: 'rate-limited-route')
            .generateResponse([
              Message(role: MessageRole.user, content: 'the turn request'),
            ]);
        // The turn was stopped after its request: a title that wrongly shared
        // the turn's cancel token would abort instead of waiting for its slot.
        recovery.abort('rate-limited-route');

        final attempt = await TitleService().generateTitle(
          sessionId: 'rate-limited-route',
          openingMessage: _opener('the turn request'),
        );

        expect(attempt.title, 'Waits Behind Turn');
        expect(attempt.providerInstanceId, 'limited-provider');
        expect(calls, ['provider', 'provider']);
        expect(provider.optionsSeen, hasLength(2));
        expect(
          provider.optionsSeen.last.providerInstanceId,
          'limited-provider',
        );
        // Two title-side window checks: the denied probe, then the slot.
        expect(clockReads, 3);
        expect(notices, isEmpty);
      } finally {
        SessionManager.resetForTesting();
        state.dispose();
        await getIt.reset();
      }
    });

    test(
      'a timed-out title never takes the permit or sends a ghost request',
      () async {
        await getIt.reset();
        SessionManager.resetForTesting();
        final state = AgentStateDatabase.inMemory();
        getIt.registerSingleton<AgentStateDatabase>(state);
        final sessions = SessionManager();
        getIt.registerSingleton<SessionManager>(sessions);
        final repo = ProviderInstanceRepository.fromDatabase(state.db);
        final now = DateTime.utc(2026, 12, 14, 12);
        repo.createInstance(
          ProviderInstance(
            id: 'limited-provider',
            templateId: 'opencode-go',
            displayName: 'Limited provider',
            protocol: 'openai',
            authMethod: ProviderAuthMethod.apiKey,
            defaultModel: 'new-model',
            status: InstanceStatus.ready,
            requestsPerMinute: 1,
            createdAt: now,
            updatedAt: now,
          ),
        );
        var current = now;
        final limiter = ProviderRateLimiter(
          now: () => current,
          random: _ZeroRandom(),
        );
        final notices = <Map<String, dynamic>>[];
        final recovery = RuntimeRecoveryService(
          repo,
          limiter,
          noticeSink: notices.add,
        );
        final runtime = _FakeRuntime(
          Config(
            environment: const {},
            modelAwarePolicy: ModelAwareRuntimePolicy.defaults,
          ),
          repo,
          rateLimiter: limiter,
          recoveryService: recovery,
        );
        getIt.registerSingleton<AgentRuntimeService>(runtime);
        final titleService = TitleService(
          requestTimeout: const Duration(milliseconds: 15),
        );
        try {
          sessions.db.saveSession(
            SessionState(
              sessionId: 'ghost-title',
              model: 'new-model',
              providerId: 'limited-provider',
              title: 'Ghost title placeholder',
              titleStatus: SessionTitleStatus.pending,
              createdAt: now,
              updatedAt: now,
            ),
          );
          final provider = FakeLLMAdapter()
            ..responseToReturn = _reply('{"title": "Ghost Title"}');
          runtime.providerAdapters['limited-provider'] = provider;
          final signature = runtime.resolveSignature(
            providerId: 'limited-provider',
            modelId: 'new-model',
          );

          // The turn takes the sole permit for the current window.
          await runtime
              .adapterForTurn(signature, sessionId: 'ghost-title')
              .generateResponse([
                Message(role: MessageRole.user, content: 'a real turn request'),
              ]);
          expect(provider.optionsSeen, hasLength(1));

          // The title probes while the window is almost open, so an uncancelled
          // waiter would wake, take the reset window's permit, and send.
          current = now.add(
            const Duration(minutes: 1) - const Duration(milliseconds: 40),
          );
          final attempt = await titleService.generateTitle(
            sessionId: 'ghost-title',
            openingMessage: _opener('a real turn request'),
          );

          expect(attempt.outcome, TitleAttemptOutcome.timedOut);
          expect(attempt.title, isNull);

          // The window opens: the cancelled waiter must not wake and send.
          current = now.add(const Duration(minutes: 2));
          await Future<void>.delayed(const Duration(milliseconds: 100));

          expect(provider.optionsSeen, hasLength(1));
          expect(
            sessions.getSession('ghost-title')?.titleStatus,
            SessionTitleStatus.pending,
          );
          expect(notices, isEmpty);
        } finally {
          SessionManager.resetForTesting();
          state.dispose();
          await getIt.reset();
        }
      },
    );

    test(
      'never falls back to the live signature when the persisted route fails',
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
        try {
          final now = DateTime.utc(2026, 12, 14);
          sessions.db.saveSession(
            SessionState(
              sessionId: 'deleted-route',
              model: 'gone-model',
              providerId: 'deleted-provider',
              title: 'Deleted route placeholder',
              titleStatus: SessionTitleStatus.pending,
              createdAt: now,
              updatedAt: now,
            ),
          );
          runtime.unresolvableProviders.add('deleted-provider');
          runtime.liveSignature = const RouteSignature(
            providerInstanceId: 'live-provider',
            templateId: 'opencode-go',
            protocol: 'openai',
            normalizedBaseUrl: 'https://old.example/v1',
            modelId: 'deepseek-v4.1-flash',
            configRevision: 1,
            credentialRevision: 1,
          );
          runtime.providerAdapters['live-provider'] = FakeLLMAdapter()
            ..responseToReturn = _reply('{"title": "Stale Live Title"}');
          final service = TitleService();

          final attempt = await service.generateTitle(
            sessionId: 'deleted-route',
            openingMessage: _opener('Study the deleted persisted route'),
          );

          expect(attempt.outcome, TitleAttemptOutcome.noRoute);
          expect(attempt.title, isNull);
          expect(attempt.providerInstanceId, isNull);
          expect(service.titleProviderInstanceId('deleted-route'), isNull);
          expect(
            runtime.providerAdapters['live-provider']!.lastHistory,
            isNull,
          );
          expect(
            sessions.getSession('deleted-route')?.titleStatus,
            SessionTitleStatus.pending,
          );
        } finally {
          SessionManager.resetForTesting();
          state.dispose();
          await getIt.reset();
        }
      },
    );

    test(
      'falls back to the live signature only when the row lacks metadata',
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
        try {
          final now = DateTime.utc(2026, 12, 14);
          sessions.db.saveSession(
            SessionState(
              sessionId: 'metadata-less-route',
              model: 'deepseek-v4.1-flash',
              providerId: null,
              title: 'Live route placeholder',
              titleStatus: SessionTitleStatus.pending,
              createdAt: now,
              updatedAt: now,
            ),
          );
          runtime.liveSignature = const RouteSignature(
            providerInstanceId: 'live-provider',
            templateId: 'opencode-go',
            protocol: 'openai',
            normalizedBaseUrl: 'https://old.example/v1',
            modelId: 'live-model',
            configRevision: 1,
            credentialRevision: 1,
          );
          runtime.providerAdapters['live-provider'] = FakeLLMAdapter()
            ..responseToReturn = _reply('{"title": "Live Route Title"}');
          final service = TitleService();

          final attempt = await service.generateTitle(
            sessionId: 'metadata-less-route',
            openingMessage: _opener('Study the live signature route'),
          );

          expect(attempt.title, 'Live Route Title');
          expect(attempt.providerInstanceId, 'live-provider');
          expect(
            service.titleProviderInstanceId('metadata-less-route'),
            'live-provider',
          );
          expect(
            runtime.providerAdapters['live-provider']!.lastModelOverride,
            'live-model',
          );
        } finally {
          SessionManager.resetForTesting();
          state.dispose();
          await getIt.reset();
        }
      },
    );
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
      expect(adapter.optionsSeen.first.maxOutputTokens, 4096);
      expect(adapter.optionsSeen.last.maxOutputTokens, isNull);
    });

    test(
      'remembers the rejected output bound for the route across rate-limited calls',
      () async {
        await getIt.reset();
        SessionManager.resetForTesting();
        final state = AgentStateDatabase.inMemory();
        getIt.registerSingleton<AgentStateDatabase>(state);
        final sessions = SessionManager();
        getIt.registerSingleton<SessionManager>(sessions);
        final repo = ProviderInstanceRepository.fromDatabase(state.db);
        final now = DateTime.utc(2026, 12, 14, 12);
        repo.createInstance(
          ProviderInstance(
            id: 'limited-provider',
            templateId: 'opencode-go',
            displayName: 'Limited provider',
            protocol: 'openai',
            authMethod: ProviderAuthMethod.apiKey,
            defaultModel: 'new-model',
            status: InstanceStatus.ready,
            requestsPerMinute: 60,
            createdAt: now,
            updatedAt: now,
          ),
        );
        final runtime = _FakeRuntime(
          Config(
            environment: const {},
            modelAwarePolicy: ModelAwareRuntimePolicy.defaults,
          ),
          repo,
          rateLimiter: ProviderRateLimiter(),
        );
        getIt.registerSingleton<AgentRuntimeService>(runtime);
        try {
          sessions.db.saveSession(
            SessionState(
              sessionId: 'cached-bound',
              model: 'new-model',
              providerId: 'limited-provider',
              title: 'Bound placeholder',
              titleStatus: SessionTitleStatus.pending,
              createdAt: now,
              updatedAt: now,
            ),
          );
          final provider = _BoundRejectingAdapter()
            ..responseToReturn = _reply('{"title": "First Limited Title"}');
          runtime.providerAdapters['limited-provider'] = provider;
          final service = TitleService();

          final first = await service.generateTitle(
            sessionId: 'cached-bound',
            openingMessage: _opener('first rate limited opener'),
          );
          provider.responseToReturn = _reply(
            '{"title": "Second Limited Title"}',
          );
          final second = await service.generateTitle(
            sessionId: 'cached-bound',
            openingMessage: _opener('second rate limited opener'),
          );

          expect(first.title, 'First Limited Title');
          expect(second.title, 'Second Limited Title');
          // The fresh rate-limit wrapper per request must not reset the learned
          // capability: one bounded 400, then unbounded requests only.
          expect(provider.optionsSeen, hasLength(3));
          expect(
            provider.optionsSeen.where(
              (option) => option.maxOutputTokens != null,
            ),
            hasLength(1),
          );
        } finally {
          SessionManager.resetForTesting();
          state.dispose();
          await getIt.reset();
        }
      },
    );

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

    test(
      'retries once with thinking off when thinking consumed the whole reply',
      () async {
        adapter.scriptedOutcomes.addAll([
          AgentResponse(
            message: Message(
              role: MessageRole.assistant,
              content: '',
              reasoning: 'thinking about the opener at length',
            ),
            finishReason: LLMFinishReason.length,
          ),
          _reply('{"title": "Recovered After Thinking"}'),
        ]);

        final attempt = await TitleService(adapter: adapter).generateTitle(
          sessionId: 'thinking-starved',
          openingMessage: _opener('Name the thinking starved opener'),
        );

        expect(attempt.title, 'Recovered After Thinking');
        expect(adapter.optionsSeen, hasLength(2));
        final retryDirective = adapter.optionsSeen.last.thinkingDirective;
        expect(retryDirective, isA<ThinkingToggleDirective>());
        expect((retryDirective as ThinkingToggleDirective).enabled, isFalse);
      },
    );

    test(
      'uses the lowest catalogue thinking option with room to think',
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
        getIt.registerSingleton<RouteCapabilityResolver>(
          _FakeRouteCapabilityResolver(
            const ThinkingControlDescriptor(
              status: ThinkingCapabilityStatus.supported,
              options: [
                ThinkingControlOption(id: 'high', label: 'High'),
                ThinkingControlOption(id: 'low', label: 'Low'),
              ],
              capabilityRevision: 'test',
              source: 'test',
            ),
            const {'low': OpenAiEffortDirective('low')},
          ),
        );
        try {
          final now = DateTime.utc(2026, 12, 14);
          sessions.db.saveSession(
            SessionState(
              sessionId: 'lowest-thinking',
              model: 'thinking-model',
              providerId: 'provider-1',
              title: 'Placeholder',
              titleStatus: SessionTitleStatus.pending,
              createdAt: now,
              updatedAt: now,
            ),
          );
          final provider = FakeLLMAdapter()
            ..responseToReturn = _reply('{"title": "Lowest Thinking Title"}');
          runtime.providerAdapters['provider-1'] = provider;

          final attempt = await TitleService().generateTitle(
            sessionId: 'lowest-thinking',
            openingMessage: _opener('Study the lowest thinking route'),
          );

          expect(attempt.title, 'Lowest Thinking Title');
          expect(provider.optionsSeen, hasLength(1));
          final options = provider.optionsSeen.single;
          expect(options.thinkingMode, 'low');
          expect(options.thinkingDirective, isA<OpenAiEffortDirective>());
          expect(
            (options.thinkingDirective as OpenAiEffortDirective).effort,
            'low',
          );
          // Lowest is still thinking, so the bound leaves it room.
          expect(options.maxOutputTokens, 4096);
        } finally {
          SessionManager.resetForTesting();
          state.dispose();
          await getIt.reset();
        }
      },
    );

    test('uses the catalogue off option with the small bound', () async {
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
      getIt.registerSingleton<RouteCapabilityResolver>(
        _FakeRouteCapabilityResolver(
          const ThinkingControlDescriptor(
            status: ThinkingCapabilityStatus.supported,
            options: [
              ThinkingControlOption(id: 'high', label: 'High'),
              ThinkingControlOption(id: 'off', label: 'Off', isOff: true),
            ],
            capabilityRevision: 'test',
            source: 'test',
          ),
          const {'off': ThinkingToggleDirective(enabled: false)},
        ),
      );
      try {
        final now = DateTime.utc(2026, 12, 14);
        sessions.db.saveSession(
          SessionState(
            sessionId: 'off-thinking',
            model: 'thinking-model',
            providerId: 'provider-1',
            title: 'Placeholder',
            titleStatus: SessionTitleStatus.pending,
            createdAt: now,
            updatedAt: now,
          ),
        );
        final provider = FakeLLMAdapter()
          ..responseToReturn = _reply('{"title": "Thinking Off Title"}');
        runtime.providerAdapters['provider-1'] = provider;

        final attempt = await TitleService().generateTitle(
          sessionId: 'off-thinking',
          openingMessage: _opener('Study the thinking off route'),
        );

        expect(attempt.title, 'Thinking Off Title');
        final options = provider.optionsSeen.single;
        expect(options.thinkingMode, 'off');
        expect(options.thinkingDirective, isA<ThinkingToggleDirective>());
        expect(
          (options.thinkingDirective as ThinkingToggleDirective).enabled,
          isFalse,
        );
        // Thinking is off, so the small bound cannot starve the text.
        expect(options.maxOutputTokens, 500);
      } finally {
        SessionManager.resetForTesting();
        state.dispose();
        await getIt.reset();
      }
    });

    test('does not retry when thinking was already off', () async {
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
      getIt.registerSingleton<RouteCapabilityResolver>(
        _FakeRouteCapabilityResolver(
          const ThinkingControlDescriptor(
            status: ThinkingCapabilityStatus.supported,
            options: [
              ThinkingControlOption(id: 'high', label: 'High'),
              ThinkingControlOption(id: 'off', label: 'Off', isOff: true),
            ],
            capabilityRevision: 'test',
            source: 'test',
          ),
          const {'off': ThinkingToggleDirective(enabled: false)},
        ),
      );
      try {
        final now = DateTime.utc(2026, 12, 14);
        sessions.db.saveSession(
          SessionState(
            sessionId: 'already-off-starved',
            model: 'thinking-model',
            providerId: 'provider-1',
            title: 'Placeholder',
            titleStatus: SessionTitleStatus.pending,
            createdAt: now,
            updatedAt: now,
          ),
        );
        final provider = FakeLLMAdapter()
          ..scriptedOutcomes.addAll([
            AgentResponse(
              message: Message(
                role: MessageRole.assistant,
                content: '',
                reasoning: 'still thinking',
              ),
              finishReason: LLMFinishReason.length,
            ),
            _reply('{"title": "Must Not Be Asked Twice"}'),
          ]);
        runtime.providerAdapters['provider-1'] = provider;

        final attempt = await TitleService().generateTitle(
          sessionId: 'already-off-starved',
          openingMessage: _opener('Study the already off route'),
        );

        expect(attempt.outcome, TitleAttemptOutcome.emptyOutput);
        expect(provider.optionsSeen, hasLength(1));
      } finally {
        SessionManager.resetForTesting();
        state.dispose();
        await getIt.reset();
      }
    });

    test(
      'retry lowers an effort directive to none the chat codec can carry',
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
        getIt.registerSingleton<RouteCapabilityResolver>(
          _FakeRouteCapabilityResolver(
            const ThinkingControlDescriptor(
              status: ThinkingCapabilityStatus.supported,
              options: [
                ThinkingControlOption(id: 'high', label: 'High'),
                ThinkingControlOption(id: 'low', label: 'Low'),
              ],
              capabilityRevision: 'test',
              source: 'test',
            ),
            const {'low': OpenAiEffortDirective('low')},
          ),
        );
        try {
          final now = DateTime.utc(2026, 12, 14);
          sessions.db.saveSession(
            SessionState(
              sessionId: 'effort-retry',
              model: 'thinking-model',
              providerId: 'provider-1',
              title: 'Placeholder',
              titleStatus: SessionTitleStatus.pending,
              createdAt: now,
              updatedAt: now,
            ),
          );
          final provider = FakeLLMAdapter()
            ..scriptedOutcomes.addAll([
              AgentResponse(
                message: Message(
                  role: MessageRole.assistant,
                  content: '',
                  reasoning: 'thinking at low effort',
                ),
                finishReason: LLMFinishReason.length,
              ),
              _reply('{"title": "Effort None Title"}'),
            ]);
          runtime.providerAdapters['provider-1'] = provider;

          final attempt = await TitleService().generateTitle(
            sessionId: 'effort-retry',
            openingMessage: _opener('Study the effort retry route'),
          );

          expect(attempt.title, 'Effort None Title');
          expect(provider.optionsSeen, hasLength(2));
          final retryDirective = provider.optionsSeen.last.thinkingDirective;
          expect(retryDirective, isA<OpenAiEffortDirective>());
          expect((retryDirective as OpenAiEffortDirective).effort, 'none');
        } finally {
          SessionManager.resetForTesting();
          state.dispose();
          await getIt.reset();
        }
      },
    );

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

    test('skips a session with active durable work', () async {
      saveSession(
        sessionId: 'active-work-recovery',
        model: 'deepseek-v4.1-flash',
        providerId: 'provider-1',
        history: [_opener('Upgrade the pending title now')],
      );
      routeAdapter('provider-1', 'Recovered Title');
      final persisted = PersistedRuntimeStateRepository.fromState(state);
      getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
      persisted.executionState.enqueueWorkItem(
        workItemId: 'work-active-recovery',
        sessionId: 'active-work-recovery',
        requestId: 'request-active-recovery',
        state: SessionWorkState.running,
      );

      final recovered = await TitleService().recoverPendingTitles();

      expect(recovered, 0);
      expect(runtime.providerAdapters['provider-1']!.lastHistory, isNull);
      expect(
        sessions.getSession('active-work-recovery')?.titleStatus,
        SessionTitleStatus.pending,
      );
    });

    test('recovers a session whose durable work has no live turn', () async {
      saveSession(
        sessionId: 'blocked-work-recovery',
        model: 'deepseek-v4.1-flash',
        providerId: 'provider-1',
        history: [_opener('Upgrade the pending title now')],
      );
      routeAdapter('provider-1', 'Recovered Blocked Title');
      final persisted = PersistedRuntimeStateRepository.fromState(state);
      getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
      persisted.executionState.enqueueWorkItem(
        workItemId: 'work-blocked-recovery',
        sessionId: 'blocked-work-recovery',
        requestId: 'request-blocked-recovery',
        state: SessionWorkState.blocked,
      );

      final recovered = await TitleService().recoverPendingTitles();

      expect(recovered, 1);
      expect(
        sessions.getSession('blocked-work-recovery')?.title,
        'Recovered Blocked Title',
      );
      expect(
        sessions.getSession('blocked-work-recovery')?.titleStatus,
        SessionTitleStatus.finalized,
      );
    });

    test(
      'spends the same three-attempt budget across recovery passes',
      () async {
        saveSession(
          sessionId: 'recovery-budget',
          model: 'deepseek-v4.1-flash',
          providerId: 'provider-1',
          history: [_opener('Upgrade the pending title now')],
        );
        final failing = FakeLLMAdapter()
          ..errorToThrow = Exception('provider down');
        runtime.providerAdapters['provider-1'] = failing;
        final titleService = TitleService();
        getIt.registerSingleton<TitleService>(titleService);

        for (var pass = 0; pass < 5; pass++) {
          expect(await titleService.recoverPendingTitles(), 0);
        }

        expect(failing.optionsSeen, hasLength(3));
        expect(
          sessions.getSession('recovery-budget')?.titleStatus,
          SessionTitleStatus.pending,
        );
      },
    );

    test(
      'announces a recovered title so an open client updates live',
      () async {
        saveSession(
          sessionId: 'recovered-announce',
          model: 'deepseek-v4.1-flash',
          providerId: 'provider-1',
          history: [_opener('Upgrade the pending title now')],
        );
        routeAdapter('provider-1', 'Announced Recovery Title');
        final announced = <(String, String)>[];
        final titleService = TitleService(
          onTitleRecovered: (sessionId, title) =>
              announced.add((sessionId, title)),
        );

        final recovered = await titleService.recoverPendingTitles();

        expect(recovered, 1);
        expect(announced, [('recovered-announce', 'Announced Recovery Title')]);
      },
    );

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
