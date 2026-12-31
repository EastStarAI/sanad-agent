/// Plan 746a G4: the real Agent ability producer decoded by the real Client
/// consumers for the provider ability wire.
///
/// The Agent side runs its own real command handler in its own package
/// (through `agent/tool/provider_abilities_wire_probe.dart`) and this test
/// decodes that exact stdout with the real Client DTOs; nothing is checked in
/// as a fixture or generated as a golden file. 746b and 746c extend this gate.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_template_dto.dart';
import 'package:sanad_client/features/settings/data/models/provider_page_dto.dart';

Map<String, dynamic>? _cached;

/// Runs the real Agent producer once, or returns null when the sibling Agent
/// package is not prepared (a Client-only checkout has no Dart package config
/// for it). A probe that fails with the package present is a real failure.
Map<String, dynamic>? agentAbilityWire() {
  final cached = _cached;
  if (cached != null) return cached;
  final flutterRoot = Platform.environment['FLUTTER_ROOT'];
  if (flutterRoot == null) return null;
  final dart = p.join(
    flutterRoot,
    'bin',
    'cache',
    'dart-sdk',
    'bin',
    Platform.isWindows ? 'dart.exe' : 'dart',
  );
  final agentRoot = p.normalize(p.join(Directory.current.path, '..', 'agent'));
  final probe = File(
    p.join(agentRoot, 'tool', 'provider_abilities_wire_probe.dart'),
  );
  if (!probe.existsSync() || !Directory(p.join(agentRoot, '.dart_tool')).existsSync()) {
    return null;
  }
  final result = Process.runSync(
    dart,
    ['run', 'tool/provider_abilities_wire_probe.dart'],
    workingDirectory: agentRoot,
  );
  if (result.exitCode != 0) {
    fail('The Agent ability wire probe failed: ${result.stderr}');
  }
  return _cached =
      jsonDecode(result.stdout.toString().trim()) as Map<String, dynamic>;
}

void main() {
  const skipReason =
      'The sibling Agent package is not prepared; run `fvm flutter pub get` '
      'in agent/ to run the joint wire test.';

  /// A local Client-only checkout may skip this joint test; CI must prepare the
  /// Agent package so a silent skip cannot hide a broken preparation step.
  void skipMissingAgent() {
    if (Platform.environment['CI'] == 'true') {
      fail('$skipReason CI must not skip the joint wire test.');
    }
    markTestSkipped(skipReason);
  }

  test('the real Client decodes the real Agent ability wire', () {
    final wire = agentAbilityWire();
    if (wire == null) {
      skipMissingAgent();
      return;
    }

    // Templates: the declaration is additive and decoded by the real DTO.
    final templates = (wire['templates'] as List).cast<Map>();
    final go = ProviderTemplateDto.fromJson(
      Map<String, dynamic>.from(
        templates.firstWhere((t) => t['name'] == 'opencode-go'),
      ),
    );
    expect(go.supportsAbilities, isTrue);
    expect(go.abilities.map((a) => a.ability).toList(), [
      'chat',
      'decisions',
    ]);
    expect(go.abilities.first.wire, 'chat_completions');
    expect(go.abilities.first.executable, isTrue);
    expect(go.abilities.last.executable, isFalse);
    final custom = ProviderTemplateDto.fromJson(
      Map<String, dynamic>.from(
        templates.firstWhere((t) => t['name'] == 'custom'),
      ),
    );
    expect(custom.abilities.map((a) => a.ability).toList(), ['chat']);
    expect(go.place, 'cloud');
    expect(custom.place, isNull);

    // Plan 746c: create/update abilities accepted by the real Agent and
    // decoded by the Client DTO; one unexecutable declaration is refused.
    final createdAbilities = ProviderInstanceDto.fromJson(
      Map<String, dynamic>.from(wire['create_with_abilities'] as Map),
    );
    expect(createdAbilities.abilities.first.ability, 'chat');
    expect(createdAbilities.abilities.first.enabled, isTrue);
    final updatedAbilities = ProviderInstanceDto.fromJson(
      Map<String, dynamic>.from(wire['update_with_abilities'] as Map),
    );
    expect(updatedAbilities.abilities.first.enabled, isFalse);
    expect(wire['create_unexecutable_error_code'], 'ability_not_executable');
    final olderClientCreated = ProviderInstanceDto.fromJson(
      Map<String, dynamic>.from(wire['older_client_create'] as Map),
    );
    expect(olderClientCreated.templateId, 'openai');
    expect(olderClientCreated.abilities.single.ability, 'chat');
    expect(olderClientCreated.chatEnabled, isTrue);

    // Instance with chat on, then the same instance after chat is off.
    final on = ProviderInstanceDto.fromJson(
      Map<String, dynamic>.from(wire['instance_chat_on'] as Map),
    );
    expect(on.supportsAbilities, isTrue);
    expect(on.chatEnabled, isTrue);
    final off = ProviderInstanceDto.fromJson(
      Map<String, dynamic>.from(wire['instance_chat_off'] as Map),
    );
    expect(off.chatEnabled, isFalse);

    // An older Agent answer: the same projection without the ability key.
    final legacy = ProviderInstanceDto.fromJson(
      Map<String, dynamic>.from(wire['legacy_instance_without_abilities'] as Map),
    );
    expect(legacy.supportsAbilities, isFalse);
    expect(legacy.chatEnabled, isTrue);

    // The chat picker reads the snapshot: chat off is decoded and the default
    // instance id is null while chat has no default.
    final snapshot = Map<String, dynamic>.from(
      wire['snapshot_after_chat_off'] as Map,
    );
    expect(snapshot['default_instance_id'], isNull);
    final row = ModelCacheInstanceDto.fromJson(
      Map<String, dynamic>.from(
        (snapshot['instances'] as List).cast<Map>().single,
      ),
    );
    expect(row.supportsAbilities, isTrue);
    expect(row.chatEnabled, isFalse);

    final result = Map<String, dynamic>.from(wire['ability_set_result'] as Map);
    expect(result['event'], 'provider.ability.result');
    expect(result['ability'], 'chat');
    expect(result['enabled'], isFalse);
    expect(result['chat_unassigned'], isTrue);

    // Plan 746b: the page projection rides additively inside the same
    // provider.instances.list result and decodes with the real Client DTO.
    final pageOn = ProviderPageDto.fromJson(
      Map<String, dynamic>.from(wire['page_on'] as Map),
    );
    expect(pageOn.chatOff, isFalse);
    final chatOn = pageOn.tasks.firstWhere((t) => t.ability == 'chat');
    expect(chatOn.state, 'chosen');
    expect(chatOn.providerName, 'OpenCode Go');
    expect(chatOn.model, 'kimi-k2.7-code');
    expect(chatOn.place, 'cloud');
    expect(
      pageOn.tasks.map((t) => t.ability).toList(),
      containsAllInOrder([
        'chat',
        'transcription',
        'read_aloud',
        'search',
        'image_generation',
        'realtime',
      ]),
    );
    final search = pageOn.tasks.firstWhere((t) => t.ability == 'search');
    expect(search.providerName, 'DuckDuckGo');
    expect(search.searchProvider, 'ddg');
    expect(pageOn.searchProvider, 'ddg');
    final searchMap = Map<String, dynamic>.from(
      Map<String, dynamic>.from(wire['page_on'] as Map)['search'] as Map,
    );
    expect(searchMap.keys.toSet(), {'provider', 'provider_name', 'has_key'});
    expect(pageOn.providers.first.isBuiltIn, isTrue);
    expect(pageOn.providers.first.name, 'Sanad');
    expect(pageOn.providers.first.place, 'inside_sanad');
    expect(pageOn.providers.first.installedModels, 0);
    expect(pageOn.providers.any((p) => p.kind == 'instance'), isTrue);

    final pageOff = ProviderPageDto.fromJson(
      Map<String, dynamic>.from(wire['page_off'] as Map),
    );
    expect(pageOff.chatOff, isTrue);
    expect(pageOff.tasks.first.state, 'not_chosen');
    final offRow = pageOff.providers.firstWhere((p) => p.id == off.id);
    expect(offRow.chatEnabled, isFalse);

    // The pre-746b Agent answer has no page; the Client builds the chat-only
    // surface from the old instance list instead of an empty catalog.
    final legacyList = Map<String, dynamic>.from(
      wire['legacy_instances_list_without_page'] as Map,
    );
    expect(legacyList.containsKey('page'), isFalse);
    final legacyInstances = (legacyList['instances'] as List)
        .cast<Map>()
        .map(
          (entry) => ProviderInstanceDto.fromJson(
            Map<String, dynamic>.from(entry),
          ),
        )
        .toList();
    final fallback = ProviderPageDto.chatOnlyFromInstances(legacyInstances);
    expect(fallback.tasks.single.ability, 'chat');
    expect(fallback.tasks.single.providerName, 'OpenCode Go');
    expect(fallback.tasks.single.model, 'kimi-k2.7-code');
    expect(fallback.tasks.single.place, isNull);
    expect(fallback.providers.single.abilities.single.ability, 'chat');
  });
}
