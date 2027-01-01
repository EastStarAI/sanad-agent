import 'dart:convert';
import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/capabilities/permissions/workspace_policy.dart';
import 'package:sanad_agent/capabilities/tools/system/host_capability_discovery_tool.dart';
import 'dart:io';

import 'package:get_it/get_it.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:test/test.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/capabilities/runtime/runtime_context_builder.dart';
import 'package:sanad_agent/capabilities/skills/skill_registry.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/core/provider_runtime/route_capability_resolver.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_checkpoint_store.dart';
import '../support/memory_workspace_policy_store.dart';
import '../support/isolated_sanad_test_home.dart';
import '../support/io_file_operation_counter.dart';

class FakeMcpRuntimeManager extends McpRuntimeManager {
  FakeMcpRuntimeManager()
    : super();

  String? lastToolName;
  Map<String, dynamic>? lastArguments;

  @override
  Future<List<LocalToolSpec>> listToolSpecs({String? workspacePath}) async {
    return const [
      LocalToolSpec(
        name: 'mcp__filesystem__read_file',
        displayName: 'read_file',
        description: 'Read a file through MCP.',
        inputSchema: {
          'type': 'object',
          'properties': {
            'path': {'type': 'string'},
          },
          'required': ['path'],
        },
        source: {
          'type': 'mcp_server',
          'id': 'filesystem',
          'original_name': 'read_file',
        },
        category: 'mcp',
        workspaceRequired: false,
        approval: {'mode': 'default', 'sensitive': true},
        execution: {'target': 'local_runtime', 'timeout_ms': 60000},
        serverName: 'filesystem',
      ),
    ];
  }

  ToolContext? lastContext;

  @override
  Future<String> executeTool(
    String namespacedToolName,
    Map<String, dynamic> arguments, {
    String? workspacePath,
    ToolContext? context,
  }) async {
    lastToolName = namespacedToolName;
    lastArguments = arguments;
    lastContext = context;
    return jsonEncode({
      'tool': namespacedToolName,
      'workspace_path': workspacePath,
      'arguments': arguments,
    });
  }
}

class FakePlatformRuntimeBridge extends PlatformRuntimeBridge {
  Map<String, dynamic>? lastPermissionPayload;
  Map<String, dynamic>? lastExecutionPayload;
  Map<String, dynamic> nextDecision = const {
    'allowed': true,
    'scope': 'session',
  };
  int permissionRequestCount = 0;

  @override
  Future<Map<String, dynamic>> requestToolPermission({
    required String sessionId,
    required Map<String, dynamic> payload,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    permissionRequestCount++;
    lastPermissionPayload = payload;
    return nextDecision;
  }

  @override
  Future<String> executePlatformTool({
    required String sessionId,
    required Map<String, dynamic> payload,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    lastExecutionPayload = payload;
    return jsonEncode({
      'tool_name': payload['tool_name'],
      'session_id': sessionId,
      'tool_input': payload['tool_input'],
    });
  }
}

class NoopCheckpointStore extends SuspendedCheckpointStore {
  SuspendedCheckpoint? lastSaved;

  @override
  Future<void> save(SuspendedCheckpoint checkpoint) async {
    lastSaved = checkpoint;
  }

  @override
  Future<SuspendedCheckpoint?> getByRequestId(String requestId) async {
    return null;
  }

  @override
  Future<void> updateStatus({
    required String requestId,
    required String status,
  }) async {}

  @override
  Future<void> deleteByRequestId(String requestId) async {}
}

class _FakeSessionManager implements SessionManager {
  final Map<String, Map<String, dynamic>> sessionMetas = {};

  @override
  Map<String, dynamic>? getSessionMetadata(String sessionId) =>
      sessionMetas[sessionId];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  useIsolatedSanadTestHome();
  group('LocalRuntimeCatalog', () {
    late Directory tempDir;
    late Directory workspaceDir;
    late LocalWorkspaceRuntimeService workspaceRuntimeService;
    late ToolsRegistry registry;
    late FakeMcpRuntimeManager fakeMcpManager;
    late FakePlatformRuntimeBridge fakePlatformBridge;
    late MemoryWorkspacePolicyStore policyStore;
    late NoopCheckpointStore checkpointStore;
    late List<String> admittedAttachmentPaths;
    late LocalRuntimeCatalog catalog;
    late _FakeSessionManager fakeSessionManager;

    setUp(() async {
      fakeSessionManager = _FakeSessionManager();
      if (GetIt.instance.isRegistered<SessionManager>()) {
        GetIt.instance.unregister<SessionManager>();
      }
      GetIt.instance.registerSingleton<SessionManager>(fakeSessionManager);
      final rawTemp = await Directory.systemTemp.createTemp(
        'runtime-catalog-test',
      );
      tempDir = Directory(rawTemp.resolveSymbolicLinksSync());
      workspaceDir = Directory('${tempDir.path}/workspace')
        ..createSync(recursive: true);
      Directory(
        '${workspaceDir.path}/.sanad/skills/review',
      ).createSync(recursive: true);
      File(
        '${workspaceDir.path}/AGENTS.md',
      ).writeAsStringSync('Workspace instructions from AGENTS.');
      File(
        '${workspaceDir.path}/.sanad/skills/review/SKILL.md',
      ).writeAsStringSync('''---
name: review
description: Review the current workspace carefully.
---
Use the review skill.''');
      workspaceRuntimeService = LocalWorkspaceRuntimeService(
        sanadHomePath: tempDir.path,
        currentWorkingDirectory: workspaceDir.path,
      );
      registry = ToolsRegistry();
      fakeMcpManager = FakeMcpRuntimeManager();
      fakePlatformBridge = FakePlatformRuntimeBridge();
      policyStore = MemoryWorkspacePolicyStore();
      checkpointStore = NoopCheckpointStore();
      admittedAttachmentPaths = [];
      catalog = LocalRuntimeCatalog(
        workspaceRuntimeService: workspaceRuntimeService,
        mcpRuntimeManager: fakeMcpManager,
        permissionManager: PermissionManager(
          policyStore: policyStore,
          platformRuntimeBridge: fakePlatformBridge,
          checkpointStore: checkpointStore,
        ),
        platformRuntimeBridge: fakePlatformBridge,
        admittedAttachmentPathsResolver: (sessionId) async =>
            admittedAttachmentPaths,
        workspacePolicyStore: policyStore,
      );
    });

    group('project env files', () {
      const secret = 'sk-test-project-value-000000000000';

      Future<ToolsRegistry> registryWithEnv() async {
        File('${workspaceDir.path}/.env').writeAsStringSync(
          '# local settings\nAPI_TOKEN=$secret\nexport DB_URL="postgres://u:$secret@db"\n'
          'MULTI="line one\n$secret"\n',
        );
        File('${workspaceDir.path}/.env.example').writeAsStringSync(
          'API_TOKEN=replace-me\n',
        );
        final tools = await catalog.buildTools(
          registry: registry,
          request: AgentTurnRequest(
            sessionId: 'thread-env',
            message: 'read env',
            workspaceId: workspaceDir.path,
          ),
        );
        registry.registerTools(tools);
        return registry;
      }

      test('file_read keeps names and comments but never values', () async {
        final tools = await registryWithEnv();
        final read = await tools.getTool('file_read')!.execute({
          'path': '.env',
        });
        expect(read, isNot(contains(secret)));
        expect(read, contains('API_TOKEN=<redacted>'));
        expect(read, contains('export DB_URL=<redacted>'));
        expect(read, contains('# local settings'));

        final template = await tools.getTool('file_read')!.execute({
          'path': '.env.example',
        });
        expect(template, contains('replace-me'));
      });

      test('search_grep cannot find or reveal a value', () async {
        final tools = await registryWithEnv();
        final byValue = await tools.getTool('search_grep')!.execute({
          'pattern': secret,
        });
        expect(byValue, isNot(contains(secret)));
        expect(byValue, isNot(contains('.env:')));
        final byName = await tools.getTool('search_grep')!.execute({
          'pattern': 'API_TOKEN',
        });
        expect(byName, contains('API_TOKEN=<redacted>'));
        expect(byName, isNot(contains(secret)));
      });
    });

    group('secret tools presence', () {
      Future<Set<String>> names(String authority) async => (await catalog
              .buildTools(
                registry: ToolsRegistry(),
                request: AgentTurnRequest(
                  sessionId: 'thread-secrets',
                  message: 'connect',
                  metadata: {CommandAuthority.payloadKey: authority},
                ),
              ))
          .map((tool) => tool.schema.name)
          .toSet();

      const secretTools = {'system_secrets'};

      test('are offered on an owner turn', () async {
        expect(await names('owner'), containsAll(secretTools));
      });

      test('are absent on an unverified turn', () async {
        final present = await names('unverified');
        expect(present.intersection(secretTools), isEmpty);
        expect(present, contains('system_ask_user'));
      });
    });

    group('host capability discovery presence', () {
      Future<Set<String>> toolNames(String authority) async {
        final tools = await catalog.buildTools(
          registry: ToolsRegistry(),
          request: AgentTurnRequest(
            sessionId: 'thread-discovery',
            message: 'which tools exist',
            workspaceId: workspaceDir.path,
            metadata: {CommandAuthority.payloadKey: authority},
          ),
        );
        return tools.map((tool) => tool.schema.name).toSet();
      }

      const discovery = HostCapabilityDiscoveryTool.toolName;

      test('is redundant beside a Direct host shell', () async {
        final names = await toolNames('owner');
        expect(names, contains('shell_execute'));
        expect(names, isNot(contains(discovery)));
      });

      test('appears for a local owner in Protected execution', () async {
        await policyStore.seed(
          workspaceDir.path,
          const WorkspacePolicy(executionMode: ExecutionMode.protected),
        );
        expect(await toolNames('owner'), contains(discovery));
      });

      test('is absent for an unverified caller even in Protected', () async {
        await policyStore.seed(
          workspaceDir.path,
          const WorkspacePolicy(executionMode: ExecutionMode.protected),
        );
        expect(await toolNames('unverified'), isNot(contains(discovery)));
        expect(await toolNames('OWNER'), isNot(contains(discovery)));
      });

      test('is absent when the owner disabled it, even with Full Access', () async {
        await policyStore.seed(
          workspaceDir.path,
          const WorkspacePolicy(
            executionMode: ExecutionMode.protected,
            permissionMode: WorkspacePermissionMode.fullAccess,
            hostDiscoveryPolicy: HostDiscoveryPolicy.disabled,
          ),
        );
        expect(await toolNames('owner'), isNot(contains(discovery)));
      });

      test('follows a policy change on the next turn of the same session', () async {
        await policyStore.seed(
          workspaceDir.path,
          const WorkspacePolicy(executionMode: ExecutionMode.protected),
        );
        expect(await toolNames('owner'), contains(discovery));
        await policyStore.seed(workspaceDir.path, const WorkspacePolicy());
        expect(await toolNames('owner'), isNot(contains(discovery)));
      });
    });

    tearDown(() async {
      if (GetIt.instance.isRegistered<SessionManager>()) {
        GetIt.instance.unregister<SessionManager>();
      }
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {}
    });

    test(
      'builds workspace, web, discovery, and MCP tools for a turn',
      () async {
        final tools = await catalog.buildTools(
          registry: registry,
          request: AgentTurnRequest(
            sessionId: 'thread-1',
            message: 'Inspect the workspace',
            workspaceId: workspaceDir.path,
          ),
        );
        registry.registerTools(tools);

        // The three discovery bridges occupy the reserved names, and the
        // connector tool is deferred out of the model-facing payload.
        expect(registry.getTool('tool_search'), isNotNull);
        expect(registry.getTool('tool_describe'), isNotNull);
        expect(registry.getTool('tool_call'), isNotNull);
        expect(
          registry.payloadSpecs.map((spec) => spec.name),
          isNot(contains('mcp__filesystem__read_file')),
        );
        expect(
          registry.deferredSpecs.map((spec) => spec.name),
          contains('mcp__filesystem__read_file'),
        );
        expect(registry.getSpec('file_read')?.workspaceRequired, isTrue);
        final viewImageSpec = registry.getSpec('view_image')!;
        expect(viewImageSpec.workspaceRequired, isTrue);
        expect(registry.getTool('view_image')!.restartReplaySafe, isTrue);
        expect(viewImageSpec.inputSchema, {
          'type': 'object',
          'properties': {
            'path': {'type': 'string'},
            'detail': {
              'type': 'string',
              'enum': ['low', 'auto', 'high', 'original'],
              'default': 'auto',
            },
          },
          'required': ['path'],
          'additionalProperties': false,
        });
        expect(registry.getSpec('web_search')?.category, equals('web'));
        final grepProperties =
            registry.getSpec('search_grep')!.inputSchema['properties']
                as Map<String, dynamic>;
        final readProperties =
            registry.getSpec('file_read')!.inputSchema['properties']
                as Map<String, dynamic>;
        final webProperties =
            registry.getSpec('web_search')!.inputSchema['properties']
                as Map<String, dynamic>;
        expect(grepProperties['head_limit']['maximum'], 100);
        expect(grepProperties['context']['maximum'], 20);
        expect(readProperties['limit']['maximum'], 2000);
        expect(webProperties['limit']['maximum'], 10);
        expect(
          registry.getSpec('mcp__filesystem__read_file')?.serverName,
          equals('filesystem'),
        );
      },
    );

    test('scopes view_image to workspace or admitted attachments', () async {
      final noScopeTools = await catalog.buildTools(
        registry: registry,
        request: const AgentTurnRequest(
          sessionId: 'thread-no-image-scope',
          message: 'No file scope',
        ),
      );
      registry.registerTools(noScopeTools);
      expect(registry.getTool('view_image'), isNull);

      final attachment = File(
        '${tempDir.path}/attachments/id1/payload.png',
      )..createSync(recursive: true)
        ..writeAsBytesSync(img.encodePng(img.Image(width: 3, height: 2)));
      admittedAttachmentPaths = [attachment.path];
      final attachmentRegistry = ToolsRegistry();
      final attachmentTools = await catalog.buildTools(
        registry: attachmentRegistry,
        request: AgentTurnRequest(
          sessionId: 'thread-attachment-image-scope',
          message: 'Inspect attachment',
        ),
      );
      attachmentRegistry.registerTools(attachmentTools);

      final tool = attachmentRegistry.getTool('view_image')!;
      final spec = attachmentRegistry.getSpec('view_image')!;
      expect(spec.workspaceRequired, isFalse);
      expect(spec.source['type'], 'builtin_attachment');
      expect(tool.restartReplaySafe, isTrue);
      final result = await tool.executeResult(
        {'path': attachment.path},
        context: ToolContext(
          sessionId: 'thread-attachment-image-scope',
          imageSupport: RouteImageSupport.supported,
        ),
      );
      expect(result.isError, isFalse);
      expect(result.blocks.length, 2);
      expect(fakePlatformBridge.permissionRequestCount, 0);
    });

    test(
      'admitted attachments read by link without asking; neighbours, other '
      'sessions and symlink escapes do not; no-project turns get read tools only',
      () async {
        final attachmentDir = Directory('${tempDir.path}/attachments/id1')
          ..createSync(recursive: true);
        final arabicName = String.fromCharCodes([
          0x645, 0x644, 0x641, 0x20, 0x639, 0x631, 0x628, 0x64a,
        ]);
        final attachment = File('${attachmentDir.path}/$arabicName.txt')
          ..writeAsStringSync('attachment hello');
        final neighbour = File('${attachmentDir.path}/neighbour.txt')
          ..writeAsStringSync('neighbour secret');
        final otherSession = File('${tempDir.path}/attachments/id2/payload.txt')
          ..createSync(recursive: true)
          ..writeAsStringSync('other session secret');
        final outside = File('${tempDir.path}/outside-secret.txt')
          ..writeAsStringSync('outside secret');
        Link('${attachmentDir.path}/escape.txt').createSync(outside.path);
        admittedAttachmentPaths = [attachment.path];
        final link = Uri.file(attachment.path).toString();

        Future<ToolsRegistry> build(
          String session, {
          bool workspace = true,
        }) async {
          final reg = ToolsRegistry();
          reg.registerTools(
            await catalog.buildTools(
              registry: reg,
              request: AgentTurnRequest(
                sessionId: session,
                message: 'Read the attachment',
                workspaceId: workspace ? workspaceDir.path : null,
              ),
            ),
          );
          return reg;
        }

        // Workspace turn: own attachment by link, no question.
        final wsReg = await build('thread-att-ws');
        expect(
          await wsReg.getTool('file_read')!.execute({'path': link}),
          contains('attachment hello'),
        );
        expect(
          await wsReg.getTool('search_grep')!.execute({
            'pattern': 'attachment hello',
            'path': link,
          }),
          contains('attachment hello'),
        );
        expect(
          await wsReg.getTool('search_glob')!.execute({
            'pattern': '**/*.txt',
            'path': link,
          }),
          contains(arabicName),
        );
        expect(fakePlatformBridge.permissionRequestCount, 0);

        // A neighbour and another session's file still ask (and may be refused).
        fakePlatformBridge.nextDecision = const {
          'allowed': false,
          'scope': 'once',
        };
        await expectLater(
          wsReg.getTool('file_read')!.execute({'path': neighbour.path}),
          throwsA(isA<Exception>()),
        );
        await expectLater(
          wsReg.getTool('file_read')!.execute({'path': otherSession.path}),
          throwsA(isA<Exception>()),
        );
        await expectLater(
          wsReg.getTool('file_read')!.execute({
            'path': '${attachmentDir.path}/escape.txt',
          }),
          throwsA(isA<Exception>()),
        );
        expect(fakePlatformBridge.permissionRequestCount, 3);
        fakePlatformBridge.nextDecision = const {
          'allowed': true,
          'scope': 'session',
        };

        // No project: read/search/view tools exist for admitted files only.
        final npReg = await build('thread-att-np', workspace: false);
        expect(npReg.getTool('file_read'), isNotNull);
        expect(npReg.getTool('search_glob'), isNotNull);
        expect(npReg.getTool('search_grep'), isNotNull);
        expect(npReg.getTool('view_image'), isNotNull);
        expect(npReg.getTool('file_write'), isNull);
        expect(npReg.getTool('file_edit'), isNull);
        expect(npReg.getTool('shell_execute'), isNull);

        final asksBefore = fakePlatformBridge.permissionRequestCount;
        expect(
          await npReg.getTool('file_read')!.execute({'path': link}),
          contains('attachment hello'),
        );
        expect(
          await npReg.getTool('search_grep')!.execute({
            'pattern': 'attachment hello',
            'path': link,
          }),
          contains('attachment hello'),
        );
        // Folder listing, neighbours, other sessions and symlink escapes
        // are refused without a question and without reading a byte.
        for (final args in [
          {'path': attachmentDir.path},
          {'path': neighbour.path},
          {'path': otherSession.path},
          {'path': '${attachmentDir.path}/escape.txt'},
          {'path': outside.path},
        ]) {
          await expectLater(
            npReg.getTool('file_read')!.execute(args),
            throwsA(anything),
            reason: '$args',
          );
        }
        await expectLater(
          npReg.getTool('search_grep')!.execute({'pattern': 'hello'}),
          throwsA(anything),
        );
        await expectLater(
          npReg.getTool('search_glob')!.execute({
            'pattern': '**/*.txt',
            'path': attachmentDir.path,
          }),
          throwsA(anything),
        );
        expect(fakePlatformBridge.permissionRequestCount, asksBefore);

        // The admitted payload itself replaced on disk: a link or a folder
        // at its own store path is not available, for read, search or image.
        attachment.deleteSync();
        Link(attachment.path).createSync(outside.path);
        await expectLater(
          npReg.getTool('file_read')!.execute({'path': link}),
          throwsA(predicate((Object e) => e.toString().contains('Attachment is not available'))),
        );
        final linkedImage = await npReg.getTool('view_image')!.executeResult(
          {'path': link},
          context: ToolContext(
            sessionId: 'thread-att-np',
            imageSupport: RouteImageSupport.supported,
          ),
        );
        expect(linkedImage.displayText, contains('Attachment is not available'));

        Link(attachment.path).deleteSync();
        Directory(attachment.path).createSync();
        File('${attachment.path}/inside.txt').writeAsStringSync('secret');
        await expectLater(
          npReg.getTool('file_read')!.execute({'path': link}),
          throwsA(predicate((Object e) => e.toString().contains('Attachment is not available'))),
        );
        await expectLater(
          npReg.getTool('search_grep')!.execute({
            'pattern': 'secret',
            'path': link,
          }),
          throwsA(predicate((Object e) => e.toString().contains('Attachment is not available'))),
        );
        expect(fakePlatformBridge.permissionRequestCount, asksBefore);

        final unavailable = throwsA(
          isA<FileSystemException>().having(
            (error) => error.message,
            'message',
            'Attachment is not available.',
          ),
        );
        Future<void> expectUnavailable(ToolsRegistry registry, String shape) async {
          final args = {'path': link};
          for (final tool in ['file_read', 'search_grep', 'search_glob']) {
            await expectLater(
              registry.getTool(tool)!.execute({
                ...args,
                if (tool != 'file_read') 'pattern': 'attachment',
              }),
              unavailable,
              reason: '$tool: $shape',
            );
          }
          final image = await registry.getTool('view_image')!.executeResult(
            args,
            context: ToolContext(
              sessionId: identical(registry, wsReg) ? 'thread-att-ws' : 'thread-att-np',
              imageSupport: RouteImageSupport.supported,
            ),
          );
          expect(image.isError, isTrue, reason: 'view_image: $shape');
          expect(image.displayText, 'Attachment is not available.');
          expect(fakePlatformBridge.permissionRequestCount, asksBefore);
        }

        Directory(attachment.path).deleteSync(recursive: true);
        await expectUnavailable(npReg, 'missing payload');
        await expectUnavailable(wsReg, 'missing payload in project turn');

        final movedDir = p.join(workspaceDir.path, 'moved-attachment');
        attachmentDir.renameSync(movedDir);
        File(p.join(movedDir, p.basename(attachment.path)))
            .writeAsStringSync('fixture attachment');
        Link(attachmentDir.path).createSync(movedDir);
        await expectUnavailable(npReg, 'linked attachment directory');
        await expectUnavailable(wsReg, 'linked directory into the workspace');
      },
    );

    test(
      'builds and executes platform-provided tools through the bridge',
      () async {
        final tools = await catalog.buildTools(
          registry: registry,
          request: AgentTurnRequest(
            sessionId: 'thread-platform',
            message: 'Use the system screenshot tool',
            workspaceId: workspaceDir.path,
            metadata: {
              'platform_tools': [
                {
                  'name': 'system_screenshot',
                  'display_name': 'Screenshot',
                  'description': 'Capture the current screen.',
                  'category': 'system',
                  'input_schema': {
                    'type': 'object',
                    'properties': {
                      'monitor_number': {'type': 'integer'},
                    },
                  },
                  'approval': {
                    'mode': 'default',
                    'sensitive': true,
                    'scope': 'session',
                    'permission_class': 'screen_capture',
                  },
                  'availability': {'status': 'available'},
                },
              ],
            },
          ),
        );
        registry.registerTools(tools);

        final result = await registry.getTool('system_screenshot')!.execute({
          'monitor_number': 1,
        });

        expect(
          fakePlatformBridge.lastPermissionPayload?['tool_name'],
          equals('system_screenshot'),
        );
        expect(
          fakePlatformBridge.lastExecutionPayload?['tool_name'],
          equals('system_screenshot'),
        );
        expect(result, contains('system_screenshot'));
      },
    );

    test('executes workspace and MCP-backed tools locally', () async {
      final tools = await catalog.buildTools(
        registry: registry,
        request: AgentTurnRequest(
          sessionId: 'thread-2',
          message: 'Write then read',
          workspaceId: workspaceDir.path,
        ),
      );
      registry.registerTools(tools);

      final writeResult = await registry.getTool('file_write')!.execute({
        'path': 'notes.txt',
        'content': 'hello from runtime',
      });
      expect(writeResult, contains('"type": "create"'));

      final readResult = await registry.getTool('file_read')!.execute({
        'path': 'notes.txt',
      });
      expect(readResult, contains('hello from runtime'));

      final mcpResult = await registry
          .getTool('mcp__filesystem__read_file')!
          .execute({'path': 'notes.txt'});
      expect(mcpResult, contains('mcp__filesystem__read_file'));
      expect(fakeMcpManager.lastArguments?['path'], equals('notes.txt'));
      expect(fakePlatformBridge.permissionRequestCount, equals(1));
      expect(
        fakePlatformBridge.lastPermissionPayload?['tool_name'],
        equals('mcp__filesystem__read_file'),
      );
      expect(fakePlatformBridge.lastPermissionPayload?['tool_input'], {
        'path': 'notes.txt',
      });
      expect(
        fakePlatformBridge.lastPermissionPayload?['tool'],
        containsPair('server_name', 'filesystem'),
      );
    });

    test(
      'resolves executionRoot for tools and MCP without a workspace',
      () async {
        final execRootDir = Directory('${tempDir.path}/independent-exec-root')
          ..createSync(recursive: true);

        final tools = await catalog.buildTools(
          registry: registry,
          request: AgentTurnRequest(
            sessionId: 'thread-exec-root',
            message: 'Write to independent worktree',
            metadata: {'execution_root': execRootDir.path},
          ),
        );
        registry.registerTools(tools);

        final writeResult = await registry.getTool('file_write')!.execute({
          'path': 'sub_task.txt',
          'content': 'written to independent exec root',
        });
        expect(writeResult, contains('"type": "create"'));

        expect(File('${execRootDir.path}/sub_task.txt').existsSync(), isTrue);
        expect(File('${workspaceDir.path}/sub_task.txt').existsSync(), isFalse);
      },
    );

    test('MCP denial prevents execution', () async {
      fakePlatformBridge.nextDecision = const {
        'allowed': false,
        'scope': 'once',
      };
      final tools = await catalog.buildTools(
        registry: registry,
        request: AgentTurnRequest(
          sessionId: 'thread-mcp-denied',
          message: 'Read through MCP',
          workspaceId: workspaceDir.path,
        ),
      );
      registry.registerTools(tools);

      await expectLater(
        registry.getTool('mcp__filesystem__read_file')!.execute({
          'path': 'notes.txt',
        }),
        throwsA(isA<Exception>()),
      );

      expect(fakePlatformBridge.permissionRequestCount, equals(1));
      expect(fakeMcpManager.lastToolName, isNull);
      expect(fakeMcpManager.lastArguments, isNull);
    });

    test(
      'MCP session approval suppresses repeated prompts for exact input',
      () async {
        fakePlatformBridge.nextDecision = const {
          'allowed': true,
          'scope': 'session',
        };
        final tools = await catalog.buildTools(
          registry: registry,
          request: AgentTurnRequest(
            sessionId: 'thread-mcp-session',
            message: 'Read through MCP twice',
            workspaceId: workspaceDir.path,
          ),
        );
        registry.registerTools(tools);
        final tool = registry.getTool('mcp__filesystem__read_file')!;

        await tool.execute({'path': 'notes.txt'});
        await tool.execute({'path': 'notes.txt'});

        expect(fakePlatformBridge.permissionRequestCount, equals(1));
        expect(fakeMcpManager.lastArguments?['path'], equals('notes.txt'));
      },
    );

    test('MCP workspace approval persists through workspace policy', () async {
      fakePlatformBridge.nextDecision = const {
        'allowed': true,
        'scope': 'workspace',
      };
      final request = AgentTurnRequest(
        sessionId: 'thread-mcp-workspace',
        message: 'Read through MCP',
        workspaceId: workspaceDir.path,
      );
      var tools = await catalog.buildTools(
        registry: registry,
        request: request,
      );
      registry.registerTools(tools);
      await registry.getTool('mcp__filesystem__read_file')!.execute({
        'path': 'notes.txt',
      });
      expect(fakePlatformBridge.permissionRequestCount, equals(1));

      final nextRegistry = ToolsRegistry();
      tools = await catalog.buildTools(
        registry: nextRegistry,
        request: AgentTurnRequest(
          sessionId: 'thread-mcp-workspace-next',
          message: 'Read through MCP from another session',
          workspaceId: workspaceDir.path,
        ),
      );
      nextRegistry.registerTools(tools);
      await nextRegistry.getTool('mcp__filesystem__read_file')!.execute({
        'path': 'notes.txt',
      });

      expect(fakePlatformBridge.permissionRequestCount, equals(1));
    });

    test(
      'asks before each external workspace file capability and exposes only path details',
      () async {
        final externalDir = Directory(p.join(tempDir.path, 'external'))
          ..createSync(recursive: true);
        final externalFile = File(p.join(externalDir.path, 'notes.txt'))
          ..writeAsStringSync('external hello');
        final externalImage = File('${externalDir.path}/image.png')
          ..writeAsBytesSync(img.encodePng(img.Image(width: 2, height: 2)));
        final tools = await catalog.buildTools(
          registry: registry,
          request: AgentTurnRequest(
            sessionId: 'thread-external',
            message: 'Inspect an external path',
            workspaceId: workspaceDir.path,
          ),
        );
        registry.registerTools(tools);

        final readResult = await registry.getTool('file_read')!.execute({
          'path': externalFile.path,
        });
        expect(
          jsonDecode(readResult)['file']['filePath'],
          equals(externalFile.path),
        );

        final imageResult = await registry.getTool('view_image')!.executeResult(
          {'path': externalImage.path},
          context: ToolContext(
            sessionId: 'thread-external',
            imageSupport: RouteImageSupport.supported,
          ),
        );
        expect(imageResult.isError, isFalse);
        expect(imageResult.blocks.length, 2);
        expect(
          fakePlatformBridge.lastPermissionPayload?['tool_name'],
          'view_image',
        );
        expect(
          fakePlatformBridge.lastPermissionPayload?['approval_key'],
          'external_workspace_path::view_image::${externalImage.resolveSymbolicLinksSync()}',
        );

        await registry.getTool('file_edit')!.execute({
          'path': externalFile.path,
          'old_string': 'hello',
          'new_string': 'updated',
        });
        expect(externalFile.readAsStringSync(), equals('external updated'));

        final globResult = await registry.getTool('search_glob')!.execute({
          'pattern': '**/*.txt',
          'path': externalDir.path,
        });
        expect(
          globResult.replaceAll(r'\', '/'),
          contains(externalFile.path.replaceAll(r'\', '/')),
        );

        final grepResult = await registry.getTool('search_grep')!.execute({
          'pattern': 'updated',
          'path': externalDir.path,
        });
        expect(
          grepResult.replaceAll(r'\', '/'),
          contains(externalFile.path.replaceAll(r'\', '/')),
        );

        final createdFile = p.join(externalDir.path, 'created.txt');
        await registry.getTool('file_write')!.execute({
          'path': createdFile,
          'content': 'private content',
        });

        expect(fakePlatformBridge.permissionRequestCount, equals(6));
        expect(fakePlatformBridge.lastPermissionPayload?['tool_input'], {
          'action': 'file_write',
          'path': File(createdFile).resolveSymbolicLinksSync(),
        });
        expect(
          fakePlatformBridge.lastPermissionPayload.toString(),
          isNot(contains('private content')),
        );
        expect(
          checkpointStore.lastSaved?.toolArguments['content'],
          equals('private content'),
        );
        expect(File(createdFile).readAsStringSync(), equals('private content'));
      },
    );

    test('builds workspace tools when workspaceId has exec_root: prefix', () async {
      final tools = await catalog.buildTools(
        registry: registry,
        request: AgentTurnRequest(
          sessionId: 'thread-exec-root',
          message: 'Work in execution root',
          workspaceId: 'exec_root:${workspaceDir.path}',
        ),
      );
      final names = tools.map((t) => t.schema.name).toList();
      expect(names, contains('shell_execute'));
      expect(names, contains('file_read'));
      expect(names, contains('file_edit'));
    });

    test('explicit workspaceId on request takes precedence over stale session execution_root', () async {
      final otherDir = Directory(p.join(tempDir.path, 'other-exec-root'))
        ..createSync(recursive: true);
      fakeSessionManager.sessionMetas['session-stale-root'] = {
        'execution_root': otherDir.path,
      };

      final tools = await catalog.buildTools(
        registry: registry,
        request: AgentTurnRequest(
          sessionId: 'session-stale-root',
          message: 'Work in explicit workspace',
          workspaceId: workspaceDir.path,
        ),
      );
      final names = tools.map((t) => t.schema.name).toList();
      expect(names, contains('shell_execute'));
      expect(names, contains('file_read'));
      expect(names, contains('file_edit'));
    });

    test('full_access executes an external path without prompting', () async {
      final externalFile = File(p.join(tempDir.path, 'full-access.txt'))
        ..writeAsStringSync('allowed');
      final externalImage = File('${tempDir.path}/full-access.png')
        ..writeAsBytesSync(img.encodePng(img.Image(width: 2, height: 1)));
      await policyStore.seed(
        workspaceDir.path,
        const WorkspacePolicy(
          permissionMode: WorkspacePermissionMode.fullAccess,
        ),
      );
      final tools = await catalog.buildTools(
        registry: registry,
        request: AgentTurnRequest(
          sessionId: 'thread-full-access',
          message: 'Read an external path',
          workspaceId: workspaceDir.path,
        ),
      );
      registry.registerTools(tools);

      final result = await registry.getTool('file_read')!.execute({
        'path': externalFile.path,
      });

      expect(result, contains('allowed'));
      final imageResult = await registry.getTool('view_image')!.executeResult(
        {'path': externalImage.path},
        context: ToolContext(
          sessionId: 'thread-full-access',
          imageSupport: RouteImageSupport.supported,
        ),
      );
      expect(imageResult.isError, isFalse);
      expect(fakePlatformBridge.permissionRequestCount, equals(0));
    });

    test('denial prevents an external write', () async {
      fakePlatformBridge.nextDecision = const {
        'allowed': false,
        'scope': 'once',
      };
      final externalPath = p.join(tempDir.path, 'denied.txt');
      final tools = await catalog.buildTools(
        registry: registry,
        request: AgentTurnRequest(
          sessionId: 'thread-denied',
          message: 'Write an external path',
          workspaceId: workspaceDir.path,
        ),
      );
      registry.registerTools(tools);

      await expectLater(
        registry.getTool('file_write')!.execute({
          'path': externalPath,
          'content': 'must not be written',
        }),
        throwsA(isA<Exception>()),
      );

      expect(File(externalPath).existsSync(), isFalse);

      final deniedImage = File('${tempDir.path}/denied.png')
        ..writeAsBytesSync(img.encodePng(img.Image(width: 1, height: 1)));
      final imageResult = await registry.getTool('view_image')!.executeResult(
        {'path': deniedImage.path},
        context: ToolContext(
          sessionId: 'thread-denied',
          imageSupport: RouteImageSupport.supported,
        ),
      );
      expect(imageResult.isError, isTrue);
      expect(imageResult.errorCode?.name, 'permissionDenied');
      expect(fakePlatformBridge.permissionRequestCount, equals(2));
    });

    test(
      'bridges the deferred connector set and keeps it out of the payload',
      () async {
        final tools = await catalog.buildTools(
          registry: registry,
          request: AgentTurnRequest(
            sessionId: 'thread-3',
            message: 'Search for tools',
            workspaceId: workspaceDir.path,
          ),
        );
        registry.registerTools(tools);

        // 1. The catalog contributes the three bridges under their reserved
        //    names, and the search description names what is deferred.
        for (final name in const ['tool_search', 'tool_describe', 'tool_call']) {
          expect(registry.getTool(name), isNotNull, reason: name);
        }
        expect(
          registry.getSpec('tool_search')!.description,
          contains('mcp__filesystem__read_file'),
        );

        // 2. The connector tool is absent from the model-facing payload but
        //    still discoverable and executable through the bridges.
        expect(
          registry.payloadSpecs.map((spec) => spec.name),
          isNot(contains('mcp__filesystem__read_file')),
        );
        final search = await registry.getTool('tool_search')!.execute({
          'query': 'read file',
        });
        expect(search, contains('mcp__filesystem__read_file'));
        final described = await registry.getTool('tool_describe')!.execute({
          'name': 'mcp__filesystem__read_file',
        });
        expect(described, contains('input_schema'));
        final called = await registry.getTool('tool_call')!.execute({
          'name': 'mcp__filesystem__read_file',
          'arguments': {'path': '/tmp/report.md'},
        });
        expect(fakeMcpManager.lastToolName, 'mcp__filesystem__read_file');
        expect(fakeMcpManager.lastArguments, {'path': '/tmp/report.md'});
        expect(fakeMcpManager.lastContext?.sessionId, 'thread-3');
        expect(fakeMcpManager.lastContext?.metadata['workspace'], isA<Map>());
        expect(called, contains('mcp__filesystem__read_file'));
        expect(fakePlatformBridge.permissionRequestCount, 1);

        // 3. A model that emits the deferred name itself is routed through the
        //    call bridge instead of failing lookup.
        final resolution = registry.resolveExecution(
          'mcp__filesystem__read_file',
          {'path': '/tmp/routed.md'},
        );
        expect(resolution?.isRouted, isTrue);
        expect(resolution?.routedName, 'mcp__filesystem__read_file');
        expect(resolution?.tool.schema.name, 'tool_call');
        expect(resolution?.arguments, {
          'name': 'mcp__filesystem__read_file',
          'arguments': {'path': '/tmp/routed.md'},
        });
      },
    );

    test(
      'propagates run cancellation identity to deferred MCP execution',
      () async {
        final tools = await catalog.buildTools(
          registry: registry,
          request: AgentTurnRequest(
            sessionId: 'thread-scope',
            message: 'Search for tools',
            workspaceId: workspaceDir.path,
          ),
        );
        registry.registerTools(tools);
        final scope = RunCancellationScope(
          sessionId: 'thread-scope',
          runId: 'run-scope',
          workItemId: 'work-scope',
          generation: 7,
        );
        await registry.getTool('mcp__filesystem__read_file')!.execute(
          {'path': 'notes.txt'},
          context: ToolContext(
            sessionId: 'thread-scope',
            toolCallId: 'call-scope',
            runId: 'run-scope',
            generation: 7,
            cancellationScope: scope,
          ),
        );
        final recorded = fakeMcpManager.lastContext;
        expect(recorded?.toolCallId, 'call-scope');
        expect(recorded?.runId, 'run-scope');
        expect(recorded?.generation, 7);
        expect(identical(recorded?.cancellationScope, scope), isTrue);
      },
    );

    test(
      'loads skills from the local runtime and exposes them to slash search',
      () async {
        final tools = await catalog.buildTools(
          registry: registry,
          request: AgentTurnRequest(
            sessionId: 'thread-4',
            message: 'Load the review skill',
            workspaceId: workspaceDir.path,
          ),
        );
        registry.registerTools(tools);

        final skillSpec = registry.getSpec('skill_load')!;
        final properties = Map<String, dynamic>.from(
          skillSpec.inputSchema['properties'] as Map,
        );
        expect(properties.keys, equals(['skill']));

        final payload = await registry.getTool('skill_load')!.execute({
          'skill': 'review',
        });

        expect(payload, startsWith('Skill source: '));
        expect(
          payload.replaceAll(r'\', '/'),
          contains('/workspace/.sanad/skills/review/SKILL.md\n\n'),
        );
        expect(payload, contains('Use the review skill.'));
        expect(payload, isNot(contains('"origin"')));
        expect(payload, isNot(contains('"metadata"')));

        final slashCommands = await workspaceRuntimeService.searchSlashCommands(
          query: 'review',
          workspaceId: workspaceDir.path,
        );
        expect(
          slashCommands.any((entry) => entry['command'] == 'review'),
          isTrue,
        );
      },
    );

    test(
      'no-workspace guidance matches the catalog: attachment tools only when registered',
      () async {
        const builder = RuntimeContextBuilder();
        const noWorkspaceText =
            'No workspace is attached. For project files, terminal commands, or file tools that are not offered, ask the user to select or create a workspace using the upper-left workspace control.';
        expect(builder.buildWithoutWorkspace(), equals(noWorkspaceText));

        final attachment = File(
          '${tempDir.path}/attachments/id1/payload.txt',
        )..createSync(recursive: true)
        ..writeAsStringSync('hi');
        admittedAttachmentPaths = [attachment.path];
        final withAttachments = ToolsRegistry();
        withAttachments.registerTools(
          await catalog.buildTools(
            registry: withAttachments,
            request: const AgentTurnRequest(
              sessionId: 'thread-guidance-att',
              message: 'No workspace, with attachment',
            ),
          ),
        );
        expect(withAttachments.getTool('file_read'), isNotNull);
        expect(builder.hasAttachmentTools(withAttachments), isTrue);
        expect(
          builder.buildWithoutWorkspace(hasAttachmentTools: true),
          equals(
            'No workspace is attached. Available file tools are limited to this conversation\u2019s attachments. For project files or terminal commands, select or create a workspace using the upper-left workspace control.',
          ),
        );

        final policy = withAttachments.toolGroupPolicy;
        withAttachments.applyToolGroupPolicy(
          policy.withTool('file_read', enabled: false),
        );
        expect(withAttachments.getTool('file_read'), isNull);
        expect(withAttachments.getTool('search_grep'), isNotNull);
        expect(builder.hasAttachmentTools(withAttachments), isTrue);
        withAttachments.applyToolGroupPolicy(
          policy
              .withTool('file_read', enabled: false)
              .withTool('search_grep', enabled: false)
              .withTool('search_glob', enabled: false)
              .withTool('view_image', enabled: false)
              .withTool('show_image', enabled: false),
        );
        expect(builder.hasAttachmentTools(withAttachments), isFalse);

        admittedAttachmentPaths = const [];
        final withoutAttachments = ToolsRegistry();
        withoutAttachments.registerTools(
          await catalog.buildTools(
            registry: withoutAttachments,
            request: const AgentTurnRequest(
              sessionId: 'thread-guidance-none',
              message: 'No workspace, no attachment',
            ),
          ),
        );
        expect(withoutAttachments.getTool('file_read'), isNull);
        expect(builder.hasAttachmentTools(withoutAttachments), isFalse);
        expect(
          builder.buildWithoutWorkspace(
            hasAttachmentTools: builder.hasAttachmentTools(withoutAttachments),
          ),
          equals(noWorkspaceText),
        );
      },
    );

    test(
      'builds runtime context from workspace instructions, skills, and tools',
      () async {
        final tools = await catalog.buildTools(
          registry: registry,
          request: AgentTurnRequest(
            sessionId: 'thread-5',
            message: 'Inspect runtime context',
            workspaceId: workspaceDir.path,
          ),
        );
        registry.registerTools(tools);

        final context = await RuntimeContextBuilder().build(
          workspacePath: workspaceDir.path,
          workspaceName: 'workspace',
          registry: registry,
        );

        expect(context, isNotNull);
        expect(
          context,
          contains('Workspace instruction contracts (hierarchy:'),
        );
        expect(context, contains('Workspace instructions from AGENTS.'));
        expect(context, contains('Available skills:'));
        expect(context, contains('name: review'));
        expect(context, contains('[Local Project Contract] AGENTS.md'));
        expect(context, isNot(contains('Available runtime tools:')));
        expect(context, isNot(contains('web_search')));
      },
    );

    test(
      'prioritizes the closest AGENTS contracts and uses head-tail truncation',
      () async {
        File('${tempDir.path}/AGENTS.md').writeAsStringSync(
          'PARENT_START\n${List.filled(25000, 'P').join()}\nPARENT_END',
        );
        File('${workspaceDir.path}/AGENTS.md').writeAsStringSync(
          'LOCAL_START\n${List.filled(25000, 'L').join()}\nLOCAL_END',
        );

        final context = await RuntimeContextBuilder().build(
          workspacePath: workspaceDir.path,
          workspaceName: 'workspace',
          registry: registry,
        );

        expect(context, isNotNull);
        final localPos = context!.indexOf('[Local Project Contract] AGENTS.md');
        final parentPos = context.indexOf('[Parent Contract]');
        expect(localPos, isNot(-1));
        expect(parentPos, isNot(-1));
        expect(localPos, lessThan(parentPos));
        expect(context, contains('LOCAL_START'));
        expect(context, contains('LOCAL_END'));
        expect(context, contains('PARENT_START'));
        expect(context, contains('PARENT_END'));
        expect(context, contains('[...truncated AGENTS.md: kept'));
      },
    );
  });

  group('RuntimeContextBuilder discovery cache', () {
    late Directory tempRoot;
    late Directory workspaceDir;
    late Directory homeDir;

    RuntimeContextBuilder builder() => RuntimeContextBuilder(
      skillRegistry: SkillRegistry(
        environment: {
          'SANAD_HOME': homeDir.path,
          'HOME': homeDir.path,
        },
      ),
    );

    void writeSkill(String name, String description) {
      final dir = Directory('${workspaceDir.path}/.agents/skills/$name')
        ..createSync(recursive: true);
      File('${dir.path}/SKILL.md').writeAsStringSync(
        '---\nname: $name\ndescription: $description\n---\n# $name\n',
      );
    }

    setUp(() async {
      tempRoot = Directory(
        (await Directory.systemTemp.createTemp('runtime-context-cache-'))
            .resolveSymbolicLinksSync(),
      );
      workspaceDir = Directory('${tempRoot.path}/workspace')
        ..createSync(recursive: true);
      homeDir = Directory('${tempRoot.path}/home')..createSync();
      File(
        '${workspaceDir.path}/AGENTS.md',
      ).writeAsStringSync('Local contract body.\n');
      File(
        '${tempRoot.path}/AGENTS.md',
      ).writeAsStringSync('Parent contract body.\n');
      writeSkill('alpha', 'Alpha skill summary.');
      writeSkill('zeta', 'Zeta skill summary.');
    });

    tearDown(() {
      try {
        if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
      } catch (_) {}
    });

    test(
      'keeps prompt bytes identical and reads no file at a warm preparation',
      () async {
        final expected = [
          '# Runtime context',
          'Workspace: workspace',
          'Working directory: ${workspaceDir.path} (commands run here by default; do not "cd" to it)',
          '',
          'This context is regenerated per session. Treat it as the current local operating context, not as historical conversation content.',
          '',
          'Workspace instruction contracts (hierarchy: more specific contracts closer to the active workspace are listed first; parent contracts follow and provide broader defaults unless a closer contract specializes them):',
          '## [Local Project Contract] AGENTS.md',
          'Local contract body.',
          '## [Parent Contract] ${tempRoot.path}/AGENTS.md',
          'Parent contract body.',
          '',
          'Available skills:',
          'name: alpha',
          'description: Alpha skill summary.',
          '',
          'name: zeta',
          'description: Zeta skill summary.',
        ].join('\n');
        final counts = IoOperationCounts();

        final cold = await countIoOperations(
          counts,
          () => builder().build(
            workspacePath: workspaceDir.path,
            workspaceName: 'workspace',
          ),
        );
        expect(cold, equals(expected));
        expect(counts.reads, greaterThan(0));
        expect(
          counts.listedPaths.toSet(),
          equals({p.normalize(p.absolute('${workspaceDir.path}/.agents/skills'))}),
          reason: 'only confirmed skill roots are listed',
        );

        counts.reset();
        final warm = await countIoOperations(
          counts,
          () => builder().build(
            workspacePath: workspaceDir.path,
            workspaceName: 'workspace',
          ),
        );
        expect(warm, equals(expected));
        expect(counts.reads, 0);
        expect(
          counts.listedPaths.toSet(),
          equals({p.normalize(p.absolute('${workspaceDir.path}/.agents/skills'))}),
          reason: 'only confirmed skill roots are listed',
        );
      },
    );

    test('works through a traverse-only ancestor and HOME without listing them', () async {
      final homeSkills = Directory('${homeDir.path}/skills/omega')
        ..createSync(recursive: true);
      File('${homeSkills.path}/SKILL.md').writeAsStringSync(
        '---\nname: omega\ndescription: Home skill.\n---\n',
      );
      final counts = IoOperationCounts();
      Process.runSync('chmod', ['111', tempRoot.path, homeDir.path]);
      try {
        final context = await countIoOperations(
          counts,
          () => builder().build(
            workspacePath: workspaceDir.path,
            workspaceName: 'workspace',
          ),
        );
        expect(context, contains('Local contract body.'));
        expect(context, contains('name: omega'));
        expect(counts.listedPaths, isNot(contains(tempRoot.path)));
        expect(counts.listedPaths, isNot(contains(homeDir.path)));
      } finally {
        Process.runSync('chmod', ['755', tempRoot.path, homeDir.path]);
      }
    });

    test('invalidates instruction cache on mode change and same-size replacement', () async {
      await builder().build(
        workspacePath: workspaceDir.path,
        workspaceName: 'workspace',
      );
      final agentsFile = File('${workspaceDir.path}/AGENTS.md');
      Process.runSync('chmod', ['000', agentsFile.path]);
      try {
        await expectLater(
          builder().build(
            workspacePath: workspaceDir.path,
            workspaceName: 'workspace',
          ),
          throwsA(isA<FileSystemException>()),
        );
      } finally {
        Process.runSync('chmod', ['644', agentsFile.path]);
      }

      final counts = IoOperationCounts();
      final restored = await countIoOperations(
        counts,
        () => builder().build(
          workspacePath: workspaceDir.path,
          workspaceName: 'workspace',
        ),
      );
      expect(restored, contains('Local contract body.'));
      expect(counts.reads, greaterThan(0));

      final original = agentsFile.statSync();
      const replacement = 'Other contract body.\n';
      expect(utf8.encode(replacement).length, equals(original.size));
      await Future<void>.delayed(const Duration(milliseconds: 5));
      final temp = File('${workspaceDir.path}/AGENTS.replacement')
        ..writeAsStringSync(replacement)
        ..setLastModifiedSync(original.modified);
      agentsFile.deleteSync();
      temp.renameSync(agentsFile.path);
      agentsFile.setLastModifiedSync(original.modified);
      counts.reset();
      final replaced = await countIoOperations(
        counts,
        () => builder().build(
          workspacePath: workspaceDir.path,
          workspaceName: 'workspace',
        ),
      );
      expect(counts.reads, greaterThan(0));
      expect(replaced, contains('Other contract body.'));
      expect(replaced, isNot(contains('Local contract body.')));
    });

    test('independent discovery waits run side by side', () async {
      final counts = IoOperationCounts();
      final watch = Stopwatch()..start();
      await countIoOperations(
        counts,
        () => builder().build(
          workspacePath: workspaceDir.path,
          workspaceName: 'workspace',
        ),
        operationDelay: const Duration(milliseconds: 15),
      );
      watch.stop();
      expect(counts.stats, greaterThan(10));
      expect(
        watch.elapsedMilliseconds,
        lessThan(counts.stats * 15 ~/ 2),
        reason: 'independent stats must overlap instead of waiting sequentially',
      );
    });

    test('sees changed, added, and removed instructions and skills next turn', () async {
      final counts = IoOperationCounts();
      Future<String?> build() => countIoOperations(
        counts,
        () => builder().build(
          workspacePath: workspaceDir.path,
          workspaceName: 'workspace',
        ),
      );

      await build();

      // Changed instruction: same size, changed modification time.
      final agentsFile = File('${workspaceDir.path}/AGENTS.md');
      final previousModified = agentsFile.lastModifiedSync();
      agentsFile.writeAsStringSync('Other contract body.\n');
      agentsFile.setLastModifiedSync(
        previousModified.add(const Duration(seconds: 5)),
      );
      counts.reset();
      final changedInstruction = await build();
      expect(counts.reads, greaterThan(0));
      expect(changedInstruction, contains('Other contract body.'));
      expect(changedInstruction, isNot(contains('Local contract body.')));

      // Changed skill.
      writeSkill('alpha', 'Changed alpha skill summary.');
      counts.reset();
      final changedSkill = await build();
      expect(counts.reads, greaterThan(0));
      expect(changedSkill, contains('Changed alpha skill summary.'));
      expect(changedSkill, isNot(contains('Alpha skill summary.')));

      // Added instruction and skill.
      File(
        '${workspaceDir.path}/CLAUDE.md',
      ).writeAsStringSync('Added claude contract.\n');
      writeSkill('gamma', 'Gamma skill summary.');
      counts.reset();
      final added = await build();
      expect(counts.reads, greaterThan(0));
      expect(added, contains('## [Local Project Contract] CLAUDE.md'));
      expect(added, contains('Added claude contract.'));
      expect(added!.indexOf('## [Local Project Contract] CLAUDE.md'), greaterThan(added.indexOf('## [Local Project Contract] AGENTS.md')));
      expect(added.indexOf('name: gamma'), greaterThan(added.indexOf('name: alpha')));
      expect(added.indexOf('name: gamma'), lessThan(added.indexOf('name: zeta')));

      // Removed instruction and skill.
      File('${workspaceDir.path}/CLAUDE.md').deleteSync();
      Directory('${workspaceDir.path}/.agents/skills/zeta').deleteSync(recursive: true);
      final removed = await build();
      expect(removed, isNot(contains('CLAUDE.md')));
      expect(removed, isNot(contains('name: zeta')));
      expect(removed, contains('name: gamma'));
    });
  });
}
