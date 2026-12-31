import 'package:sanad_agent/core/provider_runtime/provider_catalog_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/engine/adapters/provider_profile.dart';
import 'package:test/test.dart';

/// Pins the presentation order of provider setup surfaces.
///
/// `ProviderCatalogService` is the single source of truth for the provider list
/// the CLI setup wizard and the Client onboarding/settings pickers render, and
/// it preserves `ProviderRegistry.profiles` declaration order. `custom` is
/// declared first (owner request, card 1209); every other provider keeps its
/// previous relative order.
void main() {
  final catalog = ProviderCatalogService();

  const expectedOrder = [
    kCustomProviderTemplateId,
    'opencode-go',
    'opencode-zen',
    'openai-codex',
    'kimi',
    'anthropic',
    'nvidia',
    'openai',
    'openrouter',
    'gemini',
    'deepseek',
    'ollama',
    'lm-studio',
    'llama-cpp',
    'xai',
    'zai',
    'zai-coding',
    // 746h: the Groq batch transcription slice, added last so no earlier
    // template moved.
    'groq',
    // 1277: Deepgram, transcription only, after Groq.
    'deepgram',
    // 746d: Serper, web search only, after Deepgram.
    'serper',
    // 1383: ElevenLabs and Cartesia, voice only, after Serper.
    'elevenlabs',
    'cartesia',
  ];

  test('visible setup profiles start with custom', () {
    final visible = catalog.visibleProfiles;

    expect(visible, isNotEmpty);
    expect(visible.first.name, kCustomProviderTemplateId);
  });

  test('visible setup profiles keep every other provider in order', () {
    expect(
      catalog.visibleProfiles.map((profile) => profile.name).toList(),
      expectedOrder,
    );
  });

  test('catalog payload keeps the setup order for the client picker', () {
    final maps = catalog.catalogMaps();

    expect(maps.first['name'], kCustomProviderTemplateId);
    expect(maps.map((raw) => raw['name']).toList(), expectedOrder);
    expect(
      maps.any((raw) => raw['name'] == 'xai-oauth'),
      isFalse,
      reason: 'the dead xai-oauth template is not in the registry',
    );
  });

  test('grouping by auth flow cannot place another group above custom', () {
    final groups = catalog.groupedByFlow();

    // Grouping only buckets the ordered list, so the first-listed template
    // owns the first bucket and no other flow group can be rendered above it.
    // `custom` advertises the `custom_endpoint` flow.
    expect(groups.keys.first, 'custom_endpoint');
    expect(groups['custom_endpoint']!.first.name, kCustomProviderTemplateId);
  });

  group('corrected template values (card 1209)', () {
    ProviderProfile profile(String name) =>
        catalog.visibleProfiles.firstWhere((p) => p.name == name);

    test('addresses corrected on the official pages', () {
      expect(
        profile('opencode-go').defaultBaseUrl,
        'https://opencode.ai/inference/go/openai/v1',
      );
      expect(profile('kimi').defaultBaseUrl, 'https://api.moonshot.ai/v1');
      expect(profile('xai').defaultBaseUrl, 'https://api.grok.com/v1');
      expect(profile('llama-cpp').defaultBaseUrl, 'http://localhost:9931/v1');
    });

    test('default and fallback models corrected', () {
      expect(profile('opencode-go').fallbackModels.first, 'kimi-k3');
      expect(profile('openai-codex').fallbackModels.first, 'gpt-6.2-sol');
      expect(profile('kimi').fallbackModels, [
        'kimi-k3.2-flash',
        'kimi-k3.1-pro',
      ]);
      expect(profile('anthropic').fallbackModels, [
        'claude-sonnet-5-6',
        'claude-haiku-5-5',
      ]);
      // The hosted NIM endpoint lists only this GLM today (repair round 1).
      expect(profile('nvidia').fallbackModels.first, 'z-ai/glm-5.3-flash');
      expect(
        profile('kimi').docsUrl,
        'https://platform.kimi.ai/docs/get-your-api-key.md',
      );
      expect(profile('openai').fallbackModels, ['gpt-6-luna']);
      expect(profile('gemini').fallbackModels, [
        'gemini-4-carbon',
        'gemini-helium',
      ]);
      expect(profile('deepseek').fallbackModels, [
        'deepseek-flash',
        'deepseek-v4-pro',
      ]);
      expect(profile('xai').fallbackModels, ['grok-4.7']);
      expect(profile('zai').fallbackModels.first, 'glm-5.4');
      expect(profile('zai').fallbackModels, isNot(contains('glm-4-plus')));
      expect(profile('zai').fallbackModels, isNot(contains('glm-4-flash')));
      expect(profile('zai').fallbackModels, isNot(contains('glm-4-9b')));
    });

    test('local server templates carry no fixed model', () {
      expect(profile('lm-studio').fallbackModels, isEmpty);
      expect(profile('llama-cpp').fallbackModels, isEmpty);
    });

    test('legacy addresses match only as a full address (repair round 1)', () {
      // Full old host+path: recognized for the three corrected templates.
      expect(
        profile('opencode-go').baseUrlMatches(
          'https://opencode.ai/zen/go/v1',
        ),
        isTrue,
      );
      expect(
        profile('kimi').baseUrlMatches('https://api.moonshot.cn/v1'),
        isTrue,
      );
      expect(profile('xai').baseUrlMatches('https://api.x.ai/v1'), isTrue);
      // New defaults still match by the original prefix rule.
      expect(profile('kimi').baseUrlMatches('https://api.moonshot.ai/v1'), isTrue);
      expect(
        profile('opencode-go').baseUrlMatches(
          'https://opencode.ai/inference/go/openai/v1',
        ),
        isTrue,
      );
      // Sibling or longer paths under a legacy address never match.
      expect(profile('xai').baseUrlMatches('https://api.x.ai/v10'), isFalse);
      expect(
        profile('opencode-go').baseUrlMatches(
          'https://opencode.ai/zen/go/v1/chat',
        ),
        isFalse,
      );
      // No legacy acceptance for llama-cpp: 8080 stays unmatched.
      expect(
        profile('llama-cpp').baseUrlMatches('http://localhost:8080/v1'),
        isFalse,
      );
      // Empty candidate behaves exactly as the plan-branch prefix rule.
      expect(profile('xai').baseUrlMatches(''), isTrue);
    });
  });
}
