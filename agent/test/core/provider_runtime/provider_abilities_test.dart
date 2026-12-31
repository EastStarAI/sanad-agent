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

    test('live catalog types decide the chat list: chat, decision, embedding', () {
      // The live OpenCode Go catalog carries type "chat", "decision" or
      // "embedding" on each entry; the live OpenCode Zen catalog additionally
      // carries "image", "video", "speech", "transcription" and "realtime"
      // (saved catalog, task 1301). Only "chat" is offered for chat; an entry
      // without a type stays chat.
      expect(
        ProviderAbility.classifyModelEntry(const {'id': 'm', 'type': 'chat'}),
        ProviderAbility.chat,
      );
      expect(
        ProviderAbility.classifyModelEntry(const {'id': 'm', 'type': 'decision'}),
        ProviderAbility.decisions,
      );
      expect(
        ProviderAbility.classifyModelEntry(const {'id': 'm', 'type': 'embedding'}),
        isNull,
      );
      expect(
        ProviderAbility.classifyModelEntry(const {'id': 'm'}),
        ProviderAbility.chat,
      );
      // The cached entry keeps the raw catalog fields under model_metadata.
      expect(
        ProviderAbility.classifyModelEntry(const {
          'value': 'm',
          'model_metadata': {'type': 'decision'},
        }),
        ProviderAbility.decisions,
      );
      expect(
        ProviderAbility.classifyModelEntry(const {
          'value': 'm',
          'model_metadata': {'type': 'embedding'},
        }),
        isNull,
      );
      // Task 1301: Zen non-chat types never enter the chat list.
      for (final type in [
        'image',
        'video',
        'speech',
        'transcription',
        'realtime',
      ]) {
        expect(
          ProviderAbility.classifyModelEntry({'id': 'm', 'type': type}),
          isNull,
          reason: type,
        );
      }
      // Task 1301: a chat model on a wire Sanad has no adapter for
      // (generate-content / interactions) is not offered; the three wired
      // families are.
      expect(
        ProviderAbility.classifyModelEntry(const {
          'id': 'm',
          'type': 'chat',
          'recommended_api': 'interactions',
          'api': {'generate-content': {}, 'interactions': {}},
        }),
        isNull,
      );
      for (final api in ['chat-completions', 'responses', 'messages']) {
        expect(
          ProviderAbility.classifyModelEntry({
            'id': 'm',
            'type': 'chat',
            'recommended_api': api,
          }),
          ProviderAbility.chat,
          reason: api,
        );
      }
    });

    test('one shared rule says what may be offered for chat', () {
      bool offered(Object? entry) => ProviderAbility.mayOfferForChat(entry);

      expect(offered(const {'value': 'a', 'model_metadata': {'type': 'chat'}}), isTrue);
      expect(offered(const {'value': 'plain'}), isTrue);
      expect(offered(const {'value': 'd', 'type': 'decision'}), isFalse);
      expect(offered(const {'value': 'd', 'type': 'decisions'}), isFalse);
      expect(
        offered(const {'value': 'd', 'model_metadata': {'type': 'decision'}}),
        isFalse,
      );
      expect(offered(const {'value': 'e', 'type': 'embedding'}), isFalse);
      // Task 1301: Zen image/video/speech/transcription/realtime catalog
      // entries and unwired chat entries are never offered for chat.
      for (final type in ['image', 'video', 'speech', 'transcription', 'realtime']) {
        expect(offered({'value': 'x', 'type': type}), isFalse, reason: type);
      }
      expect(
        offered(const {
          'value': 'x',
          'model_metadata': {
            'type': 'chat',
            'recommended_api': 'interactions',
          },
        }),
        isFalse,
      );
      // The rule has no in-use exemption: a saved route is not offered again.
      expect(
        ProviderAbility.nonChatKindOf(const {'value': 'd', 'type': 'decision'}),
        'a decision model',
      );
      expect(
        ProviderAbility.nonChatKindOf(const {'value': 'e', 'type': 'embedding'}),
        'an embedding model',
      );
      expect(ProviderAbility.nonChatKindOf(const {'value': 'plain'}), isNull);
    });
  });

  group('template declarations', () {
    test('every curated template declares chat bound to its present wire', () {
      for (final profile in ProviderRegistry.profiles) {
        final chat = profile.abilityDeclarations
            .where((d) => d.ability == ProviderAbility.chat)
            .toList();
        // Task 1277: Deepgram is the one transcription-only template.
        if (profile.name == 'deepgram') {
          expect(chat, isEmpty, reason: profile.name);
          continue;
        }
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
