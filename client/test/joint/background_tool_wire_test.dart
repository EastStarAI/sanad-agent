/// Plan 252gj G4: the real Agent producer decoded by the real Client mapper.
///
/// The Agent side runs its own translator in its own package (through
/// `agent/tool/background_wire_probe.dart`) and this test decodes that exact
/// stdout with [UnifiedDeviceMapper]; nothing is checked in as a fixture or
/// generated as a golden file. The second assertion is the other skew
/// direction: a pre-background Client parser resolves the same fields from the
/// moved and the plain event.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sanad_client/features/conversations/data/mappers/unified_device_mapper.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_command_gateway.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_commands.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/stores/device_conversation_store.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/background_tool_controls.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_open_intent.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/background_tasks_menu_entry.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/background_tasks_projection.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../helpers/right_panel_registry.dart';
import '../mocks/mock_socket_service.dart';

Map<String, dynamic>? _cached;

/// Runs the real Agent producer once, or returns null when the sibling Agent
/// package is not prepared (a Client-only checkout has no Dart package config
/// for it). A probe that fails with the package present is a real failure.
Map<String, dynamic>? agentWireEvents() {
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
  final probe = File(p.join(agentRoot, 'tool', 'background_wire_probe.dart'));
  if (!probe.existsSync() || !Directory(p.join(agentRoot, '.dart_tool')).existsSync()) {
    return null;
  }
  final result = Process.runSync(
    dart,
    ['run', 'tool/background_wire_probe.dart'],
    workingDirectory: agentRoot,
  );
  if (result.exitCode != 0) {
    fail('The Agent wire probe failed: ${result.stderr}');
  }
  return _cached = jsonDecode(result.stdout.toString().trim()) as Map<String, dynamic>;
}

/// What a Client parser knew before the background block existed: the event's
/// own fields and the tool fields, never the new metadata key.
Map<String, Object?> legacyToolResultView(CanonicalEvent event) => {
  'id': event.id,
  'kind': event.kind.name,
  'status': event.status.name,
  'text': event.text,
  'toolName': event.toolName,
  'toolInput': event.toolInput,
  'toolOutput': event.toolOutput,
  'toolCallId': event.toolCallId,
};

/// The live event types the pre-background Client mapper handled.
///
/// It returned `null` for every other type, so the dedicated
/// `background_result` entry is ignored instead of rendered.
const legacyKnownEventTypes = {
  'user_message',
  'text',
  'thinking',
  'thought_stream',
  'reasoning_stream',
  'thought',
  'reasoning',
  'stopped',
  'step_start',
  'tool_use',
  'tool_result',
  'tool_call',
  'final_answer',
  'plan',
  'failed_turn',
  'error',
  'context_compaction.started',
  'context_compaction.completed',
  'context_compaction.failed',
  'session.forked',
  'session_route_transition',
};

/// What the pre-background Client's mapper derived from a history row's
/// `status`: a `tool_result` row is done unless it was cancelled or errored.
String legacyHistoryStatus(Map<dynamic, dynamic> row) => switch (row['status']) {
  'cancelled' => 'cancelled',
  'error' || 'failed' => 'error',
  _ => 'done',
};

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

  test('the real Client mapper decodes the real Agent background block', () {
    final events = agentWireEvents();
    if (events == null) {
      skipMissingAgent();
      return;
    }
    final mapper = UnifiedDeviceMapper();

    final moved = mapper.mapLiveEvent(
      Map<String, dynamic>.from(events['moved'] as Map),
    );
    final plain = mapper.mapLiveEvent(
      Map<String, dynamic>.from(events['plain'] as Map),
    );

    expect(moved, isNotNull);
    expect(moved!.status, EventStatus.done);
    final background = moved.background;
    expect(background, isNotNull);
    expect(background!.state, 'running');
    expect(background.taskId, 'task-joint');
    expect(background.movedAt, DateTime.utc(2026, 12, 23, 10, 0, 30));
    expect(background.isRunning, isTrue);

    expect(plain, isNotNull);
    expect(plain!.background, isNull);
  });

  test('a real Agent history answer keeps a moved task after a reload', () {
    final events = agentWireEvents();
    if (events == null) {
      skipMissingAgent();
      return;
    }
    final history = UnifiedDeviceMapper().mapHistory(
      events['history'] as List<dynamic>,
    );
    final tasks = projectBackgroundTasks(history);
    expect(tasks, hasLength(3));

    final running = tasks.firstWhere((task) => task.taskId == 'task-joint');
    expect(running.state, BackgroundTaskState.running);
    expect(running.title, 'shell_execute');
    expect(running.toolCallId, 'call-joint');
    expect(running.movedAt, DateTime.utc(2026, 12, 23, 10, 0, 30));
    expect(running.isLive, isTrue);

    final waiting = tasks.firstWhere((task) => task.taskId == 'task-wait');
    expect(waiting.state, BackgroundTaskState.awaitingUser);
    expect(waiting.title, 'shell_execute');

    final finished = tasks.firstWhere((task) => task.taskId == 'task-done');
    expect(finished.state, BackgroundTaskState.done);
    expect(finished.title, 'shell_execute');
    expect(finished.isLive, isFalse);

    // The entry itself names the tool behind it, so a Client can draw it again
    // even when the call row is outside its loaded window.
    final finishedEntry = history.firstWhere((event) => event.isBackgroundResult);
    expect(finishedEntry.metadata?['background_tool_name'], 'shell_execute');
    expect(finishedEntry.metadata?['background_tool_arguments'], {'command': 'sleep 10'});
  });

  test('the real Client mapper decodes the live second entry', () {
    final events = agentWireEvents();
    if (events == null) {
      skipMissingAgent();
      return;
    }
    final mapper = UnifiedDeviceMapper();

    final done = mapper.mapLiveEvent(
      Map<String, dynamic>.from(events['background_result'] as Map),
    );
    expect(done, isNotNull);
    expect(done!.id, 'background:task-joint');
    expect(done.kind, EventKind.informational);
    expect(done.isBackgroundResult, isTrue);
    expect(done.backgroundTaskId, 'task-joint');
    expect(done.backgroundTaskStatus, 'done');
    expect(done.status, EventStatus.done);
    expect(done.metadata?['background_tool_name'], 'shell_execute');
    expect(done.metadata?['background_tool_arguments'], {'command': 'sleep 10'});

    final timedOut = mapper.mapLiveEvent(
      Map<String, dynamic>.from(events['background_result_timed_out'] as Map),
    );
    expect(timedOut, isNotNull);
    expect(timedOut!.backgroundTaskStatus, 'timedOut');
    expect(timedOut.status, EventStatus.error);
  });

  test('an old Client parser resolves the same fields with the block', () {
    final events = agentWireEvents();
    if (events == null) {
      skipMissingAgent();
      return;
    }
    final mapper = UnifiedDeviceMapper();
    final moved = mapper.mapLiveEvent(
      Map<String, dynamic>.from(events['moved'] as Map),
    )!;
    final plain = mapper.mapLiveEvent(
      Map<String, dynamic>.from(events['plain'] as Map),
    )!;

    expect(legacyToolResultView(moved), legacyToolResultView(plain));
  });

  test('the requests the Client sends are the ones the Agent accepts', () async {
    final events = agentWireEvents();
    if (events == null) {
      skipMissingAgent();
      return;
    }
    final socket = FakeSanadSocketService()..setConnected(true);
    addTearDown(socket.dispose);
    final gateway = SocketConversationCommandGateway(
      config: DeviceConfig(id: 'agent-1', name: 'SanadAgent'),
      controller: socket,
    );
    addTearDown(gateway.dispose);
    final store = DeviceConversationStore();
    addTearDown(store.dispose);
    final commands = ConversationCommands(
      gateway: gateway,
      conversationStore: store,
      mapper: UnifiedDeviceMapper(),
    );
    final agentCommands = events['commands'] as Map<String, dynamic>;

    Future<void> expectAccepted(
      String agentKey,
      Future<String?> Function() send,
    ) async {
      final expected = agentCommands[agentKey] as Map<String, dynamic>;
      expect(expected['accepted'], isTrue);
      expect(await send(), isNotNull);
      final sent = socket.capturedCommands.last;
      expect(sent['command'], expected['command']);
      expect(
        (sent['payload'] as Map).keys.toSet(),
        (expected['fields'] as List).toSet(),
      );
    }

    await expectAccepted(
      'background',
      () => commands.requestToolBackground(
        sessionId: 'joint-session',
        toolCallId: 'call-joint',
      ),
    );
    await expectAccepted(
      'cancel',
      () => commands.cancelToolCall(
        sessionId: 'joint-session',
        toolCallId: 'call-joint',
      ),
    );
  });

  test(
    'an old Client shows the first entry and answers its cards against the new Agent',
    () {
      final events = agentWireEvents();
      if (events == null) {
        skipMissingAgent();
        return;
      }
      final mapper = UnifiedDeviceMapper();
      final moved = mapper.mapLiveEvent(
        Map<String, dynamic>.from(events['moved'] as Map),
      )!;
      final plain = mapper.mapLiveEvent(
        Map<String, dynamic>.from(events['plain'] as Map),
      )!;

      // First entry: a reader that ignores the additive block sees the same
      // done tool result with its output, never an error or a spinner.
      final firstEntry = legacyToolResultView(moved);
      expect(firstEntry, legacyToolResultView(plain));
      expect(firstEntry['status'], 'done');
      expect(firstEntry['toolName'], 'shell_execute');
      expect(firstEntry['toolOutput'], 'partial output');
      expect(firstEntry.containsKey('background'), isFalse);

      // Second entry: its own type, never a user message, so the old reader
      // drops it without an error or a row left waiting.
      final second = events['background_result'] as Map<String, dynamic>;
      expect(second['type'], 'background_result');
      expect(legacyKnownEventTypes, isNot(contains(second['type'])));
      expect((second['payload'] as Map)['content'], isNotEmpty);

      // History: the moved row stays a done tool result for the old mapper
      // even though the durable row says running, and the machine row is
      // ignored.
      final history = (events['history'] as List<dynamic>).cast<Map>();
      final movedRow = history.firstWhere(
        (row) => row['type'] == 'tool_result' && row['tool_call_id'] == 'call-joint',
      );
      expect(movedRow['status'], 'running');
      expect(legacyHistoryStatus(movedRow), 'done');
      expect(movedRow['output'], 'partial output');
      expect(movedRow.containsKey('background'), isTrue);
      final machineRow = history.firstWhere(
        (row) => row['type'] == 'background_result',
      );
      expect(machineRow['content'], contains('Background task task-done finished.'));
      expect(legacyKnownEventTypes, isNot(contains(machineRow['type'])));

      // Cards: the old Client answer payloads still resolve on the new Agent.
      expect(events['old_client_cards'], {
        'permission': {'accepted': true, 'allowed': true},
        'question': {'accepted': true, 'answer': 'one'},
      });
    },
  );

  testWidgets(
    'a new Client hides background controls for an Agent that does not advertise them',
    (tester) async {
      final events = agentWireEvents();
      if (events == null) {
        skipMissingAgent();
        return;
      }
      final oldAgent = Capability.fromJson(
        (events['capabilities'] as Map<String, dynamic>)['old_agent'] as Map<String, dynamic>,
      );
      expect(oldAgent.backgroundCapableTools, isEmpty);

      final moved = UnifiedDeviceMapper().mapLiveEvent(
        Map<String, dynamic>.from(events['moved'] as Map),
      )!;

      Widget row(Capability capability) => MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: RightPanelOpenIntent(
            openFile: null,
            openBackgroundTasks: () {},
            child: BackgroundToolControlsScope(
              backgroundCapableTools: capability.backgroundCapableTools,
              onSendToBackground: (id) async {},
              onCancelToolCall: (id) async {},
              child: EventTile(event: moved),
            ),
          ),
        ),
      );

      // The same row with the capability advertised keeps its controls.
      await tester.pumpWidget(row(const Capability(backgroundCapableTools: {'shell_execute'})));
      expect(find.byKey(const Key('tool_background_mark_task-joint')), findsOneWidget);
      expect(find.byKey(const Key('tool_open_background_tasks_call-joint')), findsOneWidget);
      expect(find.byKey(const Key('tool_cancel_call_call-joint')), findsOneWidget);

      await tester.pumpWidget(row(oldAgent));
      expect(find.byKey(const Key('tool_open_background_tasks_call-joint')), findsNothing);
      expect(find.byKey(const Key('tool_cancel_call_call-joint')), findsNothing);
      expect(find.byKey(const Key('tool_send_to_background_call-joint')), findsNothing);

      // The right-panel plus menu hides the Background tasks entry too.
      await tester.pumpWidget(
        withRightPanelMenuScopes(
          MaterialApp(
            home: Builder(
              builder: (context) => Text(
                'available:${backgroundTasksMenuEntry().isAvailable?.call(context)}',
              ),
            ),
          ),
          deviceId: 'agent-1',
          capability: oldAgent,
        ),
      );
      expect(find.text('available:false'), findsOneWidget);
    },
  );
}
