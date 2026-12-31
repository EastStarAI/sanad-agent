// Plan 746a: the Client half of the ability wire.
//
// A newer Client decodes the Agent's additive ability state; an older Agent
// answers with no ability data, which renders as the chat-only surface and
// marks ability writes unavailable.

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_template_dto.dart';

void main() {
  group('an older Agent answer carries no ability data', () {
    test('instance: no ability key means chat-only and no ability write', () {
      final dto = ProviderInstanceDto.fromJson(const {
        'id': 'inst-1',
        'template_id': 'opencode-go',
        'display_name': 'Go',
        'protocol': 'openai_compatible',
        'auth_method': 'api_key',
        'status': 'ready',
        'is_default': true,
      });
      expect(dto.supportsAbilities, isFalse);
      expect(dto.chatEnabled, isTrue);
      expect(dto.abilities, isEmpty);
    });

    test('snapshot instance: absent key keeps today chat picker entries', () {
      final dto = ModelCacheInstanceDto.fromJson(const {
        'id': 'inst-1',
        'display_name': 'Go',
        'status': 'ready',
        'models': [],
      });
      expect(dto.supportsAbilities, isFalse);
      expect(dto.chatEnabled, isTrue);
    });

    test('template: absent key declares no abilities', () {
      final dto = ProviderTemplateDto.fromJson(const {'name': 'opencode-go'});
      expect(dto.supportsAbilities, isFalse);
      expect(dto.abilities, isEmpty);
    });
  });

  group('a newer Agent answer carries additive ability state', () {
    test('instance: per-ability state round-trips, chat off reads as off', () {
      final dto = ProviderInstanceDto.fromJson(const {
        'id': 'inst-1',
        'template_id': 'opencode-go',
        'display_name': 'Go',
        'protocol': 'openai_compatible',
        'auth_method': 'api_key',
        'status': 'ready',
        'is_default': false,
        'abilities': [
          {
            'ability': 'chat',
            'enabled': false,
            'default_model': null,
            'is_default': false,
            'executable': true,
            'wire': 'chat_completions',
          },
          {'ability': 'decisions', 'enabled': true, 'executable': false},
          {'ability': 'future_ability', 'enabled': false},
        ],
      });
      expect(dto.supportsAbilities, isTrue);
      expect(dto.chatEnabled, isFalse);
      expect(dto.abilities.map((a) => a.ability).toList(), [
        'chat',
        'decisions',
        'future_ability',
      ]);
      expect(dto.toJson()['abilities'], isA<List>());
    });

    test('snapshot instance: chat off is decoded for the chat picker', () {
      final dto = ModelCacheInstanceDto.fromJson(const {
        'id': 'inst-1',
        'display_name': 'Go',
        'status': 'ready',
        'models': [],
        'abilities': [
          {'ability': 'chat', 'enabled': false},
        ],
      });
      expect(dto.supportsAbilities, isTrue);
      expect(dto.chatEnabled, isFalse);
    });

    // Review 1281 point 5 (Client side): the Agent snapshot wire for a
    // transcription-only instance declares no chat ability, so the chat
    // picker must read it as chat-disabled (absent list still defaults true).
    test('snapshot instance: transcription-only abilities read chat-disabled', () {
      final dto = ModelCacheInstanceDto.fromJson(const {
        'id': 'inst-dg',
        'display_name': 'Deepgram',
        'status': 'ready',
        'models': [],
        'abilities': [
          {
            'ability': 'transcription',
            'enabled': true,
            'default_model': null,
            'is_default': false,
            'executable': false,
            'wire': 'streaming',
          },
        ],
      });
      expect(dto.supportsAbilities, isTrue);
      expect(dto.chatEnabled, isFalse);
    });

    test('template: declarations carry wire and executable flags', () {
      final dto = ProviderTemplateDto.fromJson(const {
        'name': 'opencode-go',
        'abilities': [
          {'ability': 'chat', 'wire': 'chat_completions', 'executable': true},
          {'ability': 'decisions', 'executable': false},
        ],
      });
      expect(dto.supportsAbilities, isTrue);
      expect(dto.abilities.map((a) => a.ability).toList(), [
        'chat',
        'decisions',
      ]);
      expect(dto.abilities.first.wire, 'chat_completions');
      expect(dto.abilities.first.executable, isTrue);
      expect(dto.abilities.last.wire, isNull);
      expect(dto.abilities.last.executable, isFalse);
      expect(dto.toJson()['abilities'], isA<List>());
    });
  });
}
