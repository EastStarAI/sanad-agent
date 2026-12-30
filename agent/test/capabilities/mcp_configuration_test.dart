import 'dart:convert';
import 'dart:io';

import 'package:sanad_agent/capabilities/mcp/mcp_config_codec.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_support.dart';
import 'package:sanad_agent/capabilities/mcp/strict_stdio_client_transport.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_secret_store.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:mcp_client/mcp_client.dart';
import 'package:test/test.dart';

class _CapturingMcpRuntimeManager extends McpRuntimeManager {
  Map<String, String>? headers;
  Map<String, String>? environment;
  McpServerConfig? capturedConfig;

  @override
  Future<
    ({
      bool success,
      String? error,
      List<Tool>? tools,
      McpTransportType? transport,
      String authState,
    })
  >
  verifyMcpConnection(
    McpServerConfig serverConfig, {
    Map<String, String>? resolvedHeaders,
    Map<String, String>? resolvedEnvironment,
    String? workspacePath,
  }) async {
    headers = resolvedHeaders;
    environment = resolvedEnvironment;
    capturedConfig = serverConfig;
    return (
      success: true,
      error: null,
      tools: const <Tool>[],
      transport: serverConfig.transport,
      authState: 'not_required',
    );
  }
}

void main() {
  late Directory home;
  late SanadSettingsStore settings;

  setUp(() async {
    home = await Directory.systemTemp.createTemp('mcp-configuration-test-');
    settings = SanadSettingsStore(homeDirectoryPath: home.path);
  });

  tearDown(() async {
    if (await home.exists()) await home.delete(recursive: true);
  });

  test('typed transport and auth shapes round-trip without secret values', () {
    final shapes = [
      McpServerConfig(
        name: 'local',
        transport: McpTransportType.stdio,
        command: 'npx',
        args: const ['-y', 'server'],
        env: const {'MODE': 'safe'},
        secretEnv: const {'API_KEY': 'mcp-secret://env'},
      ),
      McpServerConfig(name: 'public', serverUrl: 'https://example.test/mcp'),
      McpServerConfig(
        name: 'bearer',
        serverUrl: 'https://example.test/mcp',
        authType: McpAuthType.bearer,
        bearerTokenRef: 'mcp-secret://bearer',
      ),
      McpServerConfig(
        name: 'oauth',
        serverUrl: 'https://example.test/mcp',
        authType: McpAuthType.oauth,
        oauthClientId: 'public-client',
        oauthAccessTokenRef: 'mcp-secret://access',
      ),
      McpServerConfig(
        name: 'headers',
        serverUrl: 'https://example.test/mcp',
        authType: McpAuthType.customHeaders,
        headers: const {'X-Tenant': 'east'},
        secretHeaders: const {'X-Key': 'mcp-secret://header'},
      ),
    ];

    for (final shape in shapes) {
      final decoded = McpServerConfig.fromJson({
        'name': shape.name,
        ...shape.toConfigJson(),
      });
      expect(decoded.transport, shape.transport);
      expect(decoded.authType, shape.authType);
      final snapshot = jsonEncode(decoded.toSnapshotJson());
      expect(snapshot, isNot(contains('mcp-secret://')));
      expect(snapshot, isNot(contains('token-value')));
    }
  });

  test(
    'secret store writes atomically with owner-only Unix permissions',
    () async {
      final store = McpSecretStore(homeDirectoryPath: home.path);
      final reference = await store.put('token-value');
      expect(store.resolve(reference), 'token-value');
      expect(reference, startsWith('mcp-secret://'));
      if (!Platform.isWindows) {
        final stat = await File('${home.path}/mcp_secrets.json').stat();
        expect(stat.mode & 0x1ff, 0x180); // 0600
      }
      await store.remove(reference);
      expect(store.resolve(reference), isNull);
    },
  );

  test(
    'legacy migration is idempotent and redacts config after verified copy',
    () async {
      await File('${home.path}/mcp_config.json').writeAsString(
        jsonEncode({
          'mcpServers': {
            'legacy': {
              'url': 'https://example.test/mcp',
              'authType': 'oauth',
              'accessToken': 'access-value',
              'refreshToken': 'refresh-value',
              'oauth': {'clientSecret': 'client-value'},
              'headers': {'Authorization': 'Bearer header-value'},
            },
            'stdio': {
              'command': 'node',
              'args': ['server', '--api-key', 'argument-value'],
              'env': {'MODE': 'safe', 'API_KEY': 'env-value'},
            },
          },
        }),
      );

      final first = await settings.readUserMcpConfigDocument();
      final second = await settings.readUserMcpConfigDocument();
      expect(second, first);
      final serialized = jsonEncode(first);
      for (final secret in [
        'access-value',
        'refresh-value',
        'client-value',
        'header-value',
        'env-value',
        'argument-value',
      ]) {
        expect(serialized, isNot(contains(secret)));
      }
      expect(serialized, contains('mcp-secret://'));
      final stdio = settings
          .parseMcpServersDocument(first)
          .singleWhere((server) => server.name == 'stdio');
      expect(stdio.args, ['server', '--api-key', '<secret>']);
      expect(settings.resolveArguments(stdio), [
        'server',
        '--api-key',
        'argument-value',
      ]);
      final snapshot = settings.encodeMcpSnapshotDocument(
        settings.parseMcpServersDocument(first),
      );
      expect(jsonEncode(snapshot), isNot(contains('mcp-secret://')));
    },
  );

  test(
    'secret mutations keep unrelated secrets and allocate a new reference on '
    'replacement',
    () async {
      var config = McpServerConfig(
        name: 'secure',
        serverUrl: 'https://example.test/mcp',
        authType: McpAuthType.bearer,
      );
      config = await settings.applySecretMutations(config, {
        'bearer_token': 'first-token',
        'secret_headers': {'X-Key': 'header-value'},
      });
      final bearerRef = config.bearerTokenRef;
      final headerRef = config.secretHeaders['X-Key'];
      config = await settings.applySecretMutations(config, {
        'bearer_token': 'replacement-token',
      });
      // A replacement never overwrites the old reference in place: another
      // entry may still name it, and the coordinator deletes it after the
      // write only when no document does.
      expect(config.bearerTokenRef, isNot(bearerRef));
      expect(
        McpSecretStore(homeDirectoryPath: home.path).resolve(bearerRef),
        'first-token',
      );
      expect(config.secretHeaders['X-Key'], headerRef);
      expect(
        settings.resolveHeaders(config)['Authorization'],
        'Bearer replacement-token',
      );
      config = await settings.applySecretMutations(config, {
        'remove_secret_headers': ['X-Key'],
      });
      expect(config.secretHeaders, isEmpty);
    },
  );

  test(
    'a saved sign-in is only attached to the address it was given for',
    () async {
      final secrets = McpSecretStore(homeDirectoryPath: home.path);
      final ref = await secrets.put('oauth-access');
      McpServerConfig signedIn(
        String server, {
        String? tokenUrl,
        String? resourceUrl,
      }) => McpServerConfig(
        name: 'connector',
        serverUrl: server,
        authType: McpAuthType.oauth,
        oauthAuthUrl: tokenUrl,
        oauthTokenUrl: tokenUrl,
        oauthResourceUrl: resourceUrl,
        oauthAccessTokenRef: ref,
      );

      // The recorded resource is the whole identity: the exact address
      // attaches, even beside an external authorization server.
      expect(
        settings.resolveHeaders(
          signedIn(
            'http://127.0.0.1:59080/mcp',
            tokenUrl: 'http://127.0.0.1:59080/token',
            resourceUrl: 'http://127.0.0.1:59080/mcp',
          ),
        )['Authorization'],
        'Bearer oauth-access',
      );
      expect(
        settings.resolveHeaders(
          signedIn(
            'https://drivemcp.googleapis.com/mcp/v1',
            tokenUrl: 'https://oauth2.googleapis.com/token',
            resourceUrl: 'https://drivemcp.googleapis.com/mcp/v1',
          ),
        )['Authorization'],
        'Bearer oauth-access',
      );
      // Another port, or the same origin with another path or query: the saved
      // sign-in was given for the old address.
      for (final moved in [
        'http://127.0.0.1:59082/mcp',
        'http://127.0.0.1:59080/mcp-v2',
        'http://127.0.0.1:59080/mcp?x=1',
      ]) {
        expect(
          settings.resolveHeaders(
            signedIn(
              moved,
              tokenUrl: 'http://127.0.0.1:59080/token',
              resourceUrl: 'http://127.0.0.1:59080/mcp',
            ),
          )['Authorization'],
          isNull,
          reason: moved,
        );
      }
      // Unbound entries - including one whose issuer is external - are not
      // signed in, and nothing is backfilled from the endpoints.
      for (final legacy in [
        signedIn(
          'http://127.0.0.1:59082/mcp',
          tokenUrl: 'http://127.0.0.1:59080/token',
        ),
        signedIn(
          'https://drivemcp.googleapis.com/mcp/v1',
          tokenUrl: 'https://oauth2.googleapis.com/token',
        ),
      ]) {
        expect(settings.resolveHeaders(legacy)['Authorization'], isNull);
        expect(legacy.oauthResourceUrl, isNull);
      }
    },
  );

  test('a save keeps the stored sign-in binding only across one identity', () async {
    final runtime = LocalWorkspaceRuntimeService(
      sanadHomePath: home.path,
      mcpRuntimeManager: _CapturingMcpRuntimeManager(),
    );
    final secrets = McpSecretStore(homeDirectoryPath: home.path);
    final accessRef = await secrets.put('access');
    final refreshRef = await secrets.put('refresh');
    const address = 'https://one.test/mcp';
    // A document edited by hand or by an older build: the binding is stored
    // beside its references.
    await File('${home.path}/mcp_config.json').writeAsString(
      jsonEncode({
        'mcpServers': {
          'bound': {
            'url': address,
            'authType': 'oauth',
            'oauth': {
              'clientId': 'client-1',
              'tokenUrl': 'https://auth.test/token',
              'resourceUrl': address,
              'accessTokenRef': accessRef,
              'refreshTokenRef': refreshRef,
            },
          },
        },
      }),
    );
    McpServerConfig stored() => McpServerConfig.fromJson(
      ((jsonDecode(File('${home.path}/mcp_config.json').readAsStringSync())
                  as Map)['mcpServers']
              as Map)['bound']
          as Map<String, dynamic>,
    );

    // The draft omits the binding: the stored one and its references stay.
    await runtime.saveMcpServer(
      scope: 'global',
      config: {'name': 'bound', 'url': address, 'authType': 'oauth'},
    );
    expect(stored().oauthResourceUrl, address);
    expect(stored().oauthAccessTokenRef, accessRef);
    expect(stored().oauthRefreshTokenRef, refreshRef);

    // The draft submits another binding: it is daemon-owned and ignored.
    await runtime.saveMcpServer(
      scope: 'global',
      config: {
        'name': 'bound',
        'url': address,
        'authType': 'oauth',
        'oauth': {'resourceUrl': 'https://other.test/mcp'},
      },
    );
    expect(stored().oauthResourceUrl, address);
    expect(stored().oauthAccessTokenRef, accessRef);

    // Another address is another connector: neither is inherited.
    await runtime.saveMcpServer(
      scope: 'global',
      config: {
        'name': 'bound',
        'url': 'https://two.test/mcp',
        'authType': 'oauth',
      },
    );
    expect(stored().oauthResourceUrl, isNull);
    expect(stored().oauthAccessTokenRef, isNull);
    expect(stored().oauthRefreshTokenRef, isNull);
  });

  test('changing the program inside the arguments drops stored secrets, '
      'ordinary arguments and package version changes keep them', () async {
    final manager = _CapturingMcpRuntimeManager();
    final runtime = LocalWorkspaceRuntimeService(
      sanadHomePath: home.path,
      mcpRuntimeManager: manager,
    );
    McpServerConfig stored() => McpServerConfig.fromJson(
      ((jsonDecode(File('${home.path}/mcp_config.json').readAsStringSync())
                  as Map)['mcpServers']
              as Map)['cli']
          as Map<String, dynamic>,
    );

    await runtime.saveMcpServer(
      scope: 'global',
      config: {
        'name': 'cli',
        'transport': 'stdio',
        'authType': 'none',
        'command': 'npx',
        'args': ['-y', '@scope/pkg-a@1'],
        '_secretMutations': {
          'secret_env': {'API_TOKEN': 'value-1'},
        },
      },
    );
    final ref = stored().secretEnv['API_TOKEN'];
    final secrets = McpSecretStore(homeDirectoryPath: home.path);
    expect(secrets.resolve(ref), 'value-1');

    // An ordinary argument after the package: the same program runs, so
    // the stored secret stays.
    await runtime.saveMcpServer(
      scope: 'global',
      config: {
        'name': 'cli',
        'transport': 'stdio',
        'authType': 'none',
        'command': 'npx',
        'args': ['-y', '@scope/pkg-a@1', '--port', '8080'],
      },
    );
    expect(stored().secretEnv['API_TOKEN'], ref);

    final updated = {
      'name': 'cli',
      'transport': 'stdio',
      'authType': 'none',
      'command': 'npx',
      'args': ['-y', '@scope/pkg-a@2', '--port', '8080'],
    };
    await runtime.saveMcpServer(scope: 'global', config: updated);
    expect(stored().secretEnv['API_TOKEN'], ref);
    expect(secrets.resolve(ref), 'value-1');

    // The arguments now choose another program: the stored secret must
    // not follow it, exactly as a changed command drops it today.
    final changed = {
      ...updated,
      'args': ['-y', 'pkg-b', '--port', '8080'],
    };
    await runtime.inspectMcpDraft(
      scope: 'global',
      serverName: 'cli',
      draftConfig: {
        ...updated,
        'args': ['-y', '@scope/pkg-a@npm:pkg-b@2'],
      },
    );
    expect(
      manager.environment,
      isEmpty,
      reason: 'an alias can select another package',
    );
    await runtime.inspectMcpDraft(
      scope: 'global',
      serverName: 'cli',
      draftConfig: changed,
    );
    expect(manager.environment, isEmpty);
    expect(secrets.resolve(ref), 'value-1');
    await runtime.saveMcpServer(scope: 'global', config: changed);
    expect(secrets.resolve(ref), isNull);
    expect(stored().args, ['-y', 'pkg-b', '--port', '8080']);
    expect(
      stored().secretEnv,
      isEmpty,
      reason: 'a changed program must not inherit the stored secret',
    );
  });

  test('launcher options name the program: table over Save and Test', () async {
    final manager = _CapturingMcpRuntimeManager();
    final runtime = LocalWorkspaceRuntimeService(
      sanadHomePath: home.path,
      mcpRuntimeManager: manager,
    );
    // Each row: the stored arguments, an ordinary later-argument change
    // (kept), and a program change behind the launcher options (dropped).
    final rows =
        <({String command, List<String> base, List<String> ordinary, List<String> program})>[
      (
        command: 'npx',
        base: ['-y', '-p', 'pkg-a', 'cmd-a', '--port', '1'],
        ordinary: ['-y', '-p', 'pkg-a', 'cmd-a', '--port', '2'],
        program: ['-y', '-p', 'pkg-b', 'cmd-a', '--port', '2'],
      ),
      (
        command: 'npx',
        base: ['--package=pkg-a', '--', 'cmd-a', 'x', '1'],
        ordinary: ['--package=pkg-a', '--', 'cmd-a', 'x', '2'],
        program: ['--package=pkg-a', '--', 'cmd-b', 'x', '2'],
      ),
      (
        command: 'npm',
        base: ['exec', '-y', '-p', 'pkg-a', 'cmd-a', 'x', '1'],
        ordinary: ['exec', '-y', '-p', 'pkg-a', 'cmd-a', 'x', '2'],
        program: ['exec', '-y', '-p', 'pkg-a', 'cmd-b', 'x', '2'],
      ),
      (
        command: 'pnpm',
        base: ['dlx', '--package', 'pkg-a', 'cmd-a', 'x', '1'],
        ordinary: ['dlx', '--package', 'pkg-a', 'cmd-a', 'x', '2'],
        program: ['dlx', '--package', 'pkg-a', 'cmd-b', 'x', '2'],
      ),
      (
        command: 'yarn',
        base: ['dlx', 'pkg-a', 'x', '1'],
        ordinary: ['dlx', 'pkg-a', 'x', '2'],
        program: ['dlx', 'pkg-b', 'x', '2'],
      ),
      (
        command: 'bunx',
        base: ['pkg-a', 'x', '1'],
        ordinary: ['pkg-a', 'x', '2'],
        program: ['pkg-b', 'x', '2'],
      ),
      (
        command: 'uvx',
        base: ['--from', 'src-a', 'cmd-a', 'x', '1'],
        ordinary: ['--from', 'src-a', 'cmd-a', 'x', '2'],
        program: ['--from', 'src-b', 'cmd-a', 'x', '2'],
      ),
      (
        command: 'uv',
        base: ['tool', 'run', '--from', 'src-a', '--with', 'dep-a', 'cmd-a', 'x', '1'],
        ordinary: ['tool', 'run', '--from', 'src-a', '--with', 'dep-a', 'cmd-a', 'x', '2'],
        program: ['tool', 'run', '--from', 'src-a', '--with', 'dep-b', 'cmd-a', 'x', '2'],
      ),
      (
        command: 'pipx',
        base: ['run', '--spec', 'src-a', 'cmd-a', 'x', '1'],
        ordinary: ['run', '--spec', 'src-a', 'cmd-a', 'x', '2'],
        program: ['run', '--spec', 'src-a', 'cmd-b', 'x', '2'],
      ),
      (
        command: 'uvx',
        base: ['--python', '3.12', 'pkg-a', 'x', '1'],
        ordinary: ['--python', '3.13', 'pkg-a', 'x', '2'],
        program: ['--python', '3.13', 'pkg-b', 'x', '2'],
      ),
      (
        command: 'node',
        base: ['-r', 'loader-a', 'script-a.js', 'x', '1'],
        ordinary: ['-r', 'loader-a', 'script-a.js', 'x', '2'],
        program: ['-r', 'loader-a', 'script-b.js', 'x', '2'],
      ),
      (
        command: 'node',
        base: ['--import', 'loader-a', 'script-a.js', 'x', '1'],
        ordinary: ['--import', 'loader-a', 'script-a.js', 'x', '2'],
        program: ['--import', 'loader-b', 'script-a.js', 'x', '2'],
      ),
      (
        command: 'node',
        base: ['--env-file=.env-a', 'script-a.js', 'x', '1'],
        ordinary: ['--env-file=.env-a', 'script-a.js', 'x', '2'],
        program: ['--env-file=.env-a', 'script-b.js', 'x', '2'],
      ),
      (
        command: 'python3',
        base: ['-W', 'ignore', '-X', 'dev', '-m', 'mod-a', 'x', '1'],
        ordinary: ['-W', 'ignore', '-X', 'dev', '-m', 'mod-a', 'x', '2'],
        program: ['-W', 'ignore', '-X', 'dev', '-m', 'mod-b', 'x', '2'],
      ),
      (
        command: 'deno',
        base: ['run', '--config', 'cfg-a.json', 'script-a.ts', 'x', '1'],
        ordinary: ['run', '--config', 'cfg-a.json', 'script-a.ts', 'x', '2'],
        program: ['run', '--config', 'cfg-a.json', 'script-b.ts', 'x', '2'],
      ),
      (
        command: 'bun',
        base: ['run', '--preload', 'setup-a.ts', 'script-a.ts', 'x', '1'],
        ordinary: ['run', '--preload', 'setup-a.ts', 'script-a.ts', 'x', '2'],
        program: ['run', '--preload', 'setup-a.ts', 'script-b.ts', 'x', '2'],
      ),
      // The mode counts: a module flag is not the positional script.
      (
        command: 'python3',
        base: ['-m', 'mod-a', 'x', '1'],
        ordinary: ['-m', 'mod-a', 'x', '2'],
        program: ['mod-a', 'x', '2'],
      ),
      (
        command: 'uvx',
        base: ['--from', 'src-a'],
        ordinary: ['--from=src-a'],
        program: ['src-a'],
      ),
      // The subcommand is part of the identity: exec is not dlx.
      (
        command: 'pnpm',
        base: ['exec', 'pkg-a', 'x', '1'],
        ordinary: ['exec', 'pkg-a', 'x', '2'],
        program: ['dlx', 'pkg-a', 'x', '2'],
      ),
      (
        command: 'bun',
        base: ['run', 'cli', 'x', '1'],
        ordinary: ['run', 'cli', 'x', '2'],
        program: ['--bun', 'run', 'cli', 'x', '2'],
      ),
    ];

    McpServerConfig stored(String name) => McpServerConfig.fromJson(
      ((jsonDecode(File('${home.path}/mcp_config.json').readAsStringSync())
                  as Map)['mcpServers']
              as Map)[name]
          as Map<String, dynamic>,
    );

    for (var i = 0; i < rows.length; i++) {
      final row = rows[i];
      final name = 'cli-$i';
      final reason = 'row $i ${row.command} ${row.base}';
      Map<String, dynamic> config(List<String> args, {bool secret = false}) => {
        'name': name,
        'transport': 'stdio',
        'authType': 'none',
        'command': row.command,
        'args': args,
        if (secret)
          '_secretMutations': {
            'secret_env': {'API_TOKEN': 'value-1'},
          },
      };

      await runtime.saveMcpServer(
        scope: 'global',
        config: config(row.base, secret: true),
      );
      expect(stored(name).secretEnv, contains('API_TOKEN'), reason: reason);

      await runtime.saveMcpServer(
        scope: 'global',
        config: config(row.ordinary),
      );
      expect(
        stored(name).secretEnv,
        contains('API_TOKEN'),
        reason: 'ordinary change keeps secrets: $reason',
      );

      await runtime.inspectMcpDraft(
        scope: 'global',
        serverName: name,
        draftConfig: config(row.ordinary),
      );
      expect(
        manager.environment?['API_TOKEN'],
        'value-1',
        reason: 'Test keeps secrets for the same program: $reason',
      );

      await runtime.inspectMcpDraft(
        scope: 'global',
        serverName: name,
        draftConfig: config(row.program),
      );
      expect(
        manager.environment,
        isEmpty,
        reason: 'Test drops secrets for another program: $reason',
      );

      await runtime.saveMcpServer(
        scope: 'global',
        config: config(row.program),
      );
      expect(
        stored(name).secretEnv,
        isEmpty,
        reason: 'Save drops secrets for another program: $reason',
      );
    }

    // When the program cannot be determined with certainty the identity is
    // the whole argument list: any change drops the secrets.
    final wholeRows =
        <({String command, List<String> base, List<String> ordinary, List<String> program})>[
      (
        command: 'node',
        base: ['--custom-opt', 'value-a', 'script-a.js', 'x', '1'],
        ordinary: ['--custom-opt', 'value-a', 'script-a.js', 'x', '2'],
        program: ['--custom-opt', 'value-a', 'script-b.js', 'x', '2'],
      ),
      (
        command: 'pnpm',
        base: ['--package', 'pkg-a', 'dlx', 'cmd-a', 'x', '1'],
        ordinary: ['--package', 'pkg-a', 'dlx', 'cmd-a', 'x', '2'],
        program: ['--package', 'pkg-a', 'dlx', 'cmd-b', 'x', '2'],
      ),
      (
        command: 'npm',
        base: ['run', 'script-a', 'x', '1'],
        ordinary: ['run', 'script-a', 'x', '2'],
        program: ['run', 'script-b', 'x', '2'],
      ),
      (
        command: 'npx',
        base: ['--custom', '-y', 'pkg-a', 'x', '1'],
        ordinary: ['--custom', '-y', 'pkg-a', 'x', '2'],
        program: ['--custom', '-q', 'pkg-a', 'x', '2'],
      ),
      // Eval forms are undetermined: the whole argument list is identity.
      (
        command: 'node',
        base: ['-e', 'code-a', 'x', '1'],
        ordinary: ['-e', 'code-a', 'x', '2'],
        program: ['-e', 'code-b', 'x', '2'],
      ),
      (
        command: 'deno',
        base: ['eval', '--ext=ts', 'code-a', 'x', '1'],
        ordinary: ['eval', '--ext=ts', 'code-a', 'x', '2'],
        program: ['eval', '--ext=ts', 'code-b', 'x', '2'],
      ),
    ];
    for (var i = 0; i < wholeRows.length; i++) {
      final row = wholeRows[i];
      final name = 'cli-w-$i';
      final reason = 'whole-list row $i ${row.command} ${row.base}';
      Map<String, dynamic> config(List<String> args, {bool secret = false}) => {
        'name': name,
        'transport': 'stdio',
        'authType': 'none',
        'command': row.command,
        'args': args,
        if (secret)
          '_secretMutations': {
            'secret_env': {'API_TOKEN': 'value-1'},
          },
      };

      await runtime.saveMcpServer(
        scope: 'global',
        config: config(row.base, secret: true),
      );
      expect(stored(name).secretEnv, contains('API_TOKEN'), reason: reason);

      // Any change at all drops the secrets for these forms.
      await runtime.saveMcpServer(
        scope: 'global',
        config: config(row.ordinary),
      );
      expect(
        stored(name).secretEnv,
        isEmpty,
        reason: 'ordinary change drops secrets: $reason',
      );

      await runtime.saveMcpServer(
        scope: 'global',
        config: config(row.base, secret: true),
      );
      await runtime.inspectMcpDraft(
        scope: 'global',
        serverName: name,
        draftConfig: config(row.base),
      );
      expect(
        manager.environment?['API_TOKEN'],
        'value-1',
        reason: 'Test keeps secrets for identical arguments: $reason',
      );
      await runtime.inspectMcpDraft(
        scope: 'global',
        serverName: name,
        draftConfig: config(row.program),
      );
      expect(
        manager.environment,
        isEmpty,
        reason: 'Test drops secrets for changed arguments: $reason',
      );
      await runtime.saveMcpServer(
        scope: 'global',
        config: config(row.program),
      );
      expect(
        stored(name).secretEnv,
        isEmpty,
        reason: 'Save drops secrets for changed arguments: $reason',
      );
    }
  });

  test('Save keeps a stored secret argument through an ordinary Advanced '
      'JSON edit', () async {
    final manager = _CapturingMcpRuntimeManager();
    final runtime = LocalWorkspaceRuntimeService(
      sanadHomePath: home.path,
      mcpRuntimeManager: manager,
    );
    final secrets = McpSecretStore(homeDirectoryPath: home.path);
    final ref = await secrets.put('argument-value');
    await File('${home.path}/mcp_config.json').writeAsString(
      jsonEncode({
        'mcpServers': {
          'cli': {
            'description': 'before',
            'transport': 'stdio',
            'authType': 'none',
            'command': 'node',
            'args': ['server.js', '--api-key', '<secret>'],
            'secretArgs': {'2': ref},
          },
        },
      }),
    );
    McpServerConfig stored() => McpServerConfig.fromJson(
      ((jsonDecode(File('${home.path}/mcp_config.json').readAsStringSync())
                  as Map)['mcpServers']
              as Map)['cli']
          as Map<String, dynamic>,
    );

    final advanced = await runtime.readAdvancedMcpServer(
      serverName: 'cli',
      scope: 'global',
    );
    expect(advanced['json'], isNot(contains('argument-value')));
    expect(advanced['json'], isNot(contains(ref)));
    final document =
        jsonDecode(advanced['json'] as String) as Map<String, dynamic>;
    (document['mcpServers']['cli'] as Map<String, dynamic>)['description'] =
        'after';
    final input = jsonEncode(document);
    final preview = await runtime.previewAdvancedMcpServer(
      serverName: 'cli',
      scope: 'global',
      input: input,
    );
    await runtime.saveAdvancedMcpServer(
      serverName: 'cli',
      scope: 'global',
      input: input,
      baseRevision: advanced['base_revision'] as String,
      previewRevision: preview['revision'] as String,
    );

    expect(stored().description, 'after');
    expect(stored().secretArgs, {2: ref});
    expect(secrets.resolve(ref), 'argument-value');
    expect(settings.resolveArguments(stored()), [
      'server.js',
      '--api-key',
      'argument-value',
    ]);
  });

  test('a stored secret argument follows its flag through Save and refuses '
      'a placeholder without it', () async {
    final manager = _CapturingMcpRuntimeManager();
    final runtime = LocalWorkspaceRuntimeService(
      sanadHomePath: home.path,
      mcpRuntimeManager: manager,
    );
    final secrets = McpSecretStore(homeDirectoryPath: home.path);
    final apiRef = await secrets.put('api-value');
    final tokenRef = await secrets.put('token-value');
    final firstRef = await secrets.put('first-value');
    final secondRef = await secrets.put('second-value');
    final positionalRef = await secrets.put('positional-value');
    final programRef = await secrets.put('program-value');
    await File('${home.path}/mcp_config.json').writeAsString(
      jsonEncode({
        'mcpServers': {
          'cli': {
            'transport': 'stdio',
            'authType': 'none',
            'command': 'node',
            'args': ['server.js', '--api-key', '<secret>', '--token', '<secret>'],
            'secretArgs': {'2': apiRef, '4': tokenRef},
          },
          'repeat': {
            'transport': 'stdio',
            'authType': 'none',
            'command': 'node',
            'args': ['server.js', '--api-key', '<secret>', '--api-key', '<secret>'],
            'secretArgs': {'2': firstRef, '4': secondRef},
          },
          'positional': {
            'transport': 'stdio',
            'authType': 'none',
            'command': 'node',
            'args': ['server.js', '<secret>'],
            'secretArgs': {'1': positionalRef},
          },
          'program': {
            'transport': 'stdio',
            'authType': 'none',
            'command': 'node',
            'args': ['server.js', '--api-key', '<secret>'],
            'secretArgs': {'2': programRef},
          },
        },
      }),
    );
    McpServerConfig stored(String name) => McpServerConfig.fromJson(
      ((jsonDecode(File('${home.path}/mcp_config.json').readAsStringSync())
                  as Map)['mcpServers']
              as Map)[name]
          as Map<String, dynamic>,
    );
    Map<String, dynamic> draft(String name, List<String> args) => {
      'name': name,
      'transport': 'stdio',
      'authType': 'none',
      'command': 'node',
      'args': args,
    };

    // Arguments before the flag are added, removed and reordered: the flag
    // still holds the placeholder, so the stored reference follows it.
    await runtime.saveMcpServer(
      scope: 'global',
      config: draft('cli', [
        'server.js',
        '--verbose',
        '--extra',
        '1',
        '--api-key',
        '<secret>',
        '--token',
        '<secret>',
      ]),
    );
    expect(stored('cli').secretArgs, {5: apiRef, 7: tokenRef});
    await runtime.saveMcpServer(
      scope: 'global',
      config: draft('cli', [
        'server.js',
        '--token',
        '<secret>',
        '--api-key',
        '<secret>',
      ]),
    );
    expect(stored('cli').secretArgs, {2: tokenRef, 4: apiRef});
    expect(settings.resolveArguments(stored('cli')), [
      'server.js',
      '--token',
      'token-value',
      '--api-key',
      'api-value',
    ]);

    // Two flags with the same name keep their order.
    await runtime.saveMcpServer(
      scope: 'global',
      config: draft('repeat', [
        'server.js',
        '--api-key',
        '<secret>',
        '--extra',
        'x',
        '--api-key',
        '<secret>',
      ]),
    );
    expect(stored('repeat').secretArgs, {2: firstRef, 6: secondRef});
    expect(settings.resolveArguments(stored('repeat')), [
      'server.js',
      '--api-key',
      'first-value',
      '--extra',
      'x',
      '--api-key',
      'second-value',
    ]);

    // An argument without a flag stays only at an unchanged position.
    await runtime.saveMcpServer(
      scope: 'global',
      config: draft('positional', ['server.js', '<secret>']),
    );
    expect(stored('positional').secretArgs, {1: positionalRef});
    await expectLater(
      runtime.saveMcpServer(
        scope: 'global',
        config: draft('positional', ['server.js', 'x', '<secret>']),
      ),
      throwsFormatException,
    );
    expect(stored('positional').secretArgs, {1: positionalRef});

    // A newly typed value drops the stored one; the typed value is migrated
    // into the vault and the old reference is removed.
    await runtime.saveMcpServer(
      scope: 'global',
      config: draft('cli', [
        'server.js',
        '--api-key',
        'typed-value',
        '--token',
        '<secret>',
      ]),
    );
    final afterTyped = stored('cli');
    expect(afterTyped.secretArgs[4], tokenRef);
    expect(afterTyped.secretArgs[2], isNot(apiRef));
    expect(secrets.resolve(apiRef), isNull);
    expect(secrets.resolve(afterTyped.secretArgs[2]), 'typed-value');

    // Removing the flag and its placeholder drops the stored secret.
    await runtime.saveMcpServer(
      scope: 'global',
      config: draft('cli', ['server.js']),
    );
    expect(stored('cli').secretArgs, isEmpty);
    expect(secrets.resolve(tokenRef), isNull);

    // A changed program drops the old secret and refuses a leftover placeholder.
    await expectLater(
      runtime.saveMcpServer(
        scope: 'global',
        config: draft('program', ['other.js', '--api-key', '<secret>']),
      ),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          isNot(anyOf(contains('program-value'), contains('mcp-secret://'))),
        ),
      ),
    );
    expect(
      stored('program').secretArgs,
      {2: programRef},
      reason: 'a refused save writes nothing',
    );
    await runtime.saveMcpServer(
      scope: 'global',
      config: draft('program', ['other.js', '--api-key', 'fresh-value']),
    );
    final changed = stored('program');
    expect(secrets.resolve(programRef), isNull);
    expect(secrets.resolve(changed.secretArgs[2]), 'fresh-value');

    // A brand-new server's placeholder finds no stored secret: it is refused
    // instead of saved as a value.
    await expectLater(
      runtime.saveMcpServer(
        scope: 'global',
        config: draft('fresh', ['server.js', '--api-key', '<secret>']),
      ),
      throwsFormatException,
    );
    expect(
      ((jsonDecode(
        File('${home.path}/mcp_config.json').readAsStringSync(),
      ) as Map)['mcpServers'] as Map).containsKey('fresh'),
      isFalse,
    );
  });

  test('Test resolves a stored secret argument and never sends a placeholder '
      'without it', () async {
    final manager = _CapturingMcpRuntimeManager();
    final runtime = LocalWorkspaceRuntimeService(
      sanadHomePath: home.path,
      mcpRuntimeManager: manager,
    );
    final secrets = McpSecretStore(homeDirectoryPath: home.path);
    final ref = await secrets.put('stored-argument');
    await File('${home.path}/mcp_config.json').writeAsString(
      jsonEncode({
        'mcpServers': {
          'cli': {
            'transport': 'stdio',
            'authType': 'none',
            'command': 'node',
            'args': ['server.js', '--api-key', '<secret>'],
            'secretArgs': {'2': ref},
          },
        },
      }),
    );

    await runtime.inspectMcpDraft(
      serverName: 'cli',
      scope: 'global',
      draftConfig: {
        'transport': 'stdio',
        'authType': 'none',
        'command': 'node',
        'args': ['server.js', '--api-key', '<secret>'],
      },
    );
    expect(manager.capturedConfig, isNotNull);
    expect(settings.resolveArguments(manager.capturedConfig!), [
      'server.js',
      '--api-key',
      'stored-argument',
    ]);

    manager.capturedConfig = null;
    await expectLater(
      runtime.inspectMcpDraft(
        serverName: 'cli',
        scope: 'global',
        draftConfig: {
          'transport': 'stdio',
          'authType': 'none',
          'command': 'node',
          'args': ['other.js', '--api-key', '<secret>'],
        },
      ),
      throwsFormatException,
    );
    expect(
      manager.capturedConfig,
      isNull,
      reason: 'a changed program sends neither the old secret nor the placeholder',
    );

    await expectLater(
      runtime.inspectMcpDraft(
        serverName: 'fresh',
        scope: 'global',
        draftConfig: {
          'transport': 'stdio',
          'authType': 'none',
          'command': 'node',
          'args': ['server.js', '--api-key', '<secret>'],
        },
      ),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          isNot(anyOf(contains('stored-argument'), contains('mcp-secret://'))),
        ),
      ),
    );
    expect(manager.capturedConfig, isNull);

    await runtime.inspectMcpDraft(
      serverName: 'cli',
      scope: 'global',
      draftConfig: {
        'transport': 'stdio',
        'authType': 'none',
        'command': 'node',
        'args': ['server.js', '--api-key', 'typed-value'],
      },
    );
    expect(settings.resolveArguments(manager.capturedConfig!), [
      'server.js',
      '--api-key',
      'typed-value',
    ]);
  });

  test('equal-form secret arguments bind through Save and Test in either '
      'form, mixed duplicates keep order, empties drop, prefix flags refuse',
      () async {
    final manager = _CapturingMcpRuntimeManager();
    final runtime = LocalWorkspaceRuntimeService(
      sanadHomePath: home.path,
      mcpRuntimeManager: manager,
    );
    final secrets = McpSecretStore(homeDirectoryPath: home.path);
    final apiRef = await secrets.put('api-value');
    final firstRef = await secrets.put('first-value');
    final secondRef = await secrets.put('second-value');
    final prefixRef = await secrets.put('prefix-value');
    await File('${home.path}/mcp_config.json').writeAsString(
      jsonEncode({
        'mcpServers': {
          'cli': {
            'transport': 'stdio',
            'authType': 'none',
            'command': 'node',
            'args': ['server.js', '--api-key', '<secret>'],
            'secretArgs': {'2': apiRef},
          },
          'repeat': {
            'transport': 'stdio',
            'authType': 'none',
            'command': 'node',
            'args': ['server.js', '--api-key=<secret>', '--api-key', '<secret>'],
            'secretArgs': {'1': firstRef, '3': secondRef},
          },
          'prefix': {
            'transport': 'stdio',
            'authType': 'none',
            'command': 'node',
            'args': ['server.js', '--api-key', '<secret>'],
            'secretArgs': {'2': prefixRef},
          },
        },
      }),
    );
    McpServerConfig stored(String name) => McpServerConfig.fromJson(
      ((jsonDecode(File('${home.path}/mcp_config.json').readAsStringSync())
                  as Map)['mcpServers']
              as Map)[name]
          as Map<String, dynamic>,
    );
    Map<String, dynamic> draft(String name, List<String> args) => {
      'name': name,
      'transport': 'stdio',
      'authType': 'none',
      'command': 'node',
      'args': args,
    };

    // Test in the inline form resolves the stored space-form secret.
    await runtime.inspectMcpDraft(
      serverName: 'cli',
      scope: 'global',
      draftConfig: draft('cli', ['server.js', '--api-key=<secret>']),
    );
    expect(settings.resolveArguments(manager.capturedConfig!), [
      'server.js',
      '--api-key=api-value',
    ]);

    // Save switches the stored form without losing the secret, both ways.
    await runtime.saveMcpServer(
      scope: 'global',
      config: draft('cli', ['server.js', '--api-key=<secret>']),
    );
    expect(stored('cli').args, ['server.js', '--api-key=<secret>']);
    expect(stored('cli').secretArgs, {1: apiRef});
    expect(settings.resolveArguments(stored('cli')), [
      'server.js',
      '--api-key=api-value',
    ]);
    await runtime.saveMcpServer(
      scope: 'global',
      config: draft('cli', ['server.js', '--api-key', '<secret>']),
    );
    expect(stored('cli').secretArgs, {2: apiRef});

    // Duplicate flags in mixed forms keep their order across the switch.
    await runtime.saveMcpServer(
      scope: 'global',
      config: draft('repeat', [
        'server.js',
        '--api-key',
        '<secret>',
        '--api-key=<secret>',
      ]),
    );
    expect(stored('repeat').secretArgs, {2: firstRef, 3: secondRef});
    expect(settings.resolveArguments(stored('repeat')), [
      'server.js',
      '--api-key',
      'first-value',
      '--api-key=second-value',
    ]);

    // A newly typed inline value is vaulted and drops the old reference.
    await runtime.saveMcpServer(
      scope: 'global',
      config: draft('cli', ['server.js', '--api-key=typed-value']),
    );
    final typed = stored('cli');
    expect(typed.args, ['server.js', '--api-key=<secret>']);
    expect(secrets.resolve(apiRef), isNull);
    expect(secrets.resolve(typed.secretArgs[1]), 'typed-value');
    final typedRef = typed.secretArgs[1];

    // An empty value in either form drops the stored secret, never refuses.
    await runtime.saveMcpServer(
      scope: 'global',
      config: draft('cli', ['server.js', '--api-key', '']),
    );
    expect(stored('cli').args, ['server.js', '--api-key', '']);
    expect(stored('cli').secretArgs, isEmpty);
    expect(secrets.resolve(typedRef), isNull);
    await runtime.saveMcpServer(
      scope: 'global',
      config: draft('cli', ['server.js', '--api-key=']),
    );
    expect(stored('cli').secretArgs, isEmpty);

    // A flag that merely starts with a stored flag's name is another flag:
    // its placeholder is refused by index and nothing is written.
    String? message;
    try {
      await runtime.saveMcpServer(
        scope: 'global',
        config: draft('prefix', ['server.js', '--api-key-extra=<secret>']),
      );
    } on FormatException catch (error) {
      message = error.message.toString();
    }
    expect(message, contains('argument 1'));
    expect(message, isNot(contains('--api-key-extra')));
    expect(stored('prefix').secretArgs, {2: prefixRef});
    expect(secrets.resolve(prefixRef), 'prefix-value');

    // A brand-new inline placeholder is refused, never saved as a value.
    manager.capturedConfig = null;
    await expectLater(
      runtime.inspectMcpDraft(
        serverName: 'fresh2',
        scope: 'global',
        draftConfig: draft('fresh2', ['server.js', '--api-key=<secret>']),
      ),
      throwsFormatException,
    );
    expect(manager.capturedConfig, isNull);
    await expectLater(
      runtime.saveMcpServer(
        scope: 'global',
        config: draft('fresh2', ['server.js', '--api-key=<secret>']),
      ),
      throwsFormatException,
    );
    final servers =
        (jsonDecode(File('${home.path}/mcp_config.json').readAsStringSync())
                as Map)['mcpServers']
            as Map;
    expect(servers.containsKey('fresh2'), isFalse);
  });

  test('legacy migration vaults a --flag=value secret argument', () async {
    await File('${home.path}/mcp_config.json').writeAsString(
      jsonEncode({
        'mcpServers': {
          'stdio': {
            'command': 'node',
            'args': ['server', '--api-key=plain=value with spaces', '--token='],
          },
        },
      }),
    );
    final first = await settings.readUserMcpConfigDocument();
    expect(jsonEncode(first), isNot(contains('plain=value with spaces')));
    final stdio = settings
        .parseMcpServersDocument(first)
        .singleWhere((server) => server.name == 'stdio');
    expect(stdio.args, ['server', '--api-key=<secret>', '--token=']);
    expect(settings.resolveArguments(stdio), [
      'server',
      '--api-key=plain=value with spaces',
      '--token=',
    ]);
  });

  test('program-starting commands keep secrets only for identical arguments',
      () async {
    final manager = _CapturingMcpRuntimeManager();
    final runtime = LocalWorkspaceRuntimeService(
      sanadHomePath: home.path,
      mcpRuntimeManager: manager,
    );
    final secrets = McpSecretStore(homeDirectoryPath: home.path);
    final dockerRef = await secrets.put('docker-value');
    final ownRef = await secrets.put('own-value');
    await File('${home.path}/mcp_config.json').writeAsString(
      jsonEncode({
        'mcpServers': {
          'dockercli': {
            'transport': 'stdio',
            'authType': 'none',
            'command': 'docker',
            'args': ['run', '-i', 'org/a', '--api-key', '<secret>'],
            'secretArgs': {'4': dockerRef},
          },
          'own': {
            'transport': 'stdio',
            'authType': 'none',
            'command': 'myserver',
            'args': ['serve', '--api-key', '<secret>'],
            'secretArgs': {'2': ownRef},
          },
        },
      }),
    );
    McpServerConfig stored(String name) => McpServerConfig.fromJson(
      ((jsonDecode(File('${home.path}/mcp_config.json').readAsStringSync())
                  as Map)['mcpServers']
              as Map)[name]
          as Map<String, dynamic>,
    );
    Map<String, dynamic> draft(
      String name,
      String command,
      List<String> args, {
      bool secret = false,
    }) => {
      'name': name,
      'transport': 'stdio',
      'authType': 'none',
      'command': command,
      'args': args,
      if (secret)
        '_secretMutations': {
          'secret_env': {'API_TOKEN': 'value-1'},
        },
    };

    // Identical docker arguments keep the secret for Test; another image
    // drops it, so the placeholder is refused and nothing is sent.
    await runtime.inspectMcpDraft(
      serverName: 'dockercli',
      scope: 'global',
      draftConfig: draft('dockercli', 'docker', [
        'run',
        '-i',
        'org/a',
        '--api-key',
        '<secret>',
      ]),
    );
    expect(settings.resolveArguments(manager.capturedConfig!), [
      'run',
      '-i',
      'org/a',
      '--api-key',
      'docker-value',
    ]);
    manager.capturedConfig = null;
    await expectLater(
      runtime.inspectMcpDraft(
        serverName: 'dockercli',
        scope: 'global',
        draftConfig: draft('dockercli', 'docker', [
          'run',
          '-i',
          'org/b',
          '--api-key',
          '<secret>',
        ]),
      ),
      throwsFormatException,
    );
    expect(manager.capturedConfig, isNull);
    await expectLater(
      runtime.saveMcpServer(
        scope: 'global',
        config: draft('dockercli', 'docker', [
          'run',
          '-i',
          'org/b',
          '--api-key',
          '<secret>',
        ]),
      ),
      throwsFormatException,
    );
    expect(stored('dockercli').secretArgs, {4: dockerRef});
    expect(secrets.resolve(dockerRef), 'docker-value');
    await runtime.saveMcpServer(
      scope: 'global',
      config: draft('dockercli', 'docker', [
        'run',
        '-i',
        'org/b',
        '--api-key',
        'docker-fresh',
      ]),
    );
    expect(secrets.resolve(dockerRef), isNull);
    expect(
      secrets.resolve(stored('dockercli').secretArgs[4]),
      'docker-fresh',
    );

    // An ordinary own binary is unchanged: a later argument edit keeps it.
    await runtime.saveMcpServer(
      scope: 'global',
      config: draft('own', 'myserver', [
        'serve',
        '--verbose',
        '--api-key',
        '<secret>',
      ]),
    );
    expect(stored('own').secretArgs, {3: ownRef});

    // Every program-starting command: only the identical list keeps secrets.
    final wrapperCommands = [
      'docker',
      'podman',
      'sh',
      'bash',
      'zsh',
      'env',
      'cmd',
      'powershell',
      'pwsh',
      '/usr/bin/env',
      'env.exe',
      'DOCKER',
      'PWSH',
    ];
    for (var w = 0; w < wrapperCommands.length; w++) {
      final command = wrapperCommands[w];
      final name = 'wrap-w$w';
      final reason = command;
      await runtime.saveMcpServer(
        scope: 'global',
        config: draft(name, command, ['prog-a', '--port', '1'], secret: true),
      );
      expect(
        stored(name).secretEnv,
        contains('API_TOKEN'),
        reason: reason,
      );
      await runtime.inspectMcpDraft(
        serverName: name,
        scope: 'global',
        draftConfig: draft(name, command, ['prog-a', '--port', '1']),
      );
      expect(
        manager.environment?['API_TOKEN'],
        'value-1',
        reason: 'identical arguments keep secrets: $reason',
      );
      await runtime.inspectMcpDraft(
        serverName: name,
        scope: 'global',
        draftConfig: draft(name, command, ['prog-a', '--port', '2']),
      );
      expect(
        manager.environment,
        isEmpty,
        reason: 'any change drops secrets: $reason',
      );
      await runtime.saveMcpServer(
        scope: 'global',
        config: draft(name, command, ['prog-a', '--port', '2']),
      );
      expect(
        stored(name).secretEnv,
        isEmpty,
        reason: 'Save drops secrets on any change: $reason',
      );
    }
  });

  test('bind guards stale secret indexes and never echoes a value', () {
    McpServerConfig config(
      List<String> args, {
      Map<int, String> secretArgs = const {},
    }) =>
        McpServerConfig(
          name: 'x',
          command: 'node',
          args: args,
          secretArgs: secretArgs,
        );
    String refusal(McpServerConfig draft, {McpServerConfig? stored}) {
      try {
        bindMcpSecretArguments(draft, stored: stored);
      } on FormatException catch (error) {
        return error.message.toString();
      }
      fail('an unmatched placeholder must be refused');
    }

    // Stale keys beyond the stored list (and negative) are ignored, not a
    // RangeError, and never reach the bound draft.
    final stored = config(
      ['server.js', '--api-key', '<secret>'],
      secretArgs: {2: 'ref-a', 9: 'ref-stale', -3: 'ref-negative'},
    );
    final bound = bindMcpSecretArguments(
      config(['server.js', '--api-key', '<secret>']),
      stored: stored,
    );
    expect(bound.secretArgs, {2: 'ref-a'});

    // A stale index cannot satisfy a positional placeholder either.
    final stalePositional = config(
      ['server.js'],
      secretArgs: {7: 'ref-stale'},
    );
    expect(
      refusal(
        config(['server.js', '<secret>']),
        stored: stalePositional,
      ),
      contains('argument 1'),
    );

    // A bare known flag form is named.
    expect(
      refusal(config(['server.js', '--api-key', '<secret>'])),
      contains('--api-key'),
    );
    // An inline form has an "=" value: named by argument index only, and
    // neither the flag token nor any value in it is echoed.
    final inline = refusal(config(['server.js', '--api-key=<secret>']));
    expect(inline, contains('argument 1'));
    expect(inline, isNot(contains('--api-key')));
    // A pasted value after "=" before a placeholder is never echoed.
    final pasted = refusal(
      config(['server.js', '--other=pasted-value', '<secret>']),
    );
    expect(pasted, contains('argument 2'));
    expect(pasted, isNot(contains('pasted-value')));
    // A single-dash attached token is not a known flag form: by index only.
    final attached = refusal(config(['server.js', '-pattached', '<secret>']));
    expect(attached, contains('argument 2'));
    expect(attached, isNot(contains('attached')));
    // A positional placeholder is named by its index.
    expect(
      refusal(config(['server.js', '<secret>'])),
      contains('argument 1'),
    );
  });

  test('an inline stored secret belongs only to its own flag, never to a '
      'bare flag before it or a positional argument', () async {
    final manager = _CapturingMcpRuntimeManager();
    final runtime = LocalWorkspaceRuntimeService(
      sanadHomePath: home.path,
      mcpRuntimeManager: manager,
    );
    final secrets = McpSecretStore(homeDirectoryPath: home.path);
    final stealRef = await secrets.put('steal-value');
    final positionalRef = await secrets.put('positional-value');
    await File('${home.path}/mcp_config.json').writeAsString(
      jsonEncode({
        'mcpServers': {
          'steal': {
            'transport': 'stdio',
            'authType': 'none',
            'command': 'node',
            'args': ['server.js', '--verbose', '--api-key=<secret>'],
            'secretArgs': {'2': stealRef},
          },
          'positional': {
            'transport': 'stdio',
            'authType': 'none',
            'command': 'node',
            'args': ['server.js', '--api-key=<secret>'],
            'secretArgs': {'1': positionalRef},
          },
        },
      }),
    );
    McpServerConfig stored(String name) => McpServerConfig.fromJson(
      ((jsonDecode(File('${home.path}/mcp_config.json').readAsStringSync())
                  as Map)['mcpServers']
              as Map)[name]
          as Map<String, dynamic>,
    );
    Map<String, dynamic> draft(String name, List<String> args) => {
      'name': name,
      'transport': 'stdio',
      'authType': 'none',
      'command': 'node',
      'args': args,
    };

    // Positive control: the inline flag itself still binds its secret.
    await runtime.inspectMcpDraft(
      serverName: 'steal',
      scope: 'global',
      draftConfig: draft('steal', [
        'server.js',
        '--verbose',
        '--api-key=<secret>',
      ]),
    );
    expect(settings.resolveArguments(manager.capturedConfig!), [
      'server.js',
      '--verbose',
      '--api-key=steal-value',
    ]);

    // Blocker 1: a bare flag before the inline flag must not steal its ref.
    manager.capturedConfig = null;
    await expectLater(
      runtime.inspectMcpDraft(
        serverName: 'steal',
        scope: 'global',
        draftConfig: draft('steal', ['server.js', '--verbose', '<secret>']),
      ),
      throwsFormatException,
    );
    expect(manager.capturedConfig, isNull);
    await expectLater(
      runtime.saveMcpServer(
        scope: 'global',
        config: draft('steal', ['server.js', '--verbose', '<secret>']),
      ),
      throwsFormatException,
    );
    expect(stored('steal').secretArgs, {2: stealRef});
    expect(secrets.resolve(stealRef), 'steal-value');

    // Blocker 2: deleting the inline flag name must not rebind its ref as a
    // positional argument.
    manager.capturedConfig = null;
    await expectLater(
      runtime.inspectMcpDraft(
        serverName: 'positional',
        scope: 'global',
        draftConfig: draft('positional', ['server.js', '<secret>']),
      ),
      throwsFormatException,
    );
    expect(manager.capturedConfig, isNull);
    await expectLater(
      runtime.saveMcpServer(
        scope: 'global',
        config: draft('positional', ['server.js', '<secret>']),
      ),
      throwsFormatException,
    );
    expect(stored('positional').secretArgs, {1: positionalRef});
    expect(secrets.resolve(positionalRef), 'positional-value');
  });

  test('a recognised secret argument is vaulted before the document reaches '
      'the file', () async {
    await settings.saveUserMcpConfigDocument({
      'mcpServers': {
        'cli': {
          'command': 'node',
          'args': [
            'server.js',
            '--api-key',
            'file-canary-value',
            '--token=inline-canary-value',
          ],
        },
      },
    });
    final raw = await File('${home.path}/mcp_config.json').readAsString();
    expect(raw, isNot(contains('file-canary-value')));
    expect(raw, isNot(contains('inline-canary-value')));
    expect(raw, contains('<secret>'));
    final document = await settings.readUserMcpConfigDocument();
    final cli = settings
        .parseMcpServersDocument(document)
        .singleWhere((server) => server.name == 'cli');
    expect(settings.resolveArguments(cli), [
      'server.js',
      '--api-key',
      'file-canary-value',
      '--token=inline-canary-value',
    ]);
  });

  test('migration honours inline ownership when a bare flag is inserted '
      'before an inline secret', () async {
    final manager = _CapturingMcpRuntimeManager();
    final runtime = LocalWorkspaceRuntimeService(
      sanadHomePath: home.path,
      mcpRuntimeManager: manager,
    );
    final secrets = McpSecretStore(homeDirectoryPath: home.path);
    final ref = await secrets.put('api-value');
    await File('${home.path}/mcp_config.json').writeAsString(
      jsonEncode({
        'mcpServers': {
          'cli': {
            'transport': 'stdio',
            'authType': 'none',
            'command': 'node',
            'args': ['server.js', '--api-key=<secret>'],
            'secretArgs': {'1': ref},
          },
        },
      }),
    );
    McpServerConfig stored() => McpServerConfig.fromJson(
      ((jsonDecode(File('${home.path}/mcp_config.json').readAsStringSync())
                  as Map)['mcpServers']
              as Map)['cli']
          as Map<String, dynamic>,
    );
    final edited = [
      'server.js',
      '--token',
      '--api-key=<secret>',
    ];
    await runtime.inspectMcpDraft(
      serverName: 'cli',
      scope: 'global',
      draftConfig: {
        'transport': 'stdio',
        'authType': 'none',
        'command': 'node',
        'args': edited,
      },
    );
    expect(settings.resolveArguments(manager.capturedConfig!), [
      'server.js',
      '--token',
      '--api-key=api-value',
    ]);
    await runtime.saveMcpServer(
      scope: 'global',
      config: {
        'name': 'cli',
        'transport': 'stdio',
        'authType': 'none',
        'command': 'node',
        'args': edited,
      },
    );
    expect(stored().args, edited);
    expect(stored().secretArgs, {2: ref});
    expect(secrets.resolve(ref), 'api-value');
    expect(settings.resolveArguments(stored()), [
      'server.js',
      '--token',
      '--api-key=api-value',
    ]);
    final raw = await File('${home.path}/mcp_config.json').readAsString();
    expect(raw, isNot(contains('api-value')));
  });

  test(
    'adjacent credential flags never leave the second value in settings',
    () async {
      final args = [
        'server.js',
        '--token',
        '--api-key',
        'adjacent-canary-value',
      ];
      final draft = McpServerConfig(
        name: 'cli',
        command: 'node',
        transport: McpTransportType.stdio,
        args: args,
      );
      expect(redactMcpSecretArgumentValues(args), [
        'server.js',
        '--token',
        '--api-key',
        '<secret>',
      ]);
      await settings.saveUserMcpConfigDocument(
        settings.encodeMcpServersDocument([draft]),
      );
      final raw = await File('${home.path}/mcp_config.json').readAsString();
      expect(raw, isNot(contains('adjacent-canary-value')));
      final server = (await settings.readUserMcpServers()).single;
      expect(server.secretArgs.keys, [3]);
      expect(settings.resolveArguments(server), args);
    },
  );

  test(
    'npx direct and versioned Node targets bind the complete invocation',
    () {
      for (final target in ['node', 'node@22']) {
        String? identity(String script) => executedMcpProgram(
          McpServerConfig(
            name: 'cli',
            command: 'npx',
            args: [target, script, '--api-key', '<secret>'],
          ),
        );
        expect(
          identity('first.js'),
          isNot(identity('second.js')),
          reason: target,
        );
      }
    },
  );

  test('a nested launcher behind a launcher makes the whole list the '
      'identity', () async {
    final manager = _CapturingMcpRuntimeManager();
    final runtime = LocalWorkspaceRuntimeService(
      sanadHomePath: home.path,
      mcpRuntimeManager: manager,
    );
    final secrets = McpSecretStore(homeDirectoryPath: home.path);
    final ref = await secrets.put('nested-value');
    await File('${home.path}/mcp_config.json').writeAsString(
      jsonEncode({
        'mcpServers': {
          'nested': {
            'transport': 'stdio',
            'authType': 'none',
            'command': 'npx',
            'args': ['-y', 'pkg-a', 'node', 'script-a.js', '--api-key', '<secret>'],
            'secretArgs': {'5': ref},
          },
        },
      }),
    );
    McpServerConfig stored() => McpServerConfig.fromJson(
      ((jsonDecode(File('${home.path}/mcp_config.json').readAsStringSync())
                  as Map)['mcpServers']
              as Map)['nested']
          as Map<String, dynamic>,
    );
    Map<String, dynamic> draft(String script) => {
      'name': 'nested',
      'transport': 'stdio',
      'authType': 'none',
      'command': 'npx',
      'args': ['-y', 'pkg-a', 'node', script, '--api-key', '<secret>'],
    };
    await runtime.inspectMcpDraft(
      serverName: 'nested',
      scope: 'global',
      draftConfig: draft('script-a.js'),
    );
    expect(settings.resolveArguments(manager.capturedConfig!), [
      '-y',
      'pkg-a',
      'node',
      'script-a.js',
      '--api-key',
      'nested-value',
    ]);
    manager.capturedConfig = null;
    await expectLater(
      runtime.inspectMcpDraft(
        serverName: 'nested',
        scope: 'global',
        draftConfig: draft('script-b.js'),
      ),
      throwsFormatException,
    );
    expect(manager.capturedConfig, isNull);
    await expectLater(
      runtime.saveMcpServer(scope: 'global', config: draft('script-b.js')),
      throwsFormatException,
    );
    expect(stored().secretArgs, {5: ref});
    expect(secrets.resolve(ref), 'nested-value');
  });

  test('error sanitizing and launch failures never carry argument values',
      () async {
    final cleaned = sanitizeMcpError(
      'ProcessException: --api-key canary-one --token=canary-two end',
    );
    expect(cleaned, isNot(contains('canary-one')));
    expect(cleaned, isNot(contains('canary-two')));
    expect(cleaned, contains('--api-key'));
    Object? error;
    try {
      await StrictStdioClientTransport.start(
        command: 'sanad-definitely-missing-binary',
        arguments: const ['--api-key', 'launch-canary-value'],
        environment: const {},
      );
    } catch (caught) {
      error = caught;
    }
    expect(error, isA<ProcessException>());
    expect(error.toString(), isNot(contains('launch-canary-value')));
    expect(error.toString(), isNot(contains('--api-key')));
  });

  test('draft inspection keeps entered credentials transient', () async {
    final manager = _CapturingMcpRuntimeManager();
    final runtime = LocalWorkspaceRuntimeService(
      sanadHomePath: home.path,
      mcpRuntimeManager: manager,
    );

    final result = await runtime.inspectMcpDraft(
      serverName: 'draft',
      scope: 'global',
      draftConfig: {
        'url': 'https://example.test/mcp',
        'transport': 'streamableHttp',
        'authType': 'bearer',
      },
      secretMutations: {
        'bearer_token': 'transient-token',
        'secret_headers': {'X-Key': 'transient-header'},
      },
    );

    expect(result['success'], isTrue);
    expect(manager.headers?['Authorization'], 'Bearer transient-token');
    expect(manager.headers?['X-Key'], 'transient-header');
    expect(File('${home.path}/mcp_secrets.json').existsSync(), isFalse);
    expect(File('${home.path}/mcp_config.json').existsSync(), isFalse);
  });

  test('Test Connection sends a stored credential only for the same connector '
      'identity', () async {
    final manager = _CapturingMcpRuntimeManager();
    final runtime = LocalWorkspaceRuntimeService(
      sanadHomePath: home.path,
      mcpRuntimeManager: manager,
    );
    final accessRef = await McpSecretStore(
      homeDirectoryPath: home.path,
    ).put('stored-access');
    await File('${home.path}/mcp_config.json').writeAsString(
      jsonEncode({
        'mcpServers': {
          'oauth74': {
            'url': 'https://example.test/mcp',
            'transport': 'streamableHttp',
            'authType': 'oauth',
            'oauth': {
              'clientId': 'client-74',
              'tokenUrl': 'https://auth.example/token',
              'resourceUrl': 'https://example.test/mcp',
              'accessTokenRef': accessRef,
            },
          },
        },
      }),
    );

    await runtime.inspectMcpDraft(
      serverName: 'oauth74',
      scope: 'global',
      draftConfig: {
        'url': 'https://other.example/mcp',
        'transport': 'streamableHttp',
        'authType': 'oauth',
      },
    );
    expect(manager.headers?['Authorization'], isNull);

    await runtime.inspectMcpDraft(
      serverName: 'oauth74',
      scope: 'global',
      draftConfig: {
        'url': 'https://example.test/mcp',
        'transport': 'streamableHttp',
        'authType': 'oauth',
      },
    );
    expect(manager.headers?['Authorization'], 'Bearer stored-access');

    // Same origin is not the same connector: the stored address is exact.
    await runtime.inspectMcpDraft(
      serverName: 'oauth74',
      scope: 'global',
      draftConfig: {
        'url': 'https://example.test/other',
        'transport': 'streamableHttp',
        'authType': 'oauth',
      },
    );
    expect(manager.headers?['Authorization'], isNull);
  });

  test('Test Connection contacts no other address with the saved sign-in',
      () async {
    final requests = <String>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      requests.add(
        '${request.method} ${request.uri.path} '
        'authorization=${request.headers.value('authorization')}',
      );
      request.response.statusCode = HttpStatus.unauthorized;
      await request.response.close();
    });
    final accessRef = await McpSecretStore(
      homeDirectoryPath: home.path,
    ).put('stored-access');
    await File('${home.path}/mcp_config.json').writeAsString(
      jsonEncode({
        'mcpServers': {
          'oauth74b': {
            'url': 'http://127.0.0.1:59080/mcp',
            'transport': 'streamableHttp',
            'authType': 'oauth',
            'oauth': {
              'clientId': 'old-client-74',
              'authUrl': 'http://127.0.0.1:59080/authorize',
              'tokenUrl': 'http://127.0.0.1:59080/token',
              'resourceUrl': 'http://127.0.0.1:59080/mcp',
              'accessTokenRef': accessRef,
            },
          },
        },
      }),
    );
    final manager = McpRuntimeManager(settingsStore: settings);
    addTearDown(manager.dispose);
    final runtime = LocalWorkspaceRuntimeService(
      sanadHomePath: home.path,
      mcpRuntimeManager: manager,
    );

    final result = await runtime.inspectMcpDraft(
      serverName: 'oauth74b',
      scope: 'global',
      draftConfig: {
        'url': 'http://127.0.0.1:${server.port}/mcp',
        'transport': 'streamableHttp',
        'authType': 'oauth',
        'oauth': {
          'clientId': 'old-client-74',
          'authUrl': 'http://127.0.0.1:59080/authorize',
          'tokenUrl': 'http://127.0.0.1:59080/token',
        },
      },
    );

    expect(result['success'], isFalse);
    expect(result['auth_state'], 'authorization_required');
    expect(
      requests,
      isEmpty,
      reason: 'a request would carry the old token, client id or endpoints',
    );
  });

  test('Test Connection refuses a pasted vault reference on an existing and '
      'a new name', () async {
    final manager = _CapturingMcpRuntimeManager();
    final runtime = LocalWorkspaceRuntimeService(
      sanadHomePath: home.path,
      mcpRuntimeManager: manager,
    );
    final accessRef = await McpSecretStore(
      homeDirectoryPath: home.path,
    ).put('stored-access');
    await File('${home.path}/mcp_config.json').writeAsString(
      jsonEncode({
        'mcpServers': {
          'oauth74': {
            'url': 'https://example.test/mcp',
            'transport': 'streamableHttp',
            'authType': 'oauth',
            'oauth': {'accessTokenRef': accessRef},
          },
        },
      }),
    );

    for (final name in ['oauth74', 'new-oauth74']) {
      await expectLater(
        runtime.inspectMcpDraft(
          serverName: name,
          scope: 'global',
          draftConfig: {
            'url': 'https://example.test/mcp',
            'transport': 'streamableHttp',
            'authType': 'oauth',
            'oauth': {'accessTokenRef': accessRef},
          },
        ),
        throwsA(isA<FormatException>()),
        reason: name,
      );
    }
    // Nothing was probed, so no stored credential was resolved or sent.
    expect(manager.headers, isNull);
  });

  group('import and Advanced JSON codec', () {
    const codec = McpConfigCodec();

    test(
      'accepts supported roots and reports aliases and unsupported fields',
      () {
        final wrapped = codec.previewImport(
          jsonEncode({
            'mcpServers': {
              'remote': {
                'url': 'https://example.test/mcp',
                'type': 'sse',
                'vendorOption': true,
              },
            },
          }),
        );
        expect(wrapped.servers.single.transport, McpTransportType.sse);
        expect(
          wrapped.warnings,
          contains('remote.type was normalized to transport.'),
        );
        expect(wrapped.unsupportedFields, contains('remote.vendorOption'));

        final bare = codec.previewImport(
          jsonEncode({
            'local': {
              'command': 'node',
              'args': ['server.js'],
            },
          }),
        );
        expect(bare.servers.single.name, 'local');

        final single = codec.previewImport(
          jsonEncode({'name': 'named', 'url': 'https://example.test/mcp'}),
        );
        expect(single.servers.single.name, 'named');
      },
    );

    test(
      'rejects duplicates, contradictions, inline credentials, and oversized input',
      () {
        expect(
          () => codec.previewImport(
            '{"mcpServers":{"Demo":{"url":"https://example.test"},"demo":{"url":"https://example.test"}}}',
          ),
          throwsFormatException,
        );
        expect(
          () => codec.previewImport(
            '{"mcpServers":{"bad":{"command":"node","url":"https://example.test"}}}',
          ),
          throwsFormatException,
        );
        expect(
          () => codec.previewImport(
            '{"name":"bad","url":"https://example.test","accessToken":"secret"}',
          ),
          throwsFormatException,
        );
        expect(
          () => codec.previewImport(
            List.filled(McpConfigCodec.maxInputBytes + 1, ' ').join(),
          ),
          throwsFormatException,
        );
      },
    );

    test(
      'Advanced JSON is single-server scoped and produces stable preview parity',
      () {
        final current = McpServerConfig(
          name: 'demo',
          serverUrl: 'https://example.test/mcp',
        );
        final input = jsonEncode({
          'mcpServers': {
            'demo': {
              'url': 'https://example.test/v2',
              'transport': 'streamableHttp',
            },
          },
        });
        final first = codec.previewAdvanced(
          serverName: 'demo',
          current: current,
          input: input,
        );
        final second = codec.previewAdvanced(
          serverName: 'demo',
          current: current,
          input: input,
        );
        expect(first.revision, second.revision);
        expect(first.servers.single.serverUrl, 'https://example.test/v2');
        expect(first.diff.map((entry) => entry['field']), contains('url'));
        expect(
          () => codec.previewAdvanced(
            serverName: 'other',
            current: current,
            input: input,
          ),
          throwsFormatException,
        );
      },
    );
  });

  test('advanced preview redacts secret argument values in config and diff',
      () {
    const codec = McpConfigCodec();
    final current = McpServerConfig(
      name: 'demo',
      transport: McpTransportType.stdio,
      command: 'node',
      args: const ['server.js', '--api-key', '<secret>'],
      secretArgs: const {2: 'mcp-secret://argument'},
    );
    final input = jsonEncode({
      'mcpServers': {
        'demo': {
          'command': 'node',
          'args': [
            'server.js',
            '--api-key',
            'preview-canary-value',
            '--token=inline-canary-value',
          ],
        },
      },
    });
    final preview = codec.previewAdvanced(
      serverName: 'demo',
      current: current,
      input: input,
    );
    final whole = jsonEncode(preview.toJson());
    expect(whole, isNot(contains('preview-canary-value')));
    expect(whole, isNot(contains('inline-canary-value')));
    expect(whole, contains('<secret>'));
    // The raw input still parses for the commit path inside the daemon.
    expect(
      codec.previewImport(input).servers.single.args,
      contains('preview-canary-value'),
    );
  });

  test('codec enforces header policy and bounded redacted export', () {
    const codec = McpConfigCodec();
    expect(
      () => codec.validateHeaderName('Authorization'),
      throwsFormatException,
    );
    expect(() => codec.validateHeaderName('X-Tenant'), returnsNormally);
    final config = McpServerConfig(
      name: 'secure',
      transport: McpTransportType.stdio,
      command: 'node',
      args: const ['server.js', '--api-key', '<secret>'],
      secretArgs: const {2: 'mcp-secret://argument'},
      authType: McpAuthType.customHeaders,
      secretHeaders: const {'X-Key': 'mcp-secret://header'},
    );
    final exported = codec.exportServers([config]);
    expect(exported, isNot(contains('mcp-secret://')));
    expect(exported, isNot(contains('X-Key')));
    expect(exported, isNot(contains('secretArgs')));
    expect(codec.previewImport(exported).unsupportedFields, isEmpty);
  });
}
