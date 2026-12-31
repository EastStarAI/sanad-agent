import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/permissions/workspace_policy.dart';
import 'package:sanad_agent/capabilities/runtime/tool_builders/web_tools.dart';
import 'package:sanad_agent/capabilities/runtime/web_search/web_search_service.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/serper_search_key.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:test/test.dart';

import '../support/image_generation_test_support.dart';
import '../support/memory_workspace_policy_store.dart';

const String _oldKey = 'word-like-old-key';
const String _connectionKey = 'word-like-connection-key';
const String _overrideKey = 'word-like-override-key';
const String _publicResultUrl = 'https://93.184.216.34/result';

class _PermissionBridge extends PlatformRuntimeBridge {
  final List<Map<String, dynamic>> payloads = [];
  final List<Completer<Map<String, dynamic>>> _pending = [];
  Map<String, dynamic> decision = const {'allowed': true, 'scope': 'once'};
  bool hold = false;

  @override
  Future<Map<String, dynamic>> requestToolPermission({
    required String sessionId,
    required Map<String, dynamic> payload,
    Duration timeout = const Duration(seconds: 60),
  }) {
    payloads.add(Map<String, dynamic>.from(payload));
    if (!hold) return Future.value(decision);
    final completer = Completer<Map<String, dynamic>>();
    _pending.add(completer);
    return completer.future;
  }

  void answer([Map<String, dynamic>? value]) {
    _pending.removeAt(0).complete(value ?? decision);
  }
}

class _SearchTransport {
  final List<Uri> requests = [];
  bool duckDuckGoFails = false;
  bool duckDuckGoHasHits = true;
  String? serperRedirect;
  Future<void> Function()? beforeDuckDuckGoResponse;

  http.Client get client => MockClient((request) async {
    requests.add(request.url);
    if (request.url.host == 'google.serper.dev') {
      if (request.url.path == '/search' && serperRedirect != null) {
        return http.Response('', 303, headers: {'location': serperRedirect!});
      }
      return http.Response(
        jsonEncode({
          'organic': [
            {
              'title': 'Paid result',
              'link': _publicResultUrl,
              'snippet': 'paid snippet',
            },
          ],
        }),
        200,
      );
    }
    if (request.url.host == 'html.duckduckgo.com') {
      await beforeDuckDuckGoResponse?.call();
      if (duckDuckGoFails) return http.Response('rate limited', 500);
      if (!duckDuckGoHasHits) {
        return http.Response('<html><body>No results</body></html>', 200);
      }
      return http.Response(
        '<div class="result">'
        '<a class="result__a" href="$_publicResultUrl">Free result</a>'
        '<a class="result__snippet">free snippet</a>'
        '</div>',
        200,
      );
    }
    return http.Response('unexpected host', 404);
  });

  int get serperRequests =>
      requests.where((uri) => uri.host == 'google.serper.dev').length;
  int get duckDuckGoRequests =>
      requests.where((uri) => uri.host == 'html.duckduckgo.com').length;
}

Future<void> waitFor(bool Function() condition) async {
  for (var i = 0; i < 200 && !condition(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(condition(), isTrue);
}

ProviderInstance _connection({String id = 'conn-1', String name = 'Work'}) =>
    ProviderInstance(
      id: id,
      templateId: 'serper',
      displayName: name,
      protocol: ProviderProtocol.openaiCompatible,
      authMethod: ProviderAuthMethod.apiKey,
      createdAt: DateTime.utc(2026, 12, 31),
      updatedAt: DateTime.utc(2026, 12, 31),
    );

void main() {
  group('web search route resolution', () {
    late _SearchTransport transport;
    late String preferred;
    late SerperKeyResolution serperKey;

    WebSearchService service() => WebSearchService(
      client: transport.client,
      preferredProviderResolver: () => preferred,
      serperKeyResolver: () => serperKey,
    );

    setUp(() {
      transport = _SearchTransport();
      preferred = 'ddg';
      serperKey = (
        key: _oldKey,
        connection: null,
        origin: SerperKeyOrigin.settings,
      );
    });

    test('resolves the preferred provider for every search call', () async {
      final search = service();
      await search.search('first');
      expect(transport.duckDuckGoRequests, 1);
      expect(transport.serperRequests, 0);

      preferred = 'serper';
      await search.search('second');
      expect(transport.serperRequests, 1);
      expect(transport.duckDuckGoRequests, 1);
    });

    test('Serper without a key or an unknown preference stays DuckDuckGo', () async {
      final search = service();
      preferred = 'serper';
      serperKey = (
        key: '',
        connection: null,
        origin: SerperKeyOrigin.settings,
      );
      expect(search.resolveRoute().identity, 'ddg:free');

      preferred = 'brave';
      serperKey = (
        key: _oldKey,
        connection: null,
        origin: SerperKeyOrigin.settings,
      );
      expect(search.resolveRoute().identity, 'ddg:free');

      await search.search('free query');
      expect(transport.serperRequests, 0);
      expect(transport.duckDuckGoRequests, 1);
    });

    test('identifies the key source and names the connection', () {
      preferred = 'serper';
      final search = service();
      expect(search.resolveRoute().identity, 'serper:settings');

      serperKey = (
        key: _overrideKey,
        connection: null,
        origin: SerperKeyOrigin.environment,
      );
      expect(search.resolveRoute().identity, 'serper:environment');

      serperKey = (
        key: _connectionKey,
        connection: _connection(),
        origin: SerperKeyOrigin.connection,
      );
      final route = search.resolveRoute();
      expect(route.identity, 'serper:connection:conn-1');
      expect(route.providerName, 'Work');
      expect(route.place, 'cloud');
    });
  });

  group('web_search dispatch-time authorization', () {
    late Directory tempDir;
    late Directory workspaceDir;
    late MemoryWorkspacePolicyStore policyStore;
    late _PermissionBridge bridge;
    late PermissionManager permissionManager;
    late _SearchTransport transport;
    late String preferred;
    late SerperKeyResolution serperKey;

    WebSearchService service() => WebSearchService(
      client: transport.client,
      preferredProviderResolver: () => preferred,
      serperKeyResolver: () => serperKey,
    );

    BaseTool tool({
      WebSearchService? search,
      PermissionManager? permissions,
    }) => buildWebSearchTool(
      webSearchService: search ?? service(),
      permissionManager: permissions ?? permissionManager,
    );

    ToolContext context({
      String sessionId = 'session-search',
      String callId = 'call-search',
      Map<String, dynamic> metadata = const {},
    }) => ToolContext(
      sessionId: sessionId,
      toolCallId: callId,
      metadata: metadata,
    );

    Map<String, dynamic> workspaceMetadata() => {
      'workspace': {
        'id': workspaceDir.path,
        'name': 'workspace',
        'path': workspaceDir.path,
      },
    };

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('web-search-auth-');
      workspaceDir = Directory('${tempDir.path}/workspace')..createSync();
      policyStore = MemoryWorkspacePolicyStore(
        paths: {workspaceDir.path: workspaceDir.path},
      );
      bridge = _PermissionBridge();
      permissionManager = PermissionManager(
        policyStore: policyStore,
        platformRuntimeBridge: bridge,
        checkpointStore: NoopSuspendedCheckpointStore(),
      );
      transport = _SearchTransport();
      preferred = 'serper';
      serperKey = (
        key: _oldKey,
        connection: null,
        origin: SerperKeyOrigin.settings,
      );
    });

    tearDown(() {
      policyStore.dispose();
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test('no paid request leaves before the answer and the card shows provider and place', () async {
      bridge.hold = true;
      final searchTool = tool();
      final resultFuture = searchTool.executeResult(
        {'query': 'paid query', 'limit': 3},
        context: context(),
      );
      await waitFor(() => bridge.payloads.length == 1);

      expect(transport.requests, isEmpty);
      final payload = bridge.payloads.single;
      expect(payload['tool_name'], 'web_search');
      expect(payload['permission_class'], 'web');
      expect(payload['approval_key'], 'web_search::serper:settings');
      final display = payload['tool_input'] as Map<String, dynamic>;
      expect(display['query'], 'paid query');
      expect(display['provider'], 'Serper');
      expect(display['place'], 'cloud');
      expect(payload.toString(), isNot(contains(_oldKey)));

      bridge.answer({'allowed': true, 'scope': 'once'});
      final result = await resultFuture;

      expect(result.isError, isFalse, reason: result.displayText);
      expect(result.displayText, contains('Paid result'));
      expect(transport.serperRequests, 1);
      expect(transport.duckDuckGoRequests, 0);
    });

    test('deny and cancel send no paid request', () async {
      final cases = <(String, Map<String, dynamic>)>[
        ('deny', {'allowed': false, 'scope': 'once'}),
        ('cancel', {'cancelled': true, 'allowed': false, 'outcome': 'cancelled'}),
      ];
      for (final (label, decision) in cases) {
        transport = _SearchTransport();
        bridge = _PermissionBridge()..decision = decision;
        permissionManager = PermissionManager(
          policyStore: policyStore,
          platformRuntimeBridge: bridge,
          checkpointStore: NoopSuspendedCheckpointStore(),
        );
        await expectLater(
          tool().executeResult({'query': 'blocked query'}, context: context()),
          throwsA(isA<ToolPermissionDeniedException>()),
          reason: label,
        );
        expect(bridge.payloads, hasLength(1), reason: label);
        expect(transport.requests, isEmpty, reason: label);
      }
    });

    test('a provider or connection change during the ask sends nothing', () async {
      final cases = <(String, void Function())>[
        ('provider', () => preferred = 'ddg'),
        (
          'connection',
          () => serperKey = (
            key: _connectionKey,
            connection: _connection(id: 'conn-2'),
            origin: SerperKeyOrigin.connection,
          ),
        ),
      ];
      for (final (label, change) in cases) {
        transport = _SearchTransport();
        bridge = _PermissionBridge()..hold = true;
        preferred = 'serper';
        serperKey = (
          key: _oldKey,
          connection: _connection(),
          origin: SerperKeyOrigin.connection,
        );
        permissionManager = PermissionManager(
          policyStore: policyStore,
          platformRuntimeBridge: bridge,
          checkpointStore: NoopSuspendedCheckpointStore(),
        );
        final resultFuture = tool().executeResult(
          {'query': 'changing query'},
          context: context(),
        );
        await waitFor(() => bridge.payloads.length == 1);
        change();
        bridge.answer({'allowed': true, 'scope': 'once'});
        await expectLater(
          resultFuture,
          throwsA(
            isA<ToolPermissionDeniedException>().having(
              (error) => error.message,
              'message',
              contains('changed after approval'),
            ),
          ),
          reason: label,
        );
        expect(transport.requests, isEmpty, reason: label);
      }
    });

    test('DuckDuckGo answers, misses and failures never become a Serper request', () async {
      preferred = 'ddg';
      for (final (label, hasHits, fails) in [
        ('hit', true, false),
        ('miss', false, false),
        ('failure', true, true),
      ]) {
        transport = _SearchTransport()
          ..duckDuckGoHasHits = hasHits
          ..duckDuckGoFails = fails;
        bridge = _PermissionBridge();
        permissionManager = PermissionManager(
          policyStore: policyStore,
          platformRuntimeBridge: bridge,
          checkpointStore: NoopSuspendedCheckpointStore(),
        );
        final result = await tool().executeResult(
          {'query': 'free query'},
          context: context(),
        );
        expect(result.isError, isFalse, reason: label);
        if (label == 'hit') {
          expect(result.displayText, contains('Free result'), reason: label);
        } else {
          expect(result.displayText, contains('No web search results'), reason: label);
        }
        expect(transport.serperRequests, 0, reason: label);
        expect(transport.duckDuckGoRequests, 1, reason: label);
        expect(bridge.payloads, isEmpty, reason: label);
      }
    });

    test('full access never prompts and still sends the paid request', () async {
      await policyStore.seed(
        workspaceDir.path,
        const WorkspacePolicy(
          permissionMode: WorkspacePermissionMode.fullAccess,
        ),
      );
      final result = await tool().executeResult(
        {'query': 'full access query'},
        context: context(metadata: workspaceMetadata()),
      );
      expect(result.isError, isFalse, reason: result.displayText);
      expect(result.displayText, contains('Paid result'));
      expect(bridge.payloads, isEmpty);
      expect(transport.serperRequests, 1);
    });

    test('workspace deny wins over full access and sends nothing', () async {
      await policyStore.seed(
        workspaceDir.path,
        const WorkspacePolicy(
          permissionMode: WorkspacePermissionMode.fullAccess,
          permissions: WorkspaceToolPermissions(
            deny: ['web_search::serper:settings'],
          ),
        ),
      );
      await expectLater(
        tool().executeResult(
          {'query': 'denied query'},
          context: context(metadata: workspaceMetadata()),
        ),
        throwsA(
          isA<ToolPermissionDeniedException>().having(
            (error) => error.message,
            'message',
            contains('denied by workspace policy'),
          ),
        ),
      );
      expect(bridge.payloads, isEmpty);
      expect(transport.requests, isEmpty);
    });

    test('a session decision applies to later calls on the same route', () async {
      final searchTool = tool();
      bridge.decision = const {'allowed': true, 'scope': 'session'};
      final first = await searchTool.executeResult(
        {'query': 'first query'},
        context: context(callId: 'call-1'),
      );
      expect(first.isError, isFalse, reason: first.displayText);
      final second = await searchTool.executeResult(
        {'query': 'second query'},
        context: context(callId: 'call-2'),
      );
      expect(second.isError, isFalse, reason: second.displayText);
      expect(bridge.payloads, hasLength(1));
      expect(transport.serperRequests, 2);
    });

    test('switching an in-flight free search to Serper cannot spend', () async {
      preferred = 'ddg';
      final dispatched = Completer<void>();
      final release = Completer<void>();
      transport
        ..duckDuckGoHasHits = false
        ..beforeDuckDuckGoResponse = () {
          dispatched.complete();
          return release.future;
        };
      final search = tool();
      final free = search.executeResult({'query': 'free'}, context: context());
      await dispatched.future;
      preferred = 'serper';
      release.complete();
      await free;
      expect(bridge.payloads, isEmpty);
      expect(transport.serperRequests, 0);

      // A fresh manager (as on restart) has no answer to restore for a free call.
      final restarted = _PermissionBridge()..decision = const {'allowed': false};
      await expectLater(
        tool(permissions: PermissionManager(
          policyStore: policyStore,
          platformRuntimeBridge: restarted,
          checkpointStore: NoopSuspendedCheckpointStore(),
        )).executeResult({'query': 'free'}, context: context()),
        throwsA(isA<ToolPermissionDeniedException>()),
      );
      expect(restarted.payloads, hasLength(1));
      expect(transport.serperRequests, 0);
    });

    test('a paid approval cannot follow a redirect to another address', () async {
      for (final location in ['/other-path', 'https://other.example/search']) {
        transport = _SearchTransport()..serperRedirect = location;
        await tool().executeResult({'query': 'paid'}, context: context());
        expect(
          transport.requests.where((uri) => uri.host != 'html.duckduckgo.com'),
          [Uri.https('google.serper.dev', '/search')],
          reason: location,
        );
      }
    });

    test('an edited stored address cannot dispatch live or after restart', () async {
      final connection = _connection();
      serperKey = (
        key: _connectionKey,
        connection: connection,
        origin: SerperKeyOrigin.connection,
      );
      bridge.hold = true;
      final live = tool().executeResult({'query': 'paid'}, context: context());
      await waitFor(() => bridge.payloads.length == 1);
      serperKey = (
        key: _connectionKey,
        connection: connection.copyWith(baseUrl: 'https://other.example'),
        origin: SerperKeyOrigin.connection,
      );
      bridge.answer();
      await expectLater(live, throwsA(isA<ToolPermissionDeniedException>()));
      expect(transport.requests, isEmpty);

      final restarted = PermissionManager(
        policyStore: policyStore,
        platformRuntimeBridge: _PermissionBridge(),
        checkpointStore: NoopSuspendedCheckpointStore(),
      );
      await restarted.applyResolvedDecision(
        permissionPayload: bridge.payloads.single,
        decision: const {'allowed': true, 'scope': 'once'},
      );
      await expectLater(
        tool(permissions: restarted).executeResult(
          {'query': 'paid', 'provider_identity': 'serper:connection:conn-1'},
          context: context(),
        ),
        throwsA(isA<ToolPermissionDeniedException>()),
      );
      expect(transport.requests, isEmpty);
    });

    test('a replayed answer applies only to the route it was granted for', () async {
      serperKey = (
        key: _oldKey,
        connection: _connection(),
        origin: SerperKeyOrigin.connection,
      );
      bridge.decision = const {'allowed': false, 'scope': 'once'};
      await expectLater(
        tool().executeResult(
          {'query': 'replay query'},
          context: context(callId: 'call-replay'),
        ),
        throwsA(isA<ToolPermissionDeniedException>()),
      );
      final payload = bridge.payloads.single;
      expect(payload['approval_key'], 'web_search::serper:connection:conn-1');
      const replayArgs = {
        'query': 'replay query',
        'provider_identity': 'serper:connection:conn-1',
      };

      // Same route after a restart: the stored answer is spent without a new ask.
      final sameRouteBridge = _PermissionBridge()
        ..decision = const {'allowed': false};
      final sameRouteManager = PermissionManager(
        policyStore: policyStore,
        platformRuntimeBridge: sameRouteBridge,
        checkpointStore: NoopSuspendedCheckpointStore(),
      );
      transport = _SearchTransport();
      await sameRouteManager.applyResolvedDecision(
        permissionPayload: payload,
        decision: const {'allowed': true, 'scope': 'once'},
      );
      final sameResult = await tool(permissions: sameRouteManager).executeResult(
        replayArgs,
        context: context(callId: 'call-replay'),
      );
      expect(sameResult.isError, isFalse, reason: sameResult.displayText);
      expect(sameRouteBridge.payloads, isEmpty);
      expect(transport.serperRequests, 1);

      // A different connection cannot reuse the old route's answer.
      serperKey = (
        key: _connectionKey,
        connection: _connection(id: 'conn-2'),
        origin: SerperKeyOrigin.connection,
      );
      final changedBridge = _PermissionBridge()
        ..decision = const {'allowed': false};
      final changedManager = PermissionManager(
        policyStore: policyStore,
        platformRuntimeBridge: changedBridge,
        checkpointStore: NoopSuspendedCheckpointStore(),
      );
      transport = _SearchTransport();
      await changedManager.applyResolvedDecision(
        permissionPayload: payload,
        decision: const {'allowed': true, 'scope': 'once'},
      );
      await expectLater(
        tool(permissions: changedManager).executeResult(
          replayArgs,
          context: context(callId: 'call-replay'),
        ),
        throwsA(isA<ToolPermissionDeniedException>()),
      );
      expect(changedBridge.payloads, hasLength(1));
      expect(
        changedBridge.payloads.single['approval_key'],
        'web_search::serper:connection:conn-2',
      );
      expect(transport.requests, isEmpty);
    });
  });
}
