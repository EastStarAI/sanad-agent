import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'support/local_gateway_test_support.dart';

void main() {
  test(
    'local daemon exposes workspace-aware slash command results over the real websocket',
    () async {
      final sanadagentLocalDir = Directory.current;
      final sanadHome = await Directory.systemTemp.createTemp(
        'sanad-agent-e2e-home',
      );
      final sanadStateHome = await Directory.systemTemp.createTemp(
        'sanad-agent-e2e-state',
      );
      final workspaceDir = Directory('${sanadHome.path}/workspace')
        ..createSync(recursive: true);

      addTearDown(() async {
        if (sanadHome.existsSync()) {
          await sanadHome.delete(recursive: true);
        }
        if (sanadStateHome.existsSync()) {
          await sanadStateHome.delete(recursive: true);
        }
      });

      await File(
        '${workspaceDir.path}/AGENTS.md',
      ).writeAsString('Workspace owned by the local runtime query e2e test.');
      await Directory(
        '${workspaceDir.path}/.sanad/skills/review',
      ).create(recursive: true);
      await File(
        '${workspaceDir.path}/.sanad/skills/review/SKILL.md',
      ).writeAsString('''---
name: review
description: Review the workspace and report findings.
---
Use the review skill for workspace audits.
''');

      final started = await startLocalGatewayDaemonOnReservedPort(
        sanadagentLocalDir: sanadagentLocalDir,
        sanadHome: sanadHome,
        sanadStateHome: sanadStateHome,
        llmBaseUrl: 'http://127.0.0.1:11434',
        e2eTestMode: false,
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

      socket.add(
        jsonEncode({
          'type': 'execute_command',
          'command': 'search_slash_commands',
          'payload': {
            'request_id': 'req-slash-e2e',
            'workspace_id': workspaceDir.path,
            'query': 'review',
          },
        }),
      );

      expect(await frames.moveNext(), isTrue);
      final slashCommandsFrame =
          jsonDecode(frames.current as String) as Map<String, dynamic>;
      expect(slashCommandsFrame['type'], equals('device_event'));
      expect(slashCommandsFrame['event'], equals('slash_commands_list'));
      expect(
        slashCommandsFrame['payload']['workspace_id'],
        equals(workspaceDir.path),
      );

      final commands =
          (slashCommandsFrame['payload']['commands'] as List<dynamic>)
              .cast<Map<String, dynamic>>();
      final reviewCommand = commands.firstWhere(
        (entry) => entry['command'] == 'review',
      );
      expect(reviewCommand['source'], equals('skill'));
      expect(
        reviewCommand['description'],
        contains('Review the workspace and report findings.'),
      );
      expect(reviewCommand['path'], contains('.sanad/skills/review/SKILL.md'));

      await frames.cancel();
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

