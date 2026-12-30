import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:sanad_agent/capabilities/hooks/hook_command_runner.dart';
import 'package:sanad_agent/capabilities/hooks/hook_settings.dart';
import 'package:sanad_agent/capabilities/hooks/lifecycle_hooks.dart';
import 'package:sanad_agent/capabilities/hooks/turn_hooks.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/core/models/llm_finish_reason.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/engine/runtime/runner_session_start_hook_host.dart';
import 'package:test/test.dart';

Map<String, dynamic> _group(String command, {String? matcher}) => {
  'matcher': ?matcher,
  'hooks': [
    {'type': 'command', 'command': command, 'timeout': 10},
  ],
};

class _CountingRunner extends HookCommandRunner {
  _CountingRunner({super.logger});

  int calls = 0;
  final List<Map<String, dynamic>> payloads = [];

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
    payloads.add(stdinPayload);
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
  group('rest hook settings parsing', () {
    List<HookGroup> parse(
      String event,
      Map<String, dynamic> group, {
      Logger? logger,
    }) => HookSettingsLoader.parseDocument({
      'hooks': {
        event: [group],
      },
    }, logger: logger, event: HookEvent.fromWireName(event)!);

    test('the six new events are supported events', () {
      for (final name in [
        'UserPromptSubmit',
        'Stop',
        'SubagentStop',
        'PermissionRequest',
        'Notification',
        'SessionEnd',
      ]) {
        expect(HookEvent.fromWireName(name), isNotNull, reason: name);
      }
    });

    test('ignored-matchers: a matcher on UserPromptSubmit/Stop is ignored',
        () {
      final ups = parse('UserPromptSubmit', _group('a', matcher: 'bogus|x'));
      final stop = parse('Stop', _group('b', matcher: 'anything'));
      expect(ups, hasLength(1));
      expect(stop, hasLength(1));
    });

    test('Notification and SessionEnd matchers are kind tokens', () {
      final notification = parse(
        'Notification',
        _group('a', matcher: 'permission|secret'),
      ).single;
      expect(notification.matchesKind('permission'), isTrue);
      expect(notification.matchesKind('secret'), isTrue);
      expect(notification.matchesKind('question'), isFalse);
      final all = parse('Notification', _group('a')).single;
      expect(all.matchesKind('question'), isTrue);
      final end = parse('SessionEnd', _group('a', matcher: 'delete')).single;
      expect(end.matchesKind('delete'), isTrue);
      expect(end.matchesKind('archive'), isFalse);
    });

    test('a non-string kind matcher skips the group with one warning', () {
      final logs = <LogRecord>[];
      final logger = Logger('SessionStartHooks');
      final sub = logger.onRecord.listen(logs.add);
      addTearDown(sub.cancel);
      final groups = HookSettingsLoader.parseDocument({
        'hooks': {
          'Notification': [
            {
              'matcher': 42,
              'hooks': [
                {'type': 'command', 'command': 'a'},
              ],
            },
          ],
        },
      }, logger: logger, event: HookEvent.notification);
      expect(groups, isEmpty);
      expect(
        logs.where((r) => r.level == Level.WARNING),
        hasLength(1),
      );
    });

    test('PermissionRequest matcher uses tool matching', () {
      final group = parse(
        'PermissionRequest',
        _group('a', matcher: 'Bash|file_*'),
      ).single;
      expect(group.matchesTool('shell_execute'), isTrue);
      expect(group.matchesTool('file_write'), isTrue);
      expect(group.matchesTool('web_fetch'), isFalse);
    });
  });

  group('turn and lifecycle hook services', () {
    late Directory temp;
    late Directory home;
    late Directory workspace;
    late SanadSettingsStore store;
    late _CountingRunner runner;
    late TurnHookService turnHooks;
    late LifecycleHookService lifecycleHooks;
    late List<Message> appended;
    late List<LogRecord> logs;
    late StreamSubscription<LogRecord> subscription;
    final logger = Logger('SessionStartHooks');

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('turn-hooks-');
      home = Directory('${temp.path}/home')..createSync();
      workspace = Directory('${temp.path}/workspace')..createSync();
      store = SanadSettingsStore(homeDirectoryPath: home.path);
      runner = _CountingRunner(logger: logger);
      appended = [];
      logs = [];
      subscription = logger.onRecord.listen(logs.add);
      turnHooks = TurnHookService(
        settingsStore: store,
        commandRunner: runner,
        workspacePathFor: (_) => workspace.path,
        userHomeDirectory: home.path,
        logger: logger,
      );
      lifecycleHooks = LifecycleHookService(
        settingsStore: store,
        commandRunner: runner,
        workspacePathFor: (_) => workspace.path,
        userHomeDirectory: home.path,
        logger: logger,
      );
    });

    tearDown(() async {
      await subscription.cancel();
      await temp.delete(recursive: true);
    });

    Future<void> append(Message message) async => appended.add(message);

    Future<void> saveHooks(Map<String, List<Map<String, dynamic>>> hooks) =>
        store.saveAgentSettingsDocument({'hooks': hooks});

    List<LogRecord> warnings() =>
        logs.where((r) => r.level == Level.WARNING).toList();

    test('UserPromptSubmit: output becomes one hook entry with prompt in '
        'stdin', () async {
      await saveHooks({
        'UserPromptSubmit': [_group("cat > capture.json; printf 'prompt note'")],
      });
      await turnHooks.runUserPromptSubmit(
        sessionId: 's1',
        prompt: 'hello agent',
        appendEntry: append,
      );
      expect(appended, hasLength(1));
      expect(appended.single.content, 'prompt note');
      expect(appended.single.metadata?['hook_event'], 'UserPromptSubmit');
      final captured =
          jsonDecode(await File('${workspace.path}/capture.json').readAsString())
              as Map<String, dynamic>;
      expect(captured['prompt'], 'hello agent');
      expect(captured['hook_event_name'], 'UserPromptSubmit');
    });

    test('UserPromptSubmit: exit 2 warns once, adds nothing, never refuses',
        () async {
      await saveHooks({
        'UserPromptSubmit': [_group("printf 'no' >&2; exit 2")],
      });
      await turnHooks.runUserPromptSubmit(
        sessionId: 's1',
        prompt: 'hello',
        appendEntry: append,
      );
      expect(appended, isEmpty);
      expect(warnings(), hasLength(1));
    });

    test('Stop: exit 2 stderr is the continuation reason', () async {
      await saveHooks({
        'Stop': [_group("printf 'check the tests first' >&2; exit 2")],
      });
      final reason = await turnHooks.runStop(sessionId: 's1');
      expect(reason, 'check the tests first');
    });

    test('Stop: JSON decision block reason continues; plain success does '
        'not', () async {
      await saveHooks({
        'Stop': [
          _group("""printf '%s' '{"decision":"block","reason":"keep going"}'"""),
        ],
      });
      expect(await turnHooks.runStop(sessionId: 's1'), 'keep going');

      final passthrough = TurnHookService(
        settingsStore: store,
        commandRunner: runner,
        workspacePathFor: (_) => workspace.path,
        userHomeDirectory: home.path,
        logger: logger,
      );
      await saveHooks({
        'Stop': [_group("printf 'just text'")],
      });
      expect(await passthrough.runStop(sessionId: 's1'), isNull);
    });

    test('Stop continuation limit: at most 3 per turn, then one warning and '
        'the turn ends', () async {
      await saveHooks({
        'Stop': [
          _group("cat >> stops.jsonl; echo >> stops.jsonl; printf 'again' >&2; exit 2"),
        ],
      });
      final reasons = <String?>[];
      for (var i = 0; i < 5; i++) {
        reasons.add(
          await turnHooks.claimStopContinuation(
            sessionId: 's1',
            event: HookEvent.stop,
            appendEntry: append,
          ),
        );
      }
      expect(reasons.sublist(0, 3), everyElement('again'));
      expect(reasons.sublist(3), everyElement(isNull));
      expect(appended, hasLength(3));
      expect(
        warnings().where((r) => r.message.contains('limit')),
        hasLength(1),
      );
      final lines = (await File('${workspace.path}/stops.jsonl').readAsString())
          .trim()
          .split('\n')
          .map((l) => jsonDecode(l) as Map<String, dynamic>)
          .toList();
      expect(lines, hasLength(3));
      expect(lines[0]['stop_hook_active'], isFalse);
      expect(lines[1]['stop_hook_active'], isTrue);
      expect(lines[2]['stop_hook_active'], isTrue);
    });

    test('resetting the turn re-arms the Stop continuation limit', () async {
      await saveHooks({
        'Stop': [_group("printf 'again' >&2; exit 2")],
      });
      for (var i = 0; i < 3; i++) {
        await turnHooks.claimStopContinuation(
          sessionId: 's1',
          event: HookEvent.stop,
          appendEntry: append,
        );
      }
      turnHooks.resetStopContinuations('s1');
      expect(
        await turnHooks.claimStopContinuation(
          sessionId: 's1',
          event: HookEvent.stop,
          appendEntry: append,
        ),
        'again',
      );
    });

    test('the user Stop ends a running Stop hook: no continuation', () async {
      await saveHooks({
        'Stop': [_group('sleep 30')],
      });
      final scope = RunCancellationScope(
        sessionId: 's1',
        runId: 'run-stop-hook',
        workItemId: null,
        generation: 1,
      );
      final pending = turnHooks.runStop(
        sessionId: 's1',
        cancellationScope: scope,
      );
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await scope.cancel();
      final reason = await pending.timeout(const Duration(seconds: 5));
      expect(reason, isNull);
      expect(scope.isPublicationOpen, isFalse);
    });

    test('SubagentStop reads its own event, not Stop', () async {
      await saveHooks({
        'Stop': [_group("printf 'main reason' >&2; exit 2")],
        'SubagentStop': [_group("printf 'sub reason' >&2; exit 2")],
      });
      expect(
        await turnHooks.runStop(
          sessionId: 'sub',
          event: HookEvent.subagentStop,
        ),
        'sub reason',
      );
      expect(await turnHooks.runStop(sessionId: 's1'), 'main reason');
    });

    test('PermissionRequest: matcher selects by tool, stdin carries '
        'tool_name/tool_input, output ignored', () async {
      await saveHooks({
        'PermissionRequest': [
          _group("cat > perm.json; printf 'ignored'", matcher: 'shell_execute'),
          _group("printf 'should not run'", matcher: 'web_fetch'),
        ],
      });
      await lifecycleHooks.runPermissionRequest(
        sessionId: 's1',
        toolName: 'shell_execute',
        toolInput: {'command': 'make test'},
      );
      expect(runner.calls, 1);
      final captured =
          jsonDecode(await File('${workspace.path}/perm.json').readAsString())
              as Map<String, dynamic>;
      expect(captured['tool_name'], 'shell_execute');
      expect((captured['tool_input'] as Map)['command'], 'make test');
      await lifecycleHooks.runPermissionRequest(
        sessionId: 's1',
        toolName: 'file_read',
        toolInput: {},
      );
      expect(runner.calls, 1);
    });

    test('PermissionRequest: a tool_call bridge call matches by its real '
        'target name and target input', () async {
      await saveHooks({
        'PermissionRequest': [
          _group("cat > bridge.json; printf 'ignored'", matcher: 'shell_execute'),
        ],
      });
      await lifecycleHooks.runPermissionRequest(
        sessionId: 's1',
        toolName: 'tool_call',
        toolInput: {
          'name': 'shell_execute',
          'arguments': {'command': 'make test'},
        },
      );
      expect(runner.calls, 1);
      final captured =
          jsonDecode(await File('${workspace.path}/bridge.json').readAsString())
              as Map<String, dynamic>;
      expect(captured['tool_name'], 'shell_execute');
      expect((captured['tool_input'] as Map)['command'], 'make test');
    });

    test('Notification: matcher by kind; stdin message carries no secret',
        () async {
      await saveHooks({
        'Notification': [_group('cat > notif.json', matcher: 'question|secret')],
      });
      await lifecycleHooks.runNotification(
        sessionId: 's1',
        kind: 'permission',
        message: 'Waiting for permission.',
      );
      expect(runner.calls, 0);
      await lifecycleHooks.runNotification(
        sessionId: 's1',
        kind: 'secret',
        message: 'Waiting for a secret.',
      );
      expect(runner.calls, 1);
      final captured =
          jsonDecode(await File('${workspace.path}/notif.json').readAsString())
              as Map<String, dynamic>;
      expect(captured['message'], 'Waiting for a secret.');
      expect(captured['kind'], 'secret');
    });

    test('SessionEnd: matcher by reason, stdin carries reason', () async {
      await saveHooks({
        'SessionEnd': [_group('cat > end.json', matcher: 'delete')],
      });
      await lifecycleHooks.runSessionEnd(sessionId: 's1', reason: 'archive');
      expect(runner.calls, 0);
      await lifecycleHooks.runSessionEnd(sessionId: 's1', reason: 'delete');
      expect(runner.calls, 1);
      final captured =
          jsonDecode(await File('${workspace.path}/end.json').readAsString())
              as Map<String, dynamic>;
      expect(captured['reason'], 'delete');
    });

    test('PermissionRequest: credential-family fields never reach stdin, '
        'token counters survive', () async {
      await saveHooks({
        'PermissionRequest': [_group('cat > cred.json')],
      });
      await lifecycleHooks.runPermissionRequest(
        sessionId: 's1',
        toolName: 'shell_execute',
        toolInput: {
          'command': 'deploy',
          'client_secret': 'RAW-SECRET-VALUE',
          'db_password': 'RAW-PASSWORD-VALUE',
          'max_tokens': 42,
        },
      );
      final raw = await File('${workspace.path}/cred.json').readAsString();
      expect(raw, isNot(contains('RAW-SECRET-VALUE')));
      expect(raw, isNot(contains('RAW-PASSWORD-VALUE')));
      final captured = jsonDecode(raw) as Map<String, dynamic>;
      final input = captured['tool_input'] as Map<String, dynamic>;
      expect(input['client_secret'], '***');
      expect(input['max_tokens'], 42);
      expect(input['command'], 'deploy');
    });

    test('committed turn-hook entries publish live via onEntryAppended',
        () async {
      await saveHooks({
        'UserPromptSubmit': [_group("printf 'prompt note'")],
        'Stop': [_group("printf 'again' >&2; exit 2")],
      });
      final published = <Message>[];
      final publishing = TurnHookService(
        settingsStore: store,
        commandRunner: runner,
        workspacePathFor: (_) => workspace.path,
        userHomeDirectory: home.path,
        onEntryAppended: (sessionId, message) => published.add(message),
        logger: logger,
      );
      await publishing.runUserPromptSubmit(
        sessionId: 's1',
        prompt: 'hello',
        appendEntry: append,
      );
      await publishing.claimStopContinuation(
        sessionId: 's1',
        event: HookEvent.stop,
        appendEntry: append,
      );
      expect(appended, hasLength(2));
      expect(published, hasLength(2));
      expect(published[0].metadata?['hook_event'], 'UserPromptSubmit');
      expect(published[1].metadata?['hook_event'], 'Stop');
      expect(
        published.map((m) => m.metadata?['message_id']),
        appended.map((m) => m.metadata?['message_id']),
      );
    });

    test('Stop gate: only stop/unknown finish reasons continue the turn',
        () async {
      await saveHooks({
        'Stop': [_group("printf 'again' >&2; exit 2")],
      });
      for (final reason in [
        LLMFinishReason.length,
        LLMFinishReason.incomplete,
        LLMFinishReason.failed,
        LLMFinishReason.cancelled,
      ]) {
        expect(
          await turnHooks.claimStopContinuation(
            sessionId: 's1',
            event: HookEvent.stop,
            finishReason: reason,
            appendEntry: append,
          ),
          isNull,
          reason: reason.name,
        );
      }
      expect(runner.calls, 0);
      expect(appended, isEmpty);
      expect(
        await turnHooks.claimStopContinuation(
          sessionId: 's1',
          event: HookEvent.stop,
          finishReason: LLMFinishReason.unknown,
          appendEntry: append,
        ),
        'again',
      );
    });

    group('delivery-fed UserPromptSubmit (restart/rebuilt runner)', () {
      late _FakeHookHost host;

      setUp(() async {
        await saveHooks({
          'UserPromptSubmit': [_group("printf 'hook note'")],
        });
        getIt.registerSingleton<TurnHookService>(
          TurnHookService(
            settingsStore: store,
            commandRunner: runner,
            workspacePathFor: (_) => workspace.path,
            userHomeDirectory: home.path,
            logger: logger,
          ),
        );
        host = _FakeHookHost('s1');
      });

      tearDown(() async {
        await getIt.unregister<TurnHookService>();
      });

      Message user(String text) =>
          Message(role: MessageRole.user, content: text);

      test('restart: earlier stored prompt never fires, new one fires once',
          () async {
        host.history.add(user('earlier prompt'));
        host.history.add(Message(role: MessageRole.assistant, content: 'old'));
        await host.runUserPromptSubmitHooksForMessage(user('new prompt'));
        expect(runner.calls, 1);
        expect(runner.payloads.single['prompt'], 'new prompt');
        await host.runPendingUserPromptSubmitHooks();
        expect(runner.calls, 1);
      });

      test('steer delivered during a tool fires once at the drain, never '
          'twice', () async {
        host.noteUserPromptSubmitDelivery(user('mid-turn steer'));
        await host.runPendingUserPromptSubmitHooks();
        expect(runner.calls, 1);
        expect(runner.payloads.single['prompt'], 'mid-turn steer');
        await host.runPendingUserPromptSubmitHooks();
        expect(runner.calls, 1);
      });

      test('a stopped turn cannot send a queued prompt to the next turn',
          () async {
        final stopped = RunCancellationScope(
          sessionId: 's1',
          runId: 'stopped',
          workItemId: null,
          generation: 1,
        );
        host.cancellationScope = stopped;
        host.noteUserPromptSubmitDelivery(user('old turn steer'));
        await stopped.cancel();
        host.cancellationScope = RunCancellationScope(
          sessionId: 's1',
          runId: 'next',
          workItemId: null,
          generation: 2,
        );
        host.noteUserPromptSubmitDelivery(user('new turn steer'));
        await host.runPendingUserPromptSubmitHooks();
        expect(runner.payloads.map((payload) => payload['prompt']), [
          'new turn steer',
        ]);
      });

      test('a rolled-back delivery never fires', () async {
        host.noteUserPromptSubmitDelivery(user('rolled back'));
        host.noteUserPromptSubmitRollback(1);
        await host.runPendingUserPromptSubmitHooks();
        expect(runner.calls, 0);
      });

      test('a root_precommitted row is taken only when its turn drains it',
          () async {
        final precommitted = Message(
          role: MessageRole.user,
          content: 'admitted earlier',
          metadata: {'root_precommitted': true},
        );
        await host.runUserPromptSubmitHooksForMessage(precommitted);
        expect(runner.calls, 0);
        await host.runPendingUserPromptSubmitHooks();
        expect(runner.calls, 1);
        expect(runner.payloads.single['prompt'], 'admitted earlier');
      });
    });

    test('SessionEnd clears the per-session Stop counters', () async {
      await saveHooks({
        'Stop': [_group("printf 'again' >&2; exit 2")],
      });
      final clearing = LifecycleHookService(
        settingsStore: store,
        commandRunner: runner,
        workspacePathFor: (_) => workspace.path,
        userHomeDirectory: home.path,
        onSessionEnd: turnHooks.resetStopContinuations,
        logger: logger,
      );
      for (var i = 0; i < 3; i++) {
        await turnHooks.claimStopContinuation(
          sessionId: 's1',
          event: HookEvent.stop,
          appendEntry: append,
        );
      }
      expect(
        await turnHooks.claimStopContinuation(
          sessionId: 's1',
          event: HookEvent.stop,
          appendEntry: append,
        ),
        isNull,
      );
      await clearing.runSessionEnd(sessionId: 's1', reason: 'delete');
      expect(
        await turnHooks.claimStopContinuation(
          sessionId: 's1',
          event: HookEvent.stop,
          appendEntry: append,
        ),
        'again',
      );
    });

    test('nothing configured: no process, no entry, no continuation', () async {
      await turnHooks.runUserPromptSubmit(
        sessionId: 's1',
        prompt: 'hello',
        appendEntry: append,
      );
      expect(
        await turnHooks.claimStopContinuation(
          sessionId: 's1',
          event: HookEvent.stop,
          appendEntry: append,
        ),
        isNull,
      );
      await lifecycleHooks.runPermissionRequest(
        sessionId: 's1',
        toolName: 'shell_execute',
        toolInput: {},
      );
      await lifecycleHooks.runNotification(
        sessionId: 's1',
        kind: 'question',
        message: 'Waiting.',
      );
      await lifecycleHooks.runSessionEnd(sessionId: 's1', reason: 'delete');
      expect(runner.calls, 0);
      expect(appended, isEmpty);
    });
  });
}

/// Minimal host for the runner hook mixin: history is a plain list and
/// machine entries append straight to it.
class _FakeHookHost with RunnerSessionStartHookHost {
  _FakeHookHost(this._sessionId);

  final String _sessionId;
  final List<Message> _history = [];

  @override
  String get sessionId => _sessionId;

  @override
  List<Message> get history => _history;

  @override
  bool get rootFreshlyAdmitted => false;

  @override
  RunCancellationScope? cancellationScope;

  @override
  bool get isSubAgentRunner => false;

  @override
  Future<void> appendMachineEntry(Message message) async =>
      _history.add(message);

  @override
  bool get hasPendingMachineEntries => false;

  @override
  Future<int> flushPendingMachineEntries() async => 0;
}
