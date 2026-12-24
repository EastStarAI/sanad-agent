import 'dart:io';

import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_gateway_endpoint_record.dart';
import 'package:test/test.dart';

void main() {
  test('name-only ps output is not evidence of an unrelated owner', () {
    expect(isLiveEndpointOwnerCommand('[agent]'), isTrue);
    expect(isLiveEndpointOwnerCommand('(agent)'), isTrue);
  });

  test('command-read deadline applies even after the helper exits', () async {
    final helper = await Process.start('/bin/sh', [
      '-c',
      'printf "sleep 1\\n"; (/bin/sleep 1) & exit 0',
    ]);
    final command = await readOwnerProcessCommand(
      pid,
      helper: helper,
      timeout: const Duration(milliseconds: 100),
    );
    expect(await helper.exitCode, 0);
    expect(command, isNull, reason: 'stdout stayed open past the deadline');
  }, skip: Platform.isWindows);
}
