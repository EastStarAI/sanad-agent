import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mcp_client/mcp_client.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_config_codec.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_elicitation.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/permissions/workspace_policy.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:test/test.dart';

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
  }) => _TestMcpManager(
    settingsStore: settingsStore,
    workspacePolicyStore: policyStore,
    elicitationPresenter: presenter,
    elicitationTimeout: elicitationTimeout,
    eraProbeTimeout: eraProbeTimeout,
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
        final server = McpServerConfig(
          name: 'legacy-stdio',
          enabled: true,
          authType: McpAuthType.none,
          transport: McpTransportType.stdio,
          command: Platform.resolvedExecutable,
          args: [script],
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
            return const _Failure(-32000, 'backend failed after confirmation');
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
              contains('was not retried automatically'),
            ),
          ),
        );
        expect(presenterCalls, 1);
        expect(callRequests, 2);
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
  });
}
