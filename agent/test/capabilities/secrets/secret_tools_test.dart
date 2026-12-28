import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/permissions/workspace_policy.dart';
import 'package:sanad_agent/capabilities/runtime/interactive_user_input.dart';
import 'package:sanad_agent/capabilities/secrets/secret_acquisition.dart';
import 'package:sanad_agent/capabilities/secrets/user_secret_vault.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/tools/system/secret_tools.dart';
import 'package:sanad_agent/capabilities/tools/system/shell_execute_tool.dart';
import 'package:sanad_agent/core/auth/secret_vault.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/secrets_redactor.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/core/sanad_home/sanad_home_bootstrap.dart';
import 'package:sanad_agent/engine/tool_concurrency_evaluator.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_checkpoint_store.dart';
import 'package:test/test.dart';

import '../../support/memory_agent_secret_store.dart';
import '../../support/memory_workspace_policy_store.dart';

/// The one secret tool (Task 947): request, list, save and delete through
/// `system_secrets`, with no value ever reaching a model-visible surface.
void main() {
  const secretValue = 'dummy-flow-secret-84';
  const sessionId = 'secret-tools-session';

  late Directory root;
  late Directory home;
  late Directory workspace;
  late SecretVaults vaults;
  late UserSecretVault userSecrets;
  late PlatformRuntimeBridge bridge;
  late _RecordingCheckpointStore checkpoints;
  late List<GatewayResponse> events;

  setUp(() async {
    root = Directory(
      Directory.systemTemp
          .createTempSync('sanad-secret-tools')
          .resolveSymbolicLinksSync(),
    );
    home = Directory('${root.path}/home')..createSync();
    workspace = Directory('${root.path}/workspace')..createSync();
    setSanadHomeOverride(home.path);
    await SanadHomeBootstrap.identity().prepare();
    vaults = await SecretVaults.open(store: MemoryAgentSecretStore());
    userSecrets = UserSecretVault(vaults: () => vaults);
    bridge = PlatformRuntimeBridge(
      secretAcquisition: SecretAcquisition(vault: userSecrets),
    );
    events = [];
    bridge.attachResponseSink(events.add);
    checkpoints = _RecordingCheckpointStore();
  });

  tearDown(() async {
    await SecretVaults.closeAll();
    setSanadHomeOverride(null);
    root.deleteSync(recursive: true);
  });

  ToolContext context({
    bool owner = true,
    String toolCallId = 'call-secret',
    Directory? ws,
  }) => ToolContext(
    sessionId: sessionId,
    toolCallId: toolCallId,
    metadata: {
      CommandAuthority.payloadKey:
          (owner ? CommandAuthority.owner : CommandAuthority.unverified).value,
      if (ws != null)
        'workspace': {'id': ws.path, 'name': 'workspace', 'path': ws.path},
    },
  );

  SystemSecretsTool tool({
    PlatformRuntimeBridge? permissionBridge,
    PermissionManager? permissionManager,
    UserSecretVault? vault,
    String? workspacePath,
    bool withoutWorkspace = false,
  }) => SystemSecretsTool(
    userInput: InteractiveUserInput(
      bridge: bridge,
      checkpointStore: () => checkpoints,
    ),
    permissionManager:
        permissionManager ??
        PermissionManager(
          policyStore: MemoryWorkspacePolicyStore(),
          platformRuntimeBridge: permissionBridge ?? bridge,
          checkpointStore: checkpoints,
        ),
    userSecrets: vault ?? userSecrets,
    workspacePath: withoutWorkspace ? null : (workspacePath ?? workspace.path),
  );

  Map<String, dynamic> permissionRequest() {
    final event = events.firstWhere(
      (event) =>
          event.message.metadata?['canonical_event_type'] ==
          CanonicalEventTypes.toolPermissionRequest,
    );
    return Map<String, dynamic>.from(
      event.message.metadata!['canonical_payload'] as Map,
    );
  }

  Future<void> answer(Map<String, dynamic> body) async {
    final request = permissionRequest();
    final outcome = await bridge.handlePermissionResponse(
      CanonicalEvent(
        type: CanonicalEventTypes.toolPermissionResponse,
        sessionId: sessionId,
        payload: {
          'request_id': request['request_id'],
          'session_id': sessionId,
          CommandAuthority.payloadKey: CommandAuthority.owner.value,
          ...body,
        },
      ),
    );
    expect(outcome.isSuccess, isTrue, reason: outcome.errorMessage);
  }

  Future<void> untilPrompted() async {
    for (var i = 0; i < 100 && events.isEmpty; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  const requestArgs = {
    'action': 'request',
    'reason': 'Connect to the demo database',
    'fields': [
      {'name': 'DEMO_DB_PASSWORD', 'label': 'Password'},
    ],
  };

  test(
    'request, store and inject a secret without any value reaching the model',
    () async {
      final pending = tool().executeResult(requestArgs, context: context());
      await untilPrompted();

      final request = permissionRequest();
      // The pending form keeps the Plan 84 tool name for existing Clients.
      expect(request['tool_name'], SecretToolNames.request);
      expect(request['fields'], [
        {
          'name': 'DEMO_DB_PASSWORD',
          'label': 'Password',
          'masked': true,
          'required': true,
        },
      ]);
      expect(checkpoints.saved.single.toolName, SecretToolNames.request);

      await answer({
        'allowed': true,
        SecretAcquisition.valuesKey: {'DEMO_DB_PASSWORD': secretValue},
      });
      final result = await pending;

      expect(result.isError, isFalse);
      expect(jsonDecode(result.displayText), {
        'status': 'stored',
        'secrets': ['DEMO_DB_PASSWORD'],
        'usage': isA<String>(),
      });
      expect(
        checkpoints.deleted,
        isEmpty,
        reason:
            'an answered wait stays until its tool result transaction deletes '
            'the checkpoint',
      );
      expect(
        jsonEncode(checkpoints.saved.map((c) => c.toRow()).toList()),
        isNot(contains(secretValue)),
      );

      final shell =
          await ShellExecuteTool(
            workspacePath: workspace.path,
            userSecrets: userSecrets,
          ).executeResult({
            'command':
                r'printf "%s" "$DEMO_DB_PASSWORD" > used.txt; echo "$DEMO_DB_PASSWORD"',
            'description': 'use password',
            'secrets': ['DEMO_DB_PASSWORD'],
          }, context: context());
      expect(
        File('${workspace.path}/used.txt').readAsStringSync(),
        secretValue,
      );
      expect(shell.displayText, isNot(contains(secretValue)));
      expect(shell.displayText, contains('[REDACTED:DEMO_DB_PASSWORD]'));

      final everyEvent = jsonEncode([
        for (final event in events) event.message.metadata,
      ]);
      expect(everyEvent, isNot(contains(secretValue)));
    },
    skip: Platform.isWindows ? 'uses a POSIX shell' : false,
  );

  test('a skip returns a clean skipped result and stores nothing', () async {
    final pending = tool().executeResult(requestArgs, context: context());
    await untilPrompted();
    await answer({'allowed': false, 'decision': 'deny'});
    final result = await pending;
    expect(result.isError, isFalse);
    expect(jsonDecode(result.displayText)['status'], 'skipped');
    expect(userSecrets.names(), isEmpty);
  });

  test('a non-owner turn is refused without prompting', () async {
    for (final args in [
      requestArgs,
      {'action': 'list'},
      {'action': 'save', 'name': 'DEMO_A', 'value': secretValue},
      {
        'action': 'delete',
        'names': ['DEMO_A'],
      },
    ]) {
      final result = await tool().executeResult(
        args,
        context: context(owner: false),
      );
      expect(result.errorCode, ToolResultErrorCode.permissionDenied);
      expect(jsonEncode(result.displayText), isNot(contains(secretValue)));
    }
    expect(events, isEmpty);
    expect(checkpoints.saved, isEmpty);
  });

  test('invalid request fields are rejected before prompting', () async {
    for (final fields in [
      <Object>[],
      [
        {'name': 'PATH', 'label': 'Path'},
      ],
      [
        {'name': 'DEMO_A', 'label': 'A'},
        {'name': 'DEMO_A', 'label': 'A again'},
      ],
      [
        {'name': 'DEMO_A'},
      ],
    ]) {
      await expectLater(
        tool().executeResult({
          'action': 'request',
          'reason': 'r',
          'fields': fields,
        }, context: context()),
        throwsA(isA<FormatException>()),
        reason: '$fields',
      );
    }
    expect(events, isEmpty);
  });

  test('an unavailable vault fails without prompting', () async {
    final unavailable = tool(vault: UserSecretVault(vaults: () => null));
    final request = await unavailable.executeResult(
      requestArgs,
      context: context(),
    );
    expect(request.isError, isTrue);
    expect(jsonDecode(request.displayText)['status'], 'failed');
    final save = await unavailable.executeResult({
      'action': 'save',
      'name': 'DEMO_A',
      'value': secretValue,
    }, context: context());
    expect(save.isError, isTrue);
    expect(jsonEncode(save.displayText), isNot(contains(secretValue)));
    expect(events, isEmpty);
  });

  test('a stored name is announced as replaced in the prompt', () async {
    await userSecrets.store({'DEMO_DB_PASSWORD': 'dummy-old'});
    final pending = tool().executeResult(requestArgs, context: context());
    await untilPrompted();
    expect(permissionRequest()['replaces'], ['DEMO_DB_PASSWORD']);
    await answer({'allowed': false});
    await pending;
  });

  test('list returns names only, for the owner only', () async {
    await userSecrets.store({'DEMO_B': 'dummy-b', 'DEMO_A': 'dummy-a'});
    final decisions = _DecidingBridge();
    final listed = await tool(
      permissionBridge: decisions,
    ).executeResult({'action': 'list'}, context: context());
    expect(jsonDecode(listed.displayText), {
      'secrets': ['DEMO_A', 'DEMO_B'],
      'count': 2,
    });
    expect(listed.displayText, isNot(contains('dummy-')));
    expect(decisions.requests, isEmpty);

    final refused = await tool(
      permissionBridge: decisions,
    ).executeResult({'action': 'list'}, context: context(owner: false));
    expect(refused.errorCode, ToolResultErrorCode.permissionDenied);
  });

  group('save', () {
    late _DecidingBridge decisions;
    late SystemSecretsTool toolUnderTest;

    setUp(() {
      decisions = _DecidingBridge();
      toolUnderTest = tool(permissionBridge: decisions);
    });

    test(
      'approves a value_file card with name, file and replaces, then stores the stripped value',
      () async {
        await userSecrets.store({'DEMO_A': 'dummy-old'});
        final file = File('${workspace.path}/tmp-secret.txt')
          ..writeAsStringSync('new-dummy-secret\n');

        final result = await toolUnderTest.executeResult({
          'action': 'save',
          'name': 'DEMO_A',
          'value_file': 'tmp-secret.txt',
        }, context: context(ws: workspace));

        final payload = decisions.requests.single;
        expect(payload['tool_name'], 'system_secrets');
        expect(payload['tool']['display_name'], 'Save Secret');
        expect(payload['tool_input'], {
          'name': 'DEMO_A',
          'value_file': file.path,
          'replaces': ['DEMO_A'],
        });
        expect(
          payload['approval_key'],
          'system_secrets::save::name=DEMO_A::file=${file.path}',
        );
        expect(jsonEncode(payload), isNot(contains('new-dummy-secret')));
        expect(jsonEncode(payload), isNot(contains('dummy-old')));
        expect(jsonDecode(result.displayText), {
          'status': 'saved',
          'name': 'DEMO_A',
          'replaced': true,
        });
        expect(result.displayText, isNot(contains('new-dummy-secret')));
        expect(
          userSecrets.resolve(['DEMO_A']).values['DEMO_A'],
          'new-dummy-secret',
        );
      },
    );

    test(
      'saves by an absolute value_file in the system temporary folder with a workspace',
      () async {
        final temp = Directory.systemTemp.createTempSync('sanad-secret-value');
        addTearDown(() => temp.deleteSync(recursive: true));
        final file = File('${temp.path}/value.txt')
          ..writeAsStringSync('tmp-dummy-secret\n');
        final resolved = file.resolveSymbolicLinksSync();

        final result = await toolUnderTest.executeResult({
          'action': 'save',
          'name': 'DEMO_TMP',
          'value_file': file.path,
        }, context: context(ws: workspace));

        final payload = decisions.requests.single;
        expect(payload['tool_input'], {
          'name': 'DEMO_TMP',
          'value_file': resolved,
        });
        expect(
          payload['approval_key'],
          'system_secrets::save::name=DEMO_TMP::file=$resolved',
        );
        expect(jsonEncode(payload), isNot(contains('tmp-dummy-secret')));
        expect(jsonDecode(result.displayText), {
          'status': 'saved',
          'name': 'DEMO_TMP',
          'replaced': false,
        });
        expect(
          userSecrets.resolve(['DEMO_TMP']).values['DEMO_TMP'],
          'tmp-dummy-secret',
        );
      },
    );

    test(
      'saves by an absolute value_file in the system temporary folder without a workspace',
      () async {
        final temp = Directory.systemTemp.createTempSync('sanad-secret-value');
        addTearDown(() => temp.deleteSync(recursive: true));
        final file = File('${temp.path}/value.txt')
          ..writeAsStringSync('tmp-dummy-secret\n');
        final resolved = file.resolveSymbolicLinksSync();
        final noWorkspace = tool(
          permissionBridge: decisions,
          withoutWorkspace: true,
        );

        final result = await noWorkspace.executeResult({
          'action': 'save',
          'name': 'DEMO_NO_WS',
          'value_file': file.path,
        }, context: context());

        final payload = decisions.requests.single;
        expect(payload['tool_input'], {
          'name': 'DEMO_NO_WS',
          'value_file': resolved,
        });
        expect(
          payload['approval_key'],
          'system_secrets::save::name=DEMO_NO_WS::file=$resolved',
        );
        expect(jsonDecode(result.displayText), {
          'status': 'saved',
          'name': 'DEMO_NO_WS',
          'replaced': false,
        });
        expect(
          userSecrets.resolve(['DEMO_NO_WS']).values['DEMO_NO_WS'],
          'tmp-dummy-secret',
        );
      },
    );

    test('a relative value_file without a workspace is a clear error', () async {
      final noWorkspace = tool(
        permissionBridge: decisions,
        withoutWorkspace: true,
      );
      await expectLater(
        noWorkspace.executeResult({
          'action': 'save',
          'name': 'DEMO_A',
          'value_file': 'tmp.txt',
        }, context: context()),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('workspace'),
          ),
        ),
      );
      expect(decisions.requests, isEmpty);
    });

    test(
      'refuses a Sanad-owned file outside the workspace after resolving links',
      () async {
        final temp = Directory.systemTemp.createTempSync('sanad-secret-value');
        addTearDown(() => temp.deleteSync(recursive: true));
        final homeFile = File('${home.path}/state.txt')
          ..writeAsStringSync('dummy');
        final link = Link('${temp.path}/link.txt')
          ..createSync(homeFile.path);

        for (final subject in [
          toolUnderTest,
          tool(permissionBridge: decisions, withoutWorkspace: true),
        ]) {
          await expectLater(
            subject.executeResult({
              'action': 'save',
              'name': 'DEMO_A',
              'value_file': link.path,
            }, context: context(ws: workspace)),
            throwsA(
              isA<FormatException>().having(
                (error) => error.message,
                'message',
                contains('Sanad owns'),
              ),
            ),
            reason: link.path,
          );
        }
        expect(decisions.requests, isEmpty);
      },
    );

    test(
      'refuses a value_file that no longer resolves to the approved path after approval',
      () async {
        final temp = Directory.systemTemp.createTempSync('sanad-secret-swap');
        addTearDown(() => temp.deleteSync(recursive: true));
        final first = File('${temp.path}/first.txt')
          ..writeAsStringSync('dummy-first\n');
        final second = File('${temp.path}/second.txt')
          ..writeAsStringSync('dummy-second\n');
        final link = Link('${temp.path}/value.txt')..createSync(first.path);
        decisions.afterRecording = () {
          link.deleteSync();
          link.createSync(second.path);
        };

        await expectLater(
          toolUnderTest.executeResult({
            'action': 'save',
            'name': 'DEMO_SWAP',
            'value_file': link.path,
          }, context: context(ws: workspace)),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              contains('approved path'),
            ),
          ),
        );
        expect(decisions.requests, hasLength(1));
        expect(userSecrets.names(), isNot(contains('DEMO_SWAP')));
      },
    );

    test(
      'refuses a value_file that becomes Sanad-owned or non-regular after approval',
      () async {
        final temp = Directory.systemTemp.createTempSync('sanad-secret-swap');
        addTearDown(() => temp.deleteSync(recursive: true));
        Directory('${workspace.path}/.sanad').createSync();
        final sanadFile = File('${workspace.path}/.sanad/vault.txt')
          ..writeAsStringSync('dummy-sanad');

        final ownedSwap = File('${temp.path}/owned.txt')
          ..writeAsStringSync('dummy\n');
        decisions.afterRecording = () {
          ownedSwap.deleteSync();
          Link(ownedSwap.path).createSync(sanadFile.path);
        };
        await expectLater(
          toolUnderTest.executeResult({
            'action': 'save',
            'name': 'DEMO_OWNED',
            'value_file': ownedSwap.path,
          }, context: context(ws: workspace)),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              contains('Sanad owns'),
            ),
          ),
        );

        final dirSwap = File('${temp.path}/dir.txt')
          ..writeAsStringSync('dummy\n');
        decisions.afterRecording = () {
          dirSwap.deleteSync();
          Directory(dirSwap.path).createSync();
        };
        await expectLater(
          toolUnderTest.executeResult({
            'action': 'save',
            'name': 'DEMO_DIR',
            'value_file': dirSwap.path,
          }, context: context(ws: workspace)),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              contains('not a regular file'),
            ),
          ),
        );
        decisions.afterRecording = null;
        expect(decisions.requests, hasLength(2));
        expect(userSecrets.names(), isNot(contains('DEMO_OWNED')));
        expect(userSecrets.names(), isNot(contains('DEMO_DIR')));
      },
    );

    test(
      'refuses a value_file that grows beyond the limit after approval',
      () async {
        final temp = Directory.systemTemp.createTempSync('sanad-secret-swap');
        addTearDown(() => temp.deleteSync(recursive: true));
        final file = File('${temp.path}/grow.txt')
          ..writeAsStringSync('dummy\n');
        decisions.afterRecording = () {
          file.writeAsStringSync(
            'x' * (UserSecretVault.maxValueLength * 4 + 3),
          );
        };

        await expectLater(
          toolUnderTest.executeResult({
            'action': 'save',
            'name': 'DEMO_GROW',
            'value_file': file.path,
          }, context: context(ws: workspace)),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              contains('larger than'),
            ),
          ),
        );
        expect(decisions.requests, hasLength(1));
        expect(userSecrets.names(), isNot(contains('DEMO_GROW')));
      },
    );

    test(
      'inline value stays out of approval storage and a restored call fails clearly',
      () async {
        final result = await toolUnderTest.executeResult({
          'action': 'save',
          'name': 'DEMO_INLINE_STORAGE',
          'value': secretValue,
        }, context: context(ws: workspace));

        final payload = decisions.requests.single;
        final checkpoint = checkpoints.saved.singleWhere(
          (saved) => saved.requestId == payload['request_id'],
        );
        expect(jsonEncode(payload), isNot(contains(secretValue)));
        expect(jsonEncode(checkpoint.permissionPayload), isNot(contains(secretValue)));
        expect(jsonEncode(checkpoint.toolArguments), isNot(contains(secretValue)));
        expect(checkpoint.toolArguments, {
          'action': 'save',
          'name': 'DEMO_INLINE_STORAGE',
          'replaces': <String>[],
        });
        expect(payload['approval_key'], 'system_secrets::save::name=DEMO_INLINE_STORAGE');
        expect(jsonDecode(result.displayText)['status'], 'saved');

        await expectLater(
          toolUnderTest.executeResult(
            Map<String, dynamic>.from(checkpoint.toolArguments),
            context: context(ws: workspace),
          ),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              contains('call save again'),
            ),
          ),
        );
        expect(decisions.requests, hasLength(1));
        expect(userSecrets.names(), ['DEMO_INLINE_STORAGE']);
      },
    );

    test('strips only one trailing line break from a value file', () async {
      File(
        '${workspace.path}/two-lines.txt',
      ).writeAsStringSync('dummy-value\r\n');
      final result = await toolUnderTest.executeResult({
        'action': 'save',
        'name': 'DEMO_CRLF',
        'value_file': 'two-lines.txt',
      }, context: context(ws: workspace));
      expect(result.isError, isFalse);
      expect(
        userSecrets.resolve(['DEMO_CRLF']).values['DEMO_CRLF'],
        'dummy-value',
      );

      File(
        '${workspace.path}/kept-newline.txt',
      ).writeAsStringSync('dummy-value\n\n');
      final kept = await toolUnderTest.executeResult({
        'action': 'save',
        'name': 'DEMO_KEPT',
        'value_file': 'kept-newline.txt',
      }, context: context(ws: workspace));
      expect(kept.isError, isFalse);
      expect(
        userSecrets.resolve(['DEMO_KEPT']).values['DEMO_KEPT'],
        'dummy-value\n',
      );
    });

    test('an inline value never reaches the card or the result', () async {
      final result = await toolUnderTest.executeResult({
        'action': 'save',
        'name': 'DEMO_INLINE',
        'value': secretValue,
      }, context: context(ws: workspace));

      final payload = decisions.requests.single;
      expect(payload['tool']['display_name'], 'Save Secret');
      expect(payload['tool_input'], {'name': 'DEMO_INLINE'});
      expect(payload['approval_key'], 'system_secrets::save::name=DEMO_INLINE');
      expect(jsonEncode(payload), isNot(contains(secretValue)));
      expect(jsonDecode(result.displayText), {
        'status': 'saved',
        'name': 'DEMO_INLINE',
        'replaced': false,
      });
      expect(result.displayText, isNot(contains(secretValue)));
      expect(
        userSecrets.resolve(['DEMO_INLINE']).values['DEMO_INLINE'],
        secretValue,
      );
      final redacted = const SecretsRedactor().redact('echo $secretValue');
      expect(redacted, isNot(contains(secretValue)));
      expect(redacted, contains('[REDACTED:DEMO_INLINE]'));
    });

    test('needs exactly one value source and a valid bounded value', () async {
      for (final args in <Map<String, dynamic>>[
        {'action': 'save', 'name': 'DEMO_A'},
        {
          'action': 'save',
          'name': 'DEMO_A',
          'value': 'dummy',
          'value_file': 'tmp.txt',
        },
        {'action': 'save', 'name': 'PATH', 'value': 'dummy'},
        {'action': 'save', 'name': 'DEMO_A', 'value': ''},
        {
          'action': 'save',
          'name': 'DEMO_A',
          'value': 'x' * (UserSecretVault.maxValueLength + 1),
        },
        {'action': 'save', 'name': 'DEMO_A', 'value': '[REDACTED:DEMO_A]'},
      ]) {
        await expectLater(
          toolUnderTest.executeResult(args, context: context(ws: workspace)),
          throwsA(isA<FormatException>()),
          reason: '${args.keys}',
        );
      }
      expect(decisions.requests, isEmpty);
    });

    test(
      'refuses missing, non-regular, empty, large and Sanad-owned files before approval',
      () async {
        Directory('${workspace.path}/folder').createSync();
        File('${workspace.path}/empty.txt').writeAsStringSync('');
        File('${workspace.path}/blank.txt').writeAsStringSync('\n');
        File(
          '${workspace.path}/huge.txt',
        ).writeAsStringSync('x' * (UserSecretVault.maxValueLength * 4 + 3));
        Directory('${workspace.path}/.sanad').createSync();
        File('${workspace.path}/.sanad/vault.txt').writeAsStringSync('dummy');
        File('${root.path}/outside.txt').writeAsStringSync('dummy');
        File('${home.path}/state.txt').writeAsStringSync('dummy');

        Future<void> refuses(String path, {required String message}) async {
          await expectLater(
            toolUnderTest.executeResult({
              'action': 'save',
              'name': 'DEMO_A',
              'value_file': path,
            }, context: context(ws: workspace)),
            throwsA(
              isA<FormatException>().having(
                (error) => error.message,
                'message',
                contains(message),
              ),
            ),
            reason: path,
          );
        }

        await refuses('missing.txt', message: 'does not exist');
        await refuses('folder', message: 'not a regular file');
        await refuses('empty.txt', message: 'empty');
        await refuses('huge.txt', message: 'larger than');
        await refuses('.sanad/vault.txt', message: 'Sanad owns');
        await refuses('${home.path}/state.txt', message: 'Sanad owns');
        await refuses('.', message: 'not a regular file');
        expect(decisions.requests, isEmpty);

        // Content is read only after the approval: a file holding just a line
        // break turns empty then and is refused.
        await expectLater(
          toolUnderTest.executeResult({
            'action': 'save',
            'name': 'DEMO_A',
            'value_file': 'blank.txt',
          }, context: context(ws: workspace)),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              contains('empty'),
            ),
          ),
        );
        expect(decisions.requests, hasLength(1));
        expect(userSecrets.names(), isEmpty);
      },
    );

    test('a denial stores nothing and throws', () async {
      decisions.allow = false;
      await expectLater(
        toolUnderTest.executeResult({
          'action': 'save',
          'name': 'DEMO_A',
          'value': secretValue,
        }, context: context(ws: workspace)),
        throwsA(isA<ToolPermissionDeniedException>()),
      );
      expect(userSecrets.names(), isEmpty);
    });

    test(
      'a grant for one secret covers neither another name nor its delete',
      () async {
        decisions.scope = 'session';
        final toolWithManager = toolUnderTest;
        final ctx = context(ws: workspace);

        await toolWithManager.executeResult({
          'action': 'save',
          'name': 'DEMO_A',
          'value': 'dummy-a',
        }, context: ctx);
        expect(decisions.requests, hasLength(1));
        await toolWithManager.executeResult({
          'action': 'save',
          'name': 'DEMO_A',
          'value': 'dummy-a2',
        }, context: ctx);
        expect(decisions.requests, hasLength(1));

        await toolWithManager.executeResult({
          'action': 'save',
          'name': 'DEMO_B',
          'value': 'dummy-b',
        }, context: ctx);
        expect(decisions.requests, hasLength(2));
        await toolWithManager.executeResult({
          'action': 'delete',
          'names': ['DEMO_A'],
        }, context: ctx);
        expect(decisions.requests, hasLength(3));

        final keys = decisions.requests
            .map((request) => request['approval_key'])
            .toList();
        expect(keys, [
          'system_secrets::save::name=DEMO_A',
          'system_secrets::save::name=DEMO_B',
          'system_secrets::delete::names=DEMO_A',
        ]);
      },
    );

    test(
      'a full access workspace runs save and delete without a card; request still shows the form',
      () async {
        final store = MemoryWorkspacePolicyStore();
        await store.seed(
          workspace.path,
          const WorkspacePolicy(
            permissionMode: WorkspacePermissionMode.fullAccess,
          ),
        );
        final fullAccess = tool(
          permissionManager: PermissionManager(
            policyStore: store,
            platformRuntimeBridge: decisions,
            checkpointStore: checkpoints,
          ),
        );
        final ctx = context(ws: workspace);

        final saved = await fullAccess.executeResult({
          'action': 'save',
          'name': 'DEMO_A',
          'value': secretValue,
        }, context: ctx);
        expect(saved.isError, isFalse);
        expect(decisions.requests, isEmpty);

        final deleted = await fullAccess.executeResult({
          'action': 'delete',
          'names': ['DEMO_A'],
        }, context: ctx);
        expect(deleted.isError, isFalse);
        expect(decisions.requests, isEmpty);

        final pending = fullAccess.executeResult(
          requestArgs,
          context: context(ws: workspace),
        );
        await untilPrompted();
        expect(permissionRequest()['tool_name'], SecretToolNames.request);
        await answer({'allowed': false});
        expect(jsonDecode((await pending).displayText)['status'], 'skipped');
      },
    );
  });

  group('delete', () {
    late _DecidingBridge decisions;
    late SystemSecretsTool toolUnderTest;

    setUp(() async {
      await userSecrets.store({'DEMO_A': 'dummy-a', 'DEMO_B': 'dummy-b'});
      decisions = _DecidingBridge();
      toolUnderTest = tool(permissionBridge: decisions);
    });

    test('deletes the approved names and reports unknown ones', () async {
      final result = await toolUnderTest.executeResult({
        'action': 'delete',
        'names': ['DEMO_A', 'DEMO_GONE'],
      }, context: context(ws: workspace));
      final payload = decisions.requests.single;
      expect(payload['tool_name'], 'system_secrets');
      expect(payload['tool']['display_name'], 'Delete Secret');
      expect(payload['tool_input'], {
        'names': ['DEMO_A', 'DEMO_GONE'],
      });
      expect(
        payload['approval_key'],
        'system_secrets::delete::names=DEMO_A,DEMO_GONE',
      );
      expect(jsonDecode(result.displayText), {
        'status': 'deleted',
        'deleted': ['DEMO_A'],
        'not_found': ['DEMO_GONE'],
      });
      expect(userSecrets.names(), ['DEMO_B']);
    });

    test('a denial deletes nothing', () async {
      decisions.allow = false;
      await expectLater(
        toolUnderTest.executeResult({
          'action': 'delete',
          'names': ['DEMO_A'],
        }, context: context(ws: workspace)),
        throwsA(isA<ToolPermissionDeniedException>()),
      );
      expect(userSecrets.names(), ['DEMO_A', 'DEMO_B']);
    });
  });

  test(
    'only request may move to the background and only list is replay safe',
    () async {
      final subject = tool();
      expect(subject.backgroundCapableFor({'action': 'request'}), isTrue);
      expect(subject.restartReplaySafeFor({'action': 'list'}), isTrue);
      expect(subject.backgroundCapableFor({'action': 'list'}), isFalse);
      for (final action in ['list', 'save', 'delete']) {
        expect(
          subject.backgroundCapableFor({'action': action}),
          isFalse,
          reason: action,
        );
      }
      for (final action in ['save', 'delete']) {
        expect(
          subject.backgroundCapableFor({'action': action}),
          isFalse,
          reason: action,
        );
        expect(
          subject.restartReplaySafeFor({'action': action}),
          isFalse,
          reason: action,
        );
      }
      expect(
        ToolConcurrencyEvaluator.shouldParallelizeToolBatch([
          ToolCall(
            id: 'c1',
            name: 'system_secrets',
            arguments: {'action': 'request', 'reason': 'r', 'fields': const []},
          ),
          ToolCall(id: 'c2', name: 'web_search', arguments: {'query': 'x'}),
        ]),
        isFalse,
      );
    },
  );
}

class _RecordingCheckpointStore extends SuspendedCheckpointStore {
  final saved = <SuspendedCheckpoint>[];
  final deleted = <String>[];

  @override
  Future<void> save(SuspendedCheckpoint checkpoint) async =>
      saved.add(checkpoint);

  @override
  Future<SuspendedCheckpoint?> getByRequestId(String requestId) async => null;

  @override
  Future<void> updateStatus({
    required String requestId,
    required String status,
  }) async {}

  @override
  Future<void> deleteByRequestId(String requestId) async =>
      deleted.add(requestId);
}

class _DecidingBridge extends PlatformRuntimeBridge {
  bool allow = true;
  String scope = 'once';
  void Function()? afterRecording;
  final requests = <Map<String, dynamic>>[];

  @override
  Future<Map<String, dynamic>> requestToolPermission({
    required String sessionId,
    required Map<String, dynamic> payload,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    requests.add(payload);
    afterRecording?.call();
    return {'allowed': allow, 'scope': scope};
  }
}
