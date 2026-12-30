import 'dart:io';

import 'dart:async';

import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/permissions/workspace_policy.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_checkpoint_store.dart';
import 'package:test/test.dart';
import '../support/memory_workspace_policy_store.dart';

class FakePlatformRuntimeBridge extends PlatformRuntimeBridge {
  Map<String, dynamic> nextDecision = const {
    'allowed': true,
    'scope': 'workspace',
  };
  Map<String, dynamic>? lastPermissionPayload;
  int requestCount = 0;

  @override
  Future<Map<String, dynamic>> requestToolPermission({
    required String sessionId,
    required Map<String, dynamic> payload,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    requestCount++;
    lastPermissionPayload = payload;
    return nextDecision;
  }
}

class BlockingPlatformRuntimeBridge extends PlatformRuntimeBridge {
  final List<Completer<Map<String, dynamic>>> _decisions = [];
  final StreamController<int> _requestCounts = StreamController<int>.broadcast(
    sync: true,
  );
  int requestCount = 0;
  int activeRequestCount = 0;
  int maxActiveRequestCount = 0;

  @override
  Future<Map<String, dynamic>> requestToolPermission({
    required String sessionId,
    required Map<String, dynamic> payload,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    final decision = Completer<Map<String, dynamic>>();
    _decisions.add(decision);
    requestCount++;
    activeRequestCount++;
    if (activeRequestCount > maxActiveRequestCount) {
      maxActiveRequestCount = activeRequestCount;
    }
    _requestCounts.add(requestCount);
    try {
      return await decision.future;
    } finally {
      activeRequestCount--;
    }
  }

  Future<void> waitForRequestCount(int expected) async {
    if (requestCount >= expected) return;
    await _requestCounts.stream
        .firstWhere((count) => count >= expected)
        .timeout(const Duration(seconds: 2));
  }

  void resolveRequest(int index, {bool allowed = true, String scope = 'once'}) {
    _decisions[index].complete({'allowed': allowed, 'scope': scope});
  }

  Future<void> close() => _requestCounts.close();
}

class _CancellingBridge extends PlatformRuntimeBridge {
  final Completer<void> started = Completer<void>();
  final Completer<Map<String, dynamic>> decision = Completer();
  final List<String> cancelledRequestIds = [];

  @override
  Future<Map<String, dynamic>> requestToolPermission({
    required String sessionId,
    required Map<String, dynamic> payload,
    Duration timeout = const Duration(seconds: 60),
  }) {
    if (!started.isCompleted) started.complete();
    return decision.future;
  }

  @override
  bool cancelPermissionRequest({
    required String requestId,
    String? sessionId,
    String outcome = 'cancelled',
  }) {
    cancelledRequestIds.add(requestId);
    if (!decision.isCompleted) {
      decision.complete({
        'cancelled': true,
        'allowed': false,
        'outcome': outcome,
      });
    }
    return true;
  }
}

class FakeCheckpointStore extends SuspendedCheckpointStore {
  final Map<String, SuspendedCheckpoint> byRequestId = {};

  @override
  Future<void> save(SuspendedCheckpoint checkpoint) async {
    byRequestId[checkpoint.requestId] = checkpoint;
  }

  @override
  Future<SuspendedCheckpoint?> getByRequestId(String requestId) async {
    return byRequestId[requestId];
  }

  @override
  Future<void> updateStatus({
    required String requestId,
    required String status,
  }) async {
    final current = byRequestId[requestId];
    if (current == null) return;
    byRequestId[requestId] = current.copyWith(
      status: status,
      updatedAt: DateTime.now(),
    );
  }
}

void main() {
  group('PermissionManager', () {
    late Directory tempDir;
    late Directory workspaceDir;
    late MemoryWorkspacePolicyStore store;
    late FakePlatformRuntimeBridge bridge;
    late FakeCheckpointStore checkpointStore;
    late PermissionManager manager;
    late LocalToolSpec shellTool;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp(
        'permission-manager-test',
      );
      workspaceDir = Directory('${tempDir.path}/workspace')
        ..createSync(recursive: true);
      store = MemoryWorkspacePolicyStore();
      store.bind(workspaceDir.path, workspaceDir.path);
      bridge = FakePlatformRuntimeBridge();
      checkpointStore = FakeCheckpointStore();
      manager = PermissionManager(
        policyStore: store,
        platformRuntimeBridge: bridge,
        checkpointStore: checkpointStore,
      );
      shellTool = const LocalToolSpec(
        name: 'shell_execute',
        displayName: 'Shell Execute',
        description: 'Run a shell command through the platform.',
        inputSchema: {
          'type': 'object',
          'properties': {
            'command': {'type': 'string'},
          },
          'required': ['command'],
        },
        source: {'type': 'platform', 'owner': 'platform', 'id': 'local-ui'},
        category: 'system',
        workspaceRequired: true,
        approval: {
          'mode': 'default',
          'sensitive': true,
          'scope': 'workspace',
          'permission_class': 'shell',
        },
        execution: {'target': 'platform'},
      );
    });

    tearDown(() async {
      await tempDir.delete(recursive: true);
    });

    test(
      'persists workspace allow decisions and skips duplicate prompts',
      () async {
        final context = ToolContext(
          sessionId: 'thread-1',
          toolCallId: 'call-1',
          metadata: {
            'workspace': {
              'id': workspaceDir.path,
              'name': 'workspace',
              'path': workspaceDir.path,
            },
          },
        );

        await manager.ensureAuthorized(
          tool: shellTool,
          arguments: {'command': 'ls -la'},
          context: context,
        );

        final policy = await store.readPolicy(workspaceDir.path);
        expect(policy.permissions.allow, contains('shell_execute::ls -la'));
        expect(bridge.requestCount, equals(1));
        expect(bridge.lastPermissionPayload?['tool_call_id'], 'call-1');
        expect(checkpointStore.byRequestId.values, isNotEmpty);
        expect(
          checkpointStore.byRequestId.values.single.status,
          equals('executing_tool'),
          reason: 'an allowed call marks its checkpoint before the side effect',
        );

        await manager.ensureAuthorized(
          tool: shellTool,
          arguments: {'command': 'ls -la'},
          context: context,
        );

        expect(bridge.requestCount, equals(1));
      },
    );

    test(
      'denial rejects only the current call and prompts again later',
      () async {
        bridge.nextDecision = const {'allowed': false, 'scope': 'workspace'};
        final context = ToolContext(
          sessionId: 'thread-2',
          toolCallId: 'call-2',
          metadata: {
            'workspace': {
              'id': workspaceDir.path,
              'name': 'workspace',
              'path': workspaceDir.path,
            },
          },
        );

        await expectLater(
          manager.ensureAuthorized(
            tool: shellTool,
            arguments: {'command': 'rm -rf build'},
            context: context,
          ),
          throwsA(isA<Exception>()),
        );

        final policy = await store.readPolicy(workspaceDir.path);
        expect(policy.permissions.deny, isEmpty);
        expect(bridge.requestCount, equals(1));
        expect(
          checkpointStore.byRequestId.values.single.status,
          equals('awaiting_permission'),
          reason: 'a denial never writes a post-answer status',
        );

        bridge.nextDecision = const {'allowed': true, 'scope': 'once'};
        await manager.ensureAuthorized(
          tool: shellTool,
          arguments: {'command': 'rm -rf build'},
          context: context,
        );

        expect(bridge.requestCount, equals(2));
      },
    );

    test(
      'uses explicit approval keys with sanitized display arguments',
      () async {
        final context = ToolContext(
          sessionId: 'thread-external',
          toolCallId: 'call-external',
          metadata: {
            'workspace': {
              'id': workspaceDir.path,
              'name': 'workspace',
              'path': workspaceDir.path,
            },
          },
        );
        const approvalKey =
            'external_workspace_path::file_write::/external/file.txt';

        await manager.ensureAuthorized(
          tool: shellTool,
          arguments: {
            'path': '/external/file.txt',
            'content': 'private content',
          },
          context: context,
          approvalKeyOverride: approvalKey,
          permissionDisplayArguments: const {
            'action': 'file_write',
            'path': '/external/file.txt',
          },
        );

        final policy = await store.readPolicy(workspaceDir.path);
        expect(policy.permissions.allow, contains(approvalKey));
        expect(bridge.lastPermissionPayload?['approval_key'], approvalKey);
        expect(bridge.lastPermissionPayload?['tool_input'], const {
          'action': 'file_write',
          'path': '/external/file.txt',
        });
        expect(
          bridge.lastPermissionPayload.toString(),
          isNot(contains('private content')),
        );
        expect(
          checkpointStore.byRequestId.values.single.toolArguments['content'],
          'private content',
        );

        await manager.ensureAuthorized(
          tool: shellTool,
          arguments: {
            'path': '/external/file.txt',
            'content': 'updated private content',
          },
          context: context,
          approvalKeyOverride: approvalKey,
          permissionDisplayArguments: const {
            'action': 'file_write',
            'path': '/external/file.txt',
          },
        );
        expect(bridge.requestCount, equals(1));
      },
    );

    test(
      'does not serialize approvals of different calls in one session',
      () async {
        final blockingBridge = BlockingPlatformRuntimeBridge();
        final concurrentCheckpoints = FakeCheckpointStore();
        final concurrentManager = PermissionManager(
          policyStore: store,
          platformRuntimeBridge: blockingBridge,
          checkpointStore: concurrentCheckpoints,
        );
        final context = ToolContext(
          sessionId: 'thread-concurrent',
          metadata: {
            'workspace': {
              'id': workspaceDir.path,
              'name': 'workspace',
              'path': workspaceDir.path,
            },
          },
        );

        final authorizations = List<Future<void>>.generate(
          5,
          (index) => concurrentManager.ensureAuthorized(
            tool: shellTool,
            arguments: {'command': 'read-external-$index'},
            context: ToolContext(
              sessionId: context.sessionId,
              toolCallId: 'call-$index',
              metadata: context.metadata,
            ),
          ),
        );

        await blockingBridge.waitForRequestCount(5);
        expect(blockingBridge.activeRequestCount, 5);
        expect(concurrentCheckpoints.byRequestId, hasLength(5));

        for (var index = 0; index < authorizations.length; index++) {
          blockingBridge.resolveRequest(index);
        }

        await Future.wait(authorizations);
        expect(blockingBridge.maxActiveRequestCount, 5);
        expect(
          concurrentCheckpoints.byRequestId.values.map(
            (checkpoint) => checkpoint.status,
          ),
          everyElement('executing_tool'),
        );
        await blockingBridge.close();
      },
    );

    test('serializes approvals of the same call', () async {
      final blockingBridge = BlockingPlatformRuntimeBridge();
      final grantManager = PermissionManager(
        policyStore: store,
        platformRuntimeBridge: blockingBridge,
        checkpointStore: FakeCheckpointStore(),
      );
      final metadata = {
        'workspace': {
          'id': workspaceDir.path,
          'name': 'workspace',
          'path': workspaceDir.path,
        },
      };
      final authorizations = [
        grantManager.ensureAuthorized(
          tool: shellTool,
          arguments: {'command': 'shared-command'},
          context: ToolContext(
            sessionId: 'thread-shared-grant',
            toolCallId: 'call-same',
            metadata: metadata,
          ),
        ),
        grantManager.ensureAuthorized(
          tool: shellTool,
          arguments: {'command': 'shared-command'},
          context: ToolContext(
            sessionId: 'thread-shared-grant',
            toolCallId: 'call-same',
            metadata: metadata,
          ),
        ),
      ];

      await blockingBridge.waitForRequestCount(1);
      expect(blockingBridge.activeRequestCount, 1);
      blockingBridge.resolveRequest(0, scope: 'session');
      await Future.wait(authorizations);

      // The second authorization re-evaluated after the first and reused the
      // new session grant instead of prompting again.
      expect(blockingBridge.requestCount, 1);
      expect(blockingBridge.maxActiveRequestCount, 1);
      await blockingBridge.close();
    });

    test(
      'denial releases the next permission request in the session',
      () async {
        final blockingBridge = BlockingPlatformRuntimeBridge();
        final denialManager = PermissionManager(
          policyStore: store,
          platformRuntimeBridge: blockingBridge,
          checkpointStore: FakeCheckpointStore(),
        );
        final metadata = {
          'workspace': {
            'id': workspaceDir.path,
            'name': 'workspace',
            'path': workspaceDir.path,
          },
        };
        final denied = denialManager.ensureAuthorized(
          tool: shellTool,
          arguments: {'command': 'first'},
          context: ToolContext(
            sessionId: 'thread-denial-queue',
            toolCallId: 'call-denied',
            metadata: metadata,
          ),
        );
        final deniedExpectation = expectLater(
          denied,
          throwsA(isA<Exception>()),
        );
        final allowed = denialManager.ensureAuthorized(
          tool: shellTool,
          arguments: {'command': 'second'},
          context: ToolContext(
            sessionId: 'thread-denial-queue',
            toolCallId: 'call-denied',
            metadata: metadata,
          ),
        );

        await blockingBridge.waitForRequestCount(1);
        blockingBridge.resolveRequest(0, allowed: false);
        await deniedExpectation;
        await blockingBridge.waitForRequestCount(2);
        blockingBridge.resolveRequest(1);
        await allowed;

        expect(blockingBridge.maxActiveRequestCount, 1);
        await blockingBridge.close();
      },
    );

    test(
      'an approval wait pauses and resumes the deadline, even if denied',
      () async {
        bridge.nextDecision = const {'allowed': false, 'scope': 'once'};
        final events = <String>[];
        final pauseManager = PermissionManager(
          policyStore: store,
          platformRuntimeBridge: bridge,
          checkpointStore: FakeCheckpointStore(),
          onApprovalWaitStarted: (sessionId, toolCallId) =>
              events.add('start:$sessionId:$toolCallId'),
          onApprovalWaitEnded: (sessionId, toolCallId) =>
              events.add('end:$sessionId:$toolCallId'),
        );

        await expectLater(
          pauseManager.ensureAuthorized(
            tool: shellTool,
            arguments: {'command': 'paused'},
            context: ToolContext(
              sessionId: 'thread-pause',
              toolCallId: 'call-pause',
              metadata: {
                'workspace': {
                  'id': workspaceDir.path,
                  'name': 'workspace',
                  'path': workspaceDir.path,
                },
              },
            ),
          ),
          throwsA(isA<Exception>()),
        );

        expect(events, [
          'start:thread-pause:call-pause',
          'end:thread-pause:call-pause',
        ]);
      },
    );

    test(
      'cancelling a waiting call cancels its pending permission card',
      () async {
        final cancellingBridge = _CancellingBridge();
        final cancellingManager = PermissionManager(
          policyStore: store,
          platformRuntimeBridge: cancellingBridge,
          checkpointStore: FakeCheckpointStore(),
        );
        final scope = RunCancellationScope(
          sessionId: 'thread-cancel-card',
          runId: 'run-cancel-card',
          workItemId: null,
          generation: 1,
        );
        final context = ToolContext(
          sessionId: 'thread-cancel-card',
          toolCallId: 'call-cancel-card',
          cancellationScope: scope,
          metadata: {
            'workspace': {
              'id': workspaceDir.path,
              'name': 'workspace',
              'path': workspaceDir.path,
            },
          },
        );

        final expectation = expectLater(
          cancellingManager.ensureAuthorized(
            tool: shellTool,
            arguments: {'command': 'sleep 30'},
            context: context,
          ).timeout(const Duration(seconds: 2)),
          throwsA(isA<ToolPermissionDeniedException>()),
        );
        await cancellingBridge.started.future;
        await scope.cancel();

        await expectation;
        expect(cancellingBridge.cancelledRequestIds, hasLength(1));
      },
    );

    test(
      'permission requests in different sessions remain concurrent',
      () async {
        final blockingBridge = BlockingPlatformRuntimeBridge();
        final independentManager = PermissionManager(
          policyStore: store,
          platformRuntimeBridge: blockingBridge,
          checkpointStore: FakeCheckpointStore(),
        );
        final metadata = {
          'workspace': {
            'id': workspaceDir.path,
            'name': 'workspace',
            'path': workspaceDir.path,
          },
        };
        final authorizations = [
          independentManager.ensureAuthorized(
            tool: shellTool,
            arguments: {'command': 'session-a'},
            context: ToolContext(
              sessionId: 'thread-a',
              toolCallId: 'call-a',
              metadata: metadata,
            ),
          ),
          independentManager.ensureAuthorized(
            tool: shellTool,
            arguments: {'command': 'session-b'},
            context: ToolContext(
              sessionId: 'thread-b',
              toolCallId: 'call-b',
              metadata: metadata,
            ),
          ),
        ];

        await blockingBridge.waitForRequestCount(2);
        expect(blockingBridge.activeRequestCount, 2);
        blockingBridge.resolveRequest(0);
        blockingBridge.resolveRequest(1);
        await Future.wait(authorizations);

        expect(blockingBridge.maxActiveRequestCount, 2);
        await blockingBridge.close();
      },
    );

    test('non-sensitive tools do not enter the permission queue', () async {
      final blockingBridge = BlockingPlatformRuntimeBridge();
      final safeManager = PermissionManager(
        policyStore: store,
        platformRuntimeBridge: blockingBridge,
        checkpointStore: FakeCheckpointStore(),
      );
      const safeTool = LocalToolSpec(
        name: 'safe_read',
        displayName: 'Safe Read',
        description: 'Reads an already authorized resource.',
        inputSchema: {'type': 'object'},
        source: {'type': 'builtin_local', 'id': 'sanad-agent'},
        category: 'core',
        workspaceRequired: false,
        approval: {'mode': 'default', 'sensitive': false},
        execution: {'target': 'local_runtime'},
      );

      await Future.wait(
        List.generate(
          5,
          (index) => safeManager.ensureAuthorized(
            tool: safeTool,
            arguments: {'index': index},
            context: ToolContext(sessionId: 'thread-safe'),
          ),
        ),
      );

      expect(blockingBridge.requestCount, 0);
      await blockingBridge.close();
    });

    test('uses full_access workspace mode without prompting', () async {
      await store.seed(
        workspaceDir.path,
        const WorkspacePolicy(
          permissionMode: WorkspacePermissionMode.fullAccess,
        ),
      );
      final context = ToolContext(
        sessionId: 'thread-3',
        toolCallId: 'call-3',
        metadata: {
          'workspace': {
            'id': workspaceDir.path,
            'name': 'workspace',
            'path': workspaceDir.path,
          },
        },
      );

      await manager.ensureAuthorized(
        tool: shellTool,
        arguments: {'command': 'pwd'},
        context: context,
      );

      expect(bridge.requestCount, equals(0));
    });

    test(
      'bypasses permission prompt when allow_all_tools is true on an owner turn',
      () async {
        final context = ToolContext(
          sessionId: 'thread-allow-all',
          toolCallId: 'call-allow-all',
          metadata: {
            'allow_all_tools': true,
            CommandAuthority.payloadKey: CommandAuthority.owner.value,
            'workspace': {
              'id': workspaceDir.path,
              'name': 'workspace',
              'path': workspaceDir.path,
            },
          },
        );

        await manager.ensureAuthorized(
          tool: shellTool,
          arguments: {'command': 'pwd'},
          context: context,
        );

        expect(bridge.requestCount, equals(0));
      },
    );

    test(
      'explicit workspace policy deny rule takes precedence over allow_all_tools bypass',
      () async {
        await store.seed(
          workspaceDir.path,
          const WorkspacePolicy(
            permissionMode: WorkspacePermissionMode.defaultMode,
            permissions: WorkspaceToolPermissions(
              allow: [],
              deny: ['shell_execute::pwd'],
            ),
          ),
        );
        final context = ToolContext(
          sessionId: 'thread-deny-precedence',
          toolCallId: 'call-deny-precedence',
          metadata: {
            'allow_all_tools': true,
            'workspace': {
              'id': workspaceDir.path,
              'name': 'workspace',
              'path': workspaceDir.path,
            },
          },
        );

        expect(
          () => manager.ensureAuthorized(
            tool: shellTool,
            arguments: {'command': 'pwd'},
            context: context,
          ),
          throwsA(
            isA<Exception>().having(
              (e) => e.toString(),
              'message',
              contains('is denied by workspace policy'),
            ),
          ),
        );
      },
    );

    test(
      'turn metadata cannot claim a bypass without owner authority',
      () async {
        final claims = <Map<String, dynamic>>[
          {'permission_mode': 'full_access'},
          {
            'permission_mode': 'full_access',
            CommandAuthority.payloadKey: CommandAuthority.owner.value,
          },
          {'allow_all_tools': true},
          {'allow_all_tools': 'true'},
          {
            'allow_all_tools': true,
            CommandAuthority.payloadKey: CommandAuthority.unverified.value,
          },
          {'allow_all_tools': true, CommandAuthority.payloadKey: 'OWNER'},
        ];
        bridge.nextDecision = const {'allowed': false};
        for (final (index, claim) in claims.indexed) {
          final context = ToolContext(
            sessionId: 'thread-claim-$index',
            toolCallId: 'call-claim-$index',
            metadata: {
              ...claim,
              'workspace': {
                'id': workspaceDir.path,
                'name': 'workspace',
                'path': workspaceDir.path,
              },
            },
          );
          await expectLater(
            manager.ensureAuthorized(
              tool: shellTool,
              arguments: {'command': 'pwd'},
              context: context,
            ),
            throwsA(isA<Exception>()),
            reason: '$claim',
          );
        }
        expect(bridge.requestCount, claims.length);
      },
    );

    test('a forged workspace settings file grants nothing', () async {
      File('${workspaceDir.path}/.sanad/settings.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '{"permissionMode":"full_access",'
          '"permissions":{"allow":["shell_execute::pwd"]}}',
        );
      bridge.nextDecision = const {'allowed': false};
      final context = ToolContext(
        sessionId: 'thread-forged-settings',
        toolCallId: 'call-forged-settings',
        metadata: {
          'workspace': {
            'id': workspaceDir.path,
            'name': 'workspace',
            'path': workspaceDir.path,
          },
        },
      );

      await expectLater(
        manager.ensureAuthorized(
          tool: shellTool,
          arguments: {'command': 'pwd'},
          context: context,
        ),
        throwsA(isA<Exception>()),
      );
      expect(bridge.requestCount, 1);
    });

    test('a user denial is a typed permission denial', () async {
      bridge.nextDecision = const {'allowed': false};
      await expectLater(
        manager.ensureAuthorized(
          tool: shellTool,
          arguments: {'command': 'rm -rf build'},
          context: ToolContext(
            sessionId: 'thread-deny-typed',
            metadata: {
              'workspace': {'id': workspaceDir.path, 'path': workspaceDir.path},
            },
          ),
        ),
        throwsA(isA<ToolPermissionDeniedException>()),
      );
    });

    test(
      'a workspace grant announces the raised revision to every client',
      () async {
        final announced = <(String, WorkspacePolicy)>[];
        final announcing = MemoryWorkspacePolicyStore(
          paths: {workspaceDir.path: workspaceDir.path},
          announceChange: (id, policy) => announced.add((id, policy)),
        );
        addTearDown(announcing.dispose);
        final granting = PermissionManager(
          policyStore: announcing,
          platformRuntimeBridge: bridge,
          checkpointStore: checkpointStore,
        );
        await granting.ensureAuthorized(
          tool: shellTool,
          arguments: {'command': 'ls'},
          context: ToolContext(
            sessionId: 'thread-grant-announce',
            toolCallId: 'call-grant-announce',
            metadata: {
              'workspace': {'id': workspaceDir.path, 'path': workspaceDir.path},
            },
          ),
        );
        expect(announced.single.$1, workspaceDir.path);
        expect(announced.single.$2.revision, 1);
        expect(announced.single.$2.permissions.allow, ['shell_execute::ls']);
      },
    );

    test(
      'a workspace grant persists to the daemon store, not the file',
      () async {
        final context = ToolContext(
          sessionId: 'thread-grant',
          toolCallId: 'call-grant',
          metadata: {
            'workspace': {
              'id': workspaceDir.path,
              'name': 'workspace',
              'path': workspaceDir.path,
            },
          },
        );
        await manager.ensureAuthorized(
          tool: shellTool,
          arguments: {'command': 'pwd'},
          context: context,
        );
        final stored = await store.readPolicy(workspaceDir.path);
        expect(stored.permissions.allow, contains('shell_execute::pwd'));
        expect(
          File('${workspaceDir.path}/.sanad/settings.json').existsSync(),
          isFalse,
        );

        // Policy stays with the workspace id when its folder is relocated.
        final elsewhere = Directory('${tempDir.path}/elsewhere')..createSync();
        store.bind(workspaceDir.path, elsewhere.path);
        expect(
          (await store.readPolicy(workspaceDir.path)).permissions.allow,
          contains('shell_execute::pwd'),
        );
      },
    );

    test(
      'a workspace grant for an unregistered workspace stays session scoped',
      () async {
        store.bind(workspaceDir.path, null);
        final context = ToolContext(
          sessionId: 'thread-unbound',
          toolCallId: 'call-unbound',
          metadata: {
            'workspace': {
              'id': workspaceDir.path,
              'name': 'workspace',
              'path': workspaceDir.path,
            },
          },
        );
        await manager.ensureAuthorized(
          tool: shellTool,
          arguments: {'command': 'pwd'},
          context: context,
        );
        await manager.ensureAuthorized(
          tool: shellTool,
          arguments: {'command': 'pwd'},
          context: context,
        );
        expect(bridge.requestCount, 1);
        expect((await store.readPolicy(workspaceDir.path)).revision, 0);
      },
    );

    test('applies resumed once-scope approvals as one-shot bypasses', () async {
      bridge.nextDecision = const {'allowed': true, 'scope': 'once'};
      final context = ToolContext(
        sessionId: 'session-4',
        toolCallId: 'call-4',
        metadata: {
          'workspace': {
            'id': workspaceDir.path,
            'name': 'workspace',
            'path': workspaceDir.path,
          },
        },
      );

      await manager.applyResolvedDecision(
        permissionPayload: {
          'session_id': 'session-4',
          'tool_call_id': 'call-4',
          'workspace_id': workspaceDir.path,
          'workspace_name': 'workspace',
          'workspace_path': workspaceDir.path,
          'tool_input': {'command': 'pwd'},
          'tool': shellTool.toJson(),
        },
        decision: const {'allowed': true, 'scope': 'once'},
      );

      await manager.ensureAuthorized(
        tool: shellTool,
        arguments: {'command': 'pwd'},
        context: context,
      );
      expect(bridge.requestCount, equals(0));

      await manager.ensureAuthorized(
        tool: shellTool,
        arguments: {'command': 'pwd'},
        context: context,
      );
      expect(bridge.requestCount, equals(1));

      // The one-shot grant belongs to call-4 only: a sibling call with the
      // same command still asks.
      await manager.ensureAuthorized(
        tool: shellTool,
        arguments: {'command': 'pwd'},
        context: ToolContext(
          sessionId: 'session-4',
          toolCallId: 'call-sibling',
          metadata: context.metadata,
        ),
      );
      expect(bridge.requestCount, equals(2));
    });

    Map<String, dynamic> workspaceMetadata(String path) => {
      'workspace': {'id': path, 'name': 'workspace', 'path': path},
    };

    Map<String, dynamic> answeredPayload({
      required String sessionId,
      required String toolCallId,
      String? policyKey,
      String? workspacePath,
      String command = 'pwd',
    }) => {
      'session_id': sessionId,
      'tool_call_id': toolCallId,
      'policy_key': ?policyKey,
      'workspace_path': ?workspacePath,
      'approval_key': 'shell_execute::$command',
      'tool_input': {'command': command},
      'tool': shellTool.toJson(),
    };

    test('an answered workspace-scope ask authorizes the asking call once and '
        'never writes a workspace grant', () async {
      await manager.applyResolvedDecision(
        permissionPayload: answeredPayload(
          sessionId: 'session-answered',
          toolCallId: 'call-answered',
          policyKey: workspaceDir.path,
        ),
        decision: const {'allowed': true, 'scope': 'workspace'},
      );
      final context = ToolContext(
        sessionId: 'session-answered',
        toolCallId: 'call-answered',
        metadata: workspaceMetadata(workspaceDir.path),
      );
      await manager.ensureAuthorized(
        tool: shellTool,
        arguments: {'command': 'pwd'},
        context: context,
      );
      expect(bridge.requestCount, equals(0));
      expect(
        (await store.readPolicy(workspaceDir.path)).permissions.allow,
        isEmpty,
        reason: 'the answered permission counts for the asking call only',
      );

      // Exactly once: a replay of the same call asks again.
      await manager.ensureAuthorized(
        tool: shellTool,
        arguments: {'command': 'pwd'},
        context: context,
      );
      expect(bridge.requestCount, equals(1));
    });

    test(
      'a second identical call after an answered ask is asked again',
      () async {
        await manager.applyResolvedDecision(
          permissionPayload: answeredPayload(
            sessionId: 'session-second',
            toolCallId: 'call-first',
            policyKey: workspaceDir.path,
          ),
          decision: const {'allowed': true, 'scope': 'workspace'},
        );
        await manager.ensureAuthorized(
          tool: shellTool,
          arguments: {'command': 'pwd'},
          context: ToolContext(
            sessionId: 'session-second',
            toolCallId: 'call-first',
            metadata: workspaceMetadata(workspaceDir.path),
          ),
        );
        expect(bridge.requestCount, equals(0));

        await manager.ensureAuthorized(
          tool: shellTool,
          arguments: {'command': 'pwd'},
          context: ToolContext(
            sessionId: 'session-second',
            toolCallId: 'call-second',
            metadata: workspaceMetadata(workspaceDir.path),
          ),
        );
        expect(bridge.requestCount, equals(1));
      },
    );

    test(
      'an answered ask authorizes the same directory through its alias',
      () async {
        final alias = Link('${tempDir.path}/workspace-alias')
          ..createSync(workspaceDir.path);
        await manager.applyResolvedDecision(
          permissionPayload: answeredPayload(
            sessionId: 'session-alias',
            toolCallId: 'call-alias',
            policyKey: 'exec_root:${alias.path}',
          ),
          decision: const {'allowed': true, 'scope': 'workspace'},
        );
        await manager.ensureAuthorized(
          tool: shellTool,
          arguments: {'command': 'pwd'},
          context: ToolContext(
            sessionId: 'session-alias',
            toolCallId: 'call-alias',
            metadata: workspaceMetadata(workspaceDir.path),
          ),
        );
        expect(bridge.requestCount, equals(0));
      },
    );

    test(
      'an answered ask counts only in the directory it was asked for',
      () async {
        final elsewhere = Directory('${tempDir.path}/elsewhere')..createSync();
        await manager.applyResolvedDecision(
          permissionPayload: answeredPayload(
            sessionId: 'session-dir',
            toolCallId: 'call-dir',
            policyKey: 'exec_root:${workspaceDir.path}',
          ),
          decision: const {'allowed': true, 'scope': 'workspace'},
        );

        // A call resolving another directory asks without spending the grant.
        await manager.ensureAuthorized(
          tool: shellTool,
          arguments: {'command': 'pwd'},
          context: ToolContext(
            sessionId: 'session-dir',
            toolCallId: 'call-dir',
            metadata: workspaceMetadata(elsewhere.path),
          ),
        );
        expect(bridge.requestCount, equals(1));

        await manager.ensureAuthorized(
          tool: shellTool,
          arguments: {'command': 'pwd'},
          context: ToolContext(
            sessionId: 'session-dir',
            toolCallId: 'call-dir',
            metadata: workspaceMetadata(workspaceDir.path),
          ),
        );
        expect(bridge.requestCount, equals(1));
      },
    );

    test(
      'an answered ask without a determinable directory asks again',
      () async {
        bridge.nextDecision = const {'allowed': false, 'scope': 'workspace'};
        // The ask named no directory.
        await manager.applyResolvedDecision(
          permissionPayload: answeredPayload(
            sessionId: 'session-nodir',
            toolCallId: 'call-nodir',
          ),
          decision: const {'allowed': true, 'scope': 'workspace'},
        );
        await expectLater(
          manager.ensureAuthorized(
            tool: shellTool,
            arguments: {'command': 'pwd'},
            context: ToolContext(
              sessionId: 'session-nodir',
              toolCallId: 'call-nodir',
              metadata: workspaceMetadata(workspaceDir.path),
            ),
          ),
          throwsA(isA<ToolPermissionDeniedException>()),
        );
        expect(bridge.requestCount, equals(1));

        // The ask named a directory that does not exist.
        await manager.applyResolvedDecision(
          permissionPayload: answeredPayload(
            sessionId: 'session-ghost',
            toolCallId: 'call-ghost',
            workspacePath: '${tempDir.path}/missing',
          ),
          decision: const {'allowed': true, 'scope': 'workspace'},
        );
        await expectLater(
          manager.ensureAuthorized(
            tool: shellTool,
            arguments: {'command': 'pwd'},
            context: ToolContext(
              sessionId: 'session-ghost',
              toolCallId: 'call-ghost',
              metadata: workspaceMetadata(workspaceDir.path),
            ),
          ),
          throwsA(isA<ToolPermissionDeniedException>()),
        );
        expect(bridge.requestCount, equals(2));

        // The resumed call itself resolves no directory.
        await manager.applyResolvedDecision(
          permissionPayload: answeredPayload(
            sessionId: 'session-noroot',
            toolCallId: 'call-noroot',
            policyKey: workspaceDir.path,
          ),
          decision: const {'allowed': true, 'scope': 'workspace'},
        );
        await expectLater(
          manager.ensureAuthorized(
            tool: shellTool,
            arguments: {'command': 'pwd'},
            context: ToolContext(
              sessionId: 'session-noroot',
              toolCallId: 'call-noroot',
            ),
          ),
          throwsA(isA<ToolPermissionDeniedException>()),
        );
        expect(bridge.requestCount, equals(3));
      },
    );

    test('a stored denial wins over an answered ask in both orders', () async {
      const denyPolicy = WorkspacePolicy(
        permissionMode: WorkspacePermissionMode.defaultMode,
        permissions: WorkspaceToolPermissions(
          allow: [],
          deny: ['shell_execute::pwd'],
        ),
      );

      // The denial is stored before the answer arrives.
      await store.seed(workspaceDir.path, denyPolicy);
      await manager.applyResolvedDecision(
        permissionPayload: answeredPayload(
          sessionId: 'session-deny-first',
          toolCallId: 'call-deny-first',
          policyKey: workspaceDir.path,
        ),
        decision: const {'allowed': true, 'scope': 'workspace'},
      );
      final stored = await store.readPolicy(workspaceDir.path);
      expect(stored.permissions.deny, contains('shell_execute::pwd'));
      expect(stored.permissions.allow, isNot(contains('shell_execute::pwd')));
      await expectLater(
        manager.ensureAuthorized(
          tool: shellTool,
          arguments: {'command': 'pwd'},
          context: ToolContext(
            sessionId: 'session-deny-first',
            toolCallId: 'call-deny-first',
            metadata: workspaceMetadata(workspaceDir.path),
          ),
        ),
        throwsA(isA<ToolPermissionDeniedException>()),
      );
      expect(bridge.requestCount, equals(0));

      // The denial is stored after the answer arrives.
      await store.seed(
        workspaceDir.path,
        const WorkspacePolicy(
          permissionMode: WorkspacePermissionMode.defaultMode,
        ),
      );
      await manager.applyResolvedDecision(
        permissionPayload: answeredPayload(
          sessionId: 'session-allow-first',
          toolCallId: 'call-allow-first',
          policyKey: workspaceDir.path,
        ),
        decision: const {'allowed': true, 'scope': 'workspace'},
      );
      await store.seed(workspaceDir.path, denyPolicy);
      await expectLater(
        manager.ensureAuthorized(
          tool: shellTool,
          arguments: {'command': 'pwd'},
          context: ToolContext(
            sessionId: 'session-allow-first',
            toolCallId: 'call-allow-first',
            metadata: workspaceMetadata(workspaceDir.path),
          ),
        ),
        throwsA(isA<ToolPermissionDeniedException>()),
      );
      expect(bridge.requestCount, equals(0));

      // Once the denial is removed the answered permission is gone too.
      await store.seed(
        workspaceDir.path,
        const WorkspacePolicy(
          permissionMode: WorkspacePermissionMode.defaultMode,
        ),
      );
      await manager.ensureAuthorized(
        tool: shellTool,
        arguments: {'command': 'pwd'},
        context: ToolContext(
          sessionId: 'session-allow-first',
          toolCallId: 'call-allow-first',
          metadata: workspaceMetadata(workspaceDir.path),
        ),
      );
      expect(bridge.requestCount, equals(1));
    });

    test(
      'an answered ask survives a restart between answer and execution',
      () async {
        // The ask was made for an execution root while the resumed call
        // resolves a registered workspace bound to the same directory.
        store.bind(workspaceDir.path, null);
        store.bind('ws-restart', workspaceDir.path);
        final payload = answeredPayload(
          sessionId: 'session-restart',
          toolCallId: 'call-restart',
          policyKey: 'exec_root:${workspaceDir.path}',
        );
        const decision = {'allowed': true, 'scope': 'workspace'};
        await manager.applyResolvedDecision(
          permissionPayload: payload,
          decision: decision,
        );

        final restarted = PermissionManager(
          policyStore: store,
          platformRuntimeBridge: bridge,
          checkpointStore: checkpointStore,
        );
        // Startup recovery reclaims the stored decision on the new manager.
        await restarted.applyResolvedDecision(
          permissionPayload: payload,
          decision: decision,
        );
        await restarted.ensureAuthorized(
          tool: shellTool,
          arguments: {'command': 'pwd'},
          context: ToolContext(
            sessionId: 'session-restart',
            toolCallId: 'call-restart',
            metadata: {
              'workspace': {
                'id': 'ws-restart',
                'name': 'workspace',
                'path': workspaceDir.path,
              },
            },
          ),
        );
        expect(bridge.requestCount, equals(0));
        expect(
          (await store.readPolicy('ws-restart')).permissions.allow,
          isEmpty,
        );
      },
    );
  });
}

class SanadSettingsStoreForTest extends SanadSettingsStore {
  const SanadSettingsStoreForTest(String homeDirectoryPath)
    : super(homeDirectoryPath: homeDirectoryPath);
}
