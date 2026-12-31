import 'dart:io';

import 'package:test/test.dart';

/// The Windows replacement script must be created by WMI, outside the Agent's
/// process tree: the packaged launcher puts the Agent in a kill-on-close job
/// object, and a child replacement script dies when the old Agent exits.
void main() {
  test('launches the Windows replacement through WMI, never as an Agent child', () {
    final source = File(
      'lib/core/update/agent_update_service.dart',
    ).readAsStringSync();
    expect(source, contains('Win32_Process'));
    expect(source, contains('Invoke-CimMethod'));
    expect(
      source,
      isNot(contains("Process.start('powershell.exe'")),
      reason: 'a plain PowerShell child stays inside the launcher job.',
    );
  });

  test('passes the resolved artifact mirror to the runtime bundle', () {
    final source = File(
      'lib/core/update/agent_update_service.dart',
    ).readAsStringSync();
    expect(
      source,
      contains('artifactMirrorUri: _artifactMirrorUri'),
      reason:
          'the bundle must use the resolved mirror, which also honours '
          'SANAD_RELEASE_ARTIFACT_MIRROR_URL, not the raw constructor '
          'parameter.',
    );
  });

  test('replacement script never combines -LiteralPath with -Parent', () {
    final source = File(
      'lib/core/update/agent_update_service.dart',
    ).readAsStringSync();
    expect(
      source,
      isNot(contains(RegExp(r'-LiteralPath\b[^;\r\n]*-Parent'))),
      reason: 'Windows PowerShell 5.1 has no -Parent in Split-Path LiteralPath set.',
    );
    expect(
      source,
      isNot(contains(RegExp(r'-Parent\b[^;\r\n]*-LiteralPath'))),
      reason: 'Windows PowerShell 5.1 cannot bind -Parent with -LiteralPath.',
    );
  });

  test('publishes the Windows go commit atomically for a unique attempt', () {
    final source = File(
      'lib/core/update/agent_update_service.dart',
    ).readAsStringSync();
    expect(source, contains('File(\'\$stagedPath.replace-\$attemptId.ps1\')'));
    expect(source, contains('File(\'\$stagedPath.replacement-ready-\$attemptId\')'));
    expect(source, contains('File(\'\$stagedPath.replacement-go-\$attemptId\')'));
    expect(source, contains("await goTemporary.writeAsString('go', flush: true);"));
    expect(source, contains('await goTemporary.rename(goMarker.path);'));
    expect(
      source,
      isNot(contains('await goMarker.writeAsString')),
      reason: 'the worker must see either no go file or a complete one.',
    );
  });

  test('stops the Agent after scheduling only when the replacement scheduled', () {
    final source = File(
      'lib/cli/runner/commands/update_command.dart',
    ).readAsStringSync();
    final schedule = source.indexOf('scheduleWindowsReplacement(result)');
    final stop = source.indexOf("['service', 'stop']");
    expect(schedule, greaterThan(-1));
    expect(stop, greaterThan(schedule));
    final scheduledGuard = source.indexOf('if (scheduled)', schedule);
    expect(scheduledGuard, greaterThan(schedule));
    expect(scheduledGuard, lessThan(stop));
  });
}
