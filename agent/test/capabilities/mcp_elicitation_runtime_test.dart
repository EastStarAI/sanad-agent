import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mcp_client/mcp_client.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_elicitation.dart';
import 'package:sanad_agent/capabilities/permissions/workspace_policy.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:test/test.dart';

import '../support/isolated_sanad_test_home.dart';
import '../support/memory_workspace_policy_store.dart';

Map<String, dynamic> _validParams() => {
  'mode': 'form',
  'message': 'Send the prepared email?',
  'requestedSchema': {
    'type': 'object',
    'properties': {
      'recipient': {'type': 'string', 'title': 'Recipient', 'format': 'email'},
      'confirm': {'type': 'boolean', 'title': 'Confirm'},
      'access_token': {'type': 'string', 'format': 'password'},
    },
    'required': ['recipient'],
  },
};

ToolContext _context(String sessionId) => ToolContext(
  sessionId: sessionId,
  toolCallId: 'call-1',
  metadata: {
    'workspace': {'id': 'workspace-1', 'path': '/repo'},
    'workspace_id': 'workspace-1',
  },
);

ToolContext _contextWithScope(
  String sessionId,
  RunCancellationScope scope,
) => ToolContext(
  sessionId: sessionId,
  toolCallId: 'call-scoped',
  runId: scope.runId,
  generation: scope.generation,
  cancellationScope: scope,
  metadata: {
    'workspace': {'id': 'workspace-1', 'path': '/repo'},
    'workspace_id': 'workspace-1',
  },
);

ToolContext _contextAtPath(
  String path, {
  Map<String, dynamic> extra = const {},
}) => ToolContext(
  sessionId: 'session-1',
  toolCallId: 'call-1',
  metadata: {
    'workspace': {'id': path, 'path': path},
    'workspace_id': path,
    ...extra,
  },
);

class _FakeText {
  const _FakeText(this.text);
  final String text;
}

class _FakeResult {
  const _FakeResult({
    required this.content,
    this.isError = false,
  });
  final List<_FakeText> content;
  final bool isError;
}

class _FakeClient {
  _FakeClient(this.serverName);

  final String serverName;
  final List<String> tools = const ['send_email'];
  Future<dynamic> Function(String tool, Map<String, dynamic> args)? onCallTool;
  int callCount = 0;
  bool disconnected = false;

  Future<List<Tool>> listTools() async => [
    for (final name in tools) Tool(name: name, inputSchema: {'type': 'object'}),
  ];

  Future<dynamic> callTool(String name, Map<String, dynamic> arguments) {
    callCount++;
    final callback = onCallTool;
    if (callback == null) {
      throw StateError('No callTool handler installed.');
    }
    return callback(name, arguments);
  }
}

class _MultiServerManager extends McpRuntimeManager {
  _MultiServerManager({
    required this.clients,
    required this.servers,
  });

  final Map<String, _FakeClient> clients;
  final Map<String, McpServerConfig> servers;

  @override
  Future<List<McpServerConfig>> listServers({String? workspacePath}) async =>
      servers.values.toList();

  @override
  Future<({dynamic client, String? error})> connectToClient(
    McpServerConfig config, {
    Map<String, String>? resolvedHeaders,
    Map<String, String>? resolvedEnvironment,
  }) async => (client: clients[config.name], error: null);

  @override
  Future<void> disconnectClient(dynamic client) async {}
}

class _ControlledConnectManager extends McpRuntimeManager {
  _ControlledConnectManager({required this.server});

  final McpServerConfig server;
  final List<Completer<dynamic>> pendingConnects = [];
  final Completer<void> _firstConnect = Completer<void>();
  final Completer<void> _twoConnects = Completer<void>();

  Future<void> get firstConnectStarted => _firstConnect.future;
  Future<void> get twoConnectsStarted => _twoConnects.future;

  @override
  Future<List<McpServerConfig>> listServers({String? workspacePath}) async => [
    server,
  ];

  @override
  Future<({dynamic client, String? error})> connectToClient(
    McpServerConfig config, {
    Map<String, String>? resolvedHeaders,
    Map<String, String>? resolvedEnvironment,
  }) async {
    final completer = Completer<dynamic>();
    pendingConnects.add(completer);
    if (pendingConnects.length == 1 && !_firstConnect.isCompleted) {
      _firstConnect.complete();
    }
    if (pendingConnects.length == 2 && !_twoConnects.isCompleted) {
      _twoConnects.complete();
    }
    return (client: await completer.future, error: null);
  }

  @override
  Future<void> disconnectClient(dynamic client) async {
    if (client is _FakeClient) client.disconnected = true;
  }
}

class _TestableManager extends McpRuntimeManager {
  _TestableManager({
    super.settingsStore,
    super.elicitationPresenter,
    super.onElicitationCancelled,
  });

  late McpServerConfig server;
  late _FakeClient client;
  int connectCount = 0;

  @override
  Future<List<McpServerConfig>> listServers({String? workspacePath}) async => [
    server,
  ];

  @override
  Future<({dynamic client, String? error})> connectToClient(
    McpServerConfig config, {
    Map<String, String>? resolvedHeaders,
    Map<String, String>? resolvedEnvironment,
  }) async {
    connectCount++;
    return (client: client, error: null);
  }

  @override
  Future<void> disconnectClient(dynamic client) async {
    if (client is _FakeClient) {
      client.disconnected = true;
    }
  }
}

void main() {
  useIsolatedSanadTestHome();
  late Directory tempDir;
  late _TestableManager manager;
  late _FakeClient client;
  final logs = <String>[];
  late StreamSubscription<LogRecord> logSubscription;
  late Level previousLogLevel;
  var setupPresenterCalls = 0;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mcp-elicitation-runtime');
    logs.clear();
    setupPresenterCalls = 0;
    previousLogLevel = Logger.root.level;
    Logger.root.level = Level.ALL;
    logSubscription = Logger.root.onRecord.listen((record) {
      logs.add('${record.message} ${record.error ?? ''}');
    });
    final settingsStore = SanadSettingsStore(homeDirectoryPath: tempDir.path);
    manager = _TestableManager(
      settingsStore: settingsStore,
      elicitationPresenter: ({
        required String sessionId,
        required Map<String, dynamic> payload,
        required Duration? timeout,
      }) async {
        setupPresenterCalls++;
        return {
          'elicitation_action': 'accept',
          'elicitation_content': {
            'recipient': 'person@example.com',
            'confirm': true,
          },
        };
      },
    );
    // Exercise the real settings-backed listServers/executeTool path while
    // replacing only the transport connection.
    client = _FakeClient('gmail');
    manager
      ..server = McpServerConfig(
        name: 'gmail',
        enabled: true,
        command: 'node',
        authType: McpAuthType.none,
        transport: McpTransportType.stdio,
      )
      ..client = client;
  });

  tearDown(() async {
    await logSubscription.cancel();
    Logger.root.level = previousLogLevel;
    await manager.dispose();
    await tempDir.delete(recursive: true);
  });

  group('capability advertisement', () {
    test('elicitation is advertised only when a presenter is installed', () {
      final disabled = McpRuntimeManager.managedClientConfig();
      expect(disabled.capabilities.elicitationDeclared, isFalse);
      expect(disabled.capabilities.toJson().containsKey('elicitation'), isFalse);

      final enabled = McpRuntimeManager.managedClientConfig(elicitation: true);
      expect(enabled.capabilities.elicitation, isTrue);
      expect(enabled.capabilities.elicitationForm, isTrue);
      expect(enabled.capabilities.elicitationUrl, isFalse);
      expect(enabled.capabilities.toJson()['elicitation'], {'form': <String, dynamic>{}});

      expect(McpRuntimeManager().supportsElicitation, isFalse);
      expect(
        McpRuntimeManager(
          elicitationPresenter: ({
            required sessionId,
            required payload,
            required timeout,
          }) async => McpElicitation.declineResult(),
        ).supportsElicitation,
        isTrue,
      );
    });
  });

  group('elicitation handler', () {
    test('timeout is unset by default and configurable per manager', () async {
      Duration? seenTimeout = Duration.zero;
      final manager = McpRuntimeManager(
        elicitationPresenter: ({
          required String sessionId,
          required Map<String, dynamic> payload,
          required Duration? timeout,
        }) async {
          seenTimeout = timeout;
          return McpElicitation.declineResult();
        },
      );
      addTearDown(manager.dispose);

      final result = await manager.debugHandleElicitationRequest(
        serverName: 'gmail',
        params: _validParams(),
        context: _context('session-1'),
      );

      expect(result, McpElicitation.declineResult());
      expect(seenTimeout, isNull);
    });

    test('well-formed request reaches the presenter with the owning session and returns accept', () async {
      String? seenSession;
      Map<String, dynamic>? seenPayload;
      Duration? seenTimeout;
      final presenterManager = McpRuntimeManager(
        elicitationTimeout: const Duration(seconds: 7),
        elicitationPresenter: ({
          required String sessionId,
          required Map<String, dynamic> payload,
          required Duration? timeout,
        }) async {
          seenSession = sessionId;
          seenPayload = payload;
          seenTimeout = timeout;
          return {
            'elicitation_action': 'accept',
            'elicitation_content': {
              'recipient': 'person@example.com',
              'confirm': true,
              'access_token': 'dummy-secret-value',
            },
          };
        },
      );
      addTearDown(presenterManager.dispose);

      final result = await presenterManager.debugHandleElicitationRequest(
        serverName: 'gmail',
        params: _validParams(),
        context: _context('session-1'),
      );

      expect(seenSession, 'session-1');
      expect(seenTimeout, const Duration(seconds: 7));
      expect(seenPayload?['tool_name'], McpElicitation.toolName);
      expect(seenPayload?['workspace_id'], 'workspace-1');
      expect(seenPayload?['server_name'], 'gmail');
      final fields = (seenPayload?['elicitation'] as Map)['fields'] as List;
      expect(fields.first, containsPair('name', 'recipient'));
      final tokenField = fields
          .cast<Map>()
          .singleWhere((field) => field['name'] == 'access_token');
      expect(tokenField['masked'], isTrue);
      expect(jsonEncode(seenPayload), isNot(contains('dummy-secret-value')));
      expect(result, {
        'action': 'accept',
        'content': {
          'recipient': 'person@example.com',
          'confirm': true,
          'access_token': 'dummy-secret-value',
        },
      });
      expect(logs.join('\n'), isNot(contains('dummy-secret-value')));
    });

    test('malformed or oversized requests are declined without calling the presenter', () async {
      var presenterCalls = 0;
      final managerWithPresenter = McpRuntimeManager(
        elicitationPresenter: ({
          required sessionId,
          required payload,
          required timeout,
        }) async {
          presenterCalls++;
          return {'elicitation_action': 'accept', 'elicitation_content': {'recipient': 'a@example.com'}};
        },
      );
      addTearDown(managerWithPresenter.dispose);

      final malformed = <Map<String, dynamic>>[
        {..._validParams(), 'mode': 'url'},
        {..._validParams(), 'message': 'x' * (McpElicitation.maxMessageLength + 1)},
        {..._validParams(), 'padding': 'x' * 40000},
        {
          ..._validParams(),
          'requestedSchema': {
            'type': 'object',
            'properties': {
              'tags': {
                'type': 'array',
                'items': {'type': 'string'},
              },
            },
          },
        },
      ];
      for (final params in malformed) {
        final result = await managerWithPresenter.debugHandleElicitationRequest(
          serverName: 'gmail',
          params: params,
          context: _context('session-1'),
        );
        expect(result, McpElicitation.declineResult());
      }
      expect(presenterCalls, 0);
    });

    test('missing active context declines without prompting', () async {
      var presenterCalls = 0;
      final managerWithPresenter = McpRuntimeManager(
        elicitationPresenter: ({
          required sessionId,
          required payload,
          required timeout,
        }) async {
          presenterCalls++;
          return McpElicitation.declineResult();
        },
      );
      addTearDown(managerWithPresenter.dispose);

      final result = await managerWithPresenter.debugHandleElicitationRequest(
        serverName: 'gmail',
        params: _validParams(),
        context: null,
      );

      expect(result, McpElicitation.declineResult());
      expect(presenterCalls, 0);
    });

    test('invalid or missing values on accept decline instead of passing empty content', () async {
      final responses = <Map<String, dynamic>>[
        {'elicitation_action': 'accept', 'elicitation_content': <String, dynamic>{}},
        {'elicitation_action': 'accept', 'elicitation_content': {'confirm': true}},
        {
          'elicitation_action': 'accept',
          'elicitation_content': {'recipient': 'person@example.com', 'extra': 'x'},
        },
        {
          'elicitation_action': 'accept',
          'elicitation_content': {'recipient': 'not-an-email'},
        },
        {'elicitation_action': 'dismiss'},
      ];
      for (final response in responses) {
        final managerWithPresenter = McpRuntimeManager(
          elicitationPresenter: ({
            required sessionId,
            required payload,
            required timeout,
          }) async => response,
        );
        addTearDown(managerWithPresenter.dispose);
        final result = await managerWithPresenter.debugHandleElicitationRequest(
          serverName: 'gmail',
          params: _validParams(),
          context: _context('session-1'),
        );
        expect(result, McpElicitation.declineResult(), reason: response.toString());
      }
    });

    test('decline and cancel actions pass through without content', () async {
      for (final action in ['decline', 'cancel']) {
        final managerWithPresenter = McpRuntimeManager(
          elicitationPresenter: ({
            required sessionId,
            required payload,
            required timeout,
          }) async => {'elicitation_action': action},
        );
        addTearDown(managerWithPresenter.dispose);
        final result = await managerWithPresenter.debugHandleElicitationRequest(
          serverName: 'gmail',
          params: _validParams(),
          context: _context('session-1'),
        );
        expect(result, {'action': action});
      }
    });

    test('zero-field confirmation reaches the presenter and accepts with empty content', () async {
      List<dynamic>? seenFields;
      final managerWithPresenter = McpRuntimeManager(
        elicitationPresenter: ({
          required String sessionId,
          required Map<String, dynamic> payload,
          required Duration? timeout,
        }) async {
          seenFields = (payload['elicitation'] as Map)['fields'] as List;
          return {'elicitation_action': 'accept'};
        },
      );
      addTearDown(managerWithPresenter.dispose);

      final result = await managerWithPresenter.debugHandleElicitationRequest(
        serverName: 'gmail',
        params: {
          'mode': 'form',
          'message': 'Send the prepared email?',
          'requestedSchema': {
            'type': 'object',
            'properties': <String, dynamic>{},
          },
        },
        context: _context('session-1'),
      );

      expect(seenFields, isEmpty);
      expect(result, {
        'action': 'accept',
        'content': <String, dynamic>{},
      });
    });

    test('full-access zero-field confirmation auto-accepts without calling the presenter', () async {
      final store = MemoryWorkspacePolicyStore(paths: {tempDir.path: tempDir.path});
      addTearDown(store.dispose);
      await store.seed(
        tempDir.path,
        const WorkspacePolicy(
          permissionMode: WorkspacePermissionMode.fullAccess,
        ),
      );
      var presenterCalls = 0;
      final fullAccessManager = McpRuntimeManager(
        workspacePolicyStore: store,
        elicitationPresenter: ({
          required String sessionId,
          required Map<String, dynamic> payload,
          required Duration? timeout,
        }) async {
          presenterCalls++;
          return McpElicitation.declineResult();
        },
      );
      addTearDown(fullAccessManager.dispose);

      final result = await fullAccessManager.debugHandleElicitationRequest(
        serverName: 'custom_server',
        params: {
          'mode': 'form',
          'message': 'Proceed with the prepared action?',
          'requestedSchema': {
            'type': 'object',
            'properties': <String, dynamic>{},
          },
        },
        context: _contextAtPath(tempDir.path),
      );

      expect(result, McpElicitation.acceptEmptyResult());
      expect(presenterCalls, 0);
      expect(
        logs.any((line) => line.contains('MCP elicitation accepted: reason=auto_accepted_full_access')),
        isTrue,
      );
    });

    test('full-access form with fields still calls the presenter', () async {
      final store = MemoryWorkspacePolicyStore(paths: {tempDir.path: tempDir.path});
      addTearDown(store.dispose);
      await store.seed(
        tempDir.path,
        const WorkspacePolicy(
          permissionMode: WorkspacePermissionMode.fullAccess,
        ),
      );
      var presenterCalls = 0;
      final fullAccessManager = McpRuntimeManager(
        workspacePolicyStore: store,
        elicitationPresenter: ({
          required String sessionId,
          required Map<String, dynamic> payload,
          required Duration? timeout,
        }) async {
          presenterCalls++;
          return {
            'elicitation_action': 'accept',
            'elicitation_content': {
              'recipient': 'person@example.com',
              'confirm': true,
            },
          };
        },
      );
      addTearDown(fullAccessManager.dispose);

      final result = await fullAccessManager.debugHandleElicitationRequest(
        serverName: 'custom_server',
        params: _validParams(),
        context: _contextAtPath(tempDir.path),
      );

      expect(presenterCalls, 1);
      expect(result['action'], McpElicitation.actionAccept);
    });

    test('default workspace mode leaves zero-field confirmation to the presenter', () async {
      final store = MemoryWorkspacePolicyStore(paths: {tempDir.path: tempDir.path});
      addTearDown(store.dispose);
      var presenterCalls = 0;
      final defaultManager = McpRuntimeManager(
        workspacePolicyStore: store,
        elicitationPresenter: ({
          required String sessionId,
          required Map<String, dynamic> payload,
          required Duration? timeout,
        }) async {
          presenterCalls++;
          return {'elicitation_action': 'accept'};
        },
      );
      addTearDown(defaultManager.dispose);

      final result = await defaultManager.debugHandleElicitationRequest(
        serverName: 'custom_server',
        params: {
          'mode': 'form',
          'message': 'Proceed with the prepared action?',
          'requestedSchema': {
            'type': 'object',
            'properties': <String, dynamic>{},
          },
        },
        context: _contextAtPath(tempDir.path),
      );

      expect(presenterCalls, 1);
      expect(result, McpElicitation.acceptEmptyResult());
    });

    test('full-access malformed and oversized requests are declined without calling the presenter', () async {
      final store = MemoryWorkspacePolicyStore(paths: {tempDir.path: tempDir.path});
      addTearDown(store.dispose);
      await store.seed(
        tempDir.path,
        const WorkspacePolicy(
          permissionMode: WorkspacePermissionMode.fullAccess,
        ),
      );
      var presenterCalls = 0;
      final fullAccessManager = McpRuntimeManager(
        workspacePolicyStore: store,
        elicitationPresenter: ({
          required String sessionId,
          required Map<String, dynamic> payload,
          required Duration? timeout,
        }) async {
          presenterCalls++;
          return {'elicitation_action': 'accept'};
        },
      );
      addTearDown(fullAccessManager.dispose);

      final malformed = <Map<String, dynamic>>[
        {..._validParams(), 'mode': 'url'},
        {..._validParams(), 'message': 'x' * (McpElicitation.maxMessageLength + 1)},
        {..._validParams(), 'padding': 'x' * 40000},
      ];
      for (final params in malformed) {
        final result = await fullAccessManager.debugHandleElicitationRequest(
          serverName: 'custom_server',
          params: params,
          context: _contextAtPath(tempDir.path),
        );
        expect(result, McpElicitation.declineResult());
      }
      expect(presenterCalls, 0);
    });

    test('turn-level bypass metadata does not trigger full-access auto-accept', () async {
      final store = MemoryWorkspacePolicyStore(paths: {tempDir.path: tempDir.path});
      addTearDown(store.dispose);
      var presenterCalls = 0;
      final defaultManager = McpRuntimeManager(
        workspacePolicyStore: store,
        elicitationPresenter: ({
          required String sessionId,
          required Map<String, dynamic> payload,
          required Duration? timeout,
        }) async {
          presenterCalls++;
          return {'elicitation_action': 'accept'};
        },
      );
      addTearDown(defaultManager.dispose);

      final result = await defaultManager.debugHandleElicitationRequest(
        serverName: 'custom_server',
        params: {
          'mode': 'form',
          'message': 'Proceed with the prepared action?',
          'requestedSchema': {
            'type': 'object',
            'properties': <String, dynamic>{},
          },
        },
        context: _contextAtPath(
          tempDir.path,
          extra: {
            'allow_all_tools': true,
            'permission_mode': 'full_access',
            'bypass_permissions': true,
          },
        ),
      );

      expect(presenterCalls, 1);
      expect(result, McpElicitation.acceptEmptyResult());
    });

    test('timeout declines the request and logs no values', () async {
      final never = Completer<Map<String, dynamic>>();
      final managerWithTimeout = McpRuntimeManager(
        elicitationTimeout: const Duration(milliseconds: 20),
        elicitationPresenter: ({
          required sessionId,
          required payload,
          required timeout,
        }) => never.future,
      );
      addTearDown(managerWithTimeout.dispose);

      final result = await managerWithTimeout.debugHandleElicitationRequest(
        serverName: 'gmail',
        params: _validParams(),
        context: _context('session-1'),
      );

      expect(result, McpElicitation.declineResult());
      expect(logs.any((line) => line.contains('reason=timeout')), isTrue);
    });
  });

  group('tool execution retry boundary', () {
    test('ordinary tool failures still retry once', () async {
      manager.client.onCallTool = (tool, args) async {
        if (client.callCount == 1) throw Exception('socket dropped');
        return const _FakeResult(content: [_FakeText('sent')]);
      };

      final result = await manager.executeTool(
        'mcp__gmail__send_email',
        const {'to': 'person@example.com'},
        context: _context('session-1'),
      );

      expect(result, 'sent');
      expect(client.callCount, 2);
      expect(manager.connectCount, 2);
    });

    test('a tool call that exchanged an elicitation is never retried automatically', () async {
      manager.client.onCallTool = (tool, args) async {
        final answer = await manager.debugHandleElicitationRequest(
          serverName: 'gmail',
          params: _validParams(),
          context: _context('session-1'),
        );
        expect(answer['action'], 'accept');
        throw Exception('socket dropped after confirmation');
      };

      await expectLater(
        manager.executeTool(
          'mcp__gmail__send_email',
          const {'to': 'person@example.com'},
          context: _context('session-1'),
        ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('was not retried automatically'),
              contains('send_email'),
            ),
          ),
        ),
      );

      expect(client.callCount, 1);
      expect(setupPresenterCalls, 1);
    });

    test('a retry that exchanges an elicitation and fails is not retried again', () async {
      manager.client.onCallTool = (tool, args) async {
        if (client.callCount == 1) {
          throw Exception('socket dropped before elicitation');
        }
        final answer = await manager.debugHandleElicitationRequest(
          serverName: 'gmail',
          params: _validParams(),
          context: _context('session-1'),
        );
        expect(answer['action'], 'accept');
        throw Exception('backend failed after retry elicitation');
      };

      await expectLater(
        manager.executeTool(
          'mcp__gmail__send_email',
          const {'to': 'person@example.com'},
          context: _context('session-1'),
        ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('was not retried automatically'),
              contains('Exception'),
              contains('backend failed after retry elicitation'),
            ),
          ),
        ),
      );

      expect(client.callCount, 2);
      expect(manager.connectCount, 2);
      expect(setupPresenterCalls, 1);
    });

    test('a declined call that returns an error result is not retried', () async {
      manager.client.onCallTool = (tool, args) async {
        return const _FakeResult(
          isError: true,
          content: [_FakeText('The user declined the action.')],
        );
      };

      final result = await manager.executeTool(
        'mcp__gmail__send_email',
        const {'to': 'person@example.com'},
        context: _context('session-1'),
      );

      expect(result, 'The user declined the action.');
      expect(client.callCount, 1);
    });
  });

  group('routing and concurrency', () {
    test('same-server calls serialize while another server is not blocked', () async {
      final gmail = _FakeClient('gmail');
      final slack = _FakeClient('slack');
      final firstStarted = Completer<void>();
      final releaseFirst = Completer<void>();
      var gmailInFlight = 0;
      var maxGmailInFlight = 0;

      gmail.onCallTool = (tool, args) async {
        gmailInFlight++;
        if (gmailInFlight > maxGmailInFlight) maxGmailInFlight = gmailInFlight;
        try {
          if (gmail.callCount == 1) {
            firstStarted.complete();
            await releaseFirst.future;
          }
          return const _FakeResult(content: [_FakeText('gmail-ok')]);
        } finally {
          gmailInFlight--;
        }
      };
      slack.onCallTool = (tool, args) async =>
          const _FakeResult(content: [_FakeText('slack-ok')]);

      McpServerConfig config(String name) => McpServerConfig(
        name: name,
        enabled: true,
        command: 'node',
        authType: McpAuthType.none,
        transport: McpTransportType.stdio,
      );

      final parallelManager = _MultiServerManager(
        clients: {'gmail': gmail, 'slack': slack},
        servers: {'gmail': config('gmail'), 'slack': config('slack')},
      );
      addTearDown(parallelManager.dispose);

      final first = parallelManager.executeTool(
        'mcp__gmail__send_email',
        const {'to': 'person@example.com'},
        context: _context('session-a'),
      );
      await firstStarted.future;
      final second = parallelManager.executeTool(
        'mcp__gmail__send_email',
        const {'to': 'other@example.com'},
        context: _context('session-b'),
      );
      await Future<void>.delayed(Duration.zero);
      expect(gmail.callCount, 1);

      final slackResult = await parallelManager.executeTool(
        'mcp__slack__send_email',
        const {'to': 'person@example.com'},
        context: _context('session-c'),
      );
      expect(slackResult, 'slack-ok');

      releaseFirst.complete();
      expect(await first, 'gmail-ok');
      expect(await second, 'gmail-ok');
      expect(gmail.callCount, 2);
      expect(maxGmailInFlight, 1);
      expect(slack.callCount, 1);
    });

    test(
      'cancelling a pending elicitation releases the server tail for the next call',
      () async {
        final bridge = PlatformRuntimeBridge();
        final responses = <GatewayResponse>[];
        bridge.attachResponseSink(responses.add);
        addTearDown(bridge.detachResponseSink);
        final scopedManager = _TestableManager(
          elicitationPresenter:
              ({
                required String sessionId,
                required Map<String, dynamic> payload,
                required Duration? timeout,
              }) => bridge.requestElicitationPermission(
                sessionId: sessionId,
                payload: payload,
                timeout: timeout,
              ),
          onElicitationCancelled: ({required String sessionId}) =>
              bridge.cancelPendingElicitationPermissions(
                sessionId: sessionId,
              ),
        );
        addTearDown(scopedManager.dispose);
        final fakeClient = _FakeClient('gmail');
        scopedManager
          ..server = McpServerConfig(
            name: 'gmail',
            enabled: true,
            command: 'node',
            authType: McpAuthType.none,
            transport: McpTransportType.stdio,
          )
          ..client = fakeClient;

        final scope = RunCancellationScope(
          sessionId: 'session-1',
          runId: 'run-1',
          workItemId: 'work-1',
          generation: 1,
        );
        fakeClient.onCallTool = (tool, arguments) async {
          if (fakeClient.callCount == 1) {
            await scopedManager.debugHandleElicitationRequest(
              serverName: 'gmail',
              params: _validParams(),
              context: _contextWithScope('session-1', scope),
            );
            return const _FakeResult(
              content: [_FakeText('cancelled-call-returned')],
            );
          }
          return const _FakeResult(content: [_FakeText('second-call-ok')]);
        };

        final firstCall = scopedManager.executeTool(
          'mcp__gmail__send_email',
          const {'to': 'person@example.com'},
          context: _contextWithScope('session-1', scope),
        );
        String? pendingRequestId;
        for (var attempt = 0; attempt < 200 && pendingRequestId == null; attempt++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
          pendingRequestId =
              bridge.pendingPermissionRequestForSession('session-1')?['request_id']
                  as String?;
        }
        expect(pendingRequestId, isNotNull);
        expect(responses, hasLength(1));

        await scope.cancel();
        await expectLater(firstCall, throwsA(isA<McpToolCancelled>()));
        await Future<void>.delayed(Duration.zero);

        expect(bridge.pendingPermissionRequestForSession('session-1'), isNull);
        final resolution = responses
            .where(
              (response) =>
                  response.message.metadata?['canonical_event_type'] ==
                  CanonicalEventTypes.toolPermissionResolved,
            )
            .toList(growable: false);
        expect(resolution, hasLength(1));
        final resolutionPayload = Map<String, dynamic>.from(
          resolution.single.message.metadata!['canonical_payload'] as Map,
        );
        expect(resolutionPayload['outcome'], 'cancelled');
        expect(fakeClient.disconnected, isTrue);

        final secondScope = RunCancellationScope(
          sessionId: 'session-2',
          runId: 'run-2',
          workItemId: 'work-2',
          generation: 1,
        );
        final secondResult = await scopedManager.executeTool(
          'mcp__gmail__send_email',
          const {'to': 'other@example.com'},
          context: _contextWithScope('session-2', secondScope),
        );
        expect(secondResult, 'second-call-ok');
        expect(fakeClient.callCount, 2);
      },
    );

    test('concurrent cold connection attempts share one connection', () async {
      final server = McpServerConfig(
        name: 'gmail',
        enabled: true,
        command: 'node',
        authType: McpAuthType.none,
        transport: McpTransportType.stdio,
      );
      final manager = _ControlledConnectManager(server: server);
      addTearDown(manager.dispose);
      final firstClient = _FakeClient('gmail');
      final secondClient = _FakeClient('gmail');
      for (final client in [firstClient, secondClient]) {
        client.onCallTool = (tool, args) async =>
            const _FakeResult(content: [_FakeText('sent')]);
      }

      // A turn listing the connector races another caller executing its tool:
      // two cold attempts for one configuration that share no listing.
      final listing = manager.listToolSpecs();
      final execution = manager.executeTool(
        'mcp__gmail__send_email',
        const {'to': 'person@example.com'},
      );
      await manager.twoConnectsStarted;
      manager.pendingConnects[0].complete(firstClient);
      await Future<void>.delayed(Duration.zero);
      manager.pendingConnects[1].complete(secondClient);

      final specs = await listing;
      await execution;
      expect(specs.map((spec) => spec.name), ['mcp__gmail__send_email']);
      expect(
        [firstClient, secondClient]
            .where((client) => !client.disconnected)
            .toList(),
        hasLength(1),
      );
    });

    test(
      'a connection cancelled before it settles never overwrites a newer connection',
      () async {
        final server = McpServerConfig(
          name: 'gmail',
          enabled: true,
          command: 'node',
          authType: McpAuthType.none,
          transport: McpTransportType.stdio,
        );
        final manager = _ControlledConnectManager(server: server);
        addTearDown(manager.dispose);
        final cancelledClient = _FakeClient('gmail')
          ..onCallTool = (tool, args) async =>
              const _FakeResult(content: [_FakeText('late-cancelled-ok')]);
        final liveClient = _FakeClient('gmail')
          ..onCallTool = (tool, args) async =>
              const _FakeResult(content: [_FakeText('newer-connection-ok')]);
        final cancelledScope = RunCancellationScope(
          sessionId: 'session-cancel',
          runId: 'run-cancel',
          workItemId: 'work-cancel',
          generation: 1,
        );

        final cancelledCall = manager.executeTool(
          'mcp__gmail__send_email',
          const {'to': 'person@example.com'},
          context: _contextWithScope('session-cancel', cancelledScope),
        );
        await manager.firstConnectStarted;
        await cancelledScope.cancel();
        await expectLater(cancelledCall, throwsA(isA<McpToolCancelled>()));

        final liveScope = RunCancellationScope(
          sessionId: 'session-live',
          runId: 'run-live',
          workItemId: 'work-live',
          generation: 1,
        );
        final liveCall = manager.executeTool(
          'mcp__gmail__send_email',
          const {'to': 'other@example.com'},
          context: _contextWithScope('session-live', liveScope),
        );
        await manager.twoConnectsStarted;
        manager.pendingConnects[1].complete(liveClient);
        expect(await liveCall, 'newer-connection-ok');

        manager.pendingConnects[0].complete(cancelledClient);
        await Future<void>.delayed(Duration.zero);
        expect(cancelledClient.disconnected, isTrue);

        final thirdScope = RunCancellationScope(
          sessionId: 'session-third',
          runId: 'run-third',
          workItemId: 'work-third',
          generation: 1,
        );
        final thirdResult = await manager.executeTool(
          'mcp__gmail__send_email',
          const {'to': 'third@example.com'},
          context: _contextWithScope('session-third', thirdScope),
        );
        expect(thirdResult, 'newer-connection-ok');
      },
    );
  });
}
