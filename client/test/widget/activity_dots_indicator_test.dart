import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/activity/activity_dots_indicator.dart';
import 'package:sanad_client/core/presentation/activity/activity_pulse_clock.dart';
import 'package:sanad_client/core/theme/activity_animation_policy.dart';

void main() {
  group('ActivityDotsIndicator', () {
    testWidgets('steps on the shared clock without rebuilding or ticking a controller', (
      tester,
    ) async {
      await ActivityAnimationPolicy.withContinuousActivityAnimationOverrideAsync(true, () async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: Center(child: SizedBox(width: 14, height: 14, child: ActivityDotsIndicator())),
            ),
          ),
        );

        CustomPainter painterOf() => tester
            .widget<CustomPaint>(
              find.descendant(
                of: find.byType(ActivityDotsIndicator),
                matching: find.byType(CustomPaint),
              ),
            )
            .painter!;

        final before = painterOf();
        expect(ActivityPulseClock.instance.retainCount, 1);

        await tester.pump(ActivityPulseClock.instance.interval);
        expect(ActivityPulseClock.instance.steps.value, 1);
        expect(identical(painterOf(), before), isTrue, reason: 'repaint only, no rebuild');
        expect(tester.binding.transientCallbackCount, 0, reason: 'no animation controller runs');

        await tester.pumpWidget(const SizedBox());
        expect(ActivityPulseClock.instance.retainCount, 0);
      });
    });

    testWidgets('stays static under Reduce Motion and never retains the clock', (tester) async {
      await ActivityAnimationPolicy.withContinuousActivityAnimationOverrideAsync(true, () async {
        await tester.pumpWidget(
          const MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(disableAnimations: true),
              child: Scaffold(body: SizedBox(width: 14, height: 14, child: ActivityDotsIndicator())),
            ),
          ),
        );

        expect(ActivityPulseClock.instance.retainCount, 0);
        expect(find.byType(CustomPaint), findsWidgets);
      });
    });

    testWidgets('an obscured route releases the shared clock', (tester) async {
      await ActivityAnimationPolicy.withContinuousActivityAnimationOverrideAsync(true, () async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(body: SizedBox(width: 14, height: 14, child: ActivityDotsIndicator())),
          ),
        );
        expect(ActivityPulseClock.instance.retainCount, 1);

        await tester.pumpWidget(
          const MaterialApp(
            home: TickerMode(
              enabled: false,
              child: Scaffold(body: SizedBox(width: 14, height: 14, child: ActivityDotsIndicator())),
            ),
          ),
        );
        expect(ActivityPulseClock.instance.retainCount, 0);
      });
    });

    testWidgets('keeps the ring geometry-free three dot footprint inside 14 px', (tester) async {
      await ActivityAnimationPolicy.withContinuousActivityAnimationOverrideAsync(true, () async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(body: SizedBox(width: 14, height: 14, child: ActivityDotsIndicator())),
          ),
        );

        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.byType(ActivityDotsIndicator), findsOneWidget);
      });
    });
  });
}
