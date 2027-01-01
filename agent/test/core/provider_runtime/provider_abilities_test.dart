// Plan 746a G1: the closed ability/place vocabulary and curated template
// declarations.

import 'package:sanad_agent/core/provider_runtime/provider_abilities.dart';
import 'package:sanad_agent/engine/adapters/provider_profile.dart';
import 'package:sanad_agent/engine/adapters/provider_registry.dart';
import 'package:test/test.dart';

void main() {
  group('closed vocabulary', () {
    test('names every ability, place and input kind exactly once', () {
      expect(ProviderAbility.values.map((a) => a.wireName).toList(), [
        'chat',
        'decisions',
        'transcription',
        'read_aloud',
        'search',
        'image_generation',
        'video_generation',
        'realtime',
      ]);
      expect(ProviderPlace.values.map((p) => p.wireName).toList(), [
        'inside_sanad',
        'local',
        'cloud',
      ]);
      expect(ProviderInputKind.values.map((k) => k.wireName).toList(), [
        'image',
        'pdf',
        'audio',
        'video',
      ]);
    });

    test(
      'absent ability is served as chat; an unknown one is a typed refusal',
      () {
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
      },
    );

    test('chat, search and read-aloud have an execution path today', () {
      expect(ProviderAbility.chat.executable, isTrue);
      expect(ProviderAbility.search.executable, isTrue);
      expect(ProviderAbility.readAloud.executable, isTrue);
      for (final ability in ProviderAbility.values) {
        if (ability == ProviderAbility.chat ||
            ability == ProviderAbility.search ||
            ability == ProviderAbility.readAloud) {
          continue;
        }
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

    test(
      'live catalog types decide the chat list: chat, decision, embedding',
      () {
        // The live OpenCode Go catalog carries type "chat", "decision" or
        // "embedding" on each entry; an entry without a type stays chat.
        expect(
          ProviderAbility.classifyModelEntry(const {'id': 'm', 'type': 'chat'}),
          ProviderAbility.chat,
        );
        expect(
          ProviderAbility.classifyModelEntry(const {
            'id': 'm',
            'type': 'decision',
          }),
          ProviderAbility.decisions,
        );
        expect(
          ProviderAbility.classifyModelEntry(const {
            'id': 'm',
            'type': 'embedding',
          }),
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
      },
    );

    test('one shared rule says what may be offered for chat', () {
      bool offered(Object? entry) => ProviderAbility.mayOfferForChat(entry);

      expect(
        offered(const {
          'value': 'a',
          'model_metadata': {'type': 'chat'},
        }),
        isTrue,
      );
      expect(offered(const {'value': 'plain'}), isTrue);
      expect(offered(const {'value': 'd', 'type': 'decision'}), isFalse);
      expect(offered(const {'value': 'd', 'type': 'decisions'}), isFalse);
      expect(
        offered(const {
          'value': 'd',
          'model_metadata': {'type': 'decision'},
        }),
        isFalse,
      );
      expect(offered(const {'value': 'e', 'type': 'embedding'}), isFalse);
      // The rule has no in-use exemption: a saved route is not offered again.
      expect(
        ProviderAbility.nonChatKindOf(const {'value': 'd', 'type': 'decision'}),
        'a decision model',
      );
      expect(
        ProviderAbility.nonChatKindOf(const {
          'value': 'e',
          'type': 'embedding',
        }),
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
        // Task 1277: Deepgram is transcription-only; Plan 746d: Serper is the
        // one search-only template.
        if (profile.name == 'deepgram' ||
            profile.name == 'serper' ||
            profile.name == 'elevenlabs' ||
            profile.name == 'cartesia') {
          expect(chat, isEmpty, reason: profile.name);
          continue;
        }
        expect(chat, hasLength(1), reason: profile.name);
        expect(chat.single.wire, profile.apiMode, reason: profile.name);
      }
    });

    test('opencode-go also declares decisions; custom declares chat only', () {
      final go = ProviderRegistry.findByNameOrAlias('opencode-go')!;
      expect(go.abilityDeclarations.map((d) => d.ability).toList(), [
        ProviderAbility.chat,
        ProviderAbility.decisions,
      ]);
      final decisions = go.abilityDeclarations.firstWhere(
        (d) => d.ability == ProviderAbility.decisions,
      );
      expect(decisions.wire, isNull);

      final custom = ProviderRegistry.findByNameOrAlias('custom')!;
      expect(custom.abilityDeclarations.map((d) => d.ability).toList(), [
        ProviderAbility.chat,
      ]);
    });

    test('serper declares the search ability with its wire binding only', () {
      final serper = ProviderRegistry.findByNameOrAlias('serper')!;
      expect(serper.declaresChat, isFalse);
      expect(serper.abilities, [ProviderAbility.search]);
      final declaration = serper.abilityDeclarations.single;
      expect(declaration.ability, ProviderAbility.search);
      expect(declaration.wire, isNotNull);
      expect(declaration.wire, isNotEmpty);
      expect(serper.supportsModelFetch, isFalse);
      expect(serper.place, ProviderPlace.cloud);
      expect(serper.supportsMultipleInstances, isFalse);
      expect(ProviderRegistry.profiles.last.name, 'cartesia');
    });

    test('ElevenLabs and Cartesia declare read-aloud only (task 1383)', () {
      for (final entry in <String, String>{
        'elevenlabs': 'https://api.elevenlabs.io',
        'cartesia': 'https://api.cartesia.ai',
      }.entries) {
        final profile = ProviderRegistry.findByNameOrAlias(entry.key)!;
        expect(profile.declaresChat, isFalse, reason: entry.key);
        expect(profile.abilities, [
          ProviderAbility.readAloud,
        ], reason: entry.key);
        expect(profile.supportsModelFetch, isFalse, reason: entry.key);
        expect(profile.defaultBaseUrl, entry.value, reason: entry.key);
        expect(profile.docsUrl, isNotNull, reason: entry.key);
        expect(profile.place, ProviderPlace.cloud, reason: entry.key);
        final declaration = profile.abilityDeclarations.single;
        expect(
          declaration.ability,
          ProviderAbility.readAloud,
          reason: entry.key,
        );
        expect(declaration.wire, isNotNull, reason: entry.key);
        expect(declaration.wire, isNotEmpty, reason: entry.key);
      }
    });

    test(
      'Groq and Deepgram add read-aloud beside their existing ability (task 1394)',
      () {
        final groq = ProviderRegistry.findByNameOrAlias('groq')!;
        expect(groq.abilities, [
          ProviderAbility.chat,
          ProviderAbility.transcription,
          ProviderAbility.readAloud,
        ]);
        expect(groq.readAloudWire, 'cloud');
        expect(groq.declaresChat, isTrue);

        final deepgram = ProviderRegistry.findByNameOrAlias('deepgram')!;
        expect(deepgram.abilities, [
          ProviderAbility.transcription,
          ProviderAbility.readAloud,
        ]);
        expect(deepgram.readAloudWire, 'cloud');
        expect(deepgram.declaresChat, isFalse);
        expect(deepgram.transcriptionWire, 'streaming');
      },
    );

    test('OpenRouter keeps chat and adds read-aloud on the cloud wire', () {
      // Task 1393 (card 855): the present OpenRouter row reads text aloud.
      final openrouter = ProviderRegistry.findByNameOrAlias('openrouter')!;
      expect(openrouter.declaresChat, isTrue);
      expect(openrouter.abilities, [
        ProviderAbility.chat,
        ProviderAbility.readAloud,
      ]);
      final readAloud = openrouter.abilityDeclarations.firstWhere(
        (declaration) => declaration.ability == ProviderAbility.readAloud,
      );
      expect(readAloud.wire, 'cloud');
      expect(readAloud.ability.executable, isTrue);
      expect(openrouter.toPublicMap()['abilities'], [
        {'ability': 'chat', 'wire': 'chat_completions', 'executable': true},
        {'ability': 'read_aloud', 'wire': 'cloud', 'executable': true},
      ]);
    });

    test('the public template map carries the declarations additively', () {
      final map = ProviderRegistry.findByNameOrAlias(
        'opencode-go',
      )!.toPublicMap();
      expect(map['api_mode'], 'chat_completions');
      expect(map['abilities'], [
        {'ability': 'chat', 'wire': 'chat_completions', 'executable': true},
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
