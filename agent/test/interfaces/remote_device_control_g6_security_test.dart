import 'dart:async';
import 'dart:io';

import 'package:get_it/get_it.dart';
import 'package:logging/logging.dart';
import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/core/sanad_home/sanad_home_bootstrap.dart';
import 'package:sanad_agent/core/secrets_redactor.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/mcp_command_handler.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_gateway_behavior.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/device_command_admission.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:test/test.dart';

import '../support/memory_agent_secret_store.dart';

const _canary = 'g6-canary-bearer-9f3a7c2e1b88';
const _keyCanary = 'sk-g6canary82abcdefghijklmnop';

void main() {
  final getIt = GetIt.instance;

  late Directory tempDir;
  late DeviceCommandAdmission admission;
  late LocalWorkspaceRuntimeService runtime;
  late McpCommandHandler handler;
  late StreamSubscription<LogRecord> logSub;
  late List<String> logLines;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('sanad-g6-security-test');
    await SanadHomeBootstrap.atRoot(
      tempDir.path,
      scope: SanadHomeScope.identity,
    ).prepare();
    getIt.registerSingleton<AuthManager>(_HardwareAuthManager());
    admission = DeviceCommandAdmission(registeredDeviceId: () => 'device-a');
    runtime = LocalWorkspaceRuntimeService(
      sanadHomePath: tempDir.path,
      currentWorkingDirectory: tempDir.path,
    );
    handler = McpCommandHandler(
      runtimeService: runtime,
      admission: admission,
    );
    logLines = <String>[];
    Logger.root.level = Level.ALL;
    logSub = Logger.root.onRecord.listen((record) {
      logLines.add('${record.message} ${record.error ?? ''}');
    });
  });

  tearDown(() async {
    await logSub.cancel();
    Logger.root.level = Level.INFO;
    await getIt.reset();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  CanonicalEvent cloudMcp(String type, Map<String, dynamic> payload) {
    return CanonicalEvent(
      type: type,
      payload: {'device_id': 'device-a', 'cloud_admitted': true, ...payload},
    );
  }

  CanonicalEvent localMcp(String type, Map<String, dynamic> payload) {
    return CanonicalEvent(
      type: type,
      payload: {'device_id': 'device-a', ...payload},
    );
  }

  void expectNoCanary(Object? value) {
    final text = value.toString();
    expect(text, isNot(contains(_canary)));
    expect(text, isNot(contains(_keyCanary)));
  }

  test(
    'secret canaries never appear in preview, snapshot, export, or logs',
    () async {
      final probe = _LogProbe();
      probe.logFinePayload('command', {
        'command': CanonicalEventTypes.saveMcpServer,
        'payload': {
          'secrets': {'bearer_token': _canary},
          'config': {'name': 'docs', 'url': 'https://example.test/mcp'},
          'note': _keyCanary,
        },
      });

      final preview = await handler.buildSaveMcpServerEnvelope(
        cloudMcp(CanonicalEventTypes.saveMcpServer, {
          'request_id': 'req-g6-preview',
          'scope': 'global',
          'config': {'name': 'docs', 'url': 'https://example.test/mcp'},
          'secrets': {'bearer_token': _canary},
        }),
      );
      expect(preview['event'], CanonicalEventTypes.mcpServerSavePreview);
      final previewPayload = Map<String, dynamic>.from(
        preview['payload'] as Map,
      );
      expectNoCanary(preview);

      final saved = await handler.buildSaveMcpServerEnvelope(
        cloudMcp(CanonicalEventTypes.saveMcpServer, {
          'request_id': 'req-g6-save',
          'scope': 'global',
          'config': {'name': 'docs', 'url': 'https://example.test/mcp'},
          'secrets': {'bearer_token': _canary},
          'confirmation_token': previewPayload['confirmation_token'],
          'confirmation_fingerprint':
              previewPayload['confirmation_fingerprint'],
        }),
      );
      expect(saved['event'], CanonicalEventTypes.mcpServerSaved);
      expectNoCanary(saved);

      final listed = await handler.buildMcpServersEnvelope(
        cloudMcp(CanonicalEventTypes.listMcpServers, {
          'request_id': 'req-g6-list',
        }),
      );
      expectNoCanary(listed);

      final exported = await handler.buildExportMcpServersEnvelope(
        cloudMcp(CanonicalEventTypes.exportMcpServers, {
          'request_id': 'req-g6-export',
          'scope': 'global',
          'server_names': ['docs'],
        }),
      );
      expectNoCanary(exported);
      expect((exported['payload'] as Map)['credentials_excluded'], isTrue);

      expectNoCanary(logLines.join('\n'));
      expect(
        const SecretsRedactor().redactForLog({
          'secrets': {'bearer_token': _canary},
        }),
        isNot(contains(_canary)),
      );
    },
  );

  test(
    'fail-injection on invalid MCP save keeps canaries out of errors',
    () async {
      final preview = await handler.buildSaveMcpServerEnvelope(
        cloudMcp(CanonicalEventTypes.saveMcpServer, {
          'request_id': 'req-g6-fail-preview',
          'scope': 'global',
          'config': {'name': '', 'url': 'https://example.test/mcp'},
          'secrets': {'bearer_token': _canary},
        }),
      );
      final previewPayload = Map<String, dynamic>.from(
        preview['payload'] as Map,
      );

      final failed = await handler.buildSaveMcpServerEnvelope(
        cloudMcp(CanonicalEventTypes.saveMcpServer, {
          'request_id': 'req-g6-fail-save',
          'scope': 'global',
          'config': {'name': '', 'url': 'https://example.test/mcp'},
          'secrets': {'bearer_token': _canary},
          'confirmation_token': previewPayload['confirmation_token'],
          'confirmation_fingerprint':
              previewPayload['confirmation_fingerprint'],
        }),
      );
      expect(failed['event'], 'error');
      expectNoCanary(failed);
      final snapshot = await runtime.readMcpSnapshot();
      expectNoCanary(snapshot);
      expect((snapshot['global'] as Map)['servers'], isEmpty);
      expectNoCanary(logLines.join('\n'));
    },
  );

  test('confirmation answers are opaque and still bind the reviewed intent',
      () async {
    const canary = 'confirmation-canary-value';
    final preview = await handler.buildSaveMcpServerEnvelope(
      cloudMcp(CanonicalEventTypes.saveMcpServer, {
        'request_id': 'req-confirm-preview',
        'scope': 'global',
        'config': {
          'name': 'cli',
          'transport': 'stdio',
          'authType': 'none',
          'command': 'node',
          'args': ['server.js', '--api-key', canary],
        },
      }),
    );
    expect('$preview', isNot(contains(canary)));
    expect('$preview', isNot(contains('--api-key')));
    final payload = Map<String, dynamic>.from(preview['payload'] as Map);
    final token = payload['confirmation_token'] as String;
    final fingerprint = payload['confirmation_fingerprint'] as String;
    expect(fingerprint, isNot(contains(canary)));

    // A changed value under the same ticket is refused.
    final tampered = await handler.buildSaveMcpServerEnvelope(
      cloudMcp(CanonicalEventTypes.saveMcpServer, {
        'request_id': 'req-confirm-tampered',
        'scope': 'global',
        'confirmation_token': token,
        'confirmation_fingerprint': fingerprint,
        'config': {
          'name': 'cli',
          'transport': 'stdio',
          'authType': 'none',
          'command': 'node',
          'args': ['server.js', '--api-key', 'tampered-value'],
        },
      }),
    );
    expect(tampered['event'], 'error');
    expect('$tampered', isNot(contains('tampered-value')));

    // The reviewed intent itself still confirms and saves.
    final preview2 = await handler.buildSaveMcpServerEnvelope(
      cloudMcp(CanonicalEventTypes.saveMcpServer, {
        'request_id': 'req-confirm-preview2',
        'scope': 'global',
        'config': {
          'name': 'cli',
          'transport': 'stdio',
          'authType': 'none',
          'command': 'node',
          'args': ['server.js', '--api-key', canary],
        },
      }),
    );
    final payload2 = Map<String, dynamic>.from(preview2['payload'] as Map);
    final saved = await handler.buildSaveMcpServerEnvelope(
      cloudMcp(CanonicalEventTypes.saveMcpServer, {
        'request_id': 'req-confirm-save',
        'scope': 'global',
        'confirmation_token': payload2['confirmation_token'],
        'confirmation_fingerprint': payload2['confirmation_fingerprint'],
        'config': {
          'name': 'cli',
          'transport': 'stdio',
          'authType': 'none',
          'command': 'node',
          'args': ['server.js', '--api-key', canary],
        },
      }),
    );
    expect(saved['event'], CanonicalEventTypes.mcpServerSaved);
    expect('$saved', isNot(contains(canary)));
    expect(logLines.join('\n'), isNot(contains(canary)));
    final raw =
        await File('${tempDir.path}/mcp_config.json').readAsString();
    expect(raw, isNot(contains(canary)));
  });

  test('an unmatched secret argument is a typed code on Save and Test', () async {
    final saved = await handler.buildSaveMcpServerEnvelope(
      localMcp(CanonicalEventTypes.saveMcpServer, {
        'request_id': 'req-secret-arg-save',
        'scope': 'global',
        'config': {
          'name': 'cli',
          'transport': 'stdio',
          'authType': 'none',
          'command': 'node',
          'args': ['server.js', '-p$_keyCanary', '<secret>'],
        },
      }),
    );
    expect(saved['event'], 'error');
    final savedPayload = Map<String, dynamic>.from(saved['payload'] as Map);
    expect(savedPayload['code'], 'secret_argument_required');
    expect(savedPayload['message'], isNot(contains(_keyCanary)));
    expect(savedPayload['message'], isNot(contains('<secret>')));
    final snapshot = await runtime.readMcpSnapshot();
    expect((snapshot['global'] as Map)['servers'], isEmpty);

    final seeded = await handler.buildSaveMcpServerEnvelope(
      localMcp(CanonicalEventTypes.saveMcpServer, {
        'request_id': 'req-launcher-seed',
        'scope': 'global',
        'config': {
          'name': 'cli',
          'transport': 'stdio',
          'command': 'npx',
          'args': ['tsx', 'first.ts', '--api-key=$_keyCanary'],
        },
      }),
    );
    expect(seeded['event'], CanonicalEventTypes.mcpServerSaved);

    final inspected = await handler.buildInspectMcpServerEnvelope(
      localMcp(CanonicalEventTypes.inspectMcpServer, {
        'request_id': 'req-secret-arg-test',
        'scope': 'global',
        'server_name': 'cli',
        'config': {
          'name': 'cli',
          'transport': 'stdio',
          'authType': 'none',
          'command': 'npx',
          'args': ['tsx', 'second.ts', '--api-key=<secret>'],
        },
      }),
    );
    final inspectedPayload = Map<String, dynamic>.from(
      inspected['payload'] as Map,
    );
    expect(inspectedPayload['success'], isFalse);
    expect(inspectedPayload['error_code'], 'secret_argument_required');
    expect(inspectedPayload['error'], isNot(contains('<secret>')));
  });
}

class _HardwareAuthManager extends AuthManager {
  _HardwareAuthManager() : super(secretStore: MemoryAgentSecretStore());

  @override
  String get hardwareId => 'device-a';
}

class _LogProbe with SanadGatewayBehavior {
  @override
  Logger get logger => Logger('G6CanaryProbe');

  @override
  SanadProtocolBridge get protocolBridge => throw UnimplementedError();

  @override
  String get transportName => 'probe';
}
