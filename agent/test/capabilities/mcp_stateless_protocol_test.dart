import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mcp_client/mcp_client.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_config_codec.dart';
import 'package:sanad_agent/cli/artifacts/run_artifacts.dart';
import 'package:sanad_agent/cli/client/cli_turn_client.dart';
import 'package:sanad_agent/cli/client/local_gateway_cli_client.dart';
import 'package:sanad_agent/cli/models/cli_events.dart';
import 'package:sanad_agent/cli/oneshot/oneshot_elicitation.dart';
import 'package:sanad_agent/cli/runner/sanad_command_runner.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_elicitation.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_oauth_service.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_secret_store.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/permissions/workspace_policy.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:test/test.dart';

import '../support/isolated_sanad_test_home.dart';
import '../support/memory_workspace_policy_store.dart';

sealed class _Reply {
  const _Reply();
}

class _Result extends _Reply {
  const _Result(this.result);
  final Map<String, dynamic> result;
}

class _Failure extends _Reply {
  const _Failure(this.code, this.message, [this.data]);
  final int code;
  final String message;
  final Object? data;
}

class _Hold extends _Reply {
  const _Hold();
}

class _SseResult extends _Reply {
  const _SseResult(this.result);
  final Map<String, dynamic> result;
}

class _DropStream extends _Reply {
  const _DropStream();
}

class _RpcCall {
  _RpcCall(this.method, this.params, this.headers);
  final String method;
  final Map<String, dynamic> params;
  final Map<String, String> headers;

  Map<String, dynamic> get meta => params['_meta'] is Map
      ? Map<String, dynamic>.from(params['_meta'] as Map)
      : const <String, dynamic>{};

  Map<String, dynamic>? get clientCapabilities {
    final capabilities =
        meta[McpRequestMeta.keyClientCapabilities] ?? meta['clientCapabilities'];
    return capabilities is Map
        ? Map<String, dynamic>.from(capabilities)
        : null;
  }
}

typedef _Responder = FutureOr<_Reply> Function(_RpcCall call);

class _FakeMcpHttpServer {
  _FakeMcpHttpServer._(this._server, this._responder);

  final HttpServer _server;
  final _Responder _responder;
  final observed = <_RpcCall>[];
  final _held = <Completer<void>>[];

  static Future<_FakeMcpHttpServer> start(_Responder responder) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final instance = _FakeMcpHttpServer._(server, responder);
    server.listen(instance._handle);
    return instance;
  }

  String get url => 'http://127.0.0.1:${_server.port}/mcp';

  void _handle(HttpRequest request) {
    unawaited(_process(request));
  }

  Future<void> _process(HttpRequest request) async {
    if (request.method != 'POST') {
      request.response.statusCode = 405;
      await request.response.close();
      return;
    }
    final body = await utf8.decoder.bind(request).join();
    final decoded = jsonDecode(body);
    final message = Map<String, dynamic>.from(decoded as Map);
    final method = message['method']?.toString() ?? '';
    final params = message['params'] is Map
        ? Map<String, dynamic>.from(message['params'] as Map)
        : <String, dynamic>{};
    final headers = <String, String>{};
    request.headers.forEach((name, values) {
      headers[name.toLowerCase()] = values.join(',');
    });
    final call = _RpcCall(method, params, headers);
    observed.add(call);
    final id = message['id'];
    if (id == null) {
      request.response.statusCode = 202;
      await request.response.close();
      return;
    }
    final reply = await _responder(call);
    if (reply is _Hold) {
      final gate = Completer<void>();
      _held.add(gate);
      await gate.future;
      return;
    }
    if (reply is _DropStream) {
      try {
        request.response.headers.contentType = ContentType('text', 'event-stream');
        await request.response.close();
      } catch (_) {}
      return;
    }
    if (reply is _SseResult) {
      try {
        request.response.headers.contentType = ContentType('text', 'event-stream');
        request.response.write(
          'data: ${jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': reply.result})}\n\n',
        );
        await request.response.close();
      } catch (_) {}
      return;
    }
    final Object payload;
    if (reply is _Failure) {
      payload = {
        'jsonrpc': '2.0',
        'id': id,
        'error': {
          'code': reply.code,
          'message': reply.message,
          if (reply.data != null) 'data': reply.data,
        },
      };
    } else if (reply is _Result) {
      payload = {'jsonrpc': '2.0', 'id': id, 'result': reply.result};
    } else {
      payload = {
        'jsonrpc': '2.0',
        'id': id,
        'error': {'code': -32603, 'message': 'Unexpected reply'},
      };
    }
    try {
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode(payload));
      await request.response.close();
    } catch (_) {
      // The client may have closed the exchange (for example after a probe
      // timeout); the test observes the request either way.
    }
  }

  Future<void> close() async {
    for (final gate in _held) {
      if (!gate.isCompleted) gate.complete();
    }
    await _server.close(force: true);
  }
}

class _TestMcpManager extends McpRuntimeManager {
  _TestMcpManager({
    required super.settingsStore,
    super.elicitationPresenter,
    super.elicitationTimeout,
    super.eraProbeTimeout,
    super.toolCallTimeout,
    super.workspacePolicyStore,
  });

  List<McpServerConfig> servers = const [];

  @override
  Future<List<McpServerConfig>> listServers({String? workspacePath}) async =>
      servers;
}

Map<String, dynamic> _elicitationParams() => {
  'mode': 'form',
  'message': 'Send the prepared email?',
  'requestedSchema': {
    'type': 'object',
    'properties': {
      'recipient': {'type': 'string', 'title': 'Recipient', 'format': 'email'},
      'confirm': {'type': 'boolean', 'title': 'Confirm'},
      'access_token': {'type': 'string', 'title': 'Access token'},
    },
    'required': ['recipient'],
  },
};


Map<String, dynamic> _enumFormParams() => {
  'mode': 'form',
  'message': 'Approve the retried Gmail send?',
  'requestedSchema': {
    'type': 'object',
    'properties': {
      'approval_choice': {
        'type': 'string',
        'title': 'Approval choice',
        'enum': ['allow_once', 'allow_always', 'deny'],
        'enumNames': ['Allow once', 'Allow always', 'Deny'],
      },
      'recipient': {
        'type': 'string',
        'title': 'Recipient',
        'format': 'email',
      },
    },
    'required': ['approval_choice', 'recipient'],
  },
};

class _RecordingTurnClient extends CliTurnClientBase {
  final _events = StreamController<CliEvent>.broadcast();
  final List<Map<String, dynamic>> responses = [];

  @override
  Stream<CliEvent> get eventStream => _events.stream;

  @override
  Stream<CliConnectionState> get stateStream => const Stream.empty();

  @override
  Future<String> dispatchTurnRequest(AgentTurnRequest request) async =>
      request.requestId ?? 'req';

  @override
  Future<void> stop({required String sessionId, String? runId}) async {}

  @override
  Future<void> respondPermission({
    required String requestId,
    required bool allowed,
    String scope = 'once',
    String? decision,
    String? answer,
    String? comment,
    String? elicitationAction,
    Map<String, dynamic>? elicitationContent,
    String? sessionId,
  }) async {
    responses.add({
      'request_id': requestId,
      'allowed': allowed,
      'elicitation_action': elicitationAction,
      'elicitation_content': elicitationContent,
    });
  }

  @override
  Future<void> dispose() async {
    await _events.close();
  }
}

class _BridgePermissionClient extends LocalGatewayCliClient {
  _BridgePermissionClient(this.bridge)
    : super(gatewayUri: Uri.parse('ws://127.0.0.1:58085'), token: 'test');

  final PlatformRuntimeBridge bridge;

  @override
  Future<Map<String, dynamic>> respondToolPermission({
    required String sessionId,
    required String requestId,
    required bool allowed,
    String scope = 'once',
    String? decision,
    String? comment,
    String? elicitationAction,
    Map<String, dynamic>? elicitationContent,
    Duration? timeout,
  }) async {
    final result = await bridge.handlePermissionResponse(
      CanonicalEvent(
        type: CanonicalEventTypes.toolPermissionResponse,
        sessionId: sessionId,
        payload: {
          'session_id': sessionId,
          'request_id': requestId,
          'allowed': allowed,
          'scope': scope,
          'decision': decision ?? (allowed ? 'allow' : 'deny'),
          'comment': ?comment,
          'elicitation_action': ?elicitationAction,
          if (elicitationAction == 'accept' && elicitationContent != null)
            'elicitation_content': elicitationContent,
        },
      ),
    );
    if (!result.isSuccess) {
      throw CliClientException(
        result.errorMessage ?? 'permission response rejected',
        code: result.errorCode ?? 'permission_rejected',
      );
    }
    return {
      'payload': {'outcome': result.outcome, 'success': true},
    };
  }
}

ToolContext _toolContext() => ToolContext(
  sessionId: 'session-1',
  toolCallId: 'call-1',
  metadata: {
    'workspace': {'id': 'workspace-1', 'path': '/repo'},
    'workspace_id': 'workspace-1',
  },
);

_Result _legacyInitializeResult() => const _Result({
  'protocolVersion': '2025-11-25',
  'capabilities': {
    'tools': <String, dynamic>{},
  },
  'serverInfo': {'name': 'legacy', 'version': '1.0.0'},
});

_Result _toolsListResult() => const _Result({
  'resultType': 'complete',
  'tools': [
    {
      'name': 'send_message',
      'description': 'Send the prepared email',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'to': {'type': 'string'},
        },
      },
    },
  ],
});

_Result _modernDiscoverResult() => const _Result({
  'resultType': 'complete',
  'cacheScope': 'public',
  'supportedVersions': ['2026-07-28'],
  'capabilities': {
    'tools': <String, dynamic>{},
  },
  'ttlMs': 0,
  '_meta': {
    McpRequestMeta.keyServerInfo: {'name': 'modern', 'version': '1.0.0'},
  },
});

_Reply _modernDefault(_RpcCall call) => switch (call.method) {
  'server/discover' => _modernDiscoverResult(),
  'tools/list' => _toolsListResult(),
  'initialize' => const _Failure(-32601, 'initialize is not defined'),
  _ => _Failure(-32601, 'Method not found: ${call.method}'),
};

_Reply _legacyDefault(_RpcCall call) => switch (call.method) {
  'initialize' => _legacyInitializeResult(),
  'tools/list' => _toolsListResult(),
  'tools/call' => const _Result({
    'resultType': 'complete',
    'content': [
      {'type': 'text', 'text': 'ok'},
    ],
  }),
  _ => _Failure(-32601, 'Method not found: ${call.method}'),
};

void main() {
  useIsolatedSanadTestHome();
  late Directory tempDir;
  late MemoryWorkspacePolicyStore policyStore;
  late SanadSettingsStore settingsStore;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mcp-stateless-protocol-');
    policyStore = MemoryWorkspacePolicyStore();
    settingsStore = SanadSettingsStore(homeDirectoryPath: tempDir.path);
  });

  tearDown(() async {
    policyStore.dispose();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  _TestMcpManager manager({
    McpElicitationPresenter? presenter,
    Duration? elicitationTimeout,
    Duration? eraProbeTimeout,
    Duration? toolCallTimeout,
  }) => _TestMcpManager(
    settingsStore: settingsStore,
    workspacePolicyStore: policyStore,
    elicitationPresenter: presenter,
    elicitationTimeout: elicitationTimeout,
    eraProbeTimeout: eraProbeTimeout,
    toolCallTimeout: toolCallTimeout,
  );

  McpServerConfig remoteServer(
    String name,
    String url, {
    McpProtocolEra protocolEra = McpProtocolEra.auto,
  }) => McpServerConfig(
    name: name,
    enabled: true,
    serverUrl: url,
    authType: McpAuthType.none,
    transport: McpTransportType.streamableHttp,
    protocolEra: protocolEra,
  );

  group('protocol era negotiation', () {
    test('auto probes server/discover and selects the modern era', () async {
      final server = await _FakeMcpHttpServer.start(_modernDefault);
      addTearDown(server.close);
      final mc = manager();
      addTearDown(mc.dispose);

      final result = await mc.connectToClient(
        remoteServer('modern', server.url),
        resolvedHeaders: const {},
      );
      addTearDown(() => mc.disconnectClient(result.client));

      expect(result.error, isNull);
      final client = result.client as Client;
      expect(client.isStateless, isTrue);
      expect(client.era, ProtocolEra.modern);
      expect(server.observed.map((call) => call.method), ['server/discover']);
      expect(
        server.observed.single.headers['mcp-protocol-version'],
        '2026-07-28',
      );
    });

    test(
      'auto falls back to initialize when the probe error names legacy versions only',
      () async {
        final server = await _FakeMcpHttpServer.start((call) {
          if (call.method == 'server/discover') {
            return const _Failure(
              -32022,
              'Unsupported protocol version',
              {
                'supported': ['2025-11-25'],
              },
            );
          }
          return _legacyDefault(call);
        });
        addTearDown(server.close);
        final mc = manager();
        addTearDown(mc.dispose);

        final result = await mc.connectToClient(
          remoteServer('legacy', server.url),
          resolvedHeaders: const {},
        );
        addTearDown(() => mc.disconnectClient(result.client));

        expect(result.error, isNull);
        final client = result.client as Client;
        expect(client.isStateless, isFalse);
        expect(client.era, ProtocolEra.legacy);
        expect(server.observed.map((call) => call.method), [
          'server/discover',
          'initialize',
        ]);

        final tools = await client.listTools();
        expect(tools.map((tool) => tool.name), ['send_message']);
      },
    );

    test(
      'auto falls back to initialize when the probe is ignored and stays bounded',
      () async {
        final server = await _FakeMcpHttpServer.start((call) {
          if (call.method == 'server/discover') return const _Hold();
          return _legacyDefault(call);
        });
        addTearDown(server.close);
        final mc = manager();
        addTearDown(mc.dispose);
        final stoppedWatch = Stopwatch()..start();

        final result = await mc.connectToClient(
          remoteServer('silent-legacy', server.url),
          resolvedHeaders: const {},
        );
        stoppedWatch.stop();
        addTearDown(() => mc.disconnectClient(result.client));

        expect(result.error, isNull);
        final client = result.client as Client;
        expect(client.isStateless, isFalse);
        expect(client.era, ProtocolEra.legacy);
        expect(
          stoppedWatch.elapsed,
          greaterThanOrEqualTo(
            McpRuntimeManager.managedEraProbeTimeout -
                const Duration(milliseconds: 100),
          ),
        );
        expect(
          stoppedWatch.elapsed,
          lessThan(McpRuntimeManager.managedEraProbeTimeout + const Duration(seconds: 1)),
        );
        expect(server.observed.map((call) => call.method), [
          'server/discover',
          'initialize',
        ]);
      },
    );

    test('per-server legacy override skips the probe', () async {
      final server = await _FakeMcpHttpServer.start((call) {
        if (call.method == 'server/discover') {
          return _modernDiscoverResult();
        }
        return _legacyDefault(call);
      });
      addTearDown(server.close);
      final mc = manager();
      addTearDown(mc.dispose);

      final result = await mc.connectToClient(
        remoteServer(
          'forced-legacy',
          server.url,
          protocolEra: McpProtocolEra.legacy,
        ),
        resolvedHeaders: const {},
      );
      addTearDown(() => mc.disconnectClient(result.client));

      expect(result.error, isNull);
      expect((result.client as Client).era, ProtocolEra.legacy);
      expect(server.observed.map((call) => call.method), ['initialize']);
    });

    test('protocolEra config round-trips and rejects unknown values', () {
      final config = McpServerConfig.fromJson({
        'name': 'legacy',
        'url': 'https://example.test/mcp',
        'protocolEra': 'legacy',
      });
      expect(config.protocolEra, McpProtocolEra.legacy);
      expect(config.toConfigJson()['protocolEra'], 'legacy');
      expect(config.copyWith().protocolEra, McpProtocolEra.legacy);

      final preview = const McpConfigCodec().previewImport(
        jsonEncode({
          'mcpServers': {
            'legacy': {
              'url': 'https://example.test/mcp',
              'protocolEra': 'legacy',
            },
          },
        }),
      );
      expect(preview.servers.single.protocolEra, McpProtocolEra.legacy);
      expect(preview.unsupportedFields, isEmpty);

      expect(
        () => const McpConfigCodec().previewImport(
          jsonEncode({
            'mcpServers': {
              'bad': {
                'url': 'https://example.test/mcp',
                'protocolEra': 'invalid',
              },
            },
          }),
        ),
        throwsFormatException,
      );
    });

    test(
      'stdio auto negotiation bounds an ignored probe and falls back to legacy',
      () async {
        final script = File(
          'test/fixtures/mcp_probe/legacy_silent_mcp_stdio.dart',
        ).absolute.path;
        // Compile the probe script before the stopwatch starts. The product
        // bound is the probe timeout plus legacy fallback, not the Dart VM's
        // source compilation time, which is machine-dependent and previously
        // pushed a slow host past the 4 s ceiling (card 992).
        final kernelDir = await Directory.systemTemp.createTemp(
          'sanad-mcp-legacy-kernel-',
        );
        addTearDown(() async {
          if (await kernelDir.exists()) await kernelDir.delete(recursive: true);
        });
        final kernel = File('${kernelDir.path}/legacy_silent_mcp_stdio.dill');
        final compile = await Process.run(
          Platform.resolvedExecutable,
          ['compile', 'kernel', script, '-o', kernel.path],
          environment: {
            ...Platform.environment,
            'SANAD_HOME': '${kernelDir.path}/compile-home',
            'SANAD_STATE_HOME': '${kernelDir.path}/compile-state',
          },
        );
        if (compile.exitCode != 0) {
          fail(
            'compiling $script failed (exit ${compile.exitCode}): '
            '${compile.stdout}${compile.stderr}',
          );
        }
        final server = McpServerConfig(
          name: 'legacy-stdio',
          enabled: true,
          authType: McpAuthType.none,
          transport: McpTransportType.stdio,
          command: Platform.resolvedExecutable,
          args: [kernel.path],
        );
        final mc = manager(
          eraProbeTimeout: const Duration(milliseconds: 250),
        );
        addTearDown(mc.dispose);
        final stoppedWatch = Stopwatch()..start();

        final result = await mc.connectToClient(server);
        stoppedWatch.stop();
        addTearDown(() => mc.disconnectClient(result.client));

        expect(result.error, isNull);
        final client = result.client as Client;
        expect(client.isStateless, isFalse);
        expect(client.era, ProtocolEra.legacy);
        expect(
          stoppedWatch.elapsed,
          greaterThanOrEqualTo(const Duration(milliseconds: 200)),
        );
        expect(stoppedWatch.elapsed, lessThan(const Duration(seconds: 4)));
        final tools = await client.listTools();
        expect(tools.map((tool) => tool.name), ['send_message']);
      },
      skip: Platform.isWindows ? 'spawns the Dart VM directly' : false,
    );

    test('changing protocolEra rebuilds the managed connection', () async {
      final server = await _FakeMcpHttpServer.start((call) {
        if (call.method == 'server/discover') return _modernDiscoverResult();
        if (call.method == 'initialize') return _legacyInitializeResult();
        if (call.method == 'tools/list') return _toolsListResult();
        return _legacyDefault(call);
      });
      addTearDown(server.close);
      final mc = manager();
      addTearDown(mc.dispose);

      mc.servers = [
        remoteServer('era-switch', server.url, protocolEra: McpProtocolEra.legacy),
      ];
      final legacySpecs = await mc.listToolSpecs();
      expect(
        legacySpecs.map((spec) => spec.name),
        ['mcp__era-switch__send_message'],
      );
      expect(server.observed.map((call) => call.method), [
        'initialize',
        'notifications/initialized',
        'tools/list',
      ]);

      server.observed.clear();
      mc.servers = [remoteServer('era-switch', server.url)];
      final modernSpecs = await mc.listToolSpecs();
      expect(
        modernSpecs.map((spec) => spec.name),
        ['mcp__era-switch__send_message'],
      );
      expect(server.observed.map((call) => call.method), [
        'server/discover',
        'tools/list',
      ]);
    });
  });

  group('modern MRTR elicitation', () {
    test(
      'tools/call input_required reaches the presenter and the retried call succeeds',
      () async {
        var presenterCalls = 0;
        String? seenSession;
        Map<String, dynamic>? seenPayload;
        Map<String, dynamic>? submittedResponses;
        String? submittedState;
        final server = await _FakeMcpHttpServer.start((call) {
          if (call.method == 'server/discover') {
            return _modernDiscoverResult();
          }
          if (call.method == 'tools/list') return _toolsListResult();
          if (call.method == 'tools/call') {
            if (!call.params.containsKey('inputResponses')) {
              expect(call.clientCapabilities, contains('elicitation'));
              return _Result({
                'resultType': 'input_required',
                'requestState': 'opaque-state-1',
                'inputRequests': {
                  'confirm': {
                    'method': 'elicitation/create',
                    'params': _elicitationParams(),
                  },
                },
              });
            }
            submittedState = call.params['requestState'] as String?;
            submittedResponses = Map<String, dynamic>.from(
              call.params['inputResponses'] as Map,
            );
            return const _Result({
              'resultType': 'complete',
              'content': [
                {'type': 'text', 'text': 'sent'},
              ],
            });
          }
          return _modernDefault(call);
        });
        addTearDown(server.close);

        final mc = manager(
          presenter: ({
            required String sessionId,
            required Map<String, dynamic> payload,
            required Duration? timeout,
          }) async {
            presenterCalls++;
            seenSession = sessionId;
            seenPayload = payload;
            return {
              'elicitation_action': 'accept',
              'elicitation_content': {
                'recipient': 'person@example.com',
                'confirm': true,
              },
            };
          },
        );
        addTearDown(mc.dispose);
        mc.servers = [remoteServer('gmail', server.url)];

        final result = await mc.executeTool(
          'mcp__gmail__send_message',
          const {'to': 'person@example.com'},
          context: _toolContext(),
        );

        expect(result, 'sent');
        expect(presenterCalls, 1);
        expect(seenSession, 'session-1');
        expect(seenPayload?['server_name'], 'gmail');
        expect(seenPayload?['tool_name'], McpElicitation.toolName);
        expect(seenPayload?['workspace_id'], 'workspace-1');
        final fields = (seenPayload?['elicitation'] as Map)['fields'] as List;
        expect(fields.map((field) => (field as Map)['name']), [
          'recipient',
          'confirm',
          'access_token',
        ]);
        final secretField = fields
            .cast<Map>()
            .singleWhere((field) => field['name'] == 'access_token');
        expect(secretField['masked'], isTrue);
        expect(submittedState, 'opaque-state-1');
        expect(submittedResponses, {
          'confirm': {
            'action': 'accept',
            'content': {
              'recipient': 'person@example.com',
              'confirm': true,
            },
          },
        });
        final toolCalls = server.observed
            .where((call) => call.method == 'tools/call')
            .toList();
        expect(toolCalls, hasLength(2));
        expect(server.observed.any((call) => call.method == 'initialize'), isFalse);
      },
    );

    test(
      'decline, cancel, and timeout fail closed after the MRTR exchange',
      () async {
        for (final scenario in ['decline', 'cancel', 'timeout']) {
          final seenActions = <String?>[];
          final server = await _FakeMcpHttpServer.start((call) {
            if (call.method == 'server/discover') {
              return _modernDiscoverResult();
            }
            if (call.method == 'tools/list') return _toolsListResult();
            if (call.method == 'tools/call') {
              if (!call.params.containsKey('inputResponses')) {
                return _Result({
                  'resultType': 'input_required',
                  'requestState': 'opaque-state-1',
                  'inputRequests': {
                    'confirm': {
                      'method': 'elicitation/create',
                      'params': _elicitationParams(),
                    },
                  },
                });
              }
              final responses = Map<String, dynamic>.from(
                call.params['inputResponses'] as Map,
              );
              final answer = Map<String, dynamic>.from(
                responses['confirm'] as Map,
              );
              seenActions.add(answer['action'] as String?);
              expect(answer.containsKey('content'), isFalse);
              return const _Result({
                'resultType': 'complete',
                'isError': true,
                'content': [
                  {'type': 'text', 'text': 'The user declined the action.'},
                ],
              });
            }
            return _modernDefault(call);
          });
          addTearDown(server.close);

          final mc = manager(
            elicitationTimeout: scenario == 'timeout'
                ? const Duration(milliseconds: 20)
                : null,
            presenter: ({
              required String sessionId,
              required Map<String, dynamic> payload,
              required Duration? timeout,
            }) async {
              if (scenario == 'timeout') {
                return Completer<Map<String, dynamic>>().future;
              }
              return {'elicitation_action': scenario};
            },
          );
          addTearDown(mc.dispose);
          mc.servers = [remoteServer('gmail', server.url)];

          final result = await mc.executeTool(
            'mcp__gmail__send_message',
            const {'to': 'person@example.com'},
            context: _toolContext(),
          );

          expect(result, isNot('sent'), reason: scenario);
          expect(result, contains('declined'), reason: scenario);
          expect(
            seenActions,
            [scenario == 'timeout' ? 'decline' : scenario],
            reason: scenario,
          );
        }
      },
    );

    test(
      'capability is advertised in stateless meta only when a presenter is wired',
      () async {
        final server = await _FakeMcpHttpServer.start(_modernDefault);
        addTearDown(server.close);

        final withoutPresenter = manager();
        addTearDown(withoutPresenter.dispose);
        final first = await withoutPresenter.connectToClient(
          remoteServer('no-presenter', server.url),
          resolvedHeaders: const {},
        );
        addTearDown(() => withoutPresenter.disconnectClient(first.client));
        expect(first.error, isNull);
        final discoverWithout = server.observed.singleWhere(
          (call) => call.method == 'server/discover',
        );
        expect(discoverWithout.clientCapabilities, isNotNull);
        expect(
          discoverWithout.clientCapabilities!.containsKey('elicitation'),
          isFalse,
        );
        await withoutPresenter.disconnectClient(first.client);

        server.observed.clear();
        final withPresenter = manager(
          presenter: ({
            required sessionId,
            required payload,
            required timeout,
          }) async => McpElicitation.declineResult(),
        );
        addTearDown(withPresenter.dispose);
        final second = await withPresenter.connectToClient(
          remoteServer('with-presenter', server.url),
          resolvedHeaders: const {},
        );
        addTearDown(() => withPresenter.disconnectClient(second.client));
        expect(second.error, isNull);
        final discoverWith = server.observed.singleWhere(
          (call) => call.method == 'server/discover',
        );
        expect(discoverWith.clientCapabilities?['elicitation'], {
          'form': <String, dynamic>{},
        });
      },
    );

    test(
      'a modern call that fails after an elicitation exchange is not replayed',
      () async {
        var presenterCalls = 0;
        var callRequests = 0;
        final server = await _FakeMcpHttpServer.start((call) {
          if (call.method == 'server/discover') return _modernDiscoverResult();
          if (call.method == 'tools/list') return _toolsListResult();
          if (call.method == 'tools/call') {
            callRequests++;
            if (!call.params.containsKey('inputResponses')) {
              return _Result({
                'resultType': 'input_required',
                'requestState': 'opaque-state-1',
                'inputRequests': {
                  'confirm': {
                    'method': 'elicitation/create',
                    'params': _elicitationParams(),
                  },
                },
              });
            }
            return const _Failure(
              -32000,
              'backend failed after confirmation',
              {
                'recipient': 'person@example.com',
                'access_token': 'dummy-elicitation-secret-546',
              },
            );
          }
          return _modernDefault(call);
        });
        addTearDown(server.close);

        final mc = manager(
          presenter: ({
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
                'access_token': 'dummy-elicitation-secret-546',
              },
            };
          },
        );
        addTearDown(mc.dispose);
        mc.servers = [remoteServer('gmail', server.url)];

        await expectLater(
          mc.executeTool(
            'mcp__gmail__send_message',
            const {'to': 'person@example.com'},
            context: _toolContext(),
          ),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('was not retried automatically'),
                contains('McpError'),
                contains('-32000'),
                contains('backend failed after confirmation'),
                isNot(contains('dummy-elicitation-secret-546')),
                isNot(contains('person@example.com')),
              ),
            ),
          ),
        );
        expect(presenterCalls, 1);
        expect(callRequests, 2);
      },
    );

    test(
      'a post-elicitation failure cause is bounded and credential-sanitized',
      () async {
        final longMessage = List.filled(400, 'x').join();
        final server = await _FakeMcpHttpServer.start((call) {
          if (call.method == 'server/discover') return _modernDiscoverResult();
          if (call.method == 'tools/list') return _toolsListResult();
          if (call.method == 'tools/call') {
            if (!call.params.containsKey('inputResponses')) {
              return _Result({
                'resultType': 'input_required',
                'requestState': 'opaque-state-1',
                'inputRequests': {
                  'confirm': {
                    'method': 'elicitation/create',
                    'params': _elicitationParams(),
                  },
                },
              });
            }
            return _Failure(
              -32000,
              'auth failed Bearer dummy-bearer-secret-546 $longMessage',
            );
          }
          return _modernDefault(call);
        });
        addTearDown(server.close);

        final mc = manager(
          presenter: ({
            required String sessionId,
            required Map<String, dynamic> payload,
            required Duration? timeout,
          }) async => {
            'elicitation_action': 'accept',
            'elicitation_content': {'recipient': 'person@example.com'},
          },
        );
        addTearDown(mc.dispose);
        mc.servers = [remoteServer('gmail', server.url)];

        Object? failure;
        try {
          await mc.executeTool(
            'mcp__gmail__send_message',
            const {'to': 'person@example.com'},
            context: _toolContext(),
          );
        } catch (error) {
          failure = error;
        }
        expect(failure, isA<StateError>());
        final text = (failure as StateError).message;
        expect(
          text,
          allOf(
            contains('was not retried automatically'),
            contains('McpError'),
            contains('-32000'),
            contains('auth failed'),
            contains('[REDACTED]'),
            contains('...'),
            isNot(contains('dummy-bearer-secret-546')),
          ),
        );
        expect(RegExp(r'x{241}').hasMatch(text), isFalse);
        expect(
          text.length,
          lessThanOrEqualTo(
            McpRuntimeManager.maxSurfacedFailureCauseLength + 160,
          ),
        );
      },
    );

    test(
      'an ordinary tool call without elicitation still hits the active budget',
      () async {
        var toolCalls = 0;
        final server = await _FakeMcpHttpServer.start((call) {
          if (call.method == 'server/discover') return _modernDiscoverResult();
          if (call.method == 'tools/list') return _toolsListResult();
          if (call.method == 'tools/call') {
            toolCalls++;
            return const _Hold();
          }
          return _modernDefault(call);
        });
        addTearDown(server.close);

        final mc = manager(
          toolCallTimeout: const Duration(milliseconds: 80),
          presenter: ({
            required String sessionId,
            required Map<String, dynamic> payload,
            required Duration? timeout,
          }) async => McpElicitation.declineResult(),
        );
        addTearDown(mc.dispose);
        mc.servers = [remoteServer('gmail', server.url)];

        await expectLater(
          mc.executeTool(
            'mcp__gmail__send_message',
            const {'to': 'person@example.com'},
            context: _toolContext(),
          ),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('after retry'),
                contains('TimeoutException'),
                contains('exceeded 80 ms of active work'),
              ),
            ),
          ),
        );
        expect(toolCalls, 2);
      },
    );

    test(
      'a human wait longer than the managed tool budget still completes the call',
      () async {
        var presenterCalls = 0;
        var toolCalls = 0;
        final server = await _FakeMcpHttpServer.start((call) {
          if (call.method == 'server/discover') return _modernDiscoverResult();
          if (call.method == 'tools/list') return _toolsListResult();
          if (call.method == 'tools/call') {
            toolCalls++;
            if (!call.params.containsKey('inputResponses')) {
              return _Result({
                'resultType': 'input_required',
                'requestState': 'opaque-state-1',
                'inputRequests': {
                  'confirm': {
                    'method': 'elicitation/create',
                    'params': _elicitationParams(),
                  },
                },
              });
            }
            return const _Result({
              'resultType': 'complete',
              'content': [
                {'type': 'text', 'text': 'sent after wait'},
              ],
            });
          }
          return _modernDefault(call);
        });
        addTearDown(server.close);

        final mc = manager(
          toolCallTimeout: const Duration(milliseconds: 80),
          presenter: ({
            required String sessionId,
            required Map<String, dynamic> payload,
            required Duration? timeout,
          }) async {
            presenterCalls++;
            // Longer than the whole managed tool-call budget.
            await Future<void>.delayed(const Duration(milliseconds: 320));
            return {
              'elicitation_action': 'accept',
              'elicitation_content': {'recipient': 'person@example.com'},
            };
          },
        );
        addTearDown(mc.dispose);
        mc.servers = [remoteServer('gmail', server.url)];

        final result = await mc.executeTool(
          'mcp__gmail__send_message',
          const {'to': 'person@example.com'},
          context: _toolContext(),
        );

        expect(result, 'sent after wait');
        expect(presenterCalls, 1);
        expect(toolCalls, 2);
      },
    );

    test(
      'an explicit elicitationTimeout still bounds the presenter wait',
      () async {
        Map<String, dynamic>? seenTimeout;
        final server = await _FakeMcpHttpServer.start((call) {
          if (call.method == 'server/discover') return _modernDiscoverResult();
          if (call.method == 'tools/list') return _toolsListResult();
          if (call.method == 'tools/call') {
            if (!call.params.containsKey('inputResponses')) {
              return _Result({
                'resultType': 'input_required',
                'requestState': 'opaque-state-1',
                'inputRequests': {
                  'confirm': {
                    'method': 'elicitation/create',
                    'params': _elicitationParams(),
                  },
                },
              });
            }
            final responses = Map<String, dynamic>.from(
              call.params['inputResponses'] as Map,
            );
            expect(
              Map<String, dynamic>.from(responses['confirm'] as Map)['action'],
              'decline',
            );
            return const _Result({
              'resultType': 'complete',
              'isError': true,
              'content': [
                {'type': 'text', 'text': 'The user declined the action.'},
              ],
            });
          }
          return _modernDefault(call);
        });
        addTearDown(server.close);

        final mc = manager(
          toolCallTimeout: const Duration(seconds: 5),
          elicitationTimeout: const Duration(milliseconds: 60),
          presenter: ({
            required String sessionId,
            required Map<String, dynamic> payload,
            required Duration? timeout,
          }) async {
            seenTimeout = payload;
            return Completer<Map<String, dynamic>>().future;
          },
        );
        addTearDown(mc.dispose);
        mc.servers = [remoteServer('gmail', server.url)];

        final result = await mc.executeTool(
          'mcp__gmail__send_message',
          const {'to': 'person@example.com'},
          context: _toolContext(),
        );

        expect(seenTimeout, isNotNull);
        expect(result, contains('declined'));
      },
    );

    test(
      'a tool timeout after an elicitation preserves the sanitized timeout cause',
      () async {
        final server = await _FakeMcpHttpServer.start((call) {
          if (call.method == 'server/discover') return _modernDiscoverResult();
          if (call.method == 'tools/list') return _toolsListResult();
          if (call.method == 'tools/call') {
            if (!call.params.containsKey('inputResponses')) {
              return _Result({
                'resultType': 'input_required',
                'requestState': 'opaque-state-1',
                'inputRequests': {
                  'confirm': {
                    'method': 'elicitation/create',
                    'params': _elicitationParams(),
                  },
                },
              });
            }
            return const _Hold();
          }
          return _modernDefault(call);
        });
        addTearDown(server.close);

        final mc = manager(
          toolCallTimeout: const Duration(milliseconds: 80),
          presenter: ({
            required String sessionId,
            required Map<String, dynamic> payload,
            required Duration? timeout,
          }) async => {
            'elicitation_action': 'accept',
            'elicitation_content': {'recipient': 'person@example.com'},
          },
        );
        addTearDown(mc.dispose);
        mc.servers = [remoteServer('gmail', server.url)];

        await expectLater(
          mc.executeTool(
            'mcp__gmail__send_message',
            const {'to': 'person@example.com'},
            context: _toolContext(),
          ),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('was not retried automatically'),
                contains('TimeoutException'),
                contains('exceeded 80 ms'),
              ),
            ),
          ),
        );
      },
    );


    test(
      'CLI run leaves a field-form elicitation pending and session permission accept resumes the tool',
      () async {
        final bridge = PlatformRuntimeBridge();
        final responses = <GatewayResponse>[];
        bridge.attachResponseSink(responses.add);
        var presenterCalls = 0;
        var toolCalls = 0;
        Map<String, dynamic>? submittedContent;
        final server = await _FakeMcpHttpServer.start((call) {
          if (call.method == 'server/discover') return _modernDiscoverResult();
          if (call.method == 'tools/list') return _toolsListResult();
          if (call.method == 'tools/call') {
            toolCalls++;
            if (!call.params.containsKey('inputResponses')) {
              return _Result({
                'resultType': 'input_required',
                'requestState': 'opaque-state-enum',
                'inputRequests': {
                  'confirm': {
                    'method': 'elicitation/create',
                    'params': _enumFormParams(),
                  },
                },
              });
            }
            final answers = Map<String, dynamic>.from(
              call.params['inputResponses'] as Map,
            );
            final answer = Map<String, dynamic>.from(
              answers['confirm'] as Map,
            );
            submittedContent = Map<String, dynamic>.from(
              answer['content'] as Map,
            );
            return _Result({
              'resultType': 'complete',
              'content': [
                {
                  'type': 'text',
                  'text':
                      'sent:${submittedContent!['approval_choice']}:${submittedContent!['recipient']}',
                },
              ],
            });
          }
          return _modernDefault(call);
        });
        addTearDown(server.close);
        final mc = manager(
          presenter: ({
            required String sessionId,
            required Map<String, dynamic> payload,
            required Duration? timeout,
          }) {
            presenterCalls++;
            return bridge.requestElicitationPermission(
              sessionId: sessionId,
              payload: payload,
              timeout: timeout,
            );
          },
        );
        addTearDown(mc.dispose);
        mc.servers = [remoteServer('gmail', server.url)];

        final toolFuture = mc.executeTool(
          'mcp__gmail__send_message',
          const {'to': 'person@example.com'},
          context: _toolContext(),
        );

        Map<String, dynamic>? requestPayload;
        for (var attempt = 0; attempt < 100 && requestPayload == null; attempt++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          for (final response in responses) {
            if (response.message.metadata?['canonical_event_type'] ==
                CanonicalEventTypes.toolPermissionRequest) {
              requestPayload = Map<String, dynamic>.from(
                response.message.metadata!['canonical_payload'] as Map,
              );
              break;
            }
          }
        }
        expect(requestPayload, isNotNull);
        final requestId = requestPayload!['request_id'] as String;

        final runOutput = StringBuffer();
        final turnClient = _RecordingTurnClient();
        addTearDown(turnClient.dispose);
        await handleHeadlessElicitation(
          CliPermissionRequestEvent(
            requestId: requestId,
            toolName: 'mcp_elicitation',
            permissionClass: 'mcp_elicitation',
            payload: requestPayload,
            sessionId: 'session-1',
          ),
          turnClient,
          RunArtifactCoordinator(sessionId: 'session-1'),
          'session-1',
          false,
          true,
          runOutput,
        );
        expect(turnClient.responses, isEmpty);
        final notice = runOutput.toString();
        expect(
          notice,
          contains(
            'Elicitation request $requestId from connector "gmail" is pending for session session-1',
          ),
        );
        expect(
          notice,
          contains(
            'sanad session permission session-1 -r $requestId --elicitation-action accept|decline|cancel',
          ),
        );
        expect(notice, contains('--elicitation-content'));

        final cli = _BridgePermissionClient(bridge);
        addTearDown(cli.dispose);
        final cliOut = StringBuffer();
        final cliErr = StringBuffer();
        final runner = SanadCommandRunner(
          stdoutSink: cliOut,
          stderrSink: cliErr,
          client: cli,
          stdinReader: () async => null,
        );

        final invalidExit = await runner.run([
          'session',
          'permission',
          'session-1',
          '-r',
          requestId,
          '--elicitation-action',
          'accept',
          '--elicitation-content',
          jsonEncode({
            'approval_choice': 'allow_forever',
            'recipient': 'person@example.com',
          }),
        ]);
        expect(invalidExit, 1);
        expect(
          cliErr.toString(),
          contains('does not match the requested schema'),
        );
        expect(
          cliErr.toString(),
          contains('Allowed values: "allow_once", "allow_always", "deny".'),
        );
        expect(cliErr.toString(), isNot(contains('allow_forever')));
        var toolSettled = false;
        unawaited(
          toolFuture.then(
            (_) => toolSettled = true,
            onError: (_) => toolSettled = true,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(toolSettled, isFalse);
        expect(presenterCalls, 1);

        cliOut.clear();
        cliErr.clear();
        final validExit = await runner.run([
          'session',
          'permission',
          'session-1',
          '-r',
          requestId,
          '--elicitation-action',
          'accept',
          '--elicitation-content',
          jsonEncode({
            'approval_choice': 'allow_always',
            'recipient': 'person@example.com',
          }),
        ]);
        expect(validExit, 0, reason: cliErr.toString());
        expect(cliOut.toString(), contains('Elicitation accept submitted'));
        expect(
          await toolFuture,
          'sent:allow_always:person@example.com',
        );
        expect(presenterCalls, 1);
        expect(toolCalls, 2);
        expect(submittedContent, {
          'approval_choice': 'allow_always',
          'recipient': 'person@example.com',
        });
      },
    );

    test('legacy connector fallback still lists and calls tools', () async {
      final server = await _FakeMcpHttpServer.start((call) {
        if (call.method == 'server/discover') {
          return const _Failure(
            -32601,
            'Method not found',
          );
        }
        return _legacyDefault(call);
      });
      addTearDown(server.close);
      final mc = manager();
      addTearDown(mc.dispose);
      mc.servers = [remoteServer('legacy', server.url)];

      final specs = await mc.listToolSpecs();
      expect(specs.map((spec) => spec.name), ['mcp__legacy__send_message']);
      final result = await mc.executeTool(
        'mcp__legacy__send_message',
        const {'to': 'person@example.com'},
        context: _toolContext(),
      );

      expect(result, 'ok');
      expect(server.observed.map((call) => call.method), [
        'server/discover',
        'initialize',
        'notifications/initialized',
        'tools/list',
        'tools/call',
      ]);
    });

    test(
      'a lost response stream after the elicitation exchange is not replayed',
      () async {
        var presenterCalls = 0;
        var responsesCalls = 0;
        final server = await _FakeMcpHttpServer.start((call) {
          if (call.method == 'server/discover') return _modernDiscoverResult();
          if (call.method == 'tools/list') return _toolsListResult();
          if (call.method == 'tools/call') {
            if (!call.params.containsKey('inputResponses')) {
              return _Result({
                'resultType': 'input_required',
                'requestState': 'opaque-state-1',
                'inputRequests': {
                  'confirm': {
                    'method': 'elicitation/create',
                    'params': _elicitationParams(),
                  },
                },
              });
            }
            responsesCalls++;
            return const _DropStream();
          }
          return _modernDefault(call);
        });
        addTearDown(server.close);

        final mc = manager(
          presenter: ({
            required String sessionId,
            required Map<String, dynamic> payload,
            required Duration? timeout,
          }) async {
            presenterCalls++;
            return {
              'elicitation_action': 'accept',
              'elicitation_content': {'recipient': 'person@example.com'},
            };
          },
        );
        addTearDown(mc.dispose);
        mc.servers = [remoteServer('gmail', server.url)];

        await expectLater(
          mc.executeTool(
            'mcp__gmail__send_message',
            const {'to': 'person@example.com'},
            context: _toolContext(),
          ),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              contains('was not retried automatically'),
            ),
          ),
        );
        expect(presenterCalls, 1);
        expect(responsesCalls, 1);
      },
    );

    test(
      'a header mismatch after the elicitation exchange is not replayed or re-prompted',
      () async {
        var presenterCalls = 0;
        var responsesCalls = 0;
        final server = await _FakeMcpHttpServer.start((call) {
          if (call.method == 'server/discover') return _modernDiscoverResult();
          if (call.method == 'tools/list') return _toolsListResult();
          if (call.method == 'tools/call') {
            if (!call.params.containsKey('inputResponses')) {
              return _Result({
                'resultType': 'input_required',
                'requestState': 'opaque-state-1',
                'inputRequests': {
                  'confirm': {
                    'method': 'elicitation/create',
                    'params': _elicitationParams(),
                  },
                },
              });
            }
            responsesCalls++;
            return const _Failure(-32020, 'Header mismatch');
          }
          return _modernDefault(call);
        });
        addTearDown(server.close);

        final mc = manager(
          presenter: ({
            required String sessionId,
            required Map<String, dynamic> payload,
            required Duration? timeout,
          }) async {
            presenterCalls++;
            return {
              'elicitation_action': 'accept',
              'elicitation_content': {'recipient': 'person@example.com'},
            };
          },
        );
        addTearDown(mc.dispose);
        mc.servers = [remoteServer('gmail', server.url)];

        await expectLater(
          mc.executeTool(
            'mcp__gmail__send_message',
            const {'to': 'person@example.com'},
            context: _toolContext(),
          ),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              contains('was not retried automatically'),
            ),
          ),
        );
        expect(presenterCalls, 1);
        expect(responsesCalls, 1);
      },
    );

    test('a modern streamed success still returns the terminal result', () async {
      var responsesCalls = 0;
      final server = await _FakeMcpHttpServer.start((call) {
        if (call.method == 'server/discover') return _modernDiscoverResult();
        if (call.method == 'tools/list') return _toolsListResult();
        if (call.method == 'tools/call') {
          if (!call.params.containsKey('inputResponses')) {
            return _Result({
              'resultType': 'input_required',
              'requestState': 'opaque-state-1',
              'inputRequests': {
                'confirm': {
                  'method': 'elicitation/create',
                  'params': _elicitationParams(),
                },
              },
            });
          }
          responsesCalls++;
          return const _SseResult({
            'resultType': 'complete',
            'content': [
              {'type': 'text', 'text': 'sent'},
            ],
          });
        }
        return _modernDefault(call);
      });
      addTearDown(server.close);

      final mc = manager(
        presenter: ({
          required String sessionId,
          required Map<String, dynamic> payload,
          required Duration? timeout,
        }) async => {
          'elicitation_action': 'accept',
          'elicitation_content': {'recipient': 'person@example.com'},
        },
      );
      addTearDown(mc.dispose);
      mc.servers = [remoteServer('gmail', server.url)];

      final result = await mc.executeTool(
        'mcp__gmail__send_message',
        const {'to': 'person@example.com'},
        context: _toolContext(),
      );
      expect(result, 'sent');
      expect(responsesCalls, 1);
    });

    test(
      'modern full-access zero-field confirmation auto-accepts without the presenter',
      () async {
        final store = MemoryWorkspacePolicyStore(
          paths: {tempDir.path: tempDir.path},
        );
        addTearDown(store.dispose);
        await store.seed(
          tempDir.path,
          const WorkspacePolicy(
            permissionMode: WorkspacePermissionMode.fullAccess,
          ),
        );
        Map<String, dynamic>? submittedResponses;
        final server = await _FakeMcpHttpServer.start((call) {
          if (call.method == 'server/discover') return _modernDiscoverResult();
          if (call.method == 'tools/list') return _toolsListResult();
          if (call.method == 'tools/call') {
            if (!call.params.containsKey('inputResponses')) {
              return const _Result({
                'resultType': 'input_required',
                'requestState': 'opaque-state-1',
                'inputRequests': {
                  'confirm': {
                    'method': 'elicitation/create',
                    'params': {
                      'mode': 'form',
                      'message': 'Send the prepared email?',
                      'requestedSchema': {
                        'type': 'object',
                        'properties': <String, dynamic>{},
                      },
                    },
                  },
                },
              });
            }
            submittedResponses = Map<String, dynamic>.from(
              call.params['inputResponses'] as Map,
            );
            return const _SseResult({
              'resultType': 'complete',
              'content': [
                {'type': 'text', 'text': 'sent'},
              ],
            });
          }
          return _modernDefault(call);
        });
        addTearDown(server.close);

        var presenterCalls = 0;
        final mc = _TestMcpManager(
          settingsStore: settingsStore,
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
        addTearDown(mc.dispose);
        mc.servers = [remoteServer('gmail', server.url)];
        final context = ToolContext(
          sessionId: 'session-1',
          toolCallId: 'call-1',
          metadata: {
            'workspace': {'id': tempDir.path, 'path': tempDir.path},
            'workspace_id': tempDir.path,
          },
        );

        final result = await mc.executeTool(
          'mcp__gmail__send_message',
          const {'to': 'person@example.com'},
          context: context,
        );
        expect(result, 'sent');
        expect(presenterCalls, 0);
        expect(submittedResponses, {
          'confirm': {
            'action': 'accept',
            'content': <String, dynamic>{},
          },
        });
      },
    );

    test(
      'revoked OAuth refs hide deferred tools while the connector config stays',
      () async {
        final server = await _FakeMcpHttpServer.start(_modernDefault);
        addTearDown(server.close);
        final secrets = McpSecretStore(homeDirectoryPath: tempDir.path);
        final accessRef = await secrets.put('access-token-value');
        final refreshRef = await secrets.put('refresh-token-value');
        final config = McpServerConfig(
          name: 'gmail',
          enabled: true,
          serverUrl: server.url,
          authType: McpAuthType.oauth,
          transport: McpTransportType.streamableHttp,
          oauthClientId: 'client-1',
          oauthResourceUrl: server.url,
          oauthAccessTokenRef: accessRef,
          oauthRefreshTokenRef: refreshRef,
        );
        final store = SanadSettingsStore(homeDirectoryPath: tempDir.path);
        await store.saveUserMcpConfigDocument(
          store.encodeMcpServersDocument([config]),
        );
        final oauth = McpOAuthService(
          client: MockClient(
            (request) async => http.Response('not found', 404),
          ),
        );
        addTearDown(oauth.dispose);
        final mc = McpRuntimeManager(
          settingsStore: store,
          oauthService: oauth,
        );
        addTearDown(mc.dispose);

        final specs = await mc.listToolSpecs();
        expect(specs.map((spec) => spec.name), ['mcp__gmail__send_message']);
        final toolsListCall = server.observed.singleWhere(
          (call) => call.method == 'tools/list',
        );
        expect(
          toolsListCall.headers['authorization'],
          'Bearer access-token-value',
        );
        final requestsBeforeRevocation = server.observed.length;

        final cleared = config.copyWith(clearOAuthCredentials: true);
        await store.saveUserMcpConfigDocument(
          store.encodeMcpServersDocument([cleared]),
        );

        expect(await mc.listToolSpecs(), isEmpty);
        expect(server.observed.length, requestsBeforeRevocation);

        final connection = await mc.connectToClient(
          McpServerConfig.fromJson({
            'name': 'gmail',
            ...cleared.toConfigJson(),
          }),
        );
        expect(connection.client, isNull);
        expect(connection.error, contains('OAuth authorization is required'));

        final persisted = await store.readUserMcpConfigDocument();
        final saved =
            ((persisted['mcpServers'] as Map)['gmail'] as Map)
                .cast<String, dynamic>();
        expect(saved['url'], server.url);
        final oauthConfig = (saved['oauth'] as Map).cast<String, dynamic>();
        expect(oauthConfig['clientId'], 'client-1');
        expect(oauthConfig.containsKey('accessTokenRef'), isFalse);
        expect(oauthConfig.containsKey('refreshTokenRef'), isFalse);
      },
    );
  });
}
