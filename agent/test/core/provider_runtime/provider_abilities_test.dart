// Plan 746a G1: the closed ability/place vocabulary and curated template
// declarations.

import 'package:sanad_agent/core/provider_runtime/provider_abilities.dart';
import 'package:sanad_agent/engine/adapters/provider_profile.dart';
import 'package:sanad_agent/engine/adapters/provider_registry.dart';
import 'package:test/test.dart';

void main() {
  group('closed vocabulary', () {
    test('names every ability, place and input kind exactly once', () {
      expect(
        ProviderAbility.values.map((a) => a.wireName).toList(),
        [
          'chat',
          'decisions',
          'transcription',
          'read_aloud',
          'search',
          'image_generation',
          'video_generation',
          'realtime',
        ],
      );
      expect(
        ProviderPlace.values.map((p) => p.wireName).toList(),
        ['inside_sanad', 'local', 'cloud'],
      );
      expect(
        ProviderInputKind.values.map((k) => k.wireName).toList(),
        ['image', 'pdf', 'audio', 'video'],
      );
    });

    test('absent ability is served as chat; an unknown one is a typed refusal', () {
      expect(resolveRequestedAbility(null), ProviderAbility.chat);
      expect(resolveRequestedAbility(''), ProviderAbility.chat);
      expect(resolveRequestedAbility('chat'), ProviderAbility.chat);
      expect(
        resolveRequestedAbility('transcription'),
        ProviderAbility.transcription,
      );

      expect(
        () => resolveRequestedAbility('telepathy'),
        throwsA(
          isA<ProviderAbilityException>()
              .having((e) => e.code, 'code', 'unknown_ability')
              .having((e) => e.message, 'message', contains('telepathy')),
        ),
      );
    });

    test('only chat has an execution path today', () {
      expect(ProviderAbility.chat.executable, isTrue);
      for (final ability in ProviderAbility.values) {
        if (ability == ProviderAbility.chat) continue;
        expect(ability.executable, isFalse, reason: ability.wireName);
      }
    });

    test('realtime and decisions are listed apart from chat and not ready', () {
      expect(ProviderAbility.realtime.listedApartFromChat, isTrue);
      expect(ProviderAbility.decisions.listedApartFromChat, isTrue);
      expect(ProviderAbility.chat.listedApartFromChat, isFalse);
      expect(ProviderAbility.realtime.executable, isFalse);
      expect(ProviderAbility.decisions.executable, isFalse);
    });

    test('decision-typed models are classified as decisions, others as chat', () {
      expect(
        ProviderAbility.classifyModelEntry(const {'id': 'm', 'type': 'decisions'}),
        ProviderAbility.decisions,
      );
      expect(
        ProviderAbility.classifyModelEntry(const {'id': 'm', 'type': 'chat'}),
        ProviderAbility.chat,
      );
      expect(
        ProviderAbility.classifyModelEntry(const {'id': 'm'}),
        ProviderAbility.chat,
      );
    });
  });

  group('template declarations', () {
    test('every curated template declares chat bound to its present wire', () {
      for (final profile in ProviderRegistry.profiles) {
        final chat = profile.abilityDeclarations
            .where((d) => d.ability == ProviderAbility.chat)
            .toList();
        expect(chat, hasLength(1), reason: profile.name);
        expect(chat.single.wire, profile.apiMode, reason: profile.name);
      }
    });

    test('opencode-go also declares decisions; custom declares chat only', () {
      final go = ProviderRegistry.findByNameOrAlias('opencode-go')!;
      expect(
        go.abilityDeclarations.map((d) => d.ability).toList(),
        [ProviderAbility.chat, ProviderAbility.decisions],
      );
      final decisions = go.abilityDeclarations
          .firstWhere((d) => d.ability == ProviderAbility.decisions);
      expect(decisions.wire, isNull);

      final custom = ProviderRegistry.findByNameOrAlias('custom')!;
      expect(
        custom.abilityDeclarations.map((d) => d.ability).toList(),
        [ProviderAbility.chat],
      );
    });

    test('the public template map carries the declarations additively', () {
      final map = ProviderRegistry.findByNameOrAlias('opencode-go')!
          .toPublicMap();
      expect(map['api_mode'], 'chat_completions');
      expect(map['abilities'], [
        {
          'ability': 'chat',
          'wire': 'chat_completions',
          'executable': true,
        },
        {'ability': 'decisions', 'executable': false},
      ]);
    });

    test('route-wire copies keep the declarations', () {
      const source = ProviderProfile(
        name: 'x',
        apiMode: 'chat_completions',
        abilities: [ProviderAbility.chat, ProviderAbility.decisions],
      );
      final copy = source.withRouteWire(
        apiMode: 'codex_responses',
        protocol: 'openai_compatible',
        baseUrl: 'https://example.invalid/v1',
      );
      expect(copy.abilities, source.abilities);
      expect(
        copy.abilityDeclarations
            .firstWhere((d) => d.ability == ProviderAbility.chat)
            .wire,
        'codex_responses',
      );
    });
  });
}
