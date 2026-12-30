import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/cli/cli.dart';
import 'package:sanad_agent/cli/runner/sanad_command_runner.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/sanad_home/runtime_ownership.dart';
import 'package:sanad_agent/core/sanad_home/sanad_home_bootstrap.dart';
import 'package:sanad_agent/core/sanad_home/sanad_home_identity.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/session_repository.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/notifications/session_notification_switch.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_gateway_credentials.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_gateway_endpoint_record.dart';
import 'package:test/test.dart';
import '../../tool/configured_route_home.dart';
import '../support/compiled_agent_cli.dart';
import '../support/isolated_sanad_test_home.dart';
import '../support/live_agent_process.dart';

/// In-memory mock WebSocket implementing the minimal interface required by LocalGatewayCliClient.
class MockWebSocket implements WebSocket {
  final _incomingController = StreamController<dynamic>();
  final List<String> sentMessages = [];
  final List<Completer<String>> _pendingWaiters = [];
  int _consumedCount = 0;
  bool _closed = false;
  final Completer<void> _doneCompleter = Completer<void>();

  void emitFromServer(dynamic data) {
    if (!_closed) {
      _incomingController.add(data);
    }
  }

  void simulateClose([int? closeCode, String? closeReason]) {
    if (!_closed) {
      _closed = true;
      _incomingController.close();
      if (!_doneCompleter.isCompleted) {
        _doneCompleter.complete();
      }
    }
  }

  void simulateError(Object error) {
    if (!_closed) {
      _incomingController.addError(error);
    }
  }

  @override
  void add(dynamic data) {
    if (_closed) throw const SocketException('Socket closed');
    final message = data.toString();
    sentMessages.add(message);
    if (_pendingWaiters.isNotEmpty) {
      _pendingWaiters.removeAt(0).complete(message);
    }
  }

  Future<String> nextSentMessage({
    Duration timeout = const Duration(seconds: 5),
  }) {
    if (_consumedCount < sentMessages.length) {
      return Future.value(sentMessages[_consumedCount++]);
    }
    final completer = Completer<String>();
    _pendingWaiters.add(completer);
    _consumedCount++;
    return completer.future.timeout(timeout);
  }

  /// Waits until at least [count] messages were sent instead of racing a
  /// fixed delay on a slow machine; the bound only turns a hung run into an
  /// actionable failure and reads no message.
  Future<void> waitForSentMessages([int count = 1]) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (sentMessages.length < count) {
      if (DateTime.now().isAfter(deadline)) {
        fail('Expected $count sent message(s), got ${sentMessages.length}.');
      }
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
  }

  @override
  Future close([int? code, String? reason]) async {
    simulateClose(code, reason);
  }

  @override
  StreamSubscription<dynamic> listen(
    void Function(dynamic event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return _incomingController.stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  Future get done => _doneCompleter.future;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeInProcessTurnClient extends CliTurnClientBase {
  final _events = StreamController<CliEvent>.broadcast();
  final bool completeTurn;
  AgentTurnRequest? request;
  bool disposed = false;
  int stopCount = 0;

  FakeInProcessTurnClient({this.completeTurn = true});

  @override
  Stream<CliEvent> get eventStream => _events.stream;

  @override
  Stream<CliConnectionState> get stateStream => const Stream.empty();

  @override
  Future<String> dispatchTurnRequest(AgentTurnRequest request) async {
    this.request = request;
    if (!completeTurn) return request.requestId ?? 'fake-request';
    scheduleMicrotask(() {
      _events
        ..add(
          CliAssistantChunkEvent(
            content: 'standalone response',
            sessionId: request.sessionId,
          ),
        )
        ..add(
          CliTurnCompleteEvent(
            finalMessage: 'standalone response',
            sessionId: request.sessionId,
          ),
        );
    });
    return request.requestId ?? 'fake-request';
  }

  @override
  Future<void> stop({required String sessionId, String? runId}) async {
    stopCount++;
  }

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
  }) async {}

  @override
  Future<void> dispose() async {
    disposed = true;
    await _events.close();
  }
}

Future<int> _runTargeted(SanadCommandRunner runner, List<String> arguments) {
  return runner.run([...arguments, '--execution-root', Directory.current.path]);
}

/// Minimal authenticated loopback gateway that deliberately answers `/health`
/// slower than the legacy 300 ms discovery deadline and completes one `think`
/// turn over WebSocket.
class DelayedHealthyGateway {
  DelayedHealthyGateway._(
    this.server,
    this.healthDelay,
    this.holdFirstHealthReplyUntilRetry,
    this.finalAnswer,
  );

  final HttpServer server;
  final Duration healthDelay;
  final bool holdFirstHealthReplyUntilRetry;
  final String finalAnswer;
  final Completer<void> _retryHealthArrived = Completer<void>();
  final Completer<void> _firstHealthReplyAttempted = Completer<void>();

  int healthRequests = 0;
  int socketConnections = 0;
  String? socketToken;
  final List<Map<String, dynamic>> receivedEnvelopes = [];

  String get gatewayUrl => 'ws://127.0.0.1:${server.port}/gateway';

  static Future<DelayedHealthyGateway> start({
    required String homeId,
    Duration healthDelay = const Duration(milliseconds: 450),
    bool holdFirstHealthReplyUntilRetry = false,
    String finalAnswer = 'attached gateway answer',
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final gateway = DelayedHealthyGateway._(
      server,
      healthDelay,
      holdFirstHealthReplyUntilRetry,
      finalAnswer,
    );

    server.listen((request) async {
      if (request.uri.path == '/health') {
        final index = gateway.healthRequests++;
        if (index > 0 && gateway.holdFirstHealthReplyUntilRetry) {
          // The retry's arrival releases the first handler's late reply; the
          // real 2 s client timeout is what produced this retry.
          if (!gateway._retryHealthArrived.isCompleted) {
            gateway._retryHealthArrived.complete();
          }
        }
        if (index == 0 && gateway.holdFirstHealthReplyUntilRetry) {
          await gateway._retryHealthArrived.future;
        } else {
          await Future<void>.delayed(gateway.healthDelay);
        }
        if (index > 0 && gateway.holdFirstHealthReplyUntilRetry) {
          // Hold the retry's answer until the timed-out first handler has
          // attempted its late reply, so the test observes one ordered race.
          await gateway._firstHealthReplyAttempted.future;
        }
        try {
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            // A real daemon reports the Home identity it serves; discovery now
            // refuses a healthy answer that belongs to another Home.
            ..write(jsonEncode({'status': 'ok', 'home_id': homeId}));
          await request.response.close();
        } catch (_) {
          // A probe that timed out cancels its request; the late answer is
          // irrelevant because that attempt already failed.
        } finally {
          if (index == 0 && !gateway._firstHealthReplyAttempted.isCompleted) {
            gateway._firstHealthReplyAttempted.complete();
          }
        }
        return;
      }

      if (WebSocketTransformer.isUpgradeRequest(request)) {
        gateway.socketConnections++;
        gateway.socketToken =
            request.headers.value('x-sanad-gateway-token') ??
            request.headers.value('authorization');
        final socket = await WebSocketTransformer.upgrade(request);
        socket.listen((dynamic raw) {
          final decoded = jsonDecode(raw.toString());
          if (decoded is Map) {
            final envelope = Map<String, dynamic>.from(decoded);
            gateway.receivedEnvelopes.add(envelope);
            socket.add(jsonEncode(_turnCompleteFrame(envelope, gateway)));
          }
        });
        return;
      }

      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
    });

    return gateway;
  }

  static Map<String, dynamic> _turnCompleteFrame(
    Map<String, dynamic> envelope,
    DelayedHealthyGateway gateway,
  ) {
    final payload = envelope['payload'];
    final sessionId = payload is Map ? payload['session_id']?.toString() : null;
    return {
      'type': 'device_event',
      'session_id': sessionId,
      'event': {
        'type': 'turn_complete',
        'session_id': sessionId,
        'payload': {
          'text': gateway.finalAnswer,
          'model': 'test-model',
          'provider': 'test-provider',
        },
      },
    };
  }

  Future<void> close() async {
    await server.close(force: true);
  }
}

void _writeOwnerOnly(String path, String contents) {
  File(path).writeAsStringSync(contents);
  if (!Platform.isWindows) Process.runSync('chmod', ['600', path]);
}

void main() {
  useIsolatedSanadTestHome();
  group('Headless One-Shot Execution (sanad run)', () {
    late StringBuffer stdoutBuffer;
    late StringBuffer stderrBuffer;
    late MockWebSocket mockSocket;
    late LocalGatewayCliClient client;

    setUp(() async {
      stdoutBuffer = StringBuffer();
      stderrBuffer = StringBuffer();
      mockSocket = MockWebSocket();

      client = LocalGatewayCliClient(
        gatewayUri: Uri.parse('ws://127.0.0.1:58085/gateway'),
        token: 'test-token',
        autoReconnect: false,
        connectTimeout: const Duration(seconds: 1),
        requestTimeout: const Duration(seconds: 1),
        connector: (uri, {headers, timeout}) async => mockSocket,
      );
      await client.connect();
    });

    tearDown(() async {
      await client.dispose();
    });

    test('executes one-shot task and streams tokens in real time', () async {
      final runner = SanadCommandRunner(
        stdoutSink: stdoutBuffer,
        stderrSink: stderrBuffer,
        client: client,
        stdinReader: () async => null,
      );

      final runFuture = _runTargeted(runner, [
        'run',
        'Translate "hello" to French',
      ]);

      // Wait for think command to be sent over mock socket
      await mockSocket.waitForSentMessages();
      expect(mockSocket.sentMessages.length, 1);
      final sentEnvelope =
          jsonDecode(mockSocket.sentMessages.single) as Map<String, dynamic>;
      expect(sentEnvelope['command'], 'think');
      final payload = sentEnvelope['payload'] as Map<String, dynamic>;
      expect(payload['message'], 'Translate "hello" to French');
      final sessionId = payload['session_id'] as String;

      // Simulate streaming assistant chunks
      mockSocket.emitFromServer(
        jsonEncode({
          'type': 'device_event',
          'session_id': sessionId,
          'event': {
            'type': 'thought_stream',
            'session_id': sessionId,
            'payload': {'delta': 'Bonjour'},
          },
        }),
      );
      mockSocket.emitFromServer(
        jsonEncode({
          'type': 'device_event',
          'session_id': sessionId,
          'event': {
            'type': 'thought_stream',
            'session_id': sessionId,
            'payload': {'delta': '!'},
          },
        }),
      );

      // Simulate turn completion
      mockSocket.emitFromServer(
        jsonEncode({
          'type': 'device_event',
          'session_id': sessionId,
          'event': {
            'type': 'turn_complete',
            'session_id': sessionId,
            'payload': {
              'text': 'Bonjour!',
              'usage': {'total_tokens': 12},
            },
          },
        }),
      );

      final exitCode = await runFuture;
      expect(exitCode, 0);
      final out = stdoutBuffer.toString();
      expect(out, contains('Bonjour!'));
      expect(
        out,
        contains('Sanad Agent — Executing turn for session: $sessionId'),
      );
    });

    test('passes an explicit medium thinking mode to the daemon', () async {
      final runner = SanadCommandRunner(
        stdoutSink: stdoutBuffer,
        stderrSink: stderrBuffer,
        client: client,
        stdinReader: () async => null,
      );

      final runFuture = _runTargeted(runner, [
        'run',
        'Use medium reasoning',
        '--thinking-mode',
        'medium',
      ]);

      await mockSocket.waitForSentMessages();
      final sentEnvelope =
          jsonDecode(mockSocket.sentMessages.single) as Map<String, dynamic>;
      final payload = sentEnvelope['payload'] as Map<String, dynamic>;
      expect(payload['thinking_mode'], 'medium');
      final sessionId = payload['session_id'] as String;
      mockSocket.emitFromServer(
        jsonEncode({
          'type': 'device_event',
          'session_id': sessionId,
          'event': {
            'type': 'turn_complete',
            'session_id': sessionId,
            'payload': {'text': 'Done'},
          },
        }),
      );

      expect(await runFuture, 0);
    });

    group('--settings conversation hooks', () {
      const twoHookDocument = {
        'hooks': {
          'SessionStart': [
            {
              'hooks': [
                {'type': 'command', 'command': 'echo one'},
              ],
            },
          ],
          'Stop': [
            {
              'hooks': [
                {'type': 'command', 'command': 'echo two'},
              ],
            },
          ],
        },
      };

      File writeSettings(String content) {
        final dir = Directory.systemTemp.createTempSync('run-settings-');
        addTearDown(() => dir.deleteSync(recursive: true));
        final file = File('${dir.path}/settings.json')
          ..writeAsStringSync(content);
        return file;
      }

      Future<Map<String, dynamic>> answerCapabilities({
        required bool supported,
      }) async {
        await mockSocket.waitForSentMessages(1);
        final envelope =
            jsonDecode(mockSocket.sentMessages.first) as Map<String, dynamic>;
        expect(envelope['type'], 'get_capabilities');
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'capabilities',
            'request_id': envelope['request_id'],
            'payload': {
              'capabilities': {if (supported) 'conversation_hooks_v1': true},
            },
          }),
        );
        return envelope;
      }

      Future<Map<String, dynamic>> nextThinkPayload() async {
        await mockSocket.waitForSentMessages(2);
        final envelope =
            jsonDecode(mockSocket.sentMessages[1]) as Map<String, dynamic>;
        expect(envelope['command'], 'think');
        return envelope['payload'] as Map<String, dynamic>;
      }

      void completeThink(Map<String, dynamic> payload) {
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': payload['session_id'],
            'event': {
              'type': 'turn_complete',
              'session_id': payload['session_id'],
              'payload': {'text': 'Done'},
            },
          }),
        );
      }

      SanadCommandRunner commandRunner() => SanadCommandRunner(
        stdoutSink: stdoutBuffer,
        stderrSink: stderrBuffer,
        client: client,
        stdinReader: () async => null,
      );

      test(
        'sends the validated document and announces the hook count',
        () async {
          final file = writeSettings(jsonEncode(twoHookDocument));
          final runFuture = _runTargeted(commandRunner(), [
            'run',
            'hi',
            '--settings',
            file.path,
          ]);
          await answerCapabilities(supported: true);
          final payload = await nextThinkPayload();

          final sessionMetadata =
              payload['session_metadata'] as Map<String, dynamic>;
          expect(sessionMetadata['conversation_hooks'], twoHookDocument);
          expect(sessionMetadata['run_command'], isTrue);

          completeThink(payload);
          expect(await runFuture, 0);
          expect(stderrBuffer.toString(), contains('2 conversation hook(s)'));
        },
      );

      test('sends an empty hooks object as the clear document', () async {
        final file = writeSettings('{"hooks": {}}');
        final runFuture = _runTargeted(commandRunner(), [
          'run',
          'hi',
          '--settings',
          file.path,
        ]);
        await answerCapabilities(supported: true);
        final payload = await nextThinkPayload();

        expect(
          (payload['session_metadata'] as Map)['conversation_hooks'],
          const {'hooks': <String, dynamic>{}},
        );
        completeThink(payload);
        expect(await runFuture, 0);
        expect(stderrBuffer.toString(), contains('0 conversation hook(s)'));
      });

      test('suppresses the hook count line with --quiet', () async {
        final file = writeSettings(jsonEncode(twoHookDocument));
        final runFuture = _runTargeted(commandRunner(), [
          'run',
          'hi',
          '--quiet',
          '--settings',
          file.path,
        ]);
        await answerCapabilities(supported: true);
        final payload = await nextThinkPayload();
        completeThink(payload);

        expect(await runFuture, 0);
        expect(
          stderrBuffer.toString(),
          isNot(contains('conversation hook(s)')),
        );
      });

      test('fails with exit 2 and dispatches nothing when the Agent lacks '
          'the capability', () async {
        final file = writeSettings(jsonEncode(twoHookDocument));
        final runFuture = _runTargeted(commandRunner(), [
          'run',
          'hi',
          '--settings',
          file.path,
        ]);
        await answerCapabilities(supported: false);

        expect(await runFuture, 2);
        expect(mockSocket.sentMessages, hasLength(1));
        expect(stderrBuffer.toString(), contains('--settings'));
        expect(stderrBuffer.toString(), contains('conversation_hooks_v1'));
      });

      test('refuses before sending anything when the gateway is not on '
          'this machine', () async {
        final remoteClient = LocalGatewayCliClient(
          gatewayUri: Uri.parse('ws://192.0.2.1:58085/gateway'),
          token: 'test-token',
          autoReconnect: false,
          connectTimeout: const Duration(seconds: 1),
          requestTimeout: const Duration(seconds: 1),
          connector: (uri, {headers, timeout}) async => mockSocket,
        );
        addTearDown(remoteClient.dispose);
        // No connect(): the refusal must happen before anything is sent,
        // and the shared mock socket is already listened to by [client].
        final remoteRunner = SanadCommandRunner(
          stdoutSink: stdoutBuffer,
          stderrSink: stderrBuffer,
          client: remoteClient,
          stdinReader: () async => null,
        );
        final file = writeSettings(jsonEncode(twoHookDocument));

        final code = await _runTargeted(remoteRunner, [
          'run',
          'hi',
          '--settings',
          file.path,
        ]);

        expect(code, 2);
        expect(mockSocket.sentMessages, isEmpty);
        expect(stderrBuffer.toString(), contains('--settings'));
      });

      test('an empty or blank --settings value exits 2 without dispatch', () async {
        for (final value in ['', '   ']) {
          stderrBuffer.clear();
          final code = await _runTargeted(commandRunner(), [
            'run',
            'hi',
            '--settings',
            value,
          ]);
          expect(code, 2, reason: 'value=<$value>');
          expect(mockSocket.sentMessages, isEmpty, reason: 'value=<$value>');
          expect(stderrBuffer.toString(), contains('--settings'));
        }
      });

      test('a busy-conversation refusal maps to exit 2 with one plain '
          'sentence', () async {
        final file = writeSettings(jsonEncode(twoHookDocument));
        final runFuture = _runTargeted(commandRunner(), [
          'run',
          'hi',
          '--settings',
          file.path,
        ]);
        await answerCapabilities(supported: true);
        final payload = await nextThinkPayload();
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': payload['session_id'],
            'event': {
              'type': 'turn_complete',
              'session_id': payload['session_id'],
              'payload': {
                'text':
                    'This conversation is busy, so --settings hooks were '
                    'not applied and no turn was queued.',
                'error_code': 'conversation_hooks_busy',
              },
            },
          }),
        );

        expect(await runFuture, 2);
        expect(stderrBuffer.toString(), contains('busy'));
      });

      for (final (name, content) in <(String, String)>[
        ('an extra top-level key', '{"hooks": {}, "theme": "dark"}'),
        ('malformed JSON', '{not json'),
        ('an unsupported event', '{"hooks": {"Bogus": []}}'),
        ('an empty file', '   '),
        ('a document without hooks', '{}'),
        (
          'an unsupported entry type',
          '{"hooks": {"Stop": [{"hooks": [{"type": "prompt", "command": "x"}]}]}}',
        ),
      ]) {
        test('fails with exit 2 and dispatches nothing for $name', () async {
          final file = writeSettings(content);
          final exitCode = await _runTargeted(commandRunner(), [
            'run',
            'hi',
            '--settings',
            file.path,
          ]);

          expect(exitCode, 2, reason: content);
          expect(mockSocket.sentMessages, isEmpty, reason: content);
          expect(stderrBuffer.toString(), contains('--settings'));
        });
      }
    });

    test(
      'dispatches the catalog-only route default thinking when unflagged',
      () async {
        const catalogModel = 'catalog-only-review-model';
        await SanadHomeBootstrap.identity().writeConfigText(
          'models_dev_cache.json',
          jsonEncode({
            'opencode-go': {
              'models': {
                catalogModel: {
                  'reasoning': true,
                  'reasoning_options': [
                    {
                      'type': 'effort',
                      'values': ['low', 'high'],
                      'default': 'high',
                    },
                  ],
                },
              },
            },
          }),
        );
        final db = AgentStateDatabase.atPath(getSanadStateHome());
        try {
          ProviderInstanceRepository(db).createInstance(
            ProviderInstance(
              id: 'route-provider',
              templateId: 'opencode-go',
              displayName: 'Route Provider',
              protocol: ProviderProtocol.openaiCompatible,
              authMethod: ProviderAuthMethod.apiKey,
              defaultModel: catalogModel,
              status: InstanceStatus.ready,
              isDefault: true,
              configRevision: 1,
              credentialRevision: 1,
              createdAt: DateTime.now(),
              updatedAt: DateTime.now(),
            ),
          );
        } finally {
          db.dispose();
        }

        final runner = SanadCommandRunner(
          stdoutSink: stdoutBuffer,
          stderrSink: stderrBuffer,
          client: client,
          stdinReader: () async => null,
        );

        final runFuture = _runTargeted(runner, [
          'run',
          'Use the route default',
        ]);
        await mockSocket.waitForSentMessages();
        final sentEnvelope =
            jsonDecode(mockSocket.sentMessages.single) as Map<String, dynamic>;
        final payload = sentEnvelope['payload'] as Map<String, dynamic>;
        expect(payload['model'], catalogModel);
        expect(payload['provider_instance_id'], 'route-provider');
        expect(payload['thinking_mode'], 'high');

        final sessionId = payload['session_id'] as String;
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'turn_complete',
              'session_id': sessionId,
              'payload': {'text': 'Done'},
            },
          }),
        );

        expect(await runFuture, 0);
      },
    );

    test('supports one-shot execution via top-level -p flag', () async {
      final runner = SanadCommandRunner(
        stdoutSink: stdoutBuffer,
        stderrSink: stderrBuffer,
        client: client,
        stdinReader: () async => null,
      );

      final runFuture = _runTargeted(runner, ['-p', 'List active tasks']);

      await mockSocket.waitForSentMessages();
      expect(mockSocket.sentMessages.length, 1);
      final sentEnvelope =
          jsonDecode(mockSocket.sentMessages.single) as Map<String, dynamic>;
      final payload = sentEnvelope['payload'] as Map<String, dynamic>;
      expect(payload['message'], 'List active tasks');
      final sessionId = payload['session_id'] as String;

      mockSocket.emitFromServer(
        jsonEncode({
          'type': 'device_event',
          'session_id': sessionId,
          'event': {
            'type': 'final_answer',
            'session_id': sessionId,
            'payload': {'text': 'Task 1, Task 2'},
          },
        }),
      );

      final exitCode = await runFuture;
      expect(exitCode, 0);
      expect(stdoutBuffer.toString(), contains('Task 1, Task 2'));
    });

    test('supports session targeting override via --session', () async {
      final runner = SanadCommandRunner(
        stdoutSink: stdoutBuffer,
        stderrSink: stderrBuffer,
        client: client,
        stdinReader: () async => null,
      );

      final runFuture = _runTargeted(runner, [
        'run',
        'Continue previous topic',
        '--session',
        'custom-sess-777',
      ]);

      await mockSocket.waitForSentMessages();
      final sentEnvelope =
          jsonDecode(mockSocket.sentMessages.single) as Map<String, dynamic>;
      final payload = sentEnvelope['payload'] as Map<String, dynamic>;
      expect(payload['session_id'], 'custom-sess-777');
      expect(payload['message'], 'Continue previous topic');

      mockSocket.emitFromServer(
        jsonEncode({
          'type': 'device_event',
          'session_id': 'custom-sess-777',
          'event': {
            'type': 'turn_complete',
            'session_id': 'custom-sess-777',
            'payload': {'text': 'Continuing topic...'},
          },
        }),
      );

      final exitCode = await runFuture;
      expect(exitCode, 0);
    });

    test(
      'a pinned session without route flags dispatches the session route',
      () async {
      final outDir = Directory.systemTemp.createTempSync('sanad-run-out-');
      addTearDown(() {
        if (outDir.existsSync()) outDir.deleteSync(recursive: true);
      });
      final db = AgentStateDatabase.atPath(getSanadStateHome());
      try {
        SessionRepository(db).saveSession(
          SessionState(
            sessionId: 'custom-sess-777',
            model: 'session-model',
            providerId: 'session-provider',
            thinkingMode: 'high',
            createdAt: DateTime.now(),
            updatedAt: DateTime.now(),
          ),
        );
      } finally {
        db.dispose();
      }

      final runner = SanadCommandRunner(
        stdoutSink: stdoutBuffer,
        stderrSink: stderrBuffer,
        client: client,
        stdinReader: () async => null,
      );

      final runFuture = _runTargeted(runner, [
        'run',
        'Continue previous topic',
        '--session',
        'custom-sess-777',
        '--out-dir',
        outDir.path,
      ]);

      await mockSocket.waitForSentMessages();
      final sentEnvelope =
          jsonDecode(mockSocket.sentMessages.single) as Map<String, dynamic>;
      final payload = sentEnvelope['payload'] as Map<String, dynamic>;
      expect(payload['session_id'], 'custom-sess-777');
      expect(payload['model'], 'session-model');
      expect(payload['provider_instance_id'], 'session-provider');
      expect(payload.containsKey('thinking_mode'), isFalse);

      mockSocket.emitFromServer(
        jsonEncode({
          'type': 'device_event',
          'session_id': 'custom-sess-777',
          'event': {
            'type': 'turn_complete',
            'session_id': 'custom-sess-777',
            'payload': {'text': 'Continuing topic...'},
          },
        }),
      );

      final exitCode = await runFuture;
      expect(exitCode, 0);

      // The artifact names the dispatched instance beside the adapter label.
      final result =
          jsonDecode(File('${outDir.path}/result.json').readAsStringSync())
              as Map<String, dynamic>;
      expect(result['provider_instance_id'], 'session-provider');

      // An explicit --model wins for that dimension; the provider still comes
      // from the session.
      final overrideFuture = _runTargeted(runner, [
        'run',
        'Continue previous topic',
        '--session',
        'custom-sess-777',
        '--model',
        'override-model',
      ]);

      await mockSocket.waitForSentMessages(2);
      final overrideEnvelope =
          jsonDecode(mockSocket.sentMessages[1]) as Map<String, dynamic>;
      final overridePayload =
          overrideEnvelope['payload'] as Map<String, dynamic>;
      expect(overridePayload['model'], 'override-model');
      expect(overridePayload['provider_instance_id'], 'session-provider');
      expect(overridePayload.containsKey('thinking_mode'), isFalse);

      mockSocket.emitFromServer(
        jsonEncode({
          'type': 'device_event',
          'session_id': 'custom-sess-777',
          'event': {
            'type': 'turn_complete',
            'session_id': 'custom-sess-777',
            'payload': {'text': 'Continuing with override...'},
          },
        }),
      );

      final overrideExit = await overrideFuture;
      expect(overrideExit, 0);

      // Resolving the stored route never rewrites it: the session keeps its
      // model, provider and thinking mode for the next turn.
      final afterDb = AgentStateDatabase.atPath(getSanadStateHome());
      try {
        final stored = SessionRepository(
          afterDb,
        ).getSessionRecord('custom-sess-777');
        expect(stored?.model, 'session-model');
        expect(stored?.providerId, 'session-provider');
        expect(stored?.thinkingMode, 'high');
      } finally {
        afterDb.dispose();
      }
      },
    );

    test(
      'a pinned session with an unavailable stored route fails before dispatch',
      () async {
      final db = AgentStateDatabase.atPath(getSanadStateHome());
      try {
        ProviderInstanceRepository(db).createInstance(
          ProviderInstance(
            id: 'other-provider',
            templateId: 'openai',
            displayName: 'Other Provider',
            protocol: ProviderProtocol.openaiCompatible,
            authMethod: ProviderAuthMethod.apiKey,
            defaultModel: 'other-model',
            status: InstanceStatus.ready,
            isDefault: true,
            createdAt: DateTime.now(),
            updatedAt: DateTime.now(),
          ),
        );
        SessionRepository(db).saveSession(
          SessionState(
            sessionId: 'custom-sess-777',
            model: 'retired-model',
            providerId: 'retired-provider',
            createdAt: DateTime.now(),
            updatedAt: DateTime.now(),
          ),
        );
      } finally {
        db.dispose();
      }

      final runner = SanadCommandRunner(
        stdoutSink: stdoutBuffer,
        stderrSink: stderrBuffer,
        client: client,
        stdinReader: () async => null,
      );

      final exitCode = await _runTargeted(runner, [
        'run',
        'Continue previous topic',
        '--session',
        'custom-sess-777',
      ]);

      expect(exitCode, 1);
      expect(stderrBuffer.toString(), contains('retired-provider'));
      expect(stderrBuffer.toString(), contains('--provider'));
      expect(mockSocket.sentMessages, isEmpty);
      },
    );
  });

  group('Unix Pipe & Stdin Reader', () {
    late StringBuffer stdoutBuffer;
    late StringBuffer stderrBuffer;
    late MockWebSocket mockSocket;
    late LocalGatewayCliClient client;

    setUp(() async {
      stdoutBuffer = StringBuffer();
      stderrBuffer = StringBuffer();
      mockSocket = MockWebSocket();

      client = LocalGatewayCliClient(
        gatewayUri: Uri.parse('ws://127.0.0.1:58085/gateway'),
        token: 'test-token',
        connector: (uri, {headers, timeout}) async => mockSocket,
      );
      await client.connect();
    });

    tearDown(() async {
      await client.dispose();
    });

    test(
      'concatenates prompt with piped input from stdin (e.g. cat file | sanad run "analyze")',
      () async {
        final runner = SanadCommandRunner(
          stdoutSink: stdoutBuffer,
          stderrSink: stderrBuffer,
          client: client,
          stdinReader: () async =>
              'Error 404 at /api/data\nError 500 at /api/auth',
        );

        final runFuture = _runTargeted(runner, [
          'run',
          'Find root cause of these errors:',
        ]);

        await mockSocket.waitForSentMessages();
        final sentEnvelope =
            jsonDecode(mockSocket.sentMessages.single) as Map<String, dynamic>;
        final payload = sentEnvelope['payload'] as Map<String, dynamic>;

        expect(
          payload['message'],
          'Find root cause of these errors:\n\nError 404 at /api/data\nError 500 at /api/auth',
        );

        final sessionId = payload['session_id'] as String;
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'turn_complete',
              'session_id': sessionId,
              'payload': {'text': 'Root causes identified.'},
            },
          }),
        );

        final exitCode = await runFuture;
        expect(exitCode, 0);
      },
    );

    test(
      '--no-stdin ignores piped input so a shell read loop keeps its input',
      () async {
        var stdinReads = 0;
        final runner = SanadCommandRunner(
          stdoutSink: stdoutBuffer,
          stderrSink: stderrBuffer,
          client: client,
          stdinReader: () async {
            stdinReads++;
            return 'model-a\nmodel-b';
          },
        );

        final runFuture = _runTargeted(runner, [
          'run',
          '--no-stdin',
          'Loop safe turn',
        ]);

        await mockSocket.waitForSentMessages();
        final sentEnvelope =
            jsonDecode(mockSocket.sentMessages.single) as Map<String, dynamic>;
        final payload = sentEnvelope['payload'] as Map<String, dynamic>;

        // The caller's stdin belongs to the loop, not to the prompt.
        expect(stdinReads, 0);
        expect(payload['message'], 'Loop safe turn');

        final sessionId = payload['session_id'] as String;
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'turn_complete',
              'session_id': sessionId,
              'payload': {'text': 'Loop turn done.'},
            },
          }),
        );

        final exitCode = await runFuture;
        expect(exitCode, 0);
      },
    );

    test(
      'uses piped input as prompt when no rest argument is provided',
      () async {
        final runner = SanadCommandRunner(
          stdoutSink: stdoutBuffer,
          stderrSink: stderrBuffer,
          client: client,
          stdinReader: () async => 'Generate a random UUID in Dart',
        );

        final runFuture = _runTargeted(runner, ['run']);

        await mockSocket.waitForSentMessages();
        final sentEnvelope =
            jsonDecode(mockSocket.sentMessages.single) as Map<String, dynamic>;
        final payload = sentEnvelope['payload'] as Map<String, dynamic>;
        expect(payload['message'], 'Generate a random UUID in Dart');

        final sessionId = payload['session_id'] as String;
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'turn_complete',
              'session_id': sessionId,
              'payload': {'text': 'Uuid().v4()'},
            },
          }),
        );

        final exitCode = await runFuture;
        expect(exitCode, 0);
        expect(stdoutBuffer.toString(), contains('Uuid().v4()'));
      },
    );
  });

  group('Output Modes: --quiet and --json', () {
    late StringBuffer stdoutBuffer;
    late StringBuffer stderrBuffer;
    late MockWebSocket mockSocket;
    late LocalGatewayCliClient client;

    setUp(() async {
      stdoutBuffer = StringBuffer();
      stderrBuffer = StringBuffer();
      mockSocket = MockWebSocket();

      client = LocalGatewayCliClient(
        gatewayUri: Uri.parse('ws://127.0.0.1:58085/gateway'),
        token: 'test-token',
        connector: (uri, {headers, timeout}) async => mockSocket,
      );
      await client.connect();
    });

    tearDown(() async {
      await client.dispose();
    });

    test(
      '--quiet suppresses headers, tool logs, and outputs only the final assistant text',
      () async {
        final runner = SanadCommandRunner(
          stdoutSink: stdoutBuffer,
          stderrSink: stderrBuffer,
          client: client,
          stdinReader: () async => null,
        );

        final runFuture = _runTargeted(runner, [
          'run',
          'Run doctor check',
          '--quiet',
        ]);

        await mockSocket.waitForSentMessages();
        final sentEnvelope =
            jsonDecode(mockSocket.sentMessages.single) as Map<String, dynamic>;
        final sessionId = sentEnvelope['payload']['session_id'] as String;

        // Simulate tool call and result
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'tool_call',
              'payload': {
                'tool_name': 'check_health',
                'tool_call_id': 'call-1',
                'arguments': {},
              },
            },
          }),
        );
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'tool_result',
              'payload': {
                'tool_name': 'check_health',
                'tool_call_id': 'call-1',
                'result': 'All systems healthy',
              },
            },
          }),
        );

        // Assistant chunks
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'thought_stream',
              'payload': {'delta': 'System is optimal.'},
            },
          }),
        );

        // Turn complete
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'turn_complete',
              'payload': {'text': 'System is optimal.'},
            },
          }),
        );

        final exitCode = await runFuture;
        expect(exitCode, 0);

        final output = stdoutBuffer.toString();
        // Verifies output contains ONLY the assistant text
        expect(output.trim(), 'System is optimal.');
        expect(output, isNot(contains('Sanad Agent')));
        expect(output, isNot(contains('Calling tool')));
        expect(output, isNot(contains('completed ✓')));
      },
    );

    test(
      '--json outputs structured JSON object with text, tool executions, and usage',
      () async {
        final runner = SanadCommandRunner(
          stdoutSink: stdoutBuffer,
          stderrSink: stderrBuffer,
          client: client,
          stdinReader: () async => null,
        );

        final runFuture = _runTargeted(runner, [
          'run',
          'Inspect files',
          '--json',
          '-m',
          'gpt-4o',
        ]);

        await mockSocket.waitForSentMessages();
        final sentEnvelope =
            jsonDecode(mockSocket.sentMessages.single) as Map<String, dynamic>;
        final sessionId = sentEnvelope['payload']['session_id'] as String;

        // Tool call
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'tool_call',
              'payload': {
                'tool_name': 'read_file',
                'tool_call_id': 't-call-99',
                'arguments': {'path': 'pubspec.yaml'},
              },
            },
          }),
        );

        // Tool result
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'tool_result',
              'payload': {
                'tool_name': 'read_file',
                'tool_call_id': 't-call-99',
                'result': 'name: sanad_agent',
                'is_error': false,
              },
            },
          }),
        );

        // Assistant chunks
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'thought_stream',
              'payload': {'delta': 'The package name is sanad_agent.'},
            },
          }),
        );

        // Turn complete with usage and model metadata
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'turn_complete',
              'payload': {
                'text': 'The package name is sanad_agent.',
                'model': 'gpt-4o',
                'provider': 'openai',
                'usage': {
                  'prompt_tokens': 150,
                  'completion_tokens': 45,
                  'total_tokens': 195,
                },
              },
            },
          }),
        );

        final exitCode = await runFuture;
        expect(exitCode, 0);

        final rawOutput = stdoutBuffer.toString().trim();
        final parsed = jsonDecode(rawOutput) as Map<String, dynamic>;

        expect(parsed['exit_code'], 0);
        expect(parsed['session_id'], sessionId);
        expect(parsed['text'], 'The package name is sanad_agent.');
        expect(parsed['model'], 'gpt-4o');
        expect(parsed['provider'], 'openai');

        final tools = parsed['tool_executions'] as List;
        expect(tools.length, 1);
        final tool = tools.first as Map<String, dynamic>;
        expect(tool['tool_name'], 'read_file');
        expect(tool['tool_call_id'], 't-call-99');
        expect(tool['arguments'], {'path': 'pubspec.yaml'});
        expect(tool['result'], 'name: sanad_agent');
        expect(tool['is_error'], isFalse);

        final usage = parsed['usage'] as Map<String, dynamic>;
        expect(usage['total_tokens'], 195);
      },
    );
  });

  group('Non-Interactive Tool Permissions', () {
    late StringBuffer stdoutBuffer;
    late StringBuffer stderrBuffer;
    late MockWebSocket mockSocket;
    late LocalGatewayCliClient client;

    setUp(() async {
      stdoutBuffer = StringBuffer();
      stderrBuffer = StringBuffer();
      mockSocket = MockWebSocket();

      client = LocalGatewayCliClient(
        gatewayUri: Uri.parse('ws://127.0.0.1:58085/gateway'),
        token: 'test-token',
        connector: (uri, {headers, timeout}) async => mockSocket,
      );
      await client.connect();
    });

    tearDown(() async {
      await client.dispose();
    });

    test(
      'leaves tool permission request pending under default restricted policy without auto-denying',
      () async {
        final runner = SanadCommandRunner(
          stdoutSink: stdoutBuffer,
          stderrSink: stderrBuffer,
          client: client,
          stdinReader: () async => null,
        );

        final runFuture = _runTargeted(runner, [
          'run',
          'Execute dangerous shell script',
        ]);

        final firstMsg = await mockSocket.nextSentMessage();
        final sentEnvelope = jsonDecode(firstMsg) as Map<String, dynamic>;
        final sessionId = sentEnvelope['payload']['session_id'] as String;

        // Simulate gated permission request
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'tool_permission_request',
              'payload': {
                'request_id': 'perm-req-42',
                'tool_name': 'run_terminal_command',
                'permission_class': 'elevated',
              },
            },
          }),
        );

        await pumpEventQueue();

        // Must NOT auto-deny; sentMessages must still only contain the initial think command
        expect(mockSocket.sentMessages.length, 1);
        expect(
          stderrBuffer.toString(),
          contains(
            'Notice: Gated tool "run_terminal_command" requires permission for session $sessionId (request perm-req-42)',
          ),
        );

        // Complete turn subsequently
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'turn_complete',
              'payload': {
                'text': 'Permission pending; awaiting external resolution.',
              },
            },
          }),
        );

        final exitCode = await runFuture;
        expect(exitCode, 0);
      },
    );

    test(
      'auto-approves tool permission request only with allow-all-tools',
      () async {
        final runner = SanadCommandRunner(
          stdoutSink: stdoutBuffer,
          stderrSink: stderrBuffer,
          client: client,
          stdinReader: () async => null,
        );

        final runFuture = _runTargeted(runner, [
          'run',
          'Run script with full access',
          '--allow-all-tools',
        ]);

        final firstMsg = await mockSocket.nextSentMessage();
        final sentEnvelope = jsonDecode(firstMsg) as Map<String, dynamic>;
        final sessionId = sentEnvelope['payload']['session_id'] as String;

        // Simulate tool permission request
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'tool_permission_request',
              'payload': {
                'request_id': 'perm-req-99',
                'tool_name': 'run_terminal_command',
                'permission_class': 'elevated',
              },
            },
          }),
        );

        final responseMsg =
            jsonDecode(await mockSocket.nextSentMessage())
                as Map<String, dynamic>;
        expect(responseMsg['command'], 'tool_permission_response');
        final respPayload = responseMsg['payload'] as Map<String, dynamic>;
        expect(respPayload['request_id'], 'perm-req-99');
        expect(respPayload['allowed'], isTrue);
        expect(respPayload['decision'], 'allow');

        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'turn_complete',
              'payload': {'text': 'Command executed.'},
            },
          }),
        );

        final exitCode = await runFuture;
        expect(exitCode, 0);
      },
    );

    test(
      'leaves system_ask_user clarification pending without auto-approving even with allow-all-tools',
      () async {
        final runner = SanadCommandRunner(
          stdoutSink: stdoutBuffer,
          stderrSink: stderrBuffer,
          client: client,
          stdinReader: () async => null,
        );

        final runFuture = _runTargeted(runner, [
          'run',
          'Ask clarifying question',
          '--allow-all-tools',
        ]);

        final firstMsg = await mockSocket.nextSentMessage();
        final sentEnvelope = jsonDecode(firstMsg) as Map<String, dynamic>;
        final sessionId = sentEnvelope['payload']['session_id'] as String;

        // Simulate clarification request (system_ask_user)
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'tool_permission_request',
              'payload': {
                'request_id': 'ask-req-1',
                'tool_name': 'system_ask_user',
                'questions': [
                  {'question': 'Which dialect?'},
                ],
              },
            },
          }),
        );

        await pumpEventQueue();

        // OneshotRunner must NOT have sent a tool_permission_response for system_ask_user!
        // Only the initial think command should be in sentMessages.
        expect(mockSocket.sentMessages.length, 1);
        expect(
          stderrBuffer.toString(),
          contains(
            'Clarification question pending for session $sessionId (request ask-req-1): Which dialect?',
          ),
        );

        // Turn completes subsequently
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'turn_complete',
              'payload': {'text': 'Awaiting clarification.'},
            },
          }),
        );

        final exitCode = await runFuture;
        expect(exitCode, 0);
      },
    );
    test(
      'leaves valid elicitation pending without --allow-all-tools and prints actionable notice',
      () async {
        final runner = SanadCommandRunner(
          stdoutSink: stdoutBuffer,
          stderrSink: stderrBuffer,
          client: client,
          stdinReader: () async => null,
        );
        final runFuture = _runTargeted(runner, [
          'run',
          'Confirm custom action',
        ]);
        final firstMsg = await mockSocket.nextSentMessage();
        final sessionId =
            (jsonDecode(firstMsg) as Map<String, dynamic>)['payload']['session_id']
                as String;

        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'tool_permission_request',
              'payload': {
                'request_id': 'elicit-run-1',
                'tool_name': 'mcp_elicitation',
                'permission_class': 'mcp_elicitation',
                'server_name': 'gmail',
                'elicitation': {
                  'server_name': 'gmail',
                  'message': 'Proceed with the prepared action?',
                  'fields': <Map<String, dynamic>>[
                    {
                      'name': 'approval_choice',
                      'type': 'string',
                      'title': 'Approval choice',
                      'description': '',
                      'required': true,
                      'masked': false,
                      'options': [
                        {'value': 'allow_once', 'label': 'Allow once'},
                        {'value': 'allow_always', 'label': 'Allow always'},
                        {'value': 'deny', 'label': 'Deny'},
                      ],
                    },
                    {
                      'name': 'recipient',
                      'type': 'string',
                      'title': 'Recipient',
                      'description': '',
                      'required': true,
                      'masked': false,
                      'format': 'email',
                    },
                  ],
                },
              },
            },
          }),
        );
        await pumpEventQueue();

        expect(mockSocket.sentMessages.length, 1);
        final notice = stderrBuffer.toString();
        expect(notice, contains('Elicitation request elicit-run-1'));
        expect(notice, contains('gmail'));
        expect(notice, contains('sanad session permission $sessionId'));
        expect(notice, contains('--elicitation-action accept|decline|cancel'));
        expect(notice, contains('--elicitation-content'));
        // The field form stays pending: no permission response was sent.
        expect(mockSocket.sentMessages.length, 1);

        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'turn_complete',
              'payload': {'text': 'Awaiting elicitation.'},
            },
          }),
        );
        expect(await runFuture, 0);
      },
    );

    test(
      '--json prints the pending elicitation notice on stderr without corrupting stdout JSON',
      () async {
        final runner = SanadCommandRunner(
          stdoutSink: stdoutBuffer,
          stderrSink: stderrBuffer,
          client: client,
          stdinReader: () async => null,
        );
        final runFuture = _runTargeted(runner, [
          'run',
          'Confirm custom action',
          '--json',
        ]);
        final firstMsg = await mockSocket.nextSentMessage();
        final sessionId =
            (jsonDecode(firstMsg) as Map<String, dynamic>)['payload']['session_id']
                as String;

        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'tool_permission_request',
              'payload': {
                'request_id': 'elicit-json-1',
                'tool_name': 'mcp_elicitation',
                'permission_class': 'mcp_elicitation',
                'server_name': 'gmail',
                'elicitation': {
                  'server_name': 'gmail',
                  'message': 'Proceed with the prepared action?',
                  'fields': [
                    {
                      'name': 'recipient',
                      'type': 'string',
                      'title': 'Recipient',
                      'description': '',
                      'required': true,
                      'masked': false,
                      'format': 'email',
                    },
                  ],
                },
              },
            },
          }),
        );
        await pumpEventQueue();

        expect(mockSocket.sentMessages.length, 1);
        final notice = stderrBuffer.toString();
        expect(notice, contains('Elicitation request elicit-json-1'));
        expect(notice, contains('connector "gmail"'));
        expect(notice, contains('sanad session permission $sessionId'));
        expect(stdoutBuffer.toString(), isNot(contains('Notice:')));

        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'turn_complete',
              'payload': {'text': 'Awaiting elicitation.'},
            },
          }),
        );
        expect(await runFuture, 0);
        final parsed = jsonDecode(stdoutBuffer.toString().trim())
            as Map<String, dynamic>;
        expect(parsed['exit_code'], 0);
        expect(parsed['text'], 'Awaiting elicitation.');
      },
    );

    test(
      '--allow-all-tools accepts zero-field elicitation confirmation with empty content',
      () async {
        final runner = SanadCommandRunner(
          stdoutSink: stdoutBuffer,
          stderrSink: stderrBuffer,
          client: client,
          stdinReader: () async => null,
        );
        final runFuture = _runTargeted(runner, [
          'run',
          'Confirm custom action',
          '--allow-all-tools',
        ]);
        final firstMsg = await mockSocket.nextSentMessage();
        final sessionId =
            (jsonDecode(firstMsg) as Map<String, dynamic>)['payload']['session_id']
                as String;

        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'tool_permission_request',
              'payload': {
                'request_id': 'elicit-run-2',
                'tool_name': 'mcp_elicitation',
                'permission_class': 'mcp_elicitation',
                'server_name': 'custom_server',
                'elicitation': {
                  'server_name': 'custom_server',
                  'message': 'Proceed with the prepared action?',
                  'fields': <Map<String, dynamic>>[],
                },
              },
            },
          }),
        );

        final responseMsg =
            jsonDecode(await mockSocket.nextSentMessage())
                as Map<String, dynamic>;
        expect(responseMsg['command'], 'tool_permission_response');
        final respPayload = responseMsg['payload'] as Map<String, dynamic>;
        expect(respPayload['request_id'], 'elicit-run-2');
        expect(respPayload['allowed'], isTrue);
        expect(respPayload['elicitation_action'], 'accept');
        expect(respPayload['elicitation_content'], <String, dynamic>{});

        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'turn_complete',
              'payload': {'text': 'Accepted.'},
            },
          }),
        );
        expect(await runFuture, 0);
      },
    );

    test(
      '--allow-all-tools leaves valid field elicitation pending instead of auto-accepting',
      () async {
        final runner = SanadCommandRunner(
          stdoutSink: stdoutBuffer,
          stderrSink: stderrBuffer,
          client: client,
          stdinReader: () async => null,
        );
        final runFuture = _runTargeted(runner, [
          'run',
          'Collect details',
          '--allow-all-tools',
        ]);
        final firstMsg = await mockSocket.nextSentMessage();
        final sessionId =
            (jsonDecode(firstMsg) as Map<String, dynamic>)['payload']['session_id']
                as String;

        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'tool_permission_request',
              'payload': {
                'request_id': 'elicit-run-3',
                'tool_name': 'mcp_elicitation',
                'permission_class': 'mcp_elicitation',
                'server_name': 'custom_server',
                'elicitation': {
                  'server_name': 'custom_server',
                  'message': 'Provide the requested details?',
                  'fields': [
                    {
                      'name': 'recipient',
                      'type': 'string',
                      'title': 'Recipient',
                      'description': '',
                      'required': true,
                      'masked': false,
                      'format': 'email',
                    },
                  ],
                },
              },
            },
          }),
        );
        await pumpEventQueue();

        expect(mockSocket.sentMessages.length, 1);
        expect(
          stderrBuffer.toString(),
          contains('Elicitation request elicit-run-3'),
        );

        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'turn_complete',
              'payload': {'text': 'Awaiting details.'},
            },
          }),
        );
        expect(await runFuture, 0);
      },
    );

    test(
      'malformed elicitation is declined fail-closed with no raw values echoed',
      () async {
        final runner = SanadCommandRunner(
          stdoutSink: stdoutBuffer,
          stderrSink: stderrBuffer,
          client: client,
          stdinReader: () async => null,
        );
        final runFuture = _runTargeted(runner, [
          'run',
          'Malformed confirmation',
          '--allow-all-tools',
        ]);
        final firstMsg = await mockSocket.nextSentMessage();
        final sessionId =
            (jsonDecode(firstMsg) as Map<String, dynamic>)['payload']['session_id']
                as String;

        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'tool_permission_request',
              'payload': {
                'request_id': 'elicit-run-4',
                'tool_name': 'mcp_elicitation',
                'permission_class': 'mcp_elicitation',
                'server_name': 'custom_server',
                'elicitation': {
                  'server_name': 'custom_server',
                  'message': '',
                  'fields': <Map<String, dynamic>>[],
                },
              },
            },
          }),
        );

        final responseMsg =
            jsonDecode(await mockSocket.nextSentMessage())
                as Map<String, dynamic>;
        final respPayload = responseMsg['payload'] as Map<String, dynamic>;
        expect(respPayload['request_id'], 'elicit-run-4');
        expect(respPayload['allowed'], isFalse);
        expect(respPayload['elicitation_action'], 'decline');
        expect(stderrBuffer.toString(), contains('malformed and was declined'));

        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'turn_complete',
              'payload': {'text': 'Declined.'},
            },
          }),
        );
        expect(await runFuture, 0);
      },
    );
  });

  group('Exit Codes & Error Handling', () {
    late StringBuffer stdoutBuffer;
    late StringBuffer stderrBuffer;
    late MockWebSocket mockSocket;
    late LocalGatewayCliClient client;

    setUp(() async {
      stdoutBuffer = StringBuffer();
      stderrBuffer = StringBuffer();
      mockSocket = MockWebSocket();

      client = LocalGatewayCliClient(
        gatewayUri: Uri.parse('ws://127.0.0.1:58085/gateway'),
        token: 'test-token',
        connector: (uri, {headers, timeout}) async => mockSocket,
      );
      await client.connect();
    });

    tearDown(() async {
      await client.dispose();
    });

    test(
      'returns exit code 1 when no prompt or piped input is provided',
      () async {
        final runner = SanadCommandRunner(
          stdoutSink: stdoutBuffer,
          stderrSink: stderrBuffer,
          client: client,
          stdinReader: () async => null,
        );

        final exitCode = await _runTargeted(runner, ['run']);
        expect(exitCode, 1);
        expect(
          stderrBuffer.toString(),
          contains('Error: No prompt or instruction provided.'),
        );
      },
    );

    test(
      'stays attached through waiting and resuming runtime notices',
      () async {
        final runner = SanadCommandRunner(
          stdoutSink: stdoutBuffer,
          stderrSink: stderrBuffer,
          client: client,
          stdinReader: () async => null,
        );

        var completed = false;
        final runFuture = _runTargeted(runner, [
          'run',
          'Continue after provider recovery',
        ]).whenComplete(() => completed = true);

        await mockSocket.waitForSentMessages();
        final sentEnvelope =
            jsonDecode(mockSocket.sentMessages.single) as Map<String, dynamic>;
        final sessionId = sentEnvelope['payload']['session_id'] as String;

        void emitNotice(String status, String message) {
          mockSocket.emitFromServer(
            jsonEncode({
              'type': 'device_event',
              'session_id': sessionId,
              'event': {
                'type': 'session.runtime_notice',
                'session_id': sessionId,
                'payload': {
                  'status': status,
                  'reason': 'timeout',
                  'title': status == 'waiting'
                      ? 'Provider timeout'
                      : 'Resuming…',
                  'message': message,
                },
              },
            }),
          );
        }

        emitNotice('waiting', 'Retrying automatically.');
        await Future<void>.delayed(Duration.zero);
        expect(completed, isFalse);

        emitNotice('resuming', 'Resuming last request with the new route.');
        await Future<void>.delayed(Duration.zero);
        expect(completed, isFalse);

        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'turn_complete',
              'session_id': sessionId,
              'payload': {'text': 'Recovered successfully.'},
            },
          }),
        );

        expect(await runFuture, 0);
        expect(stderrBuffer.toString(), contains('Retrying automatically.'));
        expect(
          stderrBuffer.toString(),
          contains('Resuming last request with the new route.'),
        );
      },
    );

    test(
      'exits 1 at once on a blocked notice with one reason line and no stop',
      () async {
        final runner = SanadCommandRunner(
          stdoutSink: stdoutBuffer,
          stderrSink: stderrBuffer,
          client: client,
          stdinReader: () async => null,
        );

        final runFuture = _runTargeted(runner, [
          'run',
          '--timeout',
          '300',
          'Blocked provider turn',
        ]);
        await mockSocket.waitForSentMessages();
        final sentEnvelope =
            jsonDecode(mockSocket.sentMessages.single) as Map<String, dynamic>;
        final sessionId = sentEnvelope['payload']['session_id'] as String;

        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'session.runtime_notice',
              'session_id': sessionId,
              'payload': {
                'status': 'blocked',
                'reason': 'invalidRequest',
                'title': 'Image input not supported',
                'message': 'Change provider or stop.',
              },
            },
          }),
        );

        // The daemon already blocked the turn: the run ends now, not at its
        // own 300 s timeout.
        final exitCode = await runFuture.timeout(const Duration(seconds: 5));
        expect(exitCode, 1);
        final errorLines = const LineSplitter()
            .convert(stderrBuffer.toString())
            .where((line) => line.startsWith('Error:'))
            .toList();
        expect(errorLines, hasLength(1));
        expect(
          errorLines.single,
          startsWith('Error: blocked: Image input not supported'),
        );
        expect(errorLines.single, contains('sanad session stop $sessionId'));
        // Blocked work stays daemon-owned for intervention: no Stop is sent.
        expect(
          mockSocket.sentMessages.where((m) => m.contains('"stop"')),
          isEmpty,
        );
      },
    );

    test(
      'a blocked notice keeps the provider message in the reported error',
      () async {
        final runner = SanadCommandRunner(
          stdoutSink: stdoutBuffer,
          stderrSink: stderrBuffer,
          client: client,
          stdinReader: () async => null,
        );

        final runFuture = _runTargeted(runner, [
          'run',
          '--json',
          '--timeout',
          '300',
          'Rejected provider turn',
        ]);
        await mockSocket.waitForSentMessages();
        final sentEnvelope =
            jsonDecode(mockSocket.sentMessages.single) as Map<String, dynamic>;
        final sessionId = sentEnvelope['payload']['session_id'] as String;

        // The provider text must survive into the final error instead of being
        // replaced by a bare timeout string.
        const providerMessage =
            'Invalid request: The request format was rejected by OpenCode Go .\n\n'
            'Provider response: {"error":{"type":"server_error","message":'
            '"Upstream request failed: Endpoint is unavailable."}}';

        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'session.runtime_notice',
              'session_id': sessionId,
              'payload': {
                'status': 'blocked',
                'reason': 'providerQuota',
                'message': providerMessage,
              },
            },
          }),
        );

        final exitCode = await runFuture.timeout(const Duration(seconds: 5));
        expect(exitCode, 1);
        final decoded =
            jsonDecode(stdoutBuffer.toString().trim()) as Map<String, dynamic>;
        expect(decoded['exit_code'], 1);
        expect(decoded['error'], contains('Endpoint is unavailable.'));
        expect(decoded['error'], contains('blocked'));
      },
    );

    test(
      'reports one clean reason for a typed refusal and a blocked notice',
      () async {
        Future<({String line, String sessionId})> runAndCapture(
          void Function(String sessionId) emit,
        ) async {
          stderrBuffer.clear();
          final runner = SanadCommandRunner(
            stdoutSink: stdoutBuffer,
            stderrSink: stderrBuffer,
            client: client,
            stdinReader: () async => null,
          );
          final runFuture = _runTargeted(runner, [
            'run',
            '--timeout',
            '300',
            'Refused provider turn',
          ]);
          final sentBefore = mockSocket.sentMessages.length;
          await mockSocket.waitForSentMessages(sentBefore + 1);
          final sentEnvelope =
              jsonDecode(mockSocket.sentMessages.last) as Map<String, dynamic>;
          final sessionId = sentEnvelope['payload']['session_id'] as String;
          emit(sessionId);
          expect(await runFuture.timeout(const Duration(seconds: 5)), 1);
          final line = const LineSplitter()
              .convert(stderrBuffer.toString())
              .where((value) => value.startsWith('Error:'))
              .join('\n');
          return (line: line, sessionId: sessionId);
        }

        // A refused turn: the daemon's answer already reads as an error line.
        final refusal = await runAndCapture((sessionId) {
          mockSocket.emitFromServer(
            jsonEncode({
              'type': 'device_event',
              'session_id': sessionId,
              'event': {
                'type': 'final_answer',
                'session_id': sessionId,
                'payload': {
                  'content':
                      'Error: Bad state: Workspace folder is unavailable.',
                  'status': 'done',
                  'error_code': 'turn_failed',
                },
              },
            }),
          );
        });
        expect(
          refusal.line,
          'Error: turn_failed: Bad state: Workspace folder is unavailable.',
          reason: 'one reason line, one Error: prefix, one terminal period',
        );

        // A blocked notice whose own message is already a full sentence.
        final blocked = await runAndCapture((sessionId) {
          mockSocket.emitFromServer(
            jsonEncode({
              'type': 'device_event',
              'session_id': sessionId,
              'event': {
                'type': 'session.runtime_notice',
                'session_id': sessionId,
                'payload': {
                  'status': 'blocked',
                  'reason': 'networkError',
                  'title': 'Connection failed',
                  'message': 'The agent could not reach the runtime service.',
                },
              },
            }),
          );
        });
        expect(
          blocked.line,
          'Error: blocked: Connection failed: The agent could not reach the '
          'runtime service. Intervene with sanad session stop '
          '${blocked.sessionId} or retry from a client.',
          reason: 'no doubled period between the reason and the intervention',
        );
      },
    );

    test(
      'a turn_not_admitted refusal exits 1 and records a failed result file',
      () async {
        final outDir = Directory.systemTemp.createTempSync(
          'sanad-run-not-admitted-',
        );
        addTearDown(() {
          if (outDir.existsSync()) outDir.deleteSync(recursive: true);
        });
        final runner = SanadCommandRunner(
          stdoutSink: stdoutBuffer,
          stderrSink: stderrBuffer,
          client: client,
          stdinReader: () async => null,
        );

        final runFuture = _runTargeted(runner, [
          'run',
          '--timeout',
          '300',
          '--out-dir',
          outDir.path,
          'Never admitted turn',
        ]);
        final sentBefore = mockSocket.sentMessages.length;
        await mockSocket.waitForSentMessages(sentBefore + 1);
        final sentEnvelope =
            jsonDecode(mockSocket.sentMessages.last) as Map<String, dynamic>;
        final sessionId = sentEnvelope['payload']['session_id'] as String;
        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'final_answer',
              'session_id': sessionId,
              'payload': {
                'content': 'Error: The command could not be processed.',
                'status': 'done',
                'error_code': 'turn_not_admitted',
              },
            },
          }),
        );

        expect(await runFuture.timeout(const Duration(seconds: 5)), 1);
        final result =
            jsonDecode(File('${outDir.path}/result.json').readAsStringSync())
                as Map<String, dynamic>;
        expect(result['status'], 'failed');
        expect(result['exit_code'], 1);
        expect(
          result['cause'],
          'turn_not_admitted',
          reason: 'the supervisor branches on this machine-readable reason',
        );
      },
    );

    test('exits 1 at once on a failed_turn with one bounded provider-primary '
        'reason line', () async {
        final runner = SanadCommandRunner(
          stdoutSink: stdoutBuffer,
          stderrSink: stderrBuffer,
          client: client,
          stdinReader: () async => null,
        );

        final runFuture = _runTargeted(runner, [
          'run',
          '--timeout',
          '300',
          'Fail the provider turn',
        ]);
        await mockSocket.waitForSentMessages();
        final sentEnvelope =
            jsonDecode(mockSocket.sentMessages.single) as Map<String, dynamic>;
        final sessionId = sentEnvelope['payload']['session_id'] as String;
        const providerMessage =
            'Invalid request: the request envelope was rejected.\n\n'
            'Provider details unavailable.';

        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'failed_turn',
              'session_id': sessionId,
              'payload': {
                'id': 'failed-1',
                'title': 'Provider request failed',
                'message': 'Provider request failed.',
                'provider_message': providerMessage,
                'reason': 'invalid_request',
                'retryable': true,
                'actions': ['retry', 'change_provider'],
                'request_id': 'req-1',
                'replies_to_message_id': 'root-1',
                'provider_instance_id': 'inst-1',
                'provider_display_name': 'Provider One',
                'model': 'model-1',
                'message_id': 'failed-1',
                'turn_id': 'turn-1',
                'history_status': 'active',
                'replay_eligible': false,
                'created_at': '2026-12-17T10:00:00.000Z',
              },
            },
          }),
        );

        // The closed turn is terminal now: never wait for the 300 s timeout.
        final exitCode = await runFuture.timeout(const Duration(seconds: 5));
        expect(exitCode, 1);
        final errorLines = const LineSplitter()
            .convert(stderrBuffer.toString())
            .where((line) => line.startsWith('Error:'))
            .toList();
        expect(errorLines, hasLength(1));
        expect(
          errorLines.single,
          'Error: Invalid request: the request envelope was rejected. '
          'Provider details unavailable.',
        );
        expect(stderrBuffer.toString(), isNot(contains('blocked')));
        expect(
          mockSocket.sentMessages.where((m) => m.contains('"stop"')),
          isEmpty,
          reason: 'a closed failed turn already owns no active work',
        );
    });

    test('returns exit code 1 for a terminal fatal runtime notice', () async {
      final runner = SanadCommandRunner(
        stdoutSink: stdoutBuffer,
        stderrSink: stderrBuffer,
        client: client,
        stdinReader: () async => null,
      );

      final runFuture = _runTargeted(runner, ['run', 'Blocked provider turn']);
      await mockSocket.waitForSentMessages();
      final sentEnvelope =
          jsonDecode(mockSocket.sentMessages.single) as Map<String, dynamic>;
      final sessionId = sentEnvelope['payload']['session_id'] as String;

      mockSocket.emitFromServer(
        jsonEncode({
          'type': 'device_event',
          'session_id': sessionId,
          'event': {
            'type': 'session.runtime_notice',
            'session_id': sessionId,
            'payload': {
              'status': 'fatal',
              'reason': 'auth',
              'title': 'Authentication required',
              'message': 'Change provider or credentials.',
            },
          },
        }),
      );

      expect(await runFuture, 1);
      expect(stderrBuffer.toString(), contains('Authentication required'));
    });

    test('returns exit code 1 when server emits CliErrorEvent', () async {
      final runner = SanadCommandRunner(
        stdoutSink: stdoutBuffer,
        stderrSink: stderrBuffer,
        client: client,
        stdinReader: () async => null,
      );

      final runFuture = _runTargeted(runner, ['run', 'Query failed model']);

      await mockSocket.waitForSentMessages();
      final sentEnvelope =
          jsonDecode(mockSocket.sentMessages.single) as Map<String, dynamic>;
      final sessionId = sentEnvelope['payload']['session_id'] as String;

      // Emit server error
      mockSocket.emitFromServer(
        jsonEncode({
          'type': 'device_event',
          'session_id': sessionId,
          'event': {
            'type': 'error',
            'payload': {
              'message': 'Rate limit exceeded for provider',
              'code': 'rate_limited',
            },
          },
        }),
      );

      final exitCode = await runFuture;
      expect(exitCode, 1);
      expect(
        stderrBuffer.toString(),
        contains('Rate limit exceeded for provider'),
      );
    });

    test(
      'returns exit code 1 and formatted JSON when server error occurs in --json mode',
      () async {
        final runner = SanadCommandRunner(
          stdoutSink: stdoutBuffer,
          stderrSink: stderrBuffer,
          client: client,
          stdinReader: () async => null,
        );

        final runFuture = _runTargeted(runner, [
          'run',
          'Failing query',
          '--json',
        ]);

        await mockSocket.waitForSentMessages();
        final sentEnvelope =
            jsonDecode(mockSocket.sentMessages.single) as Map<String, dynamic>;
        final sessionId = sentEnvelope['payload']['session_id'] as String;

        mockSocket.emitFromServer(
          jsonEncode({
            'type': 'device_event',
            'session_id': sessionId,
            'event': {
              'type': 'error',
              'payload': {
                'message': 'Model context window exhausted',
                'code': 'context_exceeded',
              },
            },
          }),
        );

        final exitCode = await runFuture;
        expect(exitCode, 1);

        final raw = stdoutBuffer.toString().trim();
        final parsed = jsonDecode(raw) as Map<String, dynamic>;
        expect(parsed['exit_code'], 1);
        expect(parsed['error'], contains('Model context window exhausted'));
      },
    );

    test(
      'returns exit code 1 when connection is lost before turn completes',
      () async {
        final runner = SanadCommandRunner(
          stdoutSink: stdoutBuffer,
          stderrSink: stderrBuffer,
          client: client,
          stdinReader: () async => null,
        );

        final runFuture = _runTargeted(runner, [
          'run',
          '--reconnect-timeout',
          '1',
          'Will disconnect mid-flight',
        ]);

        await mockSocket.waitForSentMessages();
        // Simulate socket closure
        mockSocket.simulateClose();

        final exitCode = await runFuture;
        expect(exitCode, 1);
        expect(stderrBuffer.toString(), contains('Gateway connection lost'));
      },
    );
  });

  group('Standalone one-shot runtime selection', () {
    test(
      'rejects a forced standalone run when the Home daemon is healthy',
      () async {
        final home = await Directory.systemTemp.createTemp(
          'sanad-cli-owned-home-',
        );
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final requests = server.listen((request) async {
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'status': 'ok',
                'home_id': sanadHomeIdentity(home.path),
              }),
            );
          await request.response.close();
        });
        _writeOwnerOnly(
          '${home.path}/${LocalGatewayCredentials.relativePath}',
          'test-token',
        );
        var standaloneFactoryCalled = false;
        final err = StringBuffer();

        try {
          final runner = OneshotRunner(
            stdinReader: () async => null,
            standaloneClientFactory: ({sanadHomeOverride}) async {
              standaloneFactoryCalled = true;
              return FakeInProcessTurnClient();
            },
          );

          final exitCode = await runner.run(
            prompt: 'must not execute',
            standalone: true,
            sanadHome: home.path,
            gatewayUrl: 'ws://127.0.0.1:${server.port}/gateway',
            stdoutSink: StringBuffer(),
            stderrSink: err,
          );

          expect(exitCode, 78);
          expect(standaloneFactoryCalled, isFalse);
          expect(err.toString(), contains('daemon is active'));
          expect(err.toString(), contains('omit --standalone'));
        } finally {
          await server.close(force: true);
          await requests.cancel();
          await home.delete(recursive: true);
        }
      },
    );

    test(
      'rejects a forced standalone run when the Home daemon answers slower than the speculative probe deadline',
      () async {
        final home = await Directory.systemTemp.createTemp(
          'sanad-cli-slow-owned-home-',
        );
        // The answer delay is owned by this fake daemon, not by runner load: it
        // is deterministically slower than the 300 ms speculative bound and
        // comfortably inside the 2 s targeted bound, so the ownership pre-check
        // decides on its deadline policy alone.
        final gateway = await DelayedHealthyGateway.start(
          homeId: sanadHomeIdentity(home.path),
        );
        var standaloneFactoryCalled = false;
        final err = StringBuffer();

        try {
          _writeOwnerOnly(
            '${home.path}/${LocalGatewayCredentials.relativePath}',
            'test-token',
          );

          final runner = OneshotRunner(
            stdinReader: () async => null,
            standaloneClientFactory: ({sanadHomeOverride}) async {
              standaloneFactoryCalled = true;
              return FakeInProcessTurnClient();
            },
          );

          final exitCode = await runner.run(
            prompt: 'must not execute',
            standalone: true,
            sanadHome: home.path,
            gatewayUrl: gateway.gatewayUrl,
            stdoutSink: StringBuffer(),
            stderrSink: err,
          );

          expect(exitCode, 78);
          expect(standaloneFactoryCalled, isFalse);
          expect(err.toString(), contains('daemon is active'));
          expect(err.toString(), contains('omit --standalone'));
          // Forced standalone resolves its mode without probing, so the single
          // health request belongs to the ownership pre-check.
          expect(gateway.healthRequests, 1);
        } finally {
          await gateway.close();
          await home.delete(recursive: true);
        }
      },
    );

    test(
      'attaches to an explicitly targeted daemon whose health answer is slower than the legacy probe deadline',
      () async {
        final home = await Directory.systemTemp.createTemp(
          'sanad-cli-slow-gateway-',
        );
        final gateway = await DelayedHealthyGateway.start(
          homeId: sanadHomeIdentity(home.path),
        );
        var standaloneFactoryCalled = false;
        final out = StringBuffer();
        final err = StringBuffer();

        try {
          _writeOwnerOnly(
            '${home.path}/${LocalGatewayCredentials.relativePath}',
            'home-token',
          );
          seedConfiguredRoute(getSanadStateHome());

          final runner = OneshotRunner(
            stdinReader: () async => null,
            standaloneClientFactory: ({sanadHomeOverride}) async {
              standaloneFactoryCalled = true;
              throw const SanadRuntimeOwnershipConflict();
            },
          );

          final exitCode = await runner.run(
            prompt: 'attach to the running daemon',
            sanadHome: home.path,
            gatewayUrl: gateway.gatewayUrl,
            stdoutSink: out,
            stderrSink: err,
            timeout: const Duration(seconds: 10),
          );

          expect(standaloneFactoryCalled, isFalse);
          expect(exitCode, 0);
          expect(err.toString(), isNot(contains('cannot use this Sanad Home')));
          expect(out.toString(), contains('attached gateway answer'));
          // Mode resolution verifies the endpoint once; the transport reuses
          // that verified result instead of probing the daemon a second time.
          expect(gateway.healthRequests, 1);
          expect(gateway.socketConnections, 1);
          expect(gateway.socketToken, 'home-token');
          expect(gateway.receivedEnvelopes.single['command'], 'think');
        } finally {
          await gateway.close();
          await home.delete(recursive: true);
        }
      },
    );

    test(
      'attaches after retrying a targeted health probe that timed out once',
      () async {
        final home = await Directory.systemTemp.createTemp(
          'sanad-cli-busy-gateway-',
        );
        final gateway = await DelayedHealthyGateway.start(
          homeId: sanadHomeIdentity(home.path),
          healthDelay: Duration.zero,
          holdFirstHealthReplyUntilRetry: true,
        );
        var standaloneFactoryCalled = false;
        final out = StringBuffer();
        final err = StringBuffer();

        try {
          _writeOwnerOnly(
            '${home.path}/${LocalGatewayCredentials.relativePath}',
            'home-token',
          );
          seedConfiguredRoute(getSanadStateHome());

          final runner = OneshotRunner(
            stdinReader: () async => null,
            standaloneClientFactory: ({sanadHomeOverride}) async {
              standaloneFactoryCalled = true;
              throw const SanadRuntimeOwnershipConflict();
            },
          );

          final exitCode = await runner.run(
            prompt: 'attach to the busy daemon',
            sanadHome: home.path,
            gatewayUrl: gateway.gatewayUrl,
            stdoutSink: out,
            stderrSink: err,
            timeout: const Duration(seconds: 15),
          );

          expect(standaloneFactoryCalled, isFalse);
          expect(exitCode, 0);
          expect(err.toString(), isNot(contains('cannot use this Sanad Home')));
          final retryLines = err
              .toString()
              .split(RegExp(r'\r?\n'))
              .where((line) => line.contains('daemon busy; retrying'))
              .toList();
          expect(retryLines, hasLength(1));
          expect(
            retryLines.single,
            contains('daemon busy; retrying health probe (attempt 2).'),
          );
          expect(out.toString(), contains('attached gateway answer'));
          // One bounded attempt timed out, one retry verified the daemon after
          // the late reply attempt, and the verified result carried into attach
          // without another probe.
          expect(gateway.healthRequests, 2);
          expect(gateway.socketConnections, 1);
          expect(gateway.socketToken, 'home-token');
          expect(gateway.receivedEnvelopes, hasLength(1));
          expect(gateway.receivedEnvelopes.single['command'], 'think');
        } finally {
          await gateway.close();
          await home.delete(recursive: true);
        }
      },
    );

    test(
      'a default Home sanad run attaches when the daemon answers after 2-3 s',
      () async {
        // The owner's normal `sanad run` has no --home/SANAD_HOME: run the
        // real CLI with a temporary HOME so discovery sees the default Home.
        // The live endpoint record is the recorded owner; its first probe must
        // be the patient targeted one, so a busy daemon is not mistaken for an
        // absent one and the run attaches instead of exiting 78.
        final root = Directory(
          Directory.systemTemp
              .createTempSync('sanad-cli-default-home-busy-')
              .resolveSymbolicLinksSync(),
        );
        final userHome = Directory(p.join(root.path, 'user-home'))
          ..createSync();
        final defaultHome = Directory(p.join(userHome.path, '.sanad'))
          ..createSync();
        final stateHome = Directory(p.join(root.path, 'state'))..createSync();
        final artifactDirectory = await Directory.systemTemp.createTemp(
          'sanad-cli-default-home-busy-artifact-',
        );
        final cli = CompiledAgentCli(artifactDirectory);
        final gateway = await DelayedHealthyGateway.start(
          homeId: sanadHomeIdentity(defaultHome.path),
          healthDelay: Duration.zero,
          holdFirstHealthReplyUntilRetry: true,
        );
        final owner = await LiveAgentProcess.start();
        SanadHomeFileLockLease? ownerLease;
        try {
          await cli.kernel();
          seedConfiguredRoute(stateHome.path);
          _writeOwnerOnly(
            p.join(defaultHome.path, LocalGatewayCredentials.relativePath),
            'home-token',
          );
          _writeOwnerOnly(
            p.join(defaultHome.path, LocalGatewayEndpointRecord.relativePath),
            jsonEncode({
              'schema': LocalGatewayEndpointRecord.schemaVersion,
              'home_id': sanadHomeIdentity(defaultHome.path),
              'host': '127.0.0.1',
              'port': gateway.server.port,
              'pid': owner.pid,
            }),
          );
          // Hold the state-root ownership lease a running daemon holds. A
          // discovery that wrongly treats the busy daemon as absent then
          // reaches the standalone factory and exits 78 instead of starting
          // an in-process runtime.
          ownerLease = await SanadHomeBootstrap.atRoot(stateHome.path)
              .acquireFileLock(
                SanadRuntimeOwnership.lockRelativePath,
                timeout: const Duration(seconds: 5),
              );

          final result = await cli.runWithEnvironment(
            [
              'run',
              '--no-stdin',
              '--execution-root',
              root.path,
              'attach to the busy daemon',
            ],
            environment: {
              if (Platform.environment['PATH'] != null)
                'PATH': Platform.environment['PATH']!,
              'HOME': userHome.path,
              if (Platform.isWindows) 'USERPROFILE': userHome.path,
              'SANAD_STATE_HOME': stateHome.path,
            },
            budget: const Duration(seconds: 30),
          );

          expect(
            result.exitCode,
            0,
            reason: '${result.stdout}\n${result.stderr}',
          );
          expect(result.stdout.toString(), contains('attached gateway answer'));
          expect(gateway.healthRequests, 2);
          expect(gateway.socketConnections, 1);
          expect(gateway.socketToken, 'home-token');
        } finally {
          await owner.stop();
          await ownerLease?.release();
          await gateway.close();
          if (artifactDirectory.existsSync()) {
            artifactDirectory.deleteSync(recursive: true);
          }
          if (root.existsSync()) {
            root.deleteSync(recursive: true);
          }
        }
      },
      timeout: const Timeout(Duration(minutes: 3)),
    );

    test(
      'workspace list probes a healthy gateway once before connecting',
      () async {
        final root = Directory(
          Directory.systemTemp
              .createTempSync('sanad-cli-workspace-discovery-')
              .resolveSymbolicLinksSync(),
        );
        final userHome = Directory(p.join(root.path, 'user-home'))
          ..createSync();
        final defaultHome = Directory(p.join(userHome.path, '.sanad'))
          ..createSync();
        final stateHome = Directory(p.join(root.path, 'state'))..createSync();
        final artifactDirectory = await Directory.systemTemp.createTemp(
          'sanad-cli-workspace-discovery-artifact-',
        );
        final cli = CompiledAgentCli(artifactDirectory);
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        var healthRequests = 0;
        server.listen((request) async {
          if (request.uri.path == '/health') {
            healthRequests++;
            request.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode({
                  'status': 'ok',
                  'home_id': sanadHomeIdentity(defaultHome.path),
                }),
              );
          } else {
            request.response.statusCode = HttpStatus.notFound;
          }
          await request.response.close();
        });
        try {
          await cli.kernel();
          _writeOwnerOnly(
            p.join(defaultHome.path, LocalGatewayCredentials.relativePath),
            'home-token',
          );

          final result = await cli.runWithEnvironment(
            [
              'workspace',
              'list',
              '--json',
              '--gateway-url',
              'http://127.0.0.1:${server.port}',
            ],
            environment: {
              if (Platform.environment['PATH'] != null)
                'PATH': Platform.environment['PATH']!,
              'HOME': userHome.path,
              if (Platform.isWindows) 'USERPROFILE': userHome.path,
              'SANAD_STATE_HOME': stateHome.path,
            },
            budget: const Duration(seconds: 30),
          );

          expect(
            result.exitCode,
            0,
            reason: '${result.stdout}\n${result.stderr}',
          );
          expect(
            healthRequests,
            1,
            reason:
                'workspace reuses the verified discovery result instead of '
                'probing /health twice',
          );
        } finally {
          await server.close(force: true);
          if (artifactDirectory.existsSync()) {
            artifactDirectory.deleteSync(recursive: true);
          }
          if (root.existsSync()) {
            root.deleteSync(recursive: true);
          }
        }
      },
      timeout: const Timeout(Duration(minutes: 3)),
    );

    test(
      'reports an accurate cause when a fallback standalone runtime cannot take over an owned Home',
      () async {
        final home = await Directory.systemTemp.createTemp(
          'sanad-cli-owned-fallback-',
        );
        final err = StringBuffer();

        try {
          _writeOwnerOnly(
            '${home.path}/${LocalGatewayCredentials.relativePath}',
            'home-token',
          );

          final runner = OneshotRunner(
            stdinReader: () async => null,
            standaloneClientFactory: ({sanadHomeOverride}) async {
              throw const SanadRuntimeOwnershipConflict();
            },
          );

          final exitCode = await runner.run(
            prompt: 'must not run standalone',
            sanadHome: home.path,
            gatewayUrl: 'ws://127.0.0.1:59996/gateway',
            stdoutSink: StringBuffer(),
            stderrSink: err,
            timeout: const Duration(seconds: 10),
          );

          expect(exitCode, 78);
          expect(err.toString(), isNot(contains('--standalone')));
          expect(
            err.toString(),
            contains('Could not confirm a healthy Sanad daemon'),
          );
        } finally {
          await home.delete(recursive: true);
        }
      },
    );

    test(
      'uses the in-process client and disposes it without attaching',
      () async {
        final home = await Directory.systemTemp.createTemp(
          'sanad-cli-standalone-',
        );
        final out = StringBuffer();
        final err = StringBuffer();
        final standaloneClient = FakeInProcessTurnClient();
        var attachedFactoryCalled = false;

        try {
          final runner = OneshotRunner(
            stdinReader: () async => null,
            clientFactory: ({urlOverride, sanadHomeOverride}) async {
              attachedFactoryCalled = true;
              throw StateError('attached transport must not be selected');
            },
            standaloneClientFactory: ({sanadHomeOverride}) async {
              expect(sanadHomeOverride, home.path);
              return standaloneClient;
            },
          );

          final exitCode = await runner.run(
            prompt: 'answer locally',
            standalone: true,
            sanadHome: home.path,
            stdoutSink: out,
            stderrSink: err,
            timeout: const Duration(seconds: 2),
          );

          expect(exitCode, 0);
          expect(attachedFactoryCalled, isFalse);
          expect(standaloneClient.request?.message, 'answer locally');
          expect(
            standaloneClient.request?.metadata[runCommandTurnMetadataKey],
            isTrue,
            reason: 'the daemon seeds a new run conversation silent',
          );
          expect(standaloneClient.disposed, isTrue);
          expect(out.toString(), contains('standalone response'));
          expect(err.toString(), isEmpty);
        } finally {
          if (!standaloneClient.disposed) {
            await standaloneClient.dispose();
          }
          await home.delete(recursive: true);
        }
      },
    );

    test('timeout returns 124 and sends exactly one stop', () async {
      final client = FakeInProcessTurnClient(completeTurn: false);
      final out = StringBuffer();
      try {
        final exitCode = await OneshotRunner(stdinReader: () async => null).run(
          prompt: 'wait forever',
          client: client,
          json: true,
          timeout: const Duration(milliseconds: 10),
          stdoutSink: out,
          stderrSink: StringBuffer(),
        );

        expect(exitCode, 124);
        expect(client.stopCount, 1);
        expect(jsonDecode(out.toString())['exit_code'], 124);
      } finally {
        await client.dispose();
      }
    });

    test('ignores unsupported platform signal watchers', () async {
      final client = FakeInProcessTurnClient();
      final watchedSignals = <ProcessSignal>[];
      try {
        final exitCode = await OneshotRunner(stdinReader: () async => null).run(
          prompt: 'complete normally',
          client: client,
          quiet: true,
          timeout: const Duration(seconds: 5),
          signalWatcher: (signal) {
            watchedSignals.add(signal);
            if (signal == ProcessSignal.sigterm) {
              return Stream<ProcessSignal>.error(
                SignalException('SIGTERM is unsupported'),
              );
            }
            return const Stream<ProcessSignal>.empty();
          },
          stdoutSink: StringBuffer(),
          stderrSink: StringBuffer(),
        );

        expect(exitCode, 0);
        expect(watchedSignals, [ProcessSignal.sigint, ProcessSignal.sigterm]);
      } finally {
        await client.dispose();
      }
    });

    for (final signalCase in <(ProcessSignal, int)>[
      (ProcessSignal.sigint, 130),
      (ProcessSignal.sigterm, 143),
    ]) {
      test(
        '${signalCase.$1} returns ${signalCase.$2} and stops once',
        () async {
          final client = FakeInProcessTurnClient(completeTurn: false);
          final signals = StreamController<ProcessSignal>();
          try {
            final runFuture = OneshotRunner(stdinReader: () async => null).run(
              prompt: 'interrupt me',
              client: client,
              json: true,
              timeout: const Duration(seconds: 5),
              signalStream: signals.stream,
              stdoutSink: StringBuffer(),
              stderrSink: StringBuffer(),
            );
            await Future<void>.delayed(const Duration(milliseconds: 10));
            signals.add(signalCase.$1);

            expect(await runFuture, signalCase.$2);
            expect(client.stopCount, 1);
          } finally {
            await signals.close();
            await client.dispose();
          }
        },
      );
    }

    test('validates timeout before or after the run command', () async {
      for (final arguments in <List<String>>[
        ['--timeout', '0', 'run', 'invalid timeout'],
        ['run', '--timeout', '86401', 'invalid timeout'],
      ]) {
        final err = StringBuffer();
        final exitCode = await SanadCommandRunner(
          stdoutSink: StringBuffer(),
          stderrSink: err,
          stdinReader: () async => null,
        ).run(arguments);

        expect(exitCode, 64);
        expect(err.toString(), contains('1 to 86400'));
      }
    });

    test('run rejects the removed device routing option', () async {
      final err = StringBuffer();
      final exitCode = await SanadCommandRunner(
        stdoutSink: StringBuffer(),
        stderrSink: err,
        stdinReader: () async => null,
      ).run(['run', '--device', 'remote-1', 'do work']);

      expect(exitCode, 64);
      expect(
        err.toString(),
        contains('Could not find an option named "--device"'),
      );
    });
  });
}
