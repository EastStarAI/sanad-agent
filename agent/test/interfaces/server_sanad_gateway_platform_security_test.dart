import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:get_it/get_it.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sanad_agent/capabilities/mcp/catalog/connector_catalog_entry.dart';
import 'package:sanad_agent/capabilities/mcp/tool_selection.dart';
import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/core/auth/device_authorization_client.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/update/agent_update_service.dart';
import 'package:sanad_agent/interfaces/models/device_control.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/models/workspace_control.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/delivery_presence_controller.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/device_control_command_handler.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/server_sanad_gateway_platform.dart';
import 'package:sanad_agent/interfaces/runtime/daemon_restart_coordinator.dart';
import 'package:sanad_agent/interfaces/runtime/device_command_admission.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/workspace_file_content_reader.dart';
import 'package:sanad_agent/interfaces/runtime/platform_session_channel.dart';
import 'package:sanad_auth_lock/sanad_auth_lock.dart';
import 'package:socket_io_client/socket_io_client.dart' as socket_io;
import 'package:socket_io_client/src/manager.dart';
import 'package:test/test.dart';

import '../support/memory_agent_secret_store.dart';

const blockedMcpReplaceCommands = <String>[
  CanonicalEventTypes.replaceMcpConfig,
];

class FakeManager implements Manager {
  @override
  Function() on(String event, Function fn) => () {};

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class FakeSocket implements socket_io.Socket {
  final Map<String, List<Function>> listeners = {};
  final List<Map<String, dynamic>> emittedEvents = [];
  Future<void>? pendingConnect;
  bool isConnected = false;

  @override
  Function() on(String event, Function fn) {
    listeners.putIfAbsent(event, () => []).add(fn);
    return () {};
  }

  @override
  socket_io.Socket emit(String event, [dynamic data]) {
    emittedEvents.add({'event': event, 'data': data});
    return this;
  }

  @override
  socket_io.Socket connect() {
    isConnected = true;
    pendingConnect = trigger('connect', null);
    return this;
  }

  Future<void> trigger(String event, dynamic data) async {
    for (final callback in listeners[event] ?? const <Function>[]) {
      final result = callback(data);
      if (result is Future) {
        await result;
      }
    }
  }

  void unawaitedTrigger(String event, dynamic data) {
    for (final callback in listeners[event] ?? const <Function>[]) {
      callback(data);
    }
  }

  @override
  bool get connected => isConnected;

  @override
  socket_io.Socket disconnect() {
    isConnected = false;
    return this;
  }

  @override
  Manager get io => FakeManager();

  @override
  void dispose() {
    listeners.clear();
    isConnected = false;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeAuthManager extends AuthManager {
  final _controller = StreamController<void>.broadcast();
  bool authenticated = true;
  bool cloudAuthorized = true;
  int refreshAttempts = 0;
  int reloadAttempts = 0;
  final reloadErrors = <Object>[];
  String? token;
  String? pairing;
  String? pending;

  @override
  Stream<void> get changes => _controller.stream;

  @override
  String? get deviceToken => token;

  @override
  String? get pairingToken => pairing;

  @override
  String? get pendingDeviceToken => pending;

  @override
  bool get hasPendingDevicePairing => pairing != null && pending != null;

  @override
  bool get isAuthenticated => authenticated;

  @override
  bool get canAuthenticateCloudAgent => cloudAuthorized;

  @override
  String get hardwareId => 'test-device-id';

  @override
  Future<bool> reload({bool notifyIfChanged = false}) async {
    reloadAttempts += 1;
    if (reloadErrors.isNotEmpty) throw reloadErrors.removeAt(0);
    return false;
  }

  @override
  Future<bool> refreshAccessToken(String portalUrl) async {
    refreshAttempts += 1;
    return true;
  }

  void setCloudAuthorized(bool value) {
    cloudAuthorized = value;
    _controller.add(null);
  }

  Future<void> close() => _controller.close();
}

class TrackingPlatformRuntimeBridge extends PlatformRuntimeBridge {
  int registeredSessionCount = 0;

  @override
  void registerSessionClient(
    String sessionId,
    PlatformSessionChannel channel, {
    String? deviceId,
  }) {
    registeredSessionCount += 1;
    super.registerSessionClient(sessionId, channel, deviceId: deviceId);
  }
}

class TrackingWorkspaceRuntimeService extends LocalWorkspaceRuntimeService {
  TrackingWorkspaceRuntimeService({required super.sanadHomePath});

  final List<String> calls = [];
  bool? lastManagedRemote;

  @override
  Future<List<Map<String, dynamic>>> listWorkspaces() async {
    calls.add(CanonicalEventTypes.listWorkspaces);
    return const [];
  }

  @override
  Future<Map<String, dynamic>> createWorkspace({
    String? name,
    String? path,
    String? description,
    bool managedRemote = false,
  }) async {
    lastManagedRemote = managedRemote;
    calls.add(CanonicalEventTypes.createWorkspace);
    return {
      'id': 'ws-1',
      'name': name ?? 'workspace',
      'display_name': name ?? 'workspace',
      'path': '/managed/workspaces/${name ?? 'workspace'}',
      'source': 'managed_remote',
      'is_current': false,
      'is_missing': false,
      'availability': 'available',
    };
  }

  @override
  Future<String> removeWorkspace({
    required String workspaceId,
    bool managedRemote = false,
  }) async {
    lastManagedRemote = managedRemote;
    calls.add(CanonicalEventTypes.removeWorkspace);
    return workspaceId;
  }

  @override
  Future<Map<String, dynamic>> relocateWorkspace({
    required String workspaceId,
    required String newPath,
    bool managedRemote = false,
    String? expectedFingerprint,
  }) async {
    lastManagedRemote = managedRemote;
    calls.add(CanonicalEventTypes.relocateWorkspace);
    return const {};
  }

  @override
  Future<Map<String, dynamic>> browseWorkspaceTree({
    String? workspaceId,
    String? path,
    int maxEntries = 200,
    bool managedRemote = false,
    String? remoteWorkspaceRoot,
  }) async {
    lastManagedRemote = managedRemote;
    calls.add(CanonicalEventTypes.browseWorkspaceTree);
    return {
      'workspace_id': '',
      'root_path': '',
      'path': '',
      'parent_path': null,
      'entries': const [],
      'truncated': false,
    };
  }

  @override
  Future<String> createFolder({
    required String parentPath,
    required String name,
    bool managedRemote = false,
  }) async {
    lastManagedRemote = managedRemote;
    calls.add(CanonicalEventTypes.createFolder);
    return parentPath;
  }

  @override
  Future<String> renameFolder({
    required String path,
    required String newName,
    bool managedRemote = false,
  }) async {
    lastManagedRemote = managedRemote;
    calls.add(CanonicalEventTypes.renameFolder);
    return path;
  }

  @override
  Future<String> deleteFolder(
    String path, {
    bool managedRemote = false,
    String? expectedFingerprint,
  }) async {
    lastManagedRemote = managedRemote;
    calls.add(CanonicalEventTypes.deleteFolder);
    return path;
  }

  @override
  Future<WorkspaceMutationPreview> previewDeleteFolder(
    String path, {
    bool managedRemote = false,
  }) async {
    lastManagedRemote = managedRemote;
    return _trackingPreview(CanonicalEventTypes.deleteFolder, path);
  }

  @override
  Future<WorkspaceMutationPreview> previewRelocateWorkspace({
    required String workspaceId,
    required String newPath,
  }) async {
    // Preview is reached only from the managed-remote relocate branch.
    lastManagedRemote = true;
    return _trackingPreview(CanonicalEventTypes.relocateWorkspace, newPath);
  }

  WorkspaceMutationPreview _trackingPreview(String operation, String path) =>
      WorkspaceMutationPreview(
        operation: operation,
        path: path,
        fingerprint: 'fp',
        summary: 'preview',
        entryCount: 0,
        truncated: false,
      );

  @override
  Future<Map<String, dynamic>> readMcpSnapshot({String? workspaceId}) async {
    calls.add(CanonicalEventTypes.listMcpServers);
    return const {};
  }

  @override
  Future<Map<String, dynamic>> saveMcpServer({
    required String scope,
    String? workspaceId,
    required Map<String, dynamic> config,
  }) async {
    calls.add(CanonicalEventTypes.saveMcpServer);
    return const {};
  }

  @override
  Future<Map<String, dynamic>> deleteMcpServer({
    required String scope,
    String? workspaceId,
    required String serverName,
  }) async {
    calls.add(CanonicalEventTypes.deleteMcpServer);
    return const {};
  }

  @override
  Future<Map<String, dynamic>> replaceMcpConfig({
    required String scope,
    String? workspaceId,
    required Map<String, dynamic> document,
  }) async {
    calls.add(CanonicalEventTypes.replaceMcpConfig);
    return const {};
  }

  @override
  Future<Map<String, dynamic>> inspectMcpServer({
    required String serverName,
    String scope = 'effective',
    String? workspaceId,
  }) async {
    calls.add(CanonicalEventTypes.inspectMcpServer);
    return const {};
  }

  @override
  Future<Map<String, dynamic>> listConnectorCatalog({String? workspaceId}) async {
    calls.add(CanonicalEventTypes.listConnectorCatalog);
    return const {'entries': <Map<String, dynamic>>[], 'catalog_size': 0};
  }

  @override
  Future<ConnectorConnectOutcome> connectConnector({
    required String entryId,
    required String scope,
    String? workspaceId,
    String? clientId,
    String? clientSecret,
  }) async {
    calls.add(CanonicalEventTypes.connectConnector);
    return ConnectorConnectOutcome(
      entryId: entryId,
      connectionState: ConnectorConnectionState.connected,
      authorization: ConnectorAuthorizationKind.none,
      toolSelection: McpToolSelection.all,
      selectionSource: ConnectorSelectionSource.all,
      config: const {},
      snapshot: const {},
    );
  }
}

Map<String, dynamic> _proofPayload(String proof) {
  final encoded = proof.split('.')[1];
  return jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(encoded))))
      as Map<String, dynamic>;
}

void main() {
  final getIt = GetIt.instance;
  late Directory tempDir;
  late FakeSocket socket;
  late FakeAuthManager authManager;
  late TrackingPlatformRuntimeBridge runtimeBridge;
  late TrackingWorkspaceRuntimeService workspaceRuntime;
  late ServerSanadGatewayPlatform platform;
  late DeliveryPresenceController deliveryPresence;
  late MemoryAgentSecretStore secrets;
  late List<Completer<void>> registrationRetryDelays;
  late Completer<void> registrationRetryRequested;

  setUp(() async {
    getIt.allowReassignment = true;
    tempDir = await Directory.systemTemp.createTemp('sanad-platform-test');
    setSanadHomeOverride(tempDir.path);
    socket = FakeSocket();
    secrets = MemoryAgentSecretStore();
    registrationRetryDelays = <Completer<void>>[];
    registrationRetryRequested = Completer<void>();
    deliveryPresence = DeliveryPresenceController();
    runtimeBridge = TrackingPlatformRuntimeBridge();
    workspaceRuntime = TrackingWorkspaceRuntimeService(
      sanadHomePath: tempDir.path,
    );

    authManager = FakeAuthManager();
    getIt.registerSingleton<AuthManager>(authManager);
    getIt.registerSingleton<Config>(Config());
    getIt.registerSingleton<DeviceCommandAdmission>(
      DeviceCommandAdmission(registeredDeviceId: () => 'test-device-id'),
    );
    getIt.registerSingleton<DaemonRestartCoordinator>(
      DaemonRestartCoordinator(exitDaemon: (_) {}),
    );
    final bridge = SanadProtocolBridge();
    getIt.registerSingleton<SanadProtocolBridge>(bridge);
    getIt.registerSingleton<DeviceControlCommandHandler>(
      DeviceControlCommandHandler(
        admission: getIt<DeviceCommandAdmission>(),
        bridge: bridge,
        restartCoordinator: getIt<DaemonRestartCoordinator>(),
        updateService: () => _ScriptedUpdateService(
          checkResult: const AgentUpdateResult(
            status: AgentUpdateStatus.upToDate,
            currentVersion: '1.0.0',
            availableVersion: '1.0.0',
          ),
          applyResult: const AgentUpdateResult(
            status: AgentUpdateStatus.upToDate,
            currentVersion: '1.0.0',
          ),
        ),
        isSupervised: () => true,
      ),
    );
    getIt.registerSingleton<PlatformRuntimeBridge>(runtimeBridge);
    getIt.registerSingleton<LocalWorkspaceRuntimeService>(workspaceRuntime);

    platform = ServerSanadGatewayPlatform(
      socketFactory: (_, _) => socket,
      deliveryPresence: deliveryPresence,
      identityLoader: () =>
          DeviceKeyIdentity.loadOrCreate(secretStore: secrets),
      registrationRetryDelay: (_) {
        final delay = Completer<void>();
        registrationRetryDelays.add(delay);
        if (!registrationRetryRequested.isCompleted) {
          registrationRetryRequested.complete();
        }
        return delay.future;
      },
      httpClient: MockClient(
        (_) async => http.Response(
          '',
          200,
          headers: {'date': HttpDate.format(DateTime.now().toUtc())},
        ),
      ),
    );
    await platform.initialize();
    await socket.pendingConnect;
    await socket.trigger('register_success', {'device_id': 'test-device-id'});
    socket.emittedEvents.clear();
  });

  tearDown(() async {
    await platform.dispose();
    deliveryPresence.dispose();
    await authManager.close();
    setSanadHomeOverride(null);
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
    await getIt.reset();
  });

  test(
    'Cloud copy carries only event-local successful Local exclusions',
    () async {
      const localInstance = '11111111-1111-4111-8111-111111111111';
      const cloudOnlyInstance = '22222222-2222-4222-8222-222222222222';
      deliveryPresence.acceptInterest({
        'protocol': deliveryPresenceProtocol,
        'version': deliveryPresenceVersion,
        'type': 'cloud.delivery_interest',
        'revision': 1,
        'cloud_recipient_instances_complete': true,
        'cloud_recipient_instance_ids': [localInstance, cloudOnlyInstance],
        'lease_ms': 30000,
      });
      deliveryPresence.recordLocalDelivery('event-1', [localInstance]);

      await platform.sendResponse(
        GatewayResponse(
          sessionId: 'session-1',
          eventId: 'event-1',
          message: Message(role: MessageRole.assistant, content: 'answer'),
        ),
      );

      final emitted = socket.emittedEvents.singleWhere(
        (entry) => entry['event'] == 'device_event',
      );
      final data = emitted['data'] as Map<String, dynamic>;
      expect(data['event_id'], 'event-1');
      expect(data['local_delivery_client_instance_ids'], [localInstance]);
    },
  );

  test('one active session transitions Cloud-only to Local and back', () async {
    const instanceId = '11111111-1111-4111-8111-111111111111';
    deliveryPresence.acceptInterest({
      'protocol': deliveryPresenceProtocol,
      'version': deliveryPresenceVersion,
      'type': 'cloud.delivery_interest',
      'revision': 1,
      'cloud_recipient_instances_complete': true,
      'cloud_recipient_instance_ids': [instanceId],
      'lease_ms': 30000,
    });

    Future<void> send(String eventId) => platform.sendResponse(
      GatewayResponse(
        sessionId: 'active-session',
        eventId: eventId,
        message: Message(role: MessageRole.assistant, content: eventId),
      ),
    );

    await send('cloud-only');
    deliveryPresence.updateLocalMember(
      'local-socket',
      clientInstanceId: instanceId,
    );
    deliveryPresence.recordLocalDelivery('local-only', [instanceId]);
    await send('local-only');
    deliveryPresence.removeLocalMember('local-socket');
    deliveryPresence.recordLocalDelivery('cloud-fallback', const <String>[]);
    await send('cloud-fallback');

    final cloudEventIds = socket.emittedEvents
        .where((entry) => entry['event'] == 'device_event')
        .map((entry) => (entry['data'] as Map<String, dynamic>)['event_id'])
        .toList();
    expect(cloudEventIds, ['cloud-only', 'cloud-fallback']);
    expect(platform.socket, same(socket));
  });

  test(
    'User session alone does not keep the Agent cloud transport online',
    () async {
      expect(platform.socket, same(socket));
      expect(socket.connected, isTrue);
      expect(authManager.isAuthenticated, isTrue);

      authManager.setCloudAuthorized(false);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(authManager.isAuthenticated, isTrue);
      expect(platform.socket, isNull);
      expect(socket.connected, isFalse);

      authManager.setCloudAuthorized(true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(platform.socket, same(socket));
      expect(socket.connected, isTrue);
    },
  );

  test('invalid Agent credential never refreshes the User session', () async {
    socket.emittedEvents.clear();

    await socket.trigger('register_failed', {
      'error': 'Invalid or missing agent token',
      'code': 'AUTH_INVALID_TOKEN',
    });

    expect(authManager.refreshAttempts, 0);
    expect(socket.emittedEvents, isEmpty);
  });

  test(
    'auth lock timeout is contained and registration requests a fresh challenge',
    () async {
      authManager.token = 'sanad_device_synthetic-credential';
      authManager.reloadErrors.add(
        const AuthFileLockTimeout(Duration(seconds: 15)),
      );
      socket.emittedEvents.clear();
      final attemptsBefore = authManager.reloadAttempts;

      final registration = socket.trigger('device_challenge', {
        'nonce': 'stale-before-lock-timeout',
      });
      await registrationRetryRequested.future;

      expect(registrationRetryDelays, hasLength(1));
      expect(socket.emittedEvents, isEmpty);
      final concurrentRegistration = socket.trigger('device_challenge', {
        'nonce': 'also-stale-during-lock-timeout',
      });

      registrationRetryDelays.single.complete();
      await Future.wait([registration, concurrentRegistration]);

      expect(authManager.reloadAttempts, attemptsBefore + 2);
      expect(socket.emittedEvents, [
        {'event': 'request_device_challenge', 'data': null},
      ]);
    },
  );

  test(
    'key-bound registration requires and signs a Gateway challenge',
    () async {
      authManager.token = 'sanad_device_synthetic-credential';
      socket.emittedEvents.clear();

      await socket.trigger('connect', null);

      expect(socket.emittedEvents, [
        {'event': 'request_device_challenge', 'data': null},
      ]);

      socket.emittedEvents.clear();
      await socket.trigger('device_challenge', {'nonce': 'gateway-nonce-1'});

      final registration = socket.emittedEvents.singleWhere(
        (event) =>
            event['event'] == 'register_device' &&
            event['data'] is Map &&
            (event['data'] as Map).containsKey('device_proof'),
      );

      final payload = Map<String, dynamic>.from(registration['data'] as Map);
      expect(payload['device_token'], 'sanad_device_synthetic-credential');
      expect(payload['capabilities'], isA<Map<String, dynamic>>());
      expect(payload['transport_capabilities'], ['delivery_presence_v1']);
      expect(payload, isNot(contains('pairing_token')));
      expect(payload, isNot(contains('proposed_device_token')));
      final proof = payload['device_proof'] as String;
      final claims = _proofPayload(proof);
      expect(claims['htm'], 'SOCKET');
      expect(claims['htu'], 'sanad-gateway:register_device');
      expect(claims['nonce'], 'gateway-nonce-1');
      expect(claims['jti'], isNotEmpty);
      expect(payload.toString(), isNot(contains('private_key')));
    },
  );

  test(
    'pairing registration is challenged and carries the same public key proof',
    () async {
      authManager.pairing = 'synthetic-pairing-token';
      authManager.pending = 'sanad_synthetic-pending-credential';
      socket.emittedEvents.clear();

      await socket.trigger('connect', null);
      expect(socket.emittedEvents, [
        {'event': 'request_device_challenge', 'data': null},
      ]);

      socket.emittedEvents.clear();
      await socket.trigger('device_challenge', {'nonce': 'pairing-nonce-1'});

      final registration = socket.emittedEvents.singleWhere(
        (event) =>
            event['event'] == 'register_device' &&
            event['data'] is Map &&
            (event['data'] as Map)['pairing_token'] ==
                'synthetic-pairing-token',
      );
      final payload = Map<String, dynamic>.from(registration['data'] as Map);
      expect(payload['pairing_token'], 'synthetic-pairing-token');
      expect(
        payload['proposed_device_token'],
        'sanad_synthetic-pending-credential',
      );
      expect(payload['public_jwk'], isA<Map>());
      final proof = payload['device_proof'] as String;
      final claims = _proofPayload(proof);
      expect(claims['nonce'], 'pairing-nonce-1');
      expect(claims['htu'], 'sanad-gateway:register_device');
      expect(payload.toString(), isNot(contains('private_key')));
    },
  );

  test('blocks authentication exchange on both cloud envelope paths', () async {
    await socket.trigger('execute_command', {
      'command': 'authentication_exchange',
      'payload': {'session_id': 'auth-session'},
    });
    await socket.trigger('protocol_event', {
      'type': 'authentication_exchange',
      'payload': <String, dynamic>{},
      'session_id': 'auth-session',
    });

    expect(runtimeBridge.registeredSessionCount, 0);
    expect(socket.emittedEvents, isEmpty);
  });

  group('cloud managed workspace admission', () {
    test(
      'dispatches create_workspace as managed remote without a session',
      () async {
        await socket.trigger('execute_command', {
          'command': CanonicalEventTypes.createWorkspace,
          'device_id': 'test-device-id',
          'payload': {
            'request_id': 'req-create',
            'session_id': 'sess-123',
            'name': 'remote-notes',
            'path': '/etc/passwd',
          },
        });

        expect(workspaceRuntime.calls, [CanonicalEventTypes.createWorkspace]);
        expect(workspaceRuntime.lastManagedRemote, isTrue);
        expect(runtimeBridge.registeredSessionCount, 0);
        expect(socket.emittedEvents, isNotEmpty);
        final data =
            socket.emittedEvents.single['data'] as Map<String, dynamic>;
        expect(data['event'], CanonicalEventTypes.workspaceCreated);
      },
    );

    test(
      'dispatches empty browse as managed remote without listing through session',
      () async {
        await socket.trigger('execute_command', {
          'command': CanonicalEventTypes.browseWorkspaceTree,
          'device_id': 'test-device-id',
          'payload': {'request_id': 'req-browse', 'session_id': 'sess-123'},
        });

        expect(workspaceRuntime.calls, [
          CanonicalEventTypes.browseWorkspaceTree,
        ]);
        expect(workspaceRuntime.lastManagedRemote, isTrue);
        expect(runtimeBridge.registeredSessionCount, 0);
      },
    );

    test(
      'S19 a cloud payload with managed_remote false is still managed',
      () async {
        for (final command in [
          CanonicalEventTypes.listWorkspaces,
          CanonicalEventTypes.createWorkspace,
          CanonicalEventTypes.removeWorkspace,
          CanonicalEventTypes.relocateWorkspace,
          CanonicalEventTypes.browseWorkspaceTree,
          CanonicalEventTypes.createFolder,
          CanonicalEventTypes.renameFolder,
          CanonicalEventTypes.deleteFolder,
        ]) {
          workspaceRuntime.lastManagedRemote = null;
          await socket.trigger('execute_command', {
            'command': command,
            'device_id': 'test-device-id',
            'payload': {
              'request_id': 'req-s19-$command',
              'session_id': 'sess-123',
              'managed_remote': false,
              'workspace_id': 'ws-1',
              'name': 'n',
              'new_name': 'n2',
              'path': '/tmp',
              'parent_path': '/tmp',
              'new_path': '/tmp',
            },
          });
          if (command == CanonicalEventTypes.listWorkspaces) {
            expect(workspaceRuntime.calls, contains(command));
            continue;
          }
          expect(workspaceRuntime.lastManagedRemote, isTrue, reason: command);
        }
        expect(runtimeBridge.registeredSessionCount, 0);
      },
    );

    test(
      'reads a bound session workspace file for a cloud caller',
      () async {
        await File('${tempDir.path}/notes.txt').writeAsString('hello cloud');
        getIt.registerSingleton<WorkspaceFileContentReader>(
          WorkspaceFileContentReader(
            resolveTrustedRoot: (id) async => tempDir.path,
            sessionWorkspaceId: (id) => id == 'sess-123' ? 'ws-1' : null,
            acceptedDeviceIds: () => {'test-device-id'},
            protectedRoots: () => const [],
          ),
        );

        await socket.trigger('execute_command', {
          'command': CanonicalEventTypes.readWorkspaceFile,
          'device_id': 'test-device-id',
          'payload': {
            'request_id': 'req-read-remote',
            'session_id': 'sess-123',
            'workspace_id': 'ws-1',
            'path': 'notes.txt',
          },
        });

        final emitted = socket.emittedEvents.singleWhere(
          (entry) => entry['event'] == 'device_event',
        );
        final data = emitted['data'] as Map<String, dynamic>;
        expect(data['event'], CanonicalEventTypes.workspaceFileContent);
        final payload = data['payload'] as Map;
        expect(payload['request_id'], 'req-read-remote');
        expect(payload['content'], 'hello cloud');
      },
    );

    test('dispatches workspace record removal as managed remote', () async {
      await socket.trigger('execute_command', {
        'command': CanonicalEventTypes.removeWorkspace,
        'device_id': 'test-device-id',
        'payload': {
          'request_id': 'req-remove-workspace',
          'session_id': 'sess-123',
          'workspace_id': 'ws-1',
        },
      });

      expect(workspaceRuntime.calls, [CanonicalEventTypes.removeWorkspace]);
      expect(workspaceRuntime.lastManagedRemote, isTrue);
      expect(runtimeBridge.registeredSessionCount, 0);
      final data = socket.emittedEvents.single['data'] as Map<String, dynamic>;
      expect(data['event'], CanonicalEventTypes.workspaceRemoved);
      expect((data['payload'] as Map)['workspace_id'], 'ws-1');
    });

    test('rejects a mismatched workspace command as wrong_device', () async {
      await socket.trigger('execute_command', {
        'command': CanonicalEventTypes.createWorkspace,
        'device_id': 'other-device',
        'payload': {
          'request_id': 'req-create-wrong',
          'session_id': 'sess-123',
          'name': 'blocked',
        },
      });
      _expectDisabledError(
        socket.emittedEvents,
        requestId: 'req-create-wrong',
        code: DeviceControlErrorCodes.wrongDevice,
      );
      expect(workspaceRuntime.calls, isEmpty);
      expect(runtimeBridge.registeredSessionCount, 0);
    });

    test('rejects a workspace command without device_id', () async {
      await socket.trigger('execute_command', {
        'command': CanonicalEventTypes.createWorkspace,
        'payload': {
          'request_id': 'req-create-missing-device',
          'session_id': 'sess-123',
          'name': 'blocked',
        },
      });
      expect(socket.emittedEvents, hasLength(1));
      final data = socket.emittedEvents.single['data'] as Map<String, dynamic>;
      final payload = data['payload'] as Map<String, dynamic>;
      expect(data['event'], 'error');
      expect(payload['request_id'], 'req-create-missing-device');
      expect(payload['code'], DeviceControlErrorCodes.invalidRequest);
      expect(workspaceRuntime.calls, isEmpty);
      expect(runtimeBridge.registeredSessionCount, 0);
    });

    test(
      'dispatches protocol_event workspace browse without session registration',
      () async {
        await socket.trigger('protocol_event', {
          'event': CanonicalEventTypes.browseWorkspaceTree,
          'type': CanonicalEventTypes.browseWorkspaceTree,
          'device_id': 'test-device-id',
          'session_id': 'sess-123',
          'payload': {'request_id': 'req-browse-event'},
        });

        expect(workspaceRuntime.calls, [
          CanonicalEventTypes.browseWorkspaceTree,
        ]);
        expect(workspaceRuntime.lastManagedRemote, isTrue);
        expect(runtimeBridge.registeredSessionCount, 0);
      },
    );

    test('allows list_workspaces through the cloud adapter', () async {
      await socket.trigger('execute_command', {
        'command': CanonicalEventTypes.listWorkspaces,
        'device_id': 'test-device-id',
        'payload': {'request_id': 'req-list', 'session_id': 'sess-list'},
      });

      expect(workspaceRuntime.calls, [CanonicalEventTypes.listWorkspaces]);
      expect(runtimeBridge.registeredSessionCount, 0);
      final response = socket.emittedEvents.singleWhere(
        (item) => item['event'] == 'device_event',
      );
      final data = response['data'] as Map<String, dynamic>;
      expect(data['event'], CanonicalEventTypes.workspacesList);
      expect(data['payload'], containsPair('request_id', 'req-list'));
    });

    test(
      'answers a cloud request even before the requester is back in delivery interest (Task 124 D2)',
      () async {
        // A Client cloud socket reconnected: the Gateway's current interest set
        // does not list it yet, so broadcast egress is suppressed.
        deliveryPresence.acceptInterest({
          'protocol': deliveryPresenceProtocol,
          'version': deliveryPresenceVersion,
          'type': 'cloud.delivery_interest',
          'revision': 1,
          'cloud_recipient_instances_complete': true,
          'cloud_recipient_instance_ids': const <String>[],
          'lease_ms': 30000,
        });
        expect(deliveryPresence.shouldEmitCloud, isFalse);

        await socket.trigger('execute_command', {
          'command': CanonicalEventTypes.listWorkspaces,
          'device_id': 'test-device-id',
          'payload': {'request_id': 'req-after-reconnect', 'session_id': 'sess-list'},
        });

        final response = socket.emittedEvents.singleWhere(
          (item) => item['event'] == 'device_event',
        );
        final data = response['data'] as Map<String, dynamic>;
        expect(data['event'], CanonicalEventTypes.workspacesList);
        expect(data['payload'], containsPair('request_id', 'req-after-reconnect'));

        // Uncorrelated broadcast egress stays governed by delivery interest.
        socket.emittedEvents.clear();
        await platform.sendResponse(
          GatewayResponse(
            sessionId: 'session-1',
            eventId: 'broadcast-1',
            message: Message(role: MessageRole.assistant, content: 'answer'),
          ),
        );
        expect(socket.emittedEvents.where((item) => item['event'] == 'device_event'), isEmpty);
      },
    );

    test('rejects list_workspaces without a device id', () async {
      await socket.trigger('execute_command', {
        'command': CanonicalEventTypes.listWorkspaces,
        'payload': {
          'request_id': 'req-list-missing-device',
          'session_id': 'sess-list',
        },
      });

      expect(workspaceRuntime.calls, isEmpty);
      expect(runtimeBridge.registeredSessionCount, 0);
      final response = socket.emittedEvents.singleWhere(
        (item) => item['event'] == 'device_event',
      );
      final data = response['data'] as Map<String, dynamic>;
      expect(data['event'], 'error');
      expect(
        (data['payload'] as Map)['code'],
        DeviceControlErrorCodes.invalidRequest,
      );
    });
  });

  group('cloud remote MCP management admission', () {
    test('dispatches list_mcp_servers without registering a session', () async {
      await socket.trigger('execute_command', {
        'command': CanonicalEventTypes.listMcpServers,
        'device_id': 'test-device-id',
        'payload': {'request_id': 'req-list-mcp', 'session_id': 'sess-123'},
      });

      expect(workspaceRuntime.calls, [CanonicalEventTypes.listMcpServers]);
      expect(runtimeBridge.registeredSessionCount, 0);
      final data = socket.emittedEvents.single['data'] as Map<String, dynamic>;
      expect(data['event'], CanonicalEventTypes.mcpServersList);
      expect((data['payload'] as Map)['request_id'], 'req-list-mcp');
    });

    test(
      'issues a save preview then mutates only after confirmation',
      () async {
        await socket.trigger('execute_command', {
          'command': CanonicalEventTypes.saveMcpServer,
          'device_id': 'test-device-id',
          'payload': {
            'request_id': 'req-save-preview',
            'session_id': 'sess-123',
            'scope': 'global',
            'config': {'name': 'docs', 'url': 'https://example.test/mcp'},
            'secrets': {'bearer_token': 'must-not-persist-in-preview'},
          },
        });

        expect(workspaceRuntime.calls, isEmpty);
        expect(runtimeBridge.registeredSessionCount, 0);
        final preview =
            socket.emittedEvents.single['data'] as Map<String, dynamic>;
        expect(preview['event'], CanonicalEventTypes.mcpServerSavePreview);
        final previewPayload = Map<String, dynamic>.from(
          preview['payload'] as Map,
        );
        expect(previewPayload.toString(), isNot(contains('must-not-persist')));
        final token = previewPayload['confirmation_token']?.toString() ?? '';
        final fingerprint =
            previewPayload['confirmation_fingerprint']?.toString() ?? '';
        expect(token, isNotEmpty);
        expect(fingerprint, isNotEmpty);

        socket.emittedEvents.clear();
        await socket.trigger('execute_command', {
          'command': CanonicalEventTypes.saveMcpServer,
          'device_id': 'test-device-id',
          'payload': {
            'request_id': 'req-save-confirm',
            'session_id': 'sess-123',
            'scope': 'global',
            'config': {'name': 'docs', 'url': 'https://example.test/mcp'},
            'secrets': {'bearer_token': 'must-not-persist-in-preview'},
            'confirmation_token': token,
            'confirmation_fingerprint': fingerprint,
          },
        });

        expect(workspaceRuntime.calls, [CanonicalEventTypes.saveMcpServer]);
        expect(runtimeBridge.registeredSessionCount, 0);
        final saved =
            socket.emittedEvents.single['data'] as Map<String, dynamic>;
        expect(saved['event'], CanonicalEventTypes.mcpServerSaved);
      },
    );

    test('dispatches list_connector_catalog without a confirmation ticket', () async {
      await socket.trigger('execute_command', {
        'command': CanonicalEventTypes.listConnectorCatalog,
        'device_id': 'test-device-id',
        'payload': {'request_id': 'req-catalog', 'session_id': 'sess-123'},
      });

      expect(workspaceRuntime.calls, [CanonicalEventTypes.listConnectorCatalog]);
      expect(runtimeBridge.registeredSessionCount, 0);
      final data = socket.emittedEvents.single['data'] as Map<String, dynamic>;
      expect(data['event'], CanonicalEventTypes.connectorCatalogList);
      expect((data['payload'] as Map)['request_id'], 'req-catalog');
    });

    test('connector connect needs the reviewed ticket on cloud', () async {
      await socket.trigger('execute_command', {
        'command': CanonicalEventTypes.connectConnector,
        'device_id': 'test-device-id',
        'payload': {
          'request_id': 'req-connect-preview',
          'session_id': 'sess-123',
          'entry_id': 'deepwiki',
          'scope': 'global',
        },
      });

      expect(workspaceRuntime.calls, isEmpty);
      final preview = socket.emittedEvents.single['data'] as Map<String, dynamic>;
      expect(preview['event'], CanonicalEventTypes.mcpServerSavePreview);
      final previewPayload = preview['payload'] as Map<String, dynamic>;
      expect(previewPayload['operation'], CanonicalEventTypes.connectConnector);
      final token = previewPayload['confirmation_token']?.toString() ?? '';
      final fingerprint =
          previewPayload['confirmation_fingerprint']?.toString() ?? '';
      expect(token, isNotEmpty);
      expect(fingerprint, isNotEmpty);

      socket.emittedEvents.clear();
      await socket.trigger('execute_command', {
        'command': CanonicalEventTypes.connectConnector,
        'device_id': 'test-device-id',
        'payload': {
          'request_id': 'req-connect-confirm',
          'session_id': 'sess-123',
          'entry_id': 'deepwiki',
          'scope': 'global',
          'confirmation_token': token,
          'confirmation_fingerprint': fingerprint,
        },
      });

      expect(workspaceRuntime.calls, [CanonicalEventTypes.connectConnector]);
      final connected =
          socket.emittedEvents.single['data'] as Map<String, dynamic>;
      expect(connected['event'], CanonicalEventTypes.connectorConnected);
    });

    test(
      'still rejects replace_mcp_config before session or MCP runtime access',
      () async {
        for (final command in blockedMcpReplaceCommands) {
          socket.emittedEvents.clear();
          await socket.trigger('execute_command', {
            'command': command,
            'device_id': 'test-device-id',
            'payload': {
              'request_id': 'req-$command',
              'session_id': 'sess-123',
              'scope': 'global',
              'document': <String, dynamic>{},
            },
          });
          _expectDisabledError(
            socket.emittedEvents,
            requestId: 'req-$command',
            code: 'remote_mcp_management_disabled',
          );
        }

        socket.emittedEvents.clear();
        await socket.trigger('protocol_event', {
          'event': CanonicalEventTypes.replaceMcpConfig,
          'type': CanonicalEventTypes.replaceMcpConfig,
          'session_id': 'sess-123',
          'payload': {
            'request_id': 'req-replace-event',
            'scope': 'global',
            'document': <String, dynamic>{},
          },
        });
        _expectDisabledError(
          socket.emittedEvents,
          requestId: 'req-replace-event',
          code: 'remote_mcp_management_disabled',
        );

        expect(runtimeBridge.registeredSessionCount, 0);
        expect(workspaceRuntime.calls, isEmpty);
      },
    );

    test('rejects a mismatched MCP command as wrong_device', () async {
      await socket.trigger('execute_command', {
        'command': CanonicalEventTypes.listMcpServers,
        'device_id': 'other-device',
        'payload': {'request_id': 'req-mcp-wrong', 'session_id': 'sess-123'},
      });
      _expectDisabledError(
        socket.emittedEvents,
        requestId: 'req-mcp-wrong',
        code: DeviceControlErrorCodes.wrongDevice,
      );
      expect(workspaceRuntime.calls, isEmpty);
      expect(runtimeBridge.registeredSessionCount, 0);
    });

    test(
      'dispatches protocol_event MCP list without session registration',
      () async {
        await socket.trigger('protocol_event', {
          'event': CanonicalEventTypes.listMcpServers,
          'type': CanonicalEventTypes.listMcpServers,
          'device_id': 'test-device-id',
          'session_id': 'sess-123',
          'payload': {'request_id': 'req-list-mcp-event'},
        });

        expect(workspaceRuntime.calls, [CanonicalEventTypes.listMcpServers]);
        expect(runtimeBridge.registeredSessionCount, 0);
      },
    );
  });

  group('cloud device-control admission', () {
    test(
      'dispatches a matching update check without registering a session',
      () async {
        await socket.trigger('execute_command', {
          'command': DeviceControlCommands.updateCheck,
          'device_id': 'test-device-id',
          'payload': {'request_id': 'req-check', 'session_id': 'sess-123'},
        });
        expect(socket.emittedEvents, hasLength(1));
        final emitted = socket.emittedEvents.single;
        expect(emitted['event'], 'device_event');
        final data = emitted['data'] as Map<String, dynamic>;
        expect(data['event'], DeviceControlCommands.updateCheckResult);
        expect(
          (data['payload'] as Map)['status'],
          AgentUpdateStatus.upToDate.wireName,
        );
        expect(runtimeBridge.registeredSessionCount, 0);
      },
    );

    test(
      'rejects apply without confirmation as confirmation_required',
      () async {
        await socket.trigger('execute_command', {
          'command': DeviceControlCommands.updateApply,
          'device_id': 'test-device-id',
          'payload': {
            'request_id': 'req-apply',
            'session_id': 'sess-123',
            'target_version': '1.2.3',
            'manifest_revision': 'rev-1',
            'manifest_fingerprint': 'fp-1',
          },
        });
        _expectDisabledError(
          socket.emittedEvents,
          requestId: 'req-apply',
          code: DeviceControlErrorCodes.confirmationRequired,
        );
        expect(runtimeBridge.registeredSessionCount, 0);
      },
    );

    test('rejects a mismatched device_id without listing workspaces', () async {
      await socket.trigger('execute_command', {
        'command': CanonicalEventTypes.listWorkspaces,
        'device_id': 'other-device',
        'payload': {'request_id': 'req-wrong', 'session_id': 'sess-123'},
      });
      _expectDisabledError(
        socket.emittedEvents,
        requestId: 'req-wrong',
        code: DeviceControlErrorCodes.wrongDevice,
      );
      expect(workspaceRuntime.calls, isEmpty);
      expect(runtimeBridge.registeredSessionCount, 0);
    });

    test(
      'rejects a mismatched device-control command as wrong_device',
      () async {
        await socket.trigger('execute_command', {
          'command': DeviceControlCommands.updateCheck,
          'device_id': 'other-device',
          'payload': {'request_id': 'req-check', 'session_id': 'sess-123'},
        });
        _expectDisabledError(
          socket.emittedEvents,
          requestId: 'req-check',
          code: DeviceControlErrorCodes.wrongDevice,
        );
        expect(runtimeBridge.registeredSessionCount, 0);
      },
    );

    test('dispatches device.cli.execute and emits cli output and terminal result', () async {
      await socket.trigger('execute_command', {
        'command': CanonicalEventTypes.deviceCliExecute,
        'device_id': 'test-device-id',
        'request_id': 'req-cli-cloud-1',
        'payload': {
          'request_id': 'req-cli-cloud-1',
          'argv': ['version'],
        },
      });

      final cliStdouts = socket.emittedEvents.where(
        (entry) =>
            entry['event'] == 'device_event' &&
            (entry['data'] as Map)['event'] ==
                CanonicalEventTypes.deviceCliStdout,
      );
      expect(cliStdouts, isNotEmpty);

      final cliResults = socket.emittedEvents.where(
        (entry) =>
            entry['event'] == 'device_event' &&
            (entry['data'] as Map)['event'] ==
                CanonicalEventTypes.deviceCliResult,
      );
      expect(cliResults, isNotEmpty);
      final resultData = cliResults.first['data'] as Map<String, dynamic>;
      expect(resultData['payload']['exit_code'], 0);
      expect(resultData['payload']['request_id'], 'req-cli-cloud-1');
    });

    test(
      'rejects a mismatched device_id for device.cli.execute as wrong_device',
      () async {
        await socket.trigger('execute_command', {
          'command': CanonicalEventTypes.deviceCliExecute,
          'device_id': 'other-device-id',
          'request_id': 'req-cli-wrong-device',
          'payload': {
            'request_id': 'req-cli-wrong-device',
            'session_id': 'sess-123',
            'argv': ['version'],
          },
        });

        _expectDisabledError(
          socket.emittedEvents,
          requestId: 'req-cli-wrong-device',
          code: DeviceControlErrorCodes.wrongDevice,
        );
      },
    );

    test('dispatches device.cli.cancel over cloud socket', () async {
      await socket.trigger('execute_command', {
        'command': CanonicalEventTypes.deviceCliCancel,
        'device_id': 'test-device-id',
        'request_id': 'req-cli-cancel-cloud',
        'payload': {
          'request_id': 'req-cli-cancel-cloud',
          'target_request_id': 'non-existent-in-flight-req',
        },
      });

      final cancelErrors = socket.emittedEvents.where(
        (entry) =>
            entry['event'] == 'device_event' &&
            (entry['data'] as Map)['type'] == 'error' &&
            (entry['data'] as Map)['payload']['code'] == 'not_found',
      );
      expect(cancelErrors, isNotEmpty);
    });
  });

  group('cloud explicit steer ingress', () {
    Map<String, dynamic> attachmentSteer({
      required String command,
      required String deviceId,
      String requestId = 'req-steer-attachments',
      String attachmentId = 'att-1',
    }) => {
      'command': command,
      'device_id': deviceId,
      'request_id': requestId,
      'payload': {
        'session_id': 'sess-123',
        'request_id': requestId,
        'message': 'look at this',
        'attachment_ids': [attachmentId],
      },
    };

    test('refuses session.steer with attachments exactly once', () async {
      await socket.trigger(
        'execute_command',
        attachmentSteer(command: 'session.steer', deviceId: 'test-device-id'),
      );

      _expectSingleSteerRefusal(
        socket.emittedEvents,
        requestId: 'req-steer-attachments',
        sessionId: 'sess-123',
      );
    });

    test('refuses think:steer with attachments exactly once', () async {
      final command = attachmentSteer(
        command: 'think',
        deviceId: 'test-device-id',
        requestId: 'req-think-steer',
      );
      (command['payload'] as Map<String, dynamic>)['mode'] = 'steer';

      await socket.trigger('execute_command', command);

      _expectSingleSteerRefusal(
        socket.emittedEvents,
        requestId: 'req-think-steer',
        sessionId: 'sess-123',
      );
    });

    test('refuses an invalid attachment list on an explicit steer', () async {
      final command = attachmentSteer(
        command: 'steer',
        deviceId: 'test-device-id',
        requestId: 'req-steer-invalid',
        attachmentId: '../bad-id',
      );

      await socket.trigger('execute_command', command);

      _expectSingleSteerRefusal(
        socket.emittedEvents,
        requestId: 'req-steer-invalid',
        sessionId: 'sess-123',
      );
    });

    test('keeps the wrong-device guard ahead of the steer refusal', () async {
      await socket.trigger(
        'execute_command',
        attachmentSteer(
          command: 'session.steer',
          deviceId: 'other-device',
          requestId: 'req-steer-wrong-device',
        ),
      );

      _expectDisabledError(
        socket.emittedEvents,
        requestId: 'req-steer-wrong-device',
        code: DeviceControlErrorCodes.wrongDevice,
      );
    });

    test('does not refuse a text-only steer', () async {
      await socket.trigger('execute_command', {
        'command': 'steer',
        'device_id': 'test-device-id',
        'request_id': 'req-text-only-steer',
        'payload': {
          'session_id': 'sess-123',
          'request_id': 'req-text-only-steer',
          'message': 'keep going',
        },
      });

      expect(socket.emittedEvents, isEmpty);
    });
  });
}

void _expectSingleSteerRefusal(
  List<Map<String, dynamic>> emittedEvents, {
  required String requestId,
  required String sessionId,
}) {
  expect(emittedEvents, hasLength(1));
  final emitted = emittedEvents.single;
  expect(emitted['event'], 'device_event');
  final data = emitted['data'] as Map<String, dynamic>;
  expect(data['type'], 'event');
  expect(data['event'], 'error');
  expect(data['session_id'], sessionId);
  final payload = data['payload'] as Map<String, dynamic>;
  expect(payload['session_id'], sessionId);
  expect(payload['request_id'], requestId);
  expect(payload['code'], 'steer_attachments_unsupported');
  expect(payload['is_fatal'], isFalse);
}

void _expectDisabledError(
  List<Map<String, dynamic>> emittedEvents, {
  required String requestId,
  required String code,
}) {
  expect(emittedEvents, hasLength(1));
  final emitted = emittedEvents.single;
  expect(emitted['event'], 'device_event');
  final data = emitted['data'] as Map<String, dynamic>;
  expect(data['type'], 'event');
  expect(data['event'], 'error');
  expect(data['session_id'], 'sess-123');
  final payload = data['payload'] as Map<String, dynamic>;
  expect(payload['request_id'], requestId);
  expect(payload['code'], code);
}

class _ScriptedUpdateService extends AgentUpdateService {
  _ScriptedUpdateService({required this.checkResult, required this.applyResult})
    : super(
        currentVersion: '1.0.0',
        executablePath: '/tmp/sanad-agent',
        isSourceManaged: false,
        client: http.Client(),
      );

  final AgentUpdateResult checkResult;
  final AgentUpdateResult applyResult;

  @override
  Future<AgentUpdateResult> check({String? targetVersion}) async => checkResult;

  @override
  Future<AgentUpdateResult> update({
    String? targetVersion,
    String? expectedManifestTag,
    String? expectedManifestCommit,
  }) async => applyResult;
}
