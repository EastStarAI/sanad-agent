// Focused gateway tests for Task 662 G2: explicit `include_usage` enrichment on
// session status/history and the dedicated CLI usage-read command.
//
// Controlled fakes only: a scripted adapter and an in-memory secret store.
// Asserts the real request/dispatch path, zero provider I/O on plain reads,
// authoritative session-route resolution, and the allowlisted projection.

import 'dart:async';
import 'dart:io';

import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/secret_record.dart';
import 'package:sanad_agent/core/provider_runtime/secret_store.dart';
import 'package:sanad_agent/core/provider_usage/provider_usage_adapter.dart';
import 'package:sanad_agent/core/provider_usage/provider_usage_models.dart';
import 'package:sanad_agent/core/provider_usage/provider_usage_service.dart';
import 'package:sanad_agent/core/sanad_home/sanad_home_bootstrap.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
import 'package:test/test.dart';

import '../../../support/memory_provider_secret_store.dart';

ProviderInstance _instance(String id, {String templateId = 'opencode-go'}) =>
    ProviderInstance(
      id: id,
      templateId: templateId,
      displayName: 'Instance $id',
      protocol: 'openai_compatible',
      authMethod: 'api_key',
      baseUrl: 'https://example.invalid/v1',
      status: InstanceStatus.ready,
      createdAt: DateTime.utc(2026, 1, 1),
      updatedAt: DateTime.utc(2026, 1, 1),
    );

ProviderUsageSnapshot _snapshot(
  String instanceId, {
  String templateId = 'opencode-go',
}) => ProviderUsageSnapshot(
  providerInstanceId: instanceId,
  providerTemplateId: templateId,
  source: 'scripted_usage',
  fetchedAt: DateTime.utc(2026, 12, 19, 2, 10),
  windows: const [
    ProviderUsageWindow(
      type: ProviderUsageWindowType.session,
      label: 'Session',
      usedPercent: 23,
      remainingPercent: 77,
    ),
  ],
  availableResets: 1,
  resetCredits: const [ProviderUsageResetCredit(creditId: 'cred-sentinel')],
);

class _CountingSecretStore extends MemoryProviderSecretStore {
  int readCount = 0;

  @override
  SecretRecord? read(String instanceId) {
    readCount++;
    return super.read(instanceId);
  }
}

class _ScriptedAdapter implements ProviderUsageAdapter {
  @override
  final String templateId;
  final Future<ProviderUsageSnapshot> Function(String instanceId) onFetch;
  int fetchCount = 0;

  _ScriptedAdapter(this.templateId, this.onFetch);

  @override
  String get sourceLabel => 'scripted_usage';

  @override
  bool canFetch(ProviderUsageContext context) => true;

  @override
  Future<ProviderUsageSnapshot> fetch(ProviderUsageContext context) {
    fetchCount++;
    return onFetch(context.instanceId);
  }
}

void main() {
  late Directory tempDir;
  late AgentStateDatabase state;
  late SessionDB sessions;
  late SessionManager manager;
  late ProviderInstanceRepository repo;
  late _CountingSecretStore secrets;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('sanad_usage_enrich_');
    setSanadHomeOverride(tempDir.path);
    await SanadHomeBootstrap.identity().prepare();
    getIt.allowReassignment = true;
    state = AgentStateDatabase.inMemory();
    getIt.registerSingleton<AgentStateDatabase>(state);
    getIt.registerSingleton<AuthManager>(AuthManager());
    SessionManager.resetForTesting();
    sessions = SessionDB.fromState(state);
    manager = SessionManager();
    getIt.registerSingleton<SessionManager>(manager);
    repo = ProviderInstanceRepository.fromDatabase(state.db);
    getIt.registerSingleton<ProviderInstanceRepository>(repo);
    secrets = _CountingSecretStore();
    getIt.registerSingleton<SecretStore>(secrets);
  });

  tearDown(() async {
    SessionManager.resetForTesting();
    await getIt.reset();
    sessions.dispose();
    state.dispose();
    setSanadHomeOverride(null);
    tempDir.deleteSync(recursive: true);
  });

  void seedSession(String sessionId, {String? providerId}) {
    final at = DateTime.utc(2026, 12, 18, 10);
    sessions.saveSession(
      SessionState(
        sessionId: sessionId,
        model: 'gpt-4o',
        providerId: providerId,
        title: 'Session $sessionId',
        createdAt: at,
        updatedAt: at,
        lastUserMessageAt: at,
      ),
    );
  }

  SanadProtocolBridge bridgeWith({required ProviderUsageAdapter adapter}) {
    final registry = ProviderUsageRegistry()..register(adapter);
    getIt.registerSingleton<ProviderUsageService>(
      ProviderUsageService(
        instanceRepository: repo,
        secretStore: secrets,
        registry: registry,
        httpClientFactory: () => throw StateError('no HTTP in this test'),
        cliDeadline: const Duration(milliseconds: 100),
      ),
    );
    return SanadProtocolBridge();
  }

  /// Sends a command whose handler pulls non-usage provider dependencies; a
  /// bare envelope capture keeps the assertion on the usage result path.
  Future<Map<String, dynamic>> sendRaw(
    SanadProtocolBridge bridge,
    String command, {
    required Map<String, dynamic> payload,
  }) async {
    Map<String, dynamic>? captured;
    final handled = await bridge.handleCommand({
      'command': command,
      'request_id': 'req-test',
      'payload': {'request_id': 'req-test', ...payload},
    }, (envelope) async => captured = envelope);
    expect(handled, isTrue, reason: '$command must be dispatched');
    expect(captured, isNotNull);
    return captured!;
  }

  Future<Map<String, dynamic>> send(
    SanadProtocolBridge bridge,
    String command, {
    required Map<String, dynamic> payload,
  }) async {
    final emitted = <Map<String, dynamic>>[];
    final handled = await bridge.handleCommand({
      'command': command,
      'request_id': 'req-test',
      'payload': payload,
    }, (envelope) async => emitted.add(envelope));
    expect(handled, isTrue, reason: '$command must be dispatched');
    expect(emitted, hasLength(1));
    return Map<String, dynamic>.from(emitted.single);
  }

  test(
    'plain status and history do zero provider I/O and omit provider_usage',
    () async {
      const sessionId = 'sess-plain';
      seedSession(sessionId, providerId: 'prov-1');
      repo.createInstance(_instance('prov-1'));
      final adapter = _ScriptedAdapter(
        'opencode-go',
        (id) async => _snapshot(id),
      );
      final bridge = bridgeWith(adapter: adapter);

      final status = await send(
        bridge,
        CanonicalEventTypes.getSessionStatus,
        payload: {'session_id': sessionId},
      );
      expect((status['payload'] as Map).containsKey('provider_usage'), isFalse);

      final history = await send(
        bridge,
        CanonicalEventTypes.getSessionHistory,
        payload: {'session_id': sessionId},
      );
      expect((history['payload'] as Map).containsKey('provider_usage'), isFalse);
      expect(adapter.fetchCount, 0);
      expect(secrets.readCount, 0);
    },
  );

  test(
    'explicit include_usage enriches status and history with the same projection',
    () async {
      const sessionId = 'sess-enriched';
      seedSession(sessionId, providerId: 'prov-1');
      repo.createInstance(_instance('prov-1'));
      await secrets.write(
        'prov-1',
        const SecretRecord(
          instanceId: 'prov-1',
          apiKey: 'sk-sentinel',
          authMethod: 'api_key',
        ),
      );
      final adapter = _ScriptedAdapter(
        'opencode-go',
        (id) async => _snapshot(id),
      );
      final bridge = bridgeWith(adapter: adapter);

      final status = await send(
        bridge,
        CanonicalEventTypes.getSessionStatus,
        payload: {'session_id': sessionId, 'include_usage': true},
      );
      final statusUsage = Map<String, dynamic>.from(
        (status['payload'] as Map)['provider_usage'] as Map,
      );
      expect(statusUsage['status'], 'available');
      expect(statusUsage['cached'], isFalse);
      expect(statusUsage['provider_instance_id'], 'prov-1');
      expect(statusUsage['provider_template_id'], 'opencode-go');
      expect(statusUsage['available_resets'], 1);
      expect(statusUsage.toString().contains('cred-sentinel'), isFalse);
      expect(statusUsage.containsKey('reset_credits'), isFalse);
      expect(adapter.fetchCount, 1);

      final history = await send(
        bridge,
        CanonicalEventTypes.getSessionHistory,
        payload: {'session_id': sessionId, 'include_usage': true},
      );
      final historyUsage = Map<String, dynamic>.from(
        (history['payload'] as Map)['provider_usage'] as Map,
      );
      expect(historyUsage['status'], 'available');
      expect(historyUsage['provider_instance_id'], 'prov-1');
      expect(adapter.fetchCount, 2);
    },
  );

  test(
    'an unknown session and a session without a provider route do no provider I/O',
    () async {
      const noRoute = 'sess-no-route';
      seedSession(noRoute);
      final adapter = _ScriptedAdapter(
        'opencode-go',
        (id) async => _snapshot(id),
      );
      final bridge = bridgeWith(adapter: adapter);

      final unknown = await send(
        bridge,
        CanonicalEventTypes.getSessionStatus,
        payload: {'session_id': 'missing', 'include_usage': true},
      );
      expect(
        (unknown['payload'] as Map).containsKey('provider_usage'),
        isFalse,
      );

      final route = await send(
        bridge,
        CanonicalEventTypes.getSessionStatus,
        payload: {'session_id': noRoute, 'include_usage': true},
      );
      expect(route['payload'], isA<Map>());
      expect((route['payload'] as Map)['provider_usage'], {
        'status': 'unsupported',
        'reason': 'no_provider_route',
      });
      expect(adapter.fetchCount, 0);
      expect(secrets.readCount, 0);
    },
  );

  test(
    'a session whose provider instance has no adapter is unsupported with zero credential or adapter I/O',
    () async {
      const sessionId = 'sess-anthropic';
      seedSession(sessionId, providerId: 'prov-anthropic');
      repo.createInstance(
        _instance('prov-anthropic', templateId: 'anthropic'),
      );
      final adapter = _ScriptedAdapter(
        'opencode-go',
        (id) async => _snapshot(id),
      );
      final bridge = bridgeWith(adapter: adapter);

      final status = await send(
        bridge,
        CanonicalEventTypes.getSessionStatus,
        payload: {'session_id': sessionId, 'include_usage': true},
      );
      expect((status['payload'] as Map)['provider_usage'], {
        'status': 'unsupported',
        'provider_instance_id': 'prov-anthropic',
        'provider_template_id': 'anthropic',
        'reason': 'no_usage_adapter_for_template',
      });
      expect(adapter.fetchCount, 0);
      expect(secrets.readCount, 0);
    },
  );

  test(
    'deleted provider instance is unsupported with reason and no old reading',
    () async {
      const sessionId = 'sess-deleted';
      seedSession(sessionId, providerId: 'prov-gone');
      repo.createInstance(_instance('prov-gone'));
      final adapter = _ScriptedAdapter(
        'opencode-go',
        (id) async => _snapshot(id),
      );
      final bridge = bridgeWith(adapter: adapter);
      final first = await send(
        bridge,
        CanonicalEventTypes.getSessionStatus,
        payload: {'session_id': sessionId, 'include_usage': true},
      );
      expect(
        ((first['payload'] as Map)['provider_usage'] as Map)['status'],
        'available',
      );

      repo.delete('prov-gone');
      final second = await send(
        bridge,
        CanonicalEventTypes.getSessionStatus,
        payload: {'session_id': sessionId, 'include_usage': true},
      );
      expect((second['payload'] as Map)['provider_usage'], {
        'status': 'unsupported',
        'provider_instance_id': 'prov-gone',
        'reason': 'provider_instance_not_found',
      });
    },
  );

  test(
    'a hung usage read times out inside the gateway response and reports a typed failure without failing the status',
    () async {
      const sessionId = 'sess-hung';
      seedSession(sessionId, providerId: 'prov-hung');
      repo.createInstance(_instance('prov-hung'));
      final adapter = _ScriptedAdapter(
        'opencode-go',
        (id) => Completer<ProviderUsageSnapshot>().future,
      );
      final bridge = bridgeWith(adapter: adapter);

      final stopwatch = Stopwatch()..start();
      final status = await send(
        bridge,
        CanonicalEventTypes.getSessionStatus,
        payload: {'session_id': sessionId, 'include_usage': true},
      );
      stopwatch.stop();
      expect(status['event'], CanonicalEventTypes.sessionStatus);
      expect((status['payload'] as Map)['session_id'], sessionId);
      expect((status['payload'] as Map)['provider_usage'], {
        'status': 'not_fetched',
        'cached': false,
        'provider_instance_id': 'prov-hung',
        'provider_template_id': 'opencode-go',
        'attempt_failure': 'timeout',
      });
      expect(stopwatch.elapsedMilliseconds, lessThan(1500));
    },
  );

  test(
    'the dedicated usage-read command returns the same projection and rejects a missing instance id',
    () async {
      repo.createInstance(_instance('prov-read'));
      final adapter = _ScriptedAdapter(
        'opencode-go',
        (id) async => _snapshot(id),
      );
      final bridge = bridgeWith(adapter: adapter);

      final envelope = await sendRaw(
        bridge,
        CanonicalEventTypes.providerUsageRead,
        payload: {'provider_instance_id': 'prov-read'},
      );
      expect(envelope['event'], CanonicalEventTypes.providerUsageReadResult);
      expect(envelope['request_id'], 'req-test');
      final payload = Map<String, dynamic>.from(envelope['payload'] as Map);
      expect(payload['provider_instance_id'], 'prov-read');
      expect(payload['status'], 'available');
      expect(payload['cached'], isFalse);
      expect(payload['available_resets'], 1);
      expect(payload.toString().contains('cred-sentinel'), isFalse);

      final missing = await sendRaw(
        bridge,
        CanonicalEventTypes.providerUsageRead,
        payload: {'provider_instance_id': 'does-not-exist'},
      );
      expect(missing['payload'], {
        'request_id': 'req-test',
        'status': 'unsupported',
        'provider_instance_id': 'does-not-exist',
        'reason': 'provider_instance_not_found',
      });

      final invalid = await sendRaw(
        bridge,
        CanonicalEventTypes.providerUsageRead,
        payload: const {},
      );
      expect(invalid['event'], 'error');
      expect((invalid['payload'] as Map)['code'], 'invalid_request');
    },
  );
}
