import 'dart:ui' show ImageFilter;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';

void main() {
  final blur = ImageFilter.blur(sigmaX: 4, sigmaY: 4);

  testWidgets('renders a plain backdrop filter outside a backdrop group', (
    tester,
  ) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: GlassBackdropFilter(
          filter: blur,
          child: const SizedBox(width: 10, height: 10),
        ),
      ),
    );

    expect(find.byType(BackdropFilter), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('joins the enclosing backdrop group when one is present', (
    tester,
  ) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: BackdropGroup(
          child: GlassBackdropFilter(
            filter: blur,
            child: const SizedBox(width: 10, height: 10),
          ),
        ),
      ),
    );

    expect(find.byType(BackdropFilter), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
