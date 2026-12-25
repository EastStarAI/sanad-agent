/// Plan 252cd: the runner owns the machine entry row. Appending is idempotent
/// by message_id across a crash retry and a differing payload is rewritten in
/// place instead of adding a second row.
library;

import 'dart:io';

import 'package:get_it/get_it.dart';
import 'package:sanad_agent/capabilities/models/tool_schema.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/models/agent_response.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:test/test.dart';

class _NoopAdapter implements LLMAdapter {
  @override
  Future<int> getContextLimit([String? modelOverride]) async => 4096;

  @override
  Future<List<ModelOption>> getAvailableModels() async => const [];

  @override
  Future<AgentResponse> generateResponse(
    List<Message> history, {
    List<ToolSchema>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async => throw UnimplementedError();

  @override
  Stream<AgentResponse> generateStream(
    List<Message> history, {
    List<ToolSchema>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) => throw UnimplementedError();
}

Message _machineEntry(String messageId, String content) => Message(
  role: MessageRole.user,
  content: content,
  metadata: {
    'message_id': messageId,
    MessageHistoryIdentity.originKindKey:
        MessageHistoryIdentity.backgroundResultOriginKind,
  },
);

void main() {
  late Directory tempDir;
  late AgentStateDatabase stateDb;
  late SessionManager sessionManager;
  late ToolsRegistry registry;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('sanad_machine_entry_');
    Directory(
      '${tempDir.path}${Platform.pathSeparator}memories',
    ).createSync(recursive: true);
    setSanadHomeOverride(tempDir.path);
    stateDb = AgentStateDatabase.inMemory();
    GetIt.I.registerSingleton<AgentStateDatabase>(stateDb);
    sessionManager = SessionManager();
    registry = ToolsRegistry();
  });

  tearDown(() {
    GetIt.I.reset();
    SessionManager.resetForTesting();
    stateDb.dispose();
    setSanadHomeOverride(null);
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  test(
    'append is idempotent by message_id and rewrites a differing payload',
    () async {
      final runner = AgentRunner(_NoopAdapter(), registry, sessionManager);
      List<Message> entries() => runner.history
          .where(
            (row) => row.metadata?['message_id'] == 'background:task-1',
          )
          .toList();

      await runner.appendMachineEntry(_machineEntry('background:task-1', 'a'));
      expect(entries(), hasLength(1));
      expect(MessageHistoryIdentity.isRootUser(entries().single), isFalse);

      // A crash retry of the same delivery finds the same identity.
      await runner.appendMachineEntry(_machineEntry('background:task-1', 'a'));
      expect(entries(), hasLength(1));

      await runner.appendMachineEntry(_machineEntry('background:task-1', 'b'));
      expect(entries(), hasLength(1));
      expect(entries().single.content, 'b');

      // The model reads it as untrusted tool output, while the canonical row
      // keeps the plain result text.
      final projected = runner.buildEffectiveHistory().singleWhere(
        (row) => row.metadata?['message_id'] == 'background:task-1',
      );
      expect(
        projected.content,
        contains(MessageHistoryIdentity.machineEntryOpen),
      );
      expect(projected.content, contains('b'));
      expect(runner.history.single.content, 'b');

      // The row is durable: a fresh runner of the same session reads one row.
      final reloaded = AgentRunner(
        _NoopAdapter(),
        registry,
        sessionManager,
        existingSessionId: runner.sessionId,
      );
      final reloadedEntries = reloaded.history
          .where(
            (row) => row.metadata?['message_id'] == 'background:task-1',
          )
          .toList();
      expect(reloadedEntries, hasLength(1));
      expect(reloadedEntries.single.content, 'b');
    },
  );
}
