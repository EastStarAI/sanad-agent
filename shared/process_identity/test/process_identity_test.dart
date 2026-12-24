import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'package:sanad_process_identity/process_identity.dart';

void main() {
  group('process existence and identity', () {
    test('isProcessAlive separates a live pid from absent ones', () {
      expect(isProcessAlive(pid), isTrue);
      expect(isProcessAlive(0), isFalse);
      expect(isProcessAlive(4194304), isFalse);
    });

    test(
      'readProcessIdentity returns a stable identity for this process',
      () async {
        final first = await readProcessIdentity(pid);
        final second = await readProcessIdentity(pid);

        expect(first, isNotNull);
        expect(first, isNotEmpty);
        expect(second, first);
        expect(await readProcessIdentity(0), isNull);
        expect(await readProcessIdentity(4194304), isNull);
      },
    );

    test('processCommandFromIdentity reads POSIX and Windows forms', () {
      expect(
        processCommandFromIdentity(
          'Mon Nov 9 05:36:08 2026 dartvm bin/sanad_agent.dart daemon',
        ),
        'dartvm bin/sanad_agent.dart daemon',
      );
      final windows = jsonEncode({
        'CreationDate': '/Date(1700000000000)/',
        'CommandLine': r'"C:\Users\dev\.sanad\bin\sanad.exe" daemon',
      });
      expect(
        processCommandFromIdentity(windows),
        r'"C:\Users\dev\.sanad\bin\sanad.exe" daemon',
      );
      expect(
        processCommandFromIdentity('bare command daemon'),
        'bare command daemon',
      );
      expect(processCommandFromIdentity(null), isNull);
      expect(processCommandFromIdentity('   '), isNull);
      expect(processCommandFromIdentity('{not json'), isNull);
      expect(
        processCommandFromIdentity(
          jsonEncode({'CreationDate': '/Date(1700000000000)/'}),
        ),
        isNull,
      );
    });
  });

  group('Agent runtime command classification', () {
    test('accepts source Agent runs under dart, fvm, flutter and sanad-dev', () {
      for (final command in <String>[
        'Mon Nov 9 05:36:08 2026 dartvm bin/sanad_agent.dart daemon --child-process',
        'Mon Nov 9 05:36:08 2026 fvm dart run bin/sanad_agent.dart daemon',
        'Mon Nov 9 05:36:08 2026 dart run bin/sanad_agent.dart daemon',
        'Mon Nov 9 05:36:08 2026 flutter run -d macos bin/sanad_agent.dart daemon',
        'Mon Nov 9 05:36:08 2026 dartvm bin/daemon.dart',
        'Mon Nov 9 05:36:08 2026 /opt/dart-sdk/bin/dart run /repo/agent/bin/sanad_agent.dart daemon --child-process',
        'Mon Nov 9 05:36:08 2026 /opt/dart-sdk/bin/dart /repo/agent/bin/daemon.dart',
      ]) {
        expect(isAgentRuntimeCommand(command), isTrue, reason: command);
      }
    });

    test('accepts compiled binaries in use, including app-bundled Agents', () {
      for (final command in <String>[
        'Mon Nov 9 05:36:08 2026 /Users/dev/.sanad/bin/sanad daemon',
        'Mon Nov 9 05:36:08 2026 sanad start',
        'Mon Nov 9 05:36:08 2026 /tmp/sanad-82643f4ca daemon --child-process',
        'Mon Nov 9 05:36:08 2026 /tmp/sanad-agent-1.0.29-macos-arm64 daemon',
        'Mon Nov 9 05:36:08 2026 /repo/.sanad-dev/bin/82643f4ca0/agent daemon',
        r'Mon Nov 9 05:36:08 2026 C:\repo\.sanad-dev\bin\82643f4ca0\agent.exe start',
        'Mon Nov 9 05:36:08 2026 /Applications/Sanad.app/Contents/Resources/agent daemon',
        'Mon Nov 9 05:36:08 2026 /Applications/Sanad Agent.app/Contents/MacOS/SanadAgent start',
      ]) {
        expect(isAgentRuntimeCommand(command), isTrue, reason: command);
      }
    });

    test('reads Windows CIM command lines', () {
      String windowsIdentity(String commandLine) => jsonEncode({
        'CreationDate': '/Date(1700000000000)/',
        'CommandLine': commandLine,
      });

      expect(
        isAgentRuntimeCommand(
          windowsIdentity(r'"C:\Users\dev\.sanad\bin\sanad.exe" daemon'),
        ),
        isTrue,
      );
      expect(
        isAgentRuntimeCommand(
          windowsIdentity(
            r'"C:\dart-sdk\bin\dart.exe" "C:\repo\agent\bin\sanad_agent.dart" daemon --child-process',
          ),
        ),
        isTrue,
      );
      expect(
        isAgentRuntimeCommand(
          windowsIdentity(r'"C:\Windows\System32\cmd.exe" /c sanad daemon'),
        ),
        isFalse,
      );
    });

    test('rejects non-Agent commands and unreadable identities', () {
      for (final identity in <String?>[
        null,
        '',
        '-zsh',
        'flutter run -d macos',
        'Mon Nov 9 05:36:08 2026 /usr/bin/python3 -m http.server daemon',
        'Mon Nov 9 05:36:08 2026 /usr/local/bin/sanad-client daemon',
        'Mon Nov 9 05:36:08 2026 /usr/local/bin/sanad-dev daemon',
        'Mon Nov 9 05:36:08 2026 /Users/dev/.sanad/bin/sanad session list',
        'Mon Nov 9 05:36:08 2026 /Applications/Sanad.app/Contents/MacOS/Sanad',
        'Mon Nov 9 05:36:08 2026 vim /repo/agent/bin/daemon.dart',
        'Mon Nov 9 05:36:08 2026 /bin/bash -c "echo sanad daemon"',
        '{not json',
      ]) {
        expect(isAgentRuntimeCommand(identity), isFalse, reason: '$identity');
      }
    });
  });

  group('Agent process liveness', () {
    test('dead pid is not live even with an Agent command', () async {
      var read = false;
      final live = await isAgentProcessAlive(
        42,
        isAlive: (_) async => false,
        readIdentity: (_) async {
          read = true;
          return 'Mon Nov 9 05:36:08 2026 sanad daemon';
        },
      );

      expect(live, isFalse);
      expect(read, isFalse);
    });

    test('live pid with a real Agent command is live', () async {
      final live = await isAgentProcessAlive(
        42,
        isAlive: (_) async => true,
        readIdentity: (_) async =>
            'Mon Nov 9 05:36:08 2026 /Users/dev/.sanad/bin/sanad daemon',
      );

      expect(live, isTrue);
    });

    test('live unrelated process is not an Agent owner', () async {
      final live = await isAgentProcessAlive(
        42,
        isAlive: (_) async => true,
        readIdentity: (_) async =>
            'Mon Nov 9 05:36:08 2026 /usr/bin/python3 -m http.server',
      );

      expect(live, isFalse);
    });

    test('unreadable command keeps the existing live answer', () async {
      expect(
        await isAgentProcessAlive(
          42,
          isAlive: (_) async => true,
          readIdentity: (_) async => null,
        ),
        isTrue,
      );
      expect(
        await isAgentProcessAlive(
          42,
          isAlive: (_) async => true,
          readIdentity: (_) async => '{malformed',
        ),
        isTrue,
      );
      expect(
        await isAgentProcessAlive(
          42,
          isAlive: (_) async => true,
          readIdentity: (_) async => throw const ProcessException('ps', []),
        ),
        isTrue,
      );
    });
  });
}
