import 'dart:convert';

import 'package:sanad_agent/cli/models/provider_selector.dart';
import 'package:sanad_agent/cli/runner/sanad_command_runner.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:test/test.dart';

import '../support/isolated_sanad_test_home.dart';

ProviderInstance _instance({
  required String id,
  required String templateId,
  required String displayName,
  required String defaultModel,
  bool isDefault = false,
}) => ProviderInstance(
  id: id,
  templateId: templateId,
  displayName: displayName,
  protocol: 'openai',
  authMethod: 'api_key',
  defaultModel: defaultModel,
  status: 'ready',
  isDefault: isDefault,
  configRevision: 1,
  credentialRevision: 1,
  requestsPerMinute: 60,
  allowAutoFailover: false,
  createdAt: DateTime.utc(2026, 10, 22),
  updatedAt: DateTime.utc(2026, 10, 22),
);

void main() {
  useIsolatedSanadTestHome();

  late StringBuffer out;
  late StringBuffer err;

  final openCode = _instance(
    id: '03d73aab-7b1f-4530-bbf4-2119b112630d',
    templateId: 'opencode-go',
    displayName: 'OpenCode Go',
    defaultModel: 'deepseek-v4.1-flash',
    isDefault: true,
  );
  final zai = _instance(
    id: '70ff7580-b456-4abb-b87b-63c1a25df59a',
    templateId: 'zai-coding',
    displayName: 'Z.AI Coding Plan',
    defaultModel: 'glm-5.2',
  );

  setUp(() {
    out = StringBuffer();
    err = StringBuffer();

    final db = AgentStateDatabase.atPath(getSanadStateHome());
    try {
      final repo = ProviderInstanceRepository(db);
      repo.createInstance(openCode);
      repo.createInstance(zai);
      repo.upsertModelCache(
        instanceId: openCode.id,
        cacheKey: 'models',
        models: [
          {
            'value': 'deepseek-v4.1-flash',
            'label': 'Deepseek V4.1 Flash',
            'supports_reasoning': true,
            'thinking_control': {
              'status': 'supported',
              'kind': 'effort',
              'options': [
                {'id': 'off', 'label': 'Off', 'is_off': true},
                {'id': 'low', 'label': 'Low'},
                {'id': 'high', 'label': 'High'},
                {
                  'id': 'max',
                  'label': 'Max',
                  'is_provider_default': true,
                },
              ],
              'default_option_id': 'max',
              'default_source': 'config_override',
              'capability_revision': '1:2:override_abc:deepseek-v4.1-flash',
              'source': 'config_override',
            },
          },
          {'value': 'kimi-k3', 'label': 'Kimi K3', 'supports_reasoning': true},
        ],
        fetchedAt: DateTime.utc(2026, 10, 22),
        source: 'live',
        configRevision: 1,
        credentialRevision: 1,
      );
      repo.upsertModelCache(
        instanceId: zai.id,
        cacheKey: 'models',
        models: [
          {'value': 'glm-5.2', 'label': 'Glm 5.2'},
          {
            'value': 'glm-5.3',
            'label': 'Glm 5.3',
            'thinking_control': {
              'status': 'unknown',
              'options': [],
              'capability_revision': '1:2:unknown:glm-5.3',
              'source': 'unconfigured',
            },
          },
        ],
        fetchedAt: DateTime.utc(2026, 10, 22),
        source: 'live',
        configRevision: 1,
        credentialRevision: 1,
      );
    } finally {
      db.dispose();
    }
  });

  Future<int> runModels(List<String> args) => SanadCommandRunner(
    stdoutSink: out,
    stderrSink: err,
  ).run(['models', ...args]);

  Iterable<String> providerLines(String text) =>
      const LineSplitter().convert(text).where((line) => line.contains('• Provider'));

  group('sanad models provider filtering', () {
    test('without a filter it still reports every configured provider', () async {
      expect(await runModels([]), 0);
      final lines = providerLines(out.toString()).toList();
      expect(lines, hasLength(2));
      expect(lines.first, contains('OpenCode Go'));
      expect(out.toString(), contains('glm-5.2'));
    });

    test('--provider <template id> reports exactly one provider', () async {
      expect(await runModels(['--provider', 'opencode-go']), 0);
      final lines = providerLines(out.toString()).toList();
      expect(lines, hasLength(1));
      expect(lines.single, contains('opencode-go'));
      expect(out.toString(), contains('kimi-k3'));
      expect(out.toString(), isNot(contains('glm-5.2')));
    });

    test('--provider accepts the instance id and the display name alike', () async {
      expect(await runModels(['--provider', openCode.id]), 0);
      final byId = out.toString();
      out.clear();

      expect(await runModels(['--provider', '  opencode   go ']), 0);
      final byName = out.toString();

      expect(byName, byId);
      expect(providerLines(byName).single, contains('OpenCode Go'));
    });

    test('--provider uses the first matching tier deterministically', () {
      final resolution = ProviderSelector.resolve([openCode, zai], 'zai-coding');
      expect(resolution, isA<ProviderSelectorMatch>());
      expect((resolution as ProviderSelectorMatch).instance.id, zai.id);
    });

    test('an unknown selector fails closed with actionable stderr', () async {
      expect(await runModels(['--provider', 'nope']), 2);
      expect(providerLines(out.toString()), isEmpty);
      expect(err.toString(), contains('does not match any configured provider'));
      expect(err.toString(), contains('opencode-go'));
      expect(err.toString(), contains('zai-coding'));
    });

    test('an ambiguous selector is an error, never a guess', () async {
      final twinA = _instance(
        id: 'twin-a',
        templateId: 'custom',
        displayName: 'Same Name',
        defaultModel: 'm-a',
      );
      final twinB = _instance(
        id: 'twin-b',
        templateId: 'custom',
        displayName: 'Same Name',
        defaultModel: 'm-b',
      );
      final resolution = ProviderSelector.resolve([twinA, twinB], 'Same Name');
      expect(resolution, isA<ProviderSelectorAmbiguous>());
      expect((resolution as ProviderSelectorAmbiguous).candidates, hasLength(2));
    });
  });

  group('sanad models model filtering', () {
    test('--model narrows the catalog inside the selected provider', () async {
      expect(
        await runModels(['--provider', 'opencode-go', '--model', 'kimi-k3']),
        0,
      );
      final text = out.toString();
      expect(providerLines(text), hasLength(1));
      expect(text, contains('Available Models (1)'));
      expect(text, contains('    - kimi-k3'));
      expect(text, isNot(contains('    - deepseek-v4.1-flash')));
    });

    test('--model from another provider fails with a usage error', () async {
      expect(await runModels(['--provider', 'opencode-go', '--model', 'glm-5.3']), 2);
      expect(out.toString(), isEmpty);
      expect(err.toString(), contains('is not in the cached catalog'));
    });
  });

  group('sanad models context window', () {
    test('the listing shows one effective window for every model', () async {
      expect(await runModels(['--provider', 'opencode-go']), 0);
      final text = out.toString();
      expect(text, contains('kimi-k3'));
      expect(text, contains('ctx 358000'));
    });

    test('a single-model inspection names the built-in default', () async {
      expect(
        await runModels([
          '--provider',
          'opencode-go',
          '--model',
          'deepseek-v4.1-flash',
        ]),
        0,
      );
      expect(
        out.toString(),
        contains('context window: 358000 tokens (built-in)'),
      );
    });

    test('an unknown window names the global cap', () async {
      expect(
        await runModels(['--provider', 'opencode-go', '--model', 'kimi-k3']),
        0,
      );
      expect(
        out.toString(),
        contains('context window: 358000 tokens (unknown-cloud-cap)'),
      );
    });

    test('a capped catalog value names its layer and the raw value', () async {
      final db = AgentStateDatabase.atPath(getSanadStateHome());
      try {
        ProviderInstanceRepository(db).upsertModelCache(
          instanceId: openCode.id,
          cacheKey: 'models',
          models: [
            {'value': 'deepseek-v4.1-flash', 'label': 'Deepseek V4.1 Flash'},
            {'value': 'kimi-k3', 'label': 'Kimi K3'},
            {
              'value': 'big-window-model',
              'label': 'Big Window Model',
              'context_window': 358000,
              'context_window_raw': 1000000,
            },
          ],
          fetchedAt: DateTime.utc(2026, 10, 22),
          source: 'live',
          configRevision: 1,
          credentialRevision: 1,
        );
      } finally {
        db.dispose();
      }

      expect(
        await runModels([
          '--provider',
          'opencode-go',
          '--model',
          'big-window-model',
        ]),
        0,
      );
      expect(
        out.toString(),
        contains(
          'context window: 358000 tokens (catalog; capped from 1000000)',
        ),
      );
    });
  });

  group('sanad models thinking capability', () {
    test('--json carries the resolved thinking levels per route', () async {
      expect(
        await runModels([
          '--provider',
          'opencode-go',
          '--model',
          'deepseek-v4.1-flash',
          '--json',
        ]),
        0,
      );
      final decoded = jsonDecode(out.toString()) as Map<String, dynamic>;
      final models =
          (decoded['providers'] as List<dynamic>).single['models']
              as List<dynamic>;
      final control =
          (models.single as Map<String, dynamic>)['thinking_control']
              as Map<String, dynamic>;
      expect(control['status'], 'supported');
      expect(control['kind'], 'effort');
      expect(
        (control['options'] as List<dynamic>)
            .map((option) => (option as Map<String, dynamic>)['id']),
        ['off', 'low', 'high', 'max'],
      );
      expect(control['default_option_id'], 'max');
      expect(control['default_source'], 'config_override');
      expect(control['source'], 'config_override');
    });

    test('a model without a descriptor keeps the documented shape', () async {
      expect(
        await runModels([
          '--provider',
          'opencode-go',
          '--model',
          'kimi-k3',
          '--json',
        ]),
        0,
      );
      final decoded = jsonDecode(out.toString()) as Map<String, dynamic>;
      final models =
          (decoded['providers'] as List<dynamic>).single['models']
              as List<dynamic>;
      final entry = models.single as Map<String, dynamic>;
      expect(entry.containsKey('thinking_control'), isFalse);
      expect(entry.keys, [
        'value',
        'label',
        'supports_reasoning',
        'is_default',
        'context_window',
        'context_window_source',
      ]);
    });

    test('the resolved context window and its source are always reported', () async {
      expect(
        await runModels([
          '--provider',
          'opencode-go',
          '--model',
          'kimi-k3',
          '--json',
        ]),
        0,
      );
      final decoded = jsonDecode(out.toString()) as Map<String, dynamic>;
      final entry =
          ((decoded['providers'] as List<dynamic>).single['models']
                  as List<dynamic>)
              .single
              as Map<String, dynamic>;
      expect(entry['context_window'], 358000);
      expect(entry['context_window_source'], 'unknown-cloud-cap');
      expect(entry.containsKey('context_window_capped_from'), isFalse);
    });

    test('an unknown descriptor is shown honestly with no invented levels', () async {
      expect(
        await runModels(['--provider', 'zai-coding', '--model', 'glm-5.3']),
        0,
      );
      final text = out.toString();
      expect(text, contains('thinking: unknown'));
      expect(text, isNot(contains('thinking: supported')));
    });

    test('the human block lists the levels and marks off and the default', () async {
      expect(
        await runModels(['--provider', 'opencode-go', '--model', 'deepseek-v4.1-flash']),
        0,
      );
      final text = out.toString();
      expect(text, contains('thinking: supported (effort)'));
      expect(text, contains('off [off]'));
      expect(text, contains('max [default]'));
    });

    test('a single-model inspection reports the authority provenance', () async {
      expect(
        await runModels(['--provider', 'opencode-go', '--model', 'deepseek-v4.1-flash']),
        0,
      );
      final text = out.toString();
      expect(text, contains('thinking source: config_override'));
      expect(text, contains('thinking default: max (from config_override)'));
      expect(
        text,
        contains('capability revision: 1:2:override_abc:deepseek-v4.1-flash'),
      );
    });

    test('a full listing omits the per-model authority provenance', () async {
      expect(await runModels(['--provider', 'opencode-go']), 0);
      final text = out.toString();
      expect(text, contains('thinking: supported (effort)'));
      expect(text, isNot(contains('capability revision:')));
    });
  });

  group('sanad models JSON output', () {
    test('--json emits one machine-readable object for the selection', () async {
      expect(await runModels(['--provider', 'opencode-go', '--json']), 0);
      final decoded = jsonDecode(out.toString()) as Map<String, dynamic>;
      expect(decoded['schema'], 'sanad.models.v1');
      final providers = decoded['providers'] as List<dynamic>;
      expect(providers, hasLength(1));
      final provider = providers.single as Map<String, dynamic>;
      expect(provider['template_id'], 'opencode-go');
      expect(provider['catalog_source'], 'live');
      final models = provider['models'] as List<dynamic>;
      expect(models, hasLength(2));
      expect(
        models.map((model) => (model as Map<String, dynamic>)['value']),
        containsAll(['deepseek-v4.1-flash', 'kimi-k3']),
      );
      expect(
        models
            .cast<Map<String, dynamic>>()
            .firstWhere((model) => model['value'] == 'deepseek-v4.1-flash')['is_default'],
        isTrue,
      );
    });
  });

  group('sanad models saved and non-chat routes', () {
    test('--model names a non-chat cached model instead of calling it uncached', () async {
      final db = AgentStateDatabase.atPath(getSanadStateHome());
      try {
        final repo = ProviderInstanceRepository(db);
        repo.upsertModelCache(
          instanceId: openCode.id,
          cacheKey: 'models',
          models: const [
            {'value': 'deepseek-v4.1-flash'},
            {'value': 'zen-decision', 'type': 'decision'},
            {'value': 'embed-1', 'type': 'embedding'},
          ],
          fetchedAt: DateTime.utc(2026, 10, 22),
          source: 'live',
          configRevision: 1,
          credentialRevision: 1,
        );
      } finally {
        db.dispose();
      }

      expect(await runModels(['--model', 'zen-decision']), 2);
      expect(err.toString(), contains('decision model'));
      expect(err.toString(), contains('not a chat model'));
      expect(err.toString(), isNot(contains('not in the cached catalog')));

      err.clear();
      expect(await runModels(['--model', 'embed-1']), 2);
      expect(err.toString(), contains('embedding model'));
      expect(err.toString(), contains('not a chat model'));
      expect(err.toString(), isNot(contains('not in the cached catalog')));
    });

    test('--model compares normalized ids on both sides', () async {
      final db = AgentStateDatabase.atPath(getSanadStateHome());
      try {
        final repo = ProviderInstanceRepository(db);
        repo.upsertModelCache(
          instanceId: openCode.id,
          cacheKey: 'models',
          models: const [
            {'value': 'opencode-go/chat-one'},
            {'value': 'opencode-go/zen-decision', 'type': 'decision'},
          ],
          fetchedAt: DateTime.utc(2026, 10, 22),
          source: 'live',
          configRevision: 1,
          credentialRevision: 1,
        );
      } finally {
        db.dispose();
      }

      expect(await runModels(['--model', 'chat-one']), 0);
      expect(out.toString(), contains('chat-one'));

      err.clear();
      expect(await runModels(['--model', 'zen-decision']), 2);
      expect(err.toString(), contains('decision model'));
      expect(err.toString(), contains('not a chat model'));

      err.clear();
      expect(await runModels(['--model', 'opencode-go/zen-decision']), 2);
      expect(err.toString(), contains('decision model'));
    });

    test('--model matches case-insensitively after normalization on both sides', () async {
      final db = AgentStateDatabase.atPath(getSanadStateHome());
      try {
        final repo = ProviderInstanceRepository(db);
        repo.upsertModelCache(
          instanceId: openCode.id,
          cacheKey: 'models',
          models: const [
            {'value': 'gpt-4o'},
            {'value': 'opencode-go/zen-decision', 'type': 'decision'},
          ],
          fetchedAt: DateTime.utc(2026, 10, 22),
          source: 'live',
          configRevision: 1,
          credentialRevision: 1,
        );
      } finally {
        db.dispose();
      }

      expect(await runModels(['--model', 'GPT-4O']), 0);
      expect(out.toString(), contains('gpt-4o'));

      err.clear();
      expect(await runModels(['--model', 'ZEN-DECISION']), 2);
      expect(err.toString(), contains('decision model'));
      expect(err.toString(), contains('not a chat model'));
    });

    test('a catalog with only non-chat entries says no chat choices', () async {
      final db = AgentStateDatabase.atPath(getSanadStateHome());
      try {
        final repo = ProviderInstanceRepository(db);
        repo.upsertModelCache(
          instanceId: openCode.id,
          cacheKey: 'models',
          models: const [
            {'value': 'zen-decision', 'type': 'decision'},
            {'value': 'embed-1', 'type': 'embedding'},
          ],
          fetchedAt: DateTime.utc(2026, 10, 22),
          source: 'live',
          configRevision: 1,
          credentialRevision: 1,
        );
      } finally {
        db.dispose();
      }

      expect(await runModels(['--provider', 'opencode-go']), 0);
      expect(out.toString(), contains('no chat choices'));
      expect(out.toString(), isNot(contains('none cached')));
    });

    test('a saved decision default stays reported and is never offered as a chat choice', () async {
      final db = AgentStateDatabase.atPath(getSanadStateHome());
      try {
        final repo = ProviderInstanceRepository(db);
        repo.createInstance(
          _instance(
            id: 'saved-decision-instance',
            templateId: 'opencode-go',
            displayName: 'Saved Decision',
            defaultModel: 'zen-decision',
          ),
        );
        repo.upsertModelCache(
          instanceId: 'saved-decision-instance',
          cacheKey: 'models',
          models: const [
            {'value': 'zen-decision', 'type': 'decision'},
            {'value': 'chat-one'},
          ],
          fetchedAt: DateTime.utc(2026, 10, 22),
          source: 'live',
          configRevision: 1,
          credentialRevision: 1,
        );
      } finally {
        db.dispose();
      }

      expect(
        await runModels(['--provider', 'saved-decision-instance', '--json']),
        0,
      );
      final decoded = jsonDecode(out.toString()) as Map<String, dynamic>;
      final provider = (decoded['providers'] as List).single as Map;
      expect(provider['default_model'], 'zen-decision');
      final ids = (provider['models'] as List)
          .map((m) => (m as Map)['value'])
          .toList();
      expect(ids, ['chat-one']);
    });
  });

  group('sanad models chat list', () {
    test('decision and embedding entries never appear in the chat list', () async {
      final db = AgentStateDatabase.atPath(getSanadStateHome());
      try {
        final repo = ProviderInstanceRepository(db);
        repo.upsertModelCache(
          instanceId: openCode.id,
          cacheKey: 'models',
          models: [
            {'value': 'deepseek-v4.1-flash', 'label': 'Chat model'},
            {'value': 'kimi-k3', 'label': 'Decision model', 'type': 'decision'},
            {'value': 'embed-1', 'label': 'Embedding model', 'type': 'embedding'},
            {'value': 'plain-model', 'label': 'No type stays chat'},
          ],
          fetchedAt: DateTime.utc(2026, 10, 22),
          source: 'live',
          configRevision: 1,
          credentialRevision: 1,
        );
      } finally {
        db.dispose();
      }

      expect(await runModels(['--provider', 'opencode-go', '--json']), 0);
      final decoded = jsonDecode(out.toString()) as Map<String, dynamic>;
      final ids = ((decoded['providers'] as List<dynamic>).single['models']
              as List<dynamic>)
          .map((m) => (m as Map<String, dynamic>)['value'])
          .toList();
      expect(ids, ['deepseek-v4.1-flash', 'plain-model']);
    });
  });
}
