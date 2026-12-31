import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:sanad_agent/capabilities/execution/direct_execution_backend.dart';
import 'package:sanad_agent/capabilities/execution/execution_backend_resolver.dart';
import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/secrets/user_secret_vault.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/tools/system/shell_execute_tool.dart';
import 'package:sanad_agent/core/auth/secret_vault.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/core/sanad_home/sanad_home_bootstrap.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_checkpoint_store.dart';
import 'package:test/test.dart';

import '../support/memory_agent_secret_store.dart';
import '../support/memory_workspace_policy_store.dart';

/// Plan 84: a user secret reaches a real child process only when that exact
/// secret is requested for the call, and a verbatim echo never reaches the
/// tool result.
void main() {
  const requestedValue = 'dummy-requested-value-84';
  const unrequestedValue = 'dummy-unrequested-value-84';
  const groqValue = 'dummy-groq-word-value';

  late Directory root;
  late Directory workspace;
  late SecretVaults vaults;

  setUp(() async {
    root = Directory(
      Directory.systemTemp
          .createTempSync('sanad-shell-secrets')
          .resolveSymbolicLinksSync(),
    );
    final home = Directory('${root.path}/home')..createSync();
    workspace = Directory('${root.path}/workspace')..createSync();
    setSanadHomeOverride(home.path);
    await SanadHomeBootstrap.identity().prepare();
    vaults = await SecretVaults.open(store: MemoryAgentSecretStore());
    await vaults.put(vaults.custom, {
      'DEMO_REQUESTED': requestedValue,
      'DEMO_UNREQUESTED': unrequestedValue,
      'GROQ_API_KEY': groqValue,
    });
  });

  tearDown(() async {
    await SecretVaults.closeAll();
    setSanadHomeOverride(null);
    root.deleteSync(recursive: true);
  });

  ToolContext ownerContext() => ToolContext(
    sessionId: 'shell-secrets',
    metadata: {CommandAuthority.payloadKey: CommandAuthority.owner.value},
  );

  ShellExecuteTool shell({
    PermissionManager? permissionManager,
    Map<String, String> inherited = const {},
  }) => ShellExecuteTool(
    workspacePath: workspace.path,
    permissionManager: permissionManager,
    userSecrets: UserSecretVault(vaults: () => vaults),
    backendResolver: ExecutionBackendResolver(
      directBackend: DirectExecutionBackend(
        inheritedEnvironment: () => {...Platform.environment, ...inherited},
      ),
    ),
  );

  Map<String, dynamic> decode(ToolExecutionResult result) =>
      jsonDecode(result.displayText) as Map<String, dynamic>;

  test(
    'a shell call that requests no secret never sees any user secret',
    () async {
      final envFile = File('${workspace.path}/env.txt');
      final result = await shell().executeResult({
        'command': 'env > env.txt',
        'description': 'dump env',
      }, context: ownerContext());

      expect(result.isError, isFalse, reason: result.displayText);
      final env = envFile.readAsStringSync();
      expect(env, isNot(contains(unrequestedValue)));
      expect(env, isNot(contains(requestedValue)));
      expect(env, isNot(contains('DEMO_UNREQUESTED=')));
      expect(env, isNot(contains('DEMO_REQUESTED=')));
    },
    skip: Platform.isWindows ? 'uses the POSIX env command' : false,
  );

  test(
    'only the requested secret reaches the child and its echo is redacted',
    () async {
      final envFile = File('${workspace.path}/env.txt');
      final result = await shell().executeResult({
        'command': r'env > env.txt; echo "token=$DEMO_REQUESTED"',
        'description': 'use token',
        'secrets': ['DEMO_REQUESTED'],
      }, context: ownerContext());

      expect(result.isError, isFalse, reason: result.displayText);
      final env = envFile.readAsStringSync();
      expect(env, contains('DEMO_REQUESTED=$requestedValue'));
      expect(env, isNot(contains(unrequestedValue)));
      expect(result.displayText, isNot(contains(requestedValue)));
      expect(
        decode(result)['output'],
        contains('token=[REDACTED:DEMO_REQUESTED]'),
      );
    },
    skip: Platform.isWindows ? 'uses the POSIX env command' : false,
  );

  group('a value is hidden before the output is cut or saved', () {
    const value = 'fake-cut-value-1347-abcdefghij';
    const short = 'fake-twin';
    const long = 'fake-twin-longer-1347';

    Future<({String output, List<String> progress})> run(
      String command, {
      int? timeoutMs,
      RunCancellationScope? scope,
      String? terminalReason,
      bool killed = false,
    }) async {
      await vaults.put(vaults.custom, {
        'DEMO_CUT': value,
        'DEMO_SHORT': short,
        'DEMO_LONG': long,
      });
      final progress = <String>[];
      final running = shell().executeResult(
        {
          'command': command,
          'description': 'print',
          'timeout_ms': ?timeoutMs,
          'secrets': ['DEMO_CUT', 'DEMO_SHORT', 'DEMO_LONG'],
        },
        context: ToolContext(
          sessionId: 'shell-secrets',
          metadata: {CommandAuthority.payloadKey: CommandAuthority.owner.value},
          cancellationScope: scope,
          onExecutionProgress: (p) {
            progress.add('${p['stdout']}|${p['stderr']}');
            if (scope != null && p['stderr'] == 'err ') {
              unawaited(scope.cancel());
            }
          },
        ),
      );
      final result = await running;
      final payload = decode(result);
      expect(result.isError, killed || terminalReason != null);
      expect(payload['terminal_reason'], terminalReason);
      return (output: payload['output'] as String, progress: progress);
    }

    test('split over two pieces, on stdout and stderr', () async {
      final r = await run(
        r'a=${DEMO_CUT%??????????}; b=${DEMO_CUT#"$a"}; '
        r'printf "out $a"; printf "err $a" >&2; sleep 0.6; '
        r'printf "$b."; printf "$b." >&2',
      );
      expect(
        r.output,
        'out [REDACTED:DEMO_CUT].\nSTDERR:\nerr [REDACTED:DEMO_CUT].',
      );
      // A snapshot taken between the two pieces shows no part of the value.
      expect(r.progress.join(), contains('out '));
      expect(r.progress.join(), isNot(contains('fake-')));
    });

    test('lying across the head and the tail of the shortening', () async {
      // Per stream: head 10000 characters, tail 15000.
      final r = await run(
        r'pad() { head -c $1 /dev/zero | tr "\0" .; }; '
        r'pad 9990; printf %s "$DEMO_CUT"; pad 30000; '
        r'printf %s "$DEMO_CUT"; pad 14990',
      );
      expect(r.output, contains('OUTPUT TRUNCATED'));
      expect(r.output, isNot(contains('fake-')));
      expect(r.output, isNot(contains('abcdefghij')));
    });

    test('one value beginning like the other', () async {
      final r = await run(
        r'printf %s "$DEMO_SHORT"; sleep 0.6; '
        r'printf "%s %s." "${DEMO_LONG#"$DEMO_SHORT"}" "$DEMO_SHORT"',
      );
      expect(r.output, '[REDACTED:DEMO_LONG] [REDACTED:DEMO_SHORT].');
      expect(r.progress.join(), isNot(contains('longer')));
      expect(r.progress.join(), isNot(contains('fake-')));
    });

    test(
      'pipe closure flushes pending text on timeout, stop and kill',
      () async {
        const command =
            r'printf "out %s" "$DEMO_SHORT"; sleep 0.2; '
            r'printf "err %s" "${DEMO_CUT%??????????}" >&2; ';
        final scope = RunCancellationScope(
          sessionId: 'shell-secrets',
          runId: 'secret-stop',
          workItemId: null,
          generation: 1,
        );
        for (final r in [
          await run(
            '${command}sleep 30',
            timeoutMs: 1000,
            terminalReason: 'timed_out',
          ),
          await run(
            '${command}sleep 30',
            scope: scope,
            terminalReason: 'cancelled_by_user',
            timeoutMs: 3000,
          ),
          await run(command + r'kill -KILL $$', killed: true),
        ]) {
          expect(
            r.output,
            startsWith(
              'out [REDACTED:DEMO_SHORT]\nSTDERR:\nerr fake-cut-value-1347-',
            ),
          );
          expect(r.output, isNot(contains(short)));
        }
      },
    );

    test('output without a value is unchanged, partial ending too', () async {
      const text = 'fake-cut-valuX fake-twi é fake-cut-val';
      final r = await run(
        "printf 'fake-cut-valuX fake-t'; sleep 0.3; "
        "printf 'wi é fake-cut-val'",
      );
      expect(r.output, text);
    });
  }, skip: Platform.isWindows ? 'uses POSIX shell syntax' : false);

  test('an unknown secret name fails before the command runs', () async {
    final marker = File('${workspace.path}/ran.txt');
    final result = await shell().executeResult({
      'command': 'echo ran > ran.txt',
      'description': 'marker',
      'secrets': ['DEMO_NOT_STORED'],
    }, context: ownerContext());

    expect(result.isError, isTrue);
    expect(result.errorCode, ToolResultErrorCode.notFound);
    expect(result.displayText, contains('DEMO_NOT_STORED'));
    expect(marker.existsSync(), isFalse);
  });

  test('a non-owner turn cannot inject a secret', () async {
    final marker = File('${workspace.path}/ran.txt');
    final result = await shell().executeResult(
      {
        'command': 'echo ran > ran.txt',
        'description': 'marker',
        'secrets': ['DEMO_REQUESTED'],
      },
      context: ToolContext(
        sessionId: 'shell-secrets',
        metadata: {
          CommandAuthority.payloadKey: CommandAuthority.unverified.value,
        },
      ),
    );

    expect(result.isError, isTrue);
    expect(result.errorCode, ToolResultErrorCode.permissionDenied);
    expect(marker.existsSync(), isFalse);
  });

  test(
    'a stored provider-named secret beats the inherited value and is redacted',
    () async {
      const inheritedValue = 'dummy-inherited-groq-value';
      final tool = shell(inherited: {'GROQ_API_KEY': inheritedValue});
      final result = await tool.executeResult({
        'command': Platform.isWindows
            ? 'echo key=%GROQ_API_KEY%'
            : r'echo "key=$GROQ_API_KEY"',
        'description': 'use groq key',
        'secrets': ['GROQ_API_KEY'],
      }, context: ownerContext());

      expect(result.isError, isFalse, reason: result.displayText);
      expect(result.displayText, isNot(contains(inheritedValue)));
      expect(result.displayText, isNot(contains(groqValue)));
      expect(decode(result)['output'], contains('key=[REDACTED:GROQ_API_KEY]'));
    },
  );

  test(
    'an inherited provider name absent from the vault still fails before spawn',
    () async {
      const inheritedValue = 'dummy-inherited-openai-value';
      final tool = shell(inherited: {'OPENAI_API_KEY': inheritedValue});
      final marker = File('${workspace.path}/ran.txt');
      final result = await tool.executeResult({
        'command': 'echo ran > ran.txt',
        'description': 'marker',
        'secrets': ['OPENAI_API_KEY'],
      }, context: ownerContext());

      expect(result.isError, isTrue);
      expect(result.errorCode, ToolResultErrorCode.notFound);
      expect(decode(result)['terminal_reason'], 'secret_not_found');
      expect(result.displayText, contains('OPENAI_API_KEY'));
      expect(result.displayText, isNot(contains(inheritedValue)));
      expect(marker.existsSync(), isFalse);
    },
  );

  test('a reserved or malformed secret name is rejected', () async {
    for (final secrets in [
      ['PATH'],
      ['SANAD_X'],
      ['not-a-name'],
      'DEMO_REQUESTED',
      [42],
    ]) {
      await expectLater(
        shell().executeResult({
          'command': 'true',
          'description': 'noop',
          'secrets': secrets,
        }, context: ownerContext()),
        throwsA(isA<FormatException>()),
        reason: '$secrets',
      );
    }
  });

  test(
    'a grant for a command without secrets does not cover the same command with secrets',
    () async {
      final bridge = _CountingBridge();
      final permissions = PermissionManager(
        policyStore: MemoryWorkspacePolicyStore(),
        platformRuntimeBridge: bridge,
        checkpointStore: _NoopCheckpointStore(),
      );
      final tool = shell(permissionManager: permissions);

      await tool.executeResult({
        'command': 'true',
        'description': 'noop',
      }, context: ownerContext());
      await tool.executeResult({
        'command': 'true',
        'description': 'noop',
      }, context: ownerContext());
      expect(bridge.requests, hasLength(1));

      await tool.executeResult({
        'command': 'true',
        'description': 'noop',
        'secrets': ['DEMO_REQUESTED'],
      }, context: ownerContext());
      expect(bridge.requests, hasLength(2));
      final input = bridge.requests.last['tool_input'] as Map;
      expect(input['secrets'], ['DEMO_REQUESTED']);
      expect(jsonEncode(bridge.requests), isNot(contains(requestedValue)));
    },
  );
}

class _CountingBridge extends PlatformRuntimeBridge {
  final requests = <Map<String, dynamic>>[];

  @override
  Future<Map<String, dynamic>> requestToolPermission({
    required String sessionId,
    required Map<String, dynamic> payload,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    requests.add(payload);
    return const {'allowed': true, 'scope': 'session'};
  }
}

class _NoopCheckpointStore extends SuspendedCheckpointStore {
  @override
  Future<void> save(SuspendedCheckpoint checkpoint) async {}

  @override
  Future<SuspendedCheckpoint?> getByRequestId(String requestId) async => null;

  @override
  Future<void> updateStatus({
    required String requestId,
    required String status,
  }) async {}

  @override
  Future<void> deleteByRequestId(String requestId) async {}
}
