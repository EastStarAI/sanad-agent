import 'dart:io';

import 'package:test/test.dart';

import 'package:sanad_dev/src/runtime/ownership/runtime_ownership.dart';

void main() {
  RuntimeLauncherRecord record(
    String home, {
    String sourceCommit = '',
    String agentSourceCommit = '',
    String launcherId = 'launcher-1',
    String runtimeNonce = 'nonce-1',
  }) => RuntimeLauncherRecord(
    launcherId: launcherId,
    runtimeNonce: runtimeNonce,
    launcherPid: 901,
    launcherProcessIdentity: 'started-at-and-command',
    workspaceHash: 'abcdef12',
    sourceRoot: '/repo',
    agentPort: 58091,
    sanadHome: home,
    preferencesPrefix: 'sanad.test.',
    clientPids: const [902],
    vmServicePorts: const [51091],
    status: 'running',
    updatedAt: DateTime.utc(2026, 7, 29),
    sourceCommit: sourceCommit,
    agentSourceCommit: agentSourceCommit,
  );

  test(
    'launcher record and stop request are atomic and identity scoped',
    () async {
      final home = await Directory.systemTemp.createTemp('sanad-launcher-home');
      addTearDown(() => home.delete(recursive: true));
      final expected = record(home.path);

      await writeRuntimeLauncherRecord(expected);
      final restored = await readRuntimeLauncherRecord(home.path, 58091);
      expect(restored?.launcherId, 'launcher-1');
      expect(restored?.runtimeNonce, 'nonce-1');

      await writeRuntimeLauncherStopRequest(expected);
      expect(await consumeRuntimeLauncherStopRequest(expected), isTrue);
      expect(await consumeRuntimeLauncherStopRequest(expected), isFalse);
    },
  );

  test(
    'valid managed lease requires exact process, client, and nonce identity',
    () {
      final expected = record('/tmp/sanad-home');
      expect(
        validateManagedRuntimeRecord(
          record: expected,
          agentPort: 58091,
          sanadHome: '/tmp/sanad-home',
          workspaceHash: 'abcdef12',
          launcherRunning: true,
          launcherProcessIdentity: 'started-at-and-command',
          clientDefines: const [
            {
              'SANAD_DEV_LAUNCHER_ID': 'launcher-1',
              'SANAD_DEV_RUNTIME_NONCE': 'nonce-1',
              'LOCAL_GATEWAY_URL': 'http://127.0.0.1:58091',
              'SANAD_HOME': '/tmp/sanad-home',
              'SANAD_SHARED_PREFERENCES_PREFIX': 'sanad.test.',
            },
          ],
          clientPids: const [902],
          vmServicePorts: const [51091],
        ),
        isNull,
      );
    },
  );

  test('managed Agent-only lease permits an empty client set', () {
    final base = record('/tmp/sanad-home');
    final agentOnly = RuntimeLauncherRecord(
      launcherId: base.launcherId,
      runtimeNonce: base.runtimeNonce,
      launcherPid: base.launcherPid,
      launcherProcessIdentity: base.launcherProcessIdentity,
      workspaceHash: base.workspaceHash,
      sourceRoot: base.sourceRoot,
      agentPort: base.agentPort,
      sanadHome: base.sanadHome,
      preferencesPrefix: base.preferencesPrefix,
      clientPids: const [],
      vmServicePorts: const [],
      status: 'running',
      updatedAt: base.updatedAt,
    );

    expect(
      validateManagedRuntimeRecord(
        record: agentOnly,
        agentPort: 58091,
        sanadHome: '/tmp/sanad-home',
        workspaceHash: 'abcdef12',
        launcherRunning: true,
        launcherProcessIdentity: 'started-at-and-command',
        clientDefines: const [],
        clientPids: const [],
        vmServicePorts: const [],
      ),
      isNull,
    );
  });

  test('stale, PID-reused, and nonce-mismatched leases fail closed', () {
    final expected = record('/tmp/sanad-home');

    String? validate({
      bool running = true,
      String identity = 'started-at-and-command',
      String nonce = 'nonce-1',
    }) => validateManagedRuntimeRecord(
      record: expected,
      agentPort: 58091,
      sanadHome: '/tmp/sanad-home',
      workspaceHash: 'abcdef12',
      launcherRunning: running,
      launcherProcessIdentity: identity,
      clientDefines: [
        {
          'SANAD_DEV_LAUNCHER_ID': 'launcher-1',
          'SANAD_DEV_RUNTIME_NONCE': nonce,
          'LOCAL_GATEWAY_URL': 'http://127.0.0.1:58091',
          'SANAD_HOME': '/tmp/sanad-home',
          'SANAD_SHARED_PREFERENCES_PREFIX': 'sanad.test.',
        },
      ],
      clientPids: const [902],
      vmServicePorts: const [51091],
    );

    expect(validate(running: false), contains('stale'));
    expect(validate(identity: 'reused-pid'), contains('PID was reused'));
    expect(validate(nonce: 'wrong'), contains('nonce'));
  });

  group('Agent restart source commit', () {
    test(
      'a healthy restart reports the Agent commit without moving the launch commit',
      () async {
        final home = await Directory.systemTemp.createTemp(
          'sanad-agent-commit-home',
        );
        addTearDown(() => home.delete(recursive: true));
        final launched = record(home.path, sourceCommit: 'aaaa1111');
        await writeRuntimeLauncherRecord(launched);

        await recordAgentRestartSourceCommit(
          record: launched,
          commit: 'bbbb2222',
        );

        final restored = await readRuntimeLauncherRecord(home.path, 58091);
        expect(restored?.sourceCommit, 'aaaa1111');
        expect(restored?.agentSourceCommit, 'bbbb2222');
        expect(restored?.reportedSourceCommit, 'bbbb2222');
        expect(launched.reportedSourceCommit, 'aaaa1111');
      },
    );

    test(
      'an empty commit or a replaced launcher leaves the lease unchanged',
      () async {
        final home = await Directory.systemTemp.createTemp(
          'sanad-agent-commit-home',
        );
        addTearDown(() => home.delete(recursive: true));
        final launched = record(home.path, sourceCommit: 'aaaa1111');
        await writeRuntimeLauncherRecord(launched);

        await recordAgentRestartSourceCommit(record: launched, commit: '  ');
        expect(
          (await readRuntimeLauncherRecord(home.path, 58091))
              ?.agentSourceCommit,
          isEmpty,
        );

        final replaced = record(
          home.path,
          sourceCommit: 'aaaa1111',
          launcherId: 'launcher-2',
          runtimeNonce: 'nonce-2',
        );
        await writeRuntimeLauncherRecord(replaced);
        await recordAgentRestartSourceCommit(
          record: launched,
          commit: 'cccc3333',
        );

        final restored = await readRuntimeLauncherRecord(home.path, 58091);
        expect(restored?.launcherId, 'launcher-2');
        expect(restored?.agentSourceCommit, isEmpty);
        expect(restored?.reportedSourceCommit, 'aaaa1111');
      },
    );
  });

  test(
    'readProcessIdentity returns stable non-empty identity for current process',
    () async {
      final first = await readProcessIdentity(pid);
      final second = await readProcessIdentity(pid);
      expect(first, isNotNull);
      expect(first, isNotEmpty);
      expect(first, equals(second));
    },
  );
}
