import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// The parent process carries a real credential in its environment. A STDIO
/// MCP server must see only the allowlist and its own configured values.
void main() {
  const sentinel = 'sk-mcp-isolation-sentinel-000000000000';
  const probeEntrypoint = 'test/fixtures/env_probe/mcp_stdio_env_probe.dart';

  test(
    'a STDIO MCP child never inherits the daemon environment',
    () async {
      final kernelDir = Directory.systemTemp.createTempSync(
        'sanad-mcp-env-kernel',
      );
      addTearDown(() {
        if (kernelDir.existsSync()) {
          kernelDir.deleteSync(recursive: true);
        }
      });
      // Compile the real probe once inside this case so the original two-minute
      // case budget governs compilation and execution, then run the kernel
      // artifact instead of paying `dart run` compilation a second time.
      final probeKernel = File(
        p.join(kernelDir.path, 'mcp_stdio_env_probe.dill'),
      );
      final compile = await Process.run(
        Platform.resolvedExecutable,
        ['compile', 'kernel', probeEntrypoint, '-o', probeKernel.path],
      );
      if (compile.exitCode != 0) {
        fail(
          'compiling $probeEntrypoint failed (exit ${compile.exitCode}): '
          '${compile.stdout}${compile.stderr}',
        );
      }

      final dir = Directory.systemTemp.createTempSync('sanad-mcp-env');
      addTearDown(() => dir.deleteSync(recursive: true));
      final output = '${dir.path}/mcp-env.txt';
      final result = await Process.run(
        Platform.resolvedExecutable,
        [probeKernel.path, output],
        environment: {
          ...Platform.environment,
          'SANAD_HOME': Directory('${dir.path}/home').path,
          'SANAD_STATE_HOME': Directory('${dir.path}/state').path,
          'OPENAI_API_KEY': sentinel,
          'SANAD_UNRELATED_DAEMON_VALUE': sentinel,
        },
      );
      expect(result.exitCode, 0, reason: '${result.stderr}');
      final env = File(output).readAsStringSync();
      expect(env, isNot(contains(sentinel)));
      expect(env, contains('MCP_CONFIGURED_VALUE=configured'));
      expect(RegExp(r'^PATH=', multiLine: true).hasMatch(env), isTrue);
    },
    timeout: const Timeout(Duration(minutes: 2)),
    skip: Platform.isWindows ? 'uses /bin/sh' : false,
  );
}
