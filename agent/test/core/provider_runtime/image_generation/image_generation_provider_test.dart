import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/image_generation_binding.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/image_generation_provider.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/openai_image_binding.dart';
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
