// Plan 746a: the REPL model list uses the one shared chat-choice rule.

import 'package:sanad_agent/cli/repl/slash_command_handler.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:test/test.dart';

import '../support/isolated_sanad_test_home.dart';

void main() {
  useIsolatedSanadTestHome();

  test('/model list omits decision and embedding entries', () async {
    final db = AgentStateDatabase.atPath(getSanadStateHome());
    try {
      final repo = ProviderInstanceRepository(db);
      repo.createInstance(
        ProviderInstance(
          id: 'sl-repl',
          templateId: 'opencode-go',
          displayName: 'OpenCode Go',
          protocol: 'openai',
          authMethod: 'api_key',
          defaultModel: 'chat-one',
          status: 'ready',
          configRevision: 1,
          credentialRevision: 1,
          createdAt: DateTime.utc(2026, 10, 22),
          updatedAt: DateTime.utc(2026, 10, 22),
        ),
      );
      repo.upsertModelCache(
        instanceId: 'sl-repl',
        cacheKey: 'models',
        models: const [
          {'value': 'zen-decision', 'type': 'decision'},
          {'value': 'embed-1', 'type': 'embedding'},
          {'value': 'chat-one', 'model_metadata': {'type': 'chat'}},
        ],
        fetchedAt: DateTime.utc(2026, 10, 22),
        source: 'live',
        configRevision: 1,
        credentialRevision: 1,
      );
    } finally {
      db.dispose();
    }

    final out = StringBuffer();
    final err = StringBuffer();
    final handler = CliSlashCommandHandler.create(
      sessionId: 'sess-models',
      currentModel: 'chat-one',
      stdoutSink: out,
      stderrSink: err,
      enableAnsi: false,
      allowModelFallback: false,
    );
    await handler.handle('/model list');

    final text = out.toString();
    expect(text, contains('chat-one'));
    expect(text, isNot(contains('zen-decision')));
    expect(text, isNot(contains('embed-1')));
  });

  for (final fallback in [false, true]) {
    test('/model list without an instance offers no instance-only template '
        '(allowModelFallback: $fallback)', () async {
      final db = AgentStateDatabase.atPath(getSanadStateHome());
      expect(ProviderInstanceRepository(db).findAll(), isEmpty);
      db.dispose();

      final out = StringBuffer();
      final handler = CliSlashCommandHandler.create(
        sessionId: 'sess-models',
        currentModel: 'none',
        stdoutSink: out,
        stderrSink: StringBuffer(),
        enableAnsi: false,
        allowModelFallback: fallback,
      );
      await handler.handle('/model list');

      expect(out.toString(), contains('OpenCode Go'));
      expect(out.toString(), isNot(contains('OpenCode Zen')));
    });
  }
}
