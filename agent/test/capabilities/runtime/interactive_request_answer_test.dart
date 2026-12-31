/// Task 849: the message the model reads after a permission, question or
/// secret request states what the user did, names the request, never a value,
/// and reads the same whether the answer came immediately, from a background
/// call, or from a restart.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mockito/mockito.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/permissions/workspace_policy_store.dart';
import 'package:sanad_agent/capabilities/runtime/interactive_request_answer.dart';
import 'package:sanad_agent/capabilities/runtime/interactive_user_input.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/capabilities/runtime/runtime_context_builder.dart';
import 'package:sanad_agent/capabilities/runtime/tool_builders/ask_user_tool.dart';
import 'package:sanad_agent/capabilities/secrets/secret_acquisition.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/skills/skill_load_service.dart';
import 'package:sanad_agent/capabilities/skills/skill_registry.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/runtime/machine_entry_appender.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/runtime/background_result_delivery.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/permission_decision_validation.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_checkpoint_store.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_resume_service.dart';
import 'package:test/test.dart';

import '../../interfaces/interfaces_test.mocks.dart';
import '../../support/isolated_sanad_test_home.dart';
import '../../support/memory_workspace_policy_store.dart';

/// One kind x outcome row of the owner contract.
typedef _AnswerCase = ({
  String name,
  String toolName,
  Map<String, dynamic> arguments,
  Map<String, dynamic> decision,
  bool? timedOut,
  InteractiveRequestOutcome outcome,
  String text,
  bool isError,
  bool reachesModel,
});

const _shellArguments = {'command': 'rm -rf build'};
const _twoQuestions = {
  'questions': [
    {'question': 'Which database?', 'options': ['a', 'b', 'c']},
    {'question': 'Which port?', 'options': ['a', 'b', 'c']},
  ],
};

String _skippedJson(List<String> fields) => jsonEncode({
  'status': 'skipped',
  'fields': fields,
  'message': 'The user did not provide: ${fields.join(', ')}.',
});

/// The second-entry writer, recording what the delivery appended.
class _RecordingAppender implements MachineEntryAppender {
  final List<Message> rows = [];

  @override
  Future<void> appendMachineEntry(Message message) async => rows.add(message);
}

String _timedOutSecretJson(List<String> fields) => jsonEncode({
  'status': 'timed_out',
  'fields': fields,
  'message':
      'The user did not provide ${fields.join(', ')} before the time limit.',
});

final List<_AnswerCase> _answerCases = [
  (
    name: 'permission deny names the command and says it did not run',
    toolName: 'shell_execute',
    arguments: _shellArguments,
    decision: {'allowed': false},
    timedOut: null,
    outcome: InteractiveRequestOutcome.denied,
    text:
        'User denied permission for tool shell_execute.\n'
        'Command: "rm -rf build"\n'
        'The command did not run.',
    isError: true,
    reachesModel: true,
  ),
  (
    name: 'permission deny keeps the user comment',
    toolName: 'shell_execute',
    arguments: _shellArguments,
    decision: {'allowed': false, 'comment': 'too dangerous'},
    timedOut: null,
    outcome: InteractiveRequestOutcome.denied,
    text:
        'User denied permission for tool shell_execute.\n'
        'Command: "rm -rf build"\n'
        'The command did not run.\n'
        'User comment: too dangerous',
    isError: true,
    reachesModel: true,
  ),
  (
    name: 'permission deny without a command names the tool',
    toolName: 'system_other',
    arguments: const <String, dynamic>{},
    decision: {'allowed': false},
    timedOut: null,
    outcome: InteractiveRequestOutcome.denied,
    text: 'User denied permission for tool system_other.\nThe tool did not run.',
    isError: true,
    reachesModel: true,
  ),
  (
    name: 'permission skip is not a deny',
    toolName: 'shell_execute',
    arguments: _shellArguments,
    decision: {'allowed': false, 'decision': 'skip'},
    timedOut: null,
    outcome: InteractiveRequestOutcome.skipped,
    text:
        'User skipped permission for tool shell_execute.\n'
        'Command: "rm -rf build"\n'
        'The command did not run.',
    isError: true,
    reachesModel: true,
  ),
  (
    name: 'permission skip is accepted from the boolean field',
    toolName: 'shell_execute',
    arguments: _shellArguments,
    decision: {'allowed': false, 'skipped': true},
    timedOut: null,
    outcome: InteractiveRequestOutcome.skipped,
    text:
        'User skipped permission for tool shell_execute.\n'
        'Command: "rm -rf build"\n'
        'The command did not run.',
    isError: true,
    reachesModel: true,
  ),
  (
    name: 'permission allow leaves nothing to tell the model',
    toolName: 'shell_execute',
    arguments: _shellArguments,
    decision: {'allowed': true},
    timedOut: null,
    outcome: InteractiveRequestOutcome.allowed,
    text: '',
    isError: false,
    reachesModel: false,
  ),
  (
    name: 'permission timeout is not a deny',
    toolName: 'shell_execute',
    arguments: _shellArguments,
    decision: {'cancelled': true, 'allowed': false},
    timedOut: true,
    outcome: InteractiveRequestOutcome.timedOut,
    text:
        'The permission request for tool shell_execute timed out.\n'
        'Command: "rm -rf build"\n'
        'The command did not run.',
    isError: true,
    reachesModel: true,
  ),
  (
    name: 'permission cancel keeps the legacy text',
    toolName: 'shell_execute',
    arguments: _shellArguments,
    decision: {'cancelled': true, 'allowed': false},
    timedOut: null,
    outcome: InteractiveRequestOutcome.cancelled,
    text: InteractiveRequestAnswer.cancelledText,
    isError: true,
    reachesModel: true,
  ),
  (
    name: 'question answer is canonical and names the question',
    toolName: 'system_ask_user',
    arguments: {
      'questions': [
        {'question': 'Which database?', 'options': ['a', 'b', 'c']},
      ],
    },
    decision: {'answer': 'Postgres'},
    timedOut: null,
    outcome: InteractiveRequestOutcome.answered,
    text: '[{"question":"Which database?","answer":"Postgres"}]',
    isError: false,
    reachesModel: true,
  ),
  (
    name: 'question answer keeps every question/answer pair',
    toolName: 'system_ask_user',
    arguments: _twoQuestions,
    decision: {
      'answer':
          '[{"question":"Which database?","answer":"Postgres"},'
          '{"question":"Which port?","answer":"5432"}]',
    },
    timedOut: null,
    outcome: InteractiveRequestOutcome.answered,
    text:
        '[{"question":"Which database?","answer":"Postgres"},'
        '{"question":"Which port?","answer":"5432"}]',
    isError: false,
    reachesModel: true,
  ),
  (
    name: 'question answer fills a missing question from the request',
    toolName: 'system_ask_user',
    arguments: {
      'questions': [
        {'question': 'Which database?', 'options': ['a', 'b', 'c']},
      ],
    },
    decision: {
      'answer': '[{"answer":"Postgres"}]',
    },
    timedOut: null,
    outcome: InteractiveRequestOutcome.answered,
    text: '[{"question":"Which database?","answer":"Postgres"}]',
    isError: false,
    reachesModel: true,
  ),
  (
    name: 'question skip names every question',
    toolName: 'system_ask_user',
    arguments: _twoQuestions,
    decision: {'answer': 'user skipped this questions'},
    timedOut: null,
    outcome: InteractiveRequestOutcome.skipped,
    text:
        'The user skipped the questions "Which database?"; "Which port?".',
    isError: false,
    reachesModel: true,
  ),
  (
    name: 'question skip is accepted from the boolean field',
    toolName: 'system_ask_user',
    arguments: _twoQuestions,
    decision: {'answer': 'not needed', 'skipped': true},
    timedOut: null,
    outcome: InteractiveRequestOutcome.skipped,
    text:
        'The user skipped the questions "Which database?"; "Which port?".',
    isError: false,
    reachesModel: true,
  ),
  (
    name: 'question timeout is not a skip',
    toolName: 'system_ask_user',
    arguments: {
      'questions': [
        {'question': 'Which database?', 'options': ['a', 'b', 'c']},
      ],
    },
    decision: {'answer': 'user skipped this question', 'cancelled': true},
    timedOut: true,
    outcome: InteractiveRequestOutcome.timedOut,
    text:
        'The question "Which database?" timed out; the user did not answer.',
    isError: true,
    reachesModel: true,
  ),
  (
    name: 'question cancel keeps the legacy text',
    toolName: 'system_ask_user',
    arguments: _twoQuestions,
    decision: {'answer': 'x', 'cancelled': true},
    timedOut: null,
    outcome: InteractiveRequestOutcome.cancelled,
    text: InteractiveRequestAnswer.cancelledText,
    isError: false,
    reachesModel: true,
  ),
  (
    name: 'secret stored keeps the status contract',
    toolName: 'system_request_secret',
    arguments: {
      'fields': [
        {'name': 'API_KEY'},
      ],
    },
    decision: {
      'secret_outcome': 'stored',
      'secret_names': ['API_KEY'],
    },
    timedOut: null,
    outcome: InteractiveRequestOutcome.answered,
    text: jsonEncode({
      'status': 'stored',
      'secrets': ['API_KEY'],
      'usage':
          'Pass these names in shell_execute "secrets" to use them. '
          'Values are never shown to you.',
    }),
    isError: false,
    reachesModel: true,
  ),
  (
    name: 'secret skip names the requested fields',
    toolName: 'system_request_secret',
    arguments: {
      'fields': [
        {'name': 'API_KEY'},
        {'name': 'DB_URL'},
      ],
    },
    decision: {'secret_outcome': 'skipped'},
    timedOut: null,
    outcome: InteractiveRequestOutcome.skipped,
    text: _skippedJson(['API_KEY', 'DB_URL']),
    isError: false,
    reachesModel: true,
  ),
  (
    name: 'secret timeout is not a skip',
    toolName: 'system_request_secret',
    arguments: {
      'fields': [
        {'name': 'API_KEY'},
      ],
    },
    decision: {'secret_outcome': 'skipped'},
    timedOut: true,
    outcome: InteractiveRequestOutcome.timedOut,
    text: _timedOutSecretJson(['API_KEY']),
    isError: true,
    reachesModel: true,
  ),
  (
    name: 'secret failed is an error result',
    toolName: 'system_request_secret',
    arguments: {
      'fields': [
        {'name': 'API_KEY'},
      ],
    },
    decision: {'secret_outcome': 'failed'},
    timedOut: null,
    outcome: InteractiveRequestOutcome.answered,
    text: jsonEncode({
      'status': 'failed',
      'message':
          'The secret was not saved in the Agent vault. '
          'Ask the user to provide it again.',
    }),
    isError: true,
    reachesModel: true,
  ),
  (
    name: 'secret not confirmed is an error result',
    toolName: 'system_request_secret',
    arguments: {
      'fields': [
        {'name': 'API_KEY'},
      ],
    },
    decision: {'secret_outcome': 'not_saved'},
    timedOut: null,
    outcome: InteractiveRequestOutcome.answered,
    text: jsonEncode({
      'status': 'not_confirmed',
      'message':
          'The secret could not be confirmed as saved. '
          'Ask the user to provide it again.',
    }),
    isError: true,
    reachesModel: true,
  ),
  (
    name: 'secret cancel keeps the legacy text',
    toolName: 'system_request_secret',
    arguments: {
      'fields': [
        {'name': 'API_KEY'},
      ],
    },
    decision: {'cancelled': true, 'allowed': false},
    timedOut: null,
    outcome: InteractiveRequestOutcome.cancelled,
    text: InteractiveRequestAnswer.cancelledText,
    isError: false,
    reachesModel: true,
  ),
];

/// A bridge whose card decision the test completes.
class _CardBridge extends PlatformRuntimeBridge {
  final Completer<Map<String, dynamic>> decision = Completer();
  final Completer<void> started = Completer();
  final List<String> cancelledRequestIds = [];

  @override
  Future<Map<String, dynamic>> requestToolPermission({
    required String sessionId,
    required Map<String, dynamic> payload,
    Duration timeout = const Duration(seconds: 60),
  }) {
    if (!started.isCompleted) started.complete();
    return decision.future;
  }

  @override
  bool cancelPermissionRequest({
    required String requestId,
    String? sessionId,
    String outcome = 'cancelled',
  }) {
    cancelledRequestIds.add(requestId);
    if (!decision.isCompleted) {
      decision.complete({
        'cancelled': true,
        'allowed': false,
        'outcome': outcome,
      });
    }
    return true;
  }
}

class _MemoryCheckpointStore extends SuspendedCheckpointStore {
  final Map<String, SuspendedCheckpoint> byRequestId = {};

  @override
  Future<void> save(SuspendedCheckpoint checkpoint) async {
    byRequestId[checkpoint.requestId] = checkpoint;
  }

  @override
  Future<SuspendedCheckpoint?> getByRequestId(String requestId) async =>
      byRequestId[requestId];

  @override
  Future<void> updateStatus({
    required String requestId,
    required String status,
  }) async {
    final current = byRequestId[requestId];
    if (current == null) return;
    byRequestId[requestId] = current.copyWith(
      status: status,
      updatedAt: DateTime.now(),
    );
  }

  @override
  Future<bool> claimDecision({
    required String requestId,
    required String status,
    Map<String, dynamic>? resolvedDecision,
  }) async {
    final current = byRequestId[requestId];
    if (current == null || current.status != status) return false;
    byRequestId[requestId] = current.copyWith(
      status: 'decision_ready',
      resolvedDecision: resolvedDecision,
      updatedAt: DateTime.now(),
    );
    return true;
  }

  @override
  Future<void> deleteByRequestId(String requestId) async {
    byRequestId.remove(requestId);
  }
}

class _NoopMcpRuntimeManager extends McpRuntimeManager {
  @override
  Future<List<LocalToolSpec>> listToolSpecs({String? workspacePath}) async =>
      const [];
}

void main() {
  useIsolatedSanadTestHome();

  group('the one text owner', () {
    for (final testCase in _answerCases) {
      test(testCase.name, () {
        final answer = InteractiveRequestAnswer.forDecision(
          toolName: testCase.toolName,
          arguments: testCase.arguments,
          decision: testCase.decision,
          timedOut: testCase.timedOut,
        );
        expect(answer.outcome, testCase.outcome);
        expect(answer.text, testCase.text);
        expect(answer.isError, testCase.isError);
        expect(answer.reachesModel, testCase.reachesModel);
        if (answer.reachesModel) {
          expect(answer.resultText, isNotEmpty);
        }
      });
    }

    test('a secret value never reaches any text', () {
      const value = 'sk-live-super-secret-value';
      final answer = InteractiveRequestAnswer.forDecision(
        toolName: 'system_request_secret',
        arguments: {
          'fields': [
            {'name': 'API_KEY'},
          ],
        },
        decision: {
          'secret_outcome': 'stored',
          'secret_names': ['API_KEY'],
          'secret_values': {'API_KEY': value},
        },
      );
      expect(answer.text, isNot(contains(value)));
      expect(answer.resultText, isNot(contains(value)));
    });

    test('a persisted decision marker carries the timeout', () {
      final fromMarker = InteractiveRequestAnswer.forDecision(
        toolName: 'system_ask_user',
        arguments: _twoQuestions,
        decision: {'answer': 'x', 'outcome': 'timed_out'},
      );
      expect(fromMarker.outcome, InteractiveRequestOutcome.timedOut);
      expect(fromMarker.text, contains('timed out'));
    });

    test('request text is bounded before it is quoted', () {
      final longCommand = 'echo ${'x' * 1000}';
      final answer = InteractiveRequestAnswer.forDecision(
        toolName: 'shell_execute',
        arguments: {'command': longCommand},
        decision: {'allowed': false},
      );
      expect(answer.text, contains('Command: "echo '));
      expect(answer.text, isNot(contains('x' * 500)));
      expect(answer.text.length, lessThan(longCommand.length));
    });

    test('a quote or newline in the request cannot close its quotation', () {
      const command = 'echo "hi"\nrm -rf build`';
      final answer = InteractiveRequestAnswer.forDecision(
        toolName: 'shell_execute',
        arguments: {'command': command},
        decision: {'allowed': false},
      );
      expect(answer.text, contains('Command: ${jsonEncode(command)}'));
      expect(answer.text, isNot(contains('echo "hi"\nrm')));
    });

    test('every request echo is cut on a whole character', () {
      const limit = InteractiveRequestAnswer.maxRequestTextLength;
      String quotedRequest(String command) {
        final text = InteractiveRequestAnswer.forDecision(
          toolName: 'shell_execute',
          arguments: {'command': command},
          decision: const {'allowed': false},
        ).text;
        final line = text
            .split('\n')
            .firstWhere((line) => line.startsWith('Command: '));
        return jsonDecode(line.substring('Command: '.length)) as String;
      }

      // An astral character straddles the cut: it must be dropped whole, never
      // split into a lone surrogate.
      expect(
        quotedRequest('${'a' * (limit - 1)}😀tail'),
        '${'a' * (limit - 1)}...',
      );
      // A backslash exactly at the cut stays one character and stays escaped
      // inside the quotation.
      expect(quotedRequest('${'a' * (limit - 1)}\\x'), '${'a' * (limit - 1)}\\...');

      // An answered result echoes its question label through the same bound.
      final answered = InteractiveRequestAnswer.forDecision(
        toolName: 'system_ask_user',
        arguments: {
          'questions': [
            {'question': 'q' * 1000},
          ],
        },
        decision: const {'answer': 'yes'},
      ).text;
      final pair = (jsonDecode(answered) as List).single as Map;
      expect(pair['question'], '${'q' * limit}...');
    });

    test('a long name list keeps whole names and states the rest', () {
      const limit = InteractiveRequestAnswer.maxRequestTextLength;
      final names = [
        for (var i = 0; i < 10; i++) 'field_${'$i'.padLeft(2, '0')}${'x' * 56}',
      ];
      final fields = [
        for (final name in names) {'name': name},
      ];

      void expectBudgeted(String text, String key) {
        final result = jsonDecode(text) as Map<String, dynamic>;
        final kept = (result[key] as List).cast<String>();
        expect(kept, names.take(5), reason: 'six names would exceed 400');
        expect(jsonEncode(kept).length, lessThanOrEqualTo(limit));
        expect(result['omitted_count'], names.length - kept.length);
      }

      expectBudgeted(
        InteractiveRequestAnswer.forDecision(
          toolName: 'system_request_secret',
          arguments: {'fields': fields},
          decision: const {'cancelled': true},
          timedOut: true,
        ).text,
        'fields',
      );
      expectBudgeted(
        InteractiveRequestAnswer.forDecision(
          toolName: 'system_request_secret',
          arguments: {'fields': fields},
          decision: {'secret_outcome': 'stored', 'secret_names': names},
        ).text,
        'secrets',
      );
    });

    test('a skip cannot claim the allow bit', () {
      expect(
        InteractiveRequestAnswer.hasContradictoryPermissionDecision({
          'allowed': true,
          'skipped': true,
        }),
        isTrue,
      );
      expect(
        PermissionDecisionValidator.validateToolDecision({
          'allowed': true,
          'skipped': true,
        })?.errorCode,
        'CONTRADICTORY_DECISION',
      );
      expect(
        PermissionDecisionValidator.validateToolDecision({'allowed': true}),
        isNull,
      );
    });

    test('a typed question skip needs no fabricated answer', () {
      expect(
        PermissionDecisionValidator.validateClarificationDecision({
          'skipped': true,
        }),
        isNull,
      );
      expect(
        PermissionDecisionValidator.validateClarificationDecision({
          'answer': '',
        })?.errorCode,
        'INVALID_ANSWER',
      );
    });

    test('a string-valued questions request still names its question', () {
      final answer = InteractiveRequestAnswer.forDecision(
        toolName: 'system_ask_user',
        arguments: {'questions': 'Which file?'},
        decision: {'answer': 'README.md'},
      );
      expect(answer.text, '[{"question":"Which file?","answer":"README.md"}]');
    });

    test('an untyped secret skip keeps the known field names', () {
      final answer = InteractiveRequestAnswer.forDecision(
        toolName: 'system_request_secret',
        arguments: {
          'fields': [
            {'name': 'API_KEY'},
          ],
        },
        decision: {'allowed': false},
      );
      expect(answer.text, contains('API_KEY'));
    });

    test('a permission skip is a valid decision and an old deny is too', () {
      expect(
        PermissionDecisionValidator.validateToolDecision({
          'allowed': false,
          'decision': 'skip',
        }),
        isNull,
      );
      expect(
        PermissionDecisionValidator.validateToolDecision({
          'allowed': false,
          'decision': 'deny',
        }),
        isNull,
      );
      expect(
        PermissionDecisionValidator.validateToolDecision({
          'allowed': true,
          'decision': 'skip',
        })?.errorCode,
        'CONTRADICTORY_DECISION',
      );
    });
  });

  group('the live permission path', () {
    late Directory tempDir;
    late Directory workspaceDir;
    late MemoryWorkspacePolicyStore store;
    late _CardBridge bridge;
    late _MemoryCheckpointStore checkpoints;
    late PermissionManager manager;
    late LocalToolSpec shellTool;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('answer-live-permission');
      workspaceDir = Directory('${tempDir.path}/workspace')
        ..createSync(recursive: true);
      store = MemoryWorkspacePolicyStore();
      store.bind(workspaceDir.path, workspaceDir.path);
      bridge = _CardBridge();
      checkpoints = _MemoryCheckpointStore();
      manager = PermissionManager(
        policyStore: store,
        platformRuntimeBridge: bridge,
        checkpointStore: checkpoints,
      );
      shellTool = const LocalToolSpec(
        name: 'shell_execute',
        displayName: 'Shell Execute',
        description: 'Run a shell command.',
        inputSchema: {
          'type': 'object',
          'properties': {
            'command': {'type': 'string'},
          },
          'required': ['command'],
        },
        source: {'type': 'platform', 'owner': 'platform', 'id': 'local-ui'},
        category: 'system',
        workspaceRequired: true,
        approval: {
          'mode': 'default',
          'sensitive': true,
          'scope': 'workspace',
          'permission_class': 'shell',
        },
        execution: {'target': 'platform'},
      );
    });

    tearDown(() async {
      await tempDir.delete(recursive: true);
    });

    ToolContext contextFor({RunCancellationScope? scope}) => ToolContext(
      sessionId: 'live-permission-session',
      toolCallId: 'live-permission-call',
      cancellationScope: scope,
      metadata: {
        'workspace': {
          'id': workspaceDir.path,
          'name': 'workspace',
          'path': workspaceDir.path,
        },
      },
    );

    Future<String?> runLive(
      _AnswerCase testCase, {
      RunCancellationScope? scope,
    }) async {
      bridge.decision.complete(testCase.decision);
      try {
        await manager.ensureAuthorized(
          tool: shellTool,
          arguments: testCase.arguments,
          context: contextFor(scope: scope),
        );
        return null;
      } on ToolPermissionDeniedException catch (error) {
        return error.message;
      }
    }

    for (final testCase in _answerCases.where(
      (row) =>
          row.toolName == 'shell_execute' &&
          row.outcome != InteractiveRequestOutcome.allowed &&
          row.timedOut != true,
    )) {
      test('${testCase.name} words the same answer', () async {
        final message = await runLive(testCase);
        expect(
          'Error executing tool: Exception: $message',
          InteractiveRequestAnswer.forDecision(
            toolName: testCase.toolName,
            arguments: testCase.arguments,
            decision: testCase.decision,
            timedOut: testCase.timedOut,
          ).resultText,
        );
      });
    }

    test('a cancelled deadline is a timeout, not a deny', () async {
      final scope = RunCancellationScope(
        sessionId: 'live-permission-session',
        runId: 'run-live-permission',
        workItemId: null,
        generation: 1,
      );
      final running = manager
          .ensureAuthorized(
            tool: shellTool,
            arguments: _shellArguments,
            context: contextFor(scope: scope),
          )
          .then<String?>(
            (_) => null,
            onError: (Object error) => error is ToolPermissionDeniedException
                ? error.message
                : '$error',
          );
      await bridge.started.future;
      await scope.cancel(reason: RunCancellationReason.timeout);
      final message = await running;
      expect(message, contains('timed out'));
      expect(message, isNot(contains('User denied permission')));
    });
  });

  group('the live question and secret path', () {
    late _CardBridge bridge;
    late _MemoryCheckpointStore checkpoints;
    late InteractiveUserInput input;

    setUp(() {
      bridge = _CardBridge();
      checkpoints = _MemoryCheckpointStore();
      input = InteractiveUserInput(
        bridge: bridge,
        checkpointStore: () => checkpoints,
      );
    });

    Future<String> ask(_AnswerCase testCase) async {
      final tool = buildAskUserTool(userInput: input);
      bridge.decision.complete(testCase.decision);
      final result = await tool.executeResult(
        testCase.arguments,
        context: ToolContext(
          sessionId: 'live-question-session',
          toolCallId: 'live-question-call',
        ),
      );
      return result.displayText;
    }

    for (final testCase in _answerCases.where(
      (row) =>
          row.toolName == 'system_ask_user' &&
          row.outcome != InteractiveRequestOutcome.cancelled &&
          row.timedOut != true,
    )) {
      test('${testCase.name} words the same answer', () async {
        expect(
          await ask(testCase),
          InteractiveRequestAnswer.forDecision(
            toolName: testCase.toolName,
            arguments: testCase.arguments,
            decision: testCase.decision,
          ).text,
        );
      });
    }

    test('a question deadline is a timeout, not a skip', () async {
      final scope = RunCancellationScope(
        sessionId: 'live-question-session',
        runId: 'run-live-question',
        workItemId: null,
        generation: 1,
      );
      final tool = buildAskUserTool(userInput: input);
      final running = tool.executeResult(
        _twoQuestions,
        context: ToolContext(
          sessionId: 'live-question-session',
          toolCallId: 'live-question-call',
          cancellationScope: scope,
        ),
      );
      await bridge.started.future;
      await scope.cancel(reason: RunCancellationReason.timeout);
      await expectLater(
        running,
        throwsA(
          isA<InteractiveInputCancelled>()
              .having((error) => error.timedOut, 'timedOut', isTrue)
              .having(
                (error) => error.message,
                'message',
                contains('timed out'),
              ),
        ),
      );
    });

    test('a secret skip names its fields and never a value', () {
      const value = 'sk-live-super-secret-value';
      final decision = {
        'secret_outcome': 'skipped',
        'secret_values': {'API_KEY': value},
      };
      final result = SecretAcquisition.resultFor(
        decision,
        arguments: {
          'fields': [
            {'name': 'API_KEY'},
          ],
        },
      );
      expect(
        result.text,
        InteractiveRequestAnswer.forDecision(
          toolName: 'system_request_secret',
          arguments: {
            'fields': [
              {'name': 'API_KEY'},
            ],
          },
          decision: decision,
        ).text,
      );
      expect(result.text, contains('API_KEY'));
      expect(result.text, isNot(contains(value)));
    });
  });

  group('the restart-answer path', () {
    late AgentStateDatabase stateDb;
    late PersistedRuntimeStateRepository repo;
    late MockAgentRunner runner;
    late MockSessionManager sessions;
    late SuspendedResumeService service;
    String? capturedForcedOutput;
    bool? capturedForcedIsError;
    ToolResultErrorCode? capturedForcedErrorCode;

    setUp(() async {
      await getIt.reset();
      SessionManager.resetForTesting();
      getIt.allowReassignment = true;
      capturedForcedOutput = null;
      capturedForcedIsError = null;
      capturedForcedErrorCode = null;

      stateDb = AgentStateDatabase.inMemory();
      repo = PersistedRuntimeStateRepository(stateDb.db);
      getIt.registerSingleton<AgentStateDatabase>(stateDb);
      getIt.registerSingleton<PersistedRuntimeStateRepository>(repo);

      runner = MockAgentRunner();
      sessions = MockSessionManager();
      final sessionDb = MockSessionDB();
      when(sessions.db).thenReturn(sessionDb);
      when(sessionDb.saveSession(any)).thenReturn(null);
      when(sessions.getSessionMetadata(any)).thenReturn(null);
      when(sessions.saveSessionMetadata(any, any)).thenReturn(null);
      final durableSessions = SessionDB.fromState(stateDb);
      when(
        sessions.latestActiveDurableMessage(
          sessionId: anyNamed('sessionId'),
          role: anyNamed('role'),
          requestId: anyNamed('requestId'),
          runId: anyNamed('runId'),
        ),
      ).thenAnswer((call) {
        return durableSessions.latestActiveDurableMessage(
          sessionId: call.namedArguments[#sessionId] as String,
          role: call.namedArguments[#role] as MessageRole,
          requestId: call.namedArguments[#requestId] as String?,
          runId: call.namedArguments[#runId] as String?,
        );
      });

      when(runner.accumulatedUsage).thenReturn({
        'prompt_tokens': 0,
        'completion_tokens': 0,
        'total_tokens': 0,
      });
      when(runner.lastUsage).thenReturn({
        'prompt_tokens': 0,
        'completion_tokens': 0,
        'total_tokens': 0,
      });
      when(runner.runtimeMs).thenReturn(50);
      when(runner.activeModel).thenReturn('mock-model');
      when(runner.activeModelDisplay).thenReturn('Mock Model');
      when(runner.activeProvider).thenReturn('mock-provider');
      when(runner.currentModelStepId).thenReturn('model_step_restart');
      when(runner.getContextTokens()).thenAnswer((_) async => 100);
      when(runner.getContextUsageSnapshot()).thenAnswer((_) async => null);
      when(runner.attachMetadataToLastAssistantMessage(any)).thenReturn(null);
      when(runner.registry).thenReturn(ToolsRegistry());
      when(
        runner.beginAuthoritativeRun(
          any,
          workItemId: anyNamed('workItemId'),
          generation: anyNamed('generation'),
        ),
      ).thenReturn(null);
      when(
        runner.resumeAfterToolCall(
          toolCallId: anyNamed('toolCallId'),
          toolName: anyNamed('toolName'),
          arguments: anyNamed('arguments'),
          runtimeSystemPrompt: anyNamed('runtimeSystemPrompt'),
          forcedOutput: anyNamed('forcedOutput'),
          forcedIsError: anyNamed('forcedIsError'),
          forcedErrorCode: anyNamed('forcedErrorCode'),
          onToolEvent: anyNamed('onToolEvent'),
          onThoughtDelta: anyNamed('onThoughtDelta'),
          onReasoningDelta: anyNamed('onReasoningDelta'),
        ),
      ).thenAnswer((invocation) async* {
        capturedForcedOutput =
            invocation.namedArguments[#forcedOutput] as String?;
        capturedForcedIsError =
            invocation.namedArguments[#forcedIsError] as bool?;
        capturedForcedErrorCode =
            invocation.namedArguments[#forcedErrorCode]
                as ToolResultErrorCode?;
        yield 'continued';
      });
      when(runner.endAuthoritativeRun(any)).thenReturn(null);
      getIt.registerFactoryParam<AgentRunner, String, void>(
        (sessionId, _) => runner,
      );

      final skillRegistry = const SkillRegistry();
      final workspaceRuntimeService = LocalWorkspaceRuntimeService(
        skillRegistry: skillRegistry,
        skillLoadService: SkillLoadService(registry: skillRegistry),
      );
      getIt.registerSingleton<LocalWorkspaceRuntimeService>(
        workspaceRuntimeService,
      );
      final permissionManager = PermissionManager(
        policyStore: WorkspacePolicyStore(),
        platformRuntimeBridge: PlatformRuntimeBridge(),
        checkpointStore: SuspendedCheckpointStore(sessionManager: sessions),
      );
      getIt.registerSingleton<PermissionManager>(permissionManager);
      final runtimeCatalog = LocalRuntimeCatalog(
        workspaceRuntimeService: workspaceRuntimeService,
        permissionManager: permissionManager,
        platformRuntimeBridge: PlatformRuntimeBridge(),
        mcpRuntimeManager: _NoopMcpRuntimeManager(),
      );
      getIt.registerSingleton<LocalRuntimeCatalog>(runtimeCatalog);
      getIt.registerSingleton<RuntimeContextBuilder>(
        const RuntimeContextBuilder(skillRegistry: SkillRegistry()),
      );

      service = SuspendedResumeService(
        checkpointStore: SuspendedCheckpointStore(sessionManager: sessions),
        sessionManager: sessions,
        runtimeCatalog: runtimeCatalog,
        runtimeContextBuilder: const RuntimeContextBuilder(
          skillRegistry: SkillRegistry(),
        ),
        workspaceRuntimeService: workspaceRuntimeService,
        permissionManager: permissionManager,
        persistedState: repo,
      );
    });

    tearDown(() async {
      SessionManager.resetForTesting();
      await getIt.reset();
      stateDb.dispose();
    });

    Future<void> seed({
      required String toolName,
      required Map<String, dynamic> arguments,
      required Map<String, dynamic> decision,
      required int index,
    }) async {
      final sessionId = 'restart-session-$index';
      final requestId = 'restart-request-$index';
      final toolCallId = 'restart-call-$index';
      final now = DateTime.now().toUtc();
      stateDb.db.execute(
        'INSERT INTO sessions (session_id, model, created_at, updated_at) '
        'VALUES (?, ?, ?, ?)',
        [sessionId, 'gpt-4o', now.toIso8601String(), now.toIso8601String()],
      );
      final checkpoint = SuspendedCheckpoint(
        checkpointId: 'restart-checkpoint-$index',
        sessionId: sessionId,
        requestId: requestId,
        toolCallId: toolCallId,
        toolName: toolName,
        status: 'decision_ready',
        toolArguments: arguments,
        permissionPayload: {
          'session_id': sessionId,
          'tool_call_id': toolCallId,
          'tool': {
            'name': toolName,
            'display_name': toolName,
            'description': '',
            'input_schema': {'type': 'object'},
            'source': {'type': 'platform', 'owner': 'platform', 'id': 'ui'},
            'category': 'system',
            'workspace_required': false,
            'approval': {'mode': 'default', 'sensitive': true},
            'execution': {'target': 'local_runtime'},
          },
          'tool_input': arguments,
        },
        resolvedDecision: decision,
        createdAt: now,
        updatedAt: now,
      );
      SessionDB.fromState(stateDb).saveSuspendedCheckpoint(checkpoint);
      repo.insertWorkItem(
        SessionWorkItem(
          workItemId: 'restart-work-$index',
          sessionId: sessionId,
          requestId: 'restart-turn-$index',
          sequence: 0,
          state: SessionWorkState.waiting,
          attempt: 0,
          continuationMetadata: {
            'owner_run_id': 'restart-run-$index',
            'owner_generation': 2,
            'currently_executing_tools': [toolCallId],
          },
          createdAt: now,
          updatedAt: now,
        ),
      );
      when(sessions.getSuspendedCheckpointByRequestId(requestId))
          .thenReturn(checkpoint);
      when(sessions.deleteSuspendedCheckpointByRequestId(requestId))
          .thenAnswer((_) {
            SessionDB.fromState(
              stateDb,
            ).deleteSuspendedCheckpointByRequestId(requestId);
          });
      when(
        runner.beginAuthoritativeRun(
          'restart-run-$index',
          workItemId: 'restart-work-$index',
          generation: 2,
        ),
      ).thenReturn(null);
    }

    const restartNames = {
      'permission deny names the command and says it did not run',
      'permission skip is not a deny',
      'question answer is canonical and names the question',
      'question skip names every question',
      'secret skip names the requested fields',
    };
    var index = 0;
    for (final testCase in _answerCases.where(
      (row) => restartNames.contains(row.name),
    )) {
      test('${testCase.name} words the same answer', () async {
        final rowIndex = index++;
        await seed(
          toolName: testCase.toolName,
          arguments: testCase.arguments,
          decision: testCase.decision,
          index: rowIndex,
        );
        final resumed = await service.resumePersistedDecision(
          requestId: 'restart-request-$rowIndex',
          decision: testCase.decision,
          emitResponse: (_) async {},
        );
        expect(resumed, isTrue);
        final expected = InteractiveRequestAnswer.forDecision(
          toolName: testCase.toolName,
          arguments: testCase.arguments,
          decision: testCase.decision,
        );
        expect(capturedForcedIsError, expected.isError);
        expect(capturedForcedOutput, expected.resultText);
      });
    }

    test('a stored timeout decision resumes as the timed-out answer', () async {
      const decision = {'cancelled': true, 'outcome': 'timed_out'};
      await seed(
        toolName: 'system_ask_user',
        arguments: {
          'questions': [
            {'question': 'Which file?'},
          ],
        },
        decision: decision,
        index: 90,
      );
      final resumed = await service.resumePersistedDecision(
        requestId: 'restart-request-90',
        decision: decision,
        emitResponse: (_) async {},
      );
      expect(resumed, isTrue);
      expect(capturedForcedOutput, contains('timed out'));
      expect(capturedForcedIsError, isTrue);
      expect(capturedForcedErrorCode, ToolResultErrorCode.timedOut);
    });

    test('the background entry is byte-identical to the live and restored '
        'answers', () async {
      final cases = <({
        String toolName,
        Map<String, dynamic> arguments,
        Map<String, dynamic> decision,
        ToolResultErrorCode? errorCode,
      })>[
        (
          toolName: 'system_ask_user',
          arguments: {
            'questions': [
              {'question': 'Which file?'},
            ],
          },
          decision: const {
            'answer': '[{"question":"Which file?","answer":"src/main.dart"}]',
          },
          errorCode: null,
        ),
        (
          toolName: 'shell_execute',
          arguments: _shellArguments,
          decision: const {'allowed': false},
          errorCode: ToolResultErrorCode.permissionDenied,
        ),
      ];
      var rowIndex = 93;
      for (final row in cases) {
        final index = rowIndex++;
        await seed(
          toolName: row.toolName,
          arguments: row.arguments,
          decision: row.decision,
          index: index,
        );
        final live = InteractiveRequestAnswer.forDecision(
          toolName: row.toolName,
          arguments: row.arguments,
          decision: row.decision,
        ).resultText;
        expect(
          await service.resumePersistedDecision(
            requestId: 'restart-request-$index',
            decision: row.decision,
            emitResponse: (_) async {},
          ),
          isTrue,
        );
        expect(capturedForcedOutput, live, reason: 'restore == live');

        final sessionId = 'restart-session-$index';
        final taskId = 'parity-task-$index';
        repo.backgroundTasks.insertTask(
          BackgroundToolTaskRecord(
            taskId: taskId,
            sessionId: sessionId,
            toolCallId: 'restart-call-$index',
            toolName: row.toolName,
            runId: 'restart-run-$index',
            generation: 2,
            status: BackgroundToolTaskStatus.done,
            movedAt: DateTime.utc(2026, 12, 23),
            createdAt: DateTime.utc(2026, 12, 23),
            updatedAt: DateTime.utc(2026, 12, 23),
          ),
        );
        final appender = _RecordingAppender();
        final delivery = BackgroundResultDeliveryService(
          repository: () => repo.backgroundTasks,
          serializeOperation: <T>(String session, Future<T> Function() action) =>
              action(),
          runnerFor: (_) => appender,
          activeRunnerFor: (_) => null,
          isSessionBusy: (_) => false,
          isCompacting: (_) => false,
          hasQueued: (_) => false,
          drainQueue: (_) {},
          startWake: (_, _, _) async {},
          retryAfterCompaction: (_, _) {},
        );
        delivery.onTaskSettled(
          BackgroundToolTask(
            taskId: taskId,
            sessionId: sessionId,
            toolCallId: 'restart-call-$index',
            toolName: row.toolName,
            runId: 'restart-run-$index',
            generation: 2,
            cancellationScope: RunCancellationScope(
              sessionId: sessionId,
              runId: 'restart-run-$index',
              workItemId: null,
              generation: 2,
            ),
            startedAt: DateTime.utc(2026, 12, 23),
            arguments: row.arguments,
          ),
          ToolExecutionResult.text(
            live,
            isError: row.errorCode != null,
            errorCode: row.errorCode,
          ),
          BackgroundToolTaskStatus.done,
        );
        await delivery.retry(sessionId);
        expect(
          appender.rows.single.content,
          live,
          reason: 'the background entry is the same text, byte for byte',
        );
      }
    });

    test('a cancelled background permission wait tells the model the user '
        'cancelled the task, live and after a restart', () async {
      final live = InteractiveRequestAnswer.forDecision(
        toolName: 'shell_execute',
        arguments: _shellArguments,
        decision: const {'cancelled': true, 'allowed': false},
      );
      expect(live.outcome, InteractiveRequestOutcome.cancelled);
      expect(
        live.text,
        'The user cancelled the task; the request was not answered.',
      );
      expect(live.text, isNot(contains('denied')));
      final denied = InteractiveRequestAnswer.forDecision(
        toolName: 'shell_execute',
        arguments: _shellArguments,
        decision: const {'allowed': false},
      );
      expect(denied.outcome, InteractiveRequestOutcome.denied);
      expect(denied.text, contains('User denied permission'));

      const sessionId = 'cancel-parity-session';
      const requestId = 'cancel-parity-request';
      const toolCallId = 'cancel-parity-call';
      final now = DateTime.utc(2026, 12, 23);
      stateDb.db.execute(
        'INSERT INTO sessions (session_id, model, created_at, updated_at) '
        'VALUES (?, ?, ?, ?)',
        [sessionId, 'gpt-4o', now.toIso8601String(), now.toIso8601String()],
      );
      SessionDB.fromState(stateDb).saveSuspendedCheckpoint(
        SuspendedCheckpoint(
          checkpointId: 'cancel-parity-checkpoint',
          sessionId: sessionId,
          requestId: requestId,
          toolCallId: toolCallId,
          toolName: 'shell_execute',
          status: 'awaiting_permission',
          toolArguments: _shellArguments,
          permissionPayload: const {
            'session_id': sessionId,
            'tool_call_id': toolCallId,
            'tool_name': 'shell_execute',
            'tool_input': _shellArguments,
          },
          createdAt: now,
          updatedAt: now,
        ),
      );
      repo.backgroundTasks.insertTask(
        BackgroundToolTaskRecord(
          taskId: 'cancel-parity-task',
          sessionId: sessionId,
          toolCallId: toolCallId,
          toolName: 'shell_execute',
          runId: 'cancel-parity-run',
          generation: 2,
          status: BackgroundToolTaskStatus.awaitingUser,
          movedAt: now,
          createdAt: now,
          updatedAt: now,
        ),
      );
      final appender = _RecordingAppender();
      final delivery = BackgroundResultDeliveryService(
        repository: () => repo.backgroundTasks,
        serializeOperation: <T>(String session, Future<T> Function() action) =>
            action(),
        runnerFor: (_) => appender,
        activeRunnerFor: (_) => null,
        isSessionBusy: (_) => false,
        isCompacting: (_) => false,
        hasQueued: (_) => false,
        drainQueue: (_) {},
        startWake: (_, _, _) async {},
        retryAfterCompaction: (_, _) {},
      );
      final registry = ToolBackgroundRegistry(
        repository: repo.backgroundTasks,
        delivery: delivery,
      );

      expect(await registry.cancelToolCall(sessionId, toolCallId), isTrue);
      await delivery.retry(sessionId);

      expect(appender.rows, hasLength(1));
      expect(
        appender.rows.single.content,
        live.resultText,
        reason: 'the restored cancel reads exactly like the live cancel',
      );
      expect(appender.rows.single.content, contains('cancelled the task'));
      expect(appender.rows.single.content, isNot(contains('denied')));
      expect(
        SessionDB.fromState(
          stateDb,
        ).getSuspendedCheckpointByRequestId(requestId),
        isNull,
      );
    });

    test('a typed skip without answer text is accepted', () async {
      await seed(
        toolName: 'system_ask_user',
        arguments: _twoQuestions,
        decision: const {'skipped': true},
        index: 91,
      );
      final resumed = await service.resumePersistedDecision(
        requestId: 'restart-request-91',
        decision: const {'skipped': true},
        emitResponse: (_) async {},
      );
      expect(resumed, isTrue);
      expect(capturedForcedOutput, contains('skipped'));
    });

    test('a contradictory persisted decision never resumes', () async {
      await seed(
        toolName: 'shell_execute',
        arguments: _shellArguments,
        decision: const {'allowed': true, 'skipped': true},
        index: 92,
      );
      final resumed = await service.resumePersistedDecision(
        requestId: 'restart-request-92',
        decision: const {'allowed': true, 'skipped': true},
        emitResponse: (_) async {},
      );
      expect(resumed, isFalse);
      expect(capturedForcedOutput, isNull);
    });
  });
}
