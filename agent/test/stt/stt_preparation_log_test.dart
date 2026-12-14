import 'dart:io';

import 'package:sanad_agent/infrastructure/stt/stt_native_platform.dart';
import 'package:sanad_agent/infrastructure/stt/stt_preparation_log.dart';
import 'package:test/test.dart';

/// The acquisition tool runs as a detached child, so its durable log is the only
/// record of an attempt a user started. Readiness projects that record instead of
/// forgetting it, which means the parser has to survive every shape the log can
/// take: the two key orders the tool writes, an older verdict above a newer one, a
/// log without a verdict, and a tail window that starts mid-line.
void main() {
  group('preparation outcome projection', () {
    late Directory nativeRoot;

    setUp(() {
      nativeRoot = Directory.systemTemp.createTempSync('stt-prepare-outcome-');
    });

    tearDown(() {
      if (nativeRoot.existsSync()) nativeRoot.deleteSync(recursive: true);
    });

    void writeLog(String text) => File(
      '${nativeRoot.path}/$sttPreparationLogFileName',
    ).writeAsStringSync(text);

    test('reads the verdict the tool prints for a failed attempt', () {
      writeLog(
        'Preparing native dictation\n'
        '$sttPreparationStageKey=acquire\n'
        '$sttPreparationResultKey=failed\n'
        '$sttPreparationFailureKey=prerequisite_missing\n',
      );

      final outcome = sttPreparationOutcome(nativeRoot)!;
      expect(outcome.failed, isTrue);
      expect(outcome.stage, 'acquire');
      expect(outcome.result, 'failed');
      expect(outcome.failure, 'prerequisite_missing');
    });

    test('reads a busy verdict written result-first', () {
      // `ensure_native_stt.dart` prints `busy` before its stage, so the stage is
      // searched on both sides of the result instead of assuming one order.
      writeLog(
        '$sttPreparationResultKey=busy\n$sttPreparationStageKey=inspect\n',
      );

      final outcome = sttPreparationOutcome(nativeRoot)!;
      expect(outcome.result, 'busy');
      expect(outcome.stage, 'inspect');
      expect(outcome.failed, isFalse);
    });

    test('a ready verdict is not a failure', () {
      writeLog(
        '$sttPreparationStageKey=ready\n$sttPreparationResultKey=ready\n',
      );

      final outcome = sttPreparationOutcome(nativeRoot)!;
      expect(outcome.failed, isFalse);
      expect(outcome.result, 'ready');
      expect(outcome.failure, isNull);
    });

    test('the newest verdict wins over an older one', () {
      writeLog(
        '$sttPreparationStageKey=acquire\n'
        '$sttPreparationResultKey=failed\n'
        '$sttPreparationFailureKey=prerequisite_missing\n'
        '$sttPreparationStageKey=ready\n'
        '$sttPreparationResultKey=ready\n',
      );

      expect(sttPreparationOutcome(nativeRoot)!.result, 'ready');
    });

    test('a log without a verdict is not a failure', () {
      writeLog('Preparing native dictation\nbuilding the shim\n');

      expect(sttPreparationOutcome(nativeRoot), isNull);
    });

    test('a missing or empty log is not a failure', () {
      expect(sttPreparationOutcome(nativeRoot), isNull);
      writeLog('');
      expect(sttPreparationOutcome(nativeRoot), isNull);
    });

    test('a truncated window never reads a partial line as a key', () {
      // The tail is where the verdict lives; the head of the window is a
      // fragment of an older line and must not be parsed.
      final padding = 'x' * 4000;
      writeLog(
        '$padding\n'
        '$sttPreparationStageKey=acquire\n'
        '$sttPreparationResultKey=failed\n'
        '$sttPreparationFailureKey=build_failed\n',
      );

      final outcome = sttPreparationOutcome(
        nativeRoot,
        tailBytes: 120,
      )!;
      expect(outcome.failure, 'build_failed');
      expect(outcome.result, 'failed');
    });
  });

}
