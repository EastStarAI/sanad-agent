import 'dart:convert';
import 'dart:io';

import 'package:integration_test/integration_test_driver.dart';

Future<void> main() async {
  await integrationDriver(
    timeout: const Duration(minutes: 20),
    responseDataCallback: (Map<String, dynamic>? data) async {
      final summary = data?['markdown_benchmark'];
      if (summary is! Map<String, dynamic>) {
        throw StateError('benchmark target did not report a markdown_benchmark summary');
      }
      final outputPath = Platform.environment['SANAD_MD_BENCH_SUMMARY'];
      if (outputPath == null || outputPath.trim().isEmpty) {
        throw StateError('SANAD_MD_BENCH_SUMMARY must name the JSON summary path for this run');
      }
      final output = File(outputPath);
      await output.parent.create(recursive: true);
      await output.writeAsString(
        const JsonEncoder.withIndent('  ').convert(summary),
      );
      stdout.writeln('markdown benchmark summary written');
    },
    writeResponseOnFailure: true,
  );
}
