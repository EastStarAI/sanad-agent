import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/gemini_image_binding.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/image_generation_binding.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/image_generation_provider.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/openai_image_binding.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/opencode_zen_image_binding.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/openrouter_image_binding.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/xai_image_binding.dart';
import 'package:sanad_agent/core/provider_runtime/provider_abilities.dart';
import 'package:sanad_agent/core/provider_runtime/provider_ability_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_page_projection.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/secret_record.dart';
import 'package:test/test.dart';

import '../../../support/image_generation_test_support.dart';
import '../../../support/memory_provider_secret_store.dart';

void main() {
  const codexId = 'img-codex-instance-1';
  const openAiId = 'img-openai-instance-1';
  const geminiId = 'img-gemini-instance-1';
  const xaiId = 'img-xai-instance-1';
  const openRouterId = 'img-openrouter-instance-1';
  const openCodeZenId = 'img-opencode-zen-instance-1';
  final fixedNow = DateTime.utc(2026, 12, 31, 12);
  late ProviderInstanceRepository repo;
  late MemoryProviderSecretStore secrets;
  late ProviderCredentialService credentials;
  late ProviderAbilityService abilities;

  void addCodex() {
    repo.createInstance(
      ProviderInstance(
        id: codexId,
        templateId: 'openai-codex',
        displayName: 'My ChatGPT',
        protocol: ProviderProtocol.openaiCompatible,
        authMethod: ProviderAuthMethod.deviceCode,
        baseUrl: 'https://chatgpt.com/backend-api/codex',
        status: InstanceStatus.ready,
        createdAt: fixedNow,
        updatedAt: fixedNow,
      ),
    );
  }

  void addOpenAi({String baseUrl = 'https://api.openai.com/v1'}) {
    repo.createInstance(
      ProviderInstance(
        id: openAiId,
        templateId: 'openai',
        displayName: 'My OpenAI',
        protocol: ProviderProtocol.openaiCompatible,
        authMethod: ProviderAuthMethod.apiKey,
        baseUrl: baseUrl,
        status: InstanceStatus.ready,
        createdAt: fixedNow,
        updatedAt: fixedNow,
      ),
    );
  }

  void addGemini({
    String baseUrl = 'https://generativelanguage.googleapis.com/v1beta/openai',
  }) {
    repo.createInstance(
      ProviderInstance(
        id: geminiId,
        templateId: 'gemini',
        displayName: 'My Gemini',
        protocol: ProviderProtocol.openaiCompatible,
        authMethod: ProviderAuthMethod.apiKey,
        baseUrl: baseUrl,
        status: InstanceStatus.ready,
        createdAt: fixedNow,
        updatedAt: fixedNow,
      ),
    );
  }

  void addXai({String baseUrl = 'https://api.grok.com/v1'}) {
    repo.createInstance(
      ProviderInstance(
        id: xaiId,
        templateId: 'xai',
        displayName: 'My xAI',
        protocol: ProviderProtocol.openaiCompatible,
        authMethod: ProviderAuthMethod.apiKey,
        baseUrl: baseUrl,
        status: InstanceStatus.ready,
        createdAt: fixedNow,
        updatedAt: fixedNow,
      ),
    );
  }

  void addOpenRouter({String baseUrl = 'https://openrouter.ai/api/v1'}) {
    repo.createInstance(
      ProviderInstance(
        id: openRouterId,
        templateId: 'openrouter',
        displayName: 'My OpenRouter',
        protocol: ProviderProtocol.openaiCompatible,
        authMethod: ProviderAuthMethod.apiKey,
        baseUrl: baseUrl,
        status: InstanceStatus.ready,
        createdAt: fixedNow,
        updatedAt: fixedNow,
      ),
    );
  }

  void addOpenCodeZen({
    String baseUrl = 'https://opencode.ai/inference/openai/v1',
  }) {
    repo.createInstance(
      ProviderInstance(
        id: openCodeZenId,
        templateId: 'opencode-zen',
        displayName: 'My OpenCode Zen',
        protocol: ProviderProtocol.openaiCompatible,
        authMethod: ProviderAuthMethod.apiKey,
        baseUrl: baseUrl,
        status: InstanceStatus.ready,
        createdAt: fixedNow,
        updatedAt: fixedNow,
      ),
    );
  }

  Future<void> signInCodex() => secrets.write(
    codexId,
    SecretRecord(
      instanceId: codexId,
      accessToken: fakeCodexAccessToken(),
      expiresAt: fixedNow.add(const Duration(hours: 1)).millisecondsSinceEpoch,
      status: 'authenticated',
      authMethod: ProviderAuthMethod.deviceCode,
    ),
  );

  Future<void> addOpenAiKey() => secrets.write(
    openAiId,
    SecretRecord(
      instanceId: openAiId,
      apiKey: 'sk-test-openai-image-key',
      status: 'configured',
      authMethod: ProviderAuthMethod.apiKey,
    ),
  );

  Future<void> addGeminiKey() => secrets.write(
    geminiId,
    SecretRecord(
      instanceId: geminiId,
      apiKey: 'gemini-test-image-key',
      status: 'configured',
      authMethod: ProviderAuthMethod.apiKey,
    ),
  );

  Future<void> addXaiKey() => secrets.write(
    xaiId,
    SecretRecord(
      instanceId: xaiId,
      apiKey: 'xai-test-image-key',
      status: 'configured',
      authMethod: ProviderAuthMethod.apiKey,
    ),
  );

  Future<void> addOpenRouterKey() => secrets.write(
    openRouterId,
    SecretRecord(
      instanceId: openRouterId,
      apiKey: 'openrouter-test-image-key',
      status: 'configured',
      authMethod: ProviderAuthMethod.apiKey,
    ),
  );

  Future<void> addOpenCodeZenKey() => secrets.write(
    openCodeZenId,
    SecretRecord(
      instanceId: openCodeZenId,
      apiKey: 'oc_sk_test-image-key',
      status: 'configured',
      authMethod: ProviderAuthMethod.apiKey,
    ),
  );

  ImageGenerationProviderSelection selection({String stored = ''}) =>
      ImageGenerationProviderSelection(
        config: Config(
          environment: {
            if (stored.isNotEmpty) 'IMAGE_GENERATION_PROVIDER': stored,
          },
        ),
        instances: repo,
        credentials: credentials,
        clientFactory: () => MockClient((_) async => http.Response('{}', 500)),
        now: () => fixedNow,
      );

  ImageGenerationBinding? resolved({String stored = ''}) =>
      resolveImageGenerationBinding(
        trialEnabled: true,
        config: Config(
          environment: {
            if (stored.isNotEmpty) 'IMAGE_GENERATION_PROVIDER': stored,
          },
        ),
        instances: repo,
        credentials: credentials,
        now: () => fixedNow,
      );

  Map<dynamic, dynamic> imageRow(
    ImageGenerationProviderSelection? pick, {
    bool trialEnabled = true,
  }) =>
      ProviderPageProjection(
        repository: repo,
        abilities: abilities,
        config: Config(
          environment: {'IMAGE_GENERATION_TRIAL': '$trialEnabled'},
        ),
        imageGeneration: pick,
      ).build()['tasks'].cast<Map>().firstWhere(
        (task) => task['ability'] == ProviderAbility.imageGeneration.wireName,
      );

  setUp(() {
    repo = ProviderInstanceRepository.inMemory();
    secrets = MemoryProviderSecretStore();
    credentials = ProviderCredentialService(repo, secrets);
    abilities = ProviderAbilityService(repo);
  });

  test(
    'stored OpenAI choice wins over the signed-in ChatGPT connection',
    () async {
      addCodex();
      addOpenAi();
      await signInCodex();
      await addOpenAiKey();
      final pick = selection(stored: openAiId);
      final choice = pick.resolve();
      expect(choice?.instance.id, openAiId);
      expect(choice?.model, openAiImageModel);
      expect(choice?.ready, isTrue);
      expect(choice?.isPaidApiKey, isTrue);
      final binding = resolved(stored: openAiId);
      expect(binding, isA<OpenAiImageBinding>());
      expect(
        (binding! as ImageGenerationProviderInfo).providerIdentity,
        'openai:$openAiId',
      );
    },
  );

  test(
    'a stored choice that cannot run never switches to the other provider',
    () async {
      addCodex();
      addOpenAi();
      await signInCodex();
      final pick = selection(stored: openAiId);
      final choice = pick.resolve();
      expect(choice?.instance.id, openAiId);
      expect(choice?.ready, isFalse);
      expect(pick.binding(), isNull);
      expect(resolved(stored: openAiId), isNull);
    },
  );

  test(
    'without a stored choice: signed-in ChatGPT, else the OpenAI connection',
    () async {
      addCodex();
      addOpenAi();
      await addOpenAiKey();
      expect(selection().resolve()?.instance.id, openAiId);
      expect(resolved(), isA<OpenAiImageBinding>());
      await signInCodex();
      expect(selection().resolve()?.instance.id, codexId);
      expect(resolved(), isNotNull);
      expect(
        (resolved()! as ImageGenerationProviderInfo).providerIdentity,
        'openai-codex:$codexId',
      );
    },
  );

  test('an address edited after selection is refused at send time', () async {
    addOpenAi();
    await addOpenAiKey();
    final binding = selection(stored: openAiId).binding()!;
    repo.update(
      repo.findById(openAiId)!.copyWith(baseUrl: 'https://example.invalid/v1'),
    );

    final result = await binding.generateImage(
      const ImageGenerationRequest(prompt: 'A cat'),
    );
    expect(
      (result as ImageGenerationFailure).kind,
      ImageGenerationFailureKind.invalidRequest,
    );
  });

  test('trial switch off resolves no binding', () async {
    addCodex();
    await signInCodex();
    expect(
      resolveImageGenerationBinding(
        trialEnabled: false,
        config: Config(environment: const {}),
        instances: repo,
        credentials: credentials,
      ),
      isNull,
    );
  });

  test('page row names the chosen connection and its readiness', () async {
    addCodex();
    addOpenAi();
    await signInCodex();
    await addOpenAiKey();
    final pick = selection(stored: openAiId);
    final disabled = imageRow(pick, trialEnabled: false);
    expect(disabled['state'], 'not_ready');
    expect(disabled['executable'], isFalse);
    expect(disabled['provider_instance_id'], isNull);
    final chosen = imageRow(pick);
    expect(chosen['state'], 'chosen');
    expect(chosen['executable'], isTrue);
    expect(chosen['provider_instance_id'], openAiId);
    expect(chosen['provider_name'], 'My OpenAI');
    expect(chosen['place'], 'cloud');
  });

  test('page row is not ready for a stored choice with no key', () async {
    addCodex();
    addOpenAi();
    await signInCodex();
    final row = imageRow(selection(stored: openAiId));
    expect(row['state'], 'not_ready');
    expect(row['executable'], isTrue);
    expect(row['provider_instance_id'], openAiId);
    expect(row['provider_name'], 'My OpenAI');
  });

  test('page row is not chosen when no connection can make pictures', () {
    final row = imageRow(selection());
    expect(row['state'], 'not_chosen');
    expect(row['executable'], isTrue);
  });

  test(
    'an expired ChatGPT sign-in is not ready and never switches to paid OpenAI',
    () async {
      addCodex();
      addOpenAi();
      await addOpenAiKey();
      await secrets.write(
        codexId,
        SecretRecord(
          instanceId: codexId,
          accessToken: fakeCodexAccessToken(),
          expiresAt: fixedNow
              .add(const Duration(seconds: 30))
              .millisecondsSinceEpoch,
          status: 'authenticated',
          authMethod: ProviderAuthMethod.deviceCode,
        ),
      );
      final pick = selection(stored: codexId);
      final choice = pick.resolve();
      expect(choice?.instance.id, codexId);
      expect(choice?.ready, isFalse);
      expect(choice?.reason, ImageGenerationNotReadyReason.signInExpired);
      expect(pick.binding(), isNull);
      expect(resolved(stored: codexId), isNull);

      // A Home that has never saved a choice still must not switch to a paid key.
      final implicit = selection();
      expect(resolved(), isNull);
      expect(imageRow(implicit), containsPair('state', 'not_ready'));
      expect(imageRow(implicit), containsPair('provider_instance_id', codexId));
      expect(
        implicit.candidates().singleWhere((c) => c.selected).instance.id,
        codexId,
      );

      final candidates = pick.candidates();
      final codex = candidates.firstWhere((c) => c.instance.id == codexId);
      final openAi = candidates.firstWhere((c) => c.instance.id == openAiId);
      expect(codex.ready, isFalse);
      expect(codex.reason, ImageGenerationNotReadyReason.signInExpired);
      expect(codex.selected, isTrue);
      expect(openAi.ready, isTrue);
      expect(openAi.selected, isFalse);

      final row = imageRow(pick);
      expect(row['state'], 'not_ready');
      expect(row['executable'], isTrue);
      expect(row['provider_instance_id'], codexId);
      expect(row['reason'], ImageGenerationNotReadyReason.signInExpired);
      final rowCandidates = (row['candidates'] as List).cast<Map>();
      expect(rowCandidates, hasLength(2));
      expect(rowCandidates[0]['provider_instance_id'], codexId);
      expect(rowCandidates[0]['template_id'], 'openai-codex');
      expect(rowCandidates[0]['ready'], isFalse);
      expect(
        rowCandidates[0]['reason'],
        ImageGenerationNotReadyReason.signInExpired,
      );
      expect(rowCandidates[0]['selected'], isTrue);
      expect(rowCandidates[1]['provider_instance_id'], openAiId);
      expect(rowCandidates[1]['template_id'], 'openai');
      expect(rowCandidates[1]['ready'], isTrue);
      expect(rowCandidates[1]['selected'], isFalse);
    },
  );

  test(
    'Gemini and xAI are candidates but never chosen without a stored choice',
    () async {
      addGemini();
      addXai();
      await addGeminiKey();
      await addXaiKey();
      final pick = selection();
      expect(pick.resolve(), isNull);
      expect(pick.binding(), isNull);
      expect(resolved(), isNull);
      final candidates = pick.candidates();
      expect(candidates.map((c) => c.instance.id), [geminiId, xaiId]);
      for (final candidate in candidates) {
        expect(candidate.ready, isTrue);
        expect(candidate.selected, isFalse);
        expect(candidate.isPaidApiKey, isTrue);
      }
      final row = imageRow(pick);
      expect(row['state'], 'not_chosen');
      final rowCandidates = (row['candidates'] as List).cast<Map>();
      expect(rowCandidates, hasLength(2));
      expect(rowCandidates[0]['template_id'], 'gemini');
      expect(rowCandidates[0]['model'], geminiImageModel);
      expect(rowCandidates[1]['template_id'], 'xai');
      expect(rowCandidates[1]['model'], xaiImageModel);
    },
  );

  test('a stored Gemini choice resolves the Gemini binding', () async {
    addGemini();
    await addGeminiKey();
    final pick = selection(stored: geminiId);
    final choice = pick.resolve();
    expect(choice?.instance.id, geminiId);
    expect(choice?.model, geminiImageModel);
    expect(choice?.ready, isTrue);
    expect(choice?.isPaidApiKey, isTrue);
    final binding = resolved(stored: geminiId);
    expect(binding, isA<GeminiImageBinding>());
    final info = binding! as ImageGenerationProviderInfo;
    expect(info.providerIdentity, 'gemini:$geminiId');
    expect(info.providerName, 'My Gemini');
    expect(info.model, geminiImageModel);
    expect(info.providerPlace, 'cloud');
    expect(info.isPaid, isTrue);
    final row = imageRow(pick);
    expect(row['state'], 'chosen');
    expect(row['provider_instance_id'], geminiId);
    expect(row['model'], geminiImageModel);
  });

  test('a stored xAI choice resolves the xAI binding', () async {
    addXai();
    await addXaiKey();
    final pick = selection(stored: xaiId);
    final choice = pick.resolve();
    expect(choice?.instance.id, xaiId);
    expect(choice?.model, xaiImageModel);
    expect(choice?.ready, isTrue);
    final binding = resolved(stored: xaiId);
    expect(binding, isA<XaiImageBinding>());
    final info = binding! as ImageGenerationProviderInfo;
    expect(info.providerIdentity, 'xai:$xaiId');
    expect(info.providerName, 'My xAI');
    expect(info.model, xaiImageModel);
    expect(info.isPaid, isTrue);
    final row = imageRow(pick);
    expect(row['state'], 'chosen');
    expect(row['provider_instance_id'], xaiId);
    expect(row['model'], xaiImageModel);
  });

  test(
    'a stored Gemini or xAI choice without a key never switches to a ready provider',
    () async {
      addCodex();
      addOpenAi();
      addGemini();
      addXai();
      await signInCodex();
      await addOpenAiKey();
      for (final stored in [geminiId, xaiId]) {
        final pick = selection(stored: stored);
        final choice = pick.resolve();
        expect(choice?.instance.id, stored);
        expect(choice?.ready, isFalse);
        expect(choice?.reason, ImageGenerationNotReadyReason.keyMissing);
        expect(pick.binding(), isNull);
        expect(resolved(stored: stored), isNull);
        final row = imageRow(pick);
        expect(row['state'], 'not_ready');
        expect(row['provider_instance_id'], stored);
        expect(row['reason'], ImageGenerationNotReadyReason.keyMissing);
      }
    },
  );

  test(
    'candidate list reports readiness reasons for Gemini and xAI',
    () async {
      addGemini(baseUrl: 'https://proxy.example.com/v1beta/openai');
      addXai(baseUrl: 'https://proxy.example.com/v1');
      final missing = selection().candidates();
      expect(
        missing.firstWhere((c) => c.instance.id == geminiId).reason,
        ImageGenerationNotReadyReason.keyMissing,
      );
      expect(
        missing.firstWhere((c) => c.instance.id == xaiId).reason,
        ImageGenerationNotReadyReason.keyMissing,
      );
      await addGeminiKey();
      await addXaiKey();
      final changed = selection().candidates();
      for (final id in [geminiId, xaiId]) {
        final candidate = changed.firstWhere((c) => c.instance.id == id);
        expect(candidate.ready, isFalse);
        expect(candidate.reason, ImageGenerationNotReadyReason.addressChanged);
      }
    },
  );

  test(
    'OpenRouter and OpenCode Zen are candidates but never chosen without a stored choice',
    () async {
      addOpenRouter();
      addOpenCodeZen();
      await addOpenRouterKey();
      await addOpenCodeZenKey();
      final pick = selection();
      expect(pick.resolve(), isNull);
      expect(pick.binding(), isNull);
      expect(resolved(), isNull);
      final candidates = pick.candidates();
      expect(candidates.map((c) => c.instance.id), [openRouterId, openCodeZenId]);
      for (final candidate in candidates) {
        expect(candidate.ready, isTrue);
        expect(candidate.selected, isFalse);
        expect(candidate.isPaidApiKey, isTrue);
      }
      final row = imageRow(pick);
      expect(row['state'], 'not_chosen');
      final rowCandidates = (row['candidates'] as List).cast<Map>();
      expect(rowCandidates, hasLength(2));
      expect(rowCandidates[0]['template_id'], 'openrouter');
      expect(rowCandidates[0]['model'], openRouterImageModel);
      expect(rowCandidates[1]['template_id'], 'opencode-zen');
      expect(rowCandidates[1]['model'], openCodeZenImageModel);
    },
  );

  test('a stored OpenRouter choice resolves the OpenRouter binding', () async {
    addOpenRouter();
    await addOpenRouterKey();
    final pick = selection(stored: openRouterId);
    final choice = pick.resolve();
    expect(choice?.instance.id, openRouterId);
    expect(choice?.model, openRouterImageModel);
    expect(choice?.ready, isTrue);
    expect(choice?.isPaidApiKey, isTrue);
    final binding = resolved(stored: openRouterId);
    expect(binding, isA<OpenRouterImageBinding>());
    final info = binding! as ImageGenerationProviderInfo;
    expect(info.providerIdentity, 'openrouter:$openRouterId');
    expect(info.providerName, 'My OpenRouter');
    expect(info.model, openRouterImageModel);
    expect(info.isPaid, isTrue);
    final row = imageRow(pick);
    expect(row['state'], 'chosen');
    expect(row['provider_instance_id'], openRouterId);
    expect(row['model'], openRouterImageModel);
  });

  test('a stored OpenCode Zen choice resolves the OpenCode Zen binding', () async {
    addOpenCodeZen();
    await addOpenCodeZenKey();
    final pick = selection(stored: openCodeZenId);
    final choice = pick.resolve();
    expect(choice?.instance.id, openCodeZenId);
    expect(choice?.model, openCodeZenImageModel);
    expect(choice?.ready, isTrue);
    expect(choice?.isPaidApiKey, isTrue);
    final binding = resolved(stored: openCodeZenId);
    expect(binding, isA<OpenCodeZenImageBinding>());
    final info = binding! as ImageGenerationProviderInfo;
    expect(info.providerIdentity, 'opencode-zen:$openCodeZenId');
    expect(info.providerName, 'My OpenCode Zen');
    expect(info.model, openCodeZenImageModel);
    expect(info.isPaid, isTrue);
    final row = imageRow(pick);
    expect(row['state'], 'chosen');
    expect(row['provider_instance_id'], openCodeZenId);
    expect(row['model'], openCodeZenImageModel);
  });

  test(
    'a stored OpenRouter or OpenCode Zen choice without a key never switches to a ready provider',
    () async {
      addCodex();
      addOpenAi();
      addOpenRouter();
      addOpenCodeZen();
      await signInCodex();
      await addOpenAiKey();
      for (final stored in [openRouterId, openCodeZenId]) {
        final pick = selection(stored: stored);
        final choice = pick.resolve();
        expect(choice?.instance.id, stored);
        expect(choice?.ready, isFalse);
        expect(choice?.reason, ImageGenerationNotReadyReason.keyMissing);
        expect(pick.binding(), isNull);
        expect(resolved(stored: stored), isNull);
        final row = imageRow(pick);
        expect(row['state'], 'not_ready');
        expect(row['provider_instance_id'], stored);
        expect(row['reason'], ImageGenerationNotReadyReason.keyMissing);
      }
    },
  );

  test(
    'candidate list reports readiness reasons for OpenRouter and OpenCode Zen',
    () async {
      addOpenRouter(baseUrl: 'https://proxy.example.com/api/v1');
      addOpenCodeZen(baseUrl: 'https://proxy.example.com/openai/v1');
      final missing = selection().candidates();
      for (final id in [openRouterId, openCodeZenId]) {
        expect(
          missing.firstWhere((c) => c.instance.id == id).reason,
          ImageGenerationNotReadyReason.keyMissing,
        );
      }
      await addOpenRouterKey();
      await addOpenCodeZenKey();
      final changed = selection().candidates();
      for (final id in [openRouterId, openCodeZenId]) {
        final candidate = changed.firstWhere((c) => c.instance.id == id);
        expect(candidate.ready, isFalse);
        expect(candidate.reason, ImageGenerationNotReadyReason.addressChanged);
      }
    },
  );

  test(
    'candidate list reports readiness reasons for missing key and address',
    () async {
      addCodex();
      addOpenAi(baseUrl: 'https://proxy.example.com/v1');
      final pick = selection();
      final candidates = pick.candidates();
      final openAi = candidates.firstWhere((c) => c.instance.id == openAiId);
      expect(openAi.ready, isFalse);
      expect(openAi.reason, ImageGenerationNotReadyReason.keyMissing);
      await addOpenAiKey();
      final stillBlocked = selection().candidates().firstWhere(
        (c) => c.instance.id == openAiId,
      );
      expect(stillBlocked.ready, isFalse);
      expect(stillBlocked.reason, ImageGenerationNotReadyReason.addressChanged);
    },
  );
}
