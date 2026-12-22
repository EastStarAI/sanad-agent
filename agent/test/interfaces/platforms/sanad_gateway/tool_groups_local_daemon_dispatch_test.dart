import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:sanad_agent/capabilities/registry/tool_groups.dart';
import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/sanad_home/sanad_home_bootstrap.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_daemon_server_platform.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_gateway_credentials.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_gateway_security.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:test/test.dart';

import '../../../support/ephemeral_loopback_port.dart';
import '../../../support/memory_agent_secret_store.dart';

/// The tool-group commands as a Client reaches them: over the local daemon's
/// own WebSocket transport.
///
/// The bridge already dispatches `tools.groups` and `tools.set_group`, so this
/// suite proves the admission path in front of it. A command the canonical
/// translator does not accept is dropped by the platform with a warning and no
/// envelope, which is exactly what these cases fail on.
void main() {
  const token = LocalGatewayCredential('tool-groups-transport-token');

  late Directory root;
  late LocalDaemonServerPlatform platform;
  late LocalWorkspaceRuntimeService runtimeService;
  late int port;

  setUp(() async {
    root = Directory(
      Directory.systemTemp
          .createTempSync('sanad-tool-groups-transport-')
          .resolveSymbolicLinksSync(),
    );
    final home = Directory('${root.path}/home')..createSync();
    setSanadHomeOverride(home.path);
    setSanadStateHomeOverride(home.path);
    await SanadHomeBootstrap.prepareAll();

    await bindOnReservedLoopbackPort((candidatePort) async {
      await getIt.reset();
      port = candidatePort;
      runtimeService = LocalWorkspaceRuntimeService(
        sanadHomePath: home.path,
        currentWorkingDirectory: root.path,
      );
      getIt.registerSingleton<Config>(
        _ToolGroupsTransportConfig(candidatePort),
      );
      getIt.registerSingleton<AuthManager>(_FixedDeviceAuthManager());
      getIt.registerSingleton<LocalWorkspaceRuntimeService>(runtimeService);
      getIt.registerSingleton<SanadProtocolBridge>(SanadProtocolBridge());
      getIt.registerSingleton<PlatformRuntimeBridge>(PlatformRuntimeBridge());
      platform = LocalDaemonServerPlatform(
        security: LocalGatewaySecurity(
          config: LocalGatewaySecurityConfig(allowedPort: candidatePort),
          expectedToken: token,
        ),
      );
      try {
        await platform.initialize();
      } on SocketException {
        // Another suite won this reservation between probe and bind.
        await platform.dispose();
        await getIt.reset();
        rethrow;
      }
    });
  });

  tearDown(() async {
    await platform.dispose();
    await runtimeService.dispose();
    await getIt.reset();
    setSanadHomeOverride(null);
    setSanadStateHomeOverride(null);
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  test('tools.groups is admitted and answered with a groups result', () async {
    final client = await _LocalClient.connect(port, token);
    addTearDown(client.close);

    client.sendCommand(
      command: CanonicalEventTypes.toolsGroups,
      requestId: 'req-groups',
      payload: {'request_id': 'req-groups'},
    );

    final envelope = await client.awaitEvent(
      CanonicalEventTypes.toolsGroupsResult,
    );
    final payload = _payloadOf(envelope);

    expect(payload['request_id'], 'req-groups');
    final groups = (payload['groups'] as List).cast<Map<String, dynamic>>();
    // A group with no member in this scope is omitted instead of rendering an
    // empty row, so the assertion is on the groups this runtime can offer.
    expect(
      groups.map((group) => group['id']),
      containsAll(<String>[
        ToolGroups.files,
        ToolGroups.shell,
        ToolGroups.webSearch,
        ToolGroups.computerUse,
        ToolGroups.planningMemory,
        ToolGroups.skills,
        ToolGroups.interactionSecrets,
        ToolGroups.discovery,
      ]),
    );
    for (final group in groups) {
      expect(group['tool_count'], greaterThan(0), reason: '${group['id']}');
    }
  });

  test(
    'tools.set_group is admitted and answered with the written state',
    () async {
      final workspace = Directory('${root.path}/workspace')..createSync();
      final client = await _LocalClient.connect(port, token);
      addTearDown(client.close);

      client.sendCommand(
        command: CanonicalEventTypes.toolsSetGroup,
        requestId: 'req-set-group',
        payload: {
          'request_id': 'req-set-group',
          'group_id': ToolGroups.shell,
          'enabled': false,
          'workspace_path': workspace.path,
        },
      );

      final envelope = await client.awaitEvent(
        CanonicalEventTypes.toolsSetGroupResult,
      );
      final payload = _payloadOf(envelope);

      expect(payload['request_id'], 'req-set-group');
      expect(payload['group_id'], ToolGroups.shell);
      expect(payload['enabled'], isFalse);
      final shell = (payload['groups'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((group) => group['id'] == ToolGroups.shell);
      expect(shell['enabled'], isFalse);
    },
  );
}

class _ToolGroupsTransportConfig extends Config {
  _ToolGroupsTransportConfig(this._port);

  final int _port;

  @override
  String get localGatewayHost => '127.0.0.1';

  @override
  int get localGatewayPort => _port;

  @override
  String get localGatewayUrl => 'http://127.0.0.1:$_port';
}

/// A local transport acts for this device, whose identity the envelope stamps.
class _FixedDeviceAuthManager extends AuthManager {
  _FixedDeviceAuthManager() : super(secretStore: MemoryAgentSecretStore());

  @override
  String? get hardwareId => 'tool-groups-test-device';
}

/// One registered local Client socket and the frames it received.
class _LocalClient {
  _LocalClient._(this._socket, this._frames);

  /// Deadline for one expected answer. A loopback round trip is milliseconds;
  /// this only has to end the test instead of hanging on a dropped command.
  static const Duration answerDeadline = Duration(seconds: 20);

  final WebSocket _socket;
  final StreamIterator<dynamic> _frames;

  static Future<_LocalClient> connect(
    int port,
    LocalGatewayCredential token,
  ) async {
    final socket = await WebSocket.connect(
      'ws://127.0.0.1:$port/ws',
      headers: {LocalGatewayCredentials.headerName: token.value},
    );
    final frames = StreamIterator<dynamic>(socket);
    // A command may only be sent by a registered client.
    final first = jsonDecode(await _nextFrame(frames) as String);
    expect(first['type'], 'register_success');
    return _LocalClient._(socket, frames);
  }

  void sendCommand({
    required String command,
    required String requestId,
    required Map<String, dynamic> payload,
  }) {
    _socket.add(
      jsonEncode({
        'type': 'execute_command',
        'command': command,
        'request_id': requestId,
        'payload': payload,
      }),
    );
  }

  /// Reads frames until [event] arrives, skipping unrelated broadcasts.
  Future<Map<String, dynamic>> awaitEvent(String event) async {
    while (true) {
      final frame = jsonDecode(await _nextFrame(_frames) as String);
      if (frame is Map<String, dynamic> && frame['event'] == event) {
        return frame;
      }
    }
  }

  Future<void> close() async {
    await _frames.cancel();
    await _socket.close();
  }

  static Future<dynamic> _nextFrame(StreamIterator<dynamic> frames) async {
    final hasNext = await frames.moveNext().timeout(answerDeadline);
    if (!hasNext) {
      fail('The local transport closed before the expected answer arrived.');
    }
    return frames.current;
  }
}

Map<String, dynamic> _payloadOf(Map<String, dynamic> envelope) =>
    Map<String, dynamic>.from(envelope['payload'] as Map? ?? const {});
