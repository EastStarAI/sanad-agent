import 'dart:io';

import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/engine/history_healer.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:test/test.dart';

void main() {
  late Directory tempDir;
  late SessionManager sessionManager;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('history_healer_test_');
    setSanadHomeOverride(tempDir.path);
    sessionManager = SessionManager();
  });

  tearDown(() {
    SessionManager.resetForTesting();
    setSanadHomeOverride(null);
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('deferred launcher result protects unanswered tool call', () {
    final history = [
      Message(
        role: MessageRole.assistant,
        toolCalls: [
          ToolCall(
            id: 'switch-tool',
            name: 'shell_execute',
            arguments: const {},
          ),
        ],
      ),
    ];

    HistoryHealer.healHistory(
      history: history,
      sessionManager: sessionManager,
      sessionId: 'session-1',
      deferredToolCallIds: const {'switch-tool'},
    );

    expect(history, hasLength(1));
    expect(history.single.role, MessageRole.assistant);
  });

  test('genuinely abandoned unanswered tool call is marked interrupted', () {
    final session = sessionManager.createSession('test-model');
    final history = [
      Message(
        role: MessageRole.assistant,
        toolCalls: [
          ToolCall(
            id: 'abandoned-tool',
            name: 'shell_execute',
            arguments: const {},
          ),
        ],
      ),
    ];

    HistoryHealer.healHistory(
      history: history,
      sessionManager: sessionManager,
      sessionId: session.sessionId,
    );

    expect(history, hasLength(2));
    expect(history.last.role, MessageRole.tool);
    expect(history.last.toolCallId, 'abandoned-tool');
    expect(history.last.content, contains('agent stopped unexpectedly'));
    expect(history.last.content, isNot(contains('cancelled by user')));
    expect(history.last.metadata?['reason'], 'daemon_interrupted');
  });

  test('active executing tool is preserved for restart reconciliation', () {
    final session = sessionManager.createSession('test-model');
    final history = [
      Message(
        role: MessageRole.assistant,
        toolCalls: [
          ToolCall(
            id: 'active-shell',
            name: 'shell_execute',
            arguments: const {},
          ),
        ],
      ),
    ];

    HistoryHealer.healHistory(
      history: history,
      sessionManager: sessionManager,
      sessionId: session.sessionId,
      activeToolCallIds: const {'active-shell'},
    );

    expect(history, hasLength(1));
  });

  test('extracts only requester-bound non-terminal deferred results', () {
    final now = DateTime.utc(2026, 7, 30);
    SessionWorkItem item({
      required String id,
      required SessionWorkState state,
      required String toolCallId,
      required String requesterSessionId,
      required String requesterToolCallId,
    }) {
      return SessionWorkItem(
        workItemId: id,
        sessionId: 'session-1',
        sequence: 1,
        attempt: 0,
        state: state,
        continuationMetadata: {
          'deferred_tool_results': {
            toolCallId: {
              'kind': 'sanad_dev_switch',
              'transaction_id': 'switch-1',
              'manifest_path': '/tmp/runtime-switch.json',
              'requester_session_id': requesterSessionId,
              'requester_tool_call_id': requesterToolCallId,
            },
          },
        },
        createdAt: now,
        updatedAt: now,
      );
    }

    final protected = HistoryHealer.deferredToolCallIds(
      sessionId: 'session-1',
      workItems: [
        item(
          id: 'active',
          state: SessionWorkState.running,
          toolCallId: 'switch-tool',
          requesterSessionId: 'session-1',
          requesterToolCallId: 'switch-tool',
        ),
        item(
          id: 'wrong-requester',
          state: SessionWorkState.running,
          toolCallId: 'wrong-requester-tool',
          requesterSessionId: 'session-2',
          requesterToolCallId: 'wrong-requester-tool',
        ),
        item(
          id: 'terminal',
          state: SessionWorkState.completed,
          toolCallId: 'terminal-tool',
          requesterSessionId: 'session-1',
          requesterToolCallId: 'terminal-tool',
        ),
        item(
          id: 'mismatched-tool',
          state: SessionWorkState.running,
          toolCallId: 'metadata-key',
          requesterSessionId: 'session-1',
          requesterToolCallId: 'different-tool',
        ),
      ],
    );

    expect(protected, {'switch-tool'});
  });

  test('healHistory is pure and never persists implicitly (Plan 526 R2)', () {
    final session = sessionManager.createSession('test-model');
    final sessionId = session.sessionId;
    sessionManager.saveSessionHistory(sessionId, [
      Message(
        role: MessageRole.assistant,
        toolCalls: [
          ToolCall(id: 'orphan-pure', name: 'shell_execute', arguments: const {}),
        ],
      ),
    ]);
    final before = sessionManager.db.getPersistedMessages(sessionId);
    final history = sessionManager.db.getMessages(sessionId).toList();

    HistoryHealer.healHistory(
      history: history,
      sessionManager: sessionManager,
      sessionId: sessionId,
    );

    expect(history, hasLength(2));
    expect(history.last.toolCallId, 'orphan-pure');
    final after = sessionManager.db.getPersistedMessages(sessionId);
    expect(after.map((entry) => entry.rowId), before.map((entry) => entry.rowId));
    expect(after.single.message.content, isNull);
  });

  test('healForSession reports a pending plan without writing history', () {
    final session = sessionManager.createSession('test-model');
    final sessionId = session.sessionId;
    sessionManager.saveSessionHistory(sessionId, [
      Message(
        role: MessageRole.assistant,
        toolCalls: [
          ToolCall(id: 'orphan-plan', name: 'shell_execute', arguments: const {}),
        ],
      ),
    ]);
    final before = sessionManager.db.getPersistedMessages(sessionId);
    final history = sessionManager.db.getMessages(sessionId).toList();

    final report = HistoryHealer.healForSession(
      history: history,
      sessionManager: sessionManager,
      sessionId: sessionId,
    );

    expect(report, isNull, reason: 'no trace active means no report');
    expect(history, hasLength(1));
    final after = sessionManager.db.getPersistedMessages(sessionId);
    expect(after.map((entry) => entry.rowId), before.map((entry) => entry.rowId));
    expect(after.single.message.toolCalls, hasLength(1));
  });

  test('mid-history heal is persisted once and keeps every other row '
      '(Task 117 D2)', () {
    final session = sessionManager.createSession('test-model');
    final sessionId = session.sessionId;
    sessionManager.saveSessionHistory(sessionId, [
      Message(
        role: MessageRole.user,
        content: 'u1',
        metadata: const {'request_id': 'r1'},
      ),
      Message(
        role: MessageRole.assistant,
        toolCalls: [
          ToolCall(id: 'orphan', name: 'shell_execute', arguments: const {}),
        ],
      ),
      Message(
        role: MessageRole.user,
        content: 'u2',
        metadata: const {'request_id': 'r2'},
      ),
      Message(role: MessageRole.assistant, content: 'a2'),
    ]);
    final before = sessionManager.db.getPersistedMessages(sessionId);

    final loaded = sessionManager.db.getMessages(sessionId).toList();
    HistoryHealer.healHistory(
      history: loaded,
      sessionManager: sessionManager,
      sessionId: sessionId,
    );
    // Direct callers own persistence; the healer itself never writes.
    sessionManager.saveSessionHistory(sessionId, loaded);

    final healed = sessionManager.db.getPersistedMessages(sessionId);
    expect(healed, hasLength(5));
    expect(healed[2].message.toolCallId, 'orphan');
    expect(healed[2].message.metadata?['reason'], 'daemon_interrupted');
    expect(healed[0].rowId, before[0].rowId);
    expect(healed[1].rowId, before[1].rowId);
    expect(
      healed.skip(3).map((entry) => entry.message.metadata?['message_id']),
      before.skip(2).map((entry) => entry.message.metadata?['message_id']),
    );

    // A reload finds no orphan, so nothing is healed or rewritten again.
    final reloaded = sessionManager.db.getMessages(sessionId).toList();
    HistoryHealer.healHistory(
      history: reloaded,
      sessionManager: sessionManager,
      sessionId: sessionId,
    );
    expect(reloaded, hasLength(5));
    expect(
      sessionManager.db.getPersistedMessages(sessionId).map((e) => e.rowId),
      healed.map((e) => e.rowId),
    );
  });
}
