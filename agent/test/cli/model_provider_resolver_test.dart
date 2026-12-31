import 'package:sanad_agent/cli/models/model_provider_resolver.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/provider_runtime/env_file_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/session_repository.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:test/test.dart';
import '../support/isolated_sanad_test_home.dart';

void main() {
  useIsolatedSanadTestHome();
  group('ModelProviderResolver', () {
    late ProviderInstanceRepository repo;

    final defaultProvider = ProviderInstance(
      id: 'prov-opencode-1',
      templateId: 'opencode-go',
      displayName: 'OpenCode Go',
      protocol: 'openai',
      authMethod: 'api_key',
      defaultModel: 'deepseek-v4-flash',
      status: 'active',
      isDefault: true,
      configRevision: 1,
      credentialRevision: 1,
      requestsPerMinute: 60,
      allowAutoFailover: false,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );

    final chatGptProvider = ProviderInstance(
      id: 'prov-chatgpt-2',
      templateId: 'openai-codex',
      displayName: 'ChatGPT',
      protocol: 'openai',
      authMethod: 'oauth',
      defaultModel: 'gpt-5.6-sol',
      status: 'active',
      isDefault: false,
      configRevision: 1,
      credentialRevision: 1,
      requestsPerMinute: 60,
      allowAutoFailover: false,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );

    setUp(() {
      repo = ProviderInstanceRepository.inMemory();
      repo.createInstance(defaultProvider);
      repo.createInstance(chatGptProvider);

      // Populate model cache
      repo.upsertModelCache(
        instanceId: defaultProvider.id,
        cacheKey: 'models',
        models: [
          {'value': 'deepseek-v4-flash', 'label': 'DeepSeek Flash'},
          {'value': 'deepseek-r1', 'label': 'DeepSeek R1'},
        ],
        fetchedAt: DateTime.now(),
        source: 'test',
        configRevision: 1,
        credentialRevision: 1,
      );

      repo.upsertModelCache(
        instanceId: chatGptProvider.id,
        cacheKey: 'models',
        models: [
          {'value': 'gpt-5.6-sol', 'label': 'GPT 5.6 Sol'},
          {'value': 'gpt-5.4', 'label': 'GPT 5.4 Standard'},
          {'value': 'gpt-4o', 'label': 'GPT 4o'},
        ],
        fetchedAt: DateTime.now(),
        source: 'test',
        configRevision: 1,
        credentialRevision: 1,
      );
    });

    test(
      'resolves default provider and default model when no flags are given',
      () {
        final resolver = ModelProviderResolver(repositoryOverride: repo);
        final res = resolver.resolve();

        expect(res.isSuccess, isTrue);
        expect(res.resolved!.providerId, equals('prov-opencode-1'));
        expect(res.resolved!.providerName, equals('OpenCode Go'));
        expect(res.resolved!.modelName, equals('deepseek-v4-flash'));
      },
    );

    ProviderInstance instance({
      required String id,
      required String templateId,
      required String displayName,
      String? defaultModel,
      bool isDefault = false,
    }) => ProviderInstance(
      id: id,
      templateId: templateId,
      displayName: displayName,
      protocol: 'openai',
      authMethod: 'api_key',
      defaultModel: defaultModel,
      status: 'active',
      isDefault: isDefault,
      configRevision: 1,
      credentialRevision: 1,
      requestsPerMinute: 60,
      allowAutoFailover: false,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );

    ProviderInstanceRepository repoWith({
      required ProviderInstance provider,
      List<String> cachedModels = const [],
    }) {
      final local = ProviderInstanceRepository.inMemory();
      local.createInstance(provider);
      if (cachedModels.isNotEmpty) {
        local.upsertModelCache(
          instanceId: provider.id,
          cacheKey: 'models',
          models: [
            for (final value in cachedModels) {'value': value, 'label': value},
          ],
          fetchedAt: DateTime.now(),
          source: 'test',
          configRevision: 1,
          credentialRevision: 1,
        );
      }
      return local;
    }

    test('the database route wins over .env for provider, model and thinking', () async {
      // .env names another provider and model; a new conversation's route
      // comes from the database default, with the thinking level that route
      // advertises as its default.
      await EnvFileService().upsert({
        'ACTIVE_PROVIDER': 'openai-codex',
        'LLM_MODEL': 'gpt-5.4',
      });
      final local = repoWith(
        provider: instance(
          id: 'prov-opencode-1',
          templateId: 'opencode-go',
          displayName: 'OpenCode Go',
          defaultModel: 'deepseek-v4.1-flash',
          isDefault: true,
        ),
        cachedModels: ['deepseek-v4.1-flash'],
      );

      final res = ModelProviderResolver(repositoryOverride: local).resolve();

      expect(res.isSuccess, isTrue);
      expect(res.resolved!.providerId, equals('prov-opencode-1'));
      expect(res.resolved!.modelName, equals('deepseek-v4.1-flash'));
      expect(res.resolved!.thinkingMode, equals('high'));
      expect(res.resolved!.modelName, isNot(equals('gpt-5.4')));
    });

    test('a lone --model resolves its provider from the owner', () {
      final local = repoWith(
        provider: instance(
          id: 'prov-opencode-1',
          templateId: 'opencode-go',
          displayName: 'OpenCode Go',
          isDefault: true,
        ),
        cachedModels: ['deepseek-v4.1-flash'],
      );

      final res = ModelProviderResolver(
        repositoryOverride: local,
      ).resolve(requestedModel: 'deepseek-v4.1-flash');

      expect(res.isSuccess, isTrue);
      expect(res.resolved!.providerId, equals('prov-opencode-1'));
      expect(res.resolved!.modelName, equals('deepseek-v4.1-flash'));
    });

    test("a lone --provider resolves that provider's selected model", () {
      final local = repoWith(
        provider: instance(
          id: 'prov-opencode-1',
          templateId: 'opencode-go',
          displayName: 'OpenCode Go',
          defaultModel: 'deepseek-v4.1-flash',
          isDefault: true,
        ),
        cachedModels: ['deepseek-v4.1-flash', 'deepseek-v4-flash'],
      );

      final res = ModelProviderResolver(
        repositoryOverride: local,
      ).resolve(requestedProvider: 'opencode-go');

      expect(res.isSuccess, isTrue);
      expect(res.resolved!.providerId, equals('prov-opencode-1'));
      expect(res.resolved!.modelName, equals('deepseek-v4.1-flash'));
    });

    test('fails plainly when no selection and no default model exist', () {
      final local = repoWith(
        provider: instance(
          id: 'prov-opencode-1',
          templateId: 'opencode-go',
          displayName: 'OpenCode Go',
          isDefault: true,
        ),
        cachedModels: ['deepseek-v4-flash-vision-exp'],
      );

      final res = ModelProviderResolver(repositoryOverride: local).resolve();

      expect(res.isSuccess, isFalse);
      expect(res.errorMessage, contains('No model'));
    });

    test('fails plainly instead of using the first instance', () {
      final local = repoWith(
        provider: instance(
          id: 'prov-chatgpt-1',
          templateId: 'openai-codex',
          displayName: 'ChatGPT',
          defaultModel: 'gpt-5.6-sol',
        ),
        cachedModels: ['gpt-5.6-sol'],
      );

      final res = ModelProviderResolver(repositoryOverride: local).resolve();

      expect(res.isSuccess, isFalse);
      expect(res.errorMessage, contains('No default provider instance'));
    });

    test(
      'without a state database an unflagged run does not pass default/default',
      () {
        final res = ModelProviderResolver().resolve();

        expect(res.isSuccess, isFalse);
        expect(res.errorMessage, contains('No AI providers configured'));
      },
    );

    test('an injected client keeps the default/default pass-through', () {
      final res = ModelProviderResolver(allowFallback: true).resolve();

      expect(res.isSuccess, isTrue);
      expect(res.resolved!.providerId, equals('default'));
      expect(res.resolved!.modelName, equals('default'));
    });

    test('explicit flags win over the route', () {
      final local = repoWith(
        provider: instance(
          id: 'prov-opencode-1',
          templateId: 'opencode-go',
          displayName: 'OpenCode Go',
          defaultModel: 'deepseek-v4.1-flash',
          isDefault: true,
        ),
        cachedModels: ['deepseek-v4.1-flash', 'deepseek-v4-flash'],
      );

      final res = ModelProviderResolver(repositoryOverride: local).resolve(
        requestedProvider: 'OpenCode Go',
        requestedModel: 'deepseek-v4-flash',
      );

      expect(res.isSuccess, isTrue);
      expect(res.resolved!.providerId, equals('prov-opencode-1'));
      expect(res.resolved!.modelName, equals('deepseek-v4-flash'));
    });

    test('resolves provider by human-friendly name (case-insensitive)', () {
      final resolver = ModelProviderResolver(repositoryOverride: repo);
      final res = resolver.resolve(requestedProvider: 'chatgpt');

      expect(res.isSuccess, isTrue);
      expect(res.resolved!.providerId, equals('prov-chatgpt-2'));
      expect(res.resolved!.providerName, equals('ChatGPT'));
      expect(res.resolved!.modelName, equals('gpt-5.6-sol'));
    });

    test('resolves provider by templateId', () {
      final resolver = ModelProviderResolver(repositoryOverride: repo);
      final res = resolver.resolve(requestedProvider: 'openai-codex');

      expect(res.isSuccess, isTrue);
      expect(res.resolved!.providerId, equals('prov-chatgpt-2'));
      expect(res.resolved!.modelName, equals('gpt-5.6-sol'));
    });

    test('resolves provider by UUID', () {
      final resolver = ModelProviderResolver(repositoryOverride: repo);
      final res = resolver.resolve(requestedProvider: 'prov-chatgpt-2');

      expect(res.isSuccess, isTrue);
      expect(res.resolved!.providerId, equals('prov-chatgpt-2'));
    });

    test('resolves model when available on default provider', () {
      final resolver = ModelProviderResolver(repositoryOverride: repo);
      final res = resolver.resolve(requestedModel: 'deepseek-r1');

      expect(res.isSuccess, isTrue);
      expect(res.resolved!.providerId, equals('prov-opencode-1'));
      expect(res.resolved!.modelName, equals('deepseek-r1'));
    });

    test('resolves model when explicitly pairing provider and valid model', () {
      final resolver = ModelProviderResolver(repositoryOverride: repo);
      final res = resolver.resolve(
        requestedProvider: 'ChatGPT',
        requestedModel: 'gpt-5.4',
      );

      expect(res.isSuccess, isTrue);
      expect(res.resolved!.providerId, equals('prov-chatgpt-2'));
      expect(res.resolved!.modelName, equals('gpt-5.4'));
    });

    test(
      'rejects model not on default provider and hints at provider where it exists',
      () {
        final resolver = ModelProviderResolver(repositoryOverride: repo);
        final res = resolver.resolve(requestedModel: 'gpt-5.4');

        expect(res.isSuccess, isFalse);
        expect(
          res.errorMessage,
          contains(
            'Model "gpt-5.4" is not available under provider "OpenCode Go"',
          ),
        );
        expect(
          res.hintMessage,
          contains('--provider "ChatGPT" --model "gpt-5.4"'),
        );
      },
    );

    test('rejects model not found in any provider with models listing hint', () {
      final resolver = ModelProviderResolver(repositoryOverride: repo);
      final res = resolver.resolve(requestedModel: 'claude-non-existent');

      expect(res.isSuccess, isFalse);
      expect(
        res.errorMessage,
        contains(
          'Model "claude-non-existent" was not found in any configured provider',
        ),
      );
      expect(res.hintMessage, contains('Run "sanad models"'));
    });

    test('rejects unknown provider name with list of configured providers', () {
      final resolver = ModelProviderResolver(repositoryOverride: repo);
      final res = resolver.resolve(requestedProvider: 'Anthropic');

      expect(res.isSuccess, isFalse);
      expect(res.errorMessage, contains('Provider "Anthropic" not found'));
      expect(res.hintMessage, contains('"OpenCode Go"'));
      expect(res.hintMessage, contains('"ChatGPT"'));
    });

    // Review 1281 after-merge: the chat resolver's candidates exclude
    // transcription-only connections; `setup list` keeps the inventory.
    test('transcription-only connections stay out of chat choices and hint', () {
      repo.createInstance(
        ProviderInstance(
          id: 'prov-dg-3',
          templateId: 'deepgram',
          displayName: 'Deepgram',
          protocol: 'transcription_streaming',
          authMethod: 'api_key',
          status: 'active',
          isDefault: false,
          configRevision: 1,
          credentialRevision: 1,
          allowAutoFailover: false,
          createdAt: DateTime.now(),
          updatedAt: DateTime.now(),
        ),
      );
      final resolver = ModelProviderResolver(repositoryOverride: repo);

      final missing = resolver.resolve(requestedProvider: 'Anthropic');
      expect(missing.isSuccess, isFalse);
      expect(missing.hintMessage, contains('"OpenCode Go"'));
      expect(missing.hintMessage, isNot(contains('Deepgram')));

      final deepgram = resolver.resolve(requestedProvider: 'Deepgram');
      expect(deepgram.isSuccess, isFalse);
      expect(deepgram.errorMessage, contains('Provider "Deepgram" not found'));
    });

    void storeSessionRoute({
      required String sessionId,
      required String providerId,
      required String model,
    }) {
      final db = AgentStateDatabase.atPath(getSanadStateHome());
      try {
        SessionRepository(db).saveSession(
          SessionState(
            sessionId: sessionId,
            model: model,
            providerId: providerId,
            createdAt: DateTime.now(),
            updatedAt: DateTime.now(),
          ),
        );
      } finally {
        db.dispose();
      }
    }

    test('uses the stored session route when no route flags are given', () {
      storeSessionRoute(
        sessionId: 'sess-1',
        providerId: 'prov-chatgpt-2',
        model: 'gpt-5.4',
      );
      final resolver = ModelProviderResolver(repositoryOverride: repo);
      final res = resolver.resolveForSession(sessionId: 'sess-1');

      expect(res.isSuccess, isTrue);
      expect(res.resolved!.providerId, equals('prov-chatgpt-2'));
      expect(res.resolved!.modelName, equals('gpt-5.4'));
    });

    test('an explicit flag wins over the stored session route', () {
      storeSessionRoute(
        sessionId: 'sess-1',
        providerId: 'prov-chatgpt-2',
        model: 'gpt-5.4',
      );
      final resolver = ModelProviderResolver(repositoryOverride: repo);
      final res = resolver.resolveForSession(
        sessionId: 'sess-1',
        requestedModel: 'gpt-5.6-sol',
      );

      expect(res.isSuccess, isTrue);
      expect(res.resolved!.providerId, equals('prov-chatgpt-2'));
      expect(res.resolved!.modelName, equals('gpt-5.6-sol'));
    });

    test('fails clearly when the stored session model is unavailable', () {
      storeSessionRoute(
        sessionId: 'sess-1',
        providerId: 'prov-chatgpt-2',
        model: 'gpt-retired',
      );
      final resolver = ModelProviderResolver(repositoryOverride: repo);
      final res = resolver.resolveForSession(sessionId: 'sess-1');

      expect(res.isSuccess, isFalse);
      expect(res.errorMessage, contains('gpt-retired'));
      expect(res.hintMessage, contains('--model'));
    });

    test('fails clearly when the stored session provider is gone', () {
      storeSessionRoute(
        sessionId: 'sess-1',
        providerId: 'prov-retired',
        model: 'gpt-5.4',
      );
      final resolver = ModelProviderResolver(repositoryOverride: repo);
      final res = resolver.resolveForSession(sessionId: 'sess-1');

      expect(res.isSuccess, isFalse);
      expect(res.errorMessage, contains('prov-retired'));
      expect(res.hintMessage, contains('--provider'));
    });
  });
}
