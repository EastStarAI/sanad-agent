/// Task 1301 (card 765) — OpenCode Zen as a chat provider: its own template
/// beside OpenCode Go, chat models only on the three wired families through
/// the shared catalog-wire routing Go uses. Synthetic fixture only; no key,
/// sign-in or paid request. Fixture shapes mirror the public models.dev
/// `opencode` entry and the saved live Zen catalog (2026-12-31).
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/core/provider_runtime/provider_abilities.dart';
import 'package:sanad_agent/core/provider_runtime/provider_model_wire.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_wire_dialect.dart';
import 'package:sanad_agent/engine/adapters/models_dev_service.dart';
import 'package:sanad_agent/engine/adapters/opencode_session_affinity.dart';
import 'package:sanad_agent/engine/adapters/provider_registry.dart';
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
      // Chat only: image, video, speech, decisions, realtime and embedding
      // abilities are not declared yet.
      expect(zen.abilities, [ProviderAbility.chat]);
      expect(zen.abilityDeclarations, hasLength(1));
      expect(zen.abilityDeclarations.single.wire, 'chat_completions');
      expect(zen.abilityDeclarations.single.ability.executable, isTrue);
      // Reachable by every alias, like the other templates.
      expect(ProviderRegistry.findByNameOrAlias('zen')!.name, 'opencode-zen');
      expect(
        ProviderRegistry.findByNameOrAlias('OpenCode Zen'),
        isNull,
        reason: 'lookup is by id or alias, not display name',
      );
    });

    test('default model is a wired chat model listed today', () {
      final zen = ProviderRegistry.findByNameOrAlias('opencode-zen')!;
      // First fallback is the template default: a chat-completions model in
      // the saved Zen catalog and today's models.dev `opencode` entry.
      expect(zen.fallbackModels.first, 'deepseek-v4.1-flash');
      expect(
        zen.fallbackModels,
        containsAll([
          'deepseek-v4.1-flash',
          'kimi-k3',
          'minimax-m3',
          'gpt-6-luna',
          'claude-haiku-5-5',
          'claude-sonnet-5-6',
        ]),
      );
      // No unwired or non-chat model is offered as a preset.
      for (final model in zen.fallbackModels) {
        expect(
          model,
          isNot(contains('gemini')),
          reason: 'google-wire model $model has no adapter here',
        );
      }
    });

    test('Go template stays byte-identical in its declared facts', () {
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

      // Chat-completions models keep the configured Zen wire and base.
      expect(wireFor('deepseek-v4.1-flash'), isNull);
      // A google-wire model has no override here; it is not offered for
      // chat by the shared rule (provider_abilities_test) and no wire is
      // guessed for it.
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
      // No live evidence that Zen passes the first-party native envelope;
      // the Go partner admission is unchanged.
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
