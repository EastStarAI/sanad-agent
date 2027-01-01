import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/settings/data/device_settings_client.dart';
import 'package:sanad_client/features/settings/data/models/provider_page_dto.dart';
import 'package:sanad_client/features/settings/data/provider_page_client.dart';

class _StubCommands extends Fake implements DeviceCommandClient {
  _StubCommands(this.payload, {this.gate});

  final Map<String, dynamic> payload;
  Completer<Map<String, dynamic>>? gate;
  final List<Map<String, dynamic>> payloads = [];

  @override
  Future<Map<String, dynamic>> request({
    required DeviceConfig device,
    required String command,
    required String expectedEvent,
    Set<String>? acceptedEvents,
    Map<String, dynamic> payload = const {},
    Duration timeout = const Duration(seconds: 10),
    bool Function(Map<String, dynamic> payload)? payloadMatches,
  }) async {
    payloads.add(Map<String, dynamic>.from(payload));
    final held = gate;
    if (held != null) return held.future;
    return this.payload;
  }
}

ProviderInstanceDto _instance({
  String id = 'go',
  String name = 'OpenCode Go',
  String? model = 'kimi-k2.7-code',
  bool isDefault = false,
  bool chatEnabled = true,
  List<Map<String, dynamic>>? abilities,
}) => ProviderInstanceDto.fromJson({
  'id': id,
  'template_id': 'opencode-go',
  'display_name': name,
  'protocol': 'openai_compatible',
  'auth_method': 'api_key',
  'default_model': model,
  'status': 'ready',
  'is_default': isDefault,
  'config_revision': 1,
  'credential_revision': 1,
  'abilities':
      abilities ??
      [
        {'ability': 'chat', 'enabled': chatEnabled, 'executable': true},
      ],
});

void main() {
  test('ProviderPageClient reads the additive page and keeps instances', () async {
    final commands = _StubCommands({
      'instances': [
        {
          'id': 'go',
          'template_id': 'opencode-go',
          'display_name': 'OpenCode Go',
          'protocol': 'openai_compatible',
          'auth_method': 'api_key',
          'status': 'ready',
          'is_default': true,
          'config_revision': 1,
          'credential_revision': 1,
        },
      ],
      'page': {
        'chat_off': true,
        'tasks': [
          {
            'ability': 'chat',
            'state': 'not_chosen',
            'executable': true,
          },
          {
            'ability': 'transcription',
            'state': 'not_ready',
            'executable': false,
            'reason': 'dictation_disabled',
          },
          {
            'ability': 'search',
            'state': 'chosen',
            'executable': true,
            'search_provider': 'serper',
            'has_key': true,
            'place': 'cloud',
          },
        ],
        'providers': [
          {
            'id': 'sanad',
            'kind': 'built_in',
            'name': 'Sanad',
            'place': 'inside_sanad',
            'state': 'ready',
            'installed_models': 2,
            'abilities': [
              {
                'ability': 'transcription',
                'enabled': true,
                'executable': true,
              },
            ],
          },
        ],
        'search': {'provider': 'serper', 'has_key': true},
        'unknown_future_field': {'ignored': true},
      },
    });
    final client = ProviderPageClient(commands);

    final snapshot = await client.load(
      DeviceConfig(id: 'dev-1', name: 'Mac Desk'),
    );

    expect(commands.payloads, [
      {ProviderPageClient.includePageField: true},
    ]);
    expect(snapshot.instances.single.id, 'go');
    final page = snapshot.page!;
    expect(page.chatOff, isTrue);
    expect(page.tasks, hasLength(3));
    expect(page.tasks[1].reason, 'dictation_disabled');
    expect(page.tasks.last.searchProvider, 'serper');
    expect(page.tasks.last.searchHasKey, isTrue);
    expect(page.providers.single.isBuiltIn, isTrue);
    expect(page.providers.single.installedModels, 2);
    expect(page.providers.single.abilities.single.ability, 'transcription');
    expect(page.searchProvider, 'serper');
    expect(page.searchHasKey, isTrue);
  });

  test('kept answers belong to one device and retainDevices drops the rest', () async {
    final page = ProviderPageClient(_StubCommands({'page': {'tasks': []}}));
    final settings = DeviceSettingsClient(_StubCommands({}));
    final a = DeviceConfig(id: 'dev-a', name: 'A');
    final b = DeviceConfig(id: 'dev-b', name: 'B');

    await page.load(a);
    await page.load(b);
    await settings.load(a);
    await settings.load(b);
    expect(page.cachedSnapshotFor(a), isNotNull);
    expect(settings.cachedSnapshotFor(a), isNotNull);

    page.retainDevices({'dev-b'});
    settings.retainDevices({'dev-b'});
    expect(page.cachedSnapshotFor(a), isNull);
    expect(page.cachedSnapshotFor(b), isNotNull);
    expect(settings.cachedSnapshotFor(a), isNull);
    expect(settings.cachedSnapshotFor(b), isNotNull);
  });

  test('overlapping reads for one device are joined into one command', () async {
    final gate = Completer<Map<String, dynamic>>();
    final commands = _StubCommands(
      {'page': {'tasks': []}},
      gate: gate,
    );
    final client = ProviderPageClient(commands);
    final device = DeviceConfig(id: 'dev-a', name: 'A');

    final first = client.load(device);
    final second = client.load(device);
    expect(identical(first, second), isTrue);
    expect(commands.payloads, hasLength(1));

    gate.complete({'page': {'tasks': []}});
    await Future.wait([first, second]);
    expect(client.cachedSnapshotFor(device), isNotNull);
  });

  test('a late answer after removal or logout does not refill the cache', () async {
    final gate = Completer<Map<String, dynamic>>();
    final commands = _StubCommands(
      {'page': {'tasks': []}},
      gate: gate,
    );
    final client = ProviderPageClient(commands);
    final device = DeviceConfig(id: 'dev-a', name: 'A');

    final pending = client.load(device);
    client.retainDevices(const {});
    gate.complete({'page': {'tasks': []}});
    await pending;
    expect(client.cachedSnapshotFor(device), isNull);

    // Re-adding the device starts a fresh read that may cache again.
    client.retainDevices({'dev-a'});
    commands.gate = null;
    await client.load(device);
    expect(client.cachedSnapshotFor(device), isNotNull);

    client.retainDevices({'dev-a'}, reset: true);
    expect(client.cachedSnapshotFor(device), isNull);
  });

  test('ProviderPageClient reports page null for an older Agent answer', () async {
    final client = ProviderPageClient(
      _StubCommands({
        'instances': [
          {
            'id': 'go',
            'template_id': 'opencode-go',
            'display_name': 'OpenCode Go',
            'status': 'ready',
            'is_default': true,
          },
        ],
      }),
    );
    final snapshot = await client.load(
      DeviceConfig(id: 'dev-1', name: 'Mac Desk'),
    );
    expect(snapshot.page, isNull);
    expect(snapshot.instances.single.displayName, 'OpenCode Go');
  });

  test('chatOnlyFromInstances maps default, absent default and chat off', () {
    final chosen = ProviderPageDto.chatOnlyFromInstances([
      _instance(isDefault: true),
    ]);
    expect(chosen.tasks.single.state, 'chosen');
    expect(chosen.tasks.single.providerName, 'OpenCode Go');
    expect(chosen.tasks.single.model, 'kimi-k2.7-code');
    expect(chosen.tasks.single.place, isNull);
    expect(chosen.providers.single.isBuiltIn, isFalse);
    expect(chosen.providers.single.place, isNull);
    expect(chosen.providers.single.abilities.single.ability, 'chat');
    expect(chosen.chatOff, isFalse);

    final none = ProviderPageDto.chatOnlyFromInstances([_instance()]);
    expect(none.tasks.single.state, 'not_chosen');
    expect(none.chatOff, isFalse);

    final off = ProviderPageDto.chatOnlyFromInstances([
      _instance(isDefault: true, chatEnabled: false),
    ]);
    expect(off.tasks.single.state, 'not_chosen');
    expect(off.chatOff, isTrue);
    expect(off.providers.single.abilities.single.enabled, isFalse);
  });
}
