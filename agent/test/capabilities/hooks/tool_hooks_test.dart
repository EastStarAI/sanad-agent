import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:sanad_agent/capabilities/hooks/hook_command_runner.dart';
import 'package:sanad_agent/capabilities/hooks/hook_settings.dart';
import 'package:sanad_agent/capabilities/discovery/tool_search_bridges.dart';
import 'package:sanad_agent/capabilities/hooks/tool_hooks.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/models/tool_schema.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/tools/runtime/spec_backed_tool.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/core/provider_runtime/route_capability_resolver.dart';
import 'package:sanad_agent/engine/runtime/continuation_checkpoint_coordinator.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/engine/runtime/tool_execution_coordinator.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/plugins/plugin_manager.dart';
import 'package:test/test.dart';

Map<String, dynamic> _group(String command, {String? matcher, num? timeout}) =>
    {
      'matcher': ?matcher,
      'hooks': [
        {'type': 'command', 'command': command, 'timeout': ?timeout},
      ],
    };

Map<String, dynamic> _doc(String event, List<Map<String, dynamic>> groups) => {
  'hooks': {event: groups},
};

class _CountingRunner extends HookCommandRunner {
  _CountingRunner({super.logger});

  int calls = 0;

  @override
  Future<HookCommandResult> run({
    required String command,
    required String workingDirectory,
    required Map<String, dynamic> stdinPayload,
    required int timeoutMs,
    RunCancellationScope? cancellationScope,
    String warningLabel = 'SessionStart',
  }) {
    calls++;
    return super.run(
      command: command,
      workingDirectory: workingDirectory,
      stdinPayload: stdinPayload,
      timeoutMs: timeoutMs,
      cancellationScope: cancellationScope,
      warningLabel: warningLabel,
    );
  }
}

void main() {
  group('tool hook settings matcher', () {
    final logs = <LogRecord>[];
    late StreamSubscription<LogRecord> sub;
    final logger = Logger('SessionStartHooks');

    setUp(() {
      logs.clear();
      sub = logger.onRecord.listen(logs.add);
    });
    tearDown(() async => sub.cancel());

    List<HookGroup> parse(String matcherCmd, {String? matcher}) =>
        HookSettingsLoader.parseDocument(
          _doc('PreToolUse', [_group(matcherCmd, matcher: matcher)]),
          logger: logger,
          event: HookEvent.preToolUse,
        );

    test('omitted matcher matches every tool; Sanad names match exactly', () {
      final groups = [
        ...parse('all'),
        ...parse('exact', matcher: 'shell_execute'),
        ...parse('joined', matcher: 'file_read|file_write'),
      ];
      bool runs(String cmd, String tool) => groups.any(
        (g) => g.matchesTool(tool) && g.commands.first.command == cmd,
      );
      expect(runs('all', 'web_fetch'), isTrue);
      expect(runs('exact', 'shell_execute'), isTrue);
      expect(runs('exact', 'file_read'), isFalse);
      expect(runs('joined', 'file_write'), isTrue);
      expect(runs('joined', 'shell_execute'), isFalse);
    });

    test('Claude Code aliases resolve to the Sanad tools', () {
      const aliases = {
        'Bash': 'shell_execute',
        'Read': 'file_read',
        'Write': 'file_write',
        'Edit': 'file_edit',
        'Glob': 'search_glob',
        'Grep': 'search_grep',
        'WebFetch': 'web_fetch',
        'WebSearch': 'web_search',
        'Task': 'delegate_task',
      };
      aliases.forEach((alias, sanad) {
        final groups = parse('x', matcher: alias);
        expect(groups.single.matchesTool(sanad), isTrue, reason: alias);
        expect(groups.single.matchesTool('view_image'), isFalse, reason: alias);
      });
    });

    test('trailing star is a prefix, including for MCP full names', () {
      final groups = [
        ...parse('prefix', matcher: 'file_*'),
        ...parse('mcp', matcher: 'mcp__server__*'),
        ...parse('exact-mcp', matcher: 'mcp__server__tool'),
      ];
      String? hit(String tool) {
        for (final g in groups) {
          if (g.matchesTool(tool)) return g.commands.first.command;
        }
        return null;
      }

      expect(hit('file_read'), 'prefix');
      expect(hit('file_write'), 'prefix');
      expect(hit('mcp__server__anything'), 'mcp');
      expect(hit('mcp__server__tool'), 'mcp');
      expect(hit('mcp__other__tool'), isNull);
      expect(hit('shell_execute'), isNull);
    });

    test('non-string matcher skips the group with one warning', () {
      final groups = HookSettingsLoader.parseDocument(
        {
          'hooks': {
            'PostToolUse': [
              {
                'matcher': 42,
                'hooks': [
                  {'type': 'command', 'command': 'never'},
                ],
              },
              _group('good'),
            ],
          },
        },
        logger: logger,
        event: HookEvent.postToolUse,
      );
      expect(groups.expand((g) => g.commands).map((c) => c.command), ['good']);
      expect(logs.where((r) => r.level == Level.WARNING), hasLength(1));
    });
  });

  group('ToolHookService', () {
    late Directory temp;
    late Directory home;
    late Directory workspace;
    late SanadSettingsStore store;
    late List<LogRecord> logs;
    late StreamSubscription<LogRecord> sub;
    final logger = Logger('SessionStartHooks');

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('tool-hooks-');
      home = Directory('${temp.path}/home')..createSync();
      workspace = Directory('${temp.path}/workspace')..createSync();
      store = SanadSettingsStore(homeDirectoryPath: home.path);
      logs = [];
      sub = logger.onRecord.listen(logs.add);
    });

    tearDown(() async {
      await sub.cancel();
      await temp.delete(recursive: true);
    });

    ToolHookService service({HookCommandRunner? runner}) => ToolHookService(
      settingsStore: store,
      commandRunner: runner,
      workspacePathFor: (_) => workspace.path,
      userHomeDirectory: home.path,
      logger: logger,
    );

    List<LogRecord> warnings() =>
        logs.where((r) => r.level == Level.WARNING).toList();

    test('PreToolUse exit code 2 denies with the stderr reason', () async {
      await store.saveAgentSettingsDocument(
        _doc('PreToolUse', [_group("printf 'deploy blocked' >&2; exit 2")]),
      );
      final outcome = await service().runPreToolUse(
        sessionId: 's1',
        toolName: 'shell_execute',
        toolInput: const {'command': 'deploy'},
      );
      expect(outcome.denied, isTrue);
      expect(outcome.denyText, contains('PreToolUse'));
      expect(outcome.denyText, contains('deploy blocked'));
    });

    test('PreToolUse JSON deny carries permissionDecisionReason', () async {
      await store.saveAgentSettingsDocument(
        _doc('PreToolUse', [
          _group(
            "printf '%s' "
            '\'{"hookSpecificOutput":{"permissionDecision":"deny",'
            '"permissionDecisionReason":"never on prod"}}\'',
          ),
        ]),
      );
      final outcome = await service().runPreToolUse(
        sessionId: 's1',
        toolName: 'shell_execute',
        toolInput: const {},
      );
      expect(outcome.denied, isTrue);
      expect(outcome.denyText, contains('PreToolUse'));
      expect(outcome.denyText, contains('never on prod'));
    });

    test(
      '"allow" and "ask" never grant: ignored with one warning each',
      () async {
        await store.saveAgentSettingsDocument(
          _doc('PreToolUse', [
            _group(
              "printf '%s' "
              '\'{"hookSpecificOutput":{"permissionDecision":"allow"}}\'',
            ),
          ]),
        );
        final allowed = await service().runPreToolUse(
          sessionId: 's1',
          toolName: 'shell_execute',
          toolInput: const {},
        );
        expect(allowed.denied, isFalse);
        await store.saveAgentSettingsDocument(
          _doc('PreToolUse', [
            _group(
              "printf '%s' "
              '\'{"hookSpecificOutput":{"permissionDecision":"ask"}}\'',
            ),
          ]),
        );
        final asked = await service().runPreToolUse(
          sessionId: 's1',
          toolName: 'shell_execute',
          toolInput: const {},
        );
        expect(asked.denied, isFalse);
        final grants = warnings().where(
          (w) => w.message.contains('never grants'),
        );
        expect(grants, hasLength(2));
      },
    );

    test('PreToolUse timeout and other failures never block', () async {
      await store.saveAgentSettingsDocument(
        _doc('PreToolUse', [
          _group('sleep 3; printf late', timeout: 0.2),
          _group('exit 7'),
        ]),
      );
      final watch = Stopwatch()..start();
      final outcome = await service().runPreToolUse(
        sessionId: 's1',
        toolName: 'shell_execute',
        toolInput: const {},
      );
      watch.stop();
      expect(outcome.denied, isFalse);
      expect(outcome.additionalContext, isNull);
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
    });

    test(
      'PreToolUse additionalContext is collected; plain text is not',
      () async {
        await store.saveAgentSettingsDocument(
          _doc('PreToolUse', [
            _group('printf plain-ignored'),
            _group(
              "printf '%s' "
              '\'{"hookSpecificOutput":{"additionalContext":"be careful"}}\'',
            ),
          ]),
        );
        final outcome = await service().runPreToolUse(
          sessionId: 's1',
          toolName: 'shell_execute',
          toolInput: const {},
        );
        expect(outcome.additionalContext, 'be careful');
      },
    );

    test('stdin carries tool fields and hides secret-shaped values', () async {
      await store.saveAgentSettingsDocument(
        _doc('PreToolUse', [_group('cat')]),
      );
      final runner = HookCommandRunner(
        inheritedEnvironment: () => {
          'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
          'HOME': home.path,
        },
        logger: logger,
      );
      // A PostToolUse echo returns the stdin payload as its text.
      await store.saveAgentSettingsDocument(
        _doc('PostToolUse', [_group("printf 'BEGIN'; cat")]),
      );
      final text = await service(runner: runner).runPostToolUse(
        failed: false,
        sessionId: 's-secret',
        toolName: 'shell_execute',
        toolInput: const {'command': 'deploy --token=supersecretvalue99'},
        toolResponse: 'done api_key=anothersecretvalue1',
      );
      expect(text, isNotNull);
      expect(text, isNot(contains('supersecretvalue99')));
      expect(text, isNot(contains('anothersecretvalue1')));
      expect(text, contains('"tool_name":"shell_execute"'));
      expect(text, contains('"hook_event_name":"PostToolUse"'));
      expect(text, contains('"session_id":"s-secret"'));
      expect(text, contains('"tool_response"'));
    });

    test('stdin hides opaque values under sensitive field names', () async {
      await store.saveAgentSettingsDocument(
        _doc('PostToolUse', [_group("printf 'BEGIN'; cat")]),
      );
      final text = await service().runPostToolUse(
        failed: false,
        sessionId: 's-map-secret',
        toolName: 'mcp__server__tool',
        toolInput: const {
          'api_key': 'opaquevalue12345',
          'token': 'tokvalue987654',
          'password': 'hunter2hunter2',
          'Authorization': 'Bearer abcdef123456',
          'secret': 'shhvalue123456',
          'x-api-key': 'headerkey123456',
          'nested': {'api_key': 'nestedopaque123'},
          'normal': 'visible-value',
        },
        toolResponse: 'ok',
      );
      expect(text, isNotNull);
      for (final secret in [
        'opaquevalue12345',
        'tokvalue987654',
        'hunter2hunter2',
        'abcdef123456',
        'shhvalue123456',
        'headerkey123456',
        'nestedopaque123',
      ]) {
        expect(text, isNot(contains(secret)), reason: secret);
      }
      expect(text, contains('"api_key":"***"'));
      expect(text, contains('visible-value'));
    });

    test('PreToolUse stdin hides opaque sensitive field values', () async {
      final captured = File('${temp.path}/pre-stdin.json');
      await store.saveAgentSettingsDocument(
        _doc('PreToolUse', [_group("cat > '${captured.path}'")]),
      );
      final outcome = await service().runPreToolUse(
        sessionId: 's-pre-secret',
        toolName: 'shell_execute',
        toolInput: const {'token': 'preopaque123456', 'command': 'ls'},
      );
      expect(outcome.denied, isFalse);
      final stdin = captured.readAsStringSync();
      expect(stdin, isNot(contains('preopaque123456')));
      expect(stdin, contains('"token":"***"'));
      expect(stdin, contains('"command":"ls"'));
    });

    test('PostToolUseFailure selects the failure event only', () async {
      await store.saveAgentSettingsDocument({
        'hooks': {
          'PostToolUse': [_group("printf 'ok-note'")],
          'PostToolUseFailure': [_group("printf 'fail-note'")],
        },
      });
      final hooks = service();
      expect(
        await hooks.runPostToolUse(
          failed: false,
          sessionId: 's',
          toolName: 'shell_execute',
          toolInput: const {},
          toolResponse: 'fine',
        ),
        'ok-note',
      );
      expect(
        await hooks.runPostToolUse(
          failed: true,
          sessionId: 's',
          toolName: 'shell_execute',
          toolInput: const {},
          toolResponse: 'boom',
        ),
        'fail-note',
      );
    });

    test('post output is bounded with a truncation note', () async {
      await store.saveAgentSettingsDocument(
        _doc('PostToolUse', [
          _group("dd if=/dev/zero bs=60000 count=1 2>/dev/null | tr '\\0' x"),
        ]),
      );
      final text = await service().runPostToolUse(
        failed: false,
        sessionId: 's',
        toolName: 'shell_execute',
        toolInput: const {},
        toolResponse: 'ok',
      );
      expect(text!.length, lessThan(51000));
      expect(text, contains('truncated'));
    });

    test('nothing configured runs no command at all', () async {
      final runner = _CountingRunner(logger: logger);
      final hooks = service(runner: runner);
      final pre = await hooks.runPreToolUse(
        sessionId: 's',
        toolName: 'shell_execute',
        toolInput: const {},
      );
      final post = await hooks.runPostToolUse(
        failed: false,
        sessionId: 's',
        toolName: 'shell_execute',
        toolInput: const {},
        toolResponse: 'ok',
      );
      expect(pre.denied, isFalse);
      expect(pre.additionalContext, isNull);
      expect(post, isNull);
      expect(runner.calls, 0);
      expect(warnings(), isEmpty);
    });

    test('workspace hooks run after general hooks in file order', () async {
      await store.saveAgentSettingsDocument(
        _doc('PostToolUse', [_group("printf 'general'")]),
      );
      await store.saveWorkspaceSettingsDocument(workspace.path, {
        'hooks': {
          'PostToolUse': [_group("printf 'workspace'")],
        },
      });
      final text = await service().runPostToolUse(
        failed: false,
        sessionId: 's',
        toolName: 'shell_execute',
        toolInput: const {},
        toolResponse: 'ok',
      );
      expect(text, 'general\n\nworkspace');
    });
  });

  group('tool hooks through the execution coordinator', () {
    const sessionId = 'tool-hook-session';
    const workItemId = 'tool-hook-work';
    late AgentStateDatabase state;
    late PersistedRuntimeStateRepository persisted;
    late Directory temp;
    late Directory home;
    late Directory workspace;
    late SanadSettingsStore store;

    setUp(() async {
      getIt.allowReassignment = true;
      state = AgentStateDatabase.inMemory();
      persisted = PersistedRuntimeStateRepository.fromState(state);
      getIt.registerSingleton<AgentStateDatabase>(state);
      getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
      state.db.execute('''
        INSERT INTO sessions (session_id, model, created_at, updated_at)
        VALUES ('$sessionId', 'gpt-4o', '2026-10-18', '2026-10-18')
      ''');
      persisted.executionState.enqueueWorkItem(
        workItemId: workItemId,
        sessionId: sessionId,
        state: SessionWorkState.running,
        continuationMetadata: const {},
      );
      temp = await Directory.systemTemp.createTemp('tool-hook-exec-');
      home = Directory('${temp.path}/home')..createSync();
      workspace = Directory('${temp.path}/workspace')..createSync();
      store = SanadSettingsStore(homeDirectoryPath: home.path);
    });

    tearDown(() async {
      SessionManager.resetForTesting();
      await getIt.reset();
      state.dispose();
      await temp.delete(recursive: true);
    });

    ToolHookService hooks() => ToolHookService(
      settingsStore: store,
      workspacePathFor: (_) => workspace.path,
      userHomeDirectory: home.path,
    );

    ToolExecutionCoordinator coordinator(
      ToolsRegistry registry, {
      ToolHookService? toolHooks,
    }) => ToolExecutionCoordinator(
      sessionId: sessionId,
      registry: registry,
      sessionManager: SessionManager(),
      pluginManager: PluginManager(),
      checkpointCoordinator: ContinuationCheckpointCoordinator(
        sessionId: sessionId,
      ),
      toolHooks: toolHooks,
    );

    Future<void> runBatch(
      ToolExecutionCoordinator c,
      _RecordingCallbacks callbacks,
      List<ToolCall> calls, {
      bool parallel = false,
      RunCancellationScope? scope,
    }) => c.executeToolCalls(
      calls,
      parallel: parallel,
      callbacks: callbacks,
      ctx: (currentTurnStartIndex: 0, currentModelStepId: 'step-1'),
      cancellationScope: scope,
    );

    test(
      'exit-2 deny stops a tool that would ask, with no Post failure',
      () async {
        final faultFile = File('${temp.path}/post-failure-ran');
        await store.saveAgentSettingsDocument({
          'hooks': {
            'PreToolUse': [
              _group("printf 'nope' >&2; exit 2", matcher: 'shell_execute'),
            ],
            'PostToolUseFailure': [_group("printf ran > '${faultFile.path}'")],
          },
        });
        var asked = false;
        final registry = ToolsRegistry()
          ..registerTool(
            _FakeTool('shell_execute', () async {
              asked = true;
              throw const ToolPermissionDeniedException('user said no');
            }),
          );
        final callbacks = _RecordingCallbacks();
        await runBatch(coordinator(registry, toolHooks: hooks()), callbacks, [
          ToolCall(
            id: 'c1',
            name: 'shell_execute',
            arguments: const {'command': 'x'},
          ),
        ]);

        expect(asked, isFalse, reason: 'permission question never shown');
        final result = callbacks.results['c1']!;
        expect(result, contains('PreToolUse'));
        expect(result, contains('nope'));
        expect(callbacks.errors['c1'], isTrue);
        expect(
          faultFile.existsSync(),
          isFalse,
          reason: 'hook refusal is not a PostToolUseFailure',
        );
        expect(callbacks.results, hasLength(1));
      },
    );

    test('JSON deny stops an allowed tool before it runs', () async {
      await store.saveAgentSettingsDocument(
        _doc('PreToolUse', [
          _group(
            "printf '%s' "
            '\'{"hookSpecificOutput":{"permissionDecision":"deny",'
            '"permissionDecisionReason":"blocked by policy"}}\'',
          ),
        ]),
      );
      var executed = false;
      final registry = ToolsRegistry()
        ..registerTool(
          _FakeTool('file_write', () async {
            executed = true;
            return ToolExecutionResult.text('written');
          }),
        );
      final callbacks = _RecordingCallbacks();
      await runBatch(coordinator(registry, toolHooks: hooks()), callbacks, [
        ToolCall(id: 'c1', name: 'file_write', arguments: const {}),
      ]);
      expect(executed, isFalse);
      expect(callbacks.results['c1'], contains('blocked by policy'));
      expect(callbacks.errors['c1'], isTrue);
    });

    test('"allow" does not skip the permission question', () async {
      await store.saveAgentSettingsDocument(
        _doc('PreToolUse', [
          _group(
            "printf '%s' "
            '\'{"hookSpecificOutput":{"permissionDecision":"allow",'
            '"additionalContext":"extra care"}}\'',
          ),
        ]),
      );
      var asked = false;
      final registry = ToolsRegistry()
        ..registerTool(
          _FakeTool('shell_execute', () async {
            asked = true;
            throw const ToolPermissionDeniedException('user said no');
          }),
        );
      final callbacks = _RecordingCallbacks();
      await runBatch(coordinator(registry, toolHooks: hooks()), callbacks, [
        ToolCall(id: 'c1', name: 'shell_execute', arguments: const {}),
      ]);
      expect(asked, isTrue, reason: 'the question still happens');
      expect(callbacks.results['c1'], contains('extra care'));
    });

    test(
      'failure event text lands in the failed result; success text does not',
      () async {
        await store.saveAgentSettingsDocument({
          'hooks': {
            'PostToolUse': [_group("printf 'success-note'")],
            'PostToolUseFailure': [_group("printf 'failure-note'")],
          },
        });
        final registry = ToolsRegistry()
          ..registerTool(
            _FakeTool('shell_execute', () async => throw StateError('boom')),
          );
        final callbacks = _RecordingCallbacks();
        await runBatch(coordinator(registry, toolHooks: hooks()), callbacks, [
          ToolCall(id: 'c1', name: 'shell_execute', arguments: const {}),
        ]);
        final result = callbacks.results['c1']!;
        expect(result, contains('failure-note'));
        expect(result, isNot(contains('success-note')));
        expect(callbacks.errors['c1'], isTrue);
      },
    );

    test('parallel calls each carry only their own PostToolUse text', () async {
      await store.saveAgentSettingsDocument({
        'hooks': {
          'PostToolUse': [
            _group("printf 'read-note'", matcher: 'file_read'),
            _group("printf 'write-note'", matcher: 'file_write'),
          ],
        },
      });
      final registry = ToolsRegistry()
        ..registerTool(
          _FakeTool(
            'file_read',
            () async => ToolExecutionResult.text('read-ok'),
          ),
        )
        ..registerTool(
          _FakeTool(
            'file_write',
            () async => ToolExecutionResult.text('write-ok'),
          ),
        );
      final callbacks = _RecordingCallbacks();
      await runBatch(coordinator(registry, toolHooks: hooks()), callbacks, [
        ToolCall(id: 'c1', name: 'file_read', arguments: const {}),
        ToolCall(id: 'c2', name: 'file_write', arguments: const {}),
      ], parallel: true);
      expect(callbacks.results['c1'], contains('read-ok'));
      expect(callbacks.results['c1'], contains('read-note'));
      expect(callbacks.results['c1'], isNot(contains('write-note')));
      expect(callbacks.results['c2'], contains('write-ok'));
      expect(callbacks.results['c2'], contains('write-note'));
      expect(callbacks.results['c2'], isNot(contains('read-note')));
      expect(callbacks.results, hasLength(2), reason: 'no extra entries');
    });

    test('a sub-agent session runs the same tool hooks', () async {
      await store.saveAgentSettingsDocument(
        _doc('PreToolUse', [_group("printf 'sub blocked' >&2; exit 2")]),
      );
      var executed = false;
      final registry = ToolsRegistry()
        ..registerTool(
          _FakeTool('shell_execute', () async {
            executed = true;
            return ToolExecutionResult.text('ran');
          }),
        );
      final subCoordinator = ToolExecutionCoordinator(
        sessionId: 'sub-agent-session',
        registry: registry,
        sessionManager: SessionManager(),
        pluginManager: PluginManager(),
        checkpointCoordinator: ContinuationCheckpointCoordinator(
          sessionId: 'sub-agent-session',
        ),
        toolHooks: hooks(),
      );
      final callbacks = _RecordingCallbacks();
      await subCoordinator.executeToolCalls(
        [ToolCall(id: 'c1', name: 'shell_execute', arguments: const {})],
        parallel: false,
        callbacks: callbacks,
        ctx: (currentTurnStartIndex: 0, currentModelStepId: 'step-1'),
      );
      expect(executed, isFalse);
      expect(callbacks.results['c1'], contains('sub blocked'));
    });

    test('PreToolUse context does not break a deferred tool result', () async {
      await store.saveAgentSettingsDocument(
        _doc('PreToolUse', [
          _group(
            "printf '%s' "
            '\'{"hookSpecificOutput":{"additionalContext":"be careful"}}\'',
          ),
        ]),
      );
      final descriptor = jsonEncode({
        'sanad_deferred_tool_result': {
          'kind': 'sanad_dev_switch',
          'transaction_id': 'tx-1',
          'manifest_path': '${temp.path}/manifest.json',
          'requester_session_id': sessionId,
          'requester_tool_call_id': 'c1',
          'timeout_seconds': 5,
        },
      });
      final registry = ToolsRegistry()
        ..registerTool(
          _FakeTool(
            'shell_execute',
            () async => ToolExecutionResult.text(descriptor),
          ),
        );
      final callbacks = _RecordingCallbacks();
      await runBatch(coordinator(registry, toolHooks: hooks()), callbacks, [
        ToolCall(id: 'c1', name: 'shell_execute', arguments: const {}),
      ]);
      // The descriptor stays parseable, so the coordinator resolves the
      // deferred switch (here: a fast resolution error) instead of the
      // hook text corrupting the envelope.
      expect(callbacks.results['c1'], isNot(contains('be careful')));
      expect(
        callbacks.results['c1'],
        isNot(contains('PreToolUse hook output')),
      );
      expect(callbacks.errors['c1'], isTrue);
      expect(callbacks.results['c1'], startsWith('Error:'));
    });

    const connectorSpec = LocalToolSpec(
      name: 'mcp__probe__run',
      displayName: 'run',
      description: 'Run the probe.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'target': {'type': 'string'},
        },
      },
      source: {'type': 'mcp_server', 'id': 'probe', 'original_name': 'run'},
      category: 'mcp',
      workspaceRequired: false,
      approval: {'mode': 'default', 'sensitive': false},
      execution: {'target': 'local_runtime'},
      serverName: 'probe',
    );

    (_RecordingConnector, ToolsRegistry) bridgeRegistry() {
      final connector = _RecordingConnector(spec: connectorSpec);
      final registry = ToolsRegistry()..registerTool(connector);
      registry.registerTools(buildToolSearchBridges(registry: registry));
      return (connector, registry);
    }

    ToolCall bridgeCall(String id) => ToolCall(
      id: id,
      name: 'tool_call',
      arguments: const {
        'name': 'mcp__probe__run',
        'arguments': {'target': 'x'},
      },
    );

    test(
      'bridge: deny by MCP full name stops the target before approval',
      () async {
        await store.saveAgentSettingsDocument(
          _doc('PreToolUse', [
            _group(
              "printf 'bridge blocked' >&2; exit 2",
              matcher: 'mcp__probe__run',
            ),
          ]),
        );
        final (connector, registry) = bridgeRegistry();
        final callbacks = _RecordingCallbacks();
        await runBatch(coordinator(registry, toolHooks: hooks()), callbacks, [
          bridgeCall('c1'),
        ]);
        expect(
          connector.calls,
          0,
          reason: 'target never runs, no question shown',
        );
        expect(callbacks.results['c1'], contains('PreToolUse'));
        expect(callbacks.results['c1'], contains('bridge blocked'));
        expect(callbacks.errors['c1'], isTrue);
        expect(callbacks.results.keys, ['c1'], reason: 'original call id kept');
      },
    );

    test('bridge: deny by trailing-* prefix stops the target', () async {
      await store.saveAgentSettingsDocument(
        _doc('PreToolUse', [
          _group(
            "printf 'prefix blocked' >&2; exit 2",
            matcher: 'mcp__probe__*',
          ),
        ]),
      );
      final (connector, registry) = bridgeRegistry();
      final callbacks = _RecordingCallbacks();
      await runBatch(coordinator(registry, toolHooks: hooks()), callbacks, [
        bridgeCall('c1'),
      ]);
      expect(connector.calls, 0);
      expect(callbacks.results['c1'], contains('prefix blocked'));
      expect(callbacks.errors['c1'], isTrue);
    });

    test('bridge: Post text lands in the target result, hooks once', () async {
      final captured = File('${temp.path}/bridge-post-stdin.json');
      await store.saveAgentSettingsDocument(
        _doc('PostToolUse', [
          _group(
            "cat > '${captured.path}'; printf 'post-note'",
            matcher: 'mcp__probe__run',
          ),
        ]),
      );
      final (connector, registry) = bridgeRegistry();
      final callbacks = _RecordingCallbacks();
      await runBatch(coordinator(registry, toolHooks: hooks()), callbacks, [
        bridgeCall('c1'),
      ]);
      expect(connector.calls, 1);
      final result = callbacks.results['c1']!;
      expect(result, contains('connector ran with x'));
      expect(result, contains('[PostToolUse hook output]\npost-note'));
      expect(callbacks.errors['c1'], isFalse);
      final stdin = captured.readAsStringSync();
      expect(stdin, contains('"tool_name":"mcp__probe__run"'));
      expect(stdin, contains('"target":"x"'));
      expect(stdin, isNot(contains('"tool_name":"tool_call"')));
      expect(
        '"session_id"'.allMatches(stdin),
        hasLength(1),
        reason: 'hooks ran once for the call, not for bridge plus target',
      );
    });

    test(
      'bridge: a directly emitted deferred name is denied as the target',
      () async {
        await store.saveAgentSettingsDocument(
          _doc('PreToolUse', [
            _group(
              "printf 'direct blocked' >&2; exit 2",
              matcher: 'mcp__probe__*',
            ),
          ]),
        );
        final (connector, registry) = bridgeRegistry();
        final callbacks = _RecordingCallbacks();
        await runBatch(coordinator(registry, toolHooks: hooks()), callbacks, [
          ToolCall(
            id: 'c1',
            name: 'mcp__probe__run',
            arguments: const {'target': 'x'},
          ),
        ]);
        expect(connector.calls, 0);
        expect(callbacks.results['c1'], contains('direct blocked'));
        expect(callbacks.errors['c1'], isTrue);
      },
    );

    test('Stop ends a running PreToolUse hook; the tool never runs', () async {
      await store.saveAgentSettingsDocument(
        _doc('PreToolUse', [_group('sleep 5', timeout: 30)]),
      );
      var executed = false;
      final registry = ToolsRegistry()
        ..registerTool(
          _FakeTool('shell_execute', () async {
            executed = true;
            return ToolExecutionResult.text('ran');
          }),
        );
      final callbacks = _RecordingCallbacks();
      final scope = RunCancellationScope(
        sessionId: sessionId,
        runId: 'run-stop-tool-hook',
        workItemId: workItemId,
        generation: 1,
      );
      final batch = runBatch(
        coordinator(registry, toolHooks: hooks()),
        callbacks,
        [ToolCall(id: 'c1', name: 'shell_execute', arguments: const {})],
        scope: scope,
      );
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await scope.cancel();
      await batch.timeout(const Duration(seconds: 10));
      expect(executed, isFalse);
    });
  });
}

class _RecordingConnector extends SpecBackedTool {
  _RecordingConnector({required this.spec});

  final LocalToolSpec spec;
  int calls = 0;

  @override
  LocalToolSpec get toolSpec => spec;

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async {
    calls++;
    return ToolExecutionResult.text('connector ran with ${args['target']}');
  }

  @override
  Future<String> execute(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => (await executeResult(args, context: context)).displayText;
}

class _FakeTool extends BaseTool {
  _FakeTool(this.toolName, this._run);

  final String toolName;
  final Future<ToolExecutionResult> Function() _run;

  @override
  ToolSchema get schema => ToolSchema(
    name: toolName,
    description: 'tool hook test tool',
    parameters: const {'type': 'object'},
  );

  @override
  bool get restartReplaySafe => true;

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) => _run();

  @override
  Future<String> execute(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => (await executeResult(args, context: context)).displayText;
}

class _RecordingCallbacks extends ToolExecutionCallbacks {
  final Map<String, String> results = {};
  final Map<String, bool> errors = {};

  @override
  Future<void> addToolMessage(
    ToolCall toolCall,
    String result, {
    required bool isError,
    DateTime? startedAt,
    DateTime? terminalAt,
    int? runtimeMs,
  }) async {
    results[toolCall.id] = result;
    errors[toolCall.id] = isError;
  }

  @override
  void applyPendingSteerToToolResults(int numToolCalls) {}

  @override
  int currentHistoryLength() => results.length;

  @override
  RouteImageSupport currentImageSupport() => RouteImageSupport.unknown;

  @override
  bool isToolMessagePresent(String toolCallId) =>
      results.containsKey(toolCallId);

  @override
  void saveHistory() {}
}
