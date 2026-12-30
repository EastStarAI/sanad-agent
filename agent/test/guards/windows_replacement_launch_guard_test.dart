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
