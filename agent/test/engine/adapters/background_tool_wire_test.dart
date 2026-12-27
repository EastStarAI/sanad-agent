/// Task 896: the background arguments advertised by the shared wrapper reach
/// the real OpenAI-compatible request body for every capable tool, including
/// `system_ask_user` and `system_request_secret`.
library;

import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/adapters/base_openai_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/engine/adapters/provider_registry.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:test/test.dart';

import '../../support/isolated_sanad_test_home.dart';
import 'projection_fixtures.dart';

/// Keeps the catalog hermetic: the real manager reads the Sanad Home settings
/// document, which a Dart test must never open.
class _NoMcpRuntimeManager extends McpRuntimeManager {
  @override
  Future<List<LocalToolSpec>> listToolSpecs({String? workspacePath}) async =>
      const [];
}

/// Binds a fresh ephemeral loopback port, re-reserving on an address-in-use
/// collision so a concurrent suite can never fail this test.
Future<HttpServer> _bindLoopback() async {
  for (var attempt = 0; attempt < 5; attempt++) {
    try {
      return await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    } on SocketException {
      if (attempt == 4) rethrow;
    }
  }
  throw StateError('unreachable');
}

void main() {
  useIsolatedSanadTestHome();

  late Directory sanadHome;

  setUp(() async {
    sanadHome = await Directory.systemTemp.createTemp('background_tool_wire');
  });

  tearDown(() async {
    await sanadHome.delete(recursive: true);
  });

  test('an owner turn request body carries the background arguments for every '
      'capable tool', () async {
    final catalog = LocalRuntimeCatalog(
      workspaceRuntimeService: LocalWorkspaceRuntimeService(
        sanadHomePath: sanadHome.path,
        currentWorkingDirectory: sanadHome.path,
      ),
      mcpRuntimeManager: _NoMcpRuntimeManager(),
    );
    final registry = ToolsRegistry();
    registry.registerTools(
      await catalog.buildTools(
        registry: registry,
        request: AgentTurnRequest(
          sessionId: 'thread-background-wire',
          message: 'wire probe',
          workspaceId: sanadHome.path,
          metadata: CommandAuthority.stampTurnMetadata(
            const <String, dynamic>{},
            CommandAuthority.owner,
          ),
        ),
      ),
    );

    final server = await _bindLoopback();
    addTearDown(() => server.close(force: true));
    final captured = <Map<String, dynamic>>[];
    server.listen((request) async {
      final body =
          jsonDecode(await utf8.decoder.bind(request).join())
              as Map<String, dynamic>;
      captured.add(body);
      request.response.headers.contentType = ContentType.json;
      request.response.write(chatFinal('done'));
      await request.response.close();
    });

    final baseUrl = 'http://127.0.0.1:${server.port}/v1';
    final adapter = BaseOpenAIAdapter(
      FixedRouteConfig(baseUrl),
      ProviderRegistry.findByNameOrAlias('opencode-go')!,
      client: http.Client(),
      providerInstanceId: goInstance,
    );
    await adapter.generateResponse(
      [Message(role: MessageRole.user, content: 'probe')],
      tools: registry.payloadSchemas,
      modelOverride: deepseek,
      options: const LLMRequestOptions(providerInstanceId: goInstance),
    );
    expect(captured, hasLength(1));
    final tools = captured.single['tools'] as List;
    final byName = <String, Map<String, dynamic>>{
      for (final tool in tools)
        (tool as Map)['function']['name'] as String: (tool['function'] as Map)
            .cast<String, dynamic>(),
    };
    Map<String, dynamic> propertiesOf(String name) =>
        byName[name]!['parameters']['properties'] as Map<String, dynamic>;
    for (final name in [
      'shell_execute',
      'system_ask_user',
      'system_request_secret',
    ]) {
      expect(
        propertiesOf(name).keys,
        containsAll(['background', 'background_after_ms', 'timeout_ms']),
        reason: name,
      );
      expect(
        (propertiesOf(name)['background_after_ms'] as Map)['description'],
        allOf(contains('60000 (one minute)'), contains('1000..600000')),
        reason: name,
      );
    }

    final askUser = propertiesOf('system_ask_user');
    expect(
      (askUser['background'] as Map)['description'],
      contains('question card'),
    );
    expect(
      (askUser['background_after_ms'] as Map)['description'],
      isNot(contains('command')),
    );
    final secret = propertiesOf('system_request_secret');
    expect(
      (secret['background'] as Map)['description'],
      contains('secret form'),
    );
    expect(
      (secret['background_after_ms'] as Map)['description'],
      isNot(contains('command')),
    );
    final shell = propertiesOf('shell_execute');
    expect(
      (shell['background_after_ms'] as Map)['description'],
      contains('command'),
    );
    expect(byName['system_ask_user']!['description'], isNot(contains('Halts')));
    expect(byName['shell_execute']!['description'], contains('&, nohup'));
    expect(
      byName['system_ask_user']!['description'],
      isNot(contains('&, nohup')),
    );
    expect(
      byName['system_request_secret']!['description'],
      isNot(contains('&, nohup')),
    );
  });
}
