import 'dart:io';

import 'package:sanad_dev/sanad_dev_cli.dart';

/// Prints `alive` or `gone` for a marker that no process carries, so the test
/// can prove a failed probe is reported as still alive rather than done.
Future<void> main(List<String> args) async {
  final marker = args.isEmpty ? 'absent-marker' : args.first;
  final alive = await sharedTestRunnerMarkerProcessAlive(marker);
  stdout.writeln(alive ? 'alive' : 'gone');
}
