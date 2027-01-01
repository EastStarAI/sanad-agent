import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_surface.dart';

void main() {
  test('bottom gap follows the real inset without covering a control bar', () {
    expect(ComposerSurface.bottomGapFor(0), 8);
    expect(ComposerSurface.bottomGapFor(24), 24);
    expect(ComposerSurface.bottomGapFor(34), 28);
    expect(ComposerSurface.bottomGapFor(48), 48);
    expect(ComposerSurface.bottomGapFor(29), 29);
  });

  test('closing the keyboard settles in one motion onto the rest gap', () {
    double distanceFor(double keyboardInset) =>
        keyboardInset +
        ComposerSurface.bottomGapForKeyboard(
          remainingPadding: keyboardInset < 34 ? 34 - keyboardInset : 0,
          bottomSafeArea: 34,
        );
    var previousInset = 336.0;
    var previousDistance = distanceFor(previousInset);
    for (var inset = 335.0; inset >= 0; inset -= 1) {
      final distance = distanceFor(inset);
      expect(distance, lessThanOrEqualTo(previousDistance), reason: 'distance rises again at inset $inset');
      expect(
        previousDistance - distance,
        lessThanOrEqualTo(previousInset - inset),
        reason: 'distance jumps by more than the keyboard moved at inset $inset',
      );
      previousInset = inset;
      previousDistance = distance;
    }
    expect(previousDistance, ComposerSurface.bottomGapFor(34));
    // An ancestor that already consumed the padding leaves the edge gap.
    expect(
      ComposerSurface.bottomGapForKeyboard(remainingPadding: 0, bottomSafeArea: 34),
      ComposerSurface.edgeGap,
    );
  });

  testWidgets('surface corners are 26 on top and concentric at the bottom', (tester) async {
    Future<BorderRadius> radiusFor({BorderRadius? displayCorners, double bottomInset = 0, double bottomGap = 8}) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(
              displayCornerRadii: displayCorners,
              padding: EdgeInsets.only(bottom: bottomInset),
            ),
            child: Scaffold(
              body: ComposerSurface(bottomGap: bottomGap, child: const SizedBox(height: 40)),
            ),
          ),
        ),
      );
      final container = tester.widget<Container>(
        find.descendant(of: find.byType(ComposerSurface), matching: find.byType(Container)).first,
      );
      return (container.decoration! as BoxDecoration).borderRadius! as BorderRadius;
    }

    const rounded = BorderRadius.all(Radius.circular(26));
    expect(await radiusFor(), rounded);
    // A phone display corner rounds below the 8 pt inset; the card follows it concentrically.
    expect(
      await radiusFor(displayCorners: const BorderRadius.all(Radius.circular(55))),
      const BorderRadius.only(
        topLeft: Radius.circular(26),
        topRight: Radius.circular(26),
        bottomLeft: Radius.circular(47),
        bottomRight: Radius.circular(47),
      ),
    );
    expect(
      (await radiusFor(displayCorners: const BorderRadius.all(Radius.circular(55)), bottomInset: 34)).bottomLeft,
      const Radius.circular(47),
      reason: 'shared waiting cards do not sit at the composer gap',
    );
    // The 34 pt home-indicator inset moves the card to a 28 pt bottom gap, so
    // the bottom corner follows that inset instead.
    expect(
      await radiusFor(displayCorners: const BorderRadius.all(Radius.circular(55)), bottomInset: 34, bottomGap: 28),
      const BorderRadius.only(
        topLeft: Radius.circular(26),
        topRight: Radius.circular(26),
        bottomLeft: Radius.circular(27),
        bottomRight: Radius.circular(27),
      ),
    );
  });

  testWidgets('joined top squares the top and drops the seam edge', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ComposerSurface(joinedTop: true, blur: false, child: SizedBox(height: 40)),
        ),
      ),
    );
    final container = tester.widget<Container>(
      find.descendant(of: find.byType(ComposerSurface), matching: find.byType(Container)).first,
    );
    final decoration = container.decoration! as BoxDecoration;
    expect(
      decoration.borderRadius,
      const BorderRadius.only(
        bottomLeft: Radius.circular(26),
        bottomRight: Radius.circular(26),
      ),
    );
    final border = decoration.border! as Border;
    expect(border.top, BorderSide.none);
    expect(border.left.width, 1.0);
    expect(border.right.width, 1.0);
    expect(border.bottom.width, 1.0);
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'the shared surface stays translucent and readable in ${brightness.name}',
      (tester) async {
        final scheme = ColorScheme.fromSeed(
          seedColor: Colors.indigo,
          brightness: brightness,
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(colorScheme: scheme),
            home: const Scaffold(
              body: ComposerSurface(child: SizedBox(height: 40)),
            ),
          ),
        );

        final container = tester.widget<Container>(
          find
              .descendant(
                of: find.byType(ComposerSurface),
                matching: find.byType(Container),
              )
              .first,
        );
        final fill = (container.decoration! as BoxDecoration).color!;
        expect(fill.a, lessThan(1.0));
        expect(fill, ComposerSurface.fill(scheme));

        // Without a background picture the fill composites over the plain
        // surface, and the body text keeps a readable contrast there.
        final composited = Color.alphaBlend(fill, scheme.surface);
        expect(
          _contrastRatio(scheme.onSurface, composited),
          greaterThanOrEqualTo(4.5),
        );
      },
    );
  }
}

double _contrastRatio(Color a, Color b) {
  final first = a.computeLuminance();
  final second = b.computeLuminance();
  final lighter = first > second ? first : second;
  final darker = first > second ? second : first;
  return (lighter + 0.05) / (darker + 0.05);
}
