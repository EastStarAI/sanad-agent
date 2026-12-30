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

  test('changing the program refuses stored env and argument secrets until '
      're-entered', () async {
    final manager = _CapturingMcpRuntimeManager();
    final runtime = LocalWorkspaceRuntimeService(
      sanadHomePath: home.path,
      mcpRuntimeManager: manager,
    );
    final secrets = McpSecretStore(homeDirectoryPath: home.path);
    Matcher refusal(String label) =>
        throwsA(isA<McpSecretArgumentRequiredException>().having(
          (error) => error.message,
          're-entry message',
          'A secret value for $label is required; enter it again.',
        ));
    Future<McpServerConfig> stored(String name) async =>
        (await settings.readUserMcpServers())
            .singleWhere((server) => server.name == name);

    // Environment secret: a description-only edit keeps it, a program
    // change refuses Test and Save until a new value is entered.
    await runtime.saveMcpServer(scope: 'global', config: {
      'name': 'envcli',
      'transport': 'stdio',
      'command': 'myserver',
      'args': ['serve'],
      '_secretMutations': {'secret_env': {'API_TOKEN': 'env-value-1'}},
    });
    final envRef = (await stored('envcli')).secretEnv['API_TOKEN'];
    expect(secrets.resolve(envRef), 'env-value-1');
    await runtime.saveMcpServer(scope: 'global', config: {
      'name': 'envcli',
      'description': 'Updated',
      'transport': 'stdio',
      'command': 'myserver',
      'args': ['serve'],
    });
    expect((await stored('envcli')).secretEnv['API_TOKEN'], envRef);

    final changedEnv = {
      'name': 'envcli',
      'transport': 'stdio',
      'command': 'otherserver',
      'args': ['serve'],
    };
    manager.capturedConfig = null;
    await expectLater(
      runtime.inspectMcpDraft(
        serverName: 'envcli',
        scope: 'global',
        draftConfig: changedEnv,
      ),
      refusal('API_TOKEN'),
    );
    expect(manager.capturedConfig, isNull);
    await expectLater(
      runtime.saveMcpServer(scope: 'global', config: changedEnv),
      refusal('API_TOKEN'),
    );
    expect((await stored('envcli')).command, 'myserver');
    expect(secrets.resolve(envRef), 'env-value-1');

    await runtime.inspectMcpDraft(
      serverName: 'envcli',
      scope: 'global',
      draftConfig: changedEnv,
      secretMutations: {'secret_env': {'API_TOKEN': 'env-value-2'}},
    );
    expect(manager.environment?['API_TOKEN'], 'env-value-2');
    await runtime.saveMcpServer(scope: 'global', config: {
      ...changedEnv,
      '_secretMutations': {'secret_env': {'API_TOKEN': 'env-value-2'}},
    });
    expect(
      secrets.resolve((await stored('envcli')).secretEnv['API_TOKEN']),
      'env-value-2',
    );

    // Argument secret: same refusal for a cleared value and for the
    // placeholder, naming the flag; a typed fresh value saves.
    await runtime.saveMcpServer(scope: 'global', config: {
      'name': 'argcli',
      'transport': 'stdio',
      'command': 'myserver',
      'args': ['serve', '--api-key', 'arg-value-1'],
    });
    final argRef = (await stored('argcli')).secretArgs[2];
    expect(secrets.resolve(argRef), 'arg-value-1');
    await runtime.saveMcpServer(scope: 'global', config: {
      'name': 'argcli',
      'description': 'Updated',
      'transport': 'stdio',
      'command': 'myserver',
      'args': ['serve', '--api-key', '<secret>'],
    });
    expect((await stored('argcli')).secretArgs[2], argRef);

    for (final changedArgs in [
      ['serve', '--api-key'],
      ['serve', '--api-key', '<secret>'],
    ]) {
      final changed = {
        'name': 'argcli',
        'transport': 'stdio',
        'command': 'otherserver',
        'args': changedArgs,
      };
      manager.capturedConfig = null;
      await expectLater(
        runtime.inspectMcpDraft(
          serverName: 'argcli',
          scope: 'global',
          draftConfig: changed,
        ),
        refusal('--api-key'),
      );
      expect(manager.capturedConfig, isNull);
      await expectLater(
        runtime.saveMcpServer(scope: 'global', config: changed),
        refusal('--api-key'),
      );
      expect((await stored('argcli')).command, 'myserver');
      expect(secrets.resolve(argRef), 'arg-value-1');
    }

    await runtime.saveMcpServer(scope: 'global', config: {
      'name': 'argcli',
      'transport': 'stdio',
      'command': 'otherserver',
      'args': ['serve', '--api-key', 'arg-value-2'],
    });
    final changedArg = await stored('argcli');
    expect(secrets.resolve(argRef), isNull);
    expect(secrets.resolve(changedArg.secretArgs[2]), 'arg-value-2');
  });

  test('a removed stored env secret and a flag shifted into a cleared '
      'argument slot', () async {
    final manager = _CapturingMcpRuntimeManager();
    final runtime = LocalWorkspaceRuntimeService(
      sanadHomePath: home.path,
      mcpRuntimeManager: manager,
    );
    final secrets = McpSecretStore(homeDirectoryPath: home.path);
    Matcher refusal(String label) =>
        throwsA(isA<McpSecretArgumentRequiredException>().having(
          (error) => error.message,
          're-entry message',
          'A secret value for $label is required; enter it again.',
        ));
    Future<McpServerConfig> stored(String name) async =>
        (await settings.readUserMcpServers())
            .singleWhere((server) => server.name == name);

    // Deleting the stored env row after a program change is an explicit
    // removal: Test and Save go on without the secret. An empty plain
    // env value is not a replacement and still refuses.
    await runtime.saveMcpServer(scope: 'global', config: {
      'name': 'envcli',
      'transport': 'stdio',
      'command': 'myserver',
      'args': ['serve'],
      '_secretMutations': {'secret_env': {'API_TOKEN': 'env-value-1'}},
    });
    final envRef = (await stored('envcli')).secretEnv['API_TOKEN'];
    final changedEnv = {
      'name': 'envcli',
      'transport': 'stdio',
      'command': 'otherserver',
      'args': ['serve'],
    };
    await expectLater(
      runtime.inspectMcpDraft(
        serverName: 'envcli',
        scope: 'global',
        draftConfig: {...changedEnv, 'env': {'API_TOKEN': ''}},
      ),
      refusal('API_TOKEN'),
    );
    await runtime.inspectMcpDraft(
      serverName: 'envcli',
      scope: 'global',
      draftConfig: changedEnv,
      secretMutations: {'remove_secret_env': ['API_TOKEN']},
    );
    expect(manager.capturedConfig, isNotNull);
    expect(manager.environment, isEmpty);
    await runtime.saveMcpServer(scope: 'global', config: {
      ...changedEnv,
      '_secretMutations': {'remove_secret_env': ['API_TOKEN']},
    });
    expect((await stored('envcli')).secretEnv, isEmpty);
    expect(secrets.resolve(envRef), isNull);

    // A cleared argument secret keeps its slot: an empty slot, a
    // following ordinary flag, or a following secret flag shifted into
    // the slot is never taken as the value; each refuses naming the flag
    // and writes nothing.
    await runtime.saveMcpServer(scope: 'global', config: {
      'name': 'argcli',
      'transport': 'stdio',
      'command': 'myserver',
      'args': ['serve', '--api-key', 'arg-value-1', '--verbose'],
    });
    final argRef = (await stored('argcli')).secretArgs[2];
    expect(secrets.resolve(argRef), 'arg-value-1');
    for (final (changedArgs, expectedMessage) in [
      (
        ['serve', '--api-key', '', '--verbose'],
        'A secret value for --api-key is required; enter it again.',
      ),
      (
        ['serve', '--api-key', '--verbose'],
        'A secret value for --api-key is required; '
            'enter it again as --api-key=<value>.',
      ),
    ]) {
      final changed = {
        'name': 'argcli',
        'transport': 'stdio',
        'command': 'otherserver',
        'args': changedArgs,
      };
      final expected = throwsA(
        isA<McpSecretArgumentRequiredException>().having(
          (error) => error.message,
          're-entry message',
          expectedMessage,
        ),
      );
      manager.capturedConfig = null;
      await expectLater(
        runtime.inspectMcpDraft(
          serverName: 'argcli',
          scope: 'global',
          draftConfig: changed,
        ),
        expected,
      );
      expect(manager.capturedConfig, isNull);
      await expectLater(
        runtime.saveMcpServer(scope: 'global', config: changed),
        expected,
      );
      expect((await stored('argcli')).command, 'myserver');
      expect(secrets.resolve(argRef), 'arg-value-1');
      expect(
        settings.resolveArguments(await stored('argcli')),
        ['serve', '--api-key', 'arg-value-1', '--verbose'],
      );
    }

    await runtime.saveMcpServer(scope: 'global', config: {
      'name': 'twoflag',
      'transport': 'stdio',
      'command': 'myserver',
      'args': ['x', '--api-key', 'key-value-1', '--token', 'token-value-1'],
    });
    final tokenRef = (await stored('twoflag')).secretArgs[4];
    manager.capturedConfig = null;
    await expectLater(
      runtime.inspectMcpDraft(
        serverName: 'twoflag',
        scope: 'global',
        draftConfig: {
          'name': 'twoflag',
          'transport': 'stdio',
          'command': 'otherserver',
          'args': ['x', '--api-key', '--token'],
        },
      ),
      throwsA(
        isA<McpSecretArgumentRequiredException>().having(
          (error) => error.message,
          're-entry message',
          'A secret value for --api-key is required; '
              'enter it again as --api-key=<value>.',
        ),
      ),
    );
    expect(manager.capturedConfig, isNull);
    expect(secrets.resolve(tokenRef), 'token-value-1');
  });

  test('a stored argument secret follows its flag when other arguments '
      'move, and a dash value must be written inline', () async {
    final manager = _CapturingMcpRuntimeManager();
    final runtime = LocalWorkspaceRuntimeService(
      sanadHomePath: home.path,
      mcpRuntimeManager: manager,
    );
    final secrets = McpSecretStore(homeDirectoryPath: home.path);
    Future<McpServerConfig> stored(String name) async =>
        (await settings.readUserMcpServers())
            .singleWhere((server) => server.name == name);
    Map<String, dynamic> draft(
      String name,
      String command,
      List<String> args,
    ) => {
      'name': name,
      'transport': 'stdio',
      'command': command,
      'args': args,
    };
    Matcher refusal(String message, {bool dash = false}) =>
        throwsA(
          isA<McpSecretArgumentRequiredException>()
              .having((error) => error.message, 're-entry message', message)
              .having(
                (error) => error.writtenAsFlagValue,
                'inline guidance',
                dash,
              ),
        );
    const generic = 'A secret value for --api-key is required; '
        'enter it again.';
    const dashMessage =
        'A secret value for --api-key is required; '
        'enter it again as --api-key=<value>.';

    await runtime.saveMcpServer(
      scope: 'global',
      config: draft('argcli', 'myserver', [
        'serve',
        '--api-key',
        'arg-value-1',
        '--verbose',
      ]),
    );
    final argRef = (await stored('argcli')).secretArgs[2];
    expect(secrets.resolve(argRef), 'arg-value-1');

    // Removing or moving the argument before the flag does not detach
    // the secret from its flag: still refused, naming --api-key.
    for (final changedArgs in [
      ['--api-key'],
      ['--api-key', ''],
      ['--verbose', '--api-key'],
      ['--api-key', '<secret>', '--verbose'],
    ]) {
      final changed = draft('argcli', 'otherserver', changedArgs);
      manager.capturedConfig = null;
      await expectLater(
        runtime.inspectMcpDraft(
          serverName: 'argcli',
          scope: 'global',
          draftConfig: changed,
        ),
        refusal(generic),
      );
      expect(manager.capturedConfig, isNull);
      await expectLater(
        runtime.saveMcpServer(scope: 'global', config: changed),
        refusal(generic),
      );
      expect((await stored('argcli')).command, 'myserver');
      expect(secrets.resolve(argRef), 'arg-value-1');
    }

    // Removing the flag itself removes its secret.
    await runtime.saveMcpServer(
      scope: 'global',
      config: draft('argcli', 'otherserver', ['--verbose']),
    );
    expect((await stored('argcli')).secretArgs, isEmpty);
    expect(secrets.resolve(argRef), isNull);

    // A fresh value at the moved flag saves; a dash-leading replacement
    // written inline is explicit and saves, in either stored form.
    await runtime.saveMcpServer(
      scope: 'global',
      config: draft('argcli', 'myserver', [
        'serve',
        '--api-key',
        'arg-value-2',
      ]),
    );
    await runtime.saveMcpServer(
      scope: 'global',
      config: draft('argcli', 'otherserver', ['--api-key=-example']),
    );
    expect(
      secrets.resolve((await stored('argcli')).secretArgs[0]),
      '-example',
    );
    await expectLater(
      runtime.saveMcpServer(
        scope: 'global',
        config: draft('argcli', 'thirdserver', [
          '--api-key',
          '-example',
        ]),
      ),
      refusal(dashMessage, dash: true),
    );
    expect((await stored('argcli')).command, 'otherserver');
    await runtime.saveMcpServer(
      scope: 'global',
      config: draft('argcli', 'thirdserver', ['--api-key', 'fresh-value']),
    );
    expect(
      secrets.resolve((await stored('argcli')).secretArgs[1]),
      'fresh-value',
    );
  });

  test('switching a local connector to remote drops its local secrets '
      'without asking', () async {
    final manager = _CapturingMcpRuntimeManager();
    final runtime = LocalWorkspaceRuntimeService(
      sanadHomePath: home.path,
      mcpRuntimeManager: manager,
    );
    await runtime.saveMcpServer(scope: 'global', config: {
      'name': 'switchcli',
      'transport': 'stdio',
      'command': 'myserver',
      'args': ['serve', '--api-key', 'arg-value-1'],
      '_secretMutations': {'secret_env': {'API_TOKEN': 'env-value-1'}},
    });
    final remote = {
      'name': 'switchcli',
      'transport': 'streamableHttp',
      'authType': 'none',
      'url': 'https://example.test/mcp',
    };
    await runtime.inspectMcpDraft(
      serverName: 'switchcli',
      scope: 'global',
      draftConfig: remote,
    );
    expect(manager.capturedConfig, isNotNull);
    await runtime.saveMcpServer(scope: 'global', config: remote);
    final storedRemote = (await settings.readUserMcpServers()).single;
    expect(storedRemote.transport, McpTransportType.streamableHttp);
    expect(storedRemote.secretEnv, isEmpty);
    expect(storedRemote.secretArgs, isEmpty);
  });

  test('a launcher argument edit refuses stored environment credentials '
      'until re-entered', () async {
    final manager = _CapturingMcpRuntimeManager();
    final runtime = LocalWorkspaceRuntimeService(
      sanadHomePath: home.path,
      mcpRuntimeManager: manager,
    );
    final original = {
      'name': 'cli',
      'transport': 'stdio',
      'command': 'npx',
      'args': ['pkg@1'],
    };
    await runtime.saveMcpServer(scope: 'global', config: {
      ...original,
      '_secretMutations': {'secret_env': {'API_TOKEN': 'value-1'}},
    });
    final saved = (await settings.readUserMcpServers()).single;
    final ref = saved.secretEnv['API_TOKEN'];
    final secrets = McpSecretStore(homeDirectoryPath: home.path);
    expect(secrets.resolve(ref), 'value-1');
    await runtime.inspectMcpDraft(scope: 'global', serverName: 'cli', draftConfig: original);
    expect(manager.environment?['API_TOKEN'], 'value-1');

    final changed = {...original, 'args': ['pkg@2']};
    final refusal = throwsA(isA<McpSecretArgumentRequiredException>().having(
      (error) => error.message,
      're-entry message',
      'A secret value for API_TOKEN is required; enter it again.',
    ));
    manager.capturedConfig = null;
    await expectLater(
      runtime.inspectMcpDraft(scope: 'global', serverName: 'cli', draftConfig: changed),
      refusal,
    );
    expect(manager.capturedConfig, isNull);
    await expectLater(
      runtime.saveMcpServer(scope: 'global', config: changed),
      refusal,
    );
    final storedAfterRefusal = (await settings.readUserMcpServers()).single;
    expect(storedAfterRefusal.args, ['pkg@1']);
    expect(storedAfterRefusal.secretEnv['API_TOKEN'], ref);
    expect(secrets.resolve(ref), 'value-1');
    await runtime.saveMcpServer(scope: 'global', config: {
      ...changed,
      '_secretMutations': {'secret_env': {'API_TOKEN': 'value-2'}},
    });
    final storedAfterSave = (await settings.readUserMcpServers()).single;
    expect(storedAfterSave.args, ['pkg@2']);
    expect(secrets.resolve(storedAfterSave.secretEnv['API_TOKEN']), 'value-2');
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
            'command': 'myserver',
            'args': ['server.js', '--api-key', '<secret>', '--token', '<secret>'],
            'secretArgs': {'2': apiRef, '4': tokenRef},
          },
          'repeat': {
            'transport': 'stdio',
            'authType': 'none',
            'command': 'myserver',
            'args': ['server.js', '--api-key', '<secret>', '--api-key', '<secret>'],
            'secretArgs': {'2': firstRef, '4': secondRef},
          },
          'positional': {
            'transport': 'stdio',
            'authType': 'none',
            'command': 'myserver',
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
      'command': 'myserver',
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
        config: {
          ...draft('program', ['other.js', '--api-key', '<secret>']),
          'command': 'node',
        },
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
      config: {
        ...draft('program', ['other.js', '--api-key', 'fresh-value']),
        'command': 'node',
      },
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
            'command': 'myserver',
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
        'command': 'myserver',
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
          'command': 'other-server',
          'args': ['server.js', '--api-key', '<secret>'],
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
          'command': 'myserver',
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
        'command': 'myserver',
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
            'command': 'myserver',
            'args': ['server.js', '--api-key', '<secret>'],
            'secretArgs': {'2': apiRef},
          },
          'repeat': {
            'transport': 'stdio',
            'authType': 'none',
            'command': 'myserver',
            'args': ['server.js', '--api-key=<secret>', '--api-key', '<secret>'],
            'secretArgs': {'1': firstRef, '3': secondRef},
          },
          'prefix': {
            'transport': 'stdio',
            'authType': 'none',
            'command': 'myserver',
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
      'command': 'myserver',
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
      manager.capturedConfig = null;
      final refusal = throwsA(isA<McpSecretArgumentRequiredException>().having(
        (error) => error.message,
        're-entry message',
        'A secret value for API_TOKEN is required; enter it again.',
      ));
      await expectLater(
        runtime.inspectMcpDraft(
          serverName: name,
          scope: 'global',
          draftConfig: draft(name, command, ['prog-a', '--port', '2']),
        ),
        refusal,
        reason: 'any change refuses secrets: $reason',
      );
      expect(manager.capturedConfig, isNull, reason: reason);
      await expectLater(
        runtime.saveMcpServer(
          scope: 'global',
          config: draft(name, command, ['prog-a', '--port', '2']),
        ),
        refusal,
      );
      expect(
        stored(name).secretEnv,
        contains('API_TOKEN'),
        reason: 'a refused Save writes nothing: $reason',
      );
      expect(stored(name).args, ['prog-a', '--port', '1'], reason: reason);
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
            'command': 'myserver',
            'args': ['server.js', '--verbose', '--api-key=<secret>'],
            'secretArgs': {'2': stealRef},
          },
          'positional': {
            'transport': 'stdio',
            'authType': 'none',
            'command': 'myserver',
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
      'command': 'myserver',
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
          'command': 'myserver',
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
            'command': 'myserver',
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
        'command': 'myserver',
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
        'command': 'myserver',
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

  test('launcher edits require the key again, but description edits keep it', () async {
    final manager = _CapturingMcpRuntimeManager();
    final runtime = LocalWorkspaceRuntimeService(
      sanadHomePath: home.path,
      mcpRuntimeManager: manager,
    );
    final rows = <(String, List<String>, List<String>)>[
      ('npx', ['tsx', 'first.ts'], ['tsx', 'second.ts']),
      ('npx', ['node', 'first.js'], ['node', 'second.js']),
      ('npx', ['node@22', 'first.js'], ['node@22', 'second.js']),
      ('npx', ['-y', 'pkg@1', '--port', '1'], ['-y', 'pkg@1', '--port', '2']),
      ('npx', ['pkg@1'], ['pkg@2']),
      ('uvx', ['pkg', 'one'], ['pkg', 'two']),
      ('bunx', ['pkg', 'one'], ['pkg', 'two']),
      ('pnpm', ['dlx', 'pkg', 'one'], ['dlx', 'pkg', 'two']),
      ('node', ['server.js', 'one'], ['server.js', 'two']),
      ('python3.12', ['-m', 'server', 'one'], ['-m', 'server', 'two']),
    ];
    for (final (index, (command, original, changed)) in rows.indexed) {
      final name = 'launcher-$index';
      final value = 'launcher-canary-$index';
      Map<String, dynamic> draft(List<String> args, {String? description, String key = '<secret>'}) => {
        'name': name,
        'description': ?description,
        'transport': 'stdio',
        'command': command,
        'args': [...args, '--api-key', key],
      };
      await runtime.saveMcpServer(scope: 'global', config: draft(original, key: value));
      Future<McpServerConfig> stored() async => (await settings.readUserMcpServers())
          .singleWhere((server) => server.name == name);
      final refs = (await stored()).secretArgs;
      expect(refs, hasLength(1));
      await runtime.saveMcpServer(scope: 'global', config: draft(original, description: 'Updated'));
      expect((await stored()).description, 'Updated');
      expect((await stored()).secretArgs, refs);
      await runtime.inspectMcpDraft(serverName: name, scope: 'global', draftConfig: draft(original));
      expect(settings.resolveArguments(manager.capturedConfig!), [...original, '--api-key', value]);

      final refusal = throwsA(isA<McpSecretArgumentRequiredException>().having(
        (error) => error.message,
        're-entry message',
        'A secret value for --api-key is required; enter it again.',
      ));
      manager.capturedConfig = null;
      await expectLater(
        runtime.inspectMcpDraft(serverName: name, scope: 'global', draftConfig: draft(changed)),
        refusal,
        reason: '$command $original',
      );
      expect(manager.capturedConfig, isNull);
      await expectLater(runtime.saveMcpServer(scope: 'global', config: draft(changed)), refusal);
      expect((await stored()).secretArgs, refs);
      expect(settings.resolveArguments(await stored()), [...original, '--api-key', value]);
    }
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
