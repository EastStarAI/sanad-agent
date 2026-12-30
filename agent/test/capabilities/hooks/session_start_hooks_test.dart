import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:sanad_agent/capabilities/hooks/hook_command_runner.dart';
import 'package:sanad_agent/capabilities/hooks/hook_settings.dart';
import 'package:sanad_agent/capabilities/hooks/session_start_hooks.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/engine/runtime/runner_context_projector.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/session_history/session_history_projector.dart';
import 'package:test/test.dart';

Map<String, dynamic> _document(List<Map<String, dynamic>> groups) => {
  'hooks': {'SessionStart': groups},
};

Map<String, dynamic> _commandGroup(
  String command, {
  String? matcher,
  num? timeout,
}) => {
  'matcher': ?matcher,
  'hooks': [
    {
      'type': 'command',
      'command': command,
      'timeout': ?timeout,
    },
  ],
};

void main() {
  group('SessionStart hook settings', () {
    late List<LogRecord> logs;
    late StreamSubscription<LogRecord> subscription;
    final logger = Logger('SessionStartHooks');

    setUp(() {
      logs = [];
      subscription = logger.onRecord.listen(logs.add);
    });

    tearDown(() async {
      await subscription.cancel();
    });

    test('parses matchers for all, startup, resume, and compact', () {
      final groups = SessionStartHookLoader.parseDocument(
        _document([
          _commandGroup('all-no-matcher'),
          _commandGroup('all-empty', matcher: ''),
          _commandGroup('all-star', matcher: '*'),
          _commandGroup('startup', matcher: 'startup'),
          _commandGroup('resume', matcher: 'resume'),
          _commandGroup('startup-or-compact', matcher: 'startup|compact'),
          _commandGroup('compact', matcher: 'compact', timeout: 5),
        ]),
        logger: logger,
      );

      List<String> commandsFor(HookSource source) => [
        for (final group in groups)
          if (group.matches(source))
            for (final command in group.commands) command.command,
      ];

      expect(commandsFor(HookSource.startup), [
        'all-no-matcher',
        'all-empty',
        'all-star',
        'startup',
        'startup-or-compact',
      ]);
      expect(commandsFor(HookSource.resume), [
        'all-no-matcher',
        'all-empty',
        'all-star',
        'resume',
      ]);
      expect(commandsFor(HookSource.compact), [
        'all-no-matcher',
        'all-empty',
        'all-star',
        'startup-or-compact',
        'compact',
      ]);
      final compact = groups
          .firstWhere((group) => group.commands.single.command == 'compact')
          .commands
          .single;
      expect(compact.timeoutMs, 5000);
      expect(logs.where((record) => record.level == Level.WARNING), isEmpty);
    });

    test('skips unknown events, unknown fields, and malformed entries with '
        'one warning each while valid hooks still parse', () {
      final groups = SessionStartHookLoader.parseDocument({
        'hooks': {
          'BogusEvent': [
            _commandGroup('unknown-event'),
          ],
          'SessionStart': [
            {
              'matcher': 'startup',
              'extra': true,
              'hooks': [
                {'type': 'command', 'command': 'group-extra'},
              ],
            },
            {
              'hooks': [
                {'type': 'command', 'command': 'good'},
                {'type': 'prompt', 'command': 'wrong-type'},
                {
                  'type': 'command',
                  'command': 'extra-field',
                  'unexpected': 1,
                },
                {'type': 'command', 'command': ''},
                {'type': 'command', 'command': 'zero', 'timeout': 0},
                'not-a-map',
              ],
            },
            _commandGroup('after-malformed'),
          ],
        },
      }, logger: logger);

      expect(
        groups.expand((group) => group.commands).map((c) => c.command),
        ['good', 'after-malformed'],
      );
      final warnings = logs
          .where((record) => record.level == Level.WARNING)
          .toList();
      expect(warnings, hasLength(7));
      for (final warning in warnings) {
        expect(warning.message, isNot(contains('group-extra')));
        expect(warning.message, isNot(contains('wrong-type')));
      }
    });

    test('loads general then workspace settings in file order', () async {
      final temp = await Directory.systemTemp.createTemp('hooks-settings-');
      addTearDown(() => temp.delete(recursive: true));
      final home = Directory('${temp.path}/home')..createSync();
      final workspace = Directory('${temp.path}/workspace')..createSync();
      final store = SanadSettingsStore(homeDirectoryPath: home.path);
      await store.saveAgentSettingsDocument({
        'theme': 'dark',
        'hooks': {
          'SessionStart': [
            _commandGroup('general-1'),
            _commandGroup('general-2'),
          ],
        },
      });
      await store.saveWorkspaceSettingsDocument(workspace.path, {
        'hooks': {
          'SessionStart': [
            _commandGroup('workspace-1'),
            _commandGroup('workspace-2'),
          ],
        },
      });

      final loader = SessionStartHookLoader(
        settingsStore: store,
        logger: logger,
      );
      final groups = await loader.load(workspacePath: workspace.path);
      expect(
        groups.expand((group) => group.commands).map((c) => c.command),
        ['general-1', 'general-2', 'workspace-1', 'workspace-2'],
      );
    });

    test('a malformed document at one level warns once and the other level '
        'still contributes hooks', () async {
      final temp = await Directory.systemTemp.createTemp('hooks-malformed-');
      addTearDown(() => temp.delete(recursive: true));
      final home = Directory('${temp.path}/home')..createSync();
      final workspace = Directory('${temp.path}/workspace')..createSync();
      await File('${home.path}/settings.json').writeAsString('{not json');
      final store = SanadSettingsStore(homeDirectoryPath: home.path);
      await store.saveWorkspaceSettingsDocument(
        workspace.path,
        _document([_commandGroup('workspace-ok')]),
      );

      final loader = SessionStartHookLoader(
        settingsStore: store,
        logger: logger,
      );
      final groups = await loader.load(workspacePath: workspace.path);
      expect(
        groups.expand((group) => group.commands).map((c) => c.command),
        ['workspace-ok'],
      );
      expect(
        logs.where((record) => record.level == Level.WARNING),
        hasLength(1),
      );
    });

    group('conversation hooks document', () {
      const validDocument = {
        'hooks': {
          'SessionStart': [
            {
              'hooks': [
                {'type': 'command', 'command': 'echo conversation'},
              ],
            },
          ],
          'PreToolUse': [
            {
              'hooks': [
                {'type': 'command', 'command': 'echo tool'},
                {'type': 'command', 'command': 'echo tool-2', 'timeout': 5},
              ],
            },
          ],
        },
      };

      test('validates a strict hooks-only document and counts its entries', () {
        expect(
          validateConversationHooksDocument(validDocument),
          validDocument,
        );
        expect(countConversationHookCommands(validDocument), 3);
        expect(
          validateConversationHooksDocument(const {'hooks': {}}),
          const {'hooks': {}},
        );
        expect(countConversationHookCommands(const {'hooks': {}}), 0);
      });

      test('rejects every non-strict shape', () {
        const invalid = <Object?>[
          null,
          'hooks',
          <String, dynamic>{},
          {
            'hooks': {},
            'extra': true,
          },
          {'hooks': 'nope'},
          {
            'hooks': {
              'BogusEvent': [
                {
                  'hooks': [
                    {'type': 'command', 'command': 'echo x'},
                  ],
                },
              ],
            },
          },
          {
            'hooks': {
              'SessionStart': [
                {
                  'hooks': [
                    {'type': 'prompt', 'command': 'echo x'},
                  ],
                },
              ],
            },
          },
          {
            'hooks': {
              'SessionStart': [
                {
                  'unexpected': true,
                  'hooks': [
                    {'type': 'command', 'command': 'echo x'},
                  ],
                },
              ],
            },
          },
          {
            'hooks': {
              'SessionStart': [
                {
                  'hooks': [
                    {'type': 'command', 'command': ''},
                  ],
                },
              ],
            },
          },
          {
            'hooks': {
              'SessionStart': [
                {
                  'hooks': [
                    {'type': 'command', 'command': 'echo x', 'timeout': 0},
                  ],
                },
              ],
            },
          },
          {
            'hooks': {
              'ContextThreshold': [
                {
                  'matcher': 'later',
                  'hooks': [
                    {'type': 'command', 'command': 'echo x'},
                  ],
                },
              ],
            },
          },
          {
            // An unknown SessionStart matcher token would silently never
            // match any source; strict validation refuses it.
            'hooks': {
              'SessionStart': [
                {
                  'matcher': 'bogus-source',
                  'hooks': [
                    {'type': 'command', 'command': 'echo x'},
                  ],
                },
              ],
            },
          },
        ];
        for (final document in invalid) {
          expect(
            () => validateConversationHooksDocument(document),
            throwsFormatException,
            reason: '$document',
          );
        }
      });

      test('loads general then workspace then conversation in order', () async {
        final temp = await Directory.systemTemp.createTemp('hooks-conv-');
        addTearDown(() => temp.delete(recursive: true));
        final home = Directory('${temp.path}/home')..createSync();
        final workspace = Directory('${temp.path}/workspace')..createSync();
        final store = SanadSettingsStore(homeDirectoryPath: home.path);
        await store.saveAgentSettingsDocument(
          _document([_commandGroup('general-1')]),
        );
        await store.saveWorkspaceSettingsDocument(
          workspace.path,
          _document([_commandGroup('workspace-1')]),
        );

        final loader = SessionStartHookLoader(
          settingsStore: store,
          logger: logger,
        );
        final groups = await loader.load(
          workspacePath: workspace.path,
          conversationDocument: validDocument,
        );
        expect(
          groups.expand((group) => group.commands).map((c) => c.command),
          ['general-1', 'workspace-1', 'echo conversation'],
        );
      });

      test('cached base is reused while a changed conversation applies at '
          'the next event', () async {
        final temp = await Directory.systemTemp.createTemp('hooks-cache-');
        addTearDown(() => temp.delete(recursive: true));
        final home = Directory('${temp.path}/home')..createSync();
        final workspace = Directory('${temp.path}/workspace')..createSync();
        final store = SanadSettingsStore(homeDirectoryPath: home.path);
        await store.saveAgentSettingsDocument(
          _document([_commandGroup('general-1')]),
        );

        final loader = SessionStartHookLoader(
          settingsStore: store,
          logger: logger,
        );
        List<String> commandsOf(List<HookGroup> groups) => [
          for (final group in groups)
            for (final command in group.commands) command.command,
        ];

        final first = await loader.loadCached(
          HookEvent.sessionStart,
          workspacePath: workspace.path,
          conversationDocument: validDocument,
        );
        expect(commandsOf(first), ['general-1', 'echo conversation']);

        final replaced = await loader.loadCached(
          HookEvent.sessionStart,
          workspacePath: workspace.path,
          conversationDocument: const {
            'hooks': {
              'SessionStart': [
                {
                  'hooks': [
                    {'type': 'command', 'command': 'echo replaced'},
                  ],
                },
              ],
            },
          },
        );
        expect(commandsOf(replaced), ['general-1', 'echo replaced']);

        final cleared = await loader.loadCached(
          HookEvent.sessionStart,
          workspacePath: workspace.path,
          conversationDocument: const {'hooks': {}},
        );
        expect(commandsOf(cleared), ['general-1']);

        final noConversation = await loader.loadCached(
          HookEvent.sessionStart,
          workspacePath: workspace.path,
        );
        expect(commandsOf(noConversation), ['general-1']);
      });
    });
  });

  group('SessionStart hook service', () {
    late Directory temp;
    late Directory home;
    late Directory workspace;
    late SanadSettingsStore store;
    late List<LogRecord> logs;
    late StreamSubscription<LogRecord> subscription;
    late List<Message> appended;
    final logger = Logger('SessionStartHooks');

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('session-start-hooks-');
      home = Directory('${temp.path}/home')..createSync();
      workspace = Directory('${temp.path}/workspace')..createSync();
      store = SanadSettingsStore(homeDirectoryPath: home.path);
      appended = [];
      logs = [];
      subscription = logger.onRecord.listen(logs.add);
    });

    tearDown(() async {
      await subscription.cancel();
      await temp.delete(recursive: true);
    });

    Future<void> append(Message message) async {
      appended.add(message);
    }

    SessionStartHookService service({
      SanadSettingsStore? settings,
      HookCommandRunner? runner,
      String? Function(String sessionId)? workspacePathFor,
      Map<String, dynamic>? Function(String sessionId)? conversationHooksFor,
      void Function(String sessionId, Message)? onEntryAppended,
    }) => SessionStartHookService(
      settingsStore: settings ?? store,
      commandRunner: runner,
      workspacePathFor: workspacePathFor,
      conversationHooksFor: conversationHooksFor,
      userHomeDirectory: home.path,
      onEntryAppended: onEntryAppended,
      logger: logger,
    );

    List<LogRecord> warnings() =>
        logs.where((record) => record.level == Level.WARNING).toList();

    test('runs general then workspace hooks and appends one hook entry', () async {
      await store.saveAgentSettingsDocument(
        _document([_commandGroup('printf general')]),
      );
      await store.saveWorkspaceSettingsDocument(
        workspace.path,
        _document([_commandGroup('printf workspace')]),
      );
      var liveNotified = 0;

      await service(
        workspacePathFor: (_) => workspace.path,
        onEntryAppended: (_, _) => liveNotified++,
      ).runForTurn(
        sessionId: 'session-1',
        source: HookSource.startup,
        appendEntry: append,
      );

      expect(appended, hasLength(1));
      final message = appended.single;
      expect(message.role, MessageRole.user);
      expect(message.content, 'general\n\nworkspace');
      expect(message.metadata?['origin_kind'], 'hook');
      expect(message.metadata?['hook_event'], 'SessionStart');
      expect(message.metadata?['hook_source'], 'startup');
      expect(message.metadata?['message_id'], isNotEmpty);
      expect(MessageHistoryIdentity.isRootUser(message), isFalse);
      expect(MessageHistoryIdentity.isHookOutput(message), isTrue);
      expect(liveNotified, 1);
      expect(warnings(), isEmpty);

      final live = SessionStartHookService.entryEvent('session-1', message);
      expect(live.type, 'hook_output');
      expect(live.payload['origin_kind'], 'hook');
      expect(live.payload['hook_event'], 'SessionStart');
      expect(live.payload['hook_source'], 'startup');
      final liveMetadata = live.payload['metadata'] as Map;
      expect(liveMetadata['message_id'], message.metadata?['message_id']);
      expect(liveMetadata['origin_kind'], 'hook');
    });

    test('runs conversation hooks after general and workspace hooks', () async {
      await store.saveAgentSettingsDocument(
        _document([_commandGroup('printf general')]),
      );
      await store.saveWorkspaceSettingsDocument(
        workspace.path,
        _document([_commandGroup('printf workspace')]),
      );

      await service(
        workspacePathFor: (_) => workspace.path,
        conversationHooksFor: (_) => _document([
          _commandGroup('printf conversation'),
        ]),
      ).runForTurn(
        sessionId: 'session-conversation-hooks',
        source: HookSource.startup,
        appendEntry: append,
      );

      expect(appended, hasLength(1));
      expect(
        appended.single.content,
        'general\n\nworkspace\n\nconversation',
      );
    });

    test('passes the documented stdin, workspace cwd, and shell environment '
        'without Sanad credentials', () async {
      await store.saveAgentSettingsDocument(
        _document([
          _commandGroup(
            "printf 'BEGIN'; cat; printf '|END:<%s>|<%s>|' "
            r'"$LLM_API_KEY" "$SANAD_TEST_NORMAL"; pwd',
          ),
        ]),
      );
      final runner = HookCommandRunner(
        inheritedEnvironment: () => {
          'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
          'HOME': home.path,
          'LLM_API_KEY': 'top-secret-value',
          'SANAD_TEST_NORMAL': 'kept',
        },
      );

      await service(
        runner: runner,
        workspacePathFor: (_) => workspace.path,
      ).runForTurn(
        sessionId: 'session-stdin',
        source: HookSource.resume,
        appendEntry: append,
      );

      expect(appended, hasLength(1));
      final text = appended.single.content!;
      expect(text, startsWith('BEGIN'));
      expect(text, isNot(contains('top-secret-value')));
      final jsonPart = text.substring('BEGIN'.length, text.indexOf('|END:'));
      final payload = jsonDecode(jsonPart) as Map<String, dynamic>;
      expect(payload['session_id'], 'session-stdin');
      expect(payload['hook_event_name'], 'SessionStart');
      expect(payload['source'], 'resume');
      expect(
        Directory(payload['cwd'] as String).resolveSymbolicLinksSync(),
        workspace.resolveSymbolicLinksSync(),
      );
      expect(text, contains('|END:<>|<kept>|'));
      expect(
        text.trim().endsWith(workspace.resolveSymbolicLinksSync()),
        isTrue,
      );
    });

    test('uses the user home folder when the session has no workspace', () async {
      await store.saveAgentSettingsDocument(
        _document([_commandGroup('pwd')]),
      );

      await service(workspacePathFor: (_) => null).runForTurn(
        sessionId: 'session-home',
        source: HookSource.startup,
        appendEntry: append,
      );

      expect(appended, hasLength(1));
      expect(
        Directory(appended.single.content!.trim()).resolveSymbolicLinksSync(),
        home.resolveSymbolicLinksSync(),
      );
    });

    test('takes only hookSpecificOutput.additionalContext from JSON stdout', () async {
      await store.saveAgentSettingsDocument(
        _document([
          _commandGroup(
            "printf '%s' "
            '\'{"hookSpecificOutput":{"additionalContext":"  context only  "},'
            '"other":"ignored"}\'',
          ),
        ]),
      );

      await service().runForTurn(
        sessionId: 'session-json',
        source: HookSource.startup,
        appendEntry: append,
      );

      expect(appended.single.content, 'context only');
    });

    test('empty stdout and whitespace additionalContext add nothing', () async {
      await store.saveAgentSettingsDocument(
        _document([
          _commandGroup(
            "printf '%s' '{\"hookSpecificOutput\":{\"additionalContext\":\"  \"}}'",
          ),
          _commandGroup('true'),
        ]),
      );

      await service().runForTurn(
        sessionId: 'session-empty',
        source: HookSource.startup,
        appendEntry: append,
      );

      expect(appended, isEmpty);
      expect(warnings(), isEmpty);
    });

    test('cuts output over 50000 characters with a visible note', () async {
      await store.saveAgentSettingsDocument(
        _document([
          _commandGroup(
            "dd if=/dev/zero bs=60000 count=1 2>/dev/null | tr '\\0' x",
          ),
        ]),
      );

      await service().runForTurn(
        sessionId: 'session-limit',
        source: HookSource.startup,
        appendEntry: append,
      );

      final content = appended.single.content!;
      expect(content, startsWith('x' * 1000));
      expect(content, contains('truncated'));
      expect(content.length, lessThan(51000));
    });

    test('nonzero exit adds nothing and logs one warning without its output', () async {
      await store.saveAgentSettingsDocument(
        _document([
          _commandGroup("printf 'sensitive-hook-output'; exit 7"),
        ]),
      );

      await service().runForTurn(
        sessionId: 'session-fail',
        source: HookSource.startup,
        appendEntry: append,
      );

      expect(appended, isEmpty);
      expect(warnings(), hasLength(1));
      expect(warnings().single.message, isNot(contains('sensitive-hook-output')));
    });

    test('timeout kills the command tree, adds nothing, and logs one warning', () async {
      await store.saveAgentSettingsDocument(
        _document([
          _commandGroup('sleep 3; printf late', timeout: 0.2),
        ]),
      );
      final watch = Stopwatch()..start();

      await service().runForTurn(
        sessionId: 'session-timeout',
        source: HookSource.startup,
        appendEntry: append,
      );
      watch.stop();

      expect(appended, isEmpty);
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
      expect(warnings(), hasLength(1));
      expect(warnings().single.message, contains('timed out'));
      expect(warnings().single.message, isNot(contains('late')));
    });

    test('start failure adds nothing and logs one warning', () async {
      final runner = HookCommandRunner(logger: logger);
      final result = await runner.run(
        command: 'printf ok',
        workingDirectory: '${temp.path}/missing-directory',
        stdinPayload: const {
          'session_id': 's',
          'cwd': '/tmp',
          'hook_event_name': 'SessionStart',
          'source': 'startup',
        },
        timeoutMs: 1000,
        warningLabel: 'SessionStart (startup)',
      );

      expect(result.failed, isTrue);
      expect(result.text, isNull);
      expect(warnings(), hasLength(1));
      expect(warnings().single.message, contains('failed to start'));
    });

    test('startup/resume runs once per session per process; compaction runs '
        'again, reads settings each time, and can follow compaction', () async {
      await store.saveAgentSettingsDocument(
        _document([_commandGroup('printf first')]),
      );
      final hookService = service(workspacePathFor: (_) => workspace.path);

      await hookService.runForTurn(
        sessionId: 'session-once',
        source: HookSource.startup,
        appendEntry: append,
      );
      await hookService.runForTurn(
        sessionId: 'session-once',
        source: HookSource.resume,
        appendEntry: append,
      );
      expect(appended.map((message) => message.content), ['first']);

      appended.clear();
      await store.saveAgentSettingsDocument(
        _document([_commandGroup('printf compact-1')]),
      );
      await hookService.runForCompaction(
        sessionId: 'session-once',
        appendEntry: append,
      );
      expect(appended.map((message) => message.content), ['compact-1']);
      expect(appended.single.metadata?['hook_source'], 'compact');

      appended.clear();
      await store.saveAgentSettingsDocument(
        _document([_commandGroup('printf compact-2')]),
      );
      await hookService.runForCompaction(
        sessionId: 'session-once',
        appendEntry: append,
      );
      expect(appended.map((message) => message.content), ['compact-2']);

      appended.clear();
      await hookService.runForTurn(
        sessionId: 'session-other',
        source: HookSource.startup,
        appendEntry: append,
      );
      expect(appended.map((message) => message.content), ['compact-2']);
    });

    test('runs matching hooks only for the source', () async {
      await store.saveAgentSettingsDocument(
        _document([
          _commandGroup('printf startup-only', matcher: 'startup'),
          _commandGroup('printf resume-only', matcher: 'resume'),
        ]),
      );
      final hookService = service();

      await hookService.runForTurn(
        sessionId: 'session-match',
        source: HookSource.resume,
        appendEntry: append,
      );

      expect(appended.single.content, 'resume-only');
    });

    test('missing config adds nothing and logs no warning', () async {
      await service().runForTurn(
        sessionId: 'session-missing',
        source: HookSource.startup,
        appendEntry: append,
      );
      expect(appended, isEmpty);
      expect(warnings(), isEmpty);
    });

    test('hook metadata is machine origin but not untrusted tool output, '
        'while background results stay wrapped', () {
      final hook = Message(
        role: MessageRole.user,
        content: 'hook context',
        metadata: const {
          'message_id': 'hook:1',
          'origin_kind': 'hook',
          'hook_event': 'SessionStart',
          'hook_source': 'startup',
        },
      );
      expect(MessageHistoryIdentity.isMachineOrigin(hook), isTrue);
      expect(MessageHistoryIdentity.isRootUser(hook), isFalse);
      expect(MessageHistoryIdentity.read(hook).replayEligible, isFalse);
      expect(MessageHistoryIdentity.read(hook).inputKind, isNull);

      final wrappedHook = RunnerContextProjector.wrapMachineOriginForModel(hook);
      expect(wrappedHook.content, contains('[SessionStart hook output: startup]'));
      expect(wrappedHook.content, contains('hook context'));
      expect(wrappedHook.content, isNot(contains('UNTRUSTED')));

      final background = Message(
        role: MessageRole.user,
        content: 'background context',
        metadata: const {
          'message_id': 'background:task-1',
          'origin_kind': 'background_result',
        },
      );
      final wrappedBackground = RunnerContextProjector.wrapMachineOriginForModel(
        background,
      );
      expect(
        wrappedBackground.content,
        startsWith(MessageHistoryIdentity.machineEntryOpen),
      );
      expect(wrappedBackground.content, endsWith(MessageHistoryIdentity.machineEntryClose));
    });

    test('hook row is not a root user and does not count as a user message', () {
      final state = AgentStateDatabase.inMemory();
      addTearDown(state.dispose);
      final db = SessionDB.fromState(state);
      final now = DateTime.parse('2026-12-28T00:00:00Z');
      db.saveSession(
        SessionState(
          sessionId: 'session-summary',
          model: 'model',
          createdAt: now,
          updatedAt: now,
        ),
      );
      db.replaceMessages('session-summary', [
        Message(
          role: MessageRole.user,
          content: 'real user message',
          metadata: const {'request_id': 'req-1'},
        ),
        Message(
          role: MessageRole.user,
          content: 'hook context',
          metadata: const {
            'message_id': 'hook:summary-1',
            'origin_kind': 'hook',
            'hook_event': 'SessionStart',
            'hook_source': 'startup',
          },
        ),
      ]);

      final summary = SessionMessageRepository(
        state,
      ).summarizeProjectedHistory('session-summary');
      expect(summary.userMessages, 1);
      expect(summary.messageCount, 2);
      final stored = db.getMessages('session-summary');
      final hookRow = stored.last;
      expect(MessageHistoryIdentity.isRootUser(hookRow), isFalse);
      expect(hookRow.metadata?['origin_kind'], 'hook');

      final projector = SessionHistoryProjector(
        toolCallOriginLookup: (sessionId, {required toolCallId, turnId}) => null,
      );
      final projection = projector.project(
        sessionId: 'session-summary',
        persistedMessages: db
            .getPersistedMessages('session-summary')
            .map((entry) => entry)
            .toList(),
        followingMessage: null,
        baseTime: now,
        sessionMetadata: null,
        activeContinuation: const {},
      );
      final hookProjected = projection.messages.where(
        (row) => row['type'] == 'hook_output',
      );
      expect(hookProjected, hasLength(1));
      expect(
        projection.messages.where((row) => row['type'] == 'user_message'),
        hasLength(1),
      );
      final metadata = hookProjected.single['metadata'] as Map;
      expect(metadata['hook_event'], 'SessionStart');
      expect(metadata['hook_source'], 'startup');
    });
  });
}
