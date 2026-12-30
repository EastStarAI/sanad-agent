import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:sanad_agent/capabilities/hooks/hook_settings.dart';
import 'package:sanad_agent/capabilities/hooks/session_start_hooks.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/compaction/compaction_enums.dart';
import 'package:sanad_agent/engine/context/compaction_summary_prompt.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:test/test.dart';

Map<String, dynamic> _group(
  String command, {
  String? matcher,
  num? timeout,
  bool omitMatcher = false,
}) => {
  if (!omitMatcher) 'matcher': ?matcher,
  'hooks': [
    {'type': 'command', 'command': command, 'timeout': ?timeout},
  ],
};

Map<String, dynamic> _doc(String event, List<Map<String, dynamic>> groups) => {
  'hooks': {event: groups},
};

void main() {
  group('PreCompact and ContextThreshold hook settings', () {
    late List<LogRecord> logs;
    late StreamSubscription<LogRecord> subscription;
    final logger = Logger('SessionStartHooks');

    setUp(() {
      logs = [];
      subscription = logger.onRecord.listen(logs.add);
    });

    tearDown(() async => subscription.cancel());

    List<LogRecord> warnings() =>
        logs.where((record) => record.level == Level.WARNING).toList();

    test('PreCompact matchers: all, manual, auto, joined, star', () {
      final groups = HookSettingsLoader.parseDocument(
        {
          'hooks': {
            'PreCompact': [
              _group('all'),
              _group('manual', matcher: 'manual'),
              _group('auto', matcher: 'auto'),
              _group('both', matcher: 'manual|auto'),
              _group('star', matcher: '*'),
            ],
          },
        },
        logger: logger,
        event: HookEvent.preCompact,
      );

      List<String> forTrigger(PreCompactTrigger trigger) => [
        for (final group in groups)
          if (group.matchesTrigger(trigger))
            for (final command in group.commands) command.command,
      ];
      expect(forTrigger(PreCompactTrigger.manual), [
        'all',
        'manual',
        'both',
        'star',
      ]);
      expect(forTrigger(PreCompactTrigger.auto), [
        'all',
        'auto',
        'both',
        'star',
      ]);
      expect(warnings(), isEmpty);
    });

    test('ContextThreshold accepts one whole percent from 1 to 99 only', () {
      final groups = HookSettingsLoader.parseDocument(
        {
          'hooks': {
            'ContextThreshold': [
              _group('at-70', matcher: '70'),
              _group('at-1', matcher: '1'),
              _group('at-99', matcher: '99'),
              _group('percent-sign', matcher: '70%'),
              _group('zero', matcher: '0'),
              _group('hundred', matcher: '100'),
              _group('decimal', matcher: '70.5'),
              _group('joined', matcher: '70|80'),
              _group('star', matcher: '*'),
              _group('empty', matcher: ''),
              _group('no-matcher', omitMatcher: true),
              {
                'matcher': 70,
                'hooks': [
                  {'type': 'command', 'command': 'numeric'},
                ],
              },
            ],
          },
        },
        logger: logger,
        event: HookEvent.contextThreshold,
      );

      expect(groups.map((group) => group.thresholdPercent), [70, 1, 99]);
      expect(warnings(), hasLength(9));
    });

    test('SessionStart parsing ignores the supported new events silently', () {
      final groups = HookSettingsLoader.parseDocument({
        'hooks': {
          'PreCompact': [_group('pre')],
          'ContextThreshold': [_group('thr', matcher: '70')],
          'PreToolUse': [_group('unknown')],
          'SessionStart': [_group('start', matcher: 'startup')],
        },
      }, logger: logger);

      expect(groups.expand((group) => group.commands).map((c) => c.command), [
        'start',
      ]);
      expect(warnings(), hasLength(1));
    });
  });

  group('summary prompt PreCompact instructions', () {
    test('additional instructions follow the fixed rules, which stay', () {
      final instruction = CompactionSummaryPrompt.buildJsonInstruction(
        additionalInstructions: 'Keep every port number verbatim.',
      );
      final hookIndex = instruction.indexOf('Keep every port number');
      expect(hookIndex, greaterThanOrEqualTo(0));
      expect(
        instruction.indexOf('Do not use any tool calls'),
        lessThan(hookIndex),
        reason: 'hook output is appended after the fixed summary rules',
      );
      expect(instruction, contains('FINAL REQUIREMENT'));
      expect(instruction, contains('schemaVersion'));
    });
  });

  group('PreCompact and ContextThreshold hook service', () {
    late Directory temp;
    late Directory home;
    late Directory workspace;
    late SanadSettingsStore store;
    late List<Message> appended;
    late List<Message> history;
    late List<LogRecord> logs;
    late StreamSubscription<LogRecord> subscription;
    final logger = Logger('SessionStartHooks');

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('compaction-hooks-');
      home = Directory('${temp.path}/home')..createSync();
      workspace = Directory('${temp.path}/workspace')..createSync();
      store = SanadSettingsStore(homeDirectoryPath: home.path);
      appended = [];
      history = [];
      logs = [];
      subscription = logger.onRecord.listen(logs.add);
    });

    tearDown(() async {
      await subscription.cancel();
      await temp.delete(recursive: true);
    });

    Future<void> append(Message message) async {
      appended.add(message);
      history.add(message);
    }

    SessionStartHookService service() => SessionStartHookService(
      settingsStore: store,
      workspacePathFor: (_) => workspace.path,
      userHomeDirectory: home.path,
      logger: logger,
    );

    List<LogRecord> warnings() =>
        logs.where((record) => record.level == Level.WARNING).toList();

    Future<void> save(String event, List<Map<String, dynamic>> groups) =>
        store.saveAgentSettingsDocument(_doc(event, groups));

    test('PreCompact runs the matching trigger, returns text, appends '
        'nothing, and passes the documented stdin', () async {
      await save('PreCompact', [
        _group("printf 'BEGIN'; cat; printf '|END'", matcher: 'manual'),
        _group('printf should-not-run', matcher: 'auto'),
      ]);

      final manual = await service().runForPreCompact(
        sessionId: 'session-pre',
        trigger: PreCompactTrigger.manual,
        compactionId: 'cmp-1',
      );
      expect(appended, isEmpty);
      expect(manual, contains('BEGIN'));
      expect(manual, isNot(contains('should-not-run')));
      final payload =
          jsonDecode(manual!.substring('BEGIN'.length, manual.indexOf('|END')))
              as Map<String, dynamic>;
      expect(payload['session_id'], 'session-pre');
      expect(payload['hook_event_name'], 'PreCompact');
      expect(payload['trigger'], 'manual');
      expect(
        Directory(payload['cwd'] as String).resolveSymbolicLinksSync(),
        workspace.resolveSymbolicLinksSync(),
      );

      final auto = await service().runForPreCompact(
        sessionId: 'session-pre',
        trigger: PreCompactTrigger.auto,
        compactionId: 'cmp-2',
      );
      expect(auto, 'should-not-run');
    });

    test(
      'PreCompact runs once per compaction id, not again on a retry',
      () async {
        final counter = File('${temp.path}/counter');
        await save('PreCompact', [
          _group("printf x >> '${counter.path}'; printf ran"),
        ]);
        final hookService = service();

        final first = await hookService.runForPreCompact(
          sessionId: 's',
          trigger: PreCompactTrigger.auto,
          compactionId: 'cmp-retry',
        );
        final second = await hookService.runForPreCompact(
          sessionId: 's',
          trigger: PreCompactTrigger.auto,
          compactionId: 'cmp-retry',
        );

        expect(second, first);
        expect(counter.readAsStringSync(), 'x');
      },
    );

    test('PreCompact failure, timeout, and empty output return nothing and '
        'log only the failure warning', () async {
      await save('PreCompact', [
        _group("printf secret-output; exit 7"),
        _group('sleep 3; printf late', timeout: 0.2),
        _group('true'),
      ]);

      final result = await service().runForPreCompact(
        sessionId: 's',
        trigger: PreCompactTrigger.manual,
        compactionId: 'cmp-fail',
      );

      expect(result, isNull);
      expect(warnings(), hasLength(2));
      for (final warning in warnings()) {
        expect(warning.message, isNot(contains('secret-output')));
        expect(warning.message, isNot(contains('late')));
      }
    });

    test('Stop during a PreCompact hook kills the command and returns '
        'nothing', () async {
      final ready = File('${temp.path}/ready');
      final done = File('${temp.path}/done');
      await save('PreCompact', [
        _group(
          "printf ready > '${ready.path}'; sleep 3; "
          "printf done > '${done.path}'",
          timeout: 10,
        ),
      ]);
      final scope = RunCancellationScope(
        sessionId: 's',
        runId: 'run-1',
        workItemId: 'work-1',
        generation: 1,
      );

      final running = service().runForPreCompact(
        sessionId: 's',
        trigger: PreCompactTrigger.auto,
        compactionId: 'cmp-stop',
        cancellationScope: scope,
      );
      for (var i = 0; i < 200 && !ready.existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(ready.existsSync(), isTrue);
      final watch = Stopwatch()..start();
      scope.invalidate();
      final result = await running;
      watch.stop();

      expect(result, isNull);
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
      expect(done.existsSync(), isFalse);
    });

    test('ContextThreshold fires once at the reached share, appends one '
        'hook entry, and passes the documented stdin', () async {
      await save('ContextThreshold', [
        _group("printf 'BEGIN'; cat; printf '|END'", matcher: '70'),
      ]);

      await service().runForContextThreshold(
        sessionId: 'session-thr',
        usedPercent: 74.6,
        history: history,
        appendEntry: append,
      );

      expect(appended, hasLength(1));
      final message = appended.single;
      expect(message.metadata?['hook_event'], 'ContextThreshold');
      expect(message.metadata?['hook_threshold'], 70);
      expect(message.content, contains('BEGIN'));
      final payload =
          jsonDecode(
                message.content!.substring(
                  'BEGIN'.length,
                  message.content!.indexOf('|END'),
                ),
              )
              as Map<String, dynamic>;
      expect(payload['session_id'], 'session-thr');
      expect(payload['hook_event_name'], 'ContextThreshold');
      expect(payload['threshold'], 70);
      expect(payload['used_percent'], 75);

      final live = SessionStartHookService.entryEvent('session-thr', message);
      expect(live.type, 'hook_output');
      expect(live.payload['hook_event'], 'ContextThreshold');

      await service().runForContextThreshold(
        sessionId: 'session-thr',
        usedPercent: 80,
        history: history,
        appendEntry: append,
      );
      expect(appended, hasLength(1), reason: 'once per threshold');
    });

    test('ContextThreshold below the share runs nothing', () async {
      await save('ContextThreshold', [_group('printf fired', matcher: '70')]);

      await service().runForContextThreshold(
        sessionId: 's',
        usedPercent: 69.9,
        history: history,
        appendEntry: append,
      );

      expect(appended, isEmpty);
      expect(warnings(), isEmpty);
    });

    test('ContextThreshold does not fire twice after a restart, and fires '
        'again after a completed compaction', () async {
      final counter = File('${temp.path}/counter');
      await save('ContextThreshold', [
        _group("printf x >> '${counter.path}'; printf fired", matcher: '70'),
      ]);

      await service().runForContextThreshold(
        sessionId: 's',
        usedPercent: 75,
        history: history,
        appendEntry: append,
      );
      expect(appended, hasLength(1));
      final receivedAt = DateTime.parse(
        appended.single.metadata!['received_at'] as String,
      );

      // A fresh service is the restarted Agent: the stored history alone
      // must prove the threshold already fired since the last compaction.
      await service().runForContextThreshold(
        sessionId: 's',
        usedPercent: 75,
        history: history,
        appendEntry: append,
      );
      expect(appended, hasLength(1));
      expect(counter.readAsStringSync(), 'x');

      await service().runForContextThreshold(
        sessionId: 's',
        usedPercent: 75,
        history: history,
        lastCompactionCompletedAt: () =>
            receivedAt.add(const Duration(seconds: 1)),
        appendEntry: append,
      );
      expect(appended, hasLength(2));
      expect(counter.readAsStringSync(), 'xx');
    });

    test('Stop during a ContextThreshold hook appends nothing', () async {
      final ready = File('${temp.path}/ready');
      await save('ContextThreshold', [
        _group(
          "printf ready > '${ready.path}'; sleep 3; printf late",
          matcher: '50',
          timeout: 10,
        ),
      ]);
      final scope = RunCancellationScope(
        sessionId: 's',
        runId: 'run-1',
        workItemId: 'work-1',
        generation: 1,
      );

      final running = service().runForContextThreshold(
        sessionId: 's',
        usedPercent: 60,
        history: history,
        appendEntry: append,
        cancellationScope: scope,
      );
      for (var i = 0; i < 200 && !ready.existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(ready.existsSync(), isTrue);
      scope.invalidate();
      await running;

      expect(appended, isEmpty);
    });

    test('ContextThreshold failure and empty output append nothing and do '
        'not rerun on the next model step', () async {
      await save('ContextThreshold', [
        _group("printf hidden; exit 3", matcher: '70'),
      ]);
      final hookService = service();

      await hookService.runForContextThreshold(
        sessionId: 's',
        usedPercent: 75,
        history: history,
        appendEntry: append,
      );
      await hookService.runForContextThreshold(
        sessionId: 's',
        usedPercent: 76,
        history: history,
        appendEntry: append,
      );

      expect(appended, isEmpty);
      expect(warnings(), hasLength(1));
    });

    test('overflow counts as the auto PreCompact trigger', () {
      expect(
        PreCompactTrigger.fromCompaction(CompactionTrigger.overflow),
        PreCompactTrigger.auto,
      );
      expect(
        PreCompactTrigger.fromCompaction(CompactionTrigger.manual),
        PreCompactTrigger.manual,
      );
      expect(
        PreCompactTrigger.fromCompaction(CompactionTrigger.auto),
        PreCompactTrigger.auto,
      );
    });

    test('no configured hook and no reached threshold never resolve the '
        'latest-compaction lookup', () async {
      var lookups = 0;
      DateTime? lookup() {
        lookups++;
        return null;
      }

      // Nothing configured: cached settings answer with no database read.
      await service().runForContextThreshold(
        sessionId: 's',
        usedPercent: 95,
        history: history,
        lastCompactionCompletedAt: lookup,
        appendEntry: append,
      );
      expect(lookups, 0);
      expect(appended, isEmpty);

      // Configured but not reached: still no lookup.
      await save('ContextThreshold', [_group('printf fired', matcher: '80')]);
      await service().runForContextThreshold(
        sessionId: 's',
        usedPercent: 70,
        history: history,
        lastCompactionCompletedAt: lookup,
        appendEntry: append,
      );
      expect(lookups, 0);
      expect(appended, isEmpty);
    });

    test(
      'a reached threshold resolves the latest-compaction lookup once',
      () async {
        await save('ContextThreshold', [
          _group('printf a', matcher: '70'),
          _group('printf b', matcher: '80'),
        ]);
        var lookups = 0;
        await service().runForContextThreshold(
          sessionId: 's',
          usedPercent: 85,
          history: history,
          lastCompactionCompletedAt: () {
            lookups++;
            return null;
          },
          appendEntry: append,
        );
        expect(lookups, 1);
        expect(appended, hasLength(2));
      },
    );
  });
}
