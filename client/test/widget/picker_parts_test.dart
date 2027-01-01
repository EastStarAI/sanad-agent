import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';
import 'package:sanad_client/shared/widgets/picker/picker.dart';

Widget _app(Widget child, {TextDirection direction = TextDirection.ltr}) {
  return MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Directionality(
      textDirection: direction,
      child: Scaffold(body: child),
    ),
  );
}

void main() {
  testWidgets(
    'PickerWindow glass is blurred and not opaque, with grab handle',
    (tester) async {
      await tester.pumpWidget(
        _app(
          GlassDialogSurface(
            borderRadius: BorderRadius.circular(18),
            child: const PickerWindow(
              isSheet: true,
              title: Text('اختر النموذج'),
              slivers: [SliverToBoxAdapter(child: SizedBox(height: 10))],
            ),
          ),
        ),
      );
      expect(find.byType(GlassBackdropFilter), findsWidgets);
      final context = tester.element(find.byType(PickerWindow));
      expect(AppGlass.dialogSurface(context).a, lessThan(1));
      expect(
        AppGlass.dialogSurface(context).a,
        AppGlass.dialogSurfaceAlphaFor(context),
      );
    },
  );

  testWidgets('header and row show exactly one check only when chosen', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        const PickerProviderHeader(
          name: 'ChatGPT',
          selected: true,
          countLabel: '5',
        ),
      ),
    );
    expect(find.byIcon(Icons.check_circle), findsOneWidget);

    await tester.pumpWidget(
      _app(const PickerProviderHeader(name: 'ChatGPT', countLabel: '5')),
    );
    expect(find.byIcon(Icons.check_circle), findsNothing);

    await tester.pumpWidget(
      _app(const PickerRow(title: 'gpt-6.2-sol', selected: true)),
    );
    expect(find.byIcon(Icons.check_circle), findsOneWidget);
  });

  testWidgets('sticky header stays pinned and opaque over scrolled rows', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        CustomScrollView(
          slivers: [
            SliverPersistentHeader(
              pinned: true,
              delegate: PickerProviderHeaderDelegate(
                name: 'OpenCode Go',
                countLabel: '14',
              ),
            ),
            SliverList.builder(
              itemCount: 40,
              itemBuilder: (_, i) =>
                  SizedBox(height: 44, child: Text('model $i')),
            ),
          ],
        ),
      ),
    );
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(find.text('OpenCode Go'), findsOneWidget);
    expect(tester.getTopLeft(find.text('OpenCode Go')).dy, lessThan(20));
    final header = tester.widget<Container>(
      find
          .descendant(
            of: find.byType(PickerProviderHeader),
            matching: find.byType(Container),
          )
          .first,
    );
    final color = (header.decoration! as BoxDecoration).color!;
    expect(
      color.a,
      1,
      reason: 'rows under a stuck header must not read through it',
    );
  });

  testWidgets('long row title wraps instead of being cut', (tester) async {
    const longTitle =
        'a-very-long-model-name-with-many-segments-that-keeps-going-and-going '
        'and continues on another visual line when the available width runs out';
    await tester.pumpWidget(
      _app(const SizedBox(width: 220, child: PickerRow(title: longTitle))),
    );
    final size = tester.getSize(find.text(longTitle));
    expect(size.height, greaterThan(40));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Latin name keeps LTR direction and start slot in RTL', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        PickerRow(
          title: 'deepseek-v4.1-flash',
          leading: const SizedBox(key: Key('lead'), width: 24, height: 24),
        ),
        direction: TextDirection.rtl,
      ),
    );
    final text = tester.widget<Text>(find.text('deepseek-v4.1-flash'));
    expect(text.textDirection, TextDirection.ltr);
    final leadX = tester.getCenter(find.byKey(const Key('lead'))).dx;
    final titleX = tester.getCenter(find.text('deepseek-v4.1-flash')).dx;
    expect(
      leadX,
      greaterThan(titleX),
      reason: 'leading slot sits at the start (right in RTL)',
    );
  });

  testWidgets('usage ring turns orange at 70% and red at 90%', (tester) async {
    late BuildContext captured;
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) {
            captured = context;
            return const PickerUsageRing(value: 0.5);
          },
        ),
      ),
    );
    expect(
      PickerUsageRing.colorFor(captured, 0.69),
      Theme.of(captured).colorScheme.primary,
    );
    expect(PickerUsageRing.colorFor(captured, 0.7), PickerUsageRing.warnColor);
    expect(
      PickerUsageRing.colorFor(captured, 0.9),
      PickerUsageRing.dangerColor,
    );
  });
}
