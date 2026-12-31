/// Task 1301 (card 765), round 2 (review 1305) — OpenCode Zen as a chat
/// provider. Everything special stays with the Zen template; every other
/// provider behaves exactly as on main. Synthetic fixtures only; no key,
/// sign-in or paid request. Fixture shapes mirror the public models.dev
/// `opencode` entry and the saved live Zen catalog (2026-12-31).
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_abilities.dart';
import 'package:sanad_agent/core/provider_runtime/provider_model_wire.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_wire_dialect.dart';
import 'package:sanad_agent/engine/adapters/models_dev_service.dart';
import 'package:sanad_agent/engine/adapters/opencode_session_affinity.dart';
import 'package:sanad_agent/engine/adapters/provider_registry.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/provider_model_projection.dart';
import 'package:test/test.dart';

const _zenBaseUrl = 'https://opencode.ai/inference/openai/v1';
const _zenAnthropicApi = 'https://opencode.ai/inference/anthropic/v1';

ModelsDevService _zenCatalog() {
  final path = p.join(
    Directory.current.path,
    'test',
    'engine',
    'adapters',
    'fixtures',
    'opencode_zen_models_dev.json',
  );
  return ModelsDevService(cacheFilePathOverride: path);
}

Map<String, dynamic> _liveZenRow(
  String id, {
  required String type,
  String? recommendedApi,
}) => {
  'value': id,
  'model_metadata': {
    'id': id,
    'type': type,
    'recommended_api': recommendedApi,
    'api': {?recommendedApi: {'base_url': _zenBaseUrl}},
    
  },
};

void main() {
  group('OpenCode Zen template (task 1301)', () {
    test('is its own key template beside Go, pay per use', () {
      final zen = ProviderRegistry.findByNameOrAlias('opencode-zen');
      expect(zen, isNotNull);
      expect(zen!.name, 'opencode-zen');
      expect(zen.displayName, 'OpenCode Zen');
      expect(zen.description, contains('Pay per use'));
      expect(zen.defaultBaseUrl, _zenBaseUrl);
      expect(zen.envApiKeyName, 'OPENCODE_API_KEY');
      expect(zen.authType, 'api_key');
      expect(zen.requiresApiKey, isTrue);
      expect(zen.effectiveAuthMethods, [ProviderAuthMethod.apiKey]);
      expect(zen.apiMode, 'chat_completions');
      expect(zen.effectiveProtocol, ProviderProtocol.openaiCompatible);
      expect(zen.catalogModelWire, isTrue);
      expect(zen.thinkingPolicyId, 'openai_chat_effort');
      expect(zen.aliases, containsAll(['opencode_zen', 'zen']));
      expect(zen.aliases, isNot(contains('go')));
      expect(zen.abilities, [ProviderAbility.chat]);
      expect(ProviderRegistry.findByNameOrAlias('zen')!.name, 'opencode-zen');
      // Round 2: the strict template properties live on the Zen profile.
      expect(zen.genericEnvFallback, isFalse);
      expect(zen.exactStoredBaseMatch, isTrue);
      expect(zen.strictChatEligibility, isTrue);
    });

    test('built-in presets are chat-completions models only', () {
      final zen = ProviderRegistry.findByNameOrAlias('opencode-zen')!;
      // Cold catalog cannot offer a Responses/Messages model on the wrong
      // wire: presets carry the configured chat-completions wire only.
      expect(zen.fallbackModels, [
        'deepseek-v4.1-flash',
        'kimi-k3',
        'minimax-m3',
      ]);
      expect(zen.fallbackModels.first, 'deepseek-v4.1-flash');
    });

    test('Go template keeps main behaviour and defaults', () {
      final go = ProviderRegistry.findByNameOrAlias('opencode-go')!;
      expect(go.name, 'opencode-go');
      expect(go.displayName, 'OpenCode Go');
      expect(go.description, '\$10/month subscription for open coding models');
      expect(go.defaultBaseUrl, 'https://opencode.ai/inference/go/openai/v1');
      expect(go.legacyBaseUrls, ['https://opencode.ai/zen/go/v1']);
      expect(go.envApiKeyName, 'OPENCODE_GO_API_KEY');
      expect(go.aliases, ['opencode_go', 'go', 'opencode-go-sub']);
      expect(go.fallbackModels.first, 'kimi-k3');
      expect(go.abilities, [ProviderAbility.chat, ProviderAbility.decisions]);
      expect(go.catalogModelWire, isTrue);
      expect(go.genericEnvFallback, isTrue);
      expect(go.exactStoredBaseMatch, isFalse);
      expect(go.strictChatEligibility, isFalse);
    });

    test('stored-address recognition: Zen exact full base only, Go as main', () {
      final zen = ProviderRegistry.findByNameOrAlias('opencode-zen')!;
      final go = ProviderRegistry.findByNameOrAlias('opencode-go')!;
      // Zen: only its own full base on the exact host.
      expect(zen.baseUrlMatches(_zenBaseUrl), isTrue);
      expect(zen.baseUrlMatches('$_zenBaseUrl/'), isTrue);
      expect(zen.baseUrlMatches('https://opencode.ai/inference'), isFalse);
      expect(zen.baseUrlMatches('$_zenBaseUrl/chat/completions'), isFalse);
      expect(
        zen.baseUrlMatches('https://opencode.ai/inference/go/openai/v1'),
        isFalse,
      );
      expect(
        zen.baseUrlMatches('https://evil.example.com/inference/openai/v1'),
        isFalse,
      );
      expect(zen.baseUrlMatches(''), isFalse);
      // Go recognition is unchanged from main, including the short root.
      expect(go.baseUrlMatches('https://opencode.ai/inference'), isTrue);
      expect(
        go.baseUrlMatches('https://opencode.ai/inference/go/openai/v1'),
        isTrue,
      );
      expect(go.baseUrlMatches('https://opencode.ai/zen/go/v1'), isTrue);
      expect(go.baseUrlMatches('https://opencode.ai/zen/v1'), isFalse);
    });
  });

  group('Zen-only chat eligibility (round 2)', () {
    final presets = {'deepseek-v4.1-flash', 'kimi-k3', 'minimax-m3'};

    test('declared chat + wired family + not free-tier', () {
      bool offered(Object? raw, {bool evidence = false}) =>
          ProviderAbility.mayOfferZenForChat(
            raw,
            presetModelIds: presets,
            hasWireEvidence: evidence ? (_, _) => true : null,
          );

      expect(
        offered(_liveZenRow('deepseek-v4.1-flash', type: 'chat', recommendedApi: 'chat-completions')),
        isTrue,
      );
      // Responses/Messages need catalog wire evidence (cold: not offered).
      expect(
        offered(_liveZenRow('gpt-6-luna', type: 'chat', recommendedApi: 'responses')),
        isFalse,
      );
      expect(
        offered(
          _liveZenRow('gpt-6-luna', type: 'chat', recommendedApi: 'responses'),
          evidence: true,
        ),
        isTrue,
      );
      expect(
        offered(_liveZenRow('claude-haiku-5-5', type: 'chat', recommendedApi: 'messages')),
        isFalse,
      );
      expect(
        offered(
          _liveZenRow('claude-haiku-5-5', type: 'chat', recommendedApi: 'messages'),
          evidence: true,
        ),
        isTrue,
      );
      // Unwired family is never offered, evidence or not.
      expect(
        offered(
          _liveZenRow('gemini-3.7-flash', type: 'chat', recommendedApi: 'interactions'),
          evidence: true,
        ),
        isFalse,
      );
      // Non-chat types and free-tier models (403 for outside programs per
      // OpenCode docs; ids carry the documented `-free` suffix) excluded.
      for (final type in [
        'decision',
        'embedding',
        'image',
        'video',
        'speech',
        'transcription',
        'realtime',
      ]) {
        expect(
          offered(_liveZenRow('some-model', type: type, recommendedApi: 'chat-completions')),
          isFalse,
          reason: type,
        );
      }
      expect(
        offered(_liveZenRow('deepseek-v4.1-flash-free', type: 'chat', recommendedApi: 'chat-completions')),
        isFalse,
      );
      // Preset rows carry no declared type; only presets pass untyped.
      expect(offered(const {'value': 'deepseek-v4.1-flash'}), isTrue);
      expect(offered(const {'value': 'gpt-6-luna'}), isFalse);
      expect(offered(const {'value': 'unknown-model'}), isFalse);
    });
  });

  group('picker projection (round 2)', () {
    List<String> offeredIds(
      String templateId,
      List<dynamic> rows, {
      bool withLookup = false,
    }) {
      final projected = ProviderModelProjection.normalizeCachedModels(
        rows,
        templateId: templateId,
        protocol: ProviderProtocol.openaiCompatible,
        modelWireLookup: withLookup ? _zenCatalog().modelEntrySync : null,
      );
      return [
        for (final row in projected)
          (row as Map)['value'].toString(),
      ];
    }

    test('Zen rows: chat offered, unwired/free/non-chat excluded', () {
      final rows = [
        _liveZenRow('deepseek-v4.1-flash', type: 'chat', recommendedApi: 'chat-completions'),
        _liveZenRow('gpt-6-luna', type: 'chat', recommendedApi: 'responses'),
        _liveZenRow('gemini-3.7-flash', type: 'chat', recommendedApi: 'interactions'),
        _liveZenRow('deepseek-v4.1-flash-free', type: 'chat', recommendedApi: 'chat-completions'),
        _liveZenRow('some-image-model', type: 'image', recommendedApi: 'images'),
        const {'value': 'kimi-k3'},
      ];
      // Cold catalog: no Responses offer without models.dev evidence.
      expect(offeredIds('opencode-zen', rows), [
        'deepseek-v4.1-flash',
        'kimi-k3',
      ]);
      // Hydrated catalog: the Responses model appears with its evidence.
      expect(offeredIds('opencode-zen', rows, withLookup: true), [
        'deepseek-v4.1-flash',
        'gpt-6-luna',
        'kimi-k3',
      ]);
    });

    test('other templates keep main offers (Go gemini, Anthropic model)', () {
      expect(
        offeredIds('opencode-go', [
          _liveZenRow('gemini-4-argon', type: 'chat', recommendedApi: 'interactions'),
        ]),
        ['gemini-4-argon'],
      );
      expect(
        offeredIds('anthropic', [
          {'value': 'claude-sonnet-5-6', 'model_metadata': {'type': 'model'}},
        ]),
        ['claude-sonnet-5-6'],
      );
    });
  });

  group('generic env isolation (round 2)', () {
    late Directory home;

    setUp(() {
      home = Directory.systemTemp.createTempSync('sanad_zen_env_');
      setSanadHomeOverride(home.path);
    });

    tearDown(() {
      setSanadHomeOverride(null);
      if (home.existsSync()) home.deleteSync(recursive: true);
    });

    test('Zen never falls back to generic LLM key or base', () {
      final zen = ProviderRegistry.findByNameOrAlias('opencode-zen')!;
      final go = ProviderRegistry.findByNameOrAlias('opencode-go')!;
      final config = Config(
        environment: const {
          'LLM_API_KEY': 'generic-go-key',
          'LLM_BASE_URL': 'https://opencode.ai/inference/go/openai/v1',
        },
      );
      // No Zen-specific values: nothing borrowed from the generic Go env.
      expect(config.apiKeyFor(zen), '');
      expect(config.baseUrlFor(zen), _zenBaseUrl);
      // Go keeps main generic fallback behaviour.
      expect(config.apiKeyFor(go), 'generic-go-key');
      expect(
        config.baseUrlFor(go),
        'https://opencode.ai/inference/go/openai/v1',
      );
    });

    test('Zen-specific values win over generic ones', () {
      final zen = ProviderRegistry.findByNameOrAlias('opencode-zen')!;
      final config = Config(
        environment: const {
          'LLM_API_KEY': 'generic-go-key',
          'LLM_BASE_URL': 'https://opencode.ai/inference/go/openai/v1',
          'OPENCODE_API_KEY': 'zen-key',
          'OPENCODE_ZEN_BASE_URL': _zenBaseUrl,
        },
      );
      expect(config.apiKeyFor(zen), 'zen-key');
      expect(config.baseUrlFor(zen), _zenBaseUrl);
    });
  });

  group('per-model wire through the routing Go uses', () {
    test('maps Zen catalog packages to responses and messages', () {
      final zen = ProviderRegistry.findByNameOrAlias('opencode-zen')!;
      final catalog = _zenCatalog();
      ProviderModelWire? wireFor(String model) => ProviderModelWire.fromCatalog(
        template: zen,
        entry: catalog.modelEntrySync('opencode-zen', model),
      );

      final responses = wireFor('gpt-6-luna')!;
      expect(responses.apiMode, 'codex_responses');
      expect(responses.protocol, ProviderProtocol.openaiCompatible);
      expect(responses.baseUrl, _zenBaseUrl);

      final messages = wireFor('claude-haiku-5-5')!;
      expect(messages.apiMode, 'anthropic_messages');
      expect(messages.protocol, ProviderProtocol.anthropicCompatible);
      expect(messages.baseUrl, _zenAnthropicApi);

      expect(wireFor('deepseek-v4.1-flash'), isNull);
      expect(wireFor('gemini-3.7-flash'), isNull);
      expect(wireFor('absent-model'), isNull);
    });

    test('models.dev id maps opencode-zen to the opencode vendor', () {
      expect(ModelsDevService.providerToModelsDev['opencode-zen'], 'opencode');
      expect(
        _zenCatalog().modelEntrySync('opencode-zen', 'gpt-6-luna'),
        isNotNull,
      );
    });
  });

  group('decided Go-adjacent places (task 1301 point 4)', () {
    test('session affinity applies to Zen like Go', () {
      final headers = withOpenCodeSessionAffinity(
        headers: const {},
        providerName: 'opencode-zen',
        baseUrl: _zenBaseUrl,
        sessionId: 'ses_zen',
      );
      expect(headers[openCodeSessionHeader], 'ses_zen');
    });

    test('thinking dialect stays fail-closed compatible chat for Zen', () {
      expect(
        ThinkingWireDialectFacts.forTemplate(
          'opencode-zen',
          apiMode: 'chat_completions',
        ),
        ThinkingWireDialect.compatibleChat,
      );
      expect(
        ThinkingWireDialectFacts.forTemplate(
          'opencode-go',
          apiMode: 'chat_completions',
        ),
        ThinkingWireDialect.nativePartner,
      );
    });
  });
}
