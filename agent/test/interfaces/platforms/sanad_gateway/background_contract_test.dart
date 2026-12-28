import 'dart:io';

import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/registry/tool_group_store.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/registry/toolsets.dart';
import 'package:sanad_agent/capabilities/tools/system/shell_execute_tool.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities_loader.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:test/test.dart';

class _EmptyWorkspaceRuntimeService extends LocalWorkspaceRuntimeService {
  _EmptyWorkspaceRuntimeService({required super.sanadHomePath});

  @override
  Future<List<Map<String, dynamic>>> searchSlashCommands({
    String? query,
    String? workspaceId,
  }) async => const [];
}

void main() {
  group('background capability', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('background-contract');
    });

    tearDown(() async {
      if (getIt.isRegistered<ToolsRegistry>()) {
        await getIt.unregister<ToolsRegistry>();
      }
      if (getIt.isRegistered<LocalWorkspaceRuntimeService>()) {
        await getIt.unregister<LocalWorkspaceRuntimeService>();
      }
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test('a new Agent advertises every background-capable tool name', () async {
      getIt.registerSingleton<LocalWorkspaceRuntimeService>(
        _EmptyWorkspaceRuntimeService(sanadHomePath: tempDir.path),
      );
      final tools = ToolsRegistry()
        ..registerTool(ShellExecuteTool(workspacePath: tempDir.path));
      getIt.registerSingleton<ToolsRegistry>(tools);

      final capabilities = await loadSanadCapabilities();

      expect(capabilities.toJson()['capabilities']['background_tools_v1'], {
        'version': 1,
        'tools': ['shell_execute', 'system_ask_user', 'system_request_secret'],
      });
    });

    test('a production-shaped daemon registry still advertises the capable tool',
        () async {
      getIt.registerSingleton<LocalWorkspaceRuntimeService>(
        _EmptyWorkspaceRuntimeService(sanadHomePath: tempDir.path),
      );
      // The daemon registry holds only core tools: the turn's workspace tools
      // live in each session's registry copy.
      final tools = ToolsRegistry()..registerTools(Toolsets.coreTools);
      getIt.registerSingleton<ToolsRegistry>(tools);

      final capabilities = await loadSanadCapabilities();
      final block =
          capabilities.toJson()['capabilities']['background_tools_v1'] as Map;
      final advertised = (block['tools'] as List).cast<String>();
      final shell = ShellExecuteTool(workspacePath: tempDir.path);

      expect(shell.backgroundCapable, isTrue);
      expect(
        advertised,
        contains(shell.schema.name),
        reason: 'every background-capable tool is advertised',
      );
    });

    test('the background group switched off stops advertising background tools', () async {
      getIt.registerSingleton<LocalWorkspaceRuntimeService>(
        _EmptyWorkspaceRuntimeService(sanadHomePath: tempDir.path),
      );
      final store = ToolGroupStore(
        settings: SanadSettingsStore(homeDirectoryPath: tempDir.path),
      );
      await store.setGlobalGroup('background_tasks', enabled: false);

      final capabilities = await loadSanadCapabilities();

      expect(
        (capabilities.toJson()['capabilities'] as Map).containsKey(
          'background_tools_v1',
        ),
        isFalse,
      );
    });

    test('an old Agent without the capability stays readable', () {
      final payload = AgentCapabilities(displayName: 'Old Agent').toJson();

      expect(
        payload['capabilities'].containsKey('background_tools_v1'),
        isFalse,
      );
      expect(payload['protocol_version'], 'v1');
    });
  });

  group('background wire block', () {
    BackgroundToolTask task() => BackgroundToolTask(
      taskId: 'task-252gj',
      sessionId: 'session-252gj',
      toolCallId: 'call-252gj',
      toolName: 'shell_execute',
      runId: 'run-252gj',
      generation: 1,
      cancellationScope: RunCancellationScope(
        sessionId: 'session-252gj',
        runId: 'run-252gj',
        workItemId: 'work-252gj',
        generation: 1,
      ),
      startedAt: DateTime.utc(2026, 12, 23, 10),
    );

    test('the producer writes exactly the documented block shape', () {
      final running = task();
      final foreground = running.toEventBlock();

      expect(foreground.keys.toSet().difference(BackgroundToolWire.keys), isEmpty);
      expect(
        foreground.keys.toSet(),
        containsAll(BackgroundToolWire.requiredKeys),
      );

      running
        ..movedAt = DateTime.utc(2026, 12, 23, 10, 0, 30)
        ..deadlineAt = DateTime.utc(2026, 12, 23, 11);
      final moved = running.toEventBlock();

      expect(moved.keys.toSet(), BackgroundToolWire.keys);
      expect(moved[BackgroundToolWire.state], 'running');
      expect(moved[BackgroundToolWire.taskId], 'task-252gj');
      expect(
        moved[BackgroundToolWire.movedAt],
        '2026-12-23T10:00:30.000Z',
      );
      expect(moved[BackgroundToolWire.deadlineAt], '2026-12-23T11:00:00.000Z');
    });

    test('the block survives the canonical JSON round trip', () {
      final produced = CanonicalEvent(
        type: 'tool_result',
        payload: {'status': 'done', 'background': task().toEventBlock()},
        sessionId: 'session-252gj',
      );

      final decoded = CanonicalEvent.fromJson(produced.toJson());

      expect(decoded.type, 'tool_result');
      expect(decoded.payload['status'], 'done');
      expect(decoded.payload[BackgroundToolWire.key], {
        'state': 'running',
        'task_id': 'task-252gj',
      });
    });
  });
}
