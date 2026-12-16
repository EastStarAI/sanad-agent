library;

import 'dart:io';

import 'package:logging/logging.dart';
import 'package:mcp_client/mcp_client.dart' show Tool;
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/agent_response.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_rate_limiter.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/core/utils/turn_stage_trace.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/interfaces/runtime/local_runtime_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/turn_executor_trace.dart';
import 'package:sanad_agent/engine/runtime/runner_construction_trace.dart';
import 'package:test/test.dart';

const _userSentinel = 'SENTINEL_USER_MESSAGE_526_T2';
const _priorSentinel = 'SENTINEL_PRIOR_HISTORY_526_T2';
const _instructionSentinel = 'SENTINEL_WORKSPACE_CONTRACT_526_T2';
const _skillSentinel = 'SENTINEL_SKILL_DESCRIPTION_526_T2';
const _mcpArgSentinel = 'SENTINEL_MCP_ARGUMENT_526_T2';
const _mcpToolSentinel = 'SENTINEL_MCP_TOOL_DESCRIPTION_526_T2';
const _answerSentinel = 'SENTINEL_ASSISTANT_ANSWER_526_T2';

class _StreamingAdapter implements LLMAdapter {
  _StreamingAdapter(this.answer);

  final String answer;
  int calls = 0;

  @override
  Future<AgentResponse> generateResponse(
    List<dynamic> history, {
    List<dynamic>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async => AgentResponse(
    message: Message(role: MessageRole.assistant, content: answer),
  );

  @override
  Stream<AgentResponse> generateStream(
    List<dynamic> history, {
    List<dynamic>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async* {
    calls++;
    yield AgentResponse(
      message: Message(role: MessageRole.assistant, content: answer),
    );
  }

  @override
  Future<int> getContextLimit([String? modelOverride]) async => 1 << 20;

  @override
  Future<List<ModelOption>> getAvailableModels() async => const [];
}

class _FakeMcpClient {
  _FakeMcpClient(this.serverName);
  final String serverName;
  bool disconnected = false;

  Future<List<Tool>> listTools() async => [
    Tool(
      name: 'echo_$serverName',
      description: '$_mcpToolSentinel $serverName',
      inputSchema: const {'type': 'object'},
    ),
  ];
}

class _SlowMcpRuntimeManager extends McpRuntimeManager {
  _SlowMcpRuntimeManager({required SanadSettingsStore settingsStore})
    : super(settingsStore: settingsStore);

  List<McpServerConfig> servers = const [];
  int connectCalls = 0;

  @override
  Future<List<McpServerConfig>> listServers({String? workspacePath}) async =>
      servers;

  @override
  Future<({dynamic client, String? error})> connectToClient(
    McpServerConfig config, {
    Map<String, String>? resolvedHeaders,
    Map<String, String>? resolvedEnvironment,
  }) async {
    connectCalls++;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    return (client: _FakeMcpClient(config.name), error: null);
  }

  @override
  Future<void> disconnectClient(dynamic client) async {
    if (client is _FakeMcpClient) {
      client.disconnected = true;
    }
  }
}

class _LogCapture {
  _LogCapture() {
    _previousLevel = Logger.root.level;
    Logger.root.level = Level.ALL;
    _subscription = Logger.root.onRecord.listen((record) {
      if (record.loggerName == 'TurnStageTrace') {
        records.add(record);
      }
    });
  }

  final List<LogRecord> records = [];
  late final Level _previousLevel;
  late final dynamic _subscription;

  Future<void> dispose() async {
    await _subscription.cancel();
    Logger.root.level = _previousLevel;
  }

  List<String> get lines => records.map((record) => record.message).toList();
}

Map<String, String> _fields(String line) {
  final fields = <String, String>{};
  for (final token in line.split(' ').skip(1)) {
    final separator = token.indexOf('=');
    if (separator <= 0) continue;
    fields[token.substring(0, separator)] = token.substring(separator + 1);
  }
  return fields;
}

List<(String, Map<String, String>)> _parseLines(List<String> lines) {
  final pattern = RegExp(
    r'^turn_stage trace=(\d+) seq=(\d+) session=(\S+) request=(\S+) '
    r'stage=(\S+) at_ms=([0-9.]+) ms=([0-9.]+)( .*)?$',
  );
  final parsed = <(String, Map<String, String>)>[];
  for (var index = 0; index < lines.length; index++) {
    final line = lines[index];
    expect(line.length, lessThanOrEqualTo(TurnStageTrace.maxLineLength));
    expect(
      pattern.hasMatch(line),
      isTrue,
      reason: 'unexpected trace line at $index: $line',
    );
    final fields = _fields(line);
    parsed.add((fields['stage']!, fields));
  }
  return parsed;
}

void main() {
  group('TurnStageTrace', () {
    late _LogCapture capture;

    setUp(() {
      capture = _LogCapture();
    });

    tearDown(() async {
      await capture.dispose();
      TurnStageTrace.debugClockFactory = null;
    });

    test('emits bounded sanitized lines and a bounded number per trace', () {
      final trace = TurnStageTrace.start(
        sessionId: 'session with spaces and content',
        requestId: 'req-1',
      );
      trace.runZoned(() {
        expect(TurnStageTrace.current, same(trace));
        trace.stage(
          'stage with spaces',
          fields: {
            'path': '/Users/private/project/secret.txt',
            'content': 'user message content must not survive',
            'count': 12,
            'ok': true,
          },
        );
        for (var index = 0; index < 120; index++) {
          trace.stage('bulk_$index');
        }
      });
      expect(TurnStageTrace.current, isNull);

      final lines = capture.lines;
      expect(lines, isNotEmpty);
      expect(
        lines.where((line) => line.contains('stage=trace_truncated')),
        hasLength(1),
      );
      expect(lines.length, TurnStageTrace.maxStageLines + 1);
      expect(lines.first, isNot(contains('user message content')));
      expect(lines.first, isNot(contains('/Users/private')));
      expect(lines.first, contains('path=_Users_private_project_secret.txt'));
      expect(
        lines.first,
        contains('content=user_message_content_must_not_survive'),
      );
      expect(lines.first, contains('count=12'));
      expect(lines.first, contains('ok=true'));
      for (final line in lines) {
        expect(line.length, lessThanOrEqualTo(TurnStageTrace.maxLineLength));
      }
    });

    test(
      'stage trace uses injected clock durations without negative values',
      () {
        var tick = 0;
        TurnStageTrace.debugClockFactory = () =>
            () => Duration(milliseconds: 7 * tick++);
        final trace = TurnStageTrace.start(sessionId: 'session-clock');
        final watch = trace.begin();
        trace.runZoned(() {
          trace.stage('measured', watch: watch);
        });
        final line = capture.lines.single;
        final fields = _fields(line);
        expect(fields['stage'], equals('measured'));
        expect(double.parse(fields['ms']!), greaterThan(0));
        expect(double.parse(fields['at_ms']!), greaterThanOrEqualTo(0));
      },
    );
  });

  test(
    'ctor trace reports cache miss, heal rewrite, then cache hit with heal state',
    () async {
      final tempDir = Directory.systemTemp.createTempSync('ctor_trace_');
      final capture = _LogCapture();
      AgentStateDatabase? state;
      try {
        setSanadHomeOverride(tempDir.path);
        await getIt.reset();
        SessionManager.resetForTesting();
        getIt.allowReassignment = true;
        state = AgentStateDatabase.inMemory();
        final runtime = PersistedRuntimeStateRepository.fromState(state);
        getIt.registerSingleton<AgentStateDatabase>(state);
        getIt.registerSingleton<PersistedRuntimeStateRepository>(runtime);
        getIt.registerSingleton<Config>(
          Config(environment: {'SANAD_HOME': tempDir.path}),
        );
        final sessions = SessionManager();
        getIt.registerSingleton<SessionManager>(sessions);
        final session = sessions.createSession('model-a');
        final sessionId = session.sessionId;
        sessions.db.replaceMessages(sessionId, [
          Message(
            role: MessageRole.assistant,
            content: _priorSentinel,
            toolCalls: [
              ToolCall(
                id: 'orphan-tool',
                name: 'shell_execute',
                arguments: const {},
              ),
            ],
          ),
        ]);
        final adapter = _StreamingAdapter('ok');

        final firstTrace = TurnStageTrace.start(
          sessionId: sessionId,
          requestId: 'req-ctor-miss',
        );
        firstTrace.runZoned(() {
          AgentRunner(
            adapter,
            ToolsRegistry(),
            sessions,
            existingSessionId: sessionId,
          );
        });

        final secondTrace = TurnStageTrace.start(
          sessionId: sessionId,
          requestId: 'req-ctor-hit',
        );
        secondTrace.runZoned(() {
          AgentRunner(
            adapter,
            ToolsRegistry(),
            sessions,
            existingSessionId: sessionId,
          );
        });

        final parsed = _parseLines(capture.lines);
        expect(parsed, hasLength(2));
        final first = parsed[0].$2;
        expect(parsed[0].$1, equals('ctor'));
        expect(first['cache'], equals('miss'));
        expect(int.parse(first['rows']!), equals(1));
        expect(int.parse(first['chars']!), equals(_priorSentinel.length));
        expect(int.parse(first['heal_queries']!), equals(3));
        expect(int.parse(first['heal_work_queries']!), equals(2));
        expect(int.parse(first['heal_rows']!), equals(1));
        expect(int.parse(first['heal_inserted']!), equals(1));
        expect(first['heal_rewrote'], equals('true'));
        expect(first['heal_ms'], isNotNull);

        final second = parsed[1].$2;
        expect(parsed[1].$1, equals('ctor'));
        expect(second['cache'], equals('hit'));
        expect(int.parse(second['rows']!), equals(2));
        expect(int.parse(second['heal_rows']!), equals(2));
        expect(int.parse(second['heal_inserted']!), equals(0));
        expect(second['heal_rewrote'], equals('false'));
        expect(capture.lines.join('\n'), isNot(contains(_priorSentinel)));
      } finally {
        await capture.dispose();
        SessionManager.resetForTesting();
        state?.dispose();
        await getIt.reset();
        setSanadHomeOverride(null);
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      }
    },
  );

  test(
    'send and terminal turn emit one bounded ordered stage trace with no content',
    () async {
      final tempDir = Directory.systemTemp.createTempSync('turn_trace_');
      final capture = _LogCapture();
      AgentStateDatabase? state;
      final previousClock = TurnStageTrace.debugClockFactory;
      try {
        Directory('${tempDir.path}/memories').createSync(recursive: true);
        final workspaceDir = Directory('${tempDir.path}/workspace')
          ..createSync(recursive: true);
        File(
          '${workspaceDir.path}/AGENTS.md',
        ).writeAsStringSync('$_instructionSentinel instructions');
        Directory(
          '${workspaceDir.path}/.sanad/skills/review',
        ).createSync(recursive: true);
        File(
          '${workspaceDir.path}/.sanad/skills/review/SKILL.md',
        ).writeAsStringSync('''---
name: review
description: $_skillSentinel
---
Use the review skill.''');

        setSanadHomeOverride(tempDir.path);
        await getIt.reset();
        SessionManager.resetForTesting();
        getIt.allowReassignment = true;
        state = AgentStateDatabase.atPath(tempDir.path);
        getIt.registerSingleton<AgentStateDatabase>(state);
        final runtime = PersistedRuntimeStateRepository.fromState(state);
        getIt.registerSingleton<PersistedRuntimeStateRepository>(runtime);
        final providerRepo = ProviderInstanceRepository.fromDatabase(state.db);
        getIt.registerSingleton<ProviderInstanceRepository>(providerRepo);
        providerRepo.createInstance(
          ProviderInstance(
            id: 'inst-trace',
            templateId: kCustomProviderTemplateId,
            displayName: 'Trace provider',
            protocol: ProviderProtocol.openaiCompatible,
            authMethod: ProviderAuthMethod.apiKey,
            defaultModel: 'trace-model',
            status: InstanceStatus.ready,
            createdAt: DateTime.now(),
            updatedAt: DateTime.now(),
          ),
        );
        final sessions = SessionManager();
        getIt.registerSingleton<SessionManager>(sessions);
        getIt.registerSingleton<Config>(
          Config(environment: {'SANAD_HOME': tempDir.path}),
        );
        getIt.registerSingleton<RuntimeRecoveryService>(
          RuntimeRecoveryService(providerRepo, ProviderRateLimiter())
            ..attachPersistedState(runtime),
        );
        final workspace = LocalWorkspaceRuntimeService(
          sanadHomePath: tempDir.path,
          currentWorkingDirectory: workspaceDir.path,
        );
        getIt.registerSingleton<LocalWorkspaceRuntimeService>(workspace);
        final created = await workspace.createWorkspace(
          path: workspaceDir.path,
        );
        final workspaceId = created['id'] as String;
        final mcpManager = _SlowMcpRuntimeManager(
          settingsStore: SanadSettingsStore(homeDirectoryPath: tempDir.path),
        );
        mcpManager.servers = [
          McpServerConfig(
            name: 'alpha',
            enabled: true,
            command: 'node',
            args: [_mcpArgSentinel],
            transport: McpTransportType.stdio,
            authType: McpAuthType.none,
          ),
          McpServerConfig(
            name: 'beta',
            enabled: true,
            command: 'node',
            transport: McpTransportType.stdio,
            authType: McpAuthType.none,
          ),
        ];
        final catalog = LocalRuntimeCatalog(
          workspaceRuntimeService: workspace,
          mcpRuntimeManager: mcpManager,
        );
        getIt.registerSingleton<LocalRuntimeCatalog>(catalog);
        getIt.registerSingleton<LocalRuntimeOrchestrator>(
          LocalRuntimeOrchestrator(workspace, catalog),
        );
        final adapter = _StreamingAdapter(_answerSentinel);
        getIt.registerFactoryParam<AgentRunner, String?, dynamic>(
          (runnerSessionId, _) => AgentRunner(
            adapter,
            ToolsRegistry(),
            sessions,
            existingSessionId: runnerSessionId,
          ),
        );
        final orchestrator = SessionRunOrchestrator();
        getIt.registerSingleton<SessionRunOrchestrator>(orchestrator);

        final sessionId = sessions
            .createSession('trace-model', providerId: 'inst-trace')
            .sessionId;
        sessions.db.replaceMessages(sessionId, [
          Message(role: MessageRole.user, content: _priorSentinel),
        ]);

        var tick = 0;
        TurnStageTrace.debugClockFactory = () =>
            () => Duration(milliseconds: 5 * tick++);

        await orchestrator.handleEvent(
          GatewayEvent(
            sessionId: sessionId,
            platformId: 'test-platform',
            type: 'message',
            message: Message(role: MessageRole.user, content: _userSentinel),
            runId: 'run-trace-1',
            turnRequest: AgentTurnRequest(
              sessionId: sessionId,
              message: _userSentinel,
              workspaceId: workspaceId,
              providerInstanceId: 'inst-trace',
              model: 'trace-model',
              requestId: 'req-trace-1',
            ),
            metadata: {
              'command': 'message',
              'payload': {
                'session_id': sessionId,
                'request_id': 'req-trace-1',
                'message': _userSentinel,
              },
            },
          ),
        );
        // Let any response stream microtasks flush before reading logs.
        await Future<void>.delayed(Duration.zero);

        final lines = capture.lines;
        final parsed = _parseLines(lines);
        expect(parsed, isNotEmpty);
        var previousSeq = 0;
        var previousAt = -1.0;
        for (final (_, fields) in parsed) {
          final seq = int.parse(fields['seq']!);
          expect(seq, equals(previousSeq + 1));
          previousSeq = seq;
          final at = double.parse(fields['at_ms']!);
          expect(at, greaterThanOrEqualTo(previousAt));
          previousAt = at;
          expect(double.parse(fields['ms']!), greaterThanOrEqualTo(0));
        }

        final stageNames = parsed.map((entry) => entry.$1).toList();
        final requiredOrder = [
          'intake',
          'ctor',
          'find_durable_message',
          'ownership',
          'metadata',
          'discovery_workspace',
          'discovery_attachments',
          'discovery_host',
          'mcp_server',
          'mcp_server',
          'discovery_mcp',
          'build_tools',
          'context_instructions',
          'context_skills',
          'build_runtime_context',
          'capability',
          'reload_history',
          'append_root',
          'notify_message',
          'echo',
          'save_history',
          'capture_context_usage',
          'terminal_commit',
          'post_commit_lookup',
          'terminal_emit',
        ];
        var cursor = -1;
        for (final stage in requiredOrder) {
          final next = stageNames.indexOf(stage, cursor + 1);
          expect(
            next,
            greaterThan(cursor),
            reason: 'stage $stage missing or out of order in $stageNames',
          );
          cursor = next;
        }

        final firstCtor = parsed.firstWhere((entry) => entry.$1 == 'ctor').$2;
        expect(firstCtor['cache'], anyOf(equals('hit'), equals('miss')));
        expect(int.parse(firstCtor['rows']!), greaterThan(0));
        expect(int.parse(firstCtor['chars']!), greaterThan(0));
        expect(firstCtor['heal_queries'], equals('3'));
        expect(firstCtor['heal_rows'], isNotNull);
        expect(firstCtor['heal_inserted'], equals('0'));
        expect(firstCtor['heal_rewrote'], equals('false'));

        final mcpServers = parsed
            .where((entry) => entry.$1 == 'mcp_server')
            .map((entry) => entry.$2)
            .toList();
        expect(mcpServers, hasLength(2));
        expect(mcpServers[0]['index'], equals('0'));
        expect(mcpServers[1]['index'], equals('1'));
        for (final server in mcpServers) {
          expect(server['result'], equals('ok'));
          expect(server['connection'], equals('connect'));
          expect(int.parse(server['tools']!), equals(1));
        }
        final mcpSummary = parsed
            .firstWhere((entry) => entry.$1 == 'discovery_mcp')
            .$2;
        expect(mcpSummary['cache'], equals('miss'));
        expect(mcpSummary['servers'], equals('2'));
        expect(mcpSummary['specs'], equals('2'));
        expect(mcpSummary['errors'], equals('0'));

        final reload = parsed
            .firstWhere((entry) => entry.$1 == 'reload_history')
            .$2;
        expect(reload['cache'], anyOf(equals('hit'), equals('miss')));
        expect(int.parse(reload['rows']!), greaterThan(0));

        final echo = parsed.firstWhere((entry) => entry.$1 == 'echo').$2;
        expect(int.parse(echo['chars']!), equals(_userSentinel.length));

        final postLookup = parsed
            .firstWhere((entry) => entry.$1 == 'post_commit_lookup')
            .$2;
        expect(postLookup['found'], equals('true'));
        final preLookup = parsed
            .firstWhere((entry) => entry.$1 == 'find_durable_message')
            .$2;
        expect(preLookup['found'], equals('false'));

        final terminal = parsed
            .firstWhere((entry) => entry.$1 == 'terminal_commit')
            .$2;
        expect(terminal['outcome'], equals('committed'));

        final saves = parsed
            .where((entry) => entry.$1 == 'save_history')
            .toList();
        expect(saves.length, greaterThanOrEqualTo(2));
        for (final save in saves) {
          expect(int.parse(save.$2['rows']!), greaterThan(0));
          expect(int.parse(save.$2['chars']!), greaterThan(0));
        }

        final joined = lines.join('\n');
        for (final forbidden in [
          _userSentinel,
          _priorSentinel,
          _instructionSentinel,
          _skillSentinel,
          _mcpArgSentinel,
          _mcpToolSentinel,
          _answerSentinel,
          tempDir.path,
          workspaceDir.path,
        ]) {
          expect(joined, isNot(contains(forbidden)));
        }
      } finally {
        TurnStageTrace.debugClockFactory = previousClock;
        await capture.dispose();
        SessionManager.resetForTesting();
        state?.dispose();
        await getIt.reset();
        setSanadHomeOverride(null);
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      }
    },
  );

  test('marker overhead stays bounded on a long session history', () async {
    final tempDir = Directory.systemTemp.createTempSync('trace_overhead_');
    final capture = _LogCapture();
    AgentStateDatabase? state;
    try {
      setSanadHomeOverride(tempDir.path);
      await getIt.reset();
      SessionManager.resetForTesting();
      getIt.allowReassignment = true;
      state = AgentStateDatabase.inMemory();
      final runtime = PersistedRuntimeStateRepository.fromState(state);
      getIt.registerSingleton<AgentStateDatabase>(state);
      getIt.registerSingleton<PersistedRuntimeStateRepository>(runtime);
      getIt.registerSingleton<Config>(
        Config(environment: {'SANAD_HOME': tempDir.path}),
      );
      final sessions = SessionManager();
      getIt.registerSingleton<SessionManager>(sessions);
      final (sessionId, history) = await () async {
        final session = sessions.createSession('model-a');
        final messages = List<Message>.generate(
          2000,
          (index) => Message(
            role: index.isEven ? MessageRole.user : MessageRole.assistant,
            content: 'x' * 200,
          ),
        );
        sessions.db.replaceMessages(session.sessionId, messages);
        final warm = sessions.getSession(session.sessionId);
        return (session.sessionId, warm!.messages);
      }();

      const turns = 8;
      final watch = Stopwatch()..start();
      for (var turn = 0; turn < turns; turn++) {
        final trace = TurnStageTrace.start(
          sessionId: sessionId,
          requestId: 'perf-$turn',
        );
        trace.runZoned(() {
          final findWatch = trace.begin();
          recordDurableMessageLookupTrace(
            trace,
            findWatch,
            'find_durable_message',
            history,
            false,
          );
          final saveWatch = trace.begin();
          recordHistorySaveTrace(saveWatch, history);
          final postWatch = trace.begin();
          recordDurableMessageLookupTrace(
            trace,
            postWatch,
            'post_commit_lookup',
            history,
            true,
          );
        });
      }
      watch.stop();
      final perTurnUs = watch.elapsedMicroseconds / turns;
      // Generous bound; the point is to prove marker work is O(rows) with a
      // tiny constant and never touches message bodies beyond String.length.
      expect(perTurnUs, lessThan(10000));
      // Keep the measured number visible in the focused verification output.
      print(
        'trace_marker_overhead_us_per_long_turn=${perTurnUs.toStringAsFixed(1)}',
      );
    } finally {
      await capture.dispose();
      SessionManager.resetForTesting();
      state?.dispose();
      await getIt.reset();
      setSanadHomeOverride(null);
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    }
  });
}
