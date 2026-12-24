import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_surface.dart';

void main() {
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
