import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'support/local_gateway_test_support.dart';

void main() {
  test(
    'local daemon rebuilds runtime context on every turn for the same thread',
    () async {
      final sanadagentLocalDir = Directory.current;
      final sanadHome = await Directory.systemTemp.createTemp(
        'sanad-agent-context-refresh-e2e-home',
      );
      final sanadStateHome = await Directory.systemTemp.createTemp(
        'sanad-agent-context-refresh-e2e-state',
      );
      final workspaceDir = Directory('${sanadHome.path}/workspace')
        ..createSync(recursive: true);
      final agentsFile = File('${workspaceDir.path}/AGENTS.md');

      addTearDown(() async {
        if (sanadHome.existsSync()) {
          await sanadHome.delete(recursive: true);
        }
        if (sanadStateHome.existsSync()) {
          await sanadStateHome.delete(recursive: true);
        }
      });

      const firstMarker = 'ALPHA_CONTEXT_MARKER_741';
      const secondMarker = 'BETA_CONTEXT_MARKER_982';
      await agentsFile.writeAsString('''
Runtime context refresh test.
CURRENT_RUNTIME_MARKER=$firstMarker
''');

      final started = await startLocalGatewayDaemonOnReservedPort(
        sanadagentLocalDir: sanadagentLocalDir,
        sanadHome: sanadHome,
        sanadStateHome: sanadStateHome,
        llmBaseUrl: 'http://127.0.0.1:11434',
      );
      final daemon = started.process;
      final port = started.port;
      addTearDown(() async {
        daemon.kill(ProcessSignal.sigterm);
        await daemon.exitCode.timeout(
          const Duration(seconds: 5),
          onTimeout: () {
            daemon.kill(ProcessSignal.sigkill);
            return -1;
          },
        );
      });

      final socket = await connectAuthenticatedLocalGateway(
        port: port,
        sanadHomePath: sanadHome.path,
      );
      addTearDown(() async {
        await socket.close();
      });

      final frames = StreamIterator(socket);
      expect(await frames.moveNext(), isTrue);
      final registerSuccess =
          jsonDecode(frames.current as String) as Map<String, dynamic>;
      expect(registerSuccess['type'], equals('register_success'));

      final sessionId =
          'context-refresh-e2e-${DateTime.now().millisecondsSinceEpoch}';

      final firstAnswer = await _sendThinkAndAwaitFinalAnswer(
        socket: socket,
        frames: frames,
        sessionId: sessionId,
        workspacePath: workspaceDir.path,
        requestIdPrefix: 'ctx-refresh-1',
      );
      expect(firstAnswer, contains(firstMarker));

      await agentsFile.writeAsString('''
Runtime context refresh test.
CURRENT_RUNTIME_MARKER=$secondMarker
''');

      final secondAnswer = await _sendThinkAndAwaitFinalAnswer(
        socket: socket,
        frames: frames,
        sessionId: sessionId,
        workspacePath: workspaceDir.path,
        requestIdPrefix: 'ctx-refresh-2',
      );

      expect(secondAnswer, contains(secondMarker));
      expect(secondAnswer, isNot(contains(firstMarker)));

      await frames.cancel();
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}

Future<String> _sendThinkAndAwaitFinalAnswer({
  required WebSocket socket,
  required StreamIterator<dynamic> frames,
  required String sessionId,
  required String workspacePath,
  required String requestIdPrefix,
}) async {
  final requestId = '$requestIdPrefix-${DateTime.now().millisecondsSinceEpoch}';
  socket.add(
    jsonEncode({
      'type': 'execute_command',
      'command': 'think',
      'payload': {
        'request_id': requestId,
        'session_id': sessionId,
        'workspace_id': workspacePath,
        'provider_instance_id': 'e2e-provider',
        'model': 'e2e-model',
        'message': '__SANAD_E2E_RUNTIME_CONTEXT__',
      },
    }),
  );

  final deadline = DateTime.now().add(const Duration(seconds: 90));
  while (DateTime.now().isBefore(deadline)) {
    if (!await frames.moveNext()) {
      break;
    }

    final frame = jsonDecode(frames.current as String) as Map<String, dynamic>;
    if (frame['type'] != 'device_event') {
      continue;
    }

    final payload = frame['payload'] is Map
        ? Map<String, dynamic>.from(frame['payload'] as Map)
        : <String, dynamic>{};
    final eventSessionId =
        frame['session_id'] as String? ?? payload['session_id'] as String?;
    if (eventSessionId != sessionId) {
      continue;
    }

    if (frame['event'] == 'final_answer') {
      final content = payload['content']?.toString().trim() ?? '';
      if (content.isNotEmpty) {
        return content;
      }
    }
  }

  throw StateError('Timed out waiting for final_answer for session $sessionId');
}

