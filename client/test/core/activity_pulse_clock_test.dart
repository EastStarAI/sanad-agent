import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/activity/activity_pulse_clock.dart';

void main() {
  group('ActivityPulseClock', () {
    late ActivityPulseClock clock;

    setUp(() {
      clock = ActivityPulseClock();
    });

    tearDown(() {
      clock.release();
      clock.release();
      clock.release();
    });

    testWidgets('advances on its own timer only while retained', (tester) async {
      expect(clock.isRunning, isFalse);
      expect(clock.retainCount, 0);

      clock.retain();
      expect(clock.isRunning, isTrue);

      await tester.pump(const Duration(milliseconds: 125));
      expect(clock.steps.value, 2);
      await tester.pump(const Duration(milliseconds: 250));
      expect(clock.steps.value, 6);

      clock.release();
      expect(clock.isRunning, isFalse);
      expect(clock.steps.value, 0);
    });

    testWidgets('two listeners share one timer', (tester) async {
      clock.retain();
      clock.retain();
      expect(clock.retainCount, 2);

      await tester.pump(const Duration(milliseconds: 125));
      expect(clock.steps.value, 2);

      clock.release();
      expect(clock.isRunning, isTrue, reason: 'one listener remains');
      clock.release();
      expect(clock.isRunning, isFalse);
    });

    testWidgets('pauses while the application is unfocused and resumes from the same step', (
      tester,
    ) async {
      clock.retain();
      await tester.pump(const Duration(milliseconds: 250));
      final before = clock.steps.value;
      expect(before, 4);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump(const Duration(seconds: 5));
      expect(clock.isRunning, isFalse);
      expect(clock.steps.value, before, reason: 'no step while unfocused');

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(milliseconds: 125));
      expect(clock.isRunning, isTrue);
      expect(clock.steps.value, before + 2, reason: 'phase stays continuous');

      clock.release();
    });
  });
}
