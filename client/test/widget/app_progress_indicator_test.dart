import 'package:flutter/cupertino.dart' show CupertinoActivityIndicator;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/activity/shared_clock.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/core/theme/activity_animation_policy.dart';

void main() {
  group('AppProgressIndicator', () {
    testWidgets('an obscured route releases the shared clock', (tester) async {
      await ActivityAnimationPolicy.withContinuousActivityAnimationOverrideAsync(true, () async {
        Widget ring({required bool ticking}) => MaterialApp(
          home: TickerMode(
            enabled: ticking,
            child: const Scaffold(body: AppProgressIndicator()),
          ),
        );

        await tester.pumpWidget(ring(ticking: false));
        expect(
          SharedClock.spinner.retainCount,
          0,
          reason: 'an invisible ring must not keep the clock alive',
        );

        await tester.pumpWidget(ring(ticking: true));
        expect(SharedClock.spinner.retainCount, 1);

        await tester.pumpWidget(ring(ticking: false));
        expect(SharedClock.spinner.retainCount, 0);

        await tester.pumpWidget(const SizedBox());
        expect(SharedClock.spinner.retainCount, 0);
      });
    });

    testWidgets('renders a capped ring without a running controller when continuous motion is allowed', (
      tester,
    ) async {
      await ActivityAnimationPolicy.withContinuousActivityAnimationOverrideAsync(true, () async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: AppProgressIndicator(),
            ),
          ),
        );

        // No indeterminate CircularProgressIndicator: on iOS Material would hand
        // the animation to CupertinoActivityIndicator, whose controller repeats
        // forever and pins the engine at the display refresh rate.
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.byType(CupertinoActivityIndicator), findsNothing);
        expect(
          tester.binding.transientCallbackCount,
          0,
          reason: 'an indeterminate indicator must not hold an animation controller',
        );

        await tester.pumpWidget(const SizedBox());
        expect(SharedClock.spinner.retainCount, 0);
      });
    });

    testWidgets('capped ring advances on the shared clock instead of every vsync', (tester) async {
      await ActivityAnimationPolicy.withContinuousActivityAnimationOverrideAsync(true, () async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: AppProgressIndicator(),
            ),
          ),
        );

        CustomPainter painterOf() => tester
            .widget<CustomPaint>(
              find.descendant(
                of: find.byType(AppProgressIndicator),
                matching: find.byType(CustomPaint),
              ),
            )
            .painter!;

        final beforePainter = painterOf();
        final beforeStep = SharedClock.spinner.steps.value;
        await tester.pump(SharedClock.spinner.interval);
        await tester.pump();

        // The tick moves the clock and repaints, but never rebuilds the tree:
        // the painter instance is the same object, and the ring rotates inside
        // its own paint pass.
        expect(SharedClock.spinner.steps.value, greaterThan(beforeStep));
        expect(identical(painterOf(), beforePainter), isTrue);
        expect(tester.binding.transientCallbackCount, 0);

        await tester.pumpWidget(const SizedBox());
        expect(SharedClock.spinner.retainCount, 0);
      });
    });

    testWidgets(
      'renders static CustomPaint ring without CircularProgressIndicator when continuous motion is disabled',
      (
        tester,
      ) async {
        await ActivityAnimationPolicy.withContinuousActivityAnimationOverrideAsync(false, () async {
          await tester.pumpWidget(
            const MaterialApp(
              home: Scaffold(
                body: AppProgressIndicator(
                  strokeWidth: 3.5,
                  color: Colors.green,
                  semanticsLabel: 'Loading data',
                ),
              ),
            ),
          );

          expect(find.byType(CircularProgressIndicator), findsNothing);
          expect(find.byType(CustomPaint), findsWidgets);
          expect(find.bySemanticsLabel('Loading data'), findsOneWidget);
        });
      },
    );

    testWidgets(
      'renders CircularProgressIndicator when determinate value is provided even if continuous motion is disabled',
      (
        tester,
      ) async {
        await ActivityAnimationPolicy.withContinuousActivityAnimationOverrideAsync(false, () async {
          await tester.pumpWidget(
            const MaterialApp(
              home: Scaffold(
                body: AppProgressIndicator(value: 0.75),
              ),
            ),
          );

          expect(find.byType(CircularProgressIndicator), findsOneWidget);
        });
      },
    );
  });
}
