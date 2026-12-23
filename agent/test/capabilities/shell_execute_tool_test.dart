import 'dart:convert';
import 'dart:io';

import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/tools/system/shell_execute_tool.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_checkpoint_store.dart';
import 'package:sanad_windows_path/windows_path.dart';
import 'package:test/test.dart';
import '../support/memory_workspace_policy_store.dart';

String get _readTestFileCommand =>
    Platform.isWindows ? 'type test.txt' : 'cat test.txt';
String get _longRunningCommand =>
    Platform.isWindows ? 'ping -n 6 127.0.0.1 > nul' : 'sleep 5';

class FakePlatformRuntimeBridge extends PlatformRuntimeBridge {
  Map<String, dynamic> nextDecision = const {
    'allowed': true,
    'scope': 'workspace',
  };
  int requestCount = 0;

  @override
  Future<Map<String, dynamic>> requestToolPermission({
    required String sessionId,
    required Map<String, dynamic> payload,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    requestCount++;
    return nextDecision;
  }
}

class SanadSettingsStoreForTest extends SanadSettingsStore {
  const SanadSettingsStoreForTest(String homeDirectoryPath)
    : super(homeDirectoryPath: homeDirectoryPath);
}

class NoopCheckpointStore extends SuspendedCheckpointStore {
  @override
  Future<void> save(SuspendedCheckpoint checkpoint) async {}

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

void main() {
  group('ShellExecuteTool Tests', () {
    late Directory tempDir;
    late Directory workspaceDir;
    late MemoryWorkspacePolicyStore store;
    late FakePlatformRuntimeBridge bridge;
    late PermissionManager permissionManager;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp(
        'shell-execute-tool-test',
      );
      workspaceDir = Directory('${tempDir.path}/workspace')
        ..createSync(recursive: true);
      store = MemoryWorkspacePolicyStore();
      bridge = FakePlatformRuntimeBridge();
      permissionManager = PermissionManager(
        policyStore: store,
        platformRuntimeBridge: bridge,
        checkpointStore: NoopCheckpointStore(),
      );
    });

    tearDown(() async {
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {}
    });

    test('Tool specs and schemas', () {
      final tool = ShellExecuteTool(workspacePath: workspaceDir.path);
      expect(tool.schema.name, equals('shell_execute'));
      expect(tool.toolSpec.category, equals('shell_execution'));
      expect(tool.toolSpec.workspaceRequired, isTrue);
      expect(tool.toolSpec.approval['sensitive'], isTrue);
    });

    test('Execute basic echo command', () async {
      final tool = ShellExecuteTool(
        workspacePath: workspaceDir.path,
        permissionManager: permissionManager,
      );

      final context = ToolContext(
        sessionId: 'thread-1',
        metadata: {
          'workspace': {
            'id': workspaceDir.path,
            'name': 'workspace',
            'path': workspaceDir.path,
          },
        },
      );

      final resultString = await tool.execute({
        'command': 'echo hello from shell',
      }, context: context);

      final result = jsonDecode(resultString) as Map<String, dynamic>;
      expect(result.containsKey('isError'), isFalse);
      expect(result['duration_ms'], isA<int>());
      expect(result['duration_ms'] as int, greaterThanOrEqualTo(0));
      expect(result['output']?.toString().trim(), equals('hello from shell'));
      expect(
        bridge.requestCount,
        equals(1),
      ); // Prompts because it is sensitive and not yet cached/pre-approved
    });

    test('Windows shell child receives the resolved system PATH', () async {
      var reads = 0;
      final tool = ShellExecuteTool(
        workspacePath: workspaceDir.path,
        windowsSystemPath: WindowsSystemPath(
          isWindows: true,
          runPowerShell: () async {
            reads++;
            return r'C:\resolved\bin';
          },
        ),
      );

      final first =
          jsonDecode(await tool.execute({'command': 'echo %PATH%'}))
              as Map<String, dynamic>;
      final second =
          jsonDecode(await tool.execute({'command': 'echo %PATH%'}))
              as Map<String, dynamic>;

      expect(first.containsKey('isError'), isFalse);
      expect(first['duration_ms'], isA<int>());
      expect(first['output']?.toString().trim(), r'C:\resolved\bin');
      expect(second['output']?.toString().trim(), r'C:\resolved\bin');
      expect(reads, 1);
    }, skip: !Platform.isWindows);

    test('malformed process output cannot crash shell execution', () async {
      final tool = ShellExecuteTool(workspacePath: workspaceDir.path);
      final command = Platform.isWindows
          ? r'''powershell.exe -NoProfile -NonInteractive -Command "$bytes=[byte[]](0xFF,0xFE,0x41); [Console]::OpenStandardOutput().Write($bytes,0,$bytes.Length)"'''
          : r"printf '\377\376A'";

      final resultString = await tool.execute({'command': command});
      final result = jsonDecode(resultString) as Map<String, dynamic>;

      expect(result.containsKey('isError'), isFalse);
      expect(result['duration_ms'], isA<int>());
      expect(result['output'], contains('\uFFFD'));
      expect(result['output'], contains('A'));
    });

    test(
      'Path traversal validation - blocks execution outside workspace',
      () async {
        final tool = ShellExecuteTool(
          workspacePath: workspaceDir.path,
          permissionManager: permissionManager,
        );

        final context = ToolContext(
          sessionId: 'thread-2',
          metadata: {
            'workspace': {
              'id': workspaceDir.path,
              'name': 'workspace',
              'path': workspaceDir.path,
            },
          },
        );

        // Attempting to cwd to path outside workspace should throw FileSystemException
        expectLater(
          tool.execute({
            'command': 'ls',
            'cwd': '../../', // points to tempDir or system path
          }, context: context),
          throwsA(isA<FileSystemException>()),
        );
      },
    );

    test('Cwd is validated and runs command in subdirectory', () async {
      final subDir = Directory('${workspaceDir.path}/subdir')
        ..createSync(recursive: true);
      File('${subDir.path}/test.txt').writeAsStringSync('subdir test');

      final tool = ShellExecuteTool(
        workspacePath: workspaceDir.path,
        permissionManager: permissionManager,
      );

      final context = ToolContext(
        sessionId: 'thread-3',
        metadata: {
          'workspace': {
            'id': workspaceDir.path,
            'name': 'workspace',
            'path': workspaceDir.path,
          },
        },
      );

      final resultString = await tool.execute({
        'command': _readTestFileCommand,
        'cwd': 'subdir',
      }, context: context);

      final result = jsonDecode(resultString) as Map<String, dynamic>;
      expect(result.containsKey('isError'), isFalse);
      expect(result['duration_ms'], isA<int>());
      expect(result['output']?.toString().trim(), equals('subdir test'));
    });

    test(
      'Windows resolves extensionless batch commands and preserves backslash paths',
      () async {
        await File(
          '${workspaceDir.path}/local-fvm.bat',
        ).writeAsString('@echo off\r\necho batch command found:%*\r\n');
        final tool = ShellExecuteTool(workspacePath: workspaceDir.path);

        final resultString = await tool.execute({
          'command': r'local-fvm .\scripts\sanad_dev.dart status',
        });
        final result = jsonDecode(resultString) as Map<String, dynamic>;

        expect(result.containsKey('isError'), isFalse);
        expect(result['duration_ms'], isA<int>());
        expect(
          result['output']?.toString().trim(),
          equals(r'batch command found:.\scripts\sanad_dev.dart status'),
        );
      },
      skip: !Platform.isWindows,
    );

    test(
      'bounds streaming output while preserving the beginning and end',
      () async {
        final tool = ShellExecuteTool(workspacePath: workspaceDir.path);
        final typedResult = await tool.executeResult({
          'command': "printf START; yes x | head -c 40000; printf END",
        });
        final result =
            jsonDecode(typedResult.displayText) as Map<String, dynamic>;
        final output = result['output'] as String;

        expect(typedResult.isError, isFalse);
        expect(typedResult.blocks.single, isA<ToolTextBlock>());
        expect(output, startsWith('START'));
        expect(output, contains('END'));
        expect(output, contains('OUTPUT TRUNCATED'));
        expect(output.length, lessThan(26000));
      },
      skip: Platform.isWindows,
    );

    test('Timeout works and terminates command execution', () async {
      final tool = ShellExecuteTool(
        workspacePath: workspaceDir.path,
        permissionManager: permissionManager,
      );

      final context = ToolContext(
        sessionId: 'thread-timeout',
        metadata: {
          'workspace': {
            'id': workspaceDir.path,
            'name': 'workspace',
            'path': workspaceDir.path,
          },
        },
      );

      final typedResult = await tool.executeResult({
        'command': _longRunningCommand,
        'timeout_ms': 100,
      }, context: context);

      final result = jsonDecode(typedResult.displayText);
      expect(typedResult.isError, isTrue);
      expect(typedResult.errorCode, ToolResultErrorCode.timedOut);
      expect(result['isError'], isTrue);
      expect(result['output']?.toString(), contains('Command timed out'));
    });

    test(
      'a task-scope timeout ends the command with timedOut',
      () async {
        final tool = ShellExecuteTool(workspacePath: workspaceDir.path);
        final scope = RunCancellationScope(
          sessionId: 'thread-scope-timeout',
          runId: 'run-scope-timeout',
          workItemId: null,
          generation: 1,
        );
        final context = ToolContext(
          sessionId: 'thread-scope-timeout',
          cancellationScope: scope,
        );
        final running = tool.executeResult({
          'command': _longRunningCommand,
        }, context: context);
        await Future<void>.delayed(const Duration(milliseconds: 150));
        await scope.cancel(reason: RunCancellationReason.timeout);

        final typedResult = await running.timeout(const Duration(seconds: 5));
        expect(typedResult.isError, isTrue);
        expect(typedResult.errorCode, ToolResultErrorCode.timedOut);
        expect(typedResult.displayText, contains('Command timed out'));
      },
    );

    test('timeout preserves output produced before termination', () async {
      final tool = ShellExecuteTool(workspacePath: workspaceDir.path);
      final progress = <Map<String, dynamic>>[];
      final command = Platform.isWindows
          ? 'echo before-timeout & ping -n 6 127.0.0.1 > nul'
          : 'printf "before-timeout\\n"; sleep 5';

      final resultString = await tool.execute(
        {'command': command, 'timeout_ms': 150},
        context: ToolContext(
          sessionId: 'timeout-progress',
          toolCallId: 'shell-timeout-progress',
          onExecutionProgress: progress.add,
        ),
      );
      final result = jsonDecode(resultString) as Map<String, dynamic>;

      expect(result['isError'], isTrue);
      expect(result['output'], contains('before-timeout'));
      expect(result['output'], contains('Command timed out'));
      expect(result['terminal_reason'], 'timed_out');
      expect(
        progress.any(
          (snapshot) =>
              snapshot['stdout']?.toString().contains('before-timeout') == true,
        ),
        isTrue,
      );
      expect(progress.first['process'], isA<Map>());
    });

    test(
      'interactive prompt (git-style) terminates quickly instead of hanging',
      () async {
        // Simulates a command that waits for keyboard input via stdin (e.g.
        // `git push` prompting "Username for ..."). Before the fix this would
        // block forever because the child inherited an interactive stdin and
        // /dev/tty access. Now the stdin is closed immediately and the command
        // should fail fast.
        final tool = ShellExecuteTool(workspacePath: workspaceDir.path);

        final resultString = await tool.execute({
          'command': 'read line; echo "got: \$line"',
          'timeout_ms': 5000,
        });

        final result = jsonDecode(resultString) as Map<String, dynamic>;
        // With stdin closed, `read` gets EOF immediately → exit code 0,
        // empty value. The key assertion is that it returns at all (no hang).
        expect(result.containsKey('isError'), isFalse);
        expect(result['duration_ms'], isA<int>());
      },
      skip: Platform.isWindows,
    );

    test(
      'Linux timeout kills the background child without killing the agent',
      () async {
        final tool = ShellExecuteTool(workspacePath: workspaceDir.path);
        final childPidFile = File('${workspaceDir.path}/child.pid');

        final resultString = await tool.execute({
          'command': 'sleep 30 & child=\$!; echo "\$child" > child.pid; wait',
          'timeout_ms': 200,
        });

        final result = jsonDecode(resultString);
        expect(result['isError'], isTrue);
        expect(result['output']?.toString(), contains('Command timed out'));
        expect(childPidFile.existsSync(), isTrue);

        final childPid = childPidFile.readAsStringSync().trim();
        var childAlive = true;
        final deadline = DateTime.now().add(const Duration(seconds: 3));
        while (childAlive && DateTime.now().isBefore(deadline)) {
          final probe = await Process.run('sh', [
            '-c',
            'kill -0 $childPid 2>/dev/null',
          ]);
          childAlive = probe.exitCode == 0;
          if (childAlive) {
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
        }
        expect(
          childAlive,
          isFalse,
          reason: 'Timed-out background process $childPid survived cleanup.',
        );
      },
      skip: !Platform.isLinux,
    );

    test('result includes duration_ms and omits isError on success', () async {
      final tool = ShellExecuteTool(workspacePath: workspaceDir.path);
      final resultString = await tool.execute({
        'command': 'echo timing_success',
      });
      final result = jsonDecode(resultString) as Map<String, dynamic>;

      expect(result.containsKey('isError'), isFalse);
      expect(result['duration_ms'], isA<int>());
      expect(result['duration_ms'] as int, greaterThanOrEqualTo(0));
      expect(result['output']?.toString().trim(), equals('timing_success'));
      expect(result['exit_code'], equals(0));
    });

    test(
      'result includes isError: true and duration_ms on non-zero exit',
      () async {
        final tool = ShellExecuteTool(workspacePath: workspaceDir.path);
        final resultString = await tool.execute({
          'command': Platform.isWindows ? 'cmd /c exit 1' : 'exit 1',
        });
        final result = jsonDecode(resultString) as Map<String, dynamic>;

        expect(result['isError'], isTrue);
        expect(result['duration_ms'], isA<int>());
        expect(result['duration_ms'] as int, greaterThanOrEqualTo(0));
        expect(result['exit_code'], equals(1));
      },
    );
  });
}
