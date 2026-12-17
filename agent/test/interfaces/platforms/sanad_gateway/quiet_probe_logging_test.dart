import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:sanad_agent/cli/client/local_gateway_cli_client.dart';
import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_daemon_server_platform.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_gateway_credentials.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_gateway_security.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:test/test.dart';

import '../../../support/ephemeral_loopback_port.dart';
import '../../../support/isolated_sanad_test_home.dart';
import '../../../support/memory_agent_secret_store.dart';

class _LogTestConfig extends Config {
  _LogTestConfig(this._port);

  final int _port;

  @override
  String get localGatewayHost => '127.0.0.1';

  @override
  int get localGatewayPort => _port;

  @override
  String get localGatewayUrl => 'http://127.0.0.1:$_port';
}

class _LogTestAuthManager extends AuthManager {
  _LogTestAuthManager() : super(secretStore: MemoryAgentSecretStore());

  @override
  String? get hardwareId => 'hardware-log-1';
}

const Set<String> _serverLoggers = <String>{
  'LocalDaemonServerPlatform',
  'SanadGatewayBehavior',
  'SanadProtocolBridge',
};

bool _isServerRecord(LogRecord record) =>
    _serverLoggers.contains(record.loggerName);

void main() {
  useIsolatedSanadTestHome();

  group('Local gateway quiet probe logging', () {
    const token = LocalGatewayCredential('quiet-probe-token');
    late LocalDaemonServerPlatform platform;
    late AgentStateDatabase stateDb;
    late int port;
    late Level previousLevel;
    late StreamSubscription<LogRecord> subscription;
    late List<LogRecord> records;

    setUp(() async {
      previousLevel = Logger.root.level;
      Logger.root.level = Level.ALL;
      records = <LogRecord>[];
      subscription = Logger.root.onRecord.listen(records.add);
      await bindOnReservedLoopbackPort((candidatePort) async {
        await getIt.reset();
        SessionManager.resetForTesting();
        port = candidatePort;
        stateDb = AgentStateDatabase.inMemory();
        getIt.registerSingleton<AgentStateDatabase>(stateDb);
        getIt.registerSingleton<SessionManager>(SessionManager());
        getIt.registerSingleton<Config>(_LogTestConfig(candidatePort));
        getIt.registerSingleton<AuthManager>(_LogTestAuthManager());
        getIt.registerSingleton<PlatformRuntimeBridge>(
          PlatformRuntimeBridge(),
        );
        getIt.registerSingleton<SanadProtocolBridge>(SanadProtocolBridge());
        platform = LocalDaemonServerPlatform(
          security: LocalGatewaySecurity(
            config: LocalGatewaySecurityConfig(
              allowedPort: candidatePort,
              preauthBudgetPerPeer: 4,
            ),
            expectedToken: token,
          ),
        );
        try {
          await platform.initialize();
        } on SocketException {
          await platform.dispose();
          await getIt.reset();
          SessionManager.resetForTesting();
          rethrow;
        }
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      records.clear();
    });

    tearDown(() async {
      await subscription.cancel();
      Logger.root.level = previousLevel;
      await platform.dispose();
      SessionManager.resetForTesting();
      await getIt.reset();
      stateDb.dispose();
    });

    test(
      'anonymous status probe emits zero INFO connect/register/command/response/disconnect records',
      () async {
        final client = LocalGatewayCliClient(
          gatewayUri: Uri.parse('ws://127.0.0.1:$port/ws'),
          token: token.value,
          deviceId: 'quiet-probe-client',
          autoReconnect: false,
          connectTimeout: const Duration(seconds: 2),
          requestTimeout: const Duration(seconds: 2),
        );
        addTearDown(client.dispose);
        await client.connect();
        final result = await client.getSessionStatus(
          sessionId: 'nothing-here',
        );
        expect(result['event'], 'session_status');
        await client.dispose();
        await Future<void>.delayed(const Duration(milliseconds: 80));

        final info = records
            .where(_isServerRecord)
            .where((record) => record.level >= Level.INFO)
            .map((record) => '${record.loggerName}: ${record.message}')
            .toList();
        expect(
          info,
          isEmpty,
          reason:
              'Anonymous probe INFO records must be suppressed:\n${info.join('\n')}',
        );
      },
    );

    test(
      'hello-identified client lifecycle keeps one concise INFO connect and disconnect',
      () async {
        final socket = await WebSocket.connect(
          'ws://127.0.0.1:$port/ws',
          headers: {LocalGatewayCredentials.headerName: token.value},
        );
        final frames = StreamIterator<dynamic>(socket);
        expect(await frames.moveNext(), isTrue); // register_success
        socket.add(
          jsonEncode({
            'type': 'client.hello',
            'protocol': 'sanad.identity_presence',
            'version': 1,
            'client_instance_id': '11111111-1111-4111-8111-111111111111',
            'metadata': {'client_kind': 'desktop', 'platform_family': 'macos'},
          }),
        );
        expect(await frames.moveNext(), isTrue); // client.hello_ack
        await frames.cancel();
        await socket.close();
        for (var attempt = 0; attempt < 50; attempt += 1) {
          final disconnectLogged = records.where(_isServerRecord).any(
            (record) => record.message.contains('disconnected'),
          );
          if (disconnectLogged) break;
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }

        final info = records
            .where(_isServerRecord)
            .where((record) => record.level >= Level.INFO)
            .map((record) => record.message)
            .toList();
        expect(info, hasLength(2), reason: info.join('\n'));
        expect(
          info.where((line) => line.contains('client connected')),
          hasLength(1),
        );
        expect(
          info.where((line) => line.contains('client disconnected')),
          hasLength(1),
        );
        expect(info.join('\n'), isNot(contains('register_success')));
      },
    );

    test('mutating command logging remains INFO', () async {
      final socket = await WebSocket.connect(
        'ws://127.0.0.1:$port/ws',
        headers: {LocalGatewayCredentials.headerName: token.value},
      );
      final frames = StreamIterator<dynamic>(socket);
      expect(await frames.moveNext(), isTrue); // register_success
      socket.add(
        jsonEncode({
          'type': 'execute_command',
          'command': 'tool_permission_response',
          'request_id': 'req-permission-log',
          'payload': {
            'session_id': 'session-log',
            'request_id': 'permission-log',
            'allowed': true,
          },
        }),
      );
      expect(
        await frames.moveNext().timeout(const Duration(seconds: 5)),
        isTrue,
      );
      await frames.cancel();
      await socket.close();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final info = records
          .where(_isServerRecord)
          .where((record) => record.level >= Level.INFO)
          .map((record) => record.message)
          .join('\n');
      expect(
        info,
        contains('Received execute_command: tool_permission_response'),
      );
    });
  });
}
