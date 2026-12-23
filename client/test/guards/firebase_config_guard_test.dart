import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Firebase Android configuration is never tracked', () async {
    final tracked = await Process.run('git', [
      'ls-files',
      '--',
      ':(top,glob)**/google-services.json',
    ]);
    expect(tracked.exitCode, 0, reason: '${tracked.stderr}');
    expect(tracked.stdout, isEmpty, reason: 'Supply google-services.json outside Git.');
  });
}
